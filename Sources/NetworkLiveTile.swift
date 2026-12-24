import AppKit
import Darwin
import Foundation
import Network

enum NetworkConnectionState: Equatable, Sendable {
    case connected
    case disconnected
}

enum NetworkLatencyFreshness: Equatable, Sendable {
    case current
    case stale
    case unavailable
}

struct NetworkLiveMetrics: Equatable, Sendable {
    let uploadBytesPerSecond: UInt64?
    let downloadBytesPerSecond: UInt64?
    let latencyMilliseconds: Int?
    let connection: NetworkConnectionState
    let latencyFreshness: NetworkLatencyFreshness

    init(
        uploadBytesPerSecond: UInt64?,
        downloadBytesPerSecond: UInt64?,
        latencyMilliseconds: Int?,
        connection: NetworkConnectionState,
        latencyFreshness: NetworkLatencyFreshness
    ) {
        self.uploadBytesPerSecond = uploadBytesPerSecond
        self.downloadBytesPerSecond = downloadBytesPerSecond
        self.latencyMilliseconds = latencyMilliseconds
        self.connection = connection
        self.latencyFreshness = latencyFreshness
    }
}

struct NetworkInterfaceByteCounters: Equatable, Sendable {
    let name: String
    let receivedBytes: UInt64
    let transmittedBytes: UInt64
    let isUp: Bool
    let isRunning: Bool
    let isLoopback: Bool

    init(
        name: String,
        receivedBytes: UInt64,
        transmittedBytes: UInt64,
        isUp: Bool = true,
        isRunning: Bool = true,
        isLoopback: Bool = false
    ) {
        self.name = name
        self.receivedBytes = receivedBytes
        self.transmittedBytes = transmittedBytes
        self.isUp = isUp
        self.isRunning = isRunning
        self.isLoopback = isLoopback
    }
}

struct NetworkThroughputSample: Equatable, Sendable {
    let connection: NetworkConnectionState
    let uploadBytesPerSecond: UInt64?
    let downloadBytesPerSecond: UInt64?
    let didChangeInterfaces: Bool
}

enum NetworkInterfaceSelector {
    static func select(from interfaces: [NetworkInterfaceByteCounters]) -> [NetworkInterfaceByteCounters] {
        let eligible = interfaces.filter {
            $0.isUp && $0.isRunning && !$0.isLoopback
        }
        let physical = eligible
            .filter { isPhysicalInterface($0.name) }
            .sorted { $0.name < $1.name }
        if !physical.isEmpty {
            // Count traffic at the physical link. VPN interfaces can be
            // numerous and report only their own logical route; selecting one
            // by utun suffix can silently choose an idle tunnel. The physical
            // counters include VPN traffic once, as encrypted link traffic.
            return physical
        }

        // A tunnel is a fallback only when the system exposes no eligible
        // physical interface. Prefer the tunnel with the most observed bytes
        // so an idle, higher-numbered utun cannot mask the active one.
        let tunnels = eligible.filter { isTunnel($0.name) }
        guard let selectedTunnel = tunnels.max(by: { lhs, rhs in
            let lhsBytes = totalBytes(lhs)
            let rhsBytes = totalBytes(rhs)
            return lhsBytes == rhsBytes
                ? tunnelRank(lhs.name) < tunnelRank(rhs.name)
                : lhsBytes < rhsBytes
        }) else { return [] }
        return [selectedTunnel]
    }

    private static func isPhysicalInterface(_ name: String) -> Bool {
        name.hasPrefix("en") && name.dropFirst(2).allSatisfy(\.isNumber)
    }

    private static func totalBytes(_ interface: NetworkInterfaceByteCounters) -> UInt64 {
        let (total, overflow) = interface.receivedBytes.addingReportingOverflow(interface.transmittedBytes)
        return overflow ? UInt64.max : total
    }

    private static func isTunnel(_ name: String) -> Bool {
        ["utun", "ipsec", "ppp", "tun", "tap"].contains { prefix in
            name.hasPrefix(prefix) && name.dropFirst(prefix.count).allSatisfy(\.isNumber)
        }
    }

