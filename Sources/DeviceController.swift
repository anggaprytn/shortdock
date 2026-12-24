import AppKit
import Combine
import CoreFoundation
import Foundation
@preconcurrency import IOKit.hid

private enum HIDOutputFailure: Error {
    case cancelled
    case invalidReport
    case io(IOReturn)
}

private final class HIDDeviceReference: @unchecked Sendable {
    let device: IOHIDDevice

    init(_ device: IOHIDDevice) {
        self.device = device
    }
}

/// Serializes all reports away from the main run loop. Session generations let
/// unplug/reconnect invalidate queued work without changing the wire protocol.
private final class HIDOutputQueue: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.shortdock.hid-output", qos: .userInitiated)
    private let lock = NSLock()
    private let artworkVersionGate = ArtworkVersionGate()
    private var currentGeneration: UInt64 = 0

    func beginSession() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        currentGeneration &+= 1
        return currentGeneration
    }

    func endSession(_ generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if currentGeneration == generation { currentGeneration &+= 1 }
    }

    func setLatestArtworkVersion(_ version: UInt64) {
        artworkVersionGate.setLatest(version)
    }

    func submit(
        _ reports: [[UInt8]],
        to device: IOHIDDevice,
        generation: UInt64,
        completion: @escaping (Result<Void, HIDOutputFailure>) -> Void
    ) {
        let target = HIDDeviceReference(device)
        queue.async {
            for report in reports {
                guard self.isCurrent(generation) else {
                    completion(.failure(.cancelled))
                    return
                }
                guard report.count == 1024 else {
                    completion(.failure(.invalidReport))
                    return
                }

                let result = report.withUnsafeBufferPointer { buffer in
                    IOHIDDeviceSetReport(
                        target.device,
                        kIOHIDReportTypeOutput,
                        0,
                        buffer.baseAddress!,
                        buffer.count
                    )
                }
                guard result == kIOReturnSuccess else {
                    completion(.failure(.io(result)))
                    return
                }
            }
            completion(.success(()))
        }
    }

    func submitArtworkBatches(
        _ batches: [[[UInt8]]],
        to device: IOHIDDevice,
        generation: UInt64,
        operationVersion: UInt64,
        completion: @escaping (Result<Void, HIDOutputFailure>) -> Void
    ) {
        let target = HIDDeviceReference(device)
        artworkVersionGate.setLatest(operationVersion)
        queue.async {
            for keyReports in batches {
                guard self.isCurrent(generation) else {
                    completion(.failure(.cancelled))
                    return
                }
                guard self.artworkVersionGate.isLatest(operationVersion) else {
                    completion(.failure(.cancelled))
                    return
                }

                // Finish a key's BAT/data/STP sequence once it starts. A newer
                // page request takes effect between keys, avoiding a partial
                // image commit while still making rapid selections latest-wins.
                for report in keyReports {
                    guard self.isCurrent(generation) else {
                        completion(.failure(.cancelled))
                        return
                    }
                    guard report.count == 1024 else {
                        completion(.failure(.invalidReport))
                        return
                    }
                    let result = report.withUnsafeBufferPointer { buffer in
                        IOHIDDeviceSetReport(
                            target.device,
                            kIOHIDReportTypeOutput,
                            0,
                            buffer.baseAddress!,
                            buffer.count
                        )
                    }
                    guard result == kIOReturnSuccess else {
                        completion(.failure(.io(result)))
                        return
                    }
                }
            }
            completion(.success(()))
        }
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return currentGeneration == generation
    }
}

