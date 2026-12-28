import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import PopcornTime

/// Counts what the loader did, from any thread.
private final class Log: Sendable {
    let starts = Mutex(0)
    let stops = Mutex(0)
    let ranges = Mutex<[Range<Int>]>([])
    let cancelled = Mutex(false)
}

/// A few seconds of noise in an MPEG-4 file, big enough to need several chunks.
private func sampleFile() throws -> Data {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    do {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 441_000))
        buffer.frameLength = 441_000
        for frame in 0..<441_000 { buffer.floatChannelData![0][frame] = .random(in: -0.5...0.5) }
        try file.write(from: buffer)
    }
    return try Data(contentsOf: url)
}

/// Passes requests on and remembers the first, so a test can cancel it the way AVFoundation does.
private final class Spy: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let loader: StreamingResourceLoader
    /// Written before the loader sees the request, and read only after it has fetched.
    private(set) var request: AVAssetResourceLoadingRequest?

    init(_ loader: StreamingResourceLoader) { self.loader = loader }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if request == nil { request = loadingRequest }
        return loader.resourceLoader(resourceLoader, shouldWaitForLoadingOfRequestedResource: loadingRequest)
    }
}

private func asset(_ loader: StreamingResourceLoader) -> AVURLAsset {
    let asset = AVURLAsset(url: URL(string: "popcorn://abc")!)
    asset.resourceLoader.setDelegate(loader, queue: DispatchQueue(label: "test"))
    return asset
}

private func range(of request: URLRequest) -> Range<Int> {
    let parts = request.value(forHTTPHeaderField: "Range")!.dropFirst("bytes=".count).split(separator: "-").map { Int($0)! }
    return parts[0]..<(parts[1] + 1)
}

private func loader(size: Int, log: Log, fetch: @escaping StreamingResourceLoader.Fetch) -> StreamingResourceLoader {
    StreamingResourceLoader(infohash: "abc", fileName: nil, startEngine: { _, _, report in
        log.starts.withLock { $0 += 1 }
        report(.selected(fileName: "Movie.mp4", byteCount: Int64(size)))
        report(.ready(URL(string: "http://localhost/")!))
        return { log.stops.withLock { $0 += 1 } }
    }, fetch: fetch)
}

private func answer(_ request: URLRequest, status: Int) -> URLResponse {
    HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
}

@Suite(.timeLimit(.minutes(1)))
struct StreamingResourceLoaderTests {
    @Test func playsAFileInSmallChunks() async throws {
        let file = try sampleFile()
        let log = Log()
        let loader = loader(size: file.count, log: log) { request in
            let range = range(of: request)
            log.ranges.withLock { $0.append(range) }
            return (file[range], answer(request, status: 206))
        }
        let asset = asset(loader)
        #expect(try await asset.load(.isPlayable))
        #expect(abs(try await asset.load(.duration).seconds - 10) < 0.5)

        // Reading every sample proves the bytes arrive complete and in order.
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        while output.copyNextSampleBuffer() != nil {}
        #expect(reader.status == .completed)

        let ranges = log.ranges.withLock { $0 }
        #expect(ranges.count > 1)
        #expect(ranges.allSatisfy { $0.count <= Int(StreamingResourceLoader.chunkSize) && $0.upperBound <= file.count })
        #expect(log.starts.withLock { $0 } == 1)
        withExtendedLifetime(loader) {}
    }

    @Test func failsLaterRequestsAfterTheTorrentFails() async {
        let log = Log()
        let loader = StreamingResourceLoader(infohash: "abc", fileName: nil, startEngine: { _, _, report in
            log.starts.withLock { $0 += 1 }
            report(.failed(URLError(.cannotFindHost)))
            return { log.stops.withLock { $0 += 1 } }
        }, fetch: { _ in throw URLError(.unknown) })
        // The second load arrives after the failure and used to wait forever.
        for _ in 0..<2 {
            await #expect(throws: (any Error).self) { _ = try await asset(loader).load(.duration) }
        }
        #expect(log.starts.withLock { $0 } == 1)
    }

    @Test func doesNotTreatAnErrorPageAsVideo() async {
        let loader = loader(size: 1_000, log: Log()) { (Data("Not found".utf8), answer($0, status: 404)) }
        await #expect(throws: (any Error).self) { _ = try await asset(loader).load(.duration) }
    }

    @Test func stopsFetchingWhenThePlayerCancels() async throws {
        let log = Log()
        let loader = loader(size: 1_000_000, log: log) { request in
            log.ranges.withLock { $0.append(range(of: request)) }
            do { try await Task.sleep(for: .seconds(30)) } catch {
                log.cancelled.withLock { $0 = true }
                throw error
            }
            return (Data(), answer(request, status: 206))
        }
        let spy = Spy(loader)
        let asset = AVURLAsset(url: URL(string: "popcorn://abc")!)
        asset.resourceLoader.setDelegate(spy, queue: DispatchQueue(label: "test"))
        let load = Task { try await asset.load(.duration) }
        while log.ranges.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }

