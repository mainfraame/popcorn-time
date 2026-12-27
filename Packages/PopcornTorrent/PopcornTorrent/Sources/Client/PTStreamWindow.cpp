//
//  PTStreamWindow.cpp
//

#include "PTStreamWindow.hpp"

#include <algorithm>
#include <set>

namespace popcorn {

namespace {
    auto const quietTime = std::chrono::seconds(10);
    std::size_t const maxPlaces = 3;
    int const deadlineStepMillis = 200;

    bool contains(std::vector<int> const &pieces, int piece) {
        return std::find(pieces.begin(), pieces.end(), piece) != pieces.end();
    }
}

StreamWindow::StreamWindow(int lastPiece, int budget)
    : _lastPiece(lastPiece), _ahead(std::max(budget, minimumBudget) * 2 / 3) {}

int StreamWindow::share(std::size_t places) const {
    return std::max(2, _ahead / int(std::max(places, std::size_t(1))));
}

void StreamWindow::read(int piece, Time now) {
    // The closest place at or just before this piece has moved here. Anything else is a seek.
    int const reach = share(_places.size());
    auto closest = _places.end();
    for (auto it = _places.begin(); it != _places.end(); ++it) {
        if (piece < it->piece || piece > it->piece + reach) continue;
        if (closest == _places.end() || it->piece > closest->piece) closest = it;
    }
    if (closest != _places.end()) _places.erase(closest);

    _places.erase(std::remove_if(_places.begin(), _places.end(), [&](Place const &place) {
        return place.piece == piece || now - place.lastRead > quietTime;
    }), _places.end());
    _places.insert(_places.begin(), Place{piece, now});
    if (_places.size() > maxPlaces) _places.resize(maxPlaces, Place{piece, now});
}

std::vector<int> StreamWindow::wanted() const {
    std::vector<int> result;
    int const count = share(_places.size());
    for (int i = 0; i < count; ++i) {
        for (Place const &place : _places) {
            int const piece = place.piece + i;
            if (piece <= _lastPiece && !contains(result, piece)) result.push_back(piece);
        }
    }
    return result;
}

MemoryWindow::MemoryWindow(lt::torrent_handle torrent, std::shared_ptr<PieceCache> cache,
                           int lastPiece, int pieceLength, std::int64_t budget, std::vector<int> startup)
    : cache(cache), epoch(cache->epoch()), _torrent(torrent), _pieceLength(pieceLength), _budget(budget),
      _window(lastPiece, int(budget / pieceLength)), _requested(std::move(startup)) {}

void MemoryWindow::willRead(int piece) {
    std::lock_guard<std::mutex> lock(_mutex);
    // After a stop, the same torrent may already belong to another stream.
    if (cache->epoch() != epoch) return;
    try {
        cache->touch(lt::piece_index_t(piece));
        _window.read(piece, std::chrono::steady_clock::now());
        auto const wanted = _window.wanted();
        // Places read in turn change the order but not the set, which isn't worth another round of requests.
        if (std::set<int>(wanted.begin(), wanted.end()) != std::set<int>(_requested.begin(), _requested.end())) {
            apply(wanted);
            trimLocked();
        }
    } catch (std::exception const &) {
        // The torrent is gone. The read itself reports that.
    }
}

void MemoryWindow::apply(std::vector<int> const &wanted) {
    std::vector<int> dropped;
    for (int piece : _requested) {
        if (!contains(wanted, piece) && !cache->isComplete(lt::piece_index_t(piece))) dropped.push_back(piece);
    }
    if (!dropped.empty()) {
        // A half-downloaded piece can't be freed, so let it finish. It can be freed after that.
        std::vector<lt::partial_piece_info> downloading;
        _torrent.get_download_queue(downloading);
        for (int piece : dropped) {
            bool const hasStarted = std::any_of(downloading.begin(), downloading.end(), [&](lt::partial_piece_info const &info) {
                return info.piece_index == lt::piece_index_t(piece);
            });
            _torrent.reset_piece_deadline(lt::piece_index_t(piece));
            _torrent.piece_priority(lt::piece_index_t(piece), hasStarted ? lt::low_priority : lt::dont_download);
        }
    }

    int deadline = 0;
    for (int piece : wanted) {
        // This also raises the priority.
        if (!contains(_requested, piece)) _torrent.set_piece_deadline(lt::piece_index_t(piece), deadline);
        deadline += deadlineStepMillis;
    }
    _requested = wanted;
}

void MemoryWindow::trim() {
    std::lock_guard<std::mutex> lock(_mutex);
    if (cache->epoch() != epoch) return;
    try {
        trimLocked();
    } catch (std::exception const &) {}
}

void MemoryWindow::trimLocked() {
    std::int64_t limit = _budget;
    for (int piece : _requested) {
        if (!cache->contains(lt::piece_index_t(piece))) limit -= _pieceLength;
    }
    if (cache->byteCount() <= limit) return;

    for (lt::piece_index_t piece : cache->completePieces()) {
        if (contains(_requested, static_cast<int>(piece))) continue;
        // In this order, so it isn't downloaded again until it is wanted. It refuses a piece that is
        // still being checked, and freeing that would leave libtorrent believing it is here.
        _torrent.piece_priority(piece, lt::dont_download);
        if (_torrent.forget_piece(piece)) cache->drop(piece);
        if (cache->byteCount() <= limit) return;
    }
}

}