@MainActor
final class DeviceController: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var status = "Looking for the Stream Dock…"
    @Published private(set) var recentEvent = "No button events yet"
    @Published private(set) var eventHistory: [String] = []

    var onControlEvent: ((String, Bool) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?

    private var manager: IOHIDManager?
    private var managerIsOpen = false
    private var managerRetryTimer: Timer?
    private var nextManagerRetryDelay: TimeInterval = 0.5
    private var activeDevice: IOHIDDevice?
    private var activeOutputGeneration: UInt64?
    private var inputBuffer: UnsafeMutablePointer<UInt8>?
    private var heartbeatTimer: Timer?
    private let outputQueue = HIDOutputQueue()
    private var desiredBrightness = 50

    private let vendorID = 0x6603
    private let productID = 0x1003
    private let usagePage = 0xFFA0
    private let reportLength = 1024
    private let inputLength = 512

    func start() {
        if manager != nil {
            openManagerIfNeeded()
            return
        }

        let hidManager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey as String: vendorID,
            kIOHIDProductIDKey as String: productID,
            kIOHIDPrimaryUsagePageKey as String: usagePage,
            kIOHIDPrimaryUsageKey as String: 1,
        ]
        IOHIDManagerSetDeviceMatching(hidManager, matching as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(hidManager, deviceMatched, context)
        IOHIDManagerRegisterDeviceRemovalCallback(hidManager, deviceRemoved, context)
        IOHIDManagerScheduleWithRunLoop(hidManager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        manager = hidManager
        openManagerIfNeeded()
    }

    func setBrightness(_ value: Int) {
        desiredBrightness = min(100, max(0, value))
        guard let activeDevice else { return }
        sendCommand("LIG", fields: [10: UInt8(desiredBrightness)], on: activeDevice)
    }

    func setLatestArtworkVersion(_ version: UInt64) {
        outputQueue.setLatestArtworkVersion(version)
    }

    /// Returns true when the encoded image was accepted into the ordered HID
    /// queue. The asynchronous status reports whether the OS accepted the write.
    @discardableResult
    func uploadArtwork(
        _ bitmap: NSBitmapImageRep,
        to key: Int,
        sourceKind: LCDArtworkSourceKind,
        updatesStatus: Bool = true,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) -> Bool {
        guard (1...6).contains(key) else { return false }
        guard let activeDevice, let generation = activeOutputGeneration else {
            if updatesStatus { status = "Connect the device before uploading an icon" }
            return false
        }
        guard let data = makeDeviceJPEG(from: bitmap, sourceKind: sourceKind), data.count <= 65_535 else {
            if updatesStatus { status = "Could not prepare a 64 × 64 JPEG for key \(key)" }
            return false
        }

        if updatesStatus { status = "Sending icon to key \(key)…" }
        outputQueue.submit(Self.jpegReports(data, to: key), to: activeDevice, generation: generation) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.activeOutputGeneration == generation else {
                    completion?(false)
                    return
                }
                switch result {
                case .success:
                    if updatesStatus { self.status = "Icon sent to key \(key)" }
                    completion?(true)
                case .failure(.cancelled):
                    completion?(false)
                case .failure(.invalidReport):
                    if updatesStatus { self.status = "Invalid HID report for key \(key)" }
                    completion?(false)
                case .failure(.io(let code)):
                    if updatesStatus { self.status = "Device write failed · \(Self.hex(code))" }
                    completion?(false)
                }
            }
        }
        return true
    }

    /// Queues all six LCD keys as one ordered page operation. A superseded
    /// operation may finish the key already in flight, then stops before the
    /// next key so the newest page batch owns the final device state.
    @discardableResult
    func uploadArtworkBatch(
        _ uploads: [LCDArtworkUpload],
        operationVersion: UInt64,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) -> Bool {
        outputQueue.setLatestArtworkVersion(operationVersion)
        guard uploads.count == 6,
              Set(uploads.map(\.key)) == Set(1...6),
              let activeDevice,
              let generation = activeOutputGeneration else {
            status = "Connect the device before syncing a page"
            return false
        }

        var reportBatches: [[[UInt8]]] = []
        reportBatches.reserveCapacity(6)
        for upload in uploads.sorted(by: { $0.key < $1.key }) {
            guard let data = makeDeviceJPEG(from: upload.bitmap, sourceKind: upload.sourceKind), data.count <= 65_535 else {
                status = "Could not prepare key art for key \(upload.key)"
                return false
            }
            reportBatches.append(Self.jpegReports(data, to: upload.key))
        }

        status = "Sending six page images…"
        outputQueue.submitArtworkBatches(
            reportBatches,
            to: activeDevice,
            generation: generation,
            operationVersion: operationVersion
        ) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.activeOutputGeneration == generation else {
                    completion?(false)
                    return
                }
                switch result {
                case .success:
                    self.status = "Page image writes accepted"
                    completion?(true)
                case .failure(.cancelled):
                    completion?(false)
                case .failure(.invalidReport):
                    self.status = "Invalid HID report during page sync"
                    completion?(false)
                case .failure(.io(let code)):
                    self.status = "Device write failed · \(Self.hex(code))"
                    completion?(false)
                }
            }
        }
        return true
    }

    private func makeDeviceJPEG(from bitmap: NSBitmapImageRep, sourceKind: LCDArtworkSourceKind) -> Data? {
        LCDArtworkPipeline.makeDeviceJPEG(from: bitmap, sourceKind: sourceKind)
    }

    fileprivate func attach(_ device: IOHIDDevice) {
        if let activeDevice, CFEqual(activeDevice, device) { return }
        if activeDevice != nil { detach() }

        let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Stream Dock"
        activeDevice = device
        activeOutputGeneration = outputQueue.beginSession()

        inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: inputLength)
        inputBuffer?.initialize(repeating: 0, count: inputLength)
        if let inputBuffer {
            IOHIDDeviceRegisterInputReportCallback(device, inputBuffer, inputLength, inputReportReceived, Unmanaged.passUnretained(self).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        }

        isConnected = true
        status = "Connected · \(product)"

        // Keep connection setup ordered before the profile image sync.
        sendCommand("MOD", fields: [10: 0x33], on: device)
        sendCommand("DIS", on: device)
        sendCommand("LIG", fields: [10: UInt8(desiredBrightness)], on: device)
        sendCommand("CONNECT", on: device)

        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.sendHeartbeat() }
        }
        if let heartbeatTimer { RunLoop.main.add(heartbeatTimer, forMode: .common) }

        onConnected?()
    }

    fileprivate func detach() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        if let generation = activeOutputGeneration { outputQueue.endSession(generation) }
        activeOutputGeneration = nil
        if let activeDevice {
            IOHIDDeviceUnscheduleFromRunLoop(activeDevice, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        }
        inputBuffer?.deallocate()
        inputBuffer = nil
        activeDevice = nil
        isConnected = false
        status = "Device disconnected · reconnecting…"
        onDisconnected?()
    }

    fileprivate func received(_ bytes: [UInt8]) {
        let rawPrefix = bytes.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
        guard let event = HIDInputParser.parse(bytes) else {
            appendEventHistory("HID raw len=\(bytes.count) [\(rawPrefix)] → ignored by parser")
            return
        }
        let rawCode = bytes.count > 9 ? String(format: "0x%02X", bytes[9]) : "missing"
        let rawState = bytes.count > 10 ? String(format: "0x%02X", bytes[10]) : "missing"
        dispatch(
            event.controlID,
            isDown: event.isDown,
            label: "HID raw[0..<16]=[\(rawPrefix)] code=\(rawCode) state=\(rawState) → \(event.label) (\(event.controlID))"
        )
    }

    func recordActionTrace(_ message: String) {
        appendEventHistory("ACTION · \(message)")
    }

    private func dispatch(_ id: String, isDown: Bool, label: String) {
        recentEvent = label
        appendEventHistory(label)
        onControlEvent?(id, isDown)
    }

    private func appendEventHistory(_ entry: String) {
        eventHistory.insert(entry, at: 0)
        if eventHistory.count > 100 { eventHistory.removeLast(eventHistory.count - 100) }
    }

    private func openManagerIfNeeded() {
        guard let manager, !managerIsOpen else { return }
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            status = "HID access failed · retrying (\(Self.hex(result)))"
            scheduleManagerRetry()
            return
        }

        managerIsOpen = true
        managerRetryTimer?.invalidate()
        managerRetryTimer = nil
        nextManagerRetryDelay = 0.5
        status = "Looking for the Stream Dock…"
        if let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> {
            devices.forEach { attach($0) }
        }
    }

    private func scheduleManagerRetry() {
        guard managerRetryTimer == nil else { return }
        let delay = nextManagerRetryDelay
        nextManagerRetryDelay = min(30, nextManagerRetryDelay * 2)
        managerRetryTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.managerRetryTimer = nil
                self.openManagerIfNeeded()
            }
        }
    }

    private func sendCommand(_ name: String, fields: [Int: UInt8] = [:], on device: IOHIDDevice) {
        var report = Self.commandFrame(name)
        for (index, value) in fields where report.indices.contains(index) { report[index] = value }
        sendReports([report], on: device)
    }

    private func sendReports(
        _ reports: [[UInt8]],
        on device: IOHIDDevice,
        completion: (@MainActor (Result<Void, HIDOutputFailure>) -> Void)? = nil
    ) {
        guard let generation = activeOutputGeneration else { return }
        outputQueue.submit(reports, to: device, generation: generation) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.activeOutputGeneration == generation else { return }
                if case .failure(.io(let code)) = result {
                    self.status = "Device write failed · \(Self.hex(code))"
                }
                completion?(result)
            }
        }
    }

    private func sendHeartbeat() {
        guard let activeDevice else { return }
        sendCommand("CONNECT", on: activeDevice)
    }

    private static func jpegReports(_ data: Data, to key: Int) -> [[UInt8]] {
        var start = commandFrame("BAT")
        start[10] = UInt8((data.count >> 8) & 0xFF)
        start[11] = UInt8(data.count & 0xFF)
        start[12] = UInt8(key)

        var reports = [start]
        var offset = 0
        while offset < data.count {
            let count = min(1024, data.count - offset)
            var chunk = [UInt8](repeating: 0, count: 1024)
            for (index, byte) in data[offset..<(offset + count)].enumerated() {
                chunk[index] = byte
            }
            reports.append(chunk)
            offset += count
        }
        reports.append(commandFrame("STP"))
        return reports
    }

    private static func commandFrame(_ command: String) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 1024)
        frame[0] = 0x43
        frame[1] = 0x52
        frame[2] = 0x54
        for (index, byte) in command.utf8.enumerated() where index < 7 {
            frame[5 + index] = byte
        }
        return frame
    }

    private static func hex(_ result: IOReturn) -> String {
        "0x" + String(UInt32(bitPattern: result), radix: 16)
    }

    deinit {
        managerRetryTimer?.invalidate()
        heartbeatTimer?.invalidate()
        inputBuffer?.deallocate()
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            if managerIsOpen { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        }
    }
}

