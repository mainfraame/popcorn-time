//
//  PCRemuxStream.h
//
//  Serves a Matroska video to AVPlayer as an HLS stream on this device, converting it as it plays.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns up to `length` bytes, or `nil` when they can't be read. Called on a background queue, and may block.
typedef NSData * _Nullable (^PCRemuxStreamRead)(int64_t offset, NSInteger length) NS_SWIFT_SENDABLE;

NS_SWIFT_SENDABLE
@interface PCRemuxStream : NSObject

/// `language` is the three-letter code of the sound to prefer.
- (instancetype)initWithSize:(int64_t)size language:(nullable NSString *)language read:(PCRemuxStreamRead)read NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Call on the main thread. `ready` gets the address to play. `failure` is called at most once, also if a
/// later part of the video fails; `unsupported` means that the video can never play here.
/// Both are called on the main queue, and neither after `stop`.
- (void)startWithReady:(void (^NS_SWIFT_SENDABLE)(NSURL *playlist))ready
               failure:(void (^NS_SWIFT_SENDABLE)(BOOL unsupported))failure;

/// Call on the main thread. A blocked `read` must be ended by its owner.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
