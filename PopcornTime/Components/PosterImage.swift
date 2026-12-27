import SwiftUI

struct PosterImage: View {
    let title: Title

    var body: some View {
        AsyncImage(url: title.posterURL) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Color(white: 0.18)
                    Text(title.name)
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
        }
    }
}
