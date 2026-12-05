import CoreText
import CoreVideo
import Foundation
import IOSurface
import Vision

/// Sends AirPlay frames to the text recognition helper for text recognition.
/// When macOS clears Vision's model files to free disk space, the helper
/// exits and the next attempt starts a fresh one, so a run continues without
/// an app restart. Falls back to in-process recognition when the helper is
/// unavailable.
final class VisionTextRecognizer: @unchecked Sendable {
    static let shared = VisionTextRecognizer()
    /// The XPC service inside the app: its bundle ID plus ".vision".
    static let serviceName = (Bundle.main.bundleIdentifier ?? "autocore") + ".vision"

    /// A fresh helper rebuilds the model first, which takes one to two minutes on
    /// a busy Mac. Anything longer means the helper is stuck.
    private static let replyTimeout: TimeInterval = 150

    private enum Failure: Error {
        case model(String)
        case connection(String)
        case timeout
        case recognition(String)
    }

    private final class ReplyBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<[ScreenText], Failure>?
        let done = DispatchSemaphore(value: 0)

        func finish(_ result: Result<[ScreenText], Failure>) {
            lock.lock()
            let first = value == nil
            if first { value = result }
            lock.unlock()
            if first { done.signal() }
        }

        var result: Result<[ScreenText], Failure>? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var restarts = 0
    private var hasConnected = false
    private var serviceUnavailable = false
    /// When the model was last put back from the backup.
    private var lastRestore = Date.distantPast
    private var lastBackupCheck = Date.distantPast
    private var backingUp = false
    private let backupQueue = DispatchQueue(label: "autocore.vision.backup", qos: .utility)

