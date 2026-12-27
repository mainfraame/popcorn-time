import Foundation

enum MediaKind: String, Hashable, Sendable, CaseIterable {
    case movie
    case tv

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

/// The extra information shown on a title's own page.
struct TitleDetails: Equatable, Sendable {
    /// In minutes. Movies only.
    var runtime: Int?
    /// "2h 19m" for a movie or "3 seasons" for a show.
    var length: String?
    var genres: [String] = []
    var cast: [String] = []
    var watchOptions: [WatchOption] = []
}

/// A video the app can play itself.
struct Stream: Equatable, Sendable {
    let url: URL
    let infohash: String?
    let fileName: String?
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
