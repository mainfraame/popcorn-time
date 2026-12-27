//
//  PTtorrentsSession.m
//  
//
//  Created by Alexandru Tudose on 21.09.2022.
//

#import <Foundation/Foundation.h>
#import "PTTorrentsSession.h"
#import "PTTorrentStreamer+Protected.h"
#import <libtorrent/session.hpp>
#import <libtorrent/torrent.hpp>
#import <libtorrent/alert.hpp>
#import <libtorrent/alert_types.hpp>
#import <libtorrent/bencode.hpp>
#import <libtorrent/write_resume_data.hpp>
#import <libtorrent/extensions/smart_ban.hpp>
#import <libtorrent/extensions/ut_metadata.hpp>
#include "libtorrent/hex.hpp" // to_hex


#if TARGET_OS_IOS || TARGET_OS_TV
#import <UIKit/UIApplication.h>
#endif

using namespace libtorrent;

#define ALERTS_LOOP_WAIT_MILLIS 500

@interface PTTorrentsSession () {
}

@property (nonatomic, strong) NSMutableDictionary<NSString *, PTTorrentStreamer *> *streamers; // hash Id as key
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *pathsToDelete; // hash Id as key, guarded by @synchronized
@property (nonatomic, strong, nullable) dispatch_queue_t alertsQueue;
@property (nonatomic, getter=isAlertsLoopActive) BOOL alertsLoopActive;


@end

@implementation PTTorrentsSession {
    libtorrent::session *_session;
}

+ (instancetype)sharedSession {
    static dispatch_once_t onceToken;
    static PTTorrentsSession *sharedSession;

    static id backgroundToken;
    static id activeToken;
    static NSDate *lastDate;

    dispatch_once(&onceToken, ^{
        sharedSession = [[PTTorrentsSession alloc] init];

        // FIX: torrents not starting after apple tv comes from sleep after a period of time
        // workaround to create a new torrent session on tv, after a period of time
        #if TARGET_OS_TV
        backgroundToken = [[NSNotificationCenter defaultCenter] addObserverForName: UIApplicationDidEnterBackgroundNotification
                                              object: nil
                                              queue: nil
                                              usingBlock:^(NSNotification *notification) {
                                                lastDate = [[NSDate alloc] init];
                                              }];

        double backgroundDuration = 5 * 60; // 5 minutes
        activeToken = [[NSNotificationCenter defaultCenter] addObserverForName: UIApplicationDidBecomeActiveNotification
                                              object: nil
                                              queue: nil
                                              usingBlock:^(NSNotification *notification) {
                                                if (lastDate && -[lastDate timeIntervalSinceNow] > backgroundDuration) {
                                                    sharedSession = [[PTTorrentsSession alloc] init];
                                                }
                                                lastDate = nil;
                                              }];
        #endif
    });

    return sharedSession;
}

- (instancetype)init {
    self.streamers = [@{} mutableCopy];
    self.pathsToDelete = [@{} mutableCopy];
    [self setupSession];
    [self setupAlertLoop];
    return self;
}

- (void)setupSession {
    _session = new session();
    settings_pack pack = default_settings();
    
    auto dht_nodes = pack.get_str(settings_pack::dht_bootstrap_nodes);
    dht_nodes += ",router.bittorrent.com:6881,router.utorrent.com:6881,router.bitcomet.com:6881,dht.transmissionbt.com:6881',dht.aelitis.com:6881,";
    pack.set_str(settings_pack::dht_bootstrap_nodes, dht_nodes);
    
    pack.set_str(settings_pack::listen_interfaces, "0.0.0.0:6881,[::]:6881");
    pack.set_int(settings_pack::max_retry_port_bind, 6889 - 6881);
    
    pack.set_int(settings_pack::alert_mask,
                 alert::status_notification |
                 alert::piece_progress_notification |
                 alert::storage_notification
                 //                 alert::all_categories
                 );
    
    pack.set_bool(settings_pack::listen_system_port_fallback, false);
    pack.set_int(settings_pack::suggest_mode, settings_pack::no_piece_suggestions);
    // libtorrent 1.1 enables UPnP & NAT-PMP by default
    // turn them off before `libt::session` ctor to avoid split second effects
    pack.set_bool(settings_pack::enable_upnp, false);
    pack.set_bool(settings_pack::enable_natpmp, false);
    pack.set_bool(settings_pack::upnp_ignore_nonrouters, true);
    pack.set_int(settings_pack::file_pool_size, 2);
    _session->apply_settings(pack);
    
    // Enabling plugins
    _session->add_extension(&lt::create_smart_ban_plugin);
    _session->add_extension(&lt::create_ut_metadata_plugin);
}

