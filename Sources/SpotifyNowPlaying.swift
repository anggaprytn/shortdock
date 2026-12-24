import AppKit
import CoreGraphics
import Foundation
import ImageIO

enum SpotifyPlaybackState: String, Equatable, Sendable {
    case playing
    case paused
    case stopped
    case closed
    case automationDenied
    case unavailable
}

struct SpotifyRotaryFeedbackConfiguration: Codable, Equatable {
    static let allowedDurationSeconds = 1...30

    var isEnabled: Bool
    var targetKey: Int
    var durationSeconds: Int

    init(isEnabled: Bool = true, targetKey: Int = 5, durationSeconds: Int = 5) {
        self.isEnabled = isEnabled
        self.targetKey = min(6, max(1, targetKey))
        self.durationSeconds = min(
            Self.allowedDurationSeconds.upperBound,
            max(Self.allowedDurationSeconds.lowerBound, durationSeconds)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, targetKey, durationSeconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: (try? values.decode(Bool.self, forKey: .isEnabled)) ?? true,
            targetKey: (try? values.decode(Int.self, forKey: .targetKey)) ?? 5,
            durationSeconds: (try? values.decode(Int.self, forKey: .durationSeconds)) ?? 5
        )
    }
}

struct SpotifyNowPlayingSnapshot: Equatable, Sendable {
    let state: SpotifyPlaybackState
    let trackID: String?
    let title: String?
    let artist: String?
    let album: String?
    let artworkURL: String?
    let artworkData: Data?

    static func status(_ state: SpotifyPlaybackState) -> SpotifyNowPlayingSnapshot {
        SpotifyNowPlayingSnapshot(
            state: state,
            trackID: nil,
            title: nil,
            artist: nil,
            album: nil,
            artworkURL: nil,
            artworkData: nil
        )
    }

    var hasDisplayableArtwork: Bool {
        (state == .playing || state == .paused)
            && artworkURL != nil
            && artworkData != nil
    }
}

struct SpotifyRotaryFeedbackSession: Equatable {
    let slot: LCDArtworkSlot
    let generation: UInt64
    private(set) var snapshot: SpotifyNowPlayingSnapshot
    private(set) var expiresAtUptime: TimeInterval

    init(
        slot: LCDArtworkSlot,
        generation: UInt64,
        snapshot: SpotifyNowPlayingSnapshot,
        durationSeconds: Int,
        confirmedAtUptime: TimeInterval
    ) {
        self.slot = slot
        self.generation = generation
        self.snapshot = snapshot
        expiresAtUptime = confirmedAtUptime + TimeInterval(durationSeconds)
    }

    mutating func recordConfirmedTrack(
        _ snapshot: SpotifyNowPlayingSnapshot,
        durationSeconds: Int,
        at uptime: TimeInterval
    ) {
        self.snapshot = snapshot
        expiresAtUptime = uptime + TimeInterval(durationSeconds)
    }

    func hasExpired(at uptime: TimeInterval) -> Bool {
        uptime >= expiresAtUptime
    }
}

struct SpotifyNowPlayingDiagnostics: Equatable, Sendable {
    let pollCount: Int
    let artworkDownloadAttempts: Int
    let successfulArtworkDownloads: Int
    let artworkCacheHits: Int
    let downloadedBytes: Int
    let totalPollMilliseconds: Double
    let maximumPollMilliseconds: Double
    let cachedArtworkEntries: Int
    let cachedArtworkBytes: Int
}

private final class SpotifyArtworkMemoryCache: @unchecked Sendable {
    private struct Entry {
        let data: Data
        var lastAccess: UInt64
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var accessCounter: UInt64 = 0
    private var byteCount = 0
    private let maximumEntries = 16
    private let maximumBytes = 8 * 1_024 * 1_024

    func data(for identity: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[identity] else { return nil }
        accessCounter &+= 1
        entry.lastAccess = accessCounter
        entries[identity] = entry
        return entry.data
    }

    func insert(_ data: Data, for identity: String) {
        guard data.count <= maximumBytes else { return }
        lock.lock()
        defer { lock.unlock() }
        if let existing = entries.removeValue(forKey: identity) {
            byteCount -= existing.data.count
        }
        accessCounter &+= 1
        entries[identity] = Entry(data: data, lastAccess: accessCounter)
        byteCount += data.count
        while entries.count > maximumEntries || byteCount > maximumBytes {
            guard let oldest = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess }) else { break }
            byteCount -= oldest.value.data.count
            entries.removeValue(forKey: oldest.key)
        }
    }

    func counts() -> (entries: Int, bytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (entries.count, byteCount)
    }
}

