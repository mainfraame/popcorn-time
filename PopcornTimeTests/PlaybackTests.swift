import AVFoundation
import AVKit
import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import PopcornTime

private func stream(_ infohash: String) -> PopcornTime.Stream {
    Stream(url: URL(string: "popcorn://\(infohash)")!, infohash: infohash, fileName: nil)
}

/// Keeps the list in memory, so tests don't touch the app's settings.
private final class Memory: Sendable {
    let names = Mutex<[String]>([])
    var store: IncompatibleStreams {
        IncompatibleStreams(load: { self.names.withLock { $0 } }, save: { new in self.names.withLock { $0 = new } })
    }
}

@MainActor struct PlaybackModelTests {
    @Test func movesToTheNextCopyWithoutClosingThePlayer() {
        let memory = Memory()
        let model = PlaybackModel(incompatible: memory.store)
        model.use([stream("aaa"), stream("bbb")])
        model.play()
        #expect(model.current?.infohash == "aaa")
        #expect(model.notice == nil)

        model.failed(stream("aaa"), .incompatible)
        #expect(model.isPlaying)
        #expect(model.current?.infohash == "bbb")
        #expect(model.notice != nil)

        model.started(stream("bbb"))
        #expect(model.notice == nil)
        #expect(memory.names.withLock { $0 } == ["aaa"])
    }

    @Test func skipsCopiesThatFailedBefore() {
        let memory = Memory()
        memory.store.add(stream("AAA"))
        let model = PlaybackModel(incompatible: memory.store)
        model.use([stream("aaa"), stream("bbb")])
        #expect(model.streams.map(\.infohash) == ["bbb"])
    }

    @Test func countsTheCopiesItTries() {
        let model = PlaybackModel(incompatible: Memory().store)
        model.use([stream("aaa"), stream("bbb"), stream("ccc")])
        model.play()
        model.failed(stream("aaa"), .incompatible)
        #expect(model.notice?.contains("(2 / 3)") == true)
        model.failed(stream("bbb"), .unavailable("Nobody"))
        #expect(model.notice?.contains("(3 / 3)") == true)
        model.failed(stream("ccc"), .unavailable("Nobody"))
        // One can't play at all, so two are left to try again.
        model.play()
        model.failed(stream("bbb"), .unavailable("Nobody"))
        #expect(model.notice?.contains("(2 / 2)") == true)
    }

    @Test func playsTheChosenCopyFirstThenTheOthersInOrder() {
        let model = PlaybackModel(incompatible: Memory().store)
        model.use([stream("aaa"), stream("bbb"), stream("ccc")])
        model.choose(stream("bbb"))
        model.choose(stream("ccc"))
        #expect(model.streams.map(\.infohash) == ["ccc", "aaa", "bbb"])
        #expect(model.copies.map(\.infohash) == ["aaa", "bbb", "ccc"])

        model.play()
        model.failed(stream("ccc"), .incompatible)
        #expect(model.current?.infohash == "aaa")
        #expect(model.copies.map(\.infohash) == ["aaa", "bbb"])
        // It can't play, so it can't be chosen again either.
        model.choose(stream("ccc"))
        #expect(model.current?.infohash == "aaa")
    }

    @Test func remembersWhichCopyWasPicked() {
        let model = PlaybackModel(incompatible: Memory().store)
        model.use([stream("aaa"), stream("bbb")])
        #expect(model.chosen == nil)
        model.choose(stream("bbb"))
        #expect(model.chosen == stream("bbb"))
        model.use([stream("aaa"), stream("bbb")])
        #expect(model.chosen == nil)
    }

    @Test func aCopyThatWasPassedOverCanStillBeChosen() {
        let model = PlaybackModel(incompatible: Memory().store)
        model.use([stream("aaa"), stream("bbb")])
        model.play()
        model.failed(stream("aaa"), .unavailable("Nobody"))
        model.isPlaying = false
        model.choose(stream("aaa"))
        #expect(model.streams.map(\.infohash) == ["aaa", "bbb"])
    }

    @Test func closesWhenNoCopyIsLeft() {
        let model = PlaybackModel(incompatible: Memory().store)
        model.use([stream("aaa")])
        model.play()
        model.failed(stream("aaa"), .incompatible)
        #expect(!model.isPlaying)
        #expect(model.current == nil)
    }

    @Test func passesOverCopiesNobodySharesWithoutMarkingThem() {
        let memory = Memory()
        let model = PlaybackModel(incompatible: memory.store)
        model.use([stream("aaa"), stream("bbb"), stream("ccc")])
        model.play()
        #expect(model.stallLimit == 90)
        model.failed(stream("aaa"), .unavailable("Nobody"))
        #expect(model.isPlaying)
        #expect(model.current?.infohash == "bbb")
        #expect(model.problem == nil)
        model.failed(stream("bbb"), .incompatible)
        #expect(model.current?.infohash == "ccc")
        #expect(model.stallLimit == 180)
        #expect(memory.names.withLock { $0 } == ["bbb"])
    }

