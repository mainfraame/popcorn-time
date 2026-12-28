import SwiftUI

struct TitleDetailView: View {
    let title: Title
    var client = CatalogClient()
    var streamFinder = StreamFinder()
    var appLinkFinder = AppLinkFinder()

    private enum Phase {
        case loading
        case loaded(TitleDetails)
        case failed(String)
    }

    /// What the Emberglow search is doing, so the page can say which is true.
    private enum StreamSearch {
        case searching
        case found
        case none
        case failed
    }

    @State private var phase = Phase.loading
    @State private var streamSearch: StreamSearch = .searching
    @State private var runtime: Int?
    @State private var appLinks = AppLinks()
    @State private var playback = PlaybackModel()
    @State private var isChoosing = false
    @State private var usedHeart = false
    @FocusState private var playFocused: Bool
    @Environment(Favorites.self) private var favorites

    var body: some View {
        HStack(alignment: .center, spacing: 80) {
            PosterImage(title: title)
                .frame(width: 440, height: 660)
                .clipShape(.rect(cornerRadius: 20))
            VStack(alignment: .leading, spacing: 30) {
                switch phase {
                case .loading:
                    TitleSummary(title: title, descriptionLines: 6)
                    ProgressView()
                case .loaded(let details):
                    TitleSummary(title: title, details: details, descriptionLines: 6)
                    if !details.cast.isEmpty {
                        Text("Starring \(details.cast.formatted(.list(type: .and)))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 30) {
                        // Only movies can be played, so a show says nothing about torrents.
                        if title.id.kind == .movie { playControls }
                        favoriteButton
                    }
                    if streamSearch == .found, playback.current != nil, let problem = playback.problem {
                        Text(problem)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    WatchOptionsView(options: details.watchOptions, links: appLinks)
                case .failed(let message):
                    TitleSummary(title: title, descriptionLines: 6)
                    Text("Couldn't load more details. \(message)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Try Again") { Task { await load() } }
                }
            }
            .frame(maxWidth: 1100, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { Backdrop(url: title.backdropURL) }
        .task { await load() }
        .fullScreenCover(isPresented: $isChoosing) {
            CopyPicker(copies: playback.copies, current: playback.current) { copy in
                playback.choose(copy)
                isChoosing = false
                playFocused = true
            }
        }
        .fullScreenCover(isPresented: $playback.isPlaying) {
            if let stream = playback.current {
                MoviePlayer(stream: stream,
                            converts: stream == playback.chosen,
                            stallLimit: playback.stallLimit,
                            startTime: playback.startTime,
                            onStart: { playback.started(stream) },
                            onFailure: { playback.failed(stream, $0, at: $1) })
                    // A new identity replaces the player, which also stops the old torrent.
                    .id(playback.attempt)
                    .ignoresSafeArea()
                    .overlay(alignment: .top) {
                        if let notice = playback.notice {
                            Text(notice)
                                .font(.callout)
                                .padding(.horizontal, 40)
                                .padding(.vertical, 20)
                                .background(.regularMaterial, in: .capsule)
                                .padding(.top, 60)
                        }
                    }
            }
        }
    }

    @ViewBuilder private var playControls: some View {
        switch streamSearch {
        case .searching:
            HStack(spacing: 12) {
                ProgressView()
                Text("Looking for a torrent...")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .found:
            if let stream = playback.current {
                Button("Play", systemImage: "play.fill") { playback.play() }
                    .focused($playFocused)
                    .onAppear {
                        // The heart has the focus while the search runs. Move on to Play,
                        // unless the viewer is using the heart.
                        if !usedHeart { playFocused = true }
                    }
                if playback.copies.count > 1 {
                    Button { isChoosing = true } label: {
                        HStack(spacing: 24) {
                            StreamHealthView(stream: stream)
                            Image(systemName: "chevron.up.chevron.down")
                        }
                    }
                    .buttonStyle(PlainUntilFocused())
                    .accessibilityHint("Shows the other copies")
                } else {
                    StreamHealthView(stream: stream)
                }
            } else {
                Text("None of the copies found can play on Apple TV.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .none:
            Text("No torrent found.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .failed:
            Text("Couldn't reach Emberglow.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Try Again") { Task { await findStream() } }
        }
    }

    private var favoriteButton: some View {
        let isFavorite = favorites.contains(title)
        return Button {
            usedHeart = true
            favorites.toggle(title)
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .foregroundStyle(isFavorite ? AnyShapeStyle(.red) : AnyShapeStyle(.foreground))
        }
        .buttonStyle(PlainUntilFocused())
        .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
    }

    private func load() async {
        phase = .loading
        do {
            // Availability follows the country set on the Apple TV.
            let region = Locale.current.region?.identifier ?? "US"
            let details = try await client.details(for: title.id, region: region)
            phase = .loaded(details)
            runtime = details.runtime
            async let links: Void = findAppLinks(details.wikidataID)
            await findStream()
            await links
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func findAppLinks(_ wikidataID: String?) async {
        guard let wikidataID else { return }
        appLinks = await appLinkFinder.links(wikidataID: wikidataID, kind: title.id.kind)
    }

    /// Runs after the details arrive. `.task` cancels this when the page goes
    /// away, so a cancelled search stays quiet instead of showing an error.
    private func findStream() async {
        streamSearch = .searching
        do {
            let streams = try await streamFinder.streams(for: title, runtime: runtime)
            playback.use(streams)
            streamSearch = streams.isEmpty ? .none : .found
        } catch {
            guard !Task.isCancelled else { return }
            streamSearch = .failed
        }
    }
}

/// The usual style has a background all the time, which is easy to mistake for focus.
private struct PlainUntilFocused: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration) }

    private struct Label: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .padding(.horizontal, 30)
                .padding(.vertical, 16)
                .foregroundStyle(isFocused ? .black : .white)
                .background(isFocused ? .white : .clear, in: .rect(cornerRadius: 30))
                .scaleEffect(configuration.isPressed ? 1 : isFocused ? 1.05 : 1)
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
}
