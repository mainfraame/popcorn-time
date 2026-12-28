import Foundation
import Observation

/// The titles the viewer saved, newest first. They stay on this Apple TV.
@MainActor
@Observable
final class Favorites {
    private(set) var titles: [Title]
    private let store: FavoritesStore

    init(store: FavoritesStore = FavoritesStore()) {
        self.store = store
        titles = store.titles
    }

    func contains(_ title: Title) -> Bool {
        titles.contains { $0.id == title.id }
    }

    func toggle(_ title: Title) {
        if contains(title) {
            titles.removeAll { $0.id == title.id }
        } else {
            titles.insert(title, at: 0)
        }
        store.save(titles)
    }
}

struct FavoritesStore: Sendable {
    var read: @Sendable () -> Data? = { UserDefaults.standard.data(forKey: key) }
    var write: @Sendable (Data) -> Void = { UserDefaults.standard.set($0, forKey: key) }

    private static let key = "favorites"

    /// tvOS allows an app about 500 KB of settings, so the long description is left out.
    /// The title's own page loads it again.
    private struct Saved: Codable {
        let kind: String
        let number: Int
        let name: String
        let posterURL: URL?
        let backdropURL: URL?
        let year: String?
        let score: Double?
    }

    var titles: [Title] {
        guard let data = read(), let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return [] }
        return saved.compactMap { item in
            guard let kind = MediaKind(rawValue: item.kind) else { return nil }
            return Title(id: Title.ID(kind: kind, number: item.number), name: item.name, posterURL: item.posterURL,
                         backdropURL: item.backdropURL, year: item.year, score: item.score)
        }
    }

    func save(_ titles: [Title]) {
        let saved = titles.map {
            Saved(kind: $0.id.kind.rawValue, number: $0.id.number, name: $0.name, posterURL: $0.posterURL,
                  backdropURL: $0.backdropURL, year: $0.year, score: $0.score)
        }
        if let data = try? JSONEncoder().encode(saved) { write(data) }
    }
}