    private static func tunnelRank(_ name: String) -> (Int, Int) {
        let priority: Int
        if name.hasPrefix("utun") { priority = 5 }
        else if name.hasPrefix("ipsec") { priority = 4 }
        else if name.hasPrefix("ppp") { priority = 3 }
        else if name.hasPrefix("tun") { priority = 2 }
        else { priority = 1 }
        let suffixStart = name.firstIndex(where: \.isNumber)
        let number = suffixStart.flatMap { Int(name[$0...]) } ?? 0
        return (priority, number)
    }
}

/// Calculates rates from selected 64-bit interface counters. Any sampling
/// gap, counter reset, or interface-set change seeds a fresh baseline.
struct NetworkThroughputSampler {
    static let maximumSamplingGap: TimeInterval = 5

    private struct Baseline {
        let names: [String]
        let received: [String: UInt64]
        let transmitted: [String: UInt64]
        let uptime: TimeInterval
        let wallTime: TimeInterval
    }

    private var baseline: Baseline?

    mutating func sample(
        _ interfaces: [NetworkInterfaceByteCounters],
        now: TimeInterval,
        wallNow: TimeInterval = Date().timeIntervalSince1970
    ) -> NetworkThroughputSample {
        let selected = NetworkInterfaceSelector.select(from: interfaces)
        guard !selected.isEmpty else {
            let didChange = baseline != nil
            baseline = nil
            return NetworkThroughputSample(
                connection: .disconnected,
                uploadBytesPerSecond: nil,
                downloadBytesPerSecond: nil,
                didChangeInterfaces: didChange
            )
        }

        let names = selected.map(\.name).sorted()
        let received = Dictionary(uniqueKeysWithValues: selected.map { ($0.name, $0.receivedBytes) })
        let transmitted = Dictionary(uniqueKeysWithValues: selected.map { ($0.name, $0.transmittedBytes) })
        let previous = baseline
        let didChangeInterfaces = previous.map { $0.names != names } ?? false
        var upload: UInt64?
        var download: UInt64?

        if let previous,
           previous.names == names,
           now > previous.uptime,
           now - previous.uptime <= Self.maximumSamplingGap,
           wallNow > previous.wallTime,
           wallNow - previous.wallTime <= Self.maximumSamplingGap {
            var uploadedDelta: UInt64 = 0
            var downloadedDelta: UInt64 = 0
            var validDeltas = true
            for name in names {
                guard let oldUpload = previous.transmitted[name],
                      let newUpload = transmitted[name],
                      let oldDownload = previous.received[name],
                      let newDownload = received[name],
                      newUpload >= oldUpload,
                      newDownload >= oldDownload else {
                    validDeltas = false
                    break
                }
                let (nextUpload, uploadOverflow) = uploadedDelta.addingReportingOverflow(newUpload - oldUpload)
                let (nextDownload, downloadOverflow) = downloadedDelta.addingReportingOverflow(newDownload - oldDownload)
                guard !uploadOverflow, !downloadOverflow else {
                    validDeltas = false
                    break
                }
                uploadedDelta = nextUpload
                downloadedDelta = nextDownload
            }
            if validDeltas {
                let elapsed = now - previous.uptime
                upload = Self.rate(bytes: uploadedDelta, elapsed: elapsed)
                download = Self.rate(bytes: downloadedDelta, elapsed: elapsed)
            }
        }

        baseline = Baseline(
            names: names,
            received: received,
            transmitted: transmitted,
            uptime: now,
            wallTime: wallNow
        )
        return NetworkThroughputSample(
            connection: .connected,
            uploadBytesPerSecond: upload,
            downloadBytesPerSecond: download,
            didChangeInterfaces: didChangeInterfaces
        )
    }

    mutating func reset() {
        baseline = nil
    }

