//
//  PTMemoryStorage.hpp
//
//  Popcorn Time: keeps a torrent's pieces in RAM, so streaming never writes the video to disk.
//

#pragma once

#include <condition_variable>
#include <chrono>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <vector>

#include <libtorrent/storage.hpp>
#include <libtorrent/storage_defs.hpp>
#include <libtorrent/sha1_hash.hpp>

namespace popcorn {

/// The pieces of one torrent. Shared by libtorrent's disk threads, which fill it,
/// and the web server, which reads from it.
class PieceCache {
public:
    enum class ReadResult { ok, notReady, closed };

    /// Starts empty and accepts writes.
    void open();

    /// Frees every piece, ignores later writes and ends every waiting read.
    /// A stopped torrent stays in the session, so its memory has to be released here.
    void close();

    /// Changes on every `close`, so a reader from before it can't pick up a later stream.
    std::uint64_t epoch() const;

    /// Bytes currently held.
    std::int64_t byteCount() const;

    int write(lt::span<lt::iovec_t const> bufs, lt::piece_index_t piece, int offset, int pieceSize);

    /// Whether any of the piece is here.
    bool contains(lt::piece_index_t piece) const;
    /// Whether every block has been written. It may still fail its check.
    bool isComplete(lt::piece_index_t piece) const;
    /// Complete pieces, starting with the one used longest ago.
    std::vector<lt::piece_index_t> completePieces() const;
    /// Marks a piece as just used.
    void touch(lt::piece_index_t piece);
    void drop(lt::piece_index_t piece);

    /// For libtorrent, which also reads pieces it hasn't checked yet.
    /// Returns -1 if any of the bytes are missing.
    int read(lt::span<lt::iovec_t const> bufs, lt::piece_index_t piece, int offset) const;

    /// For the player. Waits until the whole piece is here and matches `expected`.
    /// libtorrent can announce a piece before writing it, and can write one that fails its check.
    ReadResult readVerified(char *destination, lt::piece_index_t piece, int offset, int length,
                            lt::sha1_hash const &expected, std::uint64_t epoch,
                            std::chrono::milliseconds timeout);

private:
    struct Piece {
        std::vector<char> data;
        std::vector<bool> blocks;
        int missingBlocks = 0;
        /// Whether the current contents have been hashed, and the outcome.
        bool checked = false;
        bool verified = false;
        std::uint64_t lastUse = 0;
    };

    mutable std::mutex _mutex;
    std::condition_variable _changed;
    std::map<lt::piece_index_t, Piece> _pieces;
    std::int64_t _byteCount = 0;
    std::uint64_t _epoch = 0;
    std::uint64_t _useCount = 0;
    bool _isOpen = false;
};

/// Hands libtorrent a `PieceCache` in place of files.
struct MemoryStorage final : lt::storage_interface {
    explicit MemoryStorage(lt::file_storage const &files)
        : lt::storage_interface(files), cache(std::make_shared<PieceCache>()) {}

    std::shared_ptr<PieceCache> const cache;

    void initialize(lt::storage_error &) override { cache->open(); }
    int readv(lt::span<lt::iovec_t const> bufs, lt::piece_index_t piece, int offset,
              lt::open_mode_t, lt::storage_error &ec) override;
    int writev(lt::span<lt::iovec_t const> bufs, lt::piece_index_t piece, int offset,
               lt::open_mode_t, lt::storage_error &) override;

    // There are never files to find, so a recheck starts again from nothing.
    bool has_any_file(lt::storage_error &) override { return false; }
    bool verify_resume_data(lt::add_torrent_params const &,
                            lt::aux::vector<std::string, lt::file_index_t> const &,
                            lt::storage_error &) override { return false; }
    void set_file_priority(lt::aux::vector<lt::download_priority_t, lt::file_index_t> &,
                           lt::storage_error &) override {}
    lt::status_t move_storage(std::string const &, lt::move_flags_t, lt::storage_error &) override {
        return lt::status_t::no_error;
    }
    void release_files(lt::storage_error &) override {}
    void rename_file(lt::file_index_t, std::string const &, lt::storage_error &) override {}
    void delete_files(lt::remove_flags_t, lt::storage_error &) override { cache->close(); }
};

lt::storage_interface *memoryStorageConstructor(lt::storage_params const &params, lt::file_pool &);

}
