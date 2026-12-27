import SwiftUI

/// Full-screen artwork, darkened so text on the left and bottom stays readable.
struct Backdrop: View {
    let url: URL?

    var body: some View {
        ZStack {
            Color.theaterBackground
            // An overlay keeps the filled image from widening the layout.
            Color.clear.overlay {
                AsyncImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.3))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    }
                }
            }
            .clipped()
            LinearGradient(colors: [.theaterBackground, .theaterBackground.opacity(0.1)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, .theaterBackground], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.75))
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
