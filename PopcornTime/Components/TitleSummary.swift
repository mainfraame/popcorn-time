import SwiftUI

struct TitleSummary: View {
    let title: Title
    var details: TitleDetails?
    var descriptionLines: Int?

    /// For example "2025 · 2h 19m · Action, Drama".
    private var facts: String {
        [title.year, details?.length, details?.genres.prefix(3).joined(separator: ", ")]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title.name)
                .font(.title2.bold())
                .lineLimit(2)
            HStack(spacing: 20) {
                if let score = title.score?.formatted(.number.precision(.fractionLength(1))) {
                    Label(score, systemImage: "star.fill")
                        .foregroundStyle(.yellow)
                        .accessibilityLabel("TMDB score \(score) out of 10")
                }
                Text(facts)
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            if let description = title.overview ?? details?.overview {
                Text(description)
                    .font(.callout)
                    .lineLimit(descriptionLines)
            }
        }
    }
}
