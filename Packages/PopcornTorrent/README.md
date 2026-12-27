> **Popcorn Time copy.** From https://github.com/alextud/PopcornTorrent, branch `v2_3`, commit `d331ae80f688454cfadc68e258b437ae80697787`.
> Changed so that stopping a torrent really stops it, deletes its files, and lets it be opened again.
> The changes are marked "Popcorn Time" in `PopcornTorrent/Sources/Client`.

# PopcornTorrent for tvOS and iOS

Torrent client for tvOS / iOS / macOS implemented with `libtorrent`.

![Platform](http://img.shields.io/badge/platform-macOS%20%7C%20iOS%20%7C%20tvOS-lightgrey.svg?style=flat)

## Requirements

- Xcode 12 or greater.

## Compile a new version

1. Open `Package.swift` with Xcode and build


## Dependecies

- boost: Version 1.82.0 (https://www.boost.org/users/download/)
- libtorrent: Version 1.2.19 (https://github.com/arvidn/libtorrent/tags)
- edit / run `update_boost.sh` or `update_torrent.sh` to update dependencies version