    private static func rate(bytes: UInt64, elapsed: TimeInterval) -> UInt64? {
        guard elapsed.isFinite, elapsed > 0 else { return nil }
        let value = (Double(bytes) / elapsed).rounded()
        guard value.isFinite, value >= 0 else { return nil }
        return value >= Double(UInt64.max) ? UInt64.max : UInt64(value)
    }
}

enum NetworkCounterCollectionError: Error, LocalizedError {
    case sysctlFailed(Int32)
    case malformedInterfaceList

    var errorDescription: String? {
        switch self {
        case .sysctlFailed(let code): return "macOS interface counters could not be read (errno \(code))"
        case .malformedInterfaceList: return "macOS returned an invalid interface counter list"
        }
    }
}

enum NetworkInterfaceCounterReader {
    static func read() throws -> [NetworkInterfaceByteCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var byteCount = 0
        guard sysctl(&mib, u_int(mib.count), nil, &byteCount, nil, 0) == 0 else {
            throw NetworkCounterCollectionError.sysctlFailed(errno)
        }
        guard byteCount > 0, byteCount <= 4 * 1_024 * 1_024 else {
            throw NetworkCounterCollectionError.malformedInterfaceList
        }

        var bytes = [UInt8](repeating: 0, count: byteCount)
        let result = bytes.withUnsafeMutableBytes { buffer in
            sysctl(&mib, u_int(mib.count), buffer.baseAddress, &byteCount, nil, 0)
        }
        guard result == 0 else { throw NetworkCounterCollectionError.sysctlFailed(errno) }

        var interfaces: [NetworkInterfaceByteCounters] = []
        var offset = 0
        while offset + 4 <= byteCount {
            let messageLength = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            let messageType = bytes[offset + 3]
            guard messageLength >= 4,
                  offset + messageLength <= byteCount else {
                throw NetworkCounterCollectionError.malformedInterfaceList
            }
            if messageType == UInt8(RTM_IFINFO2) {
                guard messageLength >= MemoryLayout<if_msghdr2>.size else {
                    throw NetworkCounterCollectionError.malformedInterfaceList
                }
                let header = bytes.withUnsafeBytes { buffer in
                    buffer.baseAddress!.advanced(by: offset).load(as: if_msghdr2.self)
                }
                if let interface = interface(from: header) { interfaces.append(interface) }
            }
            offset += messageLength
        }
        return interfaces
    }

    private static func interface(from header: if_msghdr2) -> NetworkInterfaceByteCounters? {
        var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
        let resolvedName = name.withUnsafeMutableBufferPointer { buffer in
            if_indextoname(UInt32(header.ifm_index), buffer.baseAddress)
        }
        guard resolvedName != nil else { return nil }
        let interfaceName = String(cString: name)
        return NetworkInterfaceByteCounters(
            name: interfaceName,
            receivedBytes: header.ifm_data.ifi_ibytes,
            transmittedBytes: header.ifm_data.ifi_obytes,
            isUp: header.ifm_flags & IFF_UP != 0,
            isRunning: header.ifm_flags & IFF_RUNNING != 0,
            isLoopback: header.ifm_flags & IFF_LOOPBACK != 0
        )
    }
}

private final class NetworkProbeCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var didFinish = false
    private var milliseconds: Int?

    func finish(_ value: Int?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !didFinish else { return false }
        didFinish = true
        milliseconds = value
        return true
    }

    func result() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return milliseconds
    }
}

enum NetworkLatencyProbe {
    static let timeoutSeconds: TimeInterval = 0.8
    static let refreshInterval: TimeInterval = 15

