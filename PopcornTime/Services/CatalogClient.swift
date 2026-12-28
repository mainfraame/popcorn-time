import Foundation

enum CatalogError: LocalizedError, Equatable {
    case missingToken
    case rejectedToken
    case server(status: Int)

    var errorDescription: String? {
        switch self {
        case .missingToken: "Add your TMDB token to Secrets.xcconfig, then build again."
        case .rejectedToken: "TMDB didn't accept the token in Secrets.xcconfig."
        case .server: "TMDB isn't available right now."
        }
    }
}

/// Reads movies and TV shows from The Movie Database (TMDB).
///
/// Responses are kept in `URLCache.shared` for as long as the server allows. If the server is
/// down or turns us away for asking too often, the last saved response is used.
struct CatalogClient: Sendable {
    var token = Bundle.main.object(forInfoDictionaryKey: "TMDBAccessToken") as? String ?? ""
    var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
        try await URLSession.shared.data(for: $0)
    }

    private static let api = URL(string: "https://api.themoviedb.org/3")!

    /// The start of this week's trending titles.
    func top(_ kind: MediaKind) async throws -> [Title] {
        async let first = trending(kind, page: 1)
        async let second = trending(kind, page: 2)
        // Pages can overlap when the ranking changes between requests.
        var seen = Set<Title.ID>()
        return try await Array((first.titles + second.titles).filter { seen.insert($0.id).inserted }.prefix(30))
    }

    /// `region` is a two-letter country code. It decides which services are listed.
    func details(for id: Title.ID, region: String) async throws -> TitleDetails {
        let response: DetailsResponse = try await get(
            "\(id.kind.rawValue)/\(id.number)",
            query: ["append_to_response": "credits,watch/providers,external_ids"]
        )
        return response.details(region: region)
    }

    func trending(_ kind: MediaKind, page: Int) async throws -> TitlePage {
        let response: ListResponse = try await get("trending/\(kind.rawValue)/week", query: ["page": String(page)])
        return TitlePage(titles: response.results.compactMap { $0.item?.title(kind) }, isLast: response.isLast(page))
    }

    /// This week's trending titles, or the whole catalog in another order.
    func titles(_ kind: MediaKind, by sort: TitleSort, page: Int, today: Date = .now) async throws -> TitlePage {
        let isMovie = kind == .movie
        let order: String
        // TMDB lists many obscure titles, and one vote can put them on top, so some votes are needed.
        var votes = isMovie ? 500 : 200
        var query: [String: String] = [:]
        switch sort {
        case .original:
            return try await trending(kind, page: page)
        case .name:
            order = isMovie ? "title.asc" : "name.asc"
        case .rating:
            order = "vote_average.desc"
        case .newest:
            let date = isMovie ? "primary_release_date" : "first_air_date"
            order = "\(date).desc"
            // New titles have had less time to collect votes.
            votes = isMovie ? 50 : 20
            query["\(date).lte"] = today.formatted(.iso8601.year().month().day())
        }
        query["sort_by"] = order
        query["vote_count.gte"] = String(votes)
        query["page"] = String(page)
        let response: ListResponse = try await get("discover/\(kind.rawValue)", query: query)
        return TitlePage(titles: response.results.compactMap { $0.item?.title(kind) }, isLast: response.isLast(page))
    }

    /// Movies and shows with a matching name, best match first.
    func search(_ text: String, page: Int) async throws -> TitlePage {
        let response: ListResponse = try await get("search/multi", query: ["query": text, "page": String(page)])
        let titles = response.results.compactMap { entry -> Title? in
            // The answer also lists people, which have no page here.
            guard let item = entry.item, let kind = item.mediaType.flatMap(MediaKind.init) else { return nil }
            return item.title(kind)
        }
        return TitlePage(titles: titles, isLast: response.isLast(page))
    }

    private func get<Response: Decodable>(_ path: String, query: [String: String]) async throws -> Response {
        guard !token.isEmpty else { throw CatalogError.missingToken }
        let url = Self.api.appending(path: path)
            .appending(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            return try await send(request)
        } catch CatalogError.rejectedToken {
            throw CatalogError.rejectedToken
        } catch {
            request.cachePolicy = .returnCacheDataDontLoad
            guard let saved: Response = try? await send(request) else { throw error }
            return saved
        }
    }

    private func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        let (data, response) = try await fetch(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw CatalogError.rejectedToken }
        guard status == 200 else { throw CatalogError.server(status: status) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Response.self, from: data)
    }
}

// MARK: - TMDB responses

private func imageURL(_ path: String?, size: String) -> URL? {
    path.flatMap { URL(string: "https://image.tmdb.org/t/p/\(size)\($0)") }
}

private struct ListResponse: Decodable {
    let results: [Entry]
    let totalPages: Int?

    /// TMDB refuses pages after 500, even when it counts more.
    func isLast(_ page: Int) -> Bool { page >= min(totalPages ?? 1, 500) }