    @Test(arguments: [true, false])
    func startsOverWithCopiesThatMayWorkLater(unsharedLast: Bool) {
        let model = PlaybackModel(incompatible: Memory().store)
        let (unshared, broken) = (stream("aaa"), stream("bbb"))
        model.use(unsharedLast ? [broken, unshared] : [unshared, broken])
        model.play()
        for copy in model.streams { model.failed(copy, copy == unshared ? .unavailable("Nobody") : .incompatible) }
        #expect(!model.isPlaying)
        #expect(model.problem != nil)
        #expect(model.streams == [unshared])
        model.play()
        #expect(model.isPlaying)
        #expect(model.problem == nil)
    }

    @Test func aProblemHalfwayPicksUpAtTheSamePlace() {
        let memory = Memory()
        let model = PlaybackModel(incompatible: memory.store)
        model.use([stream("aaa"), stream("bbb")])
        model.play()
        let first = model.attempt

        // The same copy again, in a new player.
        model.failed(stream("aaa"), .interrupted("Stopped"), at: 600)
        #expect(model.isPlaying)
        #expect(model.current?.infohash == "aaa")
        #expect(model.startTime == 600)
        #expect(model.attempt > first)

        // It got much further, so it's still worth keeping.
        model.failed(stream("aaa"), .interrupted("Stopped"), at: 1_200)
        #expect(model.current?.infohash == "aaa")

        // Stuck at the same place, so the next copy takes over from there.
        model.failed(stream("aaa"), .interrupted("Stopped"), at: 1_210)
        #expect(model.isPlaying)
        #expect(model.current?.infohash == "bbb")
        #expect(model.startTime == 1_210)
        #expect(memory.names.withLock { $0.isEmpty })

        model.play()
        #expect(model.startTime == 0)
    }

    @Test func aCopyThatTurnsOutIncompatibleAfterStartingGivesWayToTheNext() {
        let memory = Memory()
        let model = PlaybackModel(incompatible: memory.store)
        model.use([stream("aaa"), stream("bbb"), stream("ccc")])
        model.play()
        model.started(stream("aaa"))
        model.failed(stream("aaa"), .incompatible, at: 42)
        #expect(model.isPlaying)
        #expect(model.current?.infohash == "bbb")
        #expect(model.startTime == 42)
        // The next one never starts, and the place isn't lost.
        model.failed(stream("bbb"), .incompatible)
        #expect(model.current?.infohash == "ccc")
        #expect(model.startTime == 42)
        #expect(memory.names.withLock { $0 } == ["aaa", "bbb"])
    }

    @Test func ignoresALateReportFromTheCopyBefore() {
        let model = PlaybackModel(incompatible: Memory().store)
        model.use([stream("aaa"), stream("bbb")])
        model.play()
        model.failed(stream("aaa"), .incompatible)
        model.failed(stream("aaa"), .incompatible)
        #expect(model.isPlaying)
        #expect(model.current?.infohash == "bbb")
    }

    @Test func forgetsTheOldestMarks() {
        let memory = Memory()
        for number in 0...IncompatibleStreams.limit { memory.store.add(stream("\(number)")) }
        #expect(memory.names.withLock { $0.count } == IncompatibleStreams.limit)
        #expect(!memory.store.contains(stream("0")))
    }
}

/// Uses the errors AVPlayer really gives, through the app's own loader.
@Suite(.timeLimit(.minutes(1)))
struct StreamCompatibilityTests {
    @MainActor private func playerError(bytes: Data, status: Int) async throws -> any Error {
        let loader = StreamingResourceLoader(infohash: "abc", fileName: nil, startEngine: { _, _, _, report in
            report(.selected(fileName: "Movie.mp4", byteCount: Int64(bytes.count)))
            report(.ready(URL(string: "http://localhost/")!))
            return {}
        }, fetch: { request in
            let parts = request.value(forHTTPHeaderField: "Range")!.dropFirst("bytes=".count).split(separator: "-").map { Int($0)! }
            return (bytes[parts[0]...parts[1]], HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        })
        let asset = AVURLAsset(url: URL(string: "popcorn://abc")!)
        asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "test"))
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        while item.status == .unknown { try await Task.sleep(for: .milliseconds(20)) }
        withExtendedLifetime((loader, player)) {}
        return try #require(item.error)
    }

    @Test func aFileThePlayerCannotReadIsIncompatible() async throws {
        // Starts like an MKV that was renamed to MP4.
        let bytes = Data([0x1A, 0x45, 0xDF, 0xA3]) + Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        #expect(StreamCompatibility.isIncompatible(try await playerError(bytes: bytes, status: 206)))
    }

    @Test func aFailedDownloadIsNotIncompatible() async throws {
        #expect(!StreamCompatibility.isIncompatible(try await playerError(bytes: Data(count: 1_000), status: 404)))
    }

    @Test func onlyAMissingFormatCountsAmongTorrentErrors() {
        #expect(StreamCompatibility.isIncompatible(StreamError.noPlayableFile))
        #expect(!StreamCompatibility.isIncompatible(StreamError.nobodySharing))
        #expect(!StreamCompatibility.isIncompatible(StreamError.needsConversion))
        #expect(!StreamCompatibility.isIncompatible(URLError(.timedOut)))
    }

    @Test func noticesWhenThereIsNoPicture() async throws {
        let video = try #require(Bundle.main.url(forResource: "PopcornSplash", withExtension: "mp4"))
        #expect(await StreamCompatibility.hasPicture(AVURLAsset(url: video)))

        // The same video, with its format renamed to one that doesn't exist.
        var bytes = try Data(contentsOf: video)
        let formats = ["avc1", "hvc1", "hev1"].map { Data($0.utf8) }
        for format in formats {
            while let found = bytes.range(of: format) { bytes.replaceSubrange(found, with: Data("zzzz".utf8)) }
        }
        let broken = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: broken) }
        try bytes.write(to: broken)
        #expect(await !StreamCompatibility.hasPicture(AVURLAsset(url: broken)))
    }
}

