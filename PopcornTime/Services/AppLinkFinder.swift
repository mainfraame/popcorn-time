import Foundation

/// Links that open a title in other apps on this Apple TV.
struct AppLinks: Equatable, Sendable {
    /// Links to try in order, by TMDB's number for the service.
    var services: [Int: [URL]] = [:]
    /// Opens the Apple TV app, which plays the title there or hands it to an app that has it.
    var appleTV: URL?
}

/// Looks up the services' own numbers for a title on Wikidata. TMDB says which services
/// have a title, but not where to find it there.
struct AppLinkFinder: Sendable {
    var fetch: @Sendable (URL) async throws -> Data = { url in
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// `wikidataID` looks like "Q42". The links are an extra, so a failed lookup finds none.
    func links(wikidataID: String, kind: MediaKind) async -> AppLinks {
        guard wikidataID.wholeMatch(of: /Q\d+/) != nil,
              let url = URL(string: "https://www.wikidata.org/w/api.php?action=wbgetentities&props=claims&format=json&ids=\(wikidataID)"),
              let data = try? await fetch(url),
              let entity = try? JSONDecoder().decode(WikidataAnswer.self, from: data).entities[wikidataID] else {
            return AppLinks()
        }
        return links(for: entity, kind: kind)
    }

    /// Which forms the tvOS apps accept was tested by https://github.com/neekolas/tv-use (docs/deeplinks.md).
    private func links(for entity: WikidataAnswer.Entity, kind: MediaKind) -> AppLinks {
        let isMovie = kind == .movie
        func link(_ property: String, _ start: String, _ end: String = "") -> URL? {
            entity.values(of: property).first.flatMap { URL(string: start + $0 + end) }
        }

        let appleTV = isMovie
            ? link("P9586", "https://tv.apple.com/movie/", "?action=play")
            : link("P9751", "https://tv.apple.com/show/", "?action=play")
        let disney = isMovie
            ? link("P7595", "https://www.disneyplus.com/movies/wd/")
            : link("P7596", "https://www.disneyplus.com/series/wp/")
        // Netflix may stop at its home screen. It no longer lets every link through to a title.
        let netflix = link("P1874", isMovie ? "nflx://www.netflix.com/watch/" : "nflx://www.netflix.com/title/")
        let hulu = isMovie ? link("P6466", "hulu://movie/") : link("P6467", "hulu://series/")
        let prime = link("P8055", "https://www.primevideo.com/detail/")
        // The HBO Max app no longer opens the older "feature/urn:hbo:..." numbers.
        let hbo = entity.values(of: "P8298")
            .first { $0.hasPrefix("movie/") || $0.hasPrefix("show/") }
            .flatMap { URL(string: "https://play.hbomax.com/\($0)") }

        var services: [Int: [URL]] = [:]
        // Apple's link starts playing in Disney+. Disney's own only opens the title's page.
        services[337] = [appleTV, disney].compactMap { $0 }
        for id in [8, 1796] { services[id] = [netflix].compactMap { $0 } }
        for id in [9, 10, 2100] { services[id] = [prime].compactMap { $0 } }
        for id in [2, 350] { services[id] = [appleTV].compactMap { $0 } }
        services[15] = [hulu].compactMap { $0 }
        services[1899] = [hbo].compactMap { $0 }
        return AppLinks(services: services.filter { !$0.value.isEmpty }, appleTV: appleTV)
    }
}

private struct WikidataAnswer: Decodable {
    let entities: [String: Entity]

    struct Entity: Decodable {
        let claims: [String: [Claim]]

        /// Preferred values first. They go into links, so anything but plain characters is left out.
        func values(of property: String) -> [String] {
            let claims = (claims[property] ?? []).filter { $0.rank != "deprecated" }
            return (claims.filter { $0.rank == "preferred" } + claims.filter { $0.rank != "preferred" })
                .compactMap(\.value)
                .filter { $0.wholeMatch(of: /[A-Za-z0-9.\-\/]+/) != nil }
        }
    }

    struct Claim: Decodable {
        let rank: String?
        /// Nil for the many claims that aren't plain text.
        let value: String?

        private enum CodingKeys: String, CodingKey { case rank, mainsnak }
        private struct Snak: Decodable { let datavalue: Value }
        private struct Value: Decodable { let value: String }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            rank = try? container.decode(String.self, forKey: .rank)
            value = (try? container.decode(Snak.self, forKey: .mainsnak))?.datavalue.value
        }
    }
}