- (void)setupAlertLoop {
    self.alertsQueue = dispatch_queue_create("com.popcorntimetv.popcorntorrent.alerts", DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL);
    self.alertsLoopActive = YES;
    dispatch_async(self.alertsQueue, ^{
        [self alertsLoop];
    });
}

- (void)alertsLoop {
    @autoreleasepool {
        
        std::vector<alert *> deque;
        time_duration max_wait = milliseconds(ALERTS_LOOP_WAIT_MILLIS);
        
        while ([self isAlertsLoopActive]) {
            const alert *ptr = _session->wait_for_alert(max_wait);
            if (![self isAlertsLoopActive]) {
                break;
            }
            
            try {
                if (ptr != nullptr && _session != nullptr) {
                    _session->pop_alerts(&deque);
                    for (alert* alert : deque) {
                        switch (alert->type()) {
                            case metadata_received_alert::alert_type:
                                [self metadataReceivedAlert:((metadata_received_alert *)alert)->handle];
                                break;
                                
                            case piece_finished_alert::alert_type:
                                [self pieceFinishedAlert:((piece_finished_alert *)alert)->handle forPieceIndex:((piece_finished_alert *)alert)->piece_index];
                                break;
                                // In case the video file is already fully downloaded
                            case torrent_finished_alert::alert_type:
                                [self torrentFinishedAlert:((torrent_finished_alert *)alert)->handle];
                                break;
                            case torrent_paused_alert::alert_type:
                                [self torrentPausedAlert:((torrent_paused_alert *)alert)->handle];
                                break;
                            case save_resume_data_alert::alert_type: {
                                [self saveResumeDataWithAlert:(save_resume_data_alert *)alert];
                                break;
                            }
                            case file_error_alert::alert_type: {
                                [self fileErrorAlert:(file_error_alert *)alert];
                                break;
                            }
                            default:
                                break;
                        }
                    }
                    deque.clear();
                    deque.shrink_to_fit();
                }
            } catch (const std::exception& e) {
                NSLog(@"%s", e.what());
            }
        }
    }
}

- (NSString *)hashIDForTorrentHandle:(torrent_handle)th {
    NSString *hashId = [NSString stringWithCString:aux::to_hex(th.info_hash()).c_str() encoding:NSUTF8StringEncoding];
    return hashId;
}

- (PTTorrentStreamer *)torrentStreamerForTorrentHandle:(libtorrent::torrent_handle)torrentHandle {
    NSString *hashID = [self hashIDForTorrentHandle:torrentHandle];
    return self.streamers[hashID];
}

- (void)metadataReceivedAlert:(torrent_handle)th {
    NSString *hashID = [self hashIDForTorrentHandle:th];
    [self.streamers[hashID] metadataReceivedAlert:th];
}

- (void)pieceFinishedAlert:(torrent_handle)th forPieceIndex:(piece_index_t)index {
    NSString *hashID = [self hashIDForTorrentHandle:th];
    [self.streamers[hashID] pieceFinishedAlert:th forPieceIndex:index];
}

- (torrent_handle)addTorrent:(PTTorrentStreamer *)torrentStreamer params:(add_torrent_params)torrentParams error:(NSError **)error {
    // Popcorn Time: a stopped torrent stays in the session, paused, with its files deleted.
    // Only magnet links fill in `info_hash`. A torrent file carries its own.
    torrent_handle stopped = _session->find_torrent(torrentParams.ti ? torrentParams.ti->info_hash() : torrentParams.info_hash);
    BOOL isRestart = stopped.is_valid() && self.streamers[[self hashIDForTorrentHandle:stopped]] == nil;
    if (isRestart) {
        @synchronized (self.pathsToDelete) {
            [self.pathsToDelete removeObjectForKey:[self hashIDForTorrentHandle:stopped]];
        }
    }
    
    error_code ec_1;
    torrent_handle th = _session->add_torrent(torrentParams, ec_1);
    
    if (ec_1) {
        *error = [[NSError alloc] initWithDomain:@"com.popcorntimetv.popcorntorrent.error" code:-1 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithCString:ec_1.message().c_str() encoding:NSUTF8StringEncoding]}];
        return th;
    }
    
    // As early as possible, or it starts by downloading random parts of the video.
    if (torrentStreamer.storesInMemory) th.set_streaming_window(true);
    th.set_flags(libtorrent::torrent_flags::sequential_download);
    th.set_max_connections(60);
    th.set_max_uploads(10);
    
    NSString *hashId = [self hashIDForTorrentHandle:th];
    if (self.streamers[hashId] != nil) {
        *error = [[NSError alloc] initWithDomain:@"com.popcorntimetv.popcorntorrent.error" code:-2 userInfo:@{NSLocalizedDescriptionKey: @"Torrent already added (multiple files in same torrent not supported on same torrentsession)"}];
        return th;
    }
    
    self.streamers[hashId] = torrentStreamer;
    
    if (isRestart) {
        // It still believes it has the deleted pieces, so make it look at the disk again.
        th.force_recheck();
        th.set_flags(libtorrent::torrent_flags::auto_managed);
        th.resume();
    }
    