/// Runs the real player view, with a real video, to see that it starts where it was told to.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)))
struct MoviePlayerTests {
    private func player(in controller: UIViewController) -> AVPlayer? {
        (controller as? AVPlayerViewController)?.player ?? controller.children.lazy.compactMap(player(in:)).first
    }

    /// Plays a video as if it came from a torrent, until `end` or a failure.
    private func play(_ bytes: Data, named name: String, from start: Double, until end: Double) async throws -> (times: [Double], size: CGSize, failure: PlaybackFailure?) {
        let failures = Mutex<[PlaybackFailure]>([])
        let view = MoviePlayer(
            stream: Stream(url: URL(string: "popcorn://abc")!, infohash: "abc", fileName: nil), converts: true,
            makeLoader: { infohash, fileName, converts, stallLimit, onConverted, onFailure in
                StreamingResourceLoader(infohash: infohash, fileName: fileName, converts: converts, startEngine: { _, _, _, report in
                    report(.selected(fileName: name, byteCount: Int64(bytes.count)))
                    report(.ready(URL(string: "http://localhost/")!))
                    return {}
                }, fetch: { request in
                    let range = request.value(forHTTPHeaderField: "Range")!.dropFirst("bytes=".count).split(separator: "-").map { Int($0)! }
                    return (bytes[range[0]...range[1]], HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil, headerFields: nil)!)
                }, stallLimit: stallLimit, onConverted: onConverted, onFailure: onFailure)
            },
            startTime: start, onFailure: { failure, _ in failures.withLock { $0.append(failure) } })
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        var times: [Double] = []
        for _ in 0..<1000 where (times.last ?? 0) < end && failures.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(20))
            if let time = player(in: host)?.currentTime().seconds, time > 0 { times.append(time) }
        }
        return (times, player(in: host)?.currentItem?.presentationSize ?? .zero, failures.withLock { $0.first })
    }

    /// The test video has DTS sound, so both the container and the sound are converted.
    @Test(arguments: [(0.0, 1.0), (13, 14)])
    func convertsAnMKVWhileItPlays(start: Double, end: Double) async throws {
        let video = try #require(Bundle(for: Memory.self).url(forResource: "Converted", withExtension: "mkv"))
        let result = try await play(Data(contentsOf: video), named: "Movie.mkv", from: start, until: end)
        #expect(result.failure == nil)
        #expect((result.times.last ?? 0) >= end)
        #expect(result.size == CGSize(width: 320, height: 180))
        if start > 0 { #expect(result.times.allSatisfy { $0 > start - 0.5 }) }
    }

    @Test func anMKVThatCannotBeConvertedIsIncompatible() async throws {
        let bytes = Data([0x1A, 0x45, 0xDF, 0xA3]) + Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        #expect(try await play(bytes, named: "Movie.mkv", from: 0, until: 1).failure == .incompatible)
    }

    @Test func startsWhereTheLastPlayerStopped() async throws {
        let video = try #require(Bundle.main.url(forResource: "PopcornSplash", withExtension: "mp4"))
        let failures = Mutex<[PlaybackFailure]>([])
        let view = MoviePlayer(stream: Stream(url: video, infohash: nil, fileName: nil), startTime: 2,
                               onFailure: { failure, _ in failures.withLock { $0.append(failure) } })
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var times: [Double] = []
        for _ in 0..<200 where (times.last ?? 0) < 2.3 {
            try await Task.sleep(for: .milliseconds(20))
            if let time = player(in: host)?.currentTime().seconds { times.append(time) }
        }
        #expect((times.last ?? 0) >= 2.3)
        // It jumped there and didn't play the start first.
        #expect(!times.contains { $0 > 0.5 && $0 < 1.9 })
        #expect(failures.withLock { $0.isEmpty })
    }
}
