import SwiftUI

/// A page's name with a menu beside it for changing the order.
struct SortHeader: View {
    let name: String
    /// What to call the order the list comes in.
    let originalLabel: String
    @Binding var sort: TitleSort

    var body: some View {
        HStack {
            Text(name)
                .font(.title2.bold())
            Spacer()
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(TitleSort.allCases, id: \.self) { Text($0.label(original: originalLabel)) }
                }
            } label: {
                Label(sort.label(original: originalLabel), systemImage: "arrow.up.arrow.down")
            }
            .accessibilityLabel("Sort, \(sort.label(original: originalLabel))")
        }
        // Spans the row, so pressing up from any poster reaches the menu.
        .focusSection()
    }
}
