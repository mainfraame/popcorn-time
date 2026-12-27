import SwiftUI

struct HomeView: View {
    let model: HomeModel
    @FocusState private var focusedTitle: Title?
    @State private var featured: Title?

    private var hero: Title? { featured ?? model.firstTitle }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if let hero { TitleSummary(title: hero, descriptionLines: 3) }
                }
                .frame(maxWidth: 1000, maxHeight: .infinity, alignment: .bottomLeading)
                .frame(height: 380)
                .padding(.bottom, 30)

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(MediaKind.allCases, id: \.self) { kind in
                            PosterShelf(name: kind.shelfName, state: model.shelf(kind), focusedTitle: $focusedTitle) {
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
