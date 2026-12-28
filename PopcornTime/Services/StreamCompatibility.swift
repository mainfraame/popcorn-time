import AVFoundation

/// Why a stream stopped. Only an incompatible one is worth skipping for good.
enum PlaybackFailure: Equatable, Sendable {
    /// Apple TV can't play this copy, now or later. That can also show up after it has started.
    case incompatible
    /// It never started, for example because nobody is sharing it. It may work another time.
    case unavailable(String)
    /// The download stopped after it had been playing.
    case interrupted(String)
}

/// Tells a copy Apple TV can't play from one that merely failed to arrive.
enum StreamCompatibility {
    static func isIncompatible(_ error: any Error) -> Bool {
        if case StreamError.noPlayableFile = error { return true }
        var current: NSError? = error as NSError
        guard current?.domain == AVFoundationErrorDomain else { return false }
        while let error = current {
            // The loader answers with URL errors when a part didn't arrive.
            if error.domain == NSURLErrorDomain { return false }
            // These are about the Apple TV at that moment, not the video.
            if error.domain == AVFoundationErrorDomain,
               [.mediaServicesWereReset, .operationInterrupted, .outOfMemory].contains(AVError.Code(rawValue: error.code)) {
                return false
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return true
    }

    /// The player reports no error for video it can't decode. It plays the sound over a black screen.
    /// True when unsure, so a slow download never counts against a copy.
    static func hasPicture(_ asset: AVAsset) async -> Bool {
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            for track in tracks where try await track.load(.isDecodable) { return true }
            return false
        } catch {
            return true
        }
    }
}

/// Remembers the torrents that turned out not to play, so they are skipped next time.
struct IncompatibleStreams: Sendable {
    var load: @Sendable () -> [String] = { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    var save: @Sendable ([String]) -> Void = { UserDefaults.standard.set($0, forKey: key) }

    /// The first list, without the 2, also has MKV files, which can be converted now.
    private static let key = "incompatibleStreams2"
    /// tvOS gives an app little room for settings, so the oldest are forgotten.
    static let limit = 500

    func contains(_ stream: Stream) -> Bool {
        load().contains(Self.name(of: stream))
    }

    func add(_ stream: Stream) {
        let name = Self.name(of: stream)
        save(Array((load().filter { $0 != name } + [name]).suffix(Self.limit)))
    }

    private static func name(of stream: Stream) -> String {
        stream.infohash?.lowercased() ?? stream.url.absoluteString
    }
}
