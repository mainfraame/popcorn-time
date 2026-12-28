import Foundation
import Synchronization
import Testing
@testable import PopcornTime

private func title(_ number: Int) -> Title {
    Title(id: Title.ID(kind: .movie, number: number), name: "Movie \(number)")
}

private func client(_ body: @escaping @Sendable (URLRequest) throws -> String) -> CatalogClient {
    CatalogClient(token: "test") { request in
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(try body(request).utf8), response)
    }
}

private func query(_ name: String, in request: URLRequest) -> String? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

@MainActor struct PosterGridModelTests {
    @Test func loadsPagesInOrderAndDropsRepeats() async {
        let model = PosterGridModel { page in
            TitlePage(titles: page == 1 ? [title(1), title(2)] : [title(2), title(3)], isLast: page == 2)
        }
        await model.loadFirstPage()
        #expect(model.titles.map(\.id.number) == [1, 2])
        await model.loadFirstPage()
        #expect(model.titles.count == 2)
        await model.loadMore()
        #expect(model.titles.map(\.id.number) == [1, 2, 3])
        #expect(model.isComplete)
        await model.loadMore()
        #expect(model.titles.count == 3)
    }

    @Test func readsOnPastAPageWithNothingNew() async {
        let model = PosterGridModel { page in
            TitlePage(titles: page == 3 ? [title(1)] : [], isLast: page == 3)
        }
        await model.loadFirstPage()
        #expect(model.titles.count == 1)
    }

    @Test func aFailedPageKeepsTheOthersAndCanBeRetried() async {
        let fails = Mutex(true)
        let model = PosterGridModel { page in
            if page == 2, fails.withLock({ $0 }) { throw URLError(.timedOut) }
            return TitlePage(titles: [title(page)], isLast: page == 2)
        }
        await model.loadFirstPage()
        await model.loadMore()
        #expect(model.problem != nil)
        #expect(model.titles.count == 1)
        fails.withLock { $0 = false }
        await model.loadMore()
        #expect(model.problem == nil)
        #expect(model.titles.map(\.id.number) == [1, 2])
    }
}

@MainActor struct SearchTests {
    @Test func findsMoviesAndShowsButNotPeople() async throws {
        let page = try await client { request in
            #expect(request.url?.path == "/3/search/multi")
            #expect(query("query", in: request) == "tom & jerry")
            #expect(query("page", in: request) == "2")
            return #"""
            {"page":2,"total_pages":3,"results":[{"id":1,"media_type":"movie","title":"A"},
            {"id":1,"media_type":"tv","name":"B"},{"id":3,"media_type":"person","name":"C"}]}
            """#
        }.search("tom & jerry", page: 2)
        #expect(page.titles.map(\.name) == ["A", "B"])
        #expect(page.titles.map(\.id.kind) == [.movie, .tv])
        #expect(!page.isLast)
    }

    @Test func knowsTheLastPage() async throws {
        let client = client { _ in #"{"page":3,"total_pages":3,"results":[]}"# }
        #expect(try await client.trending(.movie, page: 3).isLast)
    }

    @Test(arguments: [
        (.movie, .original, "trending/movie/week", nil), (.movie, .name, "discover/movie", "title.asc"),
        (.tv, .name, "discover/tv", "name.asc"), (.tv, .rating, "discover/tv", "vote_average.desc"),
        (.movie, .newest, "discover/movie", "primary_release_date.desc"),
    ] as [(MediaKind, TitleSort, String, String?)])
    func asksForTheChosenOrder(kind: MediaKind, sort: TitleSort, path: String, order: String?) async throws {
        _ = try await client { request in
            #expect(request.url?.path == "/3/\(path)")
            #expect(query("sort_by", in: request) == order)
            #expect(query("page", in: request) == "4")
            #expect(query("primary_release_date.lte", in: request) == (sort == .newest ? "2001-09-09" : nil))
            return #"{"results":[]}"#
        }.titles(kind, by: sort, page: 4, today: Date(timeIntervalSince1970: 1_000_000_000))
    }

    @Test func aShelfHoldsThirtyTitles() async throws {
        let titles = try await client { request in
            let page = Int(query("page", in: request)!)!
            let rows = (1...20).map { #"{"id":\#(page * 100 + $0),"title":"A"}"# }
            return #"{"results":[\#(rows.joined(separator: ","))]}"#
        }.top(.movie)
        #expect(titles.count == 30)
    }

    @Test func searchesForTheTypedTextOnce() async {
        let requests = Mutex(0)
        let model = SearchModel(client: client { request in
            requests.withLock { $0 += 1 }
            return #"{"page":1,"total_pages":1,"results":[{"id":1,"media_type":"movie","title":"\#(query("query", in: request)!)"}]}"#
        }, delay: .zero)
        await model.search()
        #expect(model.results == nil)

        model.text = " Example "
        await model.search()
        #expect(model.results?.titles.map(\.name) == ["Example"])
        // Coming back from a title runs it again with the same text.
        await model.search()
        #expect(requests.withLock { $0 } == 1)

        model.text = ""
        await model.search()
        #expect(model.results == nil)
    }

    @Test func typingOnSkipsTheOlderSearch() async {
        let model = SearchModel(client: client { _ in
            Issue.record("A cancelled search must not reach the network")
            return "{}"
        }, delay: .seconds(30))
        model.text = "Exa"
        let task = Task { await model.search() }
        task.cancel()
        await task.value
        #expect(model.results == nil)
    }
}