/// One provider is shared by every visible Spotify Now Playing key. It reads
/// Spotify's installed AppleScript dictionary and keeps downloaded covers in
/// a small in-memory LRU cache.
final class SpotifyNowPlayingProvider: @unchecked Sendable {
    static let shared = SpotifyNowPlayingProvider()

    static let refreshInterval: TimeInterval = 2.5
    static let artworkMaximumBytes = 2 * 1_024 * 1_024
    static let artworkRetryInterval: TimeInterval = 20

    private struct Counters {
        var pollCount = 0
        var artworkDownloadAttempts = 0
        var successfulArtworkDownloads = 0
        var artworkCacheHits = 0
        var downloadedBytes = 0
        var totalPollMilliseconds = 0.0
        var maximumPollMilliseconds = 0.0
    }

    private let artworkCache = SpotifyArtworkMemoryCache()
    private let retryLock = NSLock()
    private var retryAfterByIdentity: [String: Date] = [:]
    private let metricsLock = NSLock()
    private var counters = Counters()

    static let metadataAppleScriptSource = """
    tell application id "com.spotify.client"
        with timeout of 3 seconds
            set playbackState to player state as text
            if playbackState is "stopped" then return playbackState
            set currentTrack to current track
            set fieldDelimiter to ASCII character 31
            return playbackState & fieldDelimiter & (id of currentTrack) & fieldDelimiter & (name of currentTrack) & fieldDelimiter & (artist of currentTrack) & fieldDelimiter & (album of currentTrack) & fieldDelimiter & (artwork url of currentTrack)
        end timeout
    end tell
    """

    func diagnostics() -> SpotifyNowPlayingDiagnostics {
        metricsLock.lock()
        let current = counters
        metricsLock.unlock()
        let cache = artworkCache.counts()
        return SpotifyNowPlayingDiagnostics(
            pollCount: current.pollCount,
            artworkDownloadAttempts: current.artworkDownloadAttempts,
            successfulArtworkDownloads: current.successfulArtworkDownloads,
            artworkCacheHits: current.artworkCacheHits,
            downloadedBytes: current.downloadedBytes,
            totalPollMilliseconds: current.totalPollMilliseconds,
            maximumPollMilliseconds: current.maximumPollMilliseconds,
            cachedArtworkEntries: cache.entries,
            cachedArtworkBytes: cache.bytes
        )
    }

    func poll(cancellation: LiveTileCancellationToken) -> SpotifyNowPlayingSnapshot {
        let startedAt = ProcessInfo.processInfo.systemUptime
        var downloadAttempted = false
        var cacheHit = false
        var successfulBytes = 0
        defer {
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
            metricsLock.lock()
            counters.pollCount += 1
            if downloadAttempted { counters.artworkDownloadAttempts += 1 }
            if cacheHit { counters.artworkCacheHits += 1 }
            if successfulBytes > 0 {
                counters.successfulArtworkDownloads += 1
                counters.downloadedBytes += successfulBytes
            }
            counters.totalPollMilliseconds += elapsed
            counters.maximumPollMilliseconds = max(counters.maximumPollMilliseconds, elapsed)
            metricsLock.unlock()
        }

        guard !cancellation.isCancelled else { return .status(.unavailable) }
        guard spotifyIsRunning else { return .status(.closed) }
        guard let firstRead = Self.readCurrentTrack() else { return .status(.unavailable) }
        guard firstRead.state == .playing || firstRead.state == .paused else {
            return .status(firstRead.state)
        }
        guard let firstTrack = firstRead.track else { return .status(.unavailable) }

        var artworkData: Data?
        if let artworkURL = Self.validArtworkURL(firstTrack.artworkURL) {
            let identity = artworkURL.absoluteString
            if let cached = artworkCache.data(for: identity) {
                cacheHit = true
                artworkData = cached
            } else if shouldAttemptArtwork(for: identity) {
                downloadAttempted = true
                let downloader = BoundedSpotifyArtworkDownloader()
                if let downloaded = downloader.download(artworkURL, cancellation: cancellation),
                   SpotifyNowPlayingArtworkRenderer.isValidArtworkData(downloaded) {
                    artworkCache.insert(downloaded, for: identity)
                    successfulBytes = downloaded.count
                    artworkData = downloaded
                    clearArtworkRetry(for: identity)
                } else {
                    scheduleArtworkRetry(for: identity)
                }
            }
        }

        guard !cancellation.isCancelled else { return .status(.unavailable) }
        guard downloadAttempted else { return snapshot(from: firstRead, artworkData: artworkData) }
        guard spotifyIsRunning else { return .status(.closed) }
        guard let confirmation = Self.readCurrentTrack() else { return .status(.unavailable) }
        guard confirmation.state == .playing || confirmation.state == .paused else {
            return .status(confirmation.state)
        }
        guard confirmation.state == firstRead.state,
              let confirmedTrack = confirmation.track,
              confirmedTrack.id == firstTrack.id,
              confirmedTrack.artworkURL == firstTrack.artworkURL else {
            // The track changed during the image request. Its metadata is not
            // published with the old image; the next 2.5-second poll retries.
            return snapshot(from: confirmation, artworkData: nil)
        }

        return snapshot(from: firstRead, artworkData: artworkData)
    }

