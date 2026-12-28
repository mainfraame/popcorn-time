import AVFoundation
import AVKit
import SwiftUI

/// The standard Apple TV player. Playback starts right away and stops when the view goes away.
struct MoviePlayer: UIViewControllerRepresentable {
    let stream: Stream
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
            let loader = StreamingResourceLoader(infohash: infohash, fileName: stream.fileName, stallLimit: stallLimit, onFailure: { [weak coordinator] error in
                Task { @MainActor in coordinator?.fail(with: error, message: error.localizedDescription) }
            })
            asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "popcorn.stream"))
            coordinator.loader = loader
            controller.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        } else {
            controller.player = AVPlayer(url: stream.url)
        }
        coordinator.player = controller.player
        coordinator.startTime = startTime
        // Catches everything the loader does not explain, such as a damaged file.
        coordinator.itemObservation = controller.player?.currentItem?.observe(\.status) { [weak coordinator] item, _ in
            Task { @MainActor in coordinator?.statusChanged(of: item) }
        }
        coordinator.playerObservation = controller.player?.observe(\.timeControlStatus) { [weak coordinator] player, _ in
            Task { @MainActor in
                if player.timeControlStatus == .playing { coordinator?.onStart?() }
            }
        }
        // Otherwise the coordinator goes to the right place first.
        if startTime == 0 { controller.player?.play() }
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
        weak var player: AVPlayer?
        var startTime: TimeInterval = 0
        private var hasSetStart = false
        var itemObservation: NSKeyValueObservation?
        var playerObservation: NSKeyValueObservation?
        var onStart: (@MainActor () -> Void)?
        var onFailure: (@MainActor (PlaybackFailure, TimeInterval) -> Void)?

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