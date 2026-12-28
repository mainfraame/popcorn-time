import Foundation
import Testing
@testable import PopcornTime

private func claims(_ values: [String: [(rank: String, value: String)]]) -> String {
    let properties = values.map { property, claims in
        let list = claims.map { #"{"rank":"\#($0.rank)","mainsnak":{"datavalue":{"value":"\#($0.value)"}}}"# }
        return #""\#(property)":[\#(list.joined(separator: ","))]"#
    }
    // Most claims on Wikidata aren't text, like this one.
    return #"{"entities":{"Q1":{"claims":{"P31":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q11424"}}}}],\#(properties.joined(separator: ","))}}}}"#
}

private func links(_ json: String, _ kind: MediaKind = .movie) async -> AppLinks {
    await AppLinkFinder(fetch: { _ in Data(json.utf8) }).links(wikidataID: "Q1", kind: kind)
}

struct AppLinkFinderTests {
    @Test func linksMoviesToTheirServices() async {
        let found = await links(claims([
            "P1874": [("normal", "123")], "P9586": [("normal", "umc.cmc.abc")], "P7595": [("normal", "Dis1")],
            "P6466": [("normal", "a-b")], "P8055": [("normal", "0ABC")],
        ]))
        #expect(found.appleTV?.absoluteString == "https://tv.apple.com/movie/umc.cmc.abc?action=play")
        #expect(found.services[8]?.map(\.absoluteString) == ["nflx://www.netflix.com/watch/123"])
        #expect(found.services[337]?.map(\.absoluteString) == [
            "https://tv.apple.com/movie/umc.cmc.abc?action=play", "https://www.disneyplus.com/movies/wd/Dis1",
        ])
        #expect(found.services[15]?.map(\.absoluteString) == ["hulu://movie/a-b"])
        #expect(found.services[9]?.map(\.absoluteString) == ["https://www.primevideo.com/detail/0ABC"])
        #expect(found.services[1899] == nil)
    }

    @Test func showsUseTheirOwnNumbers() async {
        let found = await links(claims([
            "P9586": [("normal", "umc.cmc.movie")], "P9751": [("normal", "umc.cmc.show")], "P6467": [("normal", "a-b")],
        ]), .tv)
        #expect(found.services[350]?.map(\.absoluteString) == ["https://tv.apple.com/show/umc.cmc.show?action=play"])
        #expect(found.services[15]?.map(\.absoluteString) == ["hulu://series/a-b"])
    }

    @Test func skipsHBONumbersTheAppNoLongerOpens() async {
        let old = await links(claims(["P8298": [("normal", "feature/urn:hbo:feature:abc")]]))
        #expect(old.services[1899] == nil)
        let both = await links(claims(["P8298": [("normal", "feature/urn:hbo:feature:abc"), ("normal", "movie/1-2")]]))
        #expect(both.services[1899]?.map(\.absoluteString) == ["https://play.hbomax.com/movie/1-2"])
    }

    @Test func prefersTheBestValueAndSkipsBadOnes() async {
        let found = await links(claims(["P1874": [("deprecated", "1"), ("normal", "2"), ("preferred", "3")]]))
        #expect(found.services[8]?.map(\.absoluteString) == ["nflx://www.netflix.com/watch/3"])
        #expect(await links(claims(["P1874": [("normal", "1?x=/ y")]])) == AppLinks())
    }

    @Test func aFailedLookupFindsNothing() async {
        let failing = AppLinkFinder(fetch: { _ in throw URLError(.timedOut) })
        #expect(await failing.links(wikidataID: "Q1", kind: .movie) == AppLinks())
        #expect(await links("oops") == AppLinks())
        let unused = AppLinkFinder(fetch: { _ in
            Issue.record("A malformed number must not reach the network")
            return Data()
        })
        #expect(await unused.links(wikidataID: "Q1&x=1", kind: .movie) == AppLinks())
    }
}
