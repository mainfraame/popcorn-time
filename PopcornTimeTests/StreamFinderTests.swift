import Foundation
import Testing
@testable import PopcornTime

private func movie(_ year: String? = "1925", kind: MediaKind = .movie) -> Title {
    Title(id: Title.ID(kind: kind, number: 1), name: "Example: A Story", year: year)
}

/// Answers like Emberglow: one envelope with a `results` array.
private func finder(_ json: String) -> StreamFinder {
    StreamFinder(fetch: { _ in Data(json.utf8) })
}

private func result(title: String, infohash: String, seeders: Int, size: Int = 1_000_000, magnet: String? = nil) -> String {
    let magnetJSON = magnet.map { "\"\($0)\"" } ?? "null"
    return #"{"title":"\#(title)","infohash":"\#(infohash)","magnet":\#(magnetJSON),"seeders":\#(seeders),"size":\#(size)}"#
}

struct StreamFinderTests {
    @Test func picksTheHealthiestResult() async throws {
        let json = #"{"query":"Example","count":2,"results":[\#(result(title: "Example A Story 1925 720p", infohash: "aaa", seeders: 3)),\#(result(title: "Example A Story 1925 1080p", infohash: "bbb", seeders: 42))]}"#
        let stream = try await finder(json).stream(for: movie(), runtime: 60)
        #expect(stream?.infohash == "bbb")
        #expect(stream?.url.absoluteString == "popcorn://bbb")
    }

    @Test func prefersLargerSizeWhenSeedersTie() async throws {
        let json = #"{"count":2,"results":[\#(result(title: "Example A Story 1925 720p", infohash: "aaa", seeders: 5, size: 100)),\#(result(title: "Example A Story 1925 1080p", infohash: "bbb", seeders: 5, size: 900))]}"#
        let stream = try await finder(json).stream(for: movie(), runtime: 60)
        #expect(stream?.infohash == "bbb")
    }

    @Test func fileNameComesFromTheMagnetDisplayName() async throws {
        let magnet = "magnet:?xt=urn:btih:ccc&dn=Example.Story.1080p.mkv"
        let json = #"{"count":1,"results":[\#(result(title: "Example A Story 1925 720p", infohash: "ccc", seeders: 1, magnet: magnet))]}"#
        let stream = try await finder(json).stream(for: movie(), runtime: nil)
        #expect(stream?.fileName == "Example.Story.1080p.mkv")
    }

    @Test func skipsResultsWithoutInfohash() async throws {
        let json = #"{"count":2,"results":[\#(result(title: "Example A Story 1925 720p", infohash: "", seeders: 99)),\#(result(title: "Example A Story 1925 1080p", infohash: "ddd", seeders: 1))]}"#
        let stream = try await finder(json).stream(for: movie(), runtime: 60)
        #expect(stream?.infohash == "ddd")
    }

    @Test func returnsNilWhenNothingMatches() async throws {
        #expect(try await finder(#"{"count":0,"results":[]}"#).stream(for: movie(), runtime: 60) == nil)
    }

