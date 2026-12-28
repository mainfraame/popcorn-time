import Foundation
import Observation

@MainActor
@Observable
final class SearchModel {
    var text = ""
    /// Nil until something has been typed.
    private(set) var results: PosterGridModel?

    private var searched = ""
    private let client: CatalogClient
    private let delay: Duration

    init(client: CatalogClient = CatalogClient(), delay: Duration = .milliseconds(400)) {
        self.client = client
        self.delay = delay
    }

    /// Runs whenever the text changes. The task for the previous text is cancelled.
    func search() async {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query != searched || results == nil {
            guard !query.isEmpty else {
                searched = ""
                results = nil
                return
            }
            // Wait for a pause in typing, so each letter doesn't become a request.
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            searched = query
            results = PosterGridModel { [client] in try await client.search(query, page: $0) }
        }
        await results?.loadFirstPage()
    }
}