#if TARGET_OS_IOS
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIApplication sharedApplication].networkActivityIndicatorVisible = YES;
    });
#endif
    return th;
}

/// Popcorn Time: libtorrent posts this after its last write, so nothing recreates the files afterwards.
- (void)torrentPausedAlert:(torrent_handle)th {
    @synchronized (self.pathsToDelete) {
        NSString *hashID = [self hashIDForTorrentHandle:th];
        NSString *path = self.pathsToDelete[hashID];
        if (path == nil) return;
        [self.pathsToDelete removeObjectForKey:hashID];
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    }
}

- (void)torrentFinishedAlert:(torrent_handle)th {
    NSString *hashID = [self hashIDForTorrentHandle:th];
    [self.streamers[hashID] torrentFinishedAlert:th];
    [self removeTorrent:self.streamers[hashID]];
}

- (void)removeTorrent:(PTTorrentStreamer *)torrentStreamer {
    [self removeTorrent:torrentStreamer deletingPath:nil];
}

- (void)removeTorrent:(PTTorrentStreamer *)torrentStreamer deletingPath:(NSString *)path {
    if (!torrentStreamer.torrentHandle.is_valid()) {
        return;
    }
    
    auto torrent = torrentStreamer.torrentHandle;
    NSString *hashId = [self hashIDForTorrentHandle:torrent];
    if (!self.streamers[hashId]) {
        return;
    }
    
    self.streamers[hashId] = NULL;
    
    if (path != nil) {
        @synchronized (self.pathsToDelete) {
            self.pathsToDelete[hashId] = path;
        }
    } else {
        // Pieces held in memory can't be resumed later.
        if (!torrentStreamer.storesInMemory && torrent.need_save_resume_data()) {
            torrent.save_resume_data();
        }
        torrent.flush_cache();
    }
    
    // Popcorn Time: libtorrent restarts paused torrents that are auto-managed, so clear that first.
    // Not calling remove_torrent, because it crashes when a peer lookup is still running.
    torrent.unset_flags(libtorrent::torrent_flags::auto_managed);
    torrent.pause();

#if TARGET_OS_IOS
    if (_session->get_torrents().empty()) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [UIApplication sharedApplication].networkActivityIndicatorVisible = NO;
        });
    }
#endif
}

- (void)fileErrorAlert:(file_error_alert *)alert {
    NSString *hashID = [self hashIDForTorrentHandle:alert->handle];
    // Someone asked for a piece that was just freed. They have been told it's gone.
    if (self.streamers[hashID].storesInMemory && alert->op == operation_t::file_read) return;
    
    NSString *description = [NSString stringWithFormat:@"%s", alert->message().c_str()];
    NSError *error = [[NSError alloc] initWithDomain:@"com.popcorntimetv.popcorntorrent.error" code:-4 userInfo:@{NSLocalizedDescriptionKey: description}];
    [self.streamers[hashID] handleTorrentError:error];
}

- (void)saveResumeDataWithAlert:(save_resume_data_alert *)alert {
    torrent_status st = alert->handle.status(torrent_handle::query_save_path
                                             | torrent_handle::query_name);
    NSString *directory =  [NSString stringWithUTF8String:(st.save_path + "/resumeData.fastresume").c_str()];
    NSString *hashID = [self hashIDForTorrentHandle:alert->handle];

    auto const buf = write_resume_data_buf(alert->params);
    std::string str(buf.begin(), buf.end());
    
    NSData *resumeDataFile = [[NSData alloc] initWithBytesNoCopy:(char *)str.c_str() length:str.size() freeWhenDone:false];
    NSAssert(resumeDataFile != nil, @"Resume data failed to be generated");
    [resumeDataFile writeToFile:[NSURL URLWithString:directory].relativePath atomically:NO];
}

- (BOOL)tryToResumeTorrentParams:(add_torrent_params *)torrentParams atPath:(NSString *)directory {
    NSData *resumeData = [NSData dataWithContentsOfFile:[directory stringByAppendingString:@"/resumeData.fastresume"] ];
    if (resumeData == nil) {
        return NO;
    }

    error_code ec;
    add_torrent_params resumeParams;

    unsigned long int len = resumeData.length;
    //read resume file
    std::vector<char> resumeVector((char *)resumeData.bytes, (char *)resumeData.bytes + len);
    resumeParams = read_resume_data(resumeVector, ec); //load it into the torrent
    if (ec) { 
        std::printf("  failed to load resume data: %s\n", ec.message().c_str());
        return NO;
    }

    *torrentParams = resumeParams;
    return YES;
}

@end