struct LCDArtworkUpload {
    let key: Int
    let bitmap: NSBitmapImageRep
    let sourceKind: LCDArtworkSourceKind
}

private func deviceMatched(_ context: UnsafeMutableRawPointer?, _ result: IOReturn, _ sender: UnsafeMutableRawPointer?, _ device: IOHIDDevice) {
    guard let context else { return }
    let controller = Unmanaged<DeviceController>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async { controller.attach(device) }
}

private func deviceRemoved(_ context: UnsafeMutableRawPointer?, _ result: IOReturn, _ sender: UnsafeMutableRawPointer?, _ device: IOHIDDevice) {
    guard let context else { return }
    let controller = Unmanaged<DeviceController>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async { controller.detach() }
}

private func inputReportReceived(
    _ context: UnsafeMutableRawPointer?,
    _ result: IOReturn,
    _ sender: UnsafeMutableRawPointer?,
    _ type: IOHIDReportType,
    _ reportID: UInt32,
    _ report: UnsafeMutablePointer<UInt8>,
    _ reportLength: CFIndex
) {
    guard let context, result == kIOReturnSuccess, reportLength > 0 else { return }
    let controller = Unmanaged<DeviceController>.fromOpaque(context).takeUnretainedValue()
    let bytes = Array(UnsafeBufferPointer(start: report, count: Int(reportLength)))
    // The HID manager is scheduled on the main run loop in attach(). Dispatching
    // every detent back onto that same queue creates an avoidable per-event
    // backlog during fast turns, so deliver directly when the run-loop contract
    // holds. Keep a safe hop for drivers that invoke the callback elsewhere.
    if Thread.isMainThread {
        MainActor.assumeIsolated { controller.received(bytes) }
    } else {
        DispatchQueue.main.async { @MainActor in controller.received(bytes) }
    }
}
