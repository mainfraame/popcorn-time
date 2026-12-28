import SwiftUI

/// A named row of posters that open each title's page, with its own loading and error states.
struct PosterShelf: View {
    let kind: MediaKind
    let state: HomeModel.Shelf
    var focusedTitle: FocusState<Title?>.Binding
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 30) {
                Text(kind.shelfName)
                    .font(.headline)
                NavigationLink("More", value: HomePage.more(kind))
                    .font(.caption)
                    .controlSize(.small)
                    .accessibilityLabel("More \(kind.shelfName)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Spans the row, so pressing up from any poster reaches the button.
            .focusSection()
            switch state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 330)
            case .failed(let message):
                VStack(spacing: 24) {
                    Text("Couldn't load this list. \(message)")
                    Button("Try Again", action: retry)
                }
                .frame(maxWidth: .infinity, minHeight: 330)
            case .loaded(let titles):
                posters(titles)
            }
        }
        .focusSection()
    }

    private func posters(_ titles: [Title]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 40) {
                ForEach(titles) { title in
                    NavigationLink(value: title) {
                        PosterImage(title: title)
                            .frame(width: 220, height: 330)
                    }
                    .buttonStyle(.card)
                    .focused(focusedTitle, equals: title)
                    .accessibilityLabel(title.name)
                }
                NavigationLink(value: HomePage.more(kind)) {
                    Label("More", systemImage: "square.grid.2x2")
                        .labelStyle(.titleAndIcon)
                        .frame(width: 220, height: 330)
                        .background(Color(white: 0.18))
                }
                .buttonStyle(.card)
                .accessibilityLabel("More \(kind.shelfName)")
            }
            .padding(.vertical, 30)
        }
        .scrollClipDisabled()
    }
}