    private var spotifyIsRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.spotify.client" }
    }

    private func snapshot(from read: SpotifyTrackRead, artworkData: Data?) -> SpotifyNowPlayingSnapshot {
        guard let track = read.track else { return .status(read.state) }
        return SpotifyNowPlayingSnapshot(
            state: read.state,
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            artworkURL: Self.validArtworkURL(track.artworkURL)?.absoluteString,
            artworkData: artworkData
        )
    }

    private func shouldAttemptArtwork(for identity: String) -> Bool {
        retryLock.lock()
        defer { retryLock.unlock() }
        return retryAfterByIdentity[identity].map { $0 <= Date() } ?? true
    }

    private func scheduleArtworkRetry(for identity: String) {
        retryLock.lock()
        retryAfterByIdentity[identity] = Date().addingTimeInterval(Self.artworkRetryInterval)
        if retryAfterByIdentity.count > 32 {
            let oldest = retryAfterByIdentity.min(by: { $0.value < $1.value })?.key
            if let oldest { retryAfterByIdentity.removeValue(forKey: oldest) }
        }
        retryLock.unlock()
    }

    private func clearArtworkRetry(for identity: String) {
        retryLock.lock()
        retryAfterByIdentity.removeValue(forKey: identity)
        retryLock.unlock()
    }

    private static func validArtworkURL(_ rawValue: String?) -> URL? {
        guard let rawValue,
              let url = URL(string: rawValue),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(),
              host == "scdn.co" || host.hasSuffix(".scdn.co")
                || host == "spotifycdn.com" || host.hasSuffix(".spotifycdn.com") else { return nil }
        return url
    }

    private struct SpotifyTrack {
        let id: String
        let title: String
        let artist: String
        let album: String
        let artworkURL: String
    }

    private struct SpotifyTrackRead {
        let state: SpotifyPlaybackState
        let track: SpotifyTrack?
    }

    private static func readCurrentTrack() -> SpotifyTrackRead? {
        guard let script = NSAppleScript(source: metadataAppleScriptSource) else { return nil }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        guard errorInfo == nil, let returned = result.stringValue else {
            if let detail = errorInfo?.description,
               detail.localizedCaseInsensitiveContains("not authorized") || detail.contains("-1743") {
                return SpotifyTrackRead(state: .automationDenied, track: nil)
            }
            return nil
        }

        let fields = returned.components(separatedBy: String(UnicodeScalar(31)!))
        guard let stateField = fields.first else { return nil }
        switch stateField.lowercased() {
        case "stopped": return SpotifyTrackRead(state: .stopped, track: nil)
        case "playing", "paused":
            guard fields.count == 6,
                  !fields[1].isEmpty,
                  !fields[2].isEmpty else { return nil }
            let state: SpotifyPlaybackState = stateField.lowercased() == "playing" ? .playing : .paused
            return SpotifyTrackRead(
                state: state,
                track: SpotifyTrack(
                    id: fields[1],
                    title: fields[2],
                    artist: fields[3],
                    album: fields[4],
                    artworkURL: fields[5]
                )
            )
        default:
            return nil
        }
    }
}

