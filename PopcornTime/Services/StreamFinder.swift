import Foundation

/// Finds torrents for a movie on Emberglow and ranks them, healthiest first.
///
/// Emberglow answers with plain JSON. Results are sorted by seeders. The player
/// loads the first through `StreamingResourceLoader`, and moves down the list when one can't play.
struct StreamFinder: Sendable {
    var fetch: @Sendable (URL) async throws -> Data = { url in
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// The best copy, or nil when there is none.
    func stream(for title: Title, runtime: Int?) async throws -> Stream? {
        try await streams(for: title, runtime: runtime).first
    }

    /// Returns an empty list only when the search worked and nothing qualified. Throws when
    /// the request or the answer is bad, so the detail page can say what happened.
    /// `runtime` is unused; the finder keeps the signature the detail page already calls.
    func streams(for title: Title, runtime: Int?) async throws -> [Stream] {
        // The player shows one file, and a show has no single file to pick.
        guard title.id.kind == .movie else { return [] }
        // The year sharpens the search when TMDB has one; without it the name alone works.
        var query = title.name
        if let year = title.year, !year.isEmpty { query += " \(year)" }
        guard let url = URL(string: "https://search.emberglow.tech/search"),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "category", value: "2000"),
        ]
        guard let searchURL = components.url else { throw URLError(.badURL) }

        // Files that can't be played or converted come last, however popular. Then most seeders
        // first; ties fall back to size so the pick is stable.
        let data = try await fetch(searchURL)
        let results = try JSONDecoder().decode(EmberglowSearch.self, from: data).results.compactMap(\.result)
        var seen: Set<String> = []
        return results
            .filter { $0.isUsable && ReleaseName($0.title).matches(title) }
            .sorted { rank($0) > rank($1) }
            // The same torrent can be listed twice, and trying it again wouldn't help.
            .filter { seen.insert($0.infohash.lowercased()).inserted }
            .compactMap { result in
                guard let streamURL = URL(string: "popcorn://\(result.infohash)") else { return nil }
                let names = names(of: result)
                return Stream(url: streamURL,
                              infohash: result.infohash,
                              fileName: displayName(from: result.magnet) ?? result.title,
                              seeders: result.seeders,
                              leechers: result.peers,
                              // Some indexes answer 0 when they don't know.
                              size: result.size.flatMap { $0 > 0 ? $0 : nil },
                              quality: names.lazy.compactMap(\.quality).first,
                              fileType: names.lazy.compactMap(\.fileType).first)
            }
    }

    /// Many names leave out the format, so only a name that admits to a bad one loses out.
    private func rank(_ result: EmberglowSearch.Result) -> (Int, Int, Int64) {
        let unplayable = names(of: result).flatMap(\.words).contains { ["avi", "webm"].contains($0) }
        return (unplayable ? 0 : 1, result.seeders, result.size ?? 0)
    }

    /// The real file name comes first, because it says more about the file.
    private func names(of result: EmberglowSearch.Result) -> [ReleaseName] {
        [displayName(from: result.magnet), result.title].compactMap { $0.map(ReleaseName.init) }
    }

    /// The `dn` parameter of a magnet usually holds the real file name, which is
    /// what the streamer's file picker and the loader compare against.
    private func displayName(from magnet: String?) -> String? {
        guard let magnet else { return nil }
        return URLComponents(string: magnet)?.queryItems?.first { $0.name == "dn" }?.value
    }
}

/// One search answer from Emberglow. Unknown keys are ignored.
private struct EmberglowSearch: Decodable {
    let results: [Row]

    /// Wraps each row so one malformed result doesn't discard the whole search.
    struct Row: Decodable {
        let result: Result?
        init(from decoder: Decoder) throws { result = try? Result(from: decoder) }
    }

    struct Result: Decodable {
        let title: String
        let infohash: String
        let magnet: String?
        let seeders: Int
        /// The people still downloading. Seeders are not included.
        let peers: Int?
        let size: Int64?

        /// Someone must be sharing it, and the infohash goes into a URL and a magnet, so only plain letters and digits pass.
        var isUsable: Bool {
            seeders > 0 && !infohash.isEmpty && infohash.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
    }
}

/// A torrent name split into words, such as "Example.Story.1925.1080p".
struct ReleaseName {
    let words: [String]

    /// Words that describe the copy, so the movie's name has ended when one appears.
    private static let tags: Set<String> = [
        "4k", "uhd", "hdr", "bluray", "blu", "bdrip", "brrip", "web", "webrip", "webdl", "hdtv", "dvdrip", "dvd",
        "x264", "x265", "h264", "h265", "hevc", "mp4", "m4v", "mkv", "avi",
        "extended", "remastered", "restored", "unrated", "uncut", "theatrical", "directors", "imax", "proper", "repack",
    ]

    init(_ name: String) {
        words = name
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacing("&", with: " and ")
            .replacing(/['’]/, with: "")
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    var fileType: String? {
        words.last { ["mp4", "m4v", "mkv", "avi", "webm"].contains($0) }?.uppercased()
    }

    var quality: String? {
        if let lines = words.last(where: { $0.wholeMatch(of: /\d{3,4}[pi]/) != nil }) { return lines }
        return words.contains { $0 == "4k" || $0 == "uhd" } ? "4K" : nil
    }

    /// The name must come first, followed by nothing, the right year or a tag.
    /// That keeps out sequels and longer names that merely start the same way.
    func matches(_ title: Title) -> Bool {
        let name = ReleaseName(title.name).words
        guard !name.isEmpty, words.starts(with: name) else { return false }
        guard let next = words.dropFirst(name.count).first else { return true }
        if let found = Int(next), (1880...2100).contains(found) {
            // Release years differ between countries, so one year off still counts.
            guard let year = title.year.flatMap({ Int($0) }) else { return true }
            return abs(found - year) <= 1
        }
        return Self.tags.contains(next) || next.wholeMatch(of: /\d{3,4}[pi]/) != nil
    }
}