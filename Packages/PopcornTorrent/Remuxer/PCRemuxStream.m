//
//  PCRemuxStream.m
//

#import "PCRemuxStream.h"
#import "PCRemuxer.h"

#import <GCDWebServer.h>
#import <GCDWebServerDataResponse.h>
#import <GCDWebServerErrorResponse.h>
#import <stdatomic.h>

/// Each read is a request to the torrent, so small ones are served from one larger chunk.
static NSInteger const chunkSize = 256 * 1024;
/// Players sometimes ask twice. More than this would waste memory, since a segment can be tens of megabytes.
static NSUInteger const segmentsKept = 2;

@implementation PCRemuxStream {
    int64_t _size;
    NSString *_language;
    PCRemuxStreamRead _read;
    GCDWebServer *_server;
    atomic_bool _stopped;
    void (^_failure)(BOOL);

    // Everything below is only used on this queue.
    dispatch_queue_t _queue;
    PCRemuxer *_remuxer;
    NSData *_chunk;
    int64_t _chunkOffset;
    NSMutableArray<NSNumber *> *_recent;
    NSMutableDictionary<NSNumber *, NSData *> *_segments;
}

static int readSource(void *context, int64_t offset, uint8_t *buffer, int size) {
    return [(__bridge PCRemuxStream *)context readAt:offset into:buffer size:size];
}

- (instancetype)initWithSize:(int64_t)size language:(NSString *)language read:(PCRemuxStreamRead)read {
    if (self = [super init]) {
        _size = size;
        _language = [language copy];
        _read = [read copy];
        _queue = dispatch_queue_create("popcorn.remux", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        _recent = [NSMutableArray array];
        _segments = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)dealloc {
    PCRemuxerClose(_remuxer);
}

- (void)startWithReady:(void (^)(NSURL *))ready failure:(void (^)(BOOL))failure {
    _failure = [failure copy];
    dispatch_async(_queue, ^{
        PCRemuxerResult result = PCRemuxerOpen(&self->_remuxer, readSource, (__bridge void *)self, self->_size, self->_language.UTF8String);
        if (result != PCRemuxerOK) {
            [self failWith:result];
            return;
        }
        NSData *playlist = [self playlist];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (atomic_load(&self->_stopped)) return;
            NSURL *url = [self serve:playlist];
            if (url) ready(url);
            else [self failWith:PCRemuxerReadFailed];
        });
    });
}

- (void)stop {
    atomic_store(&_stopped, true);
    _failure = nil;
    if (_server.isRunning) [_server stop];
    [_server removeAllHandlers];
    _server = nil;
}

- (void)failWith:(PCRemuxerResult)result {
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^failure)(BOOL) = self->_failure;
        self->_failure = nil;
        if (failure) failure(result == PCRemuxerUnsupported);
    });
}

- (int)readAt:(int64_t)offset into:(uint8_t *)buffer size:(int)size {
    if (atomic_load(&_stopped)) return -1;
    if (!_chunk || offset < _chunkOffset || offset >= _chunkOffset + (int64_t)_chunk.length) {
        _chunk = _read(offset, (NSInteger)MIN((int64_t)chunkSize, _size - offset));
        _chunkOffset = offset;
        if (!_chunk.length) {
            _chunk = nil;
            return -1;
        }
    }
    NSUInteger start = (NSUInteger)(offset - _chunkOffset);
    NSUInteger count = MIN((NSUInteger)size, _chunk.length - start);
    [_chunk getBytes:buffer range:NSMakeRange(start, count)];
    return (int)count;
}

- (NSData *)playlist {
    int count = PCRemuxerSegmentCount(_remuxer);
    double longest = 1;
    NSMutableString *list = [NSMutableString string];
    for (int i = 0; i < count; i++) {
        double duration = PCRemuxerSegmentDuration(_remuxer, i);
        longest = MAX(longest, duration);
        [list appendFormat:@"#EXTINF:%.6f,\n%d.m4s\n", duration, i];
    }
    NSString *header = [NSString stringWithFormat:@"#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:%.0f\n#EXT-X-PLAYLIST-TYPE:VOD\n"
                        "#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"header.mp4\"\n", ceil(longest)];
    return [[NSString stringWithFormat:@"%@%@#EXT-X-ENDLIST\n", header, list] dataUsingEncoding:NSUTF8StringEncoding];
}

/// Nil when the segment can't be made, which has then been reported.
- (NSData *)segment:(int)index {
    if (atomic_load(&_stopped)) return nil;
    NSData *segment = _segments[@(index)];
    if (segment) return segment;
    // Freed first, so the new one doesn't add to them.
    while (_recent.count >= segmentsKept) {
        [_segments removeObjectForKey:_recent.firstObject];
        [_recent removeObjectAtIndex:0];
    }
    uint8_t *bytes;
    size_t size;
    PCRemuxerResult result = PCRemuxerCopySegment(_remuxer, index, &bytes, &size);
    if (result != PCRemuxerOK) {
        [self failWith:result];
        return nil;
    }
    segment = [NSData dataWithBytesNoCopy:bytes length:size freeWhenDone:YES];
    _segments[@(index)] = segment;
    [_recent addObject:@(index)];
    return segment;
}

- (NSURL *)serve:(NSData *)playlist {
    [GCDWebServer setLogLevel:3];
    _server = [[GCDWebServer alloc] init];
    dispatch_queue_t queue = _queue;
    __weak PCRemuxStream *weakSelf = self;
    [_server addHandlerForMethod:@"GET" path:@"/movie.m3u8" requestClass:[GCDWebServerRequest class] processBlock:^(__kindof GCDWebServerRequest *request) {
        return [GCDWebServerDataResponse responseWithData:playlist contentType:@"application/vnd.apple.mpegurl"];
    }];
    [_server addHandlerForMethod:@"GET" pathRegex:@"^/(header\\.mp4|[0-9]+\\.m4s)$" requestClass:[GCDWebServerRequest class]
               asyncProcessBlock:^(__kindof GCDWebServerRequest *request, GCDWebServerCompletionBlock completion) {
        dispatch_async(queue, ^{
            NSString *name = request.path.lastPathComponent;
            PCRemuxStream *stream = weakSelf;
            NSData *data = nil;
            if ([name isEqual:@"header.mp4"]) {
                uint8_t *bytes;
                size_t size;
                if (stream && PCRemuxerCopyHeader(stream->_remuxer, &bytes, &size) == PCRemuxerOK) {
                    data = [NSData dataWithBytesNoCopy:bytes length:size freeWhenDone:YES];
                }
            } else {
                data = [stream segment:name.intValue];
            }
            completion(data ? [GCDWebServerDataResponse responseWithData:data contentType:@"video/mp4"]
                            : [GCDWebServerErrorResponse responseWithStatusCode:503]);
        });
    }];
    // A fixed port, so the address still works after the app has been in the background.
    for (NSInteger port = 50350; port < 50370; port++) {
        NSDictionary *options = @{GCDWebServerOption_Port: @(port), GCDWebServerOption_BindToLocalhost: @YES};
        if ([_server startWithOptions:options error:nil]) {
            return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%ld/movie.m3u8", (long)port]];
        }
    }
    return nil;
}

@end
