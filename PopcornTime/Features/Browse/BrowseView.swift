import SwiftUI

/// Movies or shows as a page of big posters: all of a home screen shelf, or the whole catalog.
struct BrowseView: View {
    let kind: MediaKind
    var client = CatalogClient()

    @State var sort = TitleSort.original
    @State private var model: PosterGridModel?
    @State private var loadedSort: TitleSort?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Only the first order is a top list. The others go through the whole catalog.
                SortHeader(name: sort == .original ? kind.shelfName : kind.name, originalLabel: "Trending", sort: $sort)
                PosterGrid(titles: model?.titles ?? [], model: model, takesFocus: true)
            }
        }
        .scrollClipDisabled()
        .background { Color.theaterBackground.ignoresSafeArea() }
        .task(id: sort) {
            // This also runs when coming back from a title, and then the list should stay.
            if loadedSort != sort {
                model = PosterGridModel { [client, kind, sort] in try await client.titles(kind, by: sort, page: $0) }
                loadedSort = sort
            }
            await model?.loadFirstPage()
        }
    }
}
