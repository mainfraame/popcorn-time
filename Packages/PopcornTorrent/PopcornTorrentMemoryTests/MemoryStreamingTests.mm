//
//  MemoryStreamingTests.mm
//
//  Popcorn Time: streams from a seeder on this machine, so no outside peers are needed.
//

#import <XCTest/XCTest.h>
#import <objc/runtime.h>
#import <atomic>
#import <thread>
#import <libtorrent/create_torrent.hpp>
#import <libtorrent/hasher.hpp>
#import <libtorrent/torrent_status.hpp>
#import <libtorrent/peer_info.hpp>
#import <libtorrent/alert_types.hpp>
#import "PTTorrentStreamer+Protected.h"

static int const pieceSize = 256 * 1024;

// libtorrent's own checks make it about ten times slower, mostly in uTP, so those runs use TCP.
#if TORRENT_USE_ASSERTS
static NSUInteger const megabytesToStream = 16, megabytesInLongVideo = 24, megabytesToKeep = 4;
#else
static NSUInteger const megabytesToStream = 48, megabytesInLongVideo = 96, megabytesToKeep = 16;
#endif

@interface MemoryStreamingTests : XCTestCase
@end

@implementation MemoryStreamingTests {
    NSString *_folder;
    NSString *_torrentPath;
    NSString *_magnet;
    BOOL _sharesDetails;
    NSData *_video;
    std::unique_ptr<lt::session> _seeder;
}

- (void)setUp {
    self.continueAfterFailure = NO;
    _folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:_folder withIntermediateDirectories:YES attributes:nil error:nil];
}

- (void)tearDown {
    if (_seeder && self.testRun.failureCount > 0) {
        std::vector<lt::alert *> alerts;
        _seeder->pop_alerts(&alerts);
        for (auto const *alert : alerts) NSLog(@"seeder: %s", alert->message().c_str());
    }
    _seeder.reset();
    [NSFileManager.defaultManager removeItemAtPath:_folder error:nil];
}

/// Shares a new random video, slowly enough that seeking happens before the download ends.
- (void)seedVideoOfSize:(NSUInteger)size bytesPerSecond:(int)rate {
    NSMutableData *video = [NSMutableData dataWithLength:size];
    arc4random_buf(video.mutableBytes, size);
    _video = video;
    [video writeToFile:[_folder stringByAppendingPathComponent:@"video.mp4"] atomically:YES];

    lt::file_storage files;
    files.add_file("video.mp4", (int64_t)size);
    lt::create_torrent creator(files, pieceSize);
    // Private keeps it away from public peer lookups, but then peers won't send its details to a magnet.
    creator.set_priv(!_sharesDetails);
    lt::set_piece_hashes(creator, _folder.UTF8String);
    std::vector<char> encoded;
    lt::bencode(std::back_inserter(encoded), creator.generate());
    _torrentPath = [_folder stringByAppendingPathComponent:@"video.torrent"];
    [[NSData dataWithBytes:encoded.data() length:encoded.size()] writeToFile:_torrentPath atomically:YES];
    std::string const hash = lt::torrent_info(std::string(_torrentPath.UTF8String)).info_hash().to_string();
    NSMutableString *magnet = [NSMutableString stringWithString:@"magnet:?xt=urn:btih:"];
    for (char c : hash) [magnet appendFormat:@"%02x", (unsigned char)c];
    _magnet = magnet;
    [self startSeederWithBytesPerSecond:rate];
}

/// Uses a new port each time. libtorrent waits a minute before it retries a peer that went away.
- (void)startSeederWithBytesPerSecond:(int)rate {
    lt::settings_pack settings;
    settings.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    settings.set_bool(lt::settings_pack::enable_dht, false);
    settings.set_bool(lt::settings_pack::enable_lsd, false);
    settings.set_bool(lt::settings_pack::enable_upnp, false);
    settings.set_bool(lt::settings_pack::enable_natpmp, false);
    settings.set_int(lt::settings_pack::alert_mask, lt::alert_category::connect | lt::alert_category::error | lt::alert_category::peer);
    _seeder = std::make_unique<lt::session>(settings);
    lt::add_torrent_params params;
    params.ti = std::make_shared<lt::torrent_info>(std::string(_torrentPath.UTF8String));
    params.save_path = _folder.UTF8String;
    auto handle = _seeder->add_torrent(params);
    if (rate > 0) handle.set_upload_limit(rate);
    for (int i = 0; i < 200 && !handle.status().is_seeding; i++) usleep(50000);
    XCTAssertTrue(handle.status().is_seeding);
}

