import SwiftUI

struct FavoritesView: View {
    @Environment(Favorites.self) private var favorites
    @AppStorage("favoritesSort") private var sort = TitleSort.name

    var body: some View {
        Group {
            if favorites.titles.isEmpty {
                ContentUnavailableView("No Favorites Yet", systemImage: "heart",
                                       description: Text("Open a movie or show and press the heart to save it here."))
                    // Something must take focus, or the remote's Back button does nothing useful.
                    .focusable()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        SortHeader(name: "Favorites", originalLabel: "Recently Added", sort: $sort)
                        PosterGrid(titles: sort.sorted(favorites.titles))
                    }
                }
                .scrollClipDisabled()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color.theaterBackground.ignoresSafeArea() }
    }
}
