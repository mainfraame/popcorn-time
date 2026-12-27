import AVFoundation
import AVKit
import SwiftUI

/// The standard Apple TV player. Playback starts right away and stops when the view goes away.
struct MoviePlayer: UIViewControllerRepresentable {
    let stream: Stream
    /// Called once with a message for the screen, since the player itself only shows a symbol.
    var onFailure: @MainActor (String) -> Void = { _ in }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let controller = AVPlayerViewController()
        let coordinator = context.coordinator
        coordinator.onFailure = onFailure
        if let infohash = stream.infohash, let url = URL(string: "popcorn://\(infohash)") {
            // The made-up scheme keeps AVPlayer's range requests on the resource loader.
            let asset = AVURLAsset(url: url)
            let loader = StreamingResourceLoader(infohash: infohash, fileName: stream.fileName, onFailure: { [weak coordinator] error in
                let message = error.localizedDescription
                Task { @MainActor in coordinator?.fail(message) }
            })
            asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "popcorn.stream"))
            coordinator.loader = loader
            controller.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        } else {
            controller.player = AVPlayer(url: stream.url)
        }
        // Catches everything the loader does not explain, such as a damaged file.
        coordinator.observation = controller.player?.currentItem?.observe(\.status) { [weak coordinator] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in coordinator?.fail("This video couldn't be played.") }
        }
        controller.player?.play()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.onFailure = nil
        coordinator.observation = nil
        controller.player?.pause()
        controller.player = nil
        coordinator.loader?.stop()
        coordinator.loader = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Keeps the loader alive; AVPlayer drops the resource loader once the delegate is deallocated.
    @MainActor final class Coordinator {
        var loader: StreamingResourceLoader?
        var observation: NSKeyValueObservation?
        var onFailure: (@MainActor (String) -> Void)?

        /// Only the first message counts; the player's own error follows the loader's.
        func fail(_ message: String) {
            onFailure?(message)
            onFailure = nil
        }
    }
}