    @Test func throwsWhenTheSearchFails() async {
        let finder = StreamFinder(fetch: { _ in throw URLError(.notConnectedToInternet) })
        await #expect(throws: URLError.self) {
            _ = try await finder.stream(for: movie(), runtime: 60)
        }
    }

    @Test func throwsWhenTheAnswerIsMalformed() async {
        await #expect(throws: DecodingError.self) {
            _ = try await finder("not json").stream(for: movie(), runtime: 60)
        }
    }

    @Test(arguments: [
        "Example.A.Story.1925.1080p.BluRay", "Example - A Story (1926)", "example a story 720p", "Éxample: A Story",
        "Example A Story Remastered 1925",
    ])
    func acceptsTheSameMovie(name: String) {
        #expect(ReleaseName(name).matches(movie()))
    }

    @Test(arguments: [
        "Another Movie 1925 1080p", "Example A Story 2 1925", "Example A Story 1984 1080p", "Example 1925",
        "Example A Story Returns 1925", "",
    ])
    func rejectsOtherMovies(name: String) {
        #expect(!ReleaseName(name).matches(movie()))
    }

    @Test func aPopularWrongMovieDoesNotWin() async throws {
        let json = #"{"results":[\#(result(title: "Another Movie 1925", infohash: "aaa", seeders: 900)),\#(result(title: "Example A Story 1925", infohash: "bbb", seeders: 2))]}"#
        #expect(try await finder(json).stream(for: movie(), runtime: nil)?.infohash == "bbb")
    }

    @Test func oneMalformedResultLeavesTheOthers() async throws {
        let json = #"{"results":[{"title":"Example A Story 1925"},\#(result(title: "Example A Story 1925", infohash: "bbb", seeders: 2))]}"#
        #expect(try await finder(json).stream(for: movie(), runtime: nil)?.infohash == "bbb")
    }

    @Test(arguments: [("a b/<c>", 5), ("aaa&tr=x", 5), ("aaa", 0)])
    func skipsBadInfohashesAndUnsharedTorrents(infohash: String, seeders: Int) async throws {
        let json = #"{"results":[\#(result(title: "Example A Story 1925", infohash: infohash, seeders: seeders))]}"#
        #expect(try await finder(json).stream(for: movie(), runtime: nil) == nil)
    }

    @Test func doesNotSearchForShows() async throws {
        let finder = StreamFinder(fetch: { _ in throw URLError(.unknown) })
        #expect(try await finder.stream(for: movie(kind: .tv), runtime: nil) == nil)
    }

    @Test func prefersAFileThePlayerCanOpen() async throws {
        let json = #"{"results":[\#(result(title: "Example A Story 1925 1080p", infohash: "aaa", seeders: 900, magnet: "magnet:?xt=urn:btih:aaa&dn=Example.A.Story.avi")),\#(result(title: "Example A Story 1925 MP4", infohash: "bbb", seeders: 2))]}"#
        #expect(try await finder(json).stream(for: movie(), runtime: nil)?.infohash == "bbb")
    }

    @Test func keepsTheCountsAndSize() async throws {
        let json = #"{"results":[{"title":"Example A Story 1925","infohash":"aaa","seeders":120,"peers":100,"size":1610612736}]}"#
        let stream = try await finder(json).stream(for: movie(), runtime: nil)
        #expect(stream?.seeders == 120)
        #expect(stream?.leechers == 100)
        #expect(stream?.size == 1_610_612_736)
    }

    @Test(arguments: [
        ("Example.A.Story.1925.1080p.BluRay.mp4", "1080p", "MP4"), ("Example A Story 1925 4K MKV", "4K", "MKV"),
        ("Example A Story 1925 2160p UHD", "2160p", nil), ("Example A Story 1925", nil, nil),
    ] as [(String, String?, String?)])
    func readsTheQualityAndFileType(name: String, quality: String?, fileType: String?) {
        #expect(ReleaseName(name).quality == quality)
        #expect(ReleaseName(name).fileType == fileType)
    }

    @Test func missingCountsAndSizeStayUnknown() async throws {
        let json = #"{"results":[{"title":"Example A Story 1925","infohash":"aaa","seeders":1,"size":0}]}"#
        let stream = try await finder(json).stream(for: movie(), runtime: nil)
        #expect(stream?.leechers == nil)
        #expect(stream?.size == nil)
    }

    @Test func ranksAnMKVLikeAnyOther() async throws {
        let json = #"{"results":[\#(result(title: "Example A Story 1925 MP4", infohash: "aaa", seeders: 2)),\#(result(title: "Example A Story 1925 MKV", infohash: "bbb", seeders: 900))]}"#
        #expect(try await finder(json).stream(for: movie(), runtime: nil)?.infohash == "bbb")
    }

    @Test func listsEveryCopyInTheOrderToTryThem() async throws {
        let rows = [
            result(title: "Example A Story 1925 avi", infohash: "aaa", seeders: 900),
            result(title: "Example A Story 1925 720p", infohash: "bbb", seeders: 2),
            result(title: "Example A Story 1925 1080p", infohash: "ccc", seeders: 40),
            result(title: "Example A Story 1925", infohash: "CCC", seeders: 40, size: 1),
        ]
        let streams = try await finder(#"{"results":[\#(rows.joined(separator: ","))]}"#).streams(for: movie(), runtime: nil)
        #expect(streams.map(\.infohash) == ["ccc", "bbb", "aaa"])
    }
}
