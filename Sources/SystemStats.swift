import AppKit
import Darwin
import Foundation

struct SystemStatsMetrics: Equatable, Sendable {
    let cpuPercent: Int?
    let ramPercent: Int?
    let ssdPercent: Int?
    let ssdIsStale: Bool

    init(cpuPercent: Int?, ramPercent: Int?, ssdPercent: Int?, ssdIsStale: Bool = false) {
        self.cpuPercent = cpuPercent.map { min(100, max(0, $0)) }
        self.ramPercent = ramPercent.map { min(100, max(0, $0)) }
        self.ssdPercent = ssdPercent.map { min(100, max(0, $0)) }
        self.ssdIsStale = ssdIsStale
    }

    func percent(for metric: SystemStatsMetric) -> Int? {
        switch metric {
        case .cpu: return cpuPercent
        case .ram: return ramPercent
        case .ssd: return ssdPercent
        }
    }
}

struct SystemStatsCPUCounters: Equatable, Sendable {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32
}

enum SystemStatsCollectionError: Error, LocalizedError {
    case cpuUnavailable
    case memoryUnavailable
    case invalidStorageCapacity

    var errorDescription: String? {
        switch self {
        case .cpuUnavailable: return "macOS CPU counters are unavailable"
        case .memoryUnavailable: return "macOS memory counters are unavailable"
        case .invalidStorageCapacity: return "The system data volume capacity is unavailable"
        }
    }
}

/// Samples CPU and RAM from Mach counters every time the shared source runs.
/// Disk capacity is cached so statfs is called no more than once per minute.
final class SystemStatsSampler: @unchecked Sendable {
    static let cpuAndRAMRefreshInterval: TimeInterval = 2
    static let storageRefreshInterval: TimeInterval = 60
    static let dataVolumePath = "/System/Volumes/Data"

    private let lock = NSLock()
    private var previousCPUCounters: SystemStatsCPUCounters?
    private var previousCPUSampleUptime: TimeInterval?
    private var cachedSSDPercent: Int?
    private var lastStorageAttemptUptime: TimeInterval?
    private var storageReadFailed = false

