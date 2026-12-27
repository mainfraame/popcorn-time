import SwiftUI

/// A named row of posters that open each title's page, with its own loading and error states.
struct PosterShelf: View {
    let name: String
    let state: HomeModel.Shelf
    var focusedTitle: FocusState<Title?>.Binding
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name)
                .font(.headline)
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
            }
            .padding(.vertical, 30)
        }
        .scrollClipDisabled()
    }
}
