import Foundation
import Synchronization
import Testing
@testable import PopcornTime

private func title(_ number: Int, _ name: String = "Example", kind: MediaKind = .movie, year: String? = nil, score: Double? = nil) -> Title {
    Title(id: Title.ID(kind: kind, number: number), name: name, overview: "Long", posterURL: URL(string: "https://example.com/p.jpg"),
          year: year, score: score)
}

/// Keeps the favorites in memory, so tests don't touch the app's settings.
private final class Memory: Sendable {
    let data = Mutex<Data?>(nil)
    var store: FavoritesStore {
        FavoritesStore(read: { self.data.withLock { $0 } }, write: { new in self.data.withLock { $0 = new } })
    }
}

@MainActor struct FavoritesTests {
    @Test func remembersFavoritesNewestFirst() throws {
        let memory = Memory()
        let favorites = Favorites(store: memory.store)
        favorites.toggle(title(1, year: "1925", score: 7.5))
        // TMDB numbers movies and shows separately, so this is another title.
        favorites.toggle(title(1, kind: .tv))

        let reopened = Favorites(store: memory.store)
        #expect(reopened.titles.map(\.id.kind) == [.tv, .movie])
        let movie = try #require(reopened.titles.last)
        #expect(movie.name == "Example")
        #expect(movie.year == "1925")
        #expect(movie.score == 7.5)
        #expect(movie.posterURL?.absoluteString == "https://example.com/p.jpg")
    }

    @Test func pressingAgainRemovesIt() {
        let memory = Memory()
        let favorites = Favorites(store: memory.store)
        favorites.toggle(title(1))
        #expect(favorites.contains(title(1)))
        favorites.toggle(title(1))
        #expect(!favorites.contains(title(1)))
        #expect(Favorites(store: memory.store).titles.isEmpty)
    }
}

struct TitleSortTests {
    @Test(arguments: [
        (.original, [1, 2, 3]), (.name, [2, 3, 1]), (.rating, [3, 1, 2]), (.newest, [1, 3, 2]),
    ] as [(TitleSort, [Int])])
    func sorts(by sort: TitleSort, expected: [Int]) {
        let titles = [title(1, "Movie 10", year: "2020", score: 5), title(2, "apple"), title(3, "Movie 2", year: "1999", score: 8)]
        #expect(sort.sorted(titles).map(\.id.number) == expected)
    }
}
