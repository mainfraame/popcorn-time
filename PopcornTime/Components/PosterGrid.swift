import SwiftUI

/// Big posters in rows. With a model, more load as the viewer nears the end.
struct PosterGrid: View {
    let titles: [Title]
    var model: PosterGridModel?
    /// Moves to the first poster once there is one. Off where the viewer may still be typing.
    var takesFocus = false

    @FocusState private var focused: Title.ID?

    private let columns = Array(repeating: GridItem(.fixed(300), spacing: 50), count: 5)

    var body: some View {
        VStack(spacing: 40) {
            LazyVGrid(columns: columns, spacing: 50) {
                ForEach(titles) { title in
                    poster(title)
                        .onAppear {
                            guard let model, titles.suffix(10).contains(title) else { return }
                            Task { await model.loadMore() }
                        }
                }
            }
            if model?.isLoading == true {
                ProgressView()
            } else if let model, let problem = model.problem {
                Text("Couldn't load the list. \(problem)")
                    .font(.callout)
                Button("Try Again") { Task { await model.loadMore() } }
            }
        }
        .frame(maxWidth: .infinity)
        // Room for the focused poster to grow.
        .padding(.vertical, 30)
        .onChange(of: titles.first?.id) { old, new in
            if takesFocus, old == nil { focused = new }
        }
    }

    private func poster(_ title: Title) -> some View {
        VStack(spacing: 20) {
            NavigationLink(value: title) {
                PosterImage(title: title)
                    .frame(width: 300, height: 450)
            }
            .buttonStyle(.card)
            .focused($focused, equals: title.id)
            .accessibilityLabel(title.name)
            VStack(spacing: 4) {
                Text(title.name)
                    .font(.caption)
                // The year tells apart movies that share a name.
                Text(title.year ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .accessibilityHidden(true)
        }
    }
}