    /// How often the helper was replaced; the run log reports changes.
    var restartCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return restarts
    }

    /// Whether frames reach the helper rather than the in-process fallback.
    var isUsingHelper: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasConnected && !serviceUnavailable
    }

    func recognize(_ pixelBuffer: CVPixelBuffer, languages: [String], minimumTextHeight: Double,
                   minimumConfidence: Double) throws -> [ScreenText] {
        lock.lock()
        let useService = !serviceUnavailable
        lock.unlock()
        guard useService, let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return try Self.recognizeInProcess(pixelBuffer, languages: languages,
                                               minimumTextHeight: minimumTextHeight,
                                               minimumConfidence: minimumConfidence)
        }
        var lastError: Error = Self.error("Text recognition did not start")
        var connectionFailures = 0
        for _ in 0..<3 {
            let connection = currentConnection()
            do {
                // Keep the frame alive so the decoder cannot reuse its surface
                // while the helper reads it.
                let lines = try withExtendedLifetime(pixelBuffer) {
                    try send(surface, on: connection, languages: languages,
                             minimumTextHeight: minimumTextHeight, minimumConfidence: minimumConfidence)
                }
                lock.lock()
                hasConnected = true
                lock.unlock()
                backUpModelIfNeeded()
                return lines
            } catch Failure.recognition(let message) {
                throw Self.error(message)
            } catch Failure.model(let message) {
                lastError = Self.error(message, code: 13)
                // The broken helper must be gone before the retry, or launchd
                // routes the next request to the same process.
                replace(connection, terminate: true)
                // Put the saved model back: seconds instead of a rebuild.
                restoreAfterModelFailure()
            } catch Failure.timeout {
                lastError = Self.error("Text recognition did not answer in time")
                replace(connection, terminate: true)
            } catch Failure.connection(let message) {
                connectionFailures += 1
                lastError = Self.error(message)
                replace(connection, terminate: false)
            }
        }
        if connectionFailures == 3 {
            lock.lock()
            if !hasConnected { serviceUnavailable = true }
            lock.unlock()
            return try Self.recognizeInProcess(pixelBuffer, languages: languages,
                                               minimumTextHeight: minimumTextHeight,
                                               minimumConfidence: minimumConfidence)
        }
        throw lastError
    }

    // MARK: - Rebuilding the model files

    /// The helper's compiled model. When the Mac runs out of space, macOS
    /// deletes the files in here but keeps the folders.
    static var modelCacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/\(serviceName)/com.apple.e5rt.e5bundlecache", isDirectory: true)
    }

    /// Whether macOS removed the model files: a model bundle is left without
    /// any file in it. No cache at all means the model was never built yet.
    static func modelFilesMissing(in cache: URL = modelCacheURL) -> Bool {
        guard let items = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: [.isRegularFileKey])
        else { return false }
        var bundles: [String] = []
        var files: [String] = []
        for case let url as URL in items {
            if url.pathExtension == "bundle" {
                bundles.append(url.path + "/")
            } else if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append(url.path)
            }
        }
        return bundles.contains { bundle in !files.contains { $0.hasPrefix(bundle) } }
    }

    /// Rebuild the model files on request: stop the helper, clear its cache
    /// and read a sample frame, which makes a fresh helper compile the model.
    /// Takes one to two minutes and blocks the caller.
    func rebuildModel() throws {
        lock.lock()
        let running = connection
        connection = nil
        serviceUnavailable = false
        lock.unlock()
        if let running { replace(running, terminate: true) }
        // The saved model first; a full rebuild only if it does not read.
        if Self.restoreModelBackup() {
            if let lines = try? recognize(try Self.sampleFrame(), languages: ["de-DE", "en-US"],
                                          minimumTextHeight: 0, minimumConfidence: 0.3),
               lines.contains(where: { $0.normalized.contains(Self.sampleWord) }) {
                return
            }
            lock.lock()
            let failed = connection
            connection = nil
            lock.unlock()
            if let failed { replace(failed, terminate: true) }
            try? FileManager.default.removeItem(at: Self.modelBackupURL)
        }
        try? FileManager.default.removeItem(at: Self.modelCacheURL)
        let lines = try recognize(try Self.sampleFrame(), languages: ["de-DE", "en-US"],
                                  minimumTextHeight: 0, minimumConfidence: 0.3)
        guard lines.contains(where: { $0.normalized.contains(Self.sampleWord) }) else {
            throw Self.error("The sample text was not read back")
        }
    }

    private static let sampleWord = "erkannt"

    /// An IOSurface-backed frame like AirPlay's, with a known word.
    static func sampleFrame() throws -> CVPixelBuffer {
        let width = 750, height = 400
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                  attributes, &buffer) == kCVReturnSuccess, let buffer else {
            throw error("The sample frame could not be created")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw error("The sample frame could not be drawn")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 48, nil)
        let text = NSAttributedString(string: "Text \(sampleWord)",
                                      attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        context.textPosition = CGPoint(x: 40, y: 170)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return buffer
    }

    private func currentConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let connection { return connection }
        let next = NSXPCConnection(serviceName: Self.serviceName)
        next.remoteObjectInterface = NSXPCInterface(with: TextRecognitionServiceProtocol.self)
        next.resume()
        connection = next
        return next
    }

    /// Drop a failed helper. The next request launches a fresh process,
    /// which rebuilds the model files macOS removed.
    private func replace(_ failed: NSXPCConnection, terminate: Bool) {
        lock.lock()
        if connection === failed {
            connection = nil
            restarts += 1
        }
        lock.unlock()
        let pid = failed.processIdentifier
        failed.invalidate()
        guard terminate, pid > 0 else { return }
        kill(pid, SIGKILL)
        for _ in 0..<60 where kill(pid, 0) == 0 { usleep(50_000) }
    }

    private func send(_ surface: IOSurface, on connection: NSXPCConnection, languages: [String],
                      minimumTextHeight: Double, minimumConfidence: Double) throws -> [ScreenText] {
        let box = ReplyBox()
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            box.finish(.failure(.connection(error.localizedDescription)))
        }
        guard let service = proxy as? TextRecognitionServiceProtocol else {
            throw Failure.connection("Text recognition helper is unavailable")
        }
        service.recognizeText(in: surface, languages: languages, minimumTextHeight: minimumTextHeight,
                              minimumConfidence: minimumConfidence) { data, message, modelFailure in
            if let data, let lines = try? JSONDecoder().decode([VisionTextLine].self, from: data) {
                box.finish(.success(lines.map(ScreenText.init)))
            } else if modelFailure {
                box.finish(.failure(.model(message ?? "Text recognition model failed")))
            } else {
                box.finish(.failure(.recognition(message ?? "Text recognition failed")))
            }
        }
        if box.done.wait(timeout: .now() + Self.replyTimeout) == .timedOut { throw Failure.timeout }
        guard let result = box.result else { throw Failure.timeout }
        return try result.get()
    }

    private static func error(_ message: String, code: Int = 1) -> NSError {
        NSError(domain: "TextRecognition", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func recognizeInProcess(_ pixelBuffer: CVPixelBuffer, languages: [String],
                                   minimumTextHeight: Double, minimumConfidence: Double) throws -> [ScreenText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false // Names must remain literal.
        request.minimumTextHeight = Float(minimumTextHeight)
        try VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:]).perform([request])
        return (request.results ?? []).compactMap { observation -> ScreenText? in
            guard let candidate = observation.topCandidates(1).first,
                  Double(candidate.confidence) >= minimumConfidence else { return nil }
            let box = observation.boundingBox
            return ScreenText(
                value: candidate.string,
                rect: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height),
                confidence: candidate.confidence
            )
        }
    }
}

// MARK: - Backup of the model files

extension VisionTextRecognizer {
    /// A copy of the helper's compiled model in Application Support, which
    /// macOS never clears to free space. Putting it back takes a second;
    /// rebuilding takes one to two minutes and pauses a run.
    static var modelBackupURL: URL {
        AppData.file("VisionModelBackup").appendingPathComponent("com.apple.e5rt.e5bundlecache", isDirectory: true)
    }

