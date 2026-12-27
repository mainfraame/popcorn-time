import SwiftUI

struct ContentView: View {
    @State private var count = 0

    var body: some View {
        VStack(spacing: 40) {
            Text("Popcorn Time")
                .font(.largeTitle)
            // Buttons are focusable by default, so the Siri Remote works here.
            Button("Pressed \(count) times") {
                count += 1
            }
        }
    }
}

#Preview {
    ContentView()
}
