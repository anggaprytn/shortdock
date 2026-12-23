import AppKit
import Combine
import CoreFoundation
import Foundation
@preconcurrency import IOKit.hid

@MainActor
final class DeviceController: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var status = "Looking for the Stream Dock…"
    @Published private(set) var deviceDescription = ""
    @Published private(set) var recentEvent = "No button events yet"
    @Published private(set) var eventHistory: [String] = []

    var onControlEvent: ((String, Bool) -> Void)?
    var onConnected: (() -> Void)?

    private var manager: IOHIDManager?
    private var activeDevice: IOHIDDevice?
    private var inputBuffer: UnsafeMutablePointer<UInt8>?
    private var heartbeatTimer: Timer?
    private var cachedImages: [Int: Data] = [:]
    private var desiredBrightness = 50
    private var started = false

    private let vendorID = 0x6603
    private let productID = 0x1003
    private let usagePage = 0xFFA0
    private let reportLength = 1024
    private let inputLength = 512

    func start() {
        guard !started else { return }
        started = true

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
        let result = IOHIDManagerOpen(hidManager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            status = "HID access failed (\(Self.hex(result)))"
            return
        }

        if let devices = IOHIDManagerCopyDevices(hidManager) as? Set<IOHIDDevice> {
            devices.forEach { attach($0) }
        }
    }

    func setBrightness(_ value: Int) {
        desiredBrightness = min(100, max(0, value))
        guard let activeDevice else { return }
        _ = sendCommand("LIG", fields: [10: UInt8(desiredBrightness)], on: activeDevice)
    }

    @discardableResult
    func uploadArtwork(_ bitmap: NSBitmapImageRep, to key: Int) -> Bool {
        guard (1...6).contains(key) else { return false }
        guard let activeDevice else {
            status = "Connect the device before uploading an icon"
            return false
        }
        guard let data = makeDeviceJPEG(from: bitmap), data.count <= 65_535 else {
            status = "Could not prepare a 64 × 64 JPEG for key \(key)"
            return false
        }

        guard transferJPEG(data, to: key, on: activeDevice) else { return false }
        cachedImages[key] = data
        status = "Icon sent to key \(key)"
        return true
    }

    private func transferJPEG(_ data: Data, to key: Int, on device: IOHIDDevice) -> Bool {
        guard (1...6).contains(key), data.count <= 65_535 else { return false }

        var start = Self.commandFrame("BAT")
        start[10] = UInt8((data.count >> 8) & 0xFF)
        start[11] = UInt8(data.count & 0xFF)
        start[12] = UInt8(key)
        guard send(start, to: device) else { return false }

        var offset = 0
        while offset < data.count {
            let count = min(reportLength, data.count - offset)
            var chunk = [UInt8](repeating: 0, count: reportLength)
            for (index, byte) in data[offset..<(offset + count)].enumerated() {
                chunk[index] = byte
            }
            guard send(chunk, to: device) else { return false }
            offset += count
        }

        return send(Self.commandFrame("STP"), to: device)
    }

    private func makeDeviceJPEG(from bitmap: NSBitmapImageRep) -> Data? {
        guard let source = bitmap.cgImage else { return nil }
        let side = 64
        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // The protocol renderer supplies its family-specific quarter-turn. This
        // adapter adds the N3's observed 180-degree correction before JPEG encoding.
        context.translateBy(x: CGFloat(side), y: CGFloat(side))
        context.rotate(by: .pi)
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))

        guard let corrected = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: corrected).representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.88]
        )
    }

    fileprivate func attach(_ device: IOHIDDevice) {
        if let activeDevice, CFEqual(activeDevice, device) { return }
        if activeDevice != nil { detach() }

        let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Stream Dock"
        let serial = IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String ?? ""
        activeDevice = device

        inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: inputLength)
        inputBuffer?.initialize(repeating: 0, count: inputLength)
        if let inputBuffer {
            IOHIDDeviceRegisterInputReportCallback(device, inputBuffer, inputLength, inputReportReceived, Unmanaged.passUnretained(self).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        }

        isConnected = true
        deviceDescription = serial.isEmpty ? product : "\(product) · \(serial)"
        status = "Connected · \(product)"

        // These commands are ephemeral display/runtime controls. They do not write firmware.
        _ = sendCommand("MOD", fields: [10: 0x33], on: device)
        _ = sendCommand("DIS", on: device)
        _ = sendCommand("LIG", fields: [10: UInt8(desiredBrightness)], on: device)
        _ = sendCommand("CONNECT", on: device)
        for (key, image) in cachedImages.sorted(by: { $0.key < $1.key }) {
            _ = transferJPEG(image, to: key, on: device)
        }
        onConnected?()

        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.sendHeartbeat() }
        }
        if let heartbeatTimer { RunLoop.main.add(heartbeatTimer, forMode: .common) }
    }

    fileprivate func detach() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        if let activeDevice {
            IOHIDDeviceUnscheduleFromRunLoop(activeDevice, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        }
        inputBuffer?.deallocate()
        inputBuffer = nil
        activeDevice = nil
        isConnected = false
        status = "Device disconnected · reconnecting…"
    }

    fileprivate func received(_ bytes: [UInt8]) {
        guard bytes.count >= 11, bytes.starts(with: [0x41, 0x43, 0x4B]) else { return }
        let code = bytes[9]
        let state = bytes[10] != 0

        if (1...6).contains(code) {
            dispatch("key\(code)", isDown: state, label: "Key \(code) \(state ? "pressed" : "released")")
            return
        }

        // These non-LCD buttons report a single event when released on this family.
        let auxiliary: [UInt8: String] = [0x25: "button7", 0x30: "button8", 0x31: "button9"]
        if let control = auxiliary[code] {
            dispatch(control, isDown: true, label: "Button \(control.dropFirst(6)) pressed")
            return
        }

        let encoderPresses: [UInt8: String] = [0x33: "knob1Press", 0x35: "knob2Press", 0x34: "knob3Press"]
        if let control = encoderPresses[code] {
            let knob = control.dropFirst(4).dropLast(5)
            dispatch(control, isDown: state, label: "Knob \(knob) \(state ? "pressed" : "released")")
            return
        }

        let rotations: [UInt8: (String, String)] = [
            0x90: ("knob1CCW", "Knob 1 counterclockwise"),
            0x91: ("knob1CW", "Knob 1 clockwise"),
            0x50: ("knob2CCW", "Knob 2 counterclockwise"),
            0x51: ("knob2CW", "Knob 2 clockwise"),
            0x60: ("knob3CCW", "Knob 3 counterclockwise"),
            0x61: ("knob3CW", "Knob 3 clockwise"),
        ]
        if let (control, label) = rotations[code] {
            dispatch(control, isDown: true, label: label)
        }
    }

    private func dispatch(_ id: String, isDown: Bool, label: String) {
        recentEvent = label
        eventHistory.insert(label, at: 0)
        if eventHistory.count > 6 { eventHistory.removeLast(eventHistory.count - 6) }
        onControlEvent?(id, isDown)
    }

    private func sendCommand(_ name: String, fields: [Int: UInt8] = [:], on device: IOHIDDevice) -> Bool {
        var report = Self.commandFrame(name)
        for (index, value) in fields where report.indices.contains(index) { report[index] = value }
        return send(report, to: device)
    }

    private func sendHeartbeat() {
        guard let activeDevice else { return }
        _ = sendCommand("CONNECT", on: activeDevice)
    }

    private func send(_ report: [UInt8], to device: IOHIDDevice) -> Bool {
        guard report.count == reportLength else { return false }
        let result = report.withUnsafeBufferPointer { buffer in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, buffer.baseAddress!, buffer.count)
        }
        if result != kIOReturnSuccess {
            status = "Device write failed · \(Self.hex(result))"
            return false
        }
        return true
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
        heartbeatTimer?.invalidate()
        inputBuffer?.deallocate()
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }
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
    DispatchQueue.main.async { controller.received(bytes) }
}
