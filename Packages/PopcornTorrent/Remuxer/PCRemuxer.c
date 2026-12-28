//
//  PCRemuxer.c
//

#include "PCRemuxer.h"

#include <math.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libavutil/channel_layout.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/mem.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>

/// Segments start at the first seek point at least this far into the last one.
static const double targetDuration = 6;
/// How far to read past a segment for sound that is stored late.
static const double lateness = 3;

static const AVRational videoBase = {1, 90000};

/// Packets in the order they were read.
typedef struct {
    AVPacket **items;
    int count, capacity;
} Queue;

struct PCRemuxer {
    PCRemuxerRead read;
    void *context;
    int64_t size, position;
    bool readFailed;

    AVFormatContext *input;
    AVIOContext *io;
    int video, audio;

    int64_t *starts;     // in the video stream's time base, one more than there are segments
    int count;
    int next;            // the segment that can be made without seeking, or -1
    int64_t delay;       // moves the picture's decoding order after zero, in videoBase
    bool reachedEnd;
    Queue videoQueue, audioQueue;

    // Converting sound. Unused when it can be copied.
    AVCodecContext *decoder, *encoder;
    SwrContext *resampler;
    AVAudioFifo *samples;
    AVFrame *frame;

    AVCodecParameters *audioParameters;
    AVRational audioBase; // one tick per sample
    int64_t audioTime;    // where the next piece of sound belongs, or AV_NOPTS_VALUE

    uint8_t *header;
    size_t headerSize;
};

#pragma mark - Queues

static bool push(Queue *queue, AVPacket *packet) {
    if (queue->count == queue->capacity) {
        int capacity = queue->capacity ? queue->capacity * 2 : 256;
        AVPacket **items = realloc(queue->items, capacity * sizeof(*items));
        if (!items) return false;
        queue->items = items;
        queue->capacity = capacity;
    }
    queue->items[queue->count++] = packet;
    return true;
}

static void removeFirst(Queue *queue, int count) {
    if (count == 0) return;
    for (int i = 0; i < count; i++) av_packet_free(&queue->items[i]);
    queue->count -= count;
    memmove(queue->items, queue->items + count, queue->count * sizeof(*queue->items));
}

#pragma mark - Reading

static int readBytes(void *opaque, uint8_t *buffer, int size) {
    PCRemuxer *r = opaque;
    if (r->position >= r->size) return AVERROR_EOF;
    int count = r->read(r->context, r->position, buffer, (int)FFMIN(size, r->size - r->position));
    if (count < 0) {
        r->readFailed = true;
        return AVERROR(EIO);
    }
    if (count == 0) return AVERROR_EOF;
    r->position += count;
    return count;
}

static int64_t seekBytes(void *opaque, int64_t offset, int whence) {
    PCRemuxer *r = opaque;
    switch (whence & ~AVSEEK_FORCE) {
        case AVSEEK_SIZE: return r->size;
        case SEEK_SET: break;
        case SEEK_CUR: offset += r->position; break;
        case SEEK_END: offset += r->size; break;
        default: return AVERROR(EINVAL);
    }
    if (offset < 0) return AVERROR(EINVAL);
    return r->position = offset;
}

/// Lets FFmpeg give up quickly after a failed read instead of searching the rest of the file.
static int shouldStop(void *opaque) {
    return ((PCRemuxer *)opaque)->readFailed;
}

#pragma mark - Choosing streams