/// Every peer in these tests has the same address, which libtorrent normally treats as one peer.
- (void)allowOnlyLocalPeersFor:(PTTorrentStreamer *)streamer {
    Ivar ivar = class_getInstanceVariable(PTTorrentsSession.class, "_session");
    auto base = (__bridge void *)streamer.session;
    auto session = *reinterpret_cast<lt::session **>(static_cast<char *>(base) + ivar_getOffset(ivar));
    lt::settings_pack settings;
    settings.set_bool(lt::settings_pack::allow_multiple_connections_per_ip, true);
    settings.set_bool(lt::settings_pack::enable_dht, false);
    settings.set_bool(lt::settings_pack::enable_lsd, false);
#if TORRENT_USE_ASSERTS
    settings.set_bool(lt::settings_pack::enable_outgoing_utp, false);
    settings.set_bool(lt::settings_pack::enable_incoming_utp, false);
#endif
    session->apply_settings(settings);
}

/// Starts the streamer, points it at the seeder and waits until it can play.
- (NSURL *)play:(PTTorrentStreamer *)streamer {
    return [self play:streamer from:_torrentPath];
}

- (NSURL *)play:(PTTorrentStreamer *)streamer from:(NSString *)source {
    XCTestExpectation *ready = [self expectationWithDescription:@"ready to play"];
    __block NSURL *result = nil;
    [self allowOnlyLocalPeersFor:streamer];
    [streamer startStreamingFromMultiTorrentFileOrMagnetLink:source progress:^(PTTorrentStatus status) {
    } readyToPlay:^(NSURL *url, NSURL *path) {
        result = url;
        [ready fulfill];
    } failure:^(NSError *error) {
        XCTFail(@"%@", error);
        [ready fulfill];
    } selectFileToStream:^int(NSArray<NSString *> *names, NSArray<NSNumber *> *sizes) { return 0; }];
    streamer.torrentHandle.connect_peer(lt::tcp::endpoint(boost::asio::ip::make_address("127.0.0.1"), _seeder->listen_port()));
    if ([XCTWaiter waitForExpectations:@[ready] timeout:20] != XCTWaiterResultCompleted) {
        auto status = streamer.torrentHandle.status();
        XCTFail(@"never ready: state %d, paused %d, peers %d, known peers %d, done %lld, error %s", int(status.state),
                bool(status.flags & lt::torrent_flags::paused), status.num_peers, status.list_peers, status.total_done,
                status.errc.message().c_str());
        std::vector<lt::peer_info> peers;
        streamer.torrentHandle.get_peer_info(peers);
        for (auto const &peer : peers) NSLog(@"peer port %d, seed %d", peer.ip.port(), bool(peer.flags & lt::peer_info::seed));
    }
    NSURLComponents *components = [NSURLComponents componentsWithURL:result resolvingAgainstBaseURL:NO];
    components.host = @"127.0.0.1";
    return components.URL;
}

- (XCTestExpectation *)get:(NSURL *)url range:(NSString *)range then:(void (^)(NSHTTPURLResponse *, NSData *, NSError *))check {
    XCTestExpectation *done = [self expectationWithDescription:range ?: @"whole file"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    if (range) [request setValue:range forHTTPHeaderField:@"Range"];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        check((NSHTTPURLResponse *)response, data, error);
        [done fulfill];
    }] resume];
    return done;
}

