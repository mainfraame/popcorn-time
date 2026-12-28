import AVFoundation
import AVKit
import SwiftUI

/// The standard Apple TV player. Playback starts right away and stops when the view goes away.
struct MoviePlayer: UIViewControllerRepresentable {
    let stream: Stream
    /// Whether to convert a file that AVPlayer can't open.
    var converts = false
    /// Replaced in tests, which have no torrents.
    var makeLoader: (_ infohash: String, _ fileName: String?, _ converts: Bool, _ stallLimit: TimeInterval,
                     _ onConverted: @escaping @Sendable (URL) -> Void,
                     _ onFailure: @escaping @Sendable (any Error) -> Void) -> StreamingResourceLoader = {
        StreamingResourceLoader(infohash: $0, fileName: $1, converts: $2, stallLimit: $3, onConverted: $4, onFailure: $5)
    }
    /// Seconds without any progress before the stream counts as unavailable.
    var stallLimit: TimeInterval = 180
    /// Seconds into the movie.
    var startTime: TimeInterval = 0
    /// Called when playback gets going.
    var onStart: @MainActor () -> Void = {}
    /// Called once with the reason and the seconds played, since the player itself only shows a symbol.
    var onFailure: @MainActor (PlaybackFailure, TimeInterval) -> Void = { _, _ in }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let controller = AVPlayerViewController()
        let coordinator = context.coordinator
        coordinator.onStart = onStart
        coordinator.onFailure = onFailure
        if let infohash = stream.infohash, let url = URL(string: "popcorn://\(infohash)") {
            // The made-up scheme keeps AVPlayer's range requests on the resource loader.
            let asset = AVURLAsset(url: url)
            let loader = makeLoader(infohash, stream.fileName, converts, stallLimit, { [weak coordinator] url in
                Task { @MainActor in coordinator?.play(converted: url) }
            }, { [weak coordinator] error in
                Task { @MainActor in coordinator?.fail(with: error, message: error.localizedDescription) }
            })
            asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "popcorn.stream"))
            coordinator.loader = loader
            controller.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        } else {
            controller.player = AVPlayer(url: stream.url)
        }
        coordinator.controller = controller
        coordinator.startTime = startTime
        coordinator.start()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.onStart = nil
        coordinator.onFailure = nil
        coordinator.itemObservation = nil
        coordinator.playerObservation = nil
        controller.player?.pause()
        controller.player = nil
        coordinator.loader?.stop()
        coordinator.loader = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Keeps the loader alive; AVPlayer drops the resource loader once the delegate is deallocated.
    @MainActor final class Coordinator {
        var loader: StreamingResourceLoader?
        weak var controller: AVPlayerViewController?
        private var player: AVPlayer? { controller?.player }
        var startTime: TimeInterval = 0
        private var hasSetStart = false
        private var isConverted = false
        var itemObservation: NSKeyValueObservation?
        var playerObservation: NSKeyValueObservation?
        var onStart: (@MainActor () -> Void)?
        var onFailure: (@MainActor (PlaybackFailure, TimeInterval) -> Void)?

        func start() {
            // Catches everything the loader does not explain, such as a damaged file.
            itemObservation = player?.currentItem?.observe(\.status) { [weak self] item, _ in
                Task { @MainActor in self?.statusChanged(of: item) }
            }
            playerObservation = player?.observe(\.timeControlStatus) { [weak self] player, _ in
                Task { @MainActor in
                    if player.timeControlStatus == .playing { self?.onStart?() }
                }
            }
            // Otherwise `statusChanged` goes to the right place first.
            if startTime == 0 { player?.play() }
        }

        /// The first player only got the download going. It is still waiting for its first bytes,
        /// and never starts a second video while it does.
        func play(converted url: URL) {
            guard let controller, onFailure != nil else { return }
            isConverted = true
            controller.player = AVPlayer(url: url)
            start()
        }

        /// Only the first reason counts; the player's own error follows the loader's.
        func fail(_ failure: PlaybackFailure) {
            let report = onFailure
            onFailure = nil
            report?(failure, player?.currentTime().seconds ?? 0)
        }

        func fail(with error: (any Error)?, message: String) {
            if let error, StreamCompatibility.isIncompatible(error) {
                fail(.incompatible)
            } else if let time = player?.currentTime().seconds, time > startTime + 5 {
                fail(.interrupted(message))
            } else {
                fail(.unavailable(message))
            }
        }

        func statusChanged(of item: AVPlayerItem) {
            guard item === player?.currentItem else { return }
            switch item.status {
            case .readyToPlay:
                if startTime > 0, !hasSetStart {
                    hasSetStart = true
                    let player = player
                    // Without the tolerances it may land many seconds earlier, where a seek is cheaper.
                    player?.seek(to: CMTime(seconds: startTime, preferredTimescale: 600),
                                 toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                        Task { @MainActor in player?.play() }
                    }
                }
                // The converter only lets through what can be shown, and a stream lists no tracks here.
                guard !isConverted else { return }
                Task {
                    if await !StreamCompatibility.hasPicture(item.asset) { fail(.incompatible) }
                }
            case .failed:
                fail(with: item.error, message: "This video couldn't be played.")
            default:
                break
            }
        }
    }
}