    func sample(now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> SystemStatsMetrics {
        lock.lock()
        defer { lock.unlock() }

        let currentCPUCounters = try Self.readCPUCounters()
        let hasSamplingGap = Self.shouldResetCPUBaseline(previousSampleUptime: previousCPUSampleUptime, now: now)
        let cpuPercent = hasSamplingGap ? nil : previousCPUCounters.flatMap {
            Self.utilizationPercent(previous: $0, current: currentCPUCounters)
        }
        previousCPUCounters = currentCPUCounters
        previousCPUSampleUptime = now

        let ramPercent = try Self.readRAMUtilizationPercent()
        if lastStorageAttemptUptime == nil || now - (lastStorageAttemptUptime ?? 0) >= Self.storageRefreshInterval {
            lastStorageAttemptUptime = now
            do {
                cachedSSDPercent = try Self.readDataVolumeUtilizationPercent()
                storageReadFailed = false
            } catch {
                storageReadFailed = true
            }
        }

        return SystemStatsMetrics(
            cpuPercent: cpuPercent,
            ramPercent: ramPercent,
            ssdPercent: cachedSSDPercent,
            ssdIsStale: storageReadFailed && cachedSSDPercent != nil
        )
    }

    static func utilizationPercent(previous: SystemStatsCPUCounters, current: SystemStatsCPUCounters) -> Int? {
        let user = UInt64(current.user &- previous.user)
        let system = UInt64(current.system &- previous.system)
        let idle = UInt64(current.idle &- previous.idle)
        let nice = UInt64(current.nice &- previous.nice)
        let busyTicks = user + system + nice
        let totalTicks = busyTicks + idle
        guard totalTicks > 0 else { return nil }
        return min(100, max(0, Int((Double(busyTicks) * 100 / Double(totalTicks)).rounded())))
    }

    static func shouldResetCPUBaseline(previousSampleUptime: TimeInterval?, now: TimeInterval) -> Bool {
        guard let previousSampleUptime else { return true }
        return now - previousSampleUptime > cpuAndRAMRefreshInterval * 2
    }

    static func memoryUtilizationPercent(
        totalBytes: UInt64,
        activePages: UInt64,
        inactivePages: UInt64,
        speculativePages: UInt64,
        wiredPages: UInt64,
        compressedPages: UInt64,
        purgeablePages: UInt64,
        externalPages: UInt64,
        pageSize: UInt64
    ) -> Int? {
        guard totalBytes > 0, pageSize > 0 else { return nil }
        let committedPages = activePages + inactivePages + speculativePages + wiredPages + compressedPages
        let reclaimablePages = purgeablePages + externalPages
        let usedPages = committedPages > reclaimablePages ? committedPages - reclaimablePages : 0
        let usedBytes = min(totalBytes, usedPages * pageSize)
        return min(100, max(0, Int((Double(usedBytes) * 100 / Double(totalBytes)).rounded())))
    }

    static func storageUtilizationPercent(totalBlocks: UInt64, availableBlocks: UInt64) -> Int? {
        guard totalBlocks > 0 else { return nil }
        let usedBlocks = totalBlocks - min(totalBlocks, availableBlocks)
        return min(100, max(0, Int((Double(usedBlocks) * 100 / Double(totalBlocks)).rounded())))
    }

    private static func readCPUCounters() throws -> SystemStatsCPUCounters {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw SystemStatsCollectionError.cpuUnavailable }
        return SystemStatsCPUCounters(
            user: info.cpu_ticks.0,
            system: info.cpu_ticks.1,
            idle: info.cpu_ticks.2,
            nice: info.cpu_ticks.3
        )
    }

    private static func readRAMUtilizationPercent() throws -> Int {
        var statistics = vm_statistics64()
        // Match HOST_VM_INFO64_REV1_COUNT without referencing SDK-specific later fields.
        var count = mach_msg_type_number_t(
            (
                MemoryLayout<vm_statistics64_data_t>.offset(of: \.total_uncompressed_pages_in_compressor)!
                    + MemoryLayout<UInt64>.size
            ) / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw SystemStatsCollectionError.memoryUnavailable }

        var totalBytes: UInt64 = 0
        var totalBytesSize = MemoryLayout<UInt64>.size
        guard sysctlbyname("hw.memsize", &totalBytes, &totalBytesSize, nil, 0) == 0 else {
            throw SystemStatsCollectionError.memoryUnavailable
        }

        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS,
              let percentage = memoryUtilizationPercent(
                totalBytes: totalBytes,
                activePages: UInt64(statistics.active_count),
                inactivePages: UInt64(statistics.inactive_count),
                speculativePages: UInt64(statistics.speculative_count),
                wiredPages: UInt64(statistics.wire_count),
                compressedPages: UInt64(statistics.compressor_page_count),
                purgeablePages: UInt64(statistics.purgeable_count),
                externalPages: UInt64(statistics.external_page_count),
                pageSize: UInt64(pageSize)
              ) else {
            throw SystemStatsCollectionError.memoryUnavailable
        }
        return percentage
    }

    private static func readDataVolumeUtilizationPercent() throws -> Int {
        var statistics = statfs()
        let result = dataVolumePath.withCString { statfs($0, &statistics) }
        guard result == 0, statistics.f_blocks > 0, statistics.f_bsize > 0 else {
            throw SystemStatsCollectionError.invalidStorageCapacity
        }
        guard let percentage = storageUtilizationPercent(
            totalBlocks: UInt64(statistics.f_blocks),
            availableBlocks: UInt64(statistics.f_bavail)
        ) else {
            throw SystemStatsCollectionError.invalidStorageCapacity
        }
        return percentage
    }
}

