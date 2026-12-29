import AppKit
import Combine
import Foundation

enum AgentRadarState: String, Codable, Sendable {
    case running
    case completed
    case attention
    case failed
    case unknown
}

struct AgentRadarDot: Equatable, Sendable {
    let sessionID: String
    let state: AgentRadarState
    let acknowledged: Bool
    let signalID: String?
}

struct AgentRadarFrame: Equatable, Sendable {
    let slots: [AgentRadarDot?]

    static let empty = AgentRadarFrame(slots: Array(repeating: nil, count: 9))
    var isEmpty: Bool { !slots.contains { $0 != nil } }
}

/// Normalized, state-only input consumed by Agent Radar. Providers map their
/// own lifecycle and status vocabulary into these values before publishing.
struct AgentRadarSourceSession: Sendable, Equatable {
    let id: String
    let state: AgentRadarState
    let kind: String?
    let revision: String?
    let changedAt: Date?
    let isLive: Bool
    let isRelevant: Bool
}

enum AgentRadarSourceEvent: Sendable {
    case upsert(AgentRadarSourceSession)
    case lost(sessionID: String)
    case finished(sessionID: String)
    case removed(sessionID: String)
}

enum AgentRadarSourceUpdate: Sendable {
    case availability(connected: Bool)
    case heartbeat
    case snapshot([AgentRadarSourceSession])
    case event(AgentRadarSourceEvent)
}

struct AgentRadarSession: Codable, Identifiable, Equatable {
    var id: String
    var state: AgentRadarState
    var kind: String?
    var signalID: String?
    var acknowledgedSignalID: String?
    var reviewedSignalID: String?
    var resolvedSignalID: String?
    var completedUntil: Date?
    var changedAt: Date?
    var sourceIsLive: Bool
    var isRelevant: Bool
    var updatedAt: Date
}

struct AgentRadarHistoryEvent: Codable, Identifiable, Equatable {
    var id: String
    var sessionID: String
    var state: AgentRadarState
    var kind: String?
    var signalID: String
    var occurredAt: Date
}

struct AgentRadarArchive: Codable {
    var sessions: [AgentRadarSession]
    var history: [AgentRadarHistoryEvent]

    init(sessions: [AgentRadarSession], history: [AgentRadarHistoryEvent] = []) {
        self.sessions = sessions
        self.history = history
    }

    private enum CodingKeys: String, CodingKey {
        case sessions
        case history
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try container.decode([AgentRadarSession].self, forKey: .sessions)
        history = try container.decodeIfPresent([AgentRadarHistoryEvent].self, forKey: .history) ?? []
    }
}

enum AgentRadarArchiveValidator {
    static func validate(_ data: Data) throws {
        let archive = try JSONDecoder().decode(AgentRadarArchive.self, from: data)
        guard archive.sessions.count <= 20_000 else {
            throw ConfigurationStorageError.invalidProfile("the Agent Radar archive contains too many sessions")
        }
        guard archive.history.count <= 100_000 else {
            throw ConfigurationStorageError.invalidProfile("the Agent Radar history contains too many events")
        }
        var identifiers = Set<String>()
        for session in archive.sessions {
            guard !session.id.isEmpty, identifiers.insert(session.id).inserted else {
                throw ConfigurationStorageError.invalidProfile("the Agent Radar archive contains an empty or duplicate session ID")
            }
        }
        var eventIdentifiers = Set<String>()
        for event in archive.history {
            guard !event.id.isEmpty, eventIdentifiers.insert(event.id).inserted else {
                throw ConfigurationStorageError.invalidProfile("the Agent Radar history contains an empty or duplicate event ID")
            }
        }
    }
}