private final class BoundedSpotifyArtworkDownloader: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private enum Outcome {
        case success(Data)
        case failure
    }

    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)
    private var accumulated = Data()
    private var outcome: Outcome?
    private var didFinish = false
    private var responseAccepted = false
    private var redirectCount = 0

    func download(_ url: URL, cancellation: LiveTileCancellationToken) -> Data? {
        guard Self.isAllowed(url) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 5
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.httpShouldSetCookies = false

        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request)
        task.resume()

        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var receivedCompletion = false
        while !cancellation.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            if finished.wait(timeout: .now() + 0.1) == .success {
                receivedCompletion = true
                break
            }
        }
        if !receivedCompletion {
            task.cancel()
            finish(.failure)
        }
        session.invalidateAndCancel()

        lock.lock()
        defer { lock.unlock() }
        if case .success(let data)? = outcome { return data }
        return nil
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse,
              response.statusCode == 200,
              let responseURL = response.url,
              Self.isAllowed(responseURL),
              let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
              ["image/jpeg", "image/png", "image/webp", "image/gif", "image/heic"].contains(where: contentType.hasPrefix),
              response.expectedContentLength <= Int64(SpotifyNowPlayingProvider.artworkMaximumBytes) else {
            completionHandler(.cancel)
            finish(.failure)
            return
        }
        lock.lock()
        responseAccepted = true
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !didFinish, responseAccepted,
              accumulated.count + data.count <= SpotifyNowPlayingProvider.artworkMaximumBytes else {
            lock.unlock()
            dataTask.cancel()
            finish(.failure)
            return
        }
        accumulated.append(data)
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        redirectCount += 1
        guard redirectCount <= 3, let destination = request.url, Self.isAllowed(destination) else {
            completionHandler(nil)
            finish(.failure)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let data = accumulated
        let canSucceed = responseAccepted && !data.isEmpty && !didFinish && error == nil
        lock.unlock()
        finish(canSucceed ? .success(data) : .failure)
    }

    private func finish(_ result: Outcome) {
        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        didFinish = true
        outcome = result
        lock.unlock()
        finished.signal()
    }

    private static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased() else { return false }
        return host == "scdn.co" || host.hasSuffix(".scdn.co")
            || host == "spotifycdn.com" || host.hasSuffix(".spotifycdn.com")
    }
}

enum SpotifyNowPlayingArtworkRenderer {
    private static let maximumDimension = 4_096
    private static let maximumPixelCount = 16_777_216
    private static let renderedCache = NSCache<NSString, NSBitmapImageRep>()

    static func isValidArtworkData(_ data: Data) -> Bool {
        guard data.count > 0,
              data.count <= SpotifyNowPlayingProvider.artworkMaximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0,
              height > 0,
              width <= maximumDimension,
              height <= maximumDimension,
              width * height <= maximumPixelCount else { return false }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) != nil
    }

    static func render(_ snapshot: SpotifyNowPlayingSnapshot) -> NSBitmapImageRep? {
        guard snapshot.hasDisplayableArtwork,
              let identity = snapshot.artworkURL,
              let data = snapshot.artworkData else { return nil }
        let paused = snapshot.state == .paused
        let cacheKey = "\(identity)|\(paused ? "paused" : "playing")" as NSString
        if let cached = renderedCache.object(forKey: cacheKey) { return cached }
        guard let image = thumbnail(from: data),
              let bitmap = makeBitmap(image: image, showsPause: paused) else { return nil }
        renderedCache.setObject(bitmap, forKey: cacheKey, cost: 64 * 64 * 4)
        renderedCache.countLimit = 24
        renderedCache.totalCostLimit = 24 * 64 * 64 * 4
        return bitmap
    }

    static func render(_ snapshot: SpotifyNowPlayingSnapshot?) -> NSBitmapImageRep? {
        guard let snapshot else { return nil }
        return render(snapshot)
    }

    private static var thumbnailOptions: CFDictionary {
        [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
        ] as CFDictionary
    }

    private static func thumbnail(from data: Data) -> CGImage? {
        guard isValidArtworkData(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
    }

    private static func makeBitmap(image: CGImage, showsPause: Bool) -> NSBitmapImageRep? {
        let side = 64
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        let context = graphics.cgContext
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        let scale = max(CGFloat(side) / CGFloat(image.width), CGFloat(side) / CGFloat(image.height))
        let drawWidth = CGFloat(image.width) * scale
        let drawHeight = CGFloat(image.height) * scale
        let destination = CGRect(
            x: (CGFloat(side) - drawWidth) / 2,
            y: (CGFloat(side) - drawHeight) / 2,
            width: drawWidth,
            height: drawHeight
        )
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(image, in: destination)
        context.restoreGState()

        if showsPause {
            let badge = CGRect(x: 3, y: 50, width: 11, height: 11)
            context.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
            context.fillEllipse(in: badge)
            context.setFillColor(NSColor.white.withAlphaComponent(0.88).cgColor)
            context.fill(CGRect(x: 6.2, y: 53, width: 1.5, height: 5))
            context.fill(CGRect(x: 9.2, y: 53, width: 1.5, height: 5))
        }
        return bitmap
    }
}

struct SpotifyNowPlayingDataSource: LiveTileDataSource {
    let provider: SpotifyNowPlayingProvider

    init(provider: SpotifyNowPlayingProvider = .shared) {
        self.provider = provider
    }

    var executionKey: String { "spotify-now-playing" }

    func collect(cancellation: LiveTileCancellationToken) throws -> LiveTilePayload {
        let snapshot = provider.poll(cancellation: cancellation)
        return LiveTilePayload(
            version: 1,
            value: snapshot.title ?? "",
            label: snapshot.artist,
            spotify: snapshot
        )
    }
}