- (XCTestExpectation *)expect:(NSURL *)url start:(NSUInteger)start length:(NSUInteger)length {
    NSString *range = [NSString stringWithFormat:@"bytes=%lu-%lu", start, start + length - 1];
    NSData *expected = [_video subdataWithRange:NSMakeRange(start, length)];
    NSString *header = [NSString stringWithFormat:@"bytes %lu-%lu/%lu", start, start + length - 1, _video.length];
    return [self get:url range:range then:^(NSHTTPURLResponse *response, NSData *data, NSError *error) {
        XCTAssertNil(error);
        XCTAssertEqual(response.statusCode, 206);
        XCTAssertEqualObjects([response valueForHTTPHeaderField:@"Content-Range"], header);
        XCTAssertTrue([data isEqualToData:expected], @"wrong bytes for %@", range);
    }];
}

- (void)testStreamsFromMemoryWithoutTouchingTheDisk {
    [self seedVideoOfSize:megabytesToStream * 1024 * 1024 bytesPerSecond:6 * 1024 * 1024];
    PTTorrentStreamer *streamer = [[PTTorrentStreamer alloc] init];
    streamer.storesInMemory = YES;
    NSURL *url = [self play:streamer];
    NSString *savePath = streamer.savePath;
    XCTAssertFalse(streamer.torrentHandle.status().is_seeding, @"seeking has to happen before the download ends");

    // The start, a seek across piece boundaries and the end, all at once.
    NSUInteger middle = _video.length / 10 * 7 + 12345;
    // Only the first pieces and the last one, and nothing at random.
    XCTAssertLessThanOrEqual(streamer.torrentHandle.status().num_pieces, 20);
    XCTAssertFalse(streamer.torrentHandle.have_piece(lt::piece_index_t(int(middle / pieceSize))));
    [self waitForExpectations:@[
        [self expect:url start:0 length:256 * 1024],
        [self expect:url start:middle length:3 * pieceSize],
        [self expect:url start:_video.length - 1000 length:1000],
    ] timeout:30];

    NSData *tail = [_video subdataWithRange:NSMakeRange(_video.length - 500, 500)];
    [self waitForExpectations:@[
        [self get:url range:@"bytes=-500" then:^(NSHTTPURLResponse *response, NSData *data, NSError *error) {
            XCTAssertEqual(response.statusCode, 206);
            XCTAssertTrue([data isEqualToData:tail]);
        }],
        [self get:url range:[NSString stringWithFormat:@"bytes=%lu-", _video.length] then:^(NSHTTPURLResponse *response, NSData *data, NSError *error) {
            XCTAssertEqual(response.statusCode, 416);
        }],
        [self get:url range:nil then:^(NSHTTPURLResponse *response, NSData *data, NSError *error) {
            XCTAssertEqual(response.statusCode, 200);
            XCTAssertTrue([data isEqualToData:self->_video]);
        }],
    ] timeout:30];

    auto storage = dynamic_cast<popcorn::MemoryStorage *>(streamer.torrentHandle.get_storage_impl());
    XCTAssertTrue(storage != nullptr);
    auto cache = storage->cache;
    XCTAssertEqual(cache->byteCount(), (int64_t)_video.length);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:savePath]);

    [streamer cancelStreamingAndDeleteData:YES];
    XCTAssertEqual(cache->byteCount(), 0);
    usleep(1000000); // time for any late write
    XCTAssertEqual(cache->byteCount(), 0);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:savePath]);
}

- (void)testTorrentFileCanBeCancelledAndPlayedAgain {
    [self cancelAndPlayAgainUsingMagnet:NO];
}

/// The app only uses magnets, where the storage doesn't exist until a peer has sent the details.
- (void)testMagnetCanBeCancelledAndPlayedAgain {
    [self cancelAndPlayAgainUsingMagnet:YES];
}

