import SwiftUI

/// The services that stream, rent or sell a title. The ones with a link open their own app.
struct WatchOptionsView: View {
    let options: [WatchOption]
    var links = AppLinks()

    @State private var problem: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 30) {
                Text("Where to Watch")
                    .font(.headline)
                if let appleTV = links.appleTV {
                    Button("Open in Apple TV") { open([appleTV], in: "the Apple TV app") }
                        .font(.caption)
                        .controlSize(.small)
                }
            }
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
                                ForEach(option.services.prefix(8)) { logo(for: $0) }
                            }
                        }
                    }
                }
                if let problem {
                    Text(problem)
                        .font(.caption)
                }
                // TMDB requires this credit wherever the data is used.
                Text("Streaming data from JustWatch")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .focusSection()
    }

    @ViewBuilder private func logo(for service: WatchOption.Service) -> some View {
        if let urls = links.services[service.id] {
            Button { open(urls, in: service.name) } label: {
                ServiceLogo(service: service)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 26))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.black, .white)
                            .padding(3)
                    }
            }
            .buttonStyle(.card)
            .accessibilityLabel("Open in \(service.name)")
        } else {
            ServiceLogo(service: service)
        }
    }

    /// Tries each link until an app takes one. tvOS doesn't say beforehand whether an app is installed.
    private func open(_ urls: [URL], in name: String) {
        problem = nil
        guard let url = urls.first else {
            problem = "Couldn't open \(name). Is it installed on this Apple TV?"
            return
        }
        openURL(url) { accepted in
            if !accepted { open(Array(urls.dropFirst()), in: name) }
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