/// Whether Apple TV's own decoder can show it. The codec settings say so without decoding anything.
static bool canShow(const AVCodecParameters *p) {
    if (!p->extradata || p->extradata_size < 4) return false;
    if (p->codec_id == AV_CODEC_ID_H264) {
        // 10-bit and 4:4:4 profiles start at 110.
        return p->extradata[0] == 1 && p->extradata[1] <= 100;
    }
    if (p->codec_id == AV_CODEC_ID_HEVC) {
        int profile = p->extradata[1] & 0x1f; // Main and Main 10
        if (p->extradata[0] != 1 || (profile != 1 && profile != 2)) return false;
        const AVPacketSideData *side = av_packet_side_data_get(p->coded_side_data, p->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
        // Dolby Vision without a regular picture underneath would show the wrong colors.
        return !side || ((const AVDOVIDecoderConfigurationRecord *)side->data)->dv_bl_signal_compatibility_id != 0;
    }
    return false;
}

static bool canCopySound(enum AVCodecID codec) {
    return codec == AV_CODEC_ID_AAC || codec == AV_CODEC_ID_AC3 || codec == AV_CODEC_ID_EAC3;
}

static int chooseSound(const AVFormatContext *input, const char *language) {
    int best = -1, bestScore = -1;
    for (unsigned i = 0; i < input->nb_streams; i++) {
        const AVStream *stream = input->streams[i];
        if (stream->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) continue;
        if (!canCopySound(stream->codecpar->codec_id) && !avcodec_find_decoder(stream->codecpar->codec_id)) continue;
        const AVDictionaryEntry *entry = av_dict_get(stream->metadata, "language", NULL, 0);
        int score = 0;
        if (language && entry && !strcmp(entry->value, language)) score += 4;
        if (stream->disposition & AV_DISPOSITION_DEFAULT) score += 2;
        if (stream->disposition & (AV_DISPOSITION_COMMENT | AV_DISPOSITION_VISUAL_IMPAIRED)) score -= 5;
        score = FFMAX(score, 0);
        if (score > bestScore) { best = i; bestScore = score; }
    }
    return best;
}

/// Where segments can start, from the file's own index.
static PCRemuxerResult findStarts(PCRemuxer *r) {
    AVStream *stream = r->input->streams[r->video];
    // Matroska reads its index at the first seek.
    if (av_seek_frame(r->input, r->video, 0, AVSEEK_FLAG_BACKWARD) < 0) {
        return r->readFailed ? PCRemuxerReadFailed : PCRemuxerUnsupported;
    }
    if (r->readFailed) return PCRemuxerReadFailed;
    int entries = avformat_index_get_entries_count(stream);
    double tick = av_q2d(stream->time_base);
    if (entries < 1 || r->input->duration <= 0) return PCRemuxerUnsupported;
    r->starts = calloc(entries + 1, sizeof(*r->starts));
    if (!r->starts) return PCRemuxerUnsupported;
    int64_t end = av_rescale_q(r->input->duration, AV_TIME_BASE_Q, stream->time_base);
    for (int i = 0; i < entries; i++) {
        const AVIndexEntry *entry = avformat_index_get_entry(stream, i);
        if (!(entry->flags & AVINDEX_KEYFRAME) || entry->timestamp >= end) continue;
        if (r->count && (entry->timestamp - r->starts[r->count - 1]) * tick < targetDuration) continue;
        // Without a complete index one segment could hold much of the movie.
        if (r->count && (entry->timestamp - r->starts[r->count - 1]) * tick > 60) return PCRemuxerUnsupported;
        r->starts[r->count++] = entry->timestamp;
    }
    if (!r->count || (end - r->starts[r->count - 1]) * tick > 60) return PCRemuxerUnsupported;
    r->starts[r->count] = end;
    return PCRemuxerOK;
}

#pragma mark - Sound

static bool startConverting(PCRemuxer *r, const AVStream *stream) {
    const AVCodec *codec = avcodec_find_decoder(stream->codecpar->codec_id);
    const AVCodec *dolby = avcodec_find_encoder(AV_CODEC_ID_AC3);
    r->decoder = avcodec_alloc_context3(codec);
    r->encoder = avcodec_alloc_context3(dolby);
    r->frame = av_frame_alloc();
    if (!r->decoder || !r->encoder || !r->frame) return false;
    if (avcodec_parameters_to_context(r->decoder, stream->codecpar) < 0) return false;
    r->decoder->pkt_timebase = stream->time_base;
    if (avcodec_open2(r->decoder, codec, NULL) < 0) return false;

    int channels = stream->codecpar->ch_layout.nb_channels;
    av_channel_layout_default(&r->encoder->ch_layout, channels >= 6 ? 6 : channels >= 2 ? 2 : 1);
    r->encoder->sample_rate = 48000;
    r->encoder->sample_fmt = AV_SAMPLE_FMT_FLTP;
    r->encoder->bit_rate = channels >= 6 ? 640000 : 256000;
    r->encoder->time_base = (AVRational){1, 48000};
    if (avcodec_open2(r->encoder, dolby, NULL) < 0) return false;
    r->samples = av_audio_fifo_alloc(AV_SAMPLE_FMT_FLTP, r->encoder->ch_layout.nb_channels, 48000);
    return r->samples && avcodec_parameters_from_context(r->audioParameters, r->encoder) >= 0;
}

static bool encode(PCRemuxer *r) {
    int size = r->encoder->frame_size;
    while (av_audio_fifo_size(r->samples) >= size) {
        AVFrame *frame = av_frame_alloc();
        if (!frame) return false;
        frame->nb_samples = size;
        frame->format = r->encoder->sample_fmt;
        frame->sample_rate = r->encoder->sample_rate;
        bool ok = av_channel_layout_copy(&frame->ch_layout, &r->encoder->ch_layout) >= 0
            && av_frame_get_buffer(frame, 0) >= 0
            && av_audio_fifo_read(r->samples, (void **)frame->extended_data, size) == size
            && avcodec_send_frame(r->encoder, frame) >= 0;
        av_frame_free(&frame);
        if (!ok) return false;
        for (;;) {
            AVPacket *packet = av_packet_alloc();
            if (!packet || avcodec_receive_packet(r->encoder, packet) < 0) {
                av_packet_free(&packet);
                break;
            }
            packet->pts = packet->dts = r->audioTime;
            packet->duration = size;
            r->audioTime += size;
            if (!push(&r->audioQueue, packet)) return false;
        }
    }
    return true;
}

static bool convert(PCRemuxer *r, const AVPacket *packet, AVRational base) {
    // A damaged packet costs a moment of sound, not the movie.
    if (avcodec_send_packet(r->decoder, packet) < 0) return true;
    while (avcodec_receive_frame(r->decoder, r->frame) >= 0) {
        AVFrame *in = r->frame;
        if (in->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(&in->ch_layout, in->ch_layout.nb_channels);
        if (!r->resampler) {
            if (swr_alloc_set_opts2(&r->resampler, &r->encoder->ch_layout, AV_SAMPLE_FMT_FLTP, 48000,
                                    &in->ch_layout, in->format, in->sample_rate, 0, NULL) < 0 || swr_init(r->resampler) < 0) return false;
        }
        if (in->pts != AV_NOPTS_VALUE) {
            int64_t time = av_rescale_q(in->pts, base, r->audioBase);
            int64_t expected = r->audioTime + av_audio_fifo_size(r->samples);
            // Follow the file again when it jumps, but not for the rounding in its timestamps.
            if (r->audioTime == AV_NOPTS_VALUE || llabs(time - expected) > 4800) {
                av_audio_fifo_reset(r->samples);
                r->audioTime = time;
            }
        }
        if (r->audioTime != AV_NOPTS_VALUE) {
            int room = swr_get_out_samples(r->resampler, in->nb_samples);
            uint8_t **out = NULL;
            if (av_samples_alloc_array_and_samples(&out, NULL, r->encoder->ch_layout.nb_channels, room, AV_SAMPLE_FMT_FLTP, 0) < 0) return false;
            int count = swr_convert(r->resampler, out, room, (const uint8_t **)in->extended_data, in->nb_samples);
            bool ok = count < 0 || av_audio_fifo_write(r->samples, (void **)out, count) >= 0;
            av_freep(&out[0]);
            av_freep(&out);
            if (!ok || !encode(r)) return false;
        }
        av_frame_unref(in);
    }
    return true;
}

/// Matroska rounds times to milliseconds. Counting samples instead keeps the sound free of tiny gaps.
static void smooth(PCRemuxer *r, AVPacket *packet, AVRational base) {
    int64_t time = av_rescale_q(packet->pts, base, r->audioBase);
    int64_t length = r->audioParameters->frame_size ?: av_rescale_q(packet->duration, base, r->audioBase);
    if (r->audioTime == AV_NOPTS_VALUE || llabs(time - r->audioTime) > r->audioBase.den / 50) r->audioTime = time;
    packet->pts = packet->dts = r->audioTime;
    packet->duration = length;
    r->audioTime += length;
}

#pragma mark - Segments

static void forget(PCRemuxer *r) {
    removeFirst(&r->videoQueue, r->videoQueue.count);
    removeFirst(&r->audioQueue, r->audioQueue.count);
    if (r->samples) av_audio_fifo_reset(r->samples);
    if (r->decoder) avcodec_flush_buffers(r->decoder);
    swr_free(&r->resampler);
    r->audioTime = AV_NOPTS_VALUE;
    r->reachedEnd = false;
    r->next = -1;
}

/// The number of queued pictures before the segment that starts at `end`, or -1 if more must be read.
static int picturesBefore(const PCRemuxer *r, int64_t end) {
    for (int i = 0; i < r->videoQueue.count; i++) {
        const AVPacket *packet = r->videoQueue.items[i];
        if ((packet->flags & AV_PKT_FLAG_KEY) && packet->pts >= end) return i;
    }
    return r->reachedEnd ? r->videoQueue.count : -1;
}

/// Reads until everything that belongs before `end` is queued.
static PCRemuxerResult fill(PCRemuxer *r, int64_t start, int64_t end, bool isLast) {
    AVStream *video = r->input->streams[r->video];
    AVStream *audio = r->audio >= 0 ? r->input->streams[r->audio] : NULL;
    int64_t audioEnd = audio ? av_rescale_q(end, video->time_base, r->audioBase) : 0;
    int64_t limit = end + (int64_t)(lateness / av_q2d(video->time_base));
    while (!r->reachedEnd) {
        if (!isLast && picturesBefore(r, end) >= 0) {
            bool hasSound = !audio || (r->audioQueue.count && r->audioQueue.items[r->audioQueue.count - 1]->pts >= audioEnd);
            if (hasSound || r->videoQueue.items[r->videoQueue.count - 1]->pts > limit) break;
        }
        AVPacket *packet = av_packet_alloc();
        if (!packet) return PCRemuxerReadFailed;
        int result = av_read_frame(r->input, packet);
        if (r->readFailed) {
            av_packet_free(&packet);
            return PCRemuxerReadFailed;
        }
        if (result < 0) {
            av_packet_free(&packet);
            r->reachedEnd = true;
        } else if (packet->stream_index == r->video && packet->pts != AV_NOPTS_VALUE
                   // After a seek, begin at the picture the segment starts with.
                   && (r->videoQueue.count || r->next >= 0 || ((packet->flags & AV_PKT_FLAG_KEY) && packet->pts >= start))) {
            if (!push(&r->videoQueue, packet)) return PCRemuxerReadFailed;
        } else if (audio && packet->stream_index == r->audio && packet->pts != AV_NOPTS_VALUE) {
            if (r->decoder) {
                bool ok = convert(r, packet, audio->time_base);
                av_packet_free(&packet);
                if (!ok) return PCRemuxerUnsupported;
            } else {
                smooth(r, packet, audio->time_base);
                if (!push(&r->audioQueue, packet)) return PCRemuxerReadFailed;
            }
        } else {
            av_packet_free(&packet);
        }
    }
    return PCRemuxerOK;
}

static int compareTimes(const void *a, const void *b) {
    int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
    return x < y ? -1 : x > y;
}

/// Matroska only stores when pictures are shown. MP4 also needs when they are decoded: the same
/// times, sorted, and early enough that no picture is shown before it is decoded.
static bool timePictures(PCRemuxer *r, int count, int64_t end) {
    AVRational base = r->input->streams[r->video]->time_base;
    int64_t *times = malloc(FFMAX(count, 1) * sizeof(*times));
    if (!times) return false;
    for (int i = 0; i < count; i++) {
        AVPacket *packet = r->videoQueue.items[i];
        times[i] = packet->pts = av_rescale_q(packet->pts, base, videoBase);
    }
    qsort(times, count, sizeof(*times), compareTimes);
    end = av_rescale_q(end, base, videoBase);
    for (int i = 0; i < count; i++) {
        AVPacket *packet = r->videoQueue.items[i];
        packet->dts = FFMIN(times[i] - r->delay, packet->pts);
        packet->duration = FFMAX(i + 1 < count ? times[i + 1] - times[i] : end - times[i], 1);
    }
    free(times);
    return true;
}

static AVFormatContext *openOutput(PCRemuxer *r) {
    AVFormatContext *output = NULL;
    if (avformat_alloc_output_context2(&output, NULL, "mp4", NULL) < 0) return NULL;
    AVStream *video = avformat_new_stream(output, NULL);
    if (!video || avcodec_parameters_copy(video->codecpar, r->input->streams[r->video]->codecpar) < 0) goto failed;
    // The only name for HEVC that AVPlayer accepts.
    video->codecpar->codec_tag = video->codecpar->codec_id == AV_CODEC_ID_HEVC ? MKTAG('h', 'v', 'c', '1') : 0;
    video->time_base = videoBase;
    video->sample_aspect_ratio = r->input->streams[r->video]->sample_aspect_ratio;
    if (r->audio >= 0) {
        AVStream *audio = avformat_new_stream(output, NULL);
        if (!audio || avcodec_parameters_copy(audio->codecpar, r->audioParameters) < 0) goto failed;
        audio->codecpar->codec_tag = 0;
        audio->time_base = r->audioBase;
    }
    output->avoid_negative_ts = AVFMT_AVOID_NEG_TS_DISABLED;
    if (avio_open_dyn_buf(&output->pb) < 0) goto failed;
    return output;
failed:
    avformat_free_context(output);
    return NULL;
}

/// Splits what the muxer wrote into the header, kept from the first time, and the segment.
static PCRemuxerResult split(PCRemuxer *r, const uint8_t *bytes, size_t length, uint8_t **data, size_t *size) {
    size_t offset = 0;
    while (offset + 8 <= length) {
        const uint8_t *b = bytes + offset;
        size_t box = (size_t)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
        if (!memcmp(bytes + offset + 4, "moof", 4)) break;
        if (box < 8 || box > length - offset) return PCRemuxerUnsupported;
        offset += box;
    }
    if (offset + 8 > length) return PCRemuxerUnsupported;
    if (!r->header) {
        if (!(r->header = malloc(offset))) return PCRemuxerReadFailed;
        memcpy(r->header, bytes, r->headerSize = offset);
    }
    *size = length - offset;
    if (!(*data = malloc(*size))) return PCRemuxerReadFailed;
    memcpy(*data, bytes + offset, *size);
    return PCRemuxerOK;
}

static PCRemuxerResult write(PCRemuxer *r, int pictures, int sounds, uint8_t **data, size_t *size) {
    AVFormatContext *output = openOutput(r);
    if (!output) return PCRemuxerUnsupported;
    AVDictionary *options = NULL;
    // One fragment for the whole segment, placed by its own timestamps.
    av_dict_set(&options, "movflags", "+empty_moov+delay_moov+default_base_moof+frag_custom+frag_discont", 0);
    av_dict_set(&options, "use_editlist", "0", 0);
    bool ok = avformat_write_header(output, &options) >= 0;
    av_dict_free(&options);
    bool started = ok;
    // Leaves room for decoding times before the first picture.
    int64_t videoShift = r->delay, audioShift = av_rescale_q(r->delay, videoBase, r->audioBase);
    int v = 0, a = 0;
    while (ok && (v < pictures || a < sounds)) {
        AVPacket *video = v < pictures ? r->videoQueue.items[v] : NULL;
        AVPacket *audio = a < sounds ? r->audioQueue.items[a] : NULL;
        bool isVideo = video && (!audio || av_compare_ts(video->dts, videoBase, audio->dts, r->audioBase) <= 0);
        AVPacket *packet = isVideo ? video : audio;
        int64_t shift = isVideo ? videoShift : audioShift;
        packet->stream_index = isVideo ? 0 : 1;
        packet->pts += shift;
        packet->dts += shift;
        packet->pos = -1;
        av_packet_rescale_ts(packet, isVideo ? videoBase : r->audioBase, output->streams[packet->stream_index]->time_base);
        ok = av_write_frame(output, packet) >= 0;
        if (isVideo) v++; else a++;
    }
    ok = ok && av_write_frame(output, NULL) >= 0;
    // The muxer keeps the header back until the first fragment, then needs a second push for the fragment.
    ok = ok && av_write_frame(output, NULL) >= 0;
    avio_flush(output->pb);
    uint8_t *bytes = NULL;
    int length = avio_get_dyn_buf(output->pb, &bytes);
    PCRemuxerResult result = ok ? split(r, bytes, length, data, size) : PCRemuxerUnsupported;
    if (started) av_write_trailer(output);
    avio_close_dyn_buf(output->pb, &bytes);
    av_free(bytes);
    avformat_free_context(output);
    return result;
}

PCRemuxerResult PCRemuxerCopySegment(PCRemuxer *r, int index, uint8_t **data, size_t *size) {
    *data = NULL;
    *size = 0;
    if (index < 0 || index >= r->count) return PCRemuxerUnsupported;
    r->readFailed = false;
    if (r->io) r->io->error = 0;
    AVStream *video = r->input->streams[r->video];
    if (r->next != index) {
        forget(r);
        r->io->eof_reached = 0;
        if (av_seek_frame(r->input, r->video, r->starts[index], AVSEEK_FLAG_BACKWARD) < 0 || r->readFailed) {
            return r->readFailed ? PCRemuxerReadFailed : PCRemuxerUnsupported;
        }
    }
    bool isLast = index == r->count - 1;
    int64_t end = r->starts[index + 1];
    PCRemuxerResult result = fill(r, r->starts[index], end, isLast);
    if (result != PCRemuxerOK) {
        // Whatever was half read is read again next time.
        forget(r);
        return result;
    }
    int pictures = isLast ? r->videoQueue.count : picturesBefore(r, end);
    if (pictures <= 0) {
        forget(r);
        return PCRemuxerUnsupported;
    }
    int sounds = 0;
    if (r->audio >= 0) {
        int64_t audioEnd = av_rescale_q(end, video->time_base, r->audioBase);
        while (sounds < r->audioQueue.count && (isLast || r->audioQueue.items[sounds]->pts < audioEnd)) sounds++;
        if (r->next != index) {
            // Sound from before the seek point belongs to the segment before.
            int64_t audioStart = av_rescale_q(r->starts[index], video->time_base, r->audioBase);
            int early = 0;
            while (early < sounds && r->audioQueue.items[early]->pts < audioStart) early++;
            if (index > 0) { removeFirst(&r->audioQueue, early); sounds -= early; }
        }
    }
    result = timePictures(r, pictures, end) ? write(r, pictures, sounds, data, size) : PCRemuxerReadFailed;
    if (result != PCRemuxerOK) {
        forget(r);
        return result;
    }
    removeFirst(&r->videoQueue, pictures);
    removeFirst(&r->audioQueue, sounds);
    r->next = index + 1;
    return PCRemuxerOK;
}

PCRemuxerResult PCRemuxerCopyHeader(PCRemuxer *r, uint8_t **data, size_t *size) {
    if (!(*data = malloc(r->headerSize))) return PCRemuxerReadFailed;
    memcpy(*data, r->header, *size = r->headerSize);
    return PCRemuxerOK;
}

#pragma mark - Opening

PCRemuxerResult PCRemuxerOpen(PCRemuxer **remuxer, PCRemuxerRead read, void *context, int64_t size, const char *language) {
    *remuxer = NULL;
    av_log_set_level(AV_LOG_ERROR);
    PCRemuxer *r = calloc(1, sizeof(*r));
    if (!r) return PCRemuxerReadFailed;
    r->read = read;
    r->context = context;
    r->size = size;
    r->next = -1;
    r->audio = -1;
    r->audioTime = AV_NOPTS_VALUE;
    PCRemuxerResult result = PCRemuxerUnsupported;

    uint8_t *buffer = av_malloc(64 * 1024);
    r->io = avio_alloc_context(buffer, 64 * 1024, 0, r, readBytes, NULL, seekBytes);
    r->input = avformat_alloc_context();
    r->audioParameters = avcodec_parameters_alloc();
    if (!r->io || !r->input || !r->audioParameters) goto failed;
    r->input->pb = r->io;
    r->input->interrupt_callback = (AVIOInterruptCB){shouldStop, r};
    // Enough to recognise the sound, without downloading much before playback.
    r->input->probesize = 4 * 1024 * 1024;
    r->input->max_analyze_duration = 3 * AV_TIME_BASE;
    if (avformat_open_input(&r->input, NULL, av_find_input_format("matroska"), NULL) < 0) goto failed;
    if (avformat_find_stream_info(r->input, NULL) < 0) goto failed;

    r->video = av_find_best_stream(r->input, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (r->video < 0 || !canShow(r->input->streams[r->video]->codecpar)) goto failed;
    AVStream *video = r->input->streams[r->video];
    AVRational rate = av_guess_frame_rate(r->input, video, NULL);
    if (rate.num <= 0 || rate.den <= 0) rate = (AVRational){24, 1};
    // Pictures can be stored up to a few places away from where they are shown.
    r->delay = av_rescale_q(FFMAX(video->codecpar->video_delay, 4), av_inv_q(rate), videoBase);

    r->audio = chooseSound(r->input, language);
    if (r->audio >= 0) {
        AVStream *audio = r->input->streams[r->audio];
        if (canCopySound(audio->codecpar->codec_id)) {
            if (avcodec_parameters_copy(r->audioParameters, audio->codecpar) < 0) goto failed;
        } else if (!startConverting(r, audio)) {
            goto failed;
        }
        if (r->audioParameters->sample_rate <= 0) goto failed;
        r->audioBase = (AVRational){1, r->audioParameters->sample_rate};
    }
    for (int i = 0; i < (int)r->input->nb_streams; i++) {
        if (i != r->video && i != r->audio) r->input->streams[i]->discard = AVDISCARD_ALL;
    }
    if ((result = findStarts(r)) != PCRemuxerOK) goto failed;

    // Making the first segment also makes the header, and proves the rest can be made.
    uint8_t *data;
    size_t length;
    if ((result = PCRemuxerCopySegment(r, 0, &data, &length)) != PCRemuxerOK) goto failed;
    free(data);
    *remuxer = r;
    return PCRemuxerOK;
failed:
    if (r->readFailed) result = PCRemuxerReadFailed;
    PCRemuxerClose(r);
    return result;
}

void PCRemuxerClose(PCRemuxer *r) {
    if (!r) return;
    removeFirst(&r->videoQueue, r->videoQueue.count);
    removeFirst(&r->audioQueue, r->audioQueue.count);
    free(r->videoQueue.items);
    free(r->audioQueue.items);
    avcodec_free_context(&r->decoder);
    avcodec_free_context(&r->encoder);
    swr_free(&r->resampler);
    if (r->samples) av_audio_fifo_free(r->samples);
    av_frame_free(&r->frame);
    avcodec_parameters_free(&r->audioParameters);
    avformat_close_input(&r->input);
    if (r->io) av_freep(&r->io->buffer);
    avio_context_free(&r->io);
    free(r->starts);
    free(r->header);
    free(r);
}

int PCRemuxerSegmentCount(const PCRemuxer *r) { return r->count; }

double PCRemuxerSegmentDuration(const PCRemuxer *r, int index) {
    return (r->starts[index + 1] - r->starts[index]) * av_q2d(r->input->streams[r->video]->time_base);
}
