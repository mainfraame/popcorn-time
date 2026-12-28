import SwiftUI

/// Shows the splash while the catalog loads behind it, then the landing page.
struct ContentView: View {
    @State private var model = HomeModel()
    @State private var favorites = Favorites()
    @State private var showsSplash = true

    var body: some View {
        ZStack {
            Color.theaterBackground.ignoresSafeArea()
            if showsSplash {
                SplashView()
                    .transition(.opacity)
            } else {
                HomeView(model: model)
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .environment(favorites)
        .task { await model.load() }
        .task {
            try? await Task.sleep(for: .seconds(SplashView.duration))
            withAnimation(.easeInOut(duration: 0.6)) { showsSplash = false }
        }
    }
}

#Preview {
    ContentView()
}
