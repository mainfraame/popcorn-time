import SwiftUI

/// The pages that open from the home screen, besides a title's own.
enum HomePage: Hashable {
    /// The rest of a shelf.
    case more(MediaKind)
    /// The whole catalog, newest first.
    case all(MediaKind)
    case search
    case favorites
}

struct HomeView: View {
    let model: HomeModel
    @FocusState private var focusedTitle: Title?
    @State private var featured: Title?

    private var hero: Title? { featured ?? model.firstTitle }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 30) {
                    NavigationLink(value: HomePage.all(.movie)) { Label("Movies", systemImage: "film") }
                    NavigationLink(value: HomePage.all(.tv)) { Label("TV Shows", systemImage: "tv") }
                    NavigationLink(value: HomePage.favorites) { Label("Favorites", systemImage: "heart.fill") }
                    NavigationLink(value: HomePage.search) { Label("Search", systemImage: "magnifyingglass") }
                }
                .frame(maxWidth: .infinity)
                // Spans the row, so pressing up from the shelves reaches the buttons.
                .focusSection()

                Group {
                    if let hero { TitleSummary(title: hero, descriptionLines: 3) }
                }
                .frame(maxWidth: 1000, maxHeight: .infinity, alignment: .bottomLeading)
                .frame(height: 365)
                .padding(.bottom, 15)

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(MediaKind.allCases, id: \.self) { kind in
                            PosterShelf(kind: kind, state: model.shelf(kind), focusedTitle: $focusedTitle) {
                                Task { await model.load(kind) }
                            }
                        }
                        NavigationLink("Credits") { CreditsView() }
                            .frame(maxWidth: .infinity)
                            // Spans the row, so pressing down from any poster reaches the button.
                            .focusSection()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { Backdrop(url: hero?.backdropURL) }
            .navigationDestination(for: Title.self) { TitleDetailView(title: $0) }
            .navigationDestination(for: HomePage.self) { page in
                switch page {
                case .more(let kind): BrowseView(kind: kind)
                case .all(let kind): BrowseView(kind: kind, sort: .newest)
                case .search: SearchView()
                case .favorites: FavoritesView()
                }
            }
        }
        .task(id: model.firstTitle) {
            // Nothing takes focus by itself when this view replaces the splash.
            if focusedTitle == nil { focusedTitle = model.firstTitle }
        }
        .task(id: focusedTitle) {
            // Wait for focus to settle, so scrolling past titles doesn't download every backdrop.
            // The last title stays up while focus is elsewhere.
            guard let focusedTitle, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            featured = focusedTitle
        }
    }
}