    static func measure(
        host: String,
        port: UInt16 = UInt16(NetworkLiveTileConfiguration.probePort),
        timeout: TimeInterval = timeoutSeconds,
        cancellation: LiveTileCancellationToken
    ) -> Int? {
        let cleanedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedHost.isEmpty,
              let endpointPort = NWEndpoint.Port(rawValue: port),
              !cancellation.isCancelled else { return nil }

        let connection = NWConnection(
            to: .hostPort(host: .init(cleanedHost), port: endpointPort),
            using: .tcp
        )
        let completion = NetworkProbeCompletion()
        let semaphore = DispatchSemaphore(value: 0)
        let startedAt = ProcessInfo.processInfo.systemUptime
        let queue = DispatchQueue(label: "local.shortdock.network-latency", qos: .utility)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let elapsedMilliseconds = max(0, Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000).rounded()))
                if completion.finish(elapsedMilliseconds) { semaphore.signal() }
            case .failed, .cancelled:
                if completion.finish(nil) { semaphore.signal() }
            default:
                break
            }
        }
        connection.start(queue: queue)

        let deadline = startedAt + min(2, max(0.05, timeout))
        while !cancellation.isCancelled {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { break }
            if semaphore.wait(timeout: .now() + min(0.05, remaining)) == .success { break }
        }
        if cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline {
            _ = completion.finish(nil)
        }
        connection.cancel()
        guard !cancellation.isCancelled else { return nil }
        return completion.result()
    }
}

final class NetworkLiveTileSampler: @unchecked Sendable {
    static let throughputRefreshInterval: TimeInterval = 1

    typealias InterfaceSnapshotProvider = () throws -> [NetworkInterfaceByteCounters]
    typealias LatencyProbe = (String, UInt16, TimeInterval, LiveTileCancellationToken) -> Int?

    private let lock = NSLock()
    private let interfaceSnapshotProvider: InterfaceSnapshotProvider
    private let latencyProbe: LatencyProbe
    private var throughputSampler = NetworkThroughputSampler()
    private var lastProbeUptime: TimeInterval?
    private var lastLatencyMilliseconds: Int?
    private var latencyFreshness: NetworkLatencyFreshness = .unavailable

    init(
        interfaceSnapshotProvider: @escaping InterfaceSnapshotProvider = { try NetworkInterfaceCounterReader.read() },
        latencyProbe: @escaping LatencyProbe = { host, port, timeout, cancellation in
            NetworkLatencyProbe.measure(host: host, port: port, timeout: timeout, cancellation: cancellation)
        }
    ) {
        self.interfaceSnapshotProvider = interfaceSnapshotProvider
        self.latencyProbe = latencyProbe
    }

    func sample(
        configuration: NetworkLiveTileConfiguration,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        wallNow: TimeInterval = Date().timeIntervalSince1970,
        cancellation: LiveTileCancellationToken
    ) throws -> NetworkLiveMetrics {
        lock.lock()
        defer { lock.unlock() }
        guard !cancellation.isCancelled else { throw LiveTileExecutionError.cancelled }

        let throughput = throughputSampler.sample(try interfaceSnapshotProvider(), now: now, wallNow: wallNow)
        guard throughput.connection == .connected else {
            lastProbeUptime = nil
            lastLatencyMilliseconds = nil
            latencyFreshness = .unavailable
            return NetworkLiveMetrics(
                uploadBytesPerSecond: nil,
                downloadBytesPerSecond: nil,
                latencyMilliseconds: nil,
                connection: .disconnected,
                latencyFreshness: .unavailable
            )
        }

        if throughput.didChangeInterfaces { lastProbeUptime = nil }
        let host = configuration.probeHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let isProbeDue = !host.isEmpty && (lastProbeUptime.map {
            now < $0 || now - $0 >= NetworkLatencyProbe.refreshInterval
        } ?? true)
        if isProbeDue {
            lastProbeUptime = now
            let measured = latencyProbe(
                host,
                UInt16(NetworkLiveTileConfiguration.probePort),
                NetworkLatencyProbe.timeoutSeconds,
                cancellation
            )
            guard !cancellation.isCancelled else { throw LiveTileExecutionError.cancelled }
            if let measured {
                lastLatencyMilliseconds = max(0, measured)
                latencyFreshness = .current
            } else {
                latencyFreshness = lastLatencyMilliseconds == nil ? .unavailable : .stale
            }
        }

        return NetworkLiveMetrics(
            uploadBytesPerSecond: throughput.uploadBytesPerSecond,
            downloadBytesPerSecond: throughput.downloadBytesPerSecond,
            latencyMilliseconds: lastLatencyMilliseconds,
            connection: .connected,
            latencyFreshness: latencyFreshness
        )
    }
}

