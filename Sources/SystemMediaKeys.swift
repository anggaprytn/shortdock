import AppKit
import CoreGraphics
import Foundation

struct SystemMediaKeyEventDescriptor: Equatable {
    enum Edge: Equatable {
        case down
        case up

        var encodedValue: Int { self == .down ? 0xA : 0xB }
    }

    let keyCode: Int
    let edge: Edge

    var data1: Int { (keyCode << 16) | (edge.encodedValue << 8) }
    var data2: Int { -1 }

    static func eventPair(for action: SystemMediaKeyAction) -> (down: Self, up: Self) {
        (
            Self(keyCode: action.mediaKeyCode, edge: .down),
            Self(keyCode: action.mediaKeyCode, edge: .up)
        )
    }
}

struct SystemMediaKeyBurst: Equatable {
    let action: SystemMediaKeyAction
    var count: Int
}

/// Keeps adjacent compatible actions compact while retaining their exact count
/// and ordering. A direction change always starts a new burst.
struct SystemMediaKeyBurstAccumulator {
    private(set) var bursts: [SystemMediaKeyBurst] = []

    @discardableResult
    mutating func append(_ action: SystemMediaKeyAction) -> Int {
        if bursts.last?.action == action {
            let index = bursts.count - 1
            bursts[index].count += 1
            return index
        }
        bursts.append(SystemMediaKeyBurst(action: action, count: 1))
        return bursts.count - 1
    }

    mutating func drain() -> [SystemMediaKeyBurst] {
        let pending = bursts
        bursts.removeAll(keepingCapacity: true)
        return pending
    }
}

enum NativeMediaKeyPostResult {
    case posted
    case permissionRequired
    case eventCreationFailed
}

@MainActor
enum SystemMediaKeyEventFactory {
    static func make(_ descriptor: SystemMediaKeyEventDescriptor) -> CGEvent? {
        // macOS media controls are system-defined auxiliary-button events.
        // Keeping both edges preserves normal keyboard volume and transport behavior.
        NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: descriptor.data1,
            data2: descriptor.data2
        )?.cgEvent
    }
}

@MainActor
enum NativeMediaKeyPoster {
    private static var requestedPostEventAccess = false

    static func post(_ action: SystemMediaKeyAction, repeating count: Int) -> NativeMediaKeyPostResult {
        guard count > 0 else { return .posted }
        guard hasPostEventAccess() else { return .permissionRequired }

        let descriptors = SystemMediaKeyEventDescriptor.eventPair(for: action)
        for _ in 0..<count {
            guard let down = SystemMediaKeyEventFactory.make(descriptors.down),
                  let up = SystemMediaKeyEventFactory.make(descriptors.up) else {
                return .eventCreationFailed
            }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return .posted
    }

    private static func hasPostEventAccess() -> Bool {
        if CGPreflightPostEventAccess() { return true }
        if !requestedPostEventAccess {
            requestedPostEventAccess = true
            _ = CGRequestPostEventAccess()
        }
        return CGPreflightPostEventAccess()
    }
}
