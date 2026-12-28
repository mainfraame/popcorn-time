import SwiftUI

/// Finds any movie or show by name.
struct SearchView: View {
    @State private var model: SearchModel

    init(model: @autoclosure @escaping () -> SearchModel = SearchModel()) {
        _model = State(initialValue: model())
    }

    var body: some View {
        ScrollView {
            if let results = model.results {
                if results.titles.isEmpty, results.isComplete {
                    Text("Nothing found for that name.")
                        .foregroundStyle(.secondary)
                        .padding(.top, 60)
                } else {
                    PosterGrid(titles: results.titles, model: results)
                }
            }
        }
        .scrollClipDisabled()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color.theaterBackground.ignoresSafeArea() }
        .searchable(text: $model.text, prompt: "Movies and TV shows")
        .task(id: model.text) { await model.search() }
    }
}