struct NetworkLiveTileDataSource: LiveTileDataSource {
    let configuration: NetworkLiveTileConfiguration
    let sampler: NetworkLiveTileSampler

    init(configuration: NetworkLiveTileConfiguration, sampler: NetworkLiveTileSampler = NetworkLiveTileSampler()) {
        self.configuration = configuration
        self.sampler = sampler
    }

    var executionKey: String {
        "network:\(configuration.probeHost.lowercased()):\(NetworkLiveTileConfiguration.probePort)"
    }

    func collect(cancellation: LiveTileCancellationToken) throws -> LiveTilePayload {
        let metrics = try sampler.sample(configuration: configuration, cancellation: cancellation)
        return LiveTilePayload(value: "network", label: "network", network: metrics)
    }
}

struct NetworkLiveTileArtworkRenderer: LiveTileRenderer {
    private let side: CGFloat = 64
    private let outerPadding: CGFloat = 6
    private let indicatorColumnWidth: CGFloat = 13
    private let indicatorGap: CGFloat = 3

    func render(_ state: LiveTileState) -> NSBitmapImageRep? {
        let pixelSide = Int(side)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSide,
            pixelsHigh: pixelSide,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.setFillColor(NSColor.black.cgColor)
        graphics.cgContext.fill(CGRect(x: 0, y: 0, width: side, height: side))

        let metrics = state.payload?.network
        let isStale = state.freshness == .stale
        let isDisconnected = metrics?.connection == .disconnected
        let upload = isDisconnected ? "OFF" : metrics?.uploadBytesPerSecond.map(Self.formatThroughput) ?? "—"
        let download = isDisconnected ? "OFF" : metrics?.downloadBytesPerSecond.map(Self.formatThroughput) ?? "—"
        let latency = Self.latencyText(metrics)
        let neutralColor = NSColor(calibratedWhite: isStale ? 0.52 : 0.96, alpha: 1)
        let unavailableColor = NSColor(calibratedWhite: 0.50, alpha: 1)
        let valueRightEdge = side - outerPadding
        let valueMaximumWidth = side - (outerPadding * 2) - indicatorColumnWidth - indicatorGap
        let rowCenters = (0..<3).map { side * CGFloat(3 - $0) / 4 }
        let rowYs = rowCenters.map { $0 - 5 }

        drawRow(
            arrow: "↑",
            arrowColor: NSColor(calibratedRed: 0.96, green: 0.24, blue: 0.25, alpha: 1),
            value: upload,
            valueColor: isDisconnected || metrics?.uploadBytesPerSecond == nil ? unavailableColor : neutralColor,
            arrowX: outerPadding,
            arrowY: rowYs[0] - 1,
            valueRightEdge: valueRightEdge,
            valueMaximumWidth: valueMaximumWidth,
            valueY: rowYs[0] - 0.5,
            in: graphics
        )
        drawRow(
            arrow: "↓",
            arrowColor: NSColor(calibratedRed: 0.28, green: 0.55, blue: 1.00, alpha: 1),
            value: download,
            valueColor: isDisconnected || metrics?.downloadBytesPerSecond == nil ? unavailableColor : neutralColor,
            arrowX: outerPadding,
            arrowY: rowYs[1] - 1,
            valueRightEdge: valueRightEdge,
            valueMaximumWidth: valueMaximumWidth,
            valueY: rowYs[1] - 0.5,
            in: graphics
        )

        let labelColor = NSColor(calibratedWhite: isStale ? 0.40 : 0.70, alpha: 1)
        drawText("RTT", x: outerPadding, y: rowYs[2], size: 8.5, color: labelColor, weight: .medium, in: graphics)
        drawRightAligned(
            latency,
            rightEdge: valueRightEdge,
            y: rowYs[2] - 0.5,
            maximumWidth: valueMaximumWidth,
            size: 9.5,
            color: Self.latencyColor(metrics, stale: isStale),
            weight: .semibold,
            in: graphics
        )

        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    static func formatThroughput(_ bytesPerSecond: UInt64) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s", "PB/s", "EB/s"]
        if bytesPerSecond < 1_000 { return "\(bytesPerSecond)B/s" }
        var value = Double(bytesPerSecond)
        var unitIndex = 0
        while true {
            if value >= 1_000, unitIndex < units.count - 1 {
                value /= 1_000
                unitIndex += 1
                continue
            }

            if value < 10 {
                let roundedValue = (value * 10).rounded(.toNearestOrAwayFromZero) / 10
                if roundedValue < 10 {
                    let number = String(format: "%.1f", roundedValue)
                    return "\(number)\(units[unitIndex])"
                }
                value = roundedValue
            }

            let roundedValue = value.rounded(.toNearestOrAwayFromZero)
            if roundedValue >= 1_000, unitIndex < units.count - 1 {
                value /= 1_000
                unitIndex += 1
                continue
            }
            return "\(Int(roundedValue))\(units[unitIndex])"
        }
    }