- (void)cancelAndPlayAgainUsingMagnet:(BOOL)usesMagnet {
    _sharesDetails = usesMagnet;
    [self seedVideoOfSize:32 * 1024 * 1024 bytesPerSecond:3 * 1024 * 1024];
    PTTorrentStreamer *first = [[PTTorrentStreamer alloc] init];
    first.storesInMemory = YES;
    NSString *source = usesMagnet ? _magnet : _torrentPath;
    NSURL *url = [self play:first from:source];

    // Without a seeder this piece can never arrive.
    _seeder->pause();
    auto pieces = first.torrentHandle.status(lt::torrent_handle::query_pieces).pieces;
    XCTAssertEqual(pieces.count(), 4, @"three at the start and the last one");
    NSUInteger missing = _video.length / 10 * 8;
    XCTAssertFalse(first.torrentHandle.have_piece(lt::piece_index_t(int(missing / pieceSize))));
    XCTestExpectation *ended = [self get:url range:[NSString stringWithFormat:@"bytes=%lu-%lu", missing, missing + 999] then:^(NSHTTPURLResponse *response, NSData *data, NSError *error) {
        XCTAssertNotNil(error);
    }];
    usleep(500000);
    [first cancelStreamingAndDeleteData:YES];
    [self waitForExpectations:@[ended] timeout:5];

    [self startSeederWithBytesPerSecond:3 * 1024 * 1024];
    PTTorrentStreamer *second = [[PTTorrentStreamer alloc] init];
    second.storesInMemory = YES;
    url = [self play:second from:source];
    [self waitForExpectations:@[
        [self expect:url start:0 length:pieceSize],
        [self expect:url start:missing length:pieceSize],
    ] timeout:30];
    [second cancelStreamingAndDeleteData:YES];
}

/// Reads the way the app does, a small range at a time.
- (void)read:(NSURL *)url from:(NSUInteger)start to:(NSUInteger)end {
    for (NSUInteger offset = start; offset < end && self.testRun.failureCount == 0; offset += 256 * 1024) {
        [self waitForExpectations:@[[self expect:url start:offset length:MIN(256 * 1024, end - offset)]] timeout:30];
    }
}

- (void)testLongVideoStaysWithinItsLimitAndCanSeekBackToFreedParts {
    [self seedVideoOfSize:megabytesInLongVideo * 1024 * 1024 bytesPerSecond:0];
    long long const limit = megabytesToKeep * 1024 * 1024;
    PTTorrentStreamer *streamer = [[PTTorrentStreamer alloc] init];
    streamer.storesInMemory = YES;
    streamer.memoryLimit = limit;
    __block NSURL *url = [self play:streamer];
    auto cache = dynamic_cast<popcorn::MemoryStorage *>(streamer.torrentHandle.get_storage_impl())->cache;

    // Someone else downloads from us, and keeps asking for pieces that get freed.
    lt::settings_pack settings;
    settings.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    settings.set_bool(lt::settings_pack::enable_dht, false);
    settings.set_bool(lt::settings_pack::enable_lsd, false);
    settings.set_bool(lt::settings_pack::enable_upnp, false);
    settings.set_bool(lt::settings_pack::enable_natpmp, false);
    lt::session other(settings);
    lt::add_torrent_params params;
    params.ti = std::make_shared<lt::torrent_info>(std::string(_torrentPath.UTF8String));
    params.save_path = [_folder stringByAppendingPathComponent:@"other"].UTF8String;
    auto otherHandle = other.add_torrent(params);
    otherHandle.set_download_limit(512 * 1024); // slow, so what we send it waits in line
    streamer.torrentHandle.connect_peer(lt::tcp::endpoint(boost::asio::ip::make_address("127.0.0.1"), other.listen_port()));

    std::atomic<bool> isWatching{true};
    std::atomic<int64_t> peak{0};
    std::thread watcher([&] {
        while (isWatching) {
            peak = std::max(peak.load(), cache->byteCount());
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        }
    });
    self.continueAfterFailure = YES; // the watcher has to be joined

    [self read:url from:0 to:_video.length];
    XCTAssertFalse(streamer.torrentHandle.have_piece(lt::piece_index_t(0)), @"the start should have been freed");
    XCTAssertFalse(cache->contains(lt::piece_index_t(0)));

    // Back to a freed part, then two places in turn.
    [self read:url from:0 to:4 * 1024 * 1024];
    NSUInteger middle = _video.length / 2;
    for (NSUInteger i = 0; i < 16; i++) {
        NSUInteger step = i * 256 * 1024;
        [self read:url from:4 * 1024 * 1024 + step to:4 * 1024 * 1024 + step + 1000];
        [self read:url from:middle + step to:middle + step + 1000];
    }

    auto status = streamer.torrentHandle.status();
    XCTAssertFalse(bool(status.flags & lt::torrent_flags::paused));
    XCTAssertFalse(status.is_finished);
    XCTAssertGreaterThanOrEqual(status.num_seeds, 1, @"the seeder should stay connected");
    XCTAssertGreaterThan(otherHandle.status().total_done, 0);
    isWatching = false;
    watcher.join();
    NSLog(@"peak memory: %lld of %lld", peak.load(), limit);
    // Pieces that were half done when the window moved are allowed to finish.
    XCTAssertLessThanOrEqual(peak.load(), limit + 8 * pieceSize);
    XCTAssertGreaterThan(peak.load(), limit / 2);
    [streamer cancelStreamingAndDeleteData:YES];
}