/// Provider-independent, state-only projection for the nine-dot display.
@MainActor
final class AgentRadarStore: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var sessionCount = 0
    @Published private(set) var hiddenSessionCount = 0

    private let archiveURL: URL
    private var sessions: [String: AgentRadarSession]
    private var history: [String: AgentRadarHistoryEvent]
    private var archiveWritesBlocked = false
    private(set) var persistenceIssue: String?
    var onPersistenceIssue: ((String) -> Void)?
    private var slotAssignments = Array<String?>(repeating: nil, count: 9)
    private let completedRetention: TimeInterval = 15 * 60

    init(archiveURL: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let directory = support.appendingPathComponent("ShortDock", isDirectory: true)
        let archiveFileURL = archiveURL ?? directory.appendingPathComponent("AgentRadar.json")
        let archiveDirectory = archiveFileURL.deletingLastPathComponent()
        self.archiveURL = archiveFileURL
        var archive: AgentRadarArchive?
        if FileManager.default.fileExists(atPath: archiveFileURL.path) {
            do {
                let data = try ConfigurationFileLock.withExclusiveLock(rootURL: archiveDirectory) {
                    try Data(contentsOf: archiveFileURL)
                }
                try AgentRadarArchiveValidator.validate(data)
                archive = try JSONDecoder().decode(AgentRadarArchive.self, from: data)
            } catch {
                archiveWritesBlocked = true
                persistenceIssue = "Agent Radar history could not be read and will not be replaced. \(error.localizedDescription)"
            }
        }
        sessions = [:]
        history = (archive?.history ?? []).reduce(into: [:]) { $0[$1.id] = $1 }
        for session in archive?.sessions ?? [] {
            guard let signalID = session.signalID else { continue }
            recordHistory(
                sessionID: session.id,
                state: session.state,
                kind: session.kind,
                signalID: signalID,
                occurredAt: session.changedAt ?? session.updatedAt
            )
        }
        sessions = (archive?.sessions ?? []).filter { $0.state == .completed }
            .reduce(into: [:]) { $0[$1.id] = $1 }
        pruneExpiredCompletions()
        updateCount()
    }

    func apply(_ update: AgentRadarSourceUpdate) {
        switch update {
        case .availability(let connected):
            isConnected = connected
            if !connected {
                sessions = sessions.filter { $0.value.state == .completed }
            }
        case .heartbeat:
            isConnected = true
            return
        case .snapshot(let sources):
            isConnected = true
            applySnapshot(sources)
        case .event(let event):
            isConnected = true
            applyEvent(event)
        }
        pruneExpiredCompletions()
        updateCount()
        saveArchive()
    }

    func displayFrame() -> AgentRadarFrame {
        pruneExpiredCompletions()
        updateCount()
        let candidates = sessions.values
            .filter(isDisplayable)
            .sorted(by: precedes)
        let selected = Array(candidates.prefix(9))
        let selectedIDs = Set(selected.map(\.id))
        hiddenSessionCount = max(0, candidates.count - selected.count)
        var nextSlots = slotAssignments.map { id in id.flatMap { selectedIDs.contains($0) ? $0 : nil } }

        for session in selected where !nextSlots.contains(session.id) {
            if let emptyIndex = nextSlots.firstIndex(where: { $0 == nil }) {
                nextSlots[emptyIndex] = session.id
            }
        }
        slotAssignments = nextSlots

        let byID = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
        return AgentRadarFrame(slots: nextSlots.map { id in
            guard let id, let session = byID[id] else { return nil }
            let state = isConnected || session.state == .completed || session.state == .failed
                ? session.state
                : .unknown
            return AgentRadarDot(
                sessionID: id,
                state: state,
                acknowledged: session.acknowledgedSignalID == session.signalID,
                signalID: session.signalID
            )
        })
    }

    func acknowledgeVisibleActionable(in frame: AgentRadarFrame) {
        for dot in frame.slots.compactMap({ $0 }) where dot.state == .attention || dot.state == .failed {
            guard var session = sessions[dot.sessionID], let signalID = dot.signalID,
                  session.signalID == signalID else { continue }
            session.acknowledgedSignalID = signalID
            sessions[session.id] = session
        }
        updateCount()
        saveArchive()
    }

    func reviewVisibleCompletions(in frame: AgentRadarFrame) {
        for dot in frame.slots.compactMap({ $0 }) where dot.state == .completed {
            guard var session = sessions[dot.sessionID], let signalID = dot.signalID,
                  session.signalID == signalID else { continue }
            session.reviewedSignalID = signalID
            sessions[session.id] = session
        }
        updateCount()
        saveArchive()
    }

    func resolveVisibleFailures(in frame: AgentRadarFrame) {
        for dot in frame.slots.compactMap({ $0 }) where dot.state == .failed {
            guard var session = sessions[dot.sessionID], let signalID = dot.signalID,
                  session.signalID == signalID else { continue }
            session.resolvedSignalID = signalID
            sessions[session.id] = session
        }
        updateCount()
        saveArchive()
    }

    func reloadPersistedArchive() throws {
        let directory = archiveURL.deletingLastPathComponent()
        let archive = try ConfigurationFileLock.withExclusiveLock(rootURL: directory) { () -> AgentRadarArchive? in
            guard FileManager.default.fileExists(atPath: archiveURL.path) else { return nil }
            let data = try Data(contentsOf: archiveURL)
            try AgentRadarArchiveValidator.validate(data)
            return try JSONDecoder().decode(AgentRadarArchive.self, from: data)
        }
        history = (archive?.history ?? []).reduce(into: [:]) { $0[$1.id] = $1 }
        for session in archive?.sessions ?? [] {
            guard let signalID = session.signalID else { continue }
            recordHistory(
                sessionID: session.id,
                state: session.state,
                kind: session.kind,
                signalID: signalID,
                occurredAt: session.changedAt ?? session.updatedAt
            )
        }
        sessions = (archive?.sessions ?? []).filter { $0.state == .completed }
            .reduce(into: [:]) { $0[$1.id] = $1 }
        archiveWritesBlocked = false
        persistenceIssue = nil
        pruneExpiredCompletions()
        updateCount()
    }

    private func applySnapshot(_ sources: [AgentRadarSourceSession]) {
        let previous = sessions
        var reconciled: [String: AgentRadarSession] = [:]

        for source in sources where source.isRelevant {
            reconciled[source.id] = projectedSession(source, previous: previous[source.id])
        }

        for (id, old) in previous where old.state == .completed {
            if reconciled[id] == nil && !isExpired(old) { reconciled[id] = old }
        }
        sessions = reconciled
    }

    private func applyEvent(_ event: AgentRadarSourceEvent) {
        switch event {
        case .upsert(let source):
            guard source.isRelevant else {
                sessions.removeValue(forKey: source.id)
                return
            }
            sessions[source.id] = projectedSession(source, previous: sessions[source.id])
        case .lost(let id):
            guard var session = sessions[id] else { return }
            if session.state != .completed && session.state != .failed { session.state = .unknown }
            session.sourceIsLive = true
            session.kind = nil
            session.updatedAt = Date()
            sessions[id] = session
        case .finished(let id):
            guard var session = sessions[id] else { return }
            if session.state != .completed && session.state != .failed { session.state = .unknown }
            session.sourceIsLive = false
            session.kind = nil
            session.updatedAt = Date()
            sessions[id] = session
        case .removed(let id):
            sessions.removeValue(forKey: id)
        }
    }

    private func projectedSession(
        _ source: AgentRadarSourceSession,
        previous: AgentRadarSession?
    ) -> AgentRadarSession {
        let state = source.state
        let signalID: String?
        if state == .unknown {
            signalID = nil
        } else if source.revision == nil,
                  previous?.state == state,
                  previous?.kind == source.kind {
            signalID = previous?.signalID ?? "\(source.id)|\(state.rawValue)|\(source.kind ?? "")"
        } else {
            signalID = "\(source.id)|\(state.rawValue)|\(source.revision ?? "")|\(source.kind ?? "")"
        }
        let sameSignal = signalID != nil && signalID == previous?.signalID
        let now = Date()
        let completedUntil: Date?
        if state == .completed {
            completedUntil = sameSignal
                ? previous?.completedUntil
                : source.changedAt?.addingTimeInterval(completedRetention)
                    ?? now.addingTimeInterval(completedRetention)
        } else {
            completedUntil = nil
        }
        if let signalID {
            recordHistory(
                sessionID: source.id,
                state: state,
                kind: source.kind,
                signalID: signalID,
                occurredAt: source.changedAt ?? now
            )
        }
        return AgentRadarSession(
            id: source.id,
            state: state,
            kind: source.kind,
            signalID: signalID,
            acknowledgedSignalID: sameSignal ? previous?.acknowledgedSignalID : nil,
            reviewedSignalID: sameSignal ? previous?.reviewedSignalID : nil,
            resolvedSignalID: sameSignal ? previous?.resolvedSignalID : nil,
            completedUntil: completedUntil,
            changedAt: source.changedAt,
            sourceIsLive: source.isLive,
            isRelevant: source.isRelevant,
            updatedAt: now
        )
    }

    private func isDisplayable(_ session: AgentRadarSession) -> Bool {
        guard session.isRelevant else { return false }
        switch session.state {
        case .failed:
            return session.resolvedSignalID != session.signalID
        case .running, .attention, .unknown:
            return session.sourceIsLive || !isConnected
        case .completed:
            return session.reviewedSignalID != session.signalID && !isExpired(session)
        }
    }

    private func precedes(_ lhs: AgentRadarSession, _ rhs: AgentRadarSession) -> Bool {
        let leftRank = priority(lhs)
        let rightRank = priority(rhs)
        if leftRank != rightRank { return leftRank < rightRank }
        if let leftTime = lhs.changedAt, let rightTime = rhs.changedAt, leftTime != rightTime { return leftTime < rightTime }
        return lhs.id < rhs.id
    }

    private func priority(_ session: AgentRadarSession) -> Int {
        switch session.state {
        case .failed: return 0
        case .attention: return 1
        case .running: return 2
        case .completed: return 3
        case .unknown: return 4
        }
    }

    private func isExpired(_ session: AgentRadarSession) -> Bool {
        session.state == .completed && (session.completedUntil ?? .distantPast) <= Date()
    }

    private func pruneExpiredCompletions() {
        sessions = sessions.filter { _, session in !isExpired(session) }
    }

    private func recordHistory(
        sessionID: String,
        state: AgentRadarState,
        kind: String?,
        signalID: String,
        occurredAt: Date
    ) {
        let eventID = "\(sessionID)|\(signalID)"
        guard history[eventID] == nil else { return }
        history[eventID] = AgentRadarHistoryEvent(
            id: eventID,
            sessionID: sessionID,
            state: state,
            kind: kind,
            signalID: signalID,
            occurredAt: occurredAt
        )
        if history.count > 100_000,
           let oldestID = history.values.min(by: { $0.occurredAt < $1.occurredAt })?.id {
            history.removeValue(forKey: oldestID)
        }
    }

    private func updateCount() {
        sessionCount = sessions.values.filter(isDisplayable).count
    }

    private func saveArchive() {
        guard !archiveWritesBlocked else { return }
        let directory = archiveURL.deletingLastPathComponent()
        let archive = AgentRadarArchive(
            sessions: Array(sessions.values),
            history: history.values.sorted {
                if $0.occurredAt != $1.occurredAt { return $0.occurredAt < $1.occurredAt }
                return $0.id < $1.id
            }
        )
        do {
            let data = try JSONEncoder().encode(archive)
            try AgentRadarArchiveValidator.validate(data)
            try ConfigurationFileLock.withExclusiveLock(rootURL: directory) {
                try AtomicConfigurationFile.replace(data, at: archiveURL)
            }
        } catch {
            archiveWritesBlocked = true
            persistenceIssue = "Agent Radar history could not be saved safely. \(error.localizedDescription)"
            onPersistenceIssue?(persistenceIssue ?? "Agent Radar history could not be saved safely.")
        }
    }

}

