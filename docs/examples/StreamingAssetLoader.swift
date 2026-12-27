import AVFoundation
import UniformTypeIdentifiers

/// Bytes of one file that may still be downloading.
protocol ByteSource: Sendable {
    /// Final size of the complete file, not the bytes downloaded so far.
    var byteCount: Int64 { get }
    /// Suspends until the byte at `offset` is available, then returns 1...maxLength bytes from there.
    /// Must throw CancellationError when the task is cancelled. Must never return zero-filled gaps.
    func read(offset: Int64, maxLength: Int) async throws -> Data
}

/// Pattern: feed AVPlayer from a partial file. Never hand AVPlayer the path of an unfinished file.
/// AVPlayer asks for byte ranges in any order, including the end of the file when `moov` is last.
final class StreamingAssetLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// Must not be http, https or file, or AVFoundation bypasses the delegate.
    static let scheme = "pdstream"

    private let source: any ByteSource
    private let queue = DispatchQueue(label: "StreamingAssetLoader")
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]  // only touched on `queue`

    init(source: any ByteSource) { self.source = source }

    /// The resource loader keeps only a weak reference to its delegate: the caller must retain `self`.
    func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: URL(string: "\(Self.scheme)://film/movie.mp4")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    /// Call when playback ends.
    func cancelAll() {
        queue.async {
            self.tasks.values.forEach { $0.cancel() }
            self.tasks.removeAll()
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = UTType.mpeg4Movie.identifier  // a UTI, not a MIME type
            info.contentLength = source.byteCount
            info.isByteRangeAccessSupported = true
        }
        guard loadingRequest.dataRequest != nil else {
            loadingRequest.finishLoading()
            return true
        }
        let request = RequestBox(loadingRequest)
        let id = ObjectIdentifier(loadingRequest)
        tasks[id] = Task { [weak self, source] in
            let result = await Self.serve(request, from: source)
            guard let self else { return }
            self.queue.async {
                // A cancelled request was already removed and must not be finished again.
                guard self.tasks.removeValue(forKey: id) != nil else { return }
                switch result {
                case .success: request.value.finishLoading()
                case .failure(let error): request.value.finishLoading(with: error)
                }
            }
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    private static func serve(_ request: RequestBox, from source: any ByteSource) async -> Result<Void, any Error> {
        guard let data = request.value.dataRequest else { return .success(()) }
        var offset = data.requestedOffset
        let end = data.requestsAllDataToEndOfResource
            ? source.byteCount
            : min(source.byteCount, offset + Int64(data.requestedLength))
        do {
            while offset < end {
                try Task.checkCancellation()
                // Small chunks let playback start early and make cancellation quick.
                let chunk = try await source.read(offset: offset, maxLength: Int(min(end - offset, 256 * 1024)))
                try Task.checkCancellation()
                guard !chunk.isEmpty else { throw URLError(.cannotDecodeRawData) }
                data.respond(with: chunk)
                offset += Int64(chunk.count)
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private struct RequestBox: @unchecked Sendable {
        let value: AVAssetResourceLoadingRequest
        init(_ value: AVAssetResourceLoadingRequest) { self.value = value }
    }
}
