//
//  PCRemuxer.h
//
//  Rewraps a Matroska video as short MP4 segments, entirely in memory. The picture is copied as it is.
//  Sound that AVPlayer can't decode, such as DTS, is converted to Dolby Digital.
//

#pragma once

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PCRemuxer PCRemuxer;

typedef enum {
    PCRemuxerOK = 0,
    /// The file will never play here, for example because of its video format.
    PCRemuxerUnsupported = -1,
    /// A read failed. The file itself may be fine.
    PCRemuxerReadFailed = -2,
} PCRemuxerResult;

/// Returns the number of bytes read, 0 at the end of the file, or a negative number when the read failed.
typedef int (*PCRemuxerRead)(void *context, int64_t offset, uint8_t *buffer, int size);

/// Reads the header and the seek index. `language` is a three-letter code such as "eng", or NULL.
/// Not safe to use from two threads at once.
PCRemuxerResult PCRemuxerOpen(PCRemuxer **remuxer, PCRemuxerRead read, void *context, int64_t size, const char *language);
void PCRemuxerClose(PCRemuxer *remuxer);

int PCRemuxerSegmentCount(const PCRemuxer *remuxer);
/// In seconds.
double PCRemuxerSegmentDuration(const PCRemuxer *remuxer, int index);

/// The part every segment needs first. Free the data with `free`.
PCRemuxerResult PCRemuxerCopyHeader(PCRemuxer *remuxer, uint8_t **data, size_t *size);
/// Asking for segments in order is cheap. Any other order makes it seek. Free the data with `free`.
PCRemuxerResult PCRemuxerCopySegment(PCRemuxer *remuxer, int index, uint8_t **data, size_t *size);

#ifdef __cplusplus
}
#endif