    /// Wraps each entry so one malformed title doesn't discard the whole list.
    struct Entry: Decodable {
        let item: Item?
        init(from decoder: Decoder) throws { item = try? Item(from: decoder) }
    }

    struct Item: Decodable {
        let id: Int
        /// Only search results say what they are.
        let mediaType: String?
        // Movies have a title and release date. Shows have a name and first air date.
        let title: String?
        let name: String?
        let releaseDate: String?
        let firstAirDate: String?
        let overview: String?
        let posterPath: String?
        let backdropPath: String?
        let voteAverage: Double?

        func title(_ kind: MediaKind) -> Title? {
            guard let name = title ?? name else { return nil }
            let date = releaseDate ?? firstAirDate ?? ""
            return Title(
                id: Title.ID(kind: kind, number: id),
                name: name,
                overview: overview.flatMap { $0.isEmpty ? nil : $0 },
                posterURL: imageURL(posterPath, size: "w500"),
                backdropURL: imageURL(backdropPath, size: "w1280"),
                year: date.isEmpty ? nil : String(date.prefix(4)),
                score: voteAverage.flatMap { $0 > 0 ? $0 : nil }
            )
        }
    }
}

private struct DetailsResponse: Decodable {
    struct Named: Decodable { let name: String }
    struct Credits: Decodable { let cast: [Named] }
    struct Providers: Decodable { let results: [String: Region] }
    struct Region: Decodable {
        let flatrate, free, ads, rent, buy: [Provider]?
    }
    struct ExternalIDs: Decodable { let wikidataId: String? }
    struct Provider: Decodable {
        let providerId: Int
        let providerName: String
        let logoPath: String?

        var isChannel: Bool { providerName.lowercased().hasSuffix(" channel") }

        /// The name without the plan or the shop that sells it.
        var serviceName: String {
            providerName.lowercased()
                .replacing(#/ (amazon|apple tv|roku premium) channel$/#, with: "")
                .replacing(#/( standard| free)? with ads$/#, with: "")
                .replacing(#/ (premium plus|premium|essential)$/#, with: "")
                .replacing("+", with: " plus")
        }
    }

    let runtime: Int?
    let numberOfSeasons: Int?
    let overview: String?
    let genres: [Named]?
    let credits: Credits?
    let providers: Providers?
    let externalIds: ExternalIDs?

    private enum CodingKeys: String, CodingKey {
        case runtime, numberOfSeasons, overview, genres, credits, externalIds
        case providers = "watch/providers"
    }

    /// One entry for each service. TMDB lists every plan and add-on channel by itself, such as
    /// "Netflix" and "Netflix Standard with Ads", and they all lead to the same place.
    private static func merged(_ providers: [Provider]?) -> [Provider] {
        var services: [(name: String, best: Provider)] = []
        for provider in providers ?? [] {
            guard let index = services.firstIndex(where: { $0.name == provider.serviceName }) else {
                services.append((provider.serviceName, provider))
                continue
            }
            // The service itself, or its plainest plan, stands for the rest.
            let best = services[index].best
            if (provider.isChannel ? 1 : 0, provider.providerName.count) < (best.isChannel ? 1 : 0, best.providerName.count) {
                services[index].best = provider
            }
        }
        return services.map(\.best)
    }

    func details(region: String) -> TitleDetails {
        var length: String?
        if let runtime, runtime > 0 {
            length = runtime < 60 ? "\(runtime)m" : "\(runtime / 60)h \(runtime % 60)m"
        } else if let numberOfSeasons, numberOfSeasons > 0 {
            length = numberOfSeasons == 1 ? "1 season" : "\(numberOfSeasons) seasons"
        }
        let local = providers?.results[region]
        // One row for both, so the logos can be large.
        let shop = local?.rent == nil ? "Buy" : local?.buy == nil ? "Rent" : "Rent or Buy"
        let options = [
            ("Stream", Self.merged(local?.flatrate)), ("Free", Self.merged(local?.free)), ("Free with ads", Self.merged(local?.ads)),
            (shop, Self.merged((local?.rent ?? []) + (local?.buy ?? []))),
        ]
        return TitleDetails(
            runtime: runtime.flatMap { $0 > 0 ? $0 : nil },
            length: length,
            overview: overview.flatMap { $0.isEmpty ? nil : $0 },
            genres: (genres ?? []).map(\.name),
            cast: (credits?.cast ?? []).prefix(4).map(\.name),
            watchOptions: options.compactMap { name, providers in
                guard !providers.isEmpty else { return nil }
                return WatchOption(name: name, services: providers.map {
                    WatchOption.Service(id: $0.providerId, name: $0.providerName, logoURL: imageURL($0.logoPath, size: "w154"))
                })
            },
            wikidataID: externalIds?.wikidataId
        )
    }
}