    /// The finished model bundles in a cache folder, as relative paths. Nil
    /// while one is missing its files or still being written.
    static func modelBundles(in folder: URL) -> Set<String>? {
        guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        else { return nil }
        var bundles: Set<String> = []
        var files: [String] = []
        for case let url as URL in items {
            let path = url.standardizedFileURL.path
            if url.pathExtension == "bundle" {
                if url.lastPathComponent.contains(".tmp.") { return nil }
                bundles.insert(path)
            } else if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append(path)
            }
        }
        guard !bundles.isEmpty, bundles.allSatisfy({ bundle in files.contains { $0.hasPrefix(bundle + "/") } }) else {
            return nil
        }
        let root = folder.standardizedFileURL.path + "/"
        return Set(bundles.map { String($0.dropFirst(root.count)) })
    }

    static var hasModelBackup: Bool { modelBundles(in: modelBackupURL) != nil }

    /// A finished model bundle lost its files. Bundles the helper is still
    /// writing (".tmp.") do not count, so a rebuild is never cut short.
    static func modelPurged(in cache: URL = modelCacheURL) -> Bool {
        guard let items = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: [.isRegularFileKey])
        else { return false }
        var bundles: [String] = []
        var files: [String] = []
        for case let url as URL in items {
            if url.pathExtension == "bundle" {
                if !url.lastPathComponent.contains(".tmp.") { bundles.append(url.path + "/") }
            } else if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append(url.path)
            }
        }
        return bundles.contains { bundle in !files.contains { $0.hasPrefix(bundle) } }
    }

    /// Replaces the helper's cache with the backup. Stop the helper first.
    @discardableResult
    static func restoreModelBackup() -> Bool {
        guard hasModelBackup else { return false }
        let manager = FileManager.default
        do {
            try? manager.removeItem(at: modelCacheURL)
            try manager.createDirectory(at: modelCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: modelBackupURL, to: modelCacheURL)
            return true
        } catch {
            NSLog("Restoring the text recognition model failed: %@", error.localizedDescription)
            return false
        }
    }

    /// Saves the helper's model when it reads fine and differs from the
    /// backup. Checks at most every ten minutes, off the caller's thread.
    func backUpModelIfNeeded() {
        lock.lock()
        guard !backingUp, Date().timeIntervalSince(lastBackupCheck) > 600 else {
            lock.unlock()
            return
        }
        backingUp = true
        lastBackupCheck = Date()
        lock.unlock()
        backupQueue.async { [self] in
            defer {
                lock.lock()
                backingUp = false
                lock.unlock()
            }
            guard let current = Self.modelBundles(in: Self.modelCacheURL),
                  current != Self.modelBundles(in: Self.modelBackupURL) else { return }
            let manager = FileManager.default
            let backup = Self.modelBackupURL
            let staging = backup.deletingLastPathComponent().appendingPathComponent("incoming", isDirectory: true)
            do {
                try? manager.removeItem(at: staging)
                try manager.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: Self.modelCacheURL, to: staging)
                // macOS may have cleared the cache while it was copied.
                guard Self.modelBundles(in: staging) == current else {
                    try? manager.removeItem(at: staging)
                    return
                }
                try? manager.removeItem(at: backup)
                try manager.moveItem(at: staging, to: backup)
            } catch {
                try? manager.removeItem(at: staging)
                NSLog("Saving the text recognition model failed: %@", error.localizedDescription)
            }
        }
    }

    /// After the helper reported missing model files. A backup that broke
    /// again right after being put back is deleted, so the helper rebuilds.
    fileprivate func restoreAfterModelFailure() {
        lock.lock()
        let recent = Date().timeIntervalSince(lastRestore) < 300
        lock.unlock()
        if recent {
            try? FileManager.default.removeItem(at: Self.modelBackupURL)
            return
        }
        if Self.restoreModelBackup() {
            lock.lock()
            lastRestore = Date()
            lock.unlock()
        }
    }

    /// macOS cleared the model while nothing read: stop the helper and put
    /// the backup back before a run needs it.
    func restoreMissingModel() -> Bool {
        guard Self.hasModelBackup, Self.modelPurged() else { return false }
        lock.lock()
        let running = connection
        connection = nil
        lock.unlock()
        if let running { replace(running, terminate: true) }
        let restored = Self.restoreModelBackup()
        if restored {
            lock.lock()
            lastRestore = Date()
            lock.unlock()
        }
        return restored
    }
}

extension ScreenText {
    init(_ line: VisionTextLine) {
        self.init(value: line.value,
                  rect: CGRect(x: line.x, y: line.y, width: line.width, height: line.height),
                  confidence: line.confidence)
    }
}