struct SystemStatsLiveTileDataSource: LiveTileDataSource {
    static let sharedSampler = SystemStatsSampler()

    var executionKey: String { "system-stats-native" }

    func collect(cancellation: LiveTileCancellationToken) throws -> LiveTilePayload {
        guard !cancellation.isCancelled else { throw LiveTileExecutionError.cancelled }
        return LiveTilePayload(value: "system", label: "system stats", systemStats: try Self.sharedSampler.sample())
    }
}

struct SystemStatsArtworkRenderer: LiveTileRenderer {
    private let side: CGFloat = 64

    func render(_ state: LiveTileState) -> NSBitmapImageRep? {
        render(state, configuration: .defaults)
    }

    func render(_ state: LiveTileState, configuration: SystemStatsConfiguration) -> NSBitmapImageRep? {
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

        let metrics = configuration.metrics.sorted { Self.order(of: $0) < Self.order(of: $1) }
        let sample = state.payload?.systemStats
        for (index, metric) in metrics.enumerated() {
            let rowCenter = side * CGFloat(metrics.count - index) / CGFloat(metrics.count + 1)
            let rowY = rowCenter - 5
            let value = sample?.percent(for: metric).map { "\($0)%" } ?? "—"
            let valueColor: NSColor
            if state.freshness != .fresh || (metric == .ssd && sample?.ssdIsStale == true) {
                valueColor = NSColor(calibratedWhite: 0.52, alpha: 1)
            } else {
                valueColor = Self.color(
                    for: sample?.percent(for: metric),
                    configuration: configuration
                )
            }
            let labelColor = state.freshness == .fresh
                ? NSColor(calibratedWhite: 0.70, alpha: 1)
                : NSColor(calibratedWhite: 0.40, alpha: 1)
            Self.attributed(metric.title, size: 8.5, color: labelColor, weight: .medium)
                .draw(at: CGPoint(x: 8, y: rowY))
            let valueText = Self.attributed(value, size: 9.5, color: valueColor, weight: .semibold)
            let valueSize = valueText.size()
            valueText.draw(at: CGPoint(x: side - 8 - valueSize.width, y: rowY - 0.5))
        }

        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private static func order(of metric: SystemStatsMetric) -> Int {
        switch metric {
        case .cpu: return 0
        case .ram: return 1
        case .ssd: return 2
        }
    }

    private static func color(for percent: Int?, configuration: SystemStatsConfiguration) -> NSColor {
        guard configuration.semanticColorsEnabled, let percent else {
            return NSColor(calibratedWhite: 0.96, alpha: 1)
        }
        if percent >= configuration.criticalThresholdPercent {
            return semanticColor(configuration.criticalColor)
        }
        if percent >= configuration.warningThresholdPercent {
            return semanticColor(configuration.warningColor)
        }
        return NSColor(calibratedWhite: 0.96, alpha: 1)
    }

    private static func semanticColor(_ color: SystemStatsSemanticColor) -> NSColor {
        switch color {
        case .amber: return NSColor(calibratedRed: 0.96, green: 0.67, blue: 0.20, alpha: 1)
        case .orange: return NSColor(calibratedRed: 1.00, green: 0.42, blue: 0.15, alpha: 1)
        case .yellow: return NSColor(calibratedRed: 0.95, green: 0.83, blue: 0.20, alpha: 1)
        case .red: return NSColor(calibratedRed: 0.94, green: 0.28, blue: 0.27, alpha: 1)
        case .magenta: return NSColor(calibratedRed: 0.87, green: 0.28, blue: 0.67, alpha: 1)
        case .blue: return NSColor(calibratedRed: 0.30, green: 0.62, blue: 0.98, alpha: 1)
        case .green: return NSColor(calibratedRed: 0.22, green: 0.78, blue: 0.43, alpha: 1)
        }
    }

    private static func attributed(_ string: String, size: CGFloat, color: NSColor, weight: NSFont.Weight) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }
}
