import Foundation

struct LCDPageIdentity: Equatable {
    let profileID: String
    let pageID: String
}

struct LCDPageTransitionToken: Equatable {
    let version: UInt64
    let page: LCDPageIdentity
}

struct LCDPageTransitionCoordinator {
    private enum Phase: Equatable {
        case waiting
        case syncing(LCDPageTransitionToken)
        case ready(LCDPageIdentity)
        case failed(LCDPageIdentity)
    }

    private(set) var version: UInt64 = 0
    private var phase: Phase = .waiting

    var isSyncing: Bool {
        if case .syncing = phase { return true }
        return false
    }

    var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    mutating func begin(profileID: String, pageID: String) -> LCDPageTransitionToken {
        version &+= 1
        let token = LCDPageTransitionToken(
            version: version,
            page: LCDPageIdentity(profileID: profileID, pageID: pageID)
        )
        phase = .syncing(token)
        return token
    }

    @discardableResult
    mutating func finish(_ token: LCDPageTransitionToken, succeeded: Bool) -> Bool {
        guard case .syncing(let current) = phase, current == token else { return false }
        phase = succeeded ? .ready(token.page) : .failed(token.page)
        return true
    }

    mutating func disconnect() {
        version &+= 1
        phase = .waiting
    }

    func isCurrent(_ token: LCDPageTransitionToken) -> Bool {
        guard case .syncing(let current) = phase else { return false }
        return current == token
    }

    func isReady(profileID: String, pageID: String) -> Bool {
        guard case .ready(let current) = phase else { return false }
        return current.profileID == profileID && current.pageID == pageID
    }

    func isReady(for slot: LCDArtworkSlot) -> Bool {
        guard case .ready(let current) = phase else { return false }
        return current.profileID == slot.profileID && current.pageID == slot.pageID
    }
}

/// Thread-safe version gate shared with the HID output queue. A batch may
/// finish its current key image, then it must stop before starting another key
/// if a newer page transition has been requested.
final class ArtworkVersionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var latestVersion: UInt64 = 0

    func setLatest(_ version: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        latestVersion = max(latestVersion, version)
    }

    func isLatest(_ version: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return latestVersion == version
    }
}
