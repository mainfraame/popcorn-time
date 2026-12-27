import AVFoundation
import SwiftUI

/// Plays the popcorn animation rendered by `Design/render_splash.py`, with the app's name over it.
struct SplashView: View {
    /// Slightly longer than the 3.6-second video, so its last frame holds for a moment.
    static let duration = 4.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsName = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if let url = Bundle.main.url(forResource: "PopcornSplash", withExtension: "mp4") {
                SplashVideo(url: url, showsOnlyLastFrame: reduceMotion)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: UnitPoint(x: 0.5, y: 0.72), endPoint: .bottom)
            Text("POPCORN TIME")
                .font(.system(size: 54, weight: .light))
                .tracking(showsName ? 26 : 16)
                .foregroundStyle(Color(red: 0.96, green: 0.88, blue: 0.74))
                .opacity(showsName ? 1 : 0)
                .padding(.bottom, 90)
        }
        .ignoresSafeArea()
        .accessibilityElement()
        .accessibilityLabel("Popcorn Time")
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 1.6).delay(1.4)) { showsName = true }
        }
    }
}

private struct SplashVideo: UIViewRepresentable {
    let url: URL
    let showsOnlyLastFrame: Bool

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        let player = AVPlayer(url: url)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        if showsOnlyLastFrame {
            player.seek(to: CMTime(seconds: 3.55, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            player.play()
        }
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {}
}

#Preview {
    SplashView()
}