- (void)testWindowFollowsThePlayer {
    using Pieces = std::vector<int>;
    auto const now = std::chrono::steady_clock::now();
    popcorn::StreamWindow window(100, 12); // 8 ahead
    XCTAssertTrue(window.wanted().empty());
    window.read(10, now);
    XCTAssertTrue(window.wanted() == (Pieces{10, 11, 12, 13, 14, 15, 16, 17}));
    window.read(11, now);
    XCTAssertTrue(window.wanted() == (Pieces{11, 12, 13, 14, 15, 16, 17, 18}));
    window.read(99, now); // two places share it, and it stops at the last piece
    XCTAssertTrue(window.wanted() == (Pieces{99, 11, 100, 12, 13, 14}));
    window.read(12, now + std::chrono::seconds(11)); // the other place went quiet
    XCTAssertTrue(window.wanted() == (Pieces{12, 13, 14, 15, 16, 17, 18, 19}));
}

- (void)testDiskStreamingStillWritesTheFile {
    [self seedVideoOfSize:32 * 1024 * 1024 bytesPerSecond:0];
    PTTorrentStreamer *streamer = [[PTTorrentStreamer alloc] init];
    NSURL *url = [self play:streamer];
    [self waitForExpectations:@[[self expect:url start:0 length:pieceSize]] timeout:30];
    NSString *path = [streamer.savePath stringByAppendingPathComponent:@"video.mp4"];
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:path]);
    [streamer cancelStreamingAndDeleteData:YES];
}

- (void)testCacheOnlyServesCompleteAndCorrectPieces {
    using Result = popcorn::PieceCache::ReadResult;
    int const block = lt::default_block_size;
    std::vector<char> good(std::size_t(block * 2), 'a'), bad(std::size_t(block * 2), 'b'), out(10);
    auto const hash = lt::hasher(good.data(), int(good.size())).final();
    lt::piece_index_t const piece(3);
    popcorn::PieceCache cache;
    cache.open();
    auto const epoch = cache.epoch();
    auto write = [&](std::vector<char> &from, int offset) {
        lt::iovec_t buf(from.data() + offset, block);
        cache.write(buf, piece, offset, block * 2);
    };
    auto read = [&] { return cache.readVerified(out.data(), piece, 5, 10, hash, epoch, std::chrono::milliseconds(0)); };

    lt::iovec_t raw(out.data(), 10);
    XCTAssertEqual(cache.read(raw, piece, 0), -1);
    XCTAssertTrue(read() == Result::notReady);
    write(bad, 0);
    XCTAssertEqual(cache.read(raw, piece, 0), 10);
    XCTAssertEqual(cache.read(raw, piece, block), -1); // this block isn't here yet
    XCTAssertTrue(read() == Result::notReady);
    write(good, block);
    XCTAssertTrue(read() == Result::notReady); // complete, but fails its check
    write(good, 0);
    XCTAssertTrue(read() == Result::ok);
    XCTAssertEqual(out[0], 'a');

    cache.close();
    XCTAssertTrue(read() == Result::closed);
    write(good, 0);
    XCTAssertEqual(cache.byteCount(), 0);
}

@end
