import AVFoundation
import OSLog
import Synchronization
import PopcornTorrent
import Remuxer
import UniformTypeIdentifiers

/// Reasons a torrent cannot play, worded for the screen.
enum StreamError: LocalizedError {
    case noPlayableFile
    /// It could play, but only by converting it, and nobody asked for that.
    case needsConversion
    case nobodySharing

    var errorDescription: String? {
        switch self {
        case .noPlayableFile: "This video's format can't play on Apple TV."
        case .needsConversion: "This video has to be converted to play on Apple TV."
        case .nobodySharing: "Nobody seems to be sharing this right now."
        }
    }
}

/// Bridges AVPlayer range requests to a PopcornTorrent streamer.
/// The first request boots the engine from a magnet built from the infohash;
/// once the streamer reports a local server URL, each request is answered with
/// small HTTP range fetches against that URL. AVPlayer can't open MKV files, so those
/// are converted instead, and `onConverted` tells where to play the result.
final class StreamingResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// What the torrent engine reports. `selected` always comes before `ready`.
    enum EngineEvent: Sendable {
        case selected(fileName: String, byteCount: Int64)
        /// How much of the torrent has arrived, from 0 to 1.
        case progress(Float)
        case ready(URL)
        case failed(any Error)
    }

    /// Starts the engine for a magnet and preferred file name. The returned closure stops it.
    typealias StartEngine = (_ magnet: String, _ fileName: String?, _ converts: Bool, _ report: @escaping @Sendable (EngineEvent) -> Void) -> () -> Void
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Small chunks keep memory low, and stay inside the pieces the engine waits for before it answers.
    static let chunkSize: Int64 = 256 * 1024

    let infohash: String
    let fileName: String?
    /// Called once if the torrent fails, but not when `stop` ends it.
    private let onFailure: @Sendable (any Error) -> Void
    private let onConverted: @Sendable (URL) -> Void
    /// Whether an MKV file will do.
    private let converts: Bool

    private let logger = Logger(subsystem: "com.example.PopcornTime", category: "StreamingResourceLoader")
    private let startEngine: StartEngine
    private let fetch: Fetch
    /// Seconds without any progress before giving up on a torrent that nobody is sharing.
    private let stallLimit: TimeInterval

    // All mutable state below is touched only on `queue`.
    private let queue = DispatchQueue(label: "com.example.PopcornTime.StreamingResourceLoader")
    private var stopEngine: (() -> Void)?
    private var stallTimer: DispatchWorkItem?
    private var progress: Float = 0
    private var file: (name: String, byteCount: Int64)?
    private var streamURL: URL?
    private var failure: (any Error)?
    private var pending: [AVAssetResourceLoadingRequest] = []
    /// The one fetch in flight. The engine's server can only hold one waiting request at a time.
    private var current: (id: Int, request: AVAssetResourceLoadingRequest, task: Task<Void, Never>)?
    private var fetchCount = 0
    private var converter: PCRemuxStream?
    /// The read the converter is waiting for.
    private var converterRead: Task<Void, Never>?

    init(infohash: String, fileName: String?, converts: Bool = false,
         startEngine: @escaping StartEngine = StreamingResourceLoader.startTorrent,
         fetch: @escaping Fetch = { try await URLSession.shared.data(for: $0) },
         stallLimit: TimeInterval = 180,
         onConverted: @escaping @Sendable (URL) -> Void = { _ in },
         onFailure: @escaping @Sendable (any Error) -> Void = { _ in }) {
        self.infohash = infohash
        self.fileName = fileName
        self.converts = converts
        self.onConverted = onConverted
        self.startEngine = startEngine
        self.fetch = fetch
        self.stallLimit = stallLimit
        self.onFailure = onFailure
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        queue.async {
            // A failed engine never recovers, so waiting would hang the player.
            if let failure = self.failure {
                loadingRequest.finishLoading(with: failure)
                return
            }
            self.pending.append(loadingRequest)
            self.startIfNeeded()
            self.serveNext()
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        queue.async {
            self.pending.removeAll { $0 === loadingRequest }
            if let current = self.current, current.request === loadingRequest {
                current.task.cancel()
                self.current = nil
            }
            self.serveNext()
        }
    }

    /// Reconstructed magnet for the infohash; starts the engine exactly once.
    private func startIfNeeded() {
        guard stopEngine == nil else { return }
        restartStallTimer()
        logger.info("Starting torrent for \(self.infohash)")
        stopEngine = startEngine("magnet:?xt=urn:btih:\(infohash)", fileName, converts) { [weak self] event in
            self?.queue.async { [weak self] in self?.handle(event) }
        }
    }

    /// Ends the download. Without this the torrent keeps running after the player closes.
    func stop() {
        queue.async { self.fail(with: URLError(.cancelled)) }
    }

    private func restartStallTimer() {
        stallTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in self?.handle(.failed(StreamError.nobodySharing)) }
        stallTimer = timer
        queue.asyncAfter(deadline: .now() + stallLimit, execute: timer)
    }

    private func handle(_ event: EngineEvent) {
        guard failure == nil else { return }
        switch event {
        case .selected(let name, let byteCount):
            file = (name, byteCount)
            restartStallTimer()
        case .progress(let value):
            // Once the stream is ready, each fetch has its own time limit.
            guard streamURL == nil, value > progress else { return }
            progress = value
            restartStallTimer()
        case .ready(let url):
            logger.info("Stream ready at \(url.absoluteString)")
            streamURL = url
            stallTimer?.cancel()
            if let file, Self.needsConversion(file.name) {
                convert(url, byteCount: file.byteCount)
            } else {
                serveNext()
            }
        case .failed(let error):
            logger.error("Torrent failed: \(error.localizedDescription)")
            onFailure(error)
            fail(with: error)
        }
    }

    /// Stops everything for good, and answers every waiting request.
    private func fail(with error: any Error) {
        guard failure == nil else { return }
        failure = error
        stallTimer?.cancel()
        converterRead?.cancel()
        if let converter {
            DispatchQueue.main.async { converter.stop() }
        }
        converter = nil
        current?.task.cancel()
        current = nil
        let waiting = pending
        pending.removeAll()
        for request in waiting { request.finishLoading(with: error) }
        stopEngine?()
        stopEngine = nil
    }

    /// The player's own requests stay unanswered. It gets a new address to play instead.
    private func convert(_ url: URL, byteCount: Int64) {
        let converter = PCRemuxStream(size: byteCount, language: Locale.current.language.languageCode?.identifier(.alpha3)) { [weak self] offset, length in
            self?.readForConverter(url, offset: offset, length: length)
        }
        self.converter = converter
        DispatchQueue.main.async { [onConverted, weak self] in
            converter.start(ready: { onConverted($0) }, failure: { [weak self] unsupported in
                let error: any Error = unsupported ? StreamError.noPlayableFile : URLError(.networkConnectionLost)
                self?.queue.async { [weak self] in self?.handle(.failed(error)) }
            })
        }
    }

    /// Blocks the converter's own queue until the bytes are there. `stop` ends the wait.
    private func readForConverter(_ url: URL, offset: Int64, length: Int) -> Data? {
        let request = Self.request(url, from: offset, through: offset + Int64(length) - 1)
        let answer = Answer()
        let hasStarted = queue.sync {
            guard failure == nil else { return false }
            converterRead = Task { [fetch] in
                let bytes = try? await Self.partialAnswer(to: request, fetch: fetch)
                answer.bytes.withLock { $0 = bytes }
                answer.isReady.signal()
            }
            return true
        }
        guard hasStarted else { return nil }
        answer.isReady.wait()
        return answer.bytes.withLock { $0 }
    }

    /// Carries bytes to the converter's thread.
    private final class Answer: Sendable {
        let bytes = Mutex<Data?>(nil)
        let isReady = DispatchSemaphore(value: 0)
    }

    /// Missing pieces are downloaded before the server answers, which can take a while.
    private static func request(_ url: URL, from first: Int64, through last: Int64) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.setValue("bytes=\(first)-\(last)", forHTTPHeaderField: "Range")
        return request
    }

    private static func partialAnswer(to request: URLRequest, fetch: Fetch) async throws -> Data {
        let (bytes, response) = try await fetch(request)
        // Anything but a partial answer is an error page or the wrong bytes.
        guard (response as? HTTPURLResponse)?.statusCode == 206, !bytes.isEmpty else {
            throw URLError(.badServerResponse)
        }
        return bytes
    }

    /// Fetches one chunk for the oldest request, then moves it to the back so
    /// a long read cannot starve the others.
    private func serveNext() {
        guard current == nil, converter == nil, let streamURL, let file else { return }
        while let request = pending.first {
            if let info = request.contentInformationRequest {
                let type = UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .mpeg4Movie
                info.contentType = type.identifier
                info.contentLength = file.byteCount
                info.isByteRangeAccessSupported = true
            }
            guard let data = request.dataRequest, data.currentOffset < end(of: data, in: file.byteCount) else {
                pending.removeFirst()
                request.finishLoading()
                continue
            }
            let last = min(data.currentOffset + Self.chunkSize, end(of: data, in: file.byteCount)) - 1
            let chunk = Self.request(streamURL, from: data.currentOffset, through: last)
            fetchCount += 1
            current = (fetchCount, request, Task { [weak self, fetch, chunk, id = fetchCount] in
                let result: Result<Data, any Error>
                do {
                    result = .success(try await Self.partialAnswer(to: chunk, fetch: fetch))
                } catch {
                    result = .failure(error)
                }
                self?.queue.async { [weak self] in self?.finishChunk(result, id: id) }
            })
            return
        }
    }

    private func finishChunk(_ result: Result<Data, any Error>, id: Int) {
        // A cancelled fetch was already replaced and must not touch its request again.
        guard let request = current?.request, current?.id == id else { return }
        current = nil
        pending.removeAll { $0 === request }
        switch result {
        case .success(let bytes):
            request.dataRequest?.respond(with: bytes)
            pending.append(request)
        case .failure(let error):
            request.finishLoading(with: error)
        }
        serveNext()
    }

    private func end(of data: AVAssetResourceLoadingDataRequest, in byteCount: Int64) -> Int64 {
        data.requestsAllDataToEndOfResource
            ? byteCount
            : min(byteCount, data.requestedOffset + Int64(data.requestedLength))
    }

    /// The engine reports its server as 0.0.0.0, which App Transport Security blocks.
    /// The loopback address reaches the same server and is allowed.
    static func loopback(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.host = "127.0.0.1"
        return components.url ?? url
    }

    /// The file to play: the one the finder named, otherwise the largest, which skips samples and extras.
    /// Nil when there is nothing AVPlayer can open, since it cannot play MKV, AVI or WebM.
    /// With `converts`, an MKV file will do if there is nothing better.
    /// `preferred` is matched as a normalised substring so that `"Example.Story"` in the finder
    /// still matches an engine file named `"Example.Story.1080p.mp4"`.
    static func playableFile(names: [String], sizes: [Int64], preferred: String?, converts: Bool = false) -> Int? {
        var playable = names.indices.filter { Self.playableExtensions.contains((names[$0] as NSString).pathExtension.lowercased()) }
        if converts {
            let convertible = names.indices.filter { needsConversion(names[$0]) }
            // An MP4 beside a much larger MKV is a sample or an extra.
            let largest = playable.map { sizes[$0] }.max() ?? 0
            if (convertible.map { sizes[$0] }.max() ?? 0) > largest * 2 { playable = convertible }
        }
        guard !playable.isEmpty else { return nil }
        if let preferred, !preferred.isEmpty {
            let stem = Self.fileStem(preferred)
            // Exact normalised match first, then substring, so the closest name wins.
            if let hit = playable.first(where: { Self.fileStem(names[$0]) == stem }) { return hit }
            if let hit = playable.first(where: { Self.fileStem(names[$0]).contains(stem) }) { return hit }
        }
        return playable.max { sizes[$0] < sizes[$1] }
    }

    /// The converter only reads MKV files.
    static func needsConversion(_ name: String) -> Bool {
        (name as NSString).pathExtension.lowercased() == "mkv"
    }

    /// Extensions AVPlayer can open natively.
    private static let playableExtensions: Set<String> = ["mp4", "m4v", "mov"]

    /// Lowercased stem of a filename: no directory, no extension, no dots.
    /// `"Movie.Name/Example.Story.1080p.MP4"` → `"examplestory1080p"`.
    private static func fileStem(_ name: String) -> String {
        let base = (name as NSString).lastPathComponent
        let withoutExtension = (base as NSString).deletingPathExtension
        return withoutExtension.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Removes what earlier torrents left behind: whole downloads if the app was closed
    /// mid-movie, and scraps the engine writes after it stops. Only one movie plays at a time.
    private static func clearLeftovers() {
        guard let directory = PTTorrentStreamer.downloadDirectory() else { return }
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// Holds the streamer. Only touched on the main queue.
    private final class StreamerBox: @unchecked Sendable {
        var streamer: PTTorrentStreamer?
    }

    /// The real engine.
    static func startTorrent(magnet: String, fileName: String?, converts: Bool, report: @escaping @Sendable (EngineEvent) -> Void) -> () -> Void {
        // The engine's web server aborts the app if it is first created off the main thread.
        let box = StreamerBox()
        DispatchQueue.main.async {
            clearLeftovers()
            box.streamer = makeStreamer(magnet: magnet, fileName: fileName, converts: converts, report: report)
        }
        // The data goes too, or every movie opened would stay on the Apple TV.
        return {
            DispatchQueue.main.async {
                box.streamer?.cancelStreamingAndDeleteData(true)
                box.streamer = nil
            }
        }
    }

    /// Separate from `startTorrent` so its callbacks, which arrive on the engine's own threads, are not tied to the main actor.
    private static func makeStreamer(magnet: String, fileName: String?, converts: Bool,
                                     report: @escaping @Sendable (EngineEvent) -> Void) -> PTTorrentStreamer {
        let streamer = PTTorrentStreamer()
        // The Apple TV has little storage to spare, so the video is never written to it.
        streamer.storesInMemory = true
        streamer.startStreaming(fromMultiTorrentFileOrMagnetLink: magnet,
                                progress: { report(.progress($0.totalProgress)) },
                                readyToPlay: { videoFileURL, _ in report(.ready(loopback(videoFileURL))) },
                                failure: { report(.failed($0)) },
                                selectFileToStream: { names, sizes in
            let sizes = sizes.map(\.int64Value)
            guard let index = playableFile(names: names, sizes: sizes, preferred: fileName, converts: converts) else {
                report(.failed(names.contains(where: needsConversion) ? StreamError.needsConversion : .noPlayableFile))
                // The engine insists on an answer, so give it the least to download before it stops.
                return Int32(sizes.indices.min { sizes[$0] < sizes[$1] } ?? 0)
            }
            // The streamer's own `fileSize` can cover the whole torrent, so use the size of this file.
            report(.selected(fileName: names[index], byteCount: sizes[index]))
            return Int32(index)
        })
        return streamer
    }
}