    private static func latencyText(_ metrics: NetworkLiveMetrics?) -> String {
        guard let metrics else { return "—" }
        if metrics.connection == .disconnected { return "OFFLINE" }
        guard let milliseconds = metrics.latencyMilliseconds else { return "—" }
        return "\(milliseconds) ms"
    }

    private static func latencyColor(_ metrics: NetworkLiveMetrics?, stale: Bool) -> NSColor {
        guard let metrics,
              metrics.connection == .connected,
              let milliseconds = metrics.latencyMilliseconds,
              metrics.latencyFreshness != .unavailable else {
            return NSColor(calibratedWhite: 0.50, alpha: 1)
        }
        if stale || metrics.latencyFreshness == .stale {
            return NSColor(calibratedWhite: 0.55, alpha: 1)
        }
        if milliseconds < 50 { return NSColor(calibratedRed: 0.28, green: 0.82, blue: 0.43, alpha: 1) }
        if milliseconds < 120 { return NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.20, alpha: 1) }
        return NSColor(calibratedRed: 0.96, green: 0.30, blue: 0.25, alpha: 1)
    }

    private func drawRow(
        arrow: String,
        arrowColor: NSColor,
        value: String,
        valueColor: NSColor,
        arrowX: CGFloat,
        arrowY: CGFloat,
        valueRightEdge: CGFloat,
        valueMaximumWidth: CGFloat,
        valueY: CGFloat,
        in graphics: NSGraphicsContext
    ) {
        drawText(arrow, x: arrowX, y: arrowY, size: 13, color: arrowColor, weight: .bold, in: graphics)
        drawRightAligned(
            value,
            rightEdge: valueRightEdge,
            y: valueY,
            maximumWidth: valueMaximumWidth,
            size: 9.5,
            color: valueColor,
            weight: .semibold,
            in: graphics
        )
    }

    private func drawRightAligned(
        _ string: String,
        rightEdge: CGFloat,
        y: CGFloat,
        maximumWidth: CGFloat,
        size startingSize: CGFloat,
        color: NSColor,
        weight: NSFont.Weight,
        in graphics: NSGraphicsContext
    ) {
        var size = startingSize
        var text = Self.attributed(string, size: size, color: color, weight: weight)
        while text.size().width > maximumWidth, size > 7 {
            size -= 0.5
            text = Self.attributed(string, size: size, color: color, weight: weight)
        }
        text.draw(at: CGPoint(x: rightEdge - text.size().width, y: y))
    }

    private func drawText(
        _ string: String,
        x: CGFloat,
        y: CGFloat,
        size: CGFloat,
        color: NSColor,
        weight: NSFont.Weight,
        in graphics: NSGraphicsContext
    ) {
        Self.attributed(string, size: size, color: color, weight: weight).draw(at: CGPoint(x: x, y: y))
    }

    private static func attributed(_ string: String, size: CGFloat, color: NSColor, weight: NSFont.Weight) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }
}