        let request = try #require(spy.request)
        loader.resourceLoader(asset.resourceLoader, didCancel: request)
        for _ in 0..<200 where !log.cancelled.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(log.cancelled.withLock { $0 })

        // The loader has let go of the request, so end it here to release the asset.
        request.finishLoading(with: URLError(.cancelled))
        _ = await load.result
    }

    @Test func usesAnAddressTheSystemAllows() {
        let url = StreamingResourceLoader.loopback(URL(string: "http://0.0.0.0:50321/")!)
        #expect(url.absoluteString == "http://127.0.0.1:50321/")
    }

    @Test func stoppingEndsTheTorrentOnce() async throws {
        let log = Log()
        let loader = loader(size: 1_000, log: log) { _ in
            try await Task.sleep(for: .seconds(30))
            throw URLError(.unknown)
        }
        let load = Task { try await asset(loader).load(.duration) }
        while log.starts.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        loader.stop()
        loader.stop()
        await #expect(throws: (any Error).self) { _ = try await load.value }
        #expect(log.stops.withLock { $0 } == 1)
    }

    @Test func givesUpWhenNobodySharesTheTorrent() async {
        let log = Log()
        let loader = StreamingResourceLoader(infohash: "abc", fileName: nil, startEngine: { _, _, _ in
            { log.stops.withLock { $0 += 1 } }
        }, fetch: { _ in throw URLError(.unknown) }, stallLimit: 0.2)
        await #expect(throws: (any Error).self) { _ = try await asset(loader).load(.duration) }
        #expect(log.stops.withLock { $0 } == 1)
    }

    @Test func picksAFileThePlayerCanOpen() {
        func pick(_ names: [String], _ sizes: [Int64], _ preferred: String? = nil) -> Int? {
            StreamingResourceLoader.playableFile(names: names, sizes: sizes, preferred: preferred)
        }
        #expect(pick(["Movie.mkv", "Sample.mp4", "Movie.MP4"], [900, 10, 800], "Movie.mkv") == 2)
        #expect(pick(["A.mp4", "B.m4v"], [900, 10], "B.m4v") == 1)
        #expect(pick(["Readme.txt", "Movie.avi"], [1, 900]) == nil)
    }

    @Test func picksAnMKVWhenThereIsNoMP4OfTheMovie() {
        func pick(_ names: [String], _ sizes: [Int64], _ preferred: String? = nil) -> Int? {
            StreamingResourceLoader.playableFile(names: names, sizes: sizes, preferred: preferred)
        }
        #expect(pick(["Readme.txt", "Movie.mkv"], [1, 900]) == 1)
        #expect(pick(["Movie.mkv", "Sample.mp4"], [900, 10]) == 0)
        // No need to convert when the same movie is there as an MP4.
        #expect(pick(["Movie.mkv", "Movie.mp4"], [900, 800]) == 1)
        #expect(pick(["Movie-sample.mp4", "Movie.mkv"], [10, 900], "Movie.mkv") == 1)
        #expect(pick(["Movie-sample.mp4", "Movie.1080p.mkv"], [10, 900], "Movie") == 1)
    }

    @Test func explainsAFailureOnceButNotAStop() async {
        let messages = Mutex<[String]>([])
        func loader(_ event: StreamingResourceLoader.EngineEvent?) -> StreamingResourceLoader {
            StreamingResourceLoader(infohash: "abc", fileName: nil, startEngine: { _, _, report in
                if let event { report(event); report(event) }
                return {}
            }, fetch: { _ in throw URLError(.unknown) }, stallLimit: 0.2, onFailure: { error in
                messages.withLock { $0.append(error.localizedDescription) }
            })
        }
        let unplayable = loader(.failed(StreamError.noPlayableFile))
        await #expect(throws: (any Error).self) { _ = try await asset(unplayable).load(.duration) }
        let unshared = loader(nil)
        await #expect(throws: (any Error).self) { _ = try await asset(unshared).load(.duration) }
        let stopped = loader(nil)
        stopped.stop()
        await #expect(throws: (any Error).self) { _ = try await asset(stopped).load(.duration) }
        #expect(messages.withLock { $0 } == [
            "This video's format can't play on Apple TV.", "Nobody seems to be sharing this right now.",
        ])
    }

    @Test func picksTheFilmOutOfARealFolder() {
        let names = ["Big Buck Bunny.en.srt", "poster.jpg", "Trailer.mp4", "Big Buck Bunny.mp4", "Extras.mkv"]
        let index = StreamingResourceLoader.playableFile(names: names, sizes: [1, 2, 30, 276, 900], preferred: "Big Buck Bunny")
        #expect(index == 3)
    }
}
