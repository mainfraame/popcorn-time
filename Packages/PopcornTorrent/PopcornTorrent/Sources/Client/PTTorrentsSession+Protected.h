//
//  Header.h
//  
//
//  Created by Alexandru Tudose on 27.09.2022.
//

#import "PTTorrentsSession.h"
#import "PTTorrentStreamer.h"
#import <libtorrent/torrent.hpp>

@interface PTTorrentsSession()

- (libtorrent::torrent_handle)addTorrent:(PTTorrentStreamer *)torrentStreamer params:(libtorrent::add_torrent_params)torrentParams error:(NSError **)error;
- (void)removeTorrent:(PTTorrentStreamer *)torrentStreamer;
/// Also deletes `path` once the engine has finished writing to it.
- (void)removeTorrent:(PTTorrentStreamer *)torrentStreamer deletingPath:(NSString *)path;
- (BOOL)tryToResumeTorrentParams:(libtorrent::add_torrent_params *)torrentParams atPath:(NSString *)directory;

- (PTTorrentStreamer *)torrentStreamerForTorrentHandle:(libtorrent::torrent_handle)torrentHandle;

@end
