import SwiftUI

/// How well shared a copy is, on a scale from red through orange to green, and what kind of file it is.
struct StreamHealthView: View {
    let stream: Stream

    private var facts: String {
        [stream.quality,
         stream.fileType,
         stream.size.map { $0.formatted(.byteCount(style: .file)) },
         stream.seeders.map { "\($0.formatted()) \($0 == 1 ? "seeder" : "seeders")" },
         stream.leechers.map { "\($0.formatted()) \($0 == 1 ? "leecher" : "leechers")" }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let health = stream.health {
                HStack(spacing: 16) {
                    HealthScale(level: health.level)
                    // The word keeps the scale readable for people who can't tell the colors apart.
                    Text(health.name)
                        .font(.callout.bold())
                }
            }
            Text(facts)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct HealthScale: View {
    let level: Double

    private let width: CGFloat = 220
    private let marker: CGFloat = 24

    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: [.red, .orange, .green], startPoint: .leading, endPoint: .trailing))
            .frame(width: width, height: 12)
            .overlay(alignment: .leading) {
                Circle()
                    .fill(.white)
                    .shadow(radius: 4)
                    .frame(width: marker, height: marker)
                    .offset(x: level * (width - marker))
            }
            .accessibilityHidden(true)
    }
}
