import Foundation
import Observation

@MainActor
@Observable
final class HomeModel {
    enum Shelf: Equatable {
        case loading
        case loaded([Title])
        case failed(String)
    }

    private(set) var shelves: [MediaKind: Shelf] = [:]
    private let client: CatalogClient

    init(client: CatalogClient = CatalogClient()) {
        self.client = client
    }

    func shelf(_ kind: MediaKind) -> Shelf { shelves[kind] ?? .loading }

    var firstTitle: Title? {
        for kind in MediaKind.allCases {
            if case .loaded(let titles) = shelf(kind), let first = titles.first { return first }
        }
        return nil
    }

    /// Loads both shelves at once. One failing doesn't affect the other.
    func load() async {
        async let movies: Void = load(.movie)
        async let shows: Void = load(.tv)
        _ = await (movies, shows)
    }

    func load(_ kind: MediaKind) async {
        shelves[kind] = .loading
        do {
            let titles = try await client.top(kind)
            shelves[kind] = titles.isEmpty ? .failed("The list was empty.") : .loaded(titles)
        } catch {
            shelves[kind] = .failed(error.localizedDescription)
        }
    }
}
