//
//  PTStreamWindow.hpp
//
//  Popcorn Time: downloads only what the player is about to need, and frees what it has finished with.
//

#pragma once

#include <chrono>
#include <vector>

#include <libtorrent/torrent_handle.hpp>
#include "PTMemoryStorage.hpp"

namespace popcorn {

/// Works out which pieces to download from where the player is reading.
/// Players often read two places in turn, such as the index at the end and the start of the video,
/// so each place gets a share of the window until it goes quiet.
class StreamWindow {
public:
    using Time = std::chrono::steady_clock::time_point;

    /// Fewer pieces than this can't hold two places and still leave room for ones already watched.
    static constexpr int minimumBudget = 6;

    StreamWindow(int lastPiece, int budget);

    void read(int piece, Time now);

    /// Most urgent first.
    std::vector<int> wanted() const;

private:
    struct Place {
        int piece;
        Time lastRead;
    };

    int share(std::size_t places) const;

    int const _lastPiece;
    int const _ahead;
    std::vector<Place> _places; // newest first
};

/// Applies a `StreamWindow` to a torrent and keeps its `PieceCache` within a budget.
class MemoryWindow {
public:
    /// `startup` lists the pieces that were requested before playback began.
    MemoryWindow(lt::torrent_handle torrent, std::shared_ptr<PieceCache> cache,
                 int lastPiece, int pieceLength, std::int64_t budget, std::vector<int> startup);

    /// Call before each read, and again while waiting for one.
    void willRead(int piece);

    /// Frees the pieces that were used longest ago, leaving room for the ones on their way.
    void trim();

    std::shared_ptr<PieceCache> const cache;
    std::uint64_t const epoch;

private:
    void apply(std::vector<int> const &wanted);
    void trimLocked();

    std::mutex _mutex;
    lt::torrent_handle const _torrent;
    int const _pieceLength;
    std::int64_t const _budget;
    StreamWindow _window;
    std::vector<int> _requested;
};

}
