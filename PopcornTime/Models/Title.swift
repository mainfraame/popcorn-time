import Foundation

enum MediaKind: String, Hashable, Sendable, CaseIterable {
    case movie
    case tv

    var name: String {
        switch self {
        case .movie: "Movies"
        case .tv: "TV Shows"
        }
    }

    var shelfName: String {
        switch self {
        case .movie: "Top Movies"
        case .tv: "Top TV Shows"
        }
    }
}

/// A movie or TV show as it appears in a list.
struct Title: Hashable, Identifiable, Sendable {
    /// TMDB numbers movies and shows separately, so an ID is only unique together with its kind.
    struct ID: Hashable, Sendable {
        let kind: MediaKind
        let number: Int
    }

    let id: ID
    let name: String
    var overview: String?
    var posterURL: URL?
    var backdropURL: URL?
    var year: String?
    /// TMDB's user score out of 10. Nil until someone has voted.
    var score: Double?
}

/// One page of a longer list.
struct TitlePage: Equatable, Sendable {
    let titles: [Title]
    let isLast: Bool
}

/// The extra information shown on a title's own page.
struct TitleDetails: Equatable, Sendable {
    /// In minutes. Movies only.
    var runtime: Int?
    /// "2h 19m" for a movie or "3 seasons" for a show.
    var length: String?
    var overview: String?
    var genres: [String] = []
    var cast: [String] = []
    var watchOptions: [WatchOption] = []
    /// The title's page on Wikidata, such as "Q42".
    var wikidataID: String?
}

/// A video the app can play itself.
struct Stream: Equatable, Sendable {
    let url: URL
    let infohash: String?
    let fileName: String?
    var seeders: Int?
    var leechers: Int?
    /// In bytes.
    var size: Int64?
    /// For example "1080p". Nil when the name doesn't say, like `fileType`.
    var quality: String?
    /// For example "MP4".
    var fileType: String?

    var health: StreamHealth? {
        seeders.map { StreamHealth(seeders: $0, leechers: leechers ?? 0) }
    }
}

/// How easily a copy should download, judged by the people sharing and downloading it.
struct StreamHealth: Equatable, Sendable {
    /// From 0 (barely shared) to 1 (plenty of seeders).
    let level: Double

    init(seeders: Int, leechers: Int) {
        // Leechers share too, so they only count against a copy once they outnumber its seeders.
        let crowding = max(1, Double(leechers) / Double(max(1, seeders)))
        let supply = Double(seeders) / crowding
        // Going from 1 seeder to 10 matters far more than from 100 to 110. 50 is plenty.
        level = min(1, max(0, log(max(1, supply)) / log(50)))
    }

    var name: String {
        switch level {
        case ..<0.34: "Weak"
        case ..<0.67: "Fair"
        default: "Healthy"
        }
    }
}

/// One way to watch a title, such as renting, and the services that offer it.
struct WatchOption: Equatable, Identifiable, Sendable {
    struct Service: Equatable, Identifiable, Sendable {
        let id: Int
        let name: String
        let logoURL: URL?
    }

    let name: String
    let services: [Service]
    var id: String { name }
}
