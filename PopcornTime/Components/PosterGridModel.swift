import Foundation
import Observation

/// Loads a long list of titles one page at a time.
@MainActor
@Observable
final class PosterGridModel {
    private(set) var titles: [Title] = []
    private(set) var isLoading = false
    /// Every page has been read.
    private(set) var isComplete = false
    private(set) var problem: String?

    private var nextPage = 1
    private let page: @Sendable (Int) async throws -> TitlePage

    init(page: @escaping @Sendable (Int) async throws -> TitlePage) {
        self.page = page
    }

    /// Does nothing if the first page is already there, such as when coming back from a title.
    func loadFirstPage() async {
        if titles.isEmpty { await loadMore() }
    }

    func loadMore() async {
        guard !isLoading, !isComplete else { return }
        isLoading = true
        problem = nil
        defer { isLoading = false }
        do {
            let count = titles.count
            // A page can hold nothing new, and then no poster would appear to ask for the next one.
            while titles.count == count, !isComplete {
                let result = try await page(nextPage)
                // Pages can overlap when the ranking changes between requests.
                var seen = Set(titles.map(\.id))
                titles += result.titles.filter { seen.insert($0.id).inserted }
                isComplete = result.isLast
                nextPage += 1
            }
        } catch {
            // Leaving the page cancels the request, which isn't worth a message.
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}