enum AgentRadarRenderer {
    private static let dotRadius: CGFloat = 5
    private static let centers: [CGFloat] = [12, 32, 52]

    static func makeBitmap(frame: AgentRadarFrame, attentionIntensity: Double = 1) -> NSBitmapImageRep? {
        let side = 64
        guard frame.slots.count == 9,
              let bitmap = NSBitmapImageRep(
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

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))

        for (index, dot) in frame.slots.enumerated() {
            guard let dot else { continue }
            let row = index / 3
            let column = index % 3
            let intensity = (dot.state == .attention || dot.state == .failed) && !dot.acknowledged
                ? max(0.2, min(1, attentionIntensity))
                : 1
            let color = color(for: dot.state, intensity: intensity)
            context.setFillColor(color.cgColor)
            let center = CGPoint(x: centers[column], y: centers[row])
            context.fillEllipse(in: CGRect(
                x: center.x - dotRadius,
                y: center.y - dotRadius,
                width: dotRadius * 2,
                height: dotRadius * 2
            ))
        }

        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private static func color(for state: AgentRadarState, intensity: Double) -> NSColor {
        let base: (CGFloat, CGFloat, CGFloat)
        switch state {
        case .running: base = (54, 201, 120)
        case .completed: base = (83, 156, 255)
        case .attention: base = (255, 179, 64)
        case .failed: base = (239, 68, 68)
        case .unknown: base = (136, 136, 136)
        }
        let scale = CGFloat(intensity / 255)
        return NSColor(
            calibratedRed: base.0 * scale,
            green: base.1 * scale,
            blue: base.2 * scale,
            alpha: 1
        )
    }

    static func breathingFrames(for frame: AgentRadarFrame, count: Int = 18) -> [NSBitmapImageRep] {
        guard count > 0 else { return [] }
        return (0..<count).compactMap { index in
            let phase = Double(index) / Double(count)
            let intensity = 0.2 + 0.8 * (0.5 - 0.5 * cos(phase * 2 * .pi))
            return makeBitmap(frame: frame, attentionIntensity: intensity)
        }
    }

    static let benchmarkFrame = AgentRadarFrame(slots: [
        AgentRadarDot(sessionID: "benchmark-running", state: .running, acknowledged: false, signalID: nil),
        nil,
        AgentRadarDot(sessionID: "benchmark-completed", state: .completed, acknowledged: false, signalID: nil),
        nil,
        AgentRadarDot(sessionID: "benchmark-attention", state: .attention, acknowledged: false, signalID: "benchmark-attention"),
        nil,
        AgentRadarDot(sessionID: "benchmark-failed", state: .failed, acknowledged: false, signalID: "benchmark-failed"),
        nil,
        AgentRadarDot(sessionID: "benchmark-unknown", state: .unknown, acknowledged: false, signalID: nil),
    ])
}
