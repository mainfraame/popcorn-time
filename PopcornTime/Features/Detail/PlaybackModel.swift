import Foundation
import Observation

/// Plays the best copy of a movie, and works down the list until one plays.
@MainActor @Observable final class PlaybackModel {
    /// Copies still worth trying, best first.
    private(set) var streams: [Stream] = []
    /// Every copy that may play, best first. Unlike `streams`, choosing one doesn't reorder it.
    private(set) var copies: [Stream] = []
    var isPlaying = false
    /// Shown over the player while the next copy loads.
    private(set) var notice: String?
    /// Shown on the detail page after the player closes.
    private(set) var problem: String?
    /// Where the next player starts, so a problem halfway doesn't lose the viewer's place.
    private(set) var startTime: TimeInterval = 0
    /// Goes up whenever the player has to be replaced, even with the same copy.
    private(set) var attempt = 0

    /// The copy the viewer picked from the list. Only that one is converted if needed, until conversion has proven itself.
    private(set) var chosen: Stream?

    /// How many copies there were when Play was pressed.
    private var total = 0

    /// Passed over this time, but worth another try later.
    private var unavailable: [Stream] = []
    private let incompatible: IncompatibleStreams

    init(incompatible: IncompatibleStreams = IncompatibleStreams()) {
        self.incompatible = incompatible
    }

    var current: Stream? { streams.first }

    /// Seconds without progress before giving up. Finding people who share a copy can take a minute,
    /// so this is only somewhat shorter while there is another copy to try.
    var stallLimit: TimeInterval { streams.count > 1 ? 90 : 180 }

    /// Keeps the finder's order and leaves out copies that didn't play before.
    func use(_ found: [Stream]) {
        copies = found.filter { !incompatible.contains($0) }
        streams = copies
        chosen = nil
        unavailable = []
        problem = nil
    }

    /// Plays this copy first. The others stay next in line, in their usual order.
    func choose(_ stream: Stream) {
        guard copies.contains(stream) else { return }
        chosen = stream
        streams = [stream] + copies.filter { $0 != stream }
        unavailable = []
        problem = nil
    }

    func play() {
        guard current != nil else { return }
        problem = nil
        notice = nil
        startTime = 0
        total = streams.count
        attempt += 1
        isPlaying = true
    }

    func started(_ stream: Stream) {
        if stream == current { notice = nil }
    }

    /// `time` is how far into the movie the player got.
    func failed(_ stream: Stream, _ failure: PlaybackFailure, at time: TimeInterval = 0) {
        // A late report from a copy that was already replaced or closed changes nothing.
        guard isPlaying, stream == current else { return }
        attempt += 1
        let isStuck = startTime > 0 && time < startTime + 60
        startTime = max(startTime, time)
        switch failure {
        case .incompatible:
            incompatible.add(stream)
            copies.removeAll { $0 == stream }
            streams.removeFirst()
            notice = "That copy can't play on Apple TV. Trying the next one \(progress)..."
        case .unavailable(let message):
            unavailable.append(streams.removeFirst())
            notice = "Couldn't load that copy. Trying the next one \(progress)..."
            // Only shown if no other copy works either.
            if streams.isEmpty { problem = message }
        case .interrupted(let message):
            // It worked until now, so try it again, unless it keeps stopping at the same place.
            notice = "Playback stopped. Picking up where you left off..."
            if isStuck {
                unavailable.append(streams.removeFirst())
                notice = "Playback keeps stopping. Trying the next copy \(progress)..."
                if streams.isEmpty { problem = message }
            }
        }
        if streams.isEmpty { giveUp() }
    }

    /// For example "(2 / 7)" while the second of seven copies is tried.
    private var progress: String { "(\(total - streams.count + 1) / \(total))" }

    /// Leaves the copies that may work later, so Play can start over with them.
    private func giveUp() {
        isPlaying = false
        streams = unavailable
        unavailable = []
        if !streams.isEmpty, problem == nil { problem = "None of the copies could be played right now." }
    }
}
