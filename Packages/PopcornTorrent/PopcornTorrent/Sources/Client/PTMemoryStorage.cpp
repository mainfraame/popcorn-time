//
//  PTMemoryStorage.cpp
//

#include "PTMemoryStorage.hpp"

#include <algorithm>
#include <cstring>

#include <boost/asio/error.hpp>
#include <libtorrent/hasher.hpp>
#include <libtorrent/disk_interface.hpp>

namespace popcorn {

void PieceCache::open() {
    std::lock_guard<std::mutex> lock(_mutex);
    _pieces.clear();
    _byteCount = 0;
    _isOpen = true;
}

void PieceCache::close() {
    {
        std::lock_guard<std::mutex> lock(_mutex);
        _pieces.clear();
        _byteCount = 0;
        _isOpen = false;
        ++_epoch;
    }
    _changed.notify_all();
}

std::uint64_t PieceCache::epoch() const {
    std::lock_guard<std::mutex> lock(_mutex);
    return _epoch;
}

std::int64_t PieceCache::byteCount() const {
    std::lock_guard<std::mutex> lock(_mutex);
    return _byteCount;
}

int PieceCache::write(lt::span<lt::iovec_t const> bufs, lt::piece_index_t piece, int offset, int pieceSize) {
    int const start = offset;
    bool isComplete = false;
    {
        std::lock_guard<std::mutex> lock(_mutex);
        // Report success after closing, because an error would leave the stopped torrent in a failed state.
        if (!_isOpen) {
            int total = 0;
            for (auto const &buf : bufs) total += int(buf.size());
            return total;
        }

        Piece &entry = _pieces[piece];
        if (entry.data.empty()) {
            entry.data.resize(std::size_t(pieceSize));
            entry.missingBlocks = (pieceSize + lt::default_block_size - 1) / lt::default_block_size;
            entry.blocks.resize(std::size_t(entry.missingBlocks));
            _byteCount += pieceSize;
        }

        for (auto const &buf : bufs) {
            int const count = std::min(int(buf.size()), pieceSize - offset);
            if (count <= 0) break;
            std::memcpy(entry.data.data() + offset, buf.data(), std::size_t(count));
            offset += count;
        }

        // libtorrent always writes whole blocks.
        for (int position = start; position < offset; position += lt::default_block_size) {
            auto const block = std::size_t(position / lt::default_block_size);
            if (!entry.blocks[block]) {
                entry.blocks[block] = true;
                --entry.missingBlocks;
            }
        }
        entry.checked = false;
        entry.verified = false;
        entry.lastUse = ++_useCount;
        isComplete = entry.missingBlocks == 0;
    }
    if (isComplete) _changed.notify_all();
    return offset - start;
}

bool PieceCache::contains(lt::piece_index_t piece) const {
    std::lock_guard<std::mutex> lock(_mutex);
    return _pieces.count(piece) > 0;
}

bool PieceCache::isComplete(lt::piece_index_t piece) const {
    std::lock_guard<std::mutex> lock(_mutex);
    auto const found = _pieces.find(piece);
    return found != _pieces.end() && found->second.missingBlocks == 0;
}

std::vector<lt::piece_index_t> PieceCache::completePieces() const {
    std::lock_guard<std::mutex> lock(_mutex);
    std::vector<std::pair<std::uint64_t, lt::piece_index_t>> order;
    for (auto const &item : _pieces) {
        if (item.second.missingBlocks == 0) order.emplace_back(item.second.lastUse, item.first);
    }
    std::sort(order.begin(), order.end());
    std::vector<lt::piece_index_t> result;
    for (auto const &item : order) result.push_back(item.second);
    return result;
}

void PieceCache::touch(lt::piece_index_t piece) {
    std::lock_guard<std::mutex> lock(_mutex);
    auto const found = _pieces.find(piece);
    if (found != _pieces.end()) found->second.lastUse = ++_useCount;
}

void PieceCache::drop(lt::piece_index_t piece) {
    std::lock_guard<std::mutex> lock(_mutex);
    auto const found = _pieces.find(piece);
    if (found == _pieces.end()) return;
    _byteCount -= std::int64_t(found->second.data.size());
    _pieces.erase(found);
}

int PieceCache::read(lt::span<lt::iovec_t const> bufs, lt::piece_index_t piece, int offset) const {
    std::lock_guard<std::mutex> lock(_mutex);
    auto const found = _pieces.find(piece);
    if (found == _pieces.end()) return -1;
    Piece const &entry = found->second;

    int total = 0;
    for (auto const &buf : bufs) total += int(buf.size());
    if (offset < 0 || offset + total > int(entry.data.size())) return -1;
    if (entry.missingBlocks > 0 && total > 0) {
        int const last = (offset + total - 1) / lt::default_block_size;
        for (int block = offset / lt::default_block_size; block <= last; ++block) {
            if (!entry.blocks[std::size_t(block)]) return -1;
        }
    }

    for (auto const &buf : bufs) {
        std::memcpy(buf.data(), entry.data.data() + offset, std::size_t(buf.size()));
        offset += int(buf.size());
    }
    return total;
}

PieceCache::ReadResult PieceCache::readVerified(char *destination, lt::piece_index_t piece, int offset, int length,
                                                lt::sha1_hash const &expected, std::uint64_t epoch,
                                                std::chrono::milliseconds timeout) {
    auto const deadline = std::chrono::steady_clock::now() + timeout;
    std::unique_lock<std::mutex> lock(_mutex);
    while (true) {
        if (epoch != _epoch) return ReadResult::closed;

        auto const found = _pieces.find(piece);
        if (found != _pieces.end() && found->second.missingBlocks == 0) {
            Piece &entry = found->second;
            if (!entry.checked) {
                entry.verified = lt::hasher(entry.data.data(), int(entry.data.size())).final() == expected;
                entry.checked = true;
            }
            if (entry.verified) {
                if (offset < 0 || length < 0 || offset + length > int(entry.data.size())) return ReadResult::closed;
                std::memcpy(destination, entry.data.data() + offset, std::size_t(length));
                return ReadResult::ok;
            }
        }

        if (std::chrono::steady_clock::now() >= deadline) return ReadResult::notReady;
        _changed.wait_until(lock, deadline);
    }
}

int MemoryStorage::readv(lt::span<lt::iovec_t const> bufs, lt::piece_index_t piece, int offset,
                         lt::open_mode_t, lt::storage_error &ec) {
    int const count = cache->read(bufs, piece, offset);
    if (count < 0) {
        // Without an error, libtorrent would send whatever was in the buffer to other people.
        ec.ec = boost::asio::error::eof;
        ec.operation = lt::operation_t::file_read;
        ec.file(files().file_index_at_offset(
            std::int64_t(static_cast<int>(piece)) * files().piece_length() + offset));
    }
    return count;
}

int MemoryStorage::writev(lt::span<lt::iovec_t const> bufs, lt::piece_index_t piece, int offset,
                          lt::open_mode_t, lt::storage_error &) {
    return cache->write(bufs, piece, offset, files().piece_size(piece));
}

lt::storage_interface *memoryStorageConstructor(lt::storage_params const &params, lt::file_pool &) {
    return new MemoryStorage(params.files);
}

}
