import SwiftUI

/// The services that stream, rent or sell a title.
struct WatchOptionsView: View {
    let options: [WatchOption]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Where to Watch")
                .font(.headline)
            if options.isEmpty {
                Text("No services listed in your country.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 30, verticalSpacing: 14) {
                    ForEach(options) { option in
                        GridRow {
                            Text(option.name)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 14) {
                                ForEach(option.services.prefix(8)) { ServiceLogo(service: $0) }
                            }
                        }
                    }
                }
                // TMDB requires this credit wherever the data is used.
                Text("Streaming data from JustWatch")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ServiceLogo: View {
    let service: WatchOption.Service

    var body: some View {
        AsyncImage(url: service.logoURL) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Color(white: 0.2)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(.rect(cornerRadius: 14))
        .accessibilityLabel(service.name)
    }
}
