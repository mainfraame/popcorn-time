import SwiftUI

/// Every copy that was found, best first, so the viewer can choose another one.
struct CopyPicker: View {
    let copies: [Stream]
    let current: Stream?
    let onChoose: (Stream) -> Void

    @FocusState private var focused: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Choose a Copy")
                .font(.title3.bold())
            ScrollView {
                LazyVStack(spacing: 24) {
                    ForEach(copies, id: \.url) { copy in
                        Button { onChoose(copy) } label: { row(for: copy) }
                            .buttonStyle(.card)
                            .focused($focused, equals: copy.url)
                    }
                }
                // Room for the focused row to grow without being cut off.
                .padding(40)
            }
            .defaultFocus($focused, current?.url)
        }
        .frame(maxWidth: 1400)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color.theaterBackground.ignoresSafeArea() }
    }

    private func row(for copy: Stream) -> some View {
        HStack(spacing: 30) {
            VStack(alignment: .leading, spacing: 10) {
                if let name = copy.fileName {
                    Text(name)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                StreamHealthView(stream: copy)
            }
            Spacer(minLength: 0)
            if copy == current {
                Image(systemName: "checkmark")
                    .accessibilityLabel("Selected")
            }
        }
        .padding(30)
    }
}
