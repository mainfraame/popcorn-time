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
                ForEach(options) { option in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(option.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            ForEach(shown(option.services)) { logo(for: $0) }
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

    /// As many as fit. The ones that open come first, so they are never the ones left out.
    private func shown(_ services: [WatchOption.Service]) -> [WatchOption.Service] {
        let opens = services.filter { links.services[$0.id] != nil }
        return Array((opens + services.filter { links.services[$0.id] == nil }).prefix(5))
    }

    @ViewBuilder private func logo(for service: WatchOption.Service) -> some View {
        if let urls = links.services[service.id] {
            Button { open(urls, in: service.name) } label: {
                ServiceLogo(service: service)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 34))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.black, .white)
                            .padding(8)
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

/// Shaped like an app on the Apple TV's home screen.
private struct ServiceLogo: View {
    let service: WatchOption.Service

    var body: some View {
        AsyncImage(url: service.logoURL) { phase in
            if let image = phase.image {
                // The logos are square, so their outer edges are stretched to fill the sides.
                HStack(spacing: 0) {
                    edge(image, .leading)
                    image.resizable().frame(width: 120, height: 120)
                    edge(image, .trailing)
                }
            } else {
                ZStack {
                    Color(white: 0.2)
                    Text(service.name)
                        .font(.caption2)
                        .multilineTextAlignment(.center)
                        .padding(8)
                }
            }
        }
        .frame(width: 200, height: 120)
        .clipShape(.rect(cornerRadius: 20))
        .accessibilityLabel(service.name)
    }

    private func edge(_ image: Image, _ side: HorizontalAlignment) -> some View {
        image.resizable()
            .frame(width: 120, height: 120)
            .scaleEffect(x: 60, anchor: side == .leading ? .leading : .trailing)
            // One point more than needed, so no gap shows beside the logo.
            .frame(width: 41, height: 120, alignment: side == .leading ? .leading : .trailing)
            .clipped()
            .padding(side == .leading ? .trailing : .leading, -1)
            .zIndex(-1)
    }
}
