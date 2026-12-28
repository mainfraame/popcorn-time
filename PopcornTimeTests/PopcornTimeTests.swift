import Foundation
import Testing
@testable import PopcornTime

/// A client that answers from `body` instead of the network.
private func client(token: String = "test", status: Int = 200, body: @escaping @Sendable (URLRequest) -> String) -> CatalogClient {
    CatalogClient(token: token) { request in
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body(request).utf8), response)
    }
}

private let movies = """
{"page":1,"results":[{"id":1,"title":"Example","overview":"","poster_path":"/p.jpg","backdrop_path":null,
"release_date":"2025-03-01","vote_average":7.25,"genre_ids":[18]}]}
"""

private let details = """
{"id":1,"runtime":139,"overview":"About it.","external_ids":{"wikidata_id":"Q1"},"genres":[{"id":18,"name":"Drama"}],
"credits":{"cast":[{"name":"A"},{"name":"B"},{"name":"C"},{"name":"D"},{"name":"E"}]},
"watch/providers":{"results":{
"US":{"link":"x","rent":[{"logo_path":"/l.jpg","provider_id":2,"provider_name":"Renter","display_priority":1}],
"flatrate":[{"logo_path":"/s.jpg","provider_id":3,"provider_name":"Streamer","display_priority":1}]},
"GB":{"link":"x","buy":[{"logo_path":null,"provider_id":4,"provider_name":"Seller","display_priority":1}]}}}}
"""

@MainActor
struct PopcornTimeTests {
    @Test func asksForTrendingTitlesWithTheToken() async throws {
        _ = try await client { request in
            #expect(request.url?.path == "/3/trending/tv/week")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
            return movies
        }.top(.tv)
    }

    @Test func readsMoviesAndDropsRepeats() async throws {
        // Both pages return the same movie.
        let titles = try await client { _ in movies }.top(.movie)
        #expect(titles.count == 1)
        let title = try #require(titles.first)
        #expect(title.name == "Example")
        #expect(title.year == "2025")
        #expect(title.score == 7.25)
        #expect(title.overview == nil)
        #expect(title.posterURL?.absoluteString == "https://image.tmdb.org/t/p/w500/p.jpg")
        #expect(title.backdropURL == nil)
    }

    @Test func readsShowsAndSkipsMalformedOnes() async throws {
        let body = #"{"results":[{"id":1},{"id":2,"name":"Good","first_air_date":"2024-01-01","vote_average":0}]}"#
        let titles = try await client { _ in body }.top(.tv)
        #expect(titles.map(\.name) == ["Good"])
        #expect(titles.first?.year == "2024")
        #expect(titles.first?.score == nil)
    }

    @Test func readsDetailsForTheRegion() async throws {
        let id = Title.ID(kind: .movie, number: 1)
        let us = try await client { request in
            #expect(request.url?.path == "/3/movie/1")
            return details
        }.details(for: id, region: "US")
        #expect(us.length == "2h 19m")
        #expect(us.genres == ["Drama"])
        #expect(us.overview == "About it.")
        #expect(us.wikidataID == "Q1")
        #expect(us.cast == ["A", "B", "C", "D"])
        #expect(us.watchOptions.map(\.name) == ["Stream", "Rent"])
        #expect(us.watchOptions.first?.services.first?.name == "Streamer")

        let gb = try await client { _ in details }.details(for: id, region: "GB")
        #expect(gb.watchOptions.map(\.name) == ["Buy"])
        let fr = try await client { _ in details }.details(for: id, region: "FR")
        #expect(fr.watchOptions.isEmpty)
    }

    @Test(arguments: [
        (["Netflix", "Netflix Standard with Ads"], ["Netflix"]),
        (["HBO Max Amazon Channel", "HBO Max"], ["HBO Max"]),
        (["Amazon Prime Video", "Hulu", "Amazon Prime Video with Ads"], ["Amazon Prime Video", "Hulu"]),
        (["Paramount Plus Premium", "Paramount+ Amazon Channel", "Paramount Plus Essential", "Paramount+ Roku Premium Channel"],
         ["Paramount Plus Premium"]),
        (["Peacock Premium", "Peacock Premium Plus"], ["Peacock Premium"]),
        (["YouTube", "YouTube TV", "Apple TV", "Apple TV Store"], ["YouTube", "YouTube TV", "Apple TV", "Apple TV Store"]),
    ])
    func listsEachServiceOnce(names: [String], expected: [String]) async throws {
        let list = names.enumerated().map { #"{"provider_id":\#($0.offset),"provider_name":"\#($0.element)"}"# }.joined(separator: ",")
        let body = #"{"watch/providers":{"results":{"US":{"flatrate":[\#(list)],"rent":[\#(list)],"buy":[\#(list)]}}}}"#
        let details = try await client { _ in body }.details(for: Title.ID(kind: .movie, number: 1), region: "US")
        #expect(details.watchOptions.map(\.name) == ["Stream", "Rent or Buy"])
        #expect(details.watchOptions.first?.services.map(\.name) == expected)
    }

    @Test func explainsTokenProblems() async {
        await #expect(throws: CatalogError.missingToken) {
            try await client(token: "") { _ in movies }.top(.movie)
        }
        await #expect(throws: CatalogError.rejectedToken) {
            try await client(status: 401) { _ in "{}" }.top(.movie)
        }
    }

    @Test func fallsBackToTheSavedListWhenThrottled() async throws {
        let client = CatalogClient(token: "test") { request in
            let isSaved = request.cachePolicy == .returnCacheDataDontLoad
            let response = HTTPURLResponse(url: request.url!, statusCode: isSaved ? 200 : 429, httpVersion: nil, headerFields: nil)!
            return (Data(movies.utf8), response)
        }
        #expect(try await client.top(.movie).count == 1)
    }

    @Test func oneFailedShelfLeavesTheOtherLoaded() async {
        let model = HomeModel(client: client { $0.url!.path.contains("/tv/") ? "oops" : movies })
        await model.load()
        guard case .failed = model.shelf(.tv) else {
            Issue.record("Expected the TV shelf to fail")
            return
        }
        #expect(model.firstTitle?.name == "Example")
    }
}
