import Foundation
import UIKit

/// Background URLSession MJPEG stream parser that extracts JPEG frames directly
/// via SOI/EOI markers (0xFF 0xD8 ... 0xFF 0xD9) for broad server compatibility.
final class MJPEGStreamLoader: NSObject, ObservableObject, URLSessionDataDelegate {
    enum StreamState: Equatable {
        case idle
        case connecting
        case streaming
        case error(String)

        var statusText: String {
            switch self {
            case .idle:
                return "Calibration Grid"
            case .connecting:
                return "Connecting..."
            case .streaming:
                return "Live Stream"
            case .error(let message):
                return message
            }
        }
    }

    @Published private(set) var state: StreamState = .idle
    @Published private(set) var fps: Int = 0

    private static let maxBufferBytes = 8 * 1024 * 1024 // 8 MB safety cap
    private static let jpegSOI = Data([0xFF, 0xD8])
    private static let jpegEOI = Data([0xFF, 0xD9])

    private let lock = NSLock()
    private var latestImage: UIImage?
    private var latestFrameID: UInt64 = 0
    private var buffer = Data()
    private var currentTask: URLSessionDataTask?
    private var hasNotifiedStreaming = false

    // FPS tracking (updated on delegate queue)
    private var framesInWindow = 0
    private var windowStartTime = CFAbsoluteTimeGetCurrent()

    private lazy var delegateQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.visionirusu.mjpeg"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7 // Keep MJPEG stream open long-term
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    }()

    /// Connects to an MJPEG HTTP URL. Empty input disconnects and restores the calibration grid.
    func connect(to rawURL: String) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            disconnect()
            return
        }

        let normalized = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            disconnect(newState: .error("Invalid URL"))
            return
        }

        cancelCurrentTaskAndResetBuffers()

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let task = session.dataTask(with: request)
        lock.lock()
        currentTask = task
        hasNotifiedStreaming = false
        lock.unlock()

        DispatchQueue.main.async {
            self.state = .connecting
            self.fps = 0
        }

        task.resume()
    }

    /// Stops any active stream and clears the decoded frame so SceneKit reverts to the calibration grid.
    func disconnect() {
        disconnect(newState: .idle)
    }

    /// Returns the newest decoded UIImage only if it is newer than `lastFrameID`.
    /// Called synchronously from SceneKit's render loop without triggering SwiftUI redraws.
    func latestFrame(after lastFrameID: UInt64) -> (image: UIImage, frameID: UInt64)? {
        lock.lock()
        defer { lock.unlock() }
        guard latestFrameID != lastFrameID, let image = latestImage else {
            return nil
        }
        return (image, latestFrameID)
    }

    private func disconnect(newState: StreamState) {
        cancelCurrentTaskAndResetBuffers()
        DispatchQueue.main.async {
            self.state = newState
            self.fps = 0
        }
    }

    private func cancelCurrentTaskAndResetBuffers() {
        lock.lock()
        let taskToCancel = currentTask
        currentTask = nil
        buffer.removeAll(keepingCapacity: false)
        latestImage = nil
        latestFrameID &+= 1
        hasNotifiedStreaming = false
        framesInWindow = 0
        windowStartTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()

        taskToCancel?.cancel()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let isActiveTask = (dataTask === currentTask)
        lock.unlock()

        guard isActiveTask else {
            completionHandler(.cancel)
            return
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            completionHandler(.cancel)
            DispatchQueue.main.async {
                self.state = .error("HTTP \(http.statusCode)")
                self.fps = 0
            }
            return
        }

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard dataTask === currentTask else {
            lock.unlock()
            return
        }
        buffer.append(data)
        if buffer.count > Self.maxBufferBytes {
            buffer.removeAll(keepingCapacity: false)
            lock.unlock()
            return
        }
        let newestJPEG = extractLatestJPEGFrame()
        lock.unlock()

        guard let jpegData = newestJPEG, let image = UIImage(data: jpegData) else {
            return
        }

        var becameStreaming = false
        var measuredFPS: Int?

        lock.lock()
        if dataTask === currentTask {
            latestImage = image
            latestFrameID &+= 1

            if !hasNotifiedStreaming {
                hasNotifiedStreaming = true
                becameStreaming = true
            }

            framesInWindow += 1
            let now = CFAbsoluteTimeGetCurrent()
            let elapsed = now - windowStartTime
            if elapsed >= 1.0 {
                measuredFPS = Int(round(Double(framesInWindow) / elapsed))
                framesInWindow = 0
                windowStartTime = now
            }
        }
        lock.unlock()

        if becameStreaming || measuredFPS != nil {
            DispatchQueue.main.async {
                if becameStreaming {
                    self.state = .streaming
                }
                if let measuredFPS = measuredFPS {
                    self.fps = measuredFPS
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let isActiveTask = (task === currentTask)
        if isActiveTask {
            currentTask = nil
            latestImage = nil
            latestFrameID &+= 1
            buffer.removeAll(keepingCapacity: false)
        }
        lock.unlock()

        guard isActiveTask else { return }

        if let nsError = error as NSError?, nsError.code == NSURLErrorCancelled {
            return
        }

        let message = error?.localizedDescription ?? "Stream closed"
        DispatchQueue.main.async {
            self.state = .error(message)
            self.fps = 0
        }
    }

    /// Scans `buffer` (caller holds `lock`) and returns the most recent complete JPEG frame,
    /// discarding older queued frames to minimize glass-to-glass latency.
    private func extractLatestJPEGFrame() -> Data? {
        var latestFrame: Data?

        while true {
            guard let startRange = buffer.range(of: Self.jpegSOI) else {
                // Keep at most the trailing byte in case SOI spans chunk boundary
                if buffer.count > 1 {
                    buffer.removeSubrange(buffer.startIndex..<(buffer.endIndex - 1))
                }
                break
            }

            if startRange.lowerBound > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<startRange.lowerBound)
            }

            let searchStart = buffer.index(buffer.startIndex, offsetBy: 2)
            guard searchStart < buffer.endIndex,
                  let endRange = buffer.range(of: Self.jpegEOI, in: searchStart..<buffer.endIndex) else {
                break
            }

            let frameEnd = endRange.upperBound
            latestFrame = buffer.subdata(in: buffer.startIndex..<frameEnd)
            buffer.removeSubrange(buffer.startIndex..<frameEnd)
        }

        return latestFrame
    }

    deinit {
        currentTask?.cancel()
        session.invalidateAndCancel()
    }
}
