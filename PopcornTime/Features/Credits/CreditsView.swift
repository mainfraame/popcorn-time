import SwiftUI

/// The credits that TMDB and JustWatch require from apps that use their data.
struct CreditsView: View {
    var body: some View {
        VStack(spacing: 50) {
            Text("Credits")
                .font(.title2.bold())
            Image(.tmdbLogo)
                .resizable()
                .scaledToFit()
                .frame(height: 60)
                .accessibilityLabel("TMDB")
            VStack(spacing: 20) {
                Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                Text("Movie and TV information and images: https://www.themoviedb.org")
                Text("Streaming availability: JustWatch")
            }
            .font(.callout)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.theaterBackground.ignoresSafeArea())
    }
}
