import SwiftUI

struct TitleDetailView: View {
    let title: Title
    var client = CatalogClient()
    var streamFinder = StreamFinder()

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
    @State private var playback = PlaybackModel()
    @FocusState private var playFocused: Bool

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
                    // Only movies can be played, so a show says nothing about torrents.
                    if title.id.kind == .movie {
                        switch streamSearch {
                        case .searching:
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("Looking for a torrent...")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        case .found where playback.current == nil:
                            Text("None of the copies found can play on Apple TV.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        case .found:
                            Button("Play", systemImage: "play.fill") { playback.play() }
                                // tvOS gives default focus when the button appears, and
                                // leaves it alone if the remote is already somewhere else.
                                .defaultFocus($playFocused, true)
                            if let problem = playback.problem {
                                Text(problem)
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
                    WatchOptionsView(options: details.watchOptions)
                case .failed(let message):
                    TitleSummary(title: title, descriptionLines: 6)
                    Text("Couldn't load more details. \(message)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Try Again") { Task { await load() } }
                }
            }
            .frame(maxWidth: 1000, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { Backdrop(url: title.backdropURL) }
        .task { await load() }
        .fullScreenCover(isPresented: $playback.isPlaying) {
            if let stream = playback.current {
                MoviePlayer(stream: stream,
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

    private func load() async {
        phase = .loading
        do {
            // Availability follows the country set on the Apple TV.
            let region = Locale.current.region?.identifier ?? "US"
            let details = try await client.details(for: title.id, region: region)
            phase = .loaded(details)
            runtime = details.runtime
            await findStream()
        } catch {
            phase = .failed(error.localizedDescription)
        }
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
