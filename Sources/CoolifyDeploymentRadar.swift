import AppKit
import Foundation

enum ExternalConnectionHealth: String, Codable, Equatable, Sendable {
    case fresh
    case stale
    case unavailable
}

enum CoolifyDeploymentLifecycle: String, Codable, CaseIterable, Equatable, Sendable {
    case queued
    case running
    case succeeded
    case failed
    case cancelled
    case unknown

    static func map(apiStatus: String) -> CoolifyDeploymentLifecycle {
        switch apiStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "queued": return .queued
        case "in_progress": return .running
        case "finished": return .succeeded
        case "failed": return .failed
        case "cancelled-by-user": return .cancelled
        default: return .unknown
        }
    }

    var isActive: Bool { self == .queued || self == .running }
    var isTerminal: Bool { self == .succeeded || self == .failed || self == .cancelled }
}

struct CoolifyRadarSnapshot: Equatable, Sendable {
    let activeDeploymentCount: Int
    let unacknowledgedFailureCount: Int
    let recentFailureCount: Int
    let unknownDeploymentCount: Int
    let recentSuccessUntil: Date?
    let lastSuccessfulSync: Date?
    let health: ExternalConnectionHealth

    init(
        activeDeploymentCount: Int,
        unacknowledgedFailureCount: Int,
        recentFailureCount: Int = 0,
        unknownDeploymentCount: Int,
        recentSuccessUntil: Date?,
        lastSuccessfulSync: Date?,
        health: ExternalConnectionHealth
    ) {
        self.activeDeploymentCount = activeDeploymentCount
        self.unacknowledgedFailureCount = unacknowledgedFailureCount
        self.recentFailureCount = recentFailureCount
        self.unknownDeploymentCount = unknownDeploymentCount
        self.recentSuccessUntil = recentSuccessUntil
        self.lastSuccessfulSync = lastSuccessfulSync
        self.health = health
    }

    var blocksNonessentialOverlays: Bool { unacknowledgedFailureCount > 0 || recentFailureCount > 0 }

    func visualState(now: Date = Date()) -> CoolifyRadarVisualState {
        if activeDeploymentCount > 0 { return .deploying(activeDeploymentCount) }
        if recentFailureCount > 0 { return .failed(recentFailureCount) }
        if unacknowledgedFailureCount > 0 { return .failed(unacknowledgedFailureCount) }
        if health == .unavailable { return .unavailable }
        if health == .stale { return .stale }
        if unknownDeploymentCount > 0 { return .unknown }
        if let recentSuccessUntil, recentSuccessUntil > now { return .success }
        return .idle
    }
}

enum CoolifyGlobalDeploymentOverlayArbiter {
    static func overlaySnapshot(
        enabled: Bool,
        configuredConnectionCount: Int,
        snapshots: [CoolifyRadarSnapshot],
        now: Date = Date()
    ) -> CoolifyRadarSnapshot? {
        guard enabled,
              configuredConnectionCount > 0,
              snapshots.count == configuredConnectionCount,
              snapshots.allSatisfy({ $0.health == .fresh }) else { return nil }

        let activeCount = snapshots.reduce(0) { $0 + $1.activeDeploymentCount }
        let recentFailureCount = snapshots.reduce(0) { $0 + $1.recentFailureCount }
        let unknownCount = snapshots.reduce(0) { $0 + $1.unknownDeploymentCount }
        let latestSuccess = snapshots.compactMap(\.recentSuccessUntil)
            .filter { $0 > now }
            .max()
        let confirmedSuccess = unknownCount == 0 ? latestSuccess : nil
        guard recentFailureCount > 0 || activeCount > 0 || confirmedSuccess != nil else { return nil }
        return CoolifyRadarSnapshot(
            activeDeploymentCount: activeCount,
            unacknowledgedFailureCount: 0,
            recentFailureCount: recentFailureCount,
            unknownDeploymentCount: unknownCount,
            recentSuccessUntil: confirmedSuccess,
            lastSuccessfulSync: snapshots.compactMap(\.lastSuccessfulSync).min(),
            health: .fresh
        )
    }

    static func targetsKey(_ key: Int, enabled: Bool, targetKey: Int) -> Bool {
        enabled && (1...6).contains(key) && key == targetKey
    }
}

enum CoolifyRadarVisualState: Equatable {
    case idle
    case deploying(Int)
    case success
    case failed(Int)
    case unavailable
    case stale
    case unknown
}

enum CoolifyDeploymentRadar {
    static func connectionIDs(in profile: PadProfile) -> Set<String> {
        Set(profile.pages.flatMap(\.controls.values).compactMap { control -> String? in
            guard control.display == .coolifyDeployments,
                  let id = control.coolifyConnectionID,
                  !id.isEmpty else { return nil }
            return id
        })
    }
}

struct CoolifyDeploymentObservation: Equatable, Sendable {
    let deploymentID: String
    let applicationUUID: String?
    let lifecycle: CoolifyDeploymentLifecycle
    let createdAt: Date?
    let terminalConfirmationPending: Bool

    init(
        deploymentID: String,
        applicationUUID: String?,
        lifecycle: CoolifyDeploymentLifecycle,
        createdAt: Date?,
        terminalConfirmationPending: Bool = false
    ) {
        self.deploymentID = deploymentID
        self.applicationUUID = applicationUUID
        self.lifecycle = lifecycle
        self.createdAt = createdAt
        self.terminalConfirmationPending = terminalConfirmationPending
    }
}

struct CoolifyTrackedDeployment: Codable, Equatable, Sendable {
    var id: String
    var applicationUUID: String?
    var lifecycle: CoolifyDeploymentLifecycle
    var failureAcknowledged: Bool
    var createdAt: Date?
    var lastObservedAt: Date
    // Optional to keep existing persisted archives readable.
    var terminalConfirmationPending: Bool? = nil
    // Present only for a newly verified failed completion. Historical failures
    // from older archives have no feedback deadline and are never replayed.
    var terminalFeedbackUntil: Date? = nil
}

struct CoolifyPersistedConnectionState: Codable, Equatable, Sendable {
    var baselineEstablished = false
    var baselineAt: Date?
    var deployments: [String: CoolifyTrackedDeployment] = [:]
    var recentSuccessUntil: Date?
    var recentSuccessDeploymentID: String?
    var lastSuccessfulSync: Date?

    func snapshot(health: ExternalConnectionHealth, now: Date = Date()) -> CoolifyRadarSnapshot {
        CoolifyRadarSnapshot(
            activeDeploymentCount: deployments.values.filter { $0.lifecycle.isActive }.count,
            unacknowledgedFailureCount: deployments.values.filter {
                $0.lifecycle == .failed && !$0.failureAcknowledged
            }.count,
            recentFailureCount: deployments.values.filter {
                $0.lifecycle == .failed && ($0.terminalFeedbackUntil.map { $0 > now } ?? false)
            }.count,
            unknownDeploymentCount: deployments.values.filter { $0.lifecycle == .unknown }.count,
            recentSuccessUntil: recentSuccessUntil,
            lastSuccessfulSync: lastSuccessfulSync,
            health: health
        )
    }

    mutating func apply(
        _ observations: [CoolifyDeploymentObservation],
        at date: Date = Date(),
        successFeedbackDurationSeconds: TimeInterval = 5,
        failureFeedbackDurationSeconds: TimeInterval = 5
    ) {
        var unique: [String: CoolifyDeploymentObservation] = [:]
        for observation in observations where !observation.deploymentID.isEmpty {
            unique[observation.deploymentID] = observation
        }

        if !baselineEstablished {
            for observation in unique.values {
                deployments[observation.deploymentID] = CoolifyTrackedDeployment(
                    id: observation.deploymentID,
                    applicationUUID: observation.applicationUUID,
                    lifecycle: observation.lifecycle,
                    failureAcknowledged: observation.lifecycle == .failed,
                    createdAt: observation.createdAt,
                    lastObservedAt: date,
                    terminalConfirmationPending: observation.terminalConfirmationPending ? true : nil
                )
            }
            baselineEstablished = true
            baselineAt = date
            recentSuccessUntil = nil
            recentSuccessDeploymentID = nil
            lastSuccessfulSync = date
            pruneTerminalHistory()
            return
        }

        for observation in unique.values {
            if let previous = deployments[observation.deploymentID] {
                if previous.lifecycle == .succeeded && observation.lifecycle != .succeeded {
                    if recentSuccessDeploymentID == observation.deploymentID {
                        recentSuccessUntil = nil
                        recentSuccessDeploymentID = nil
                    }
                    deployments[observation.deploymentID] = CoolifyTrackedDeployment(
                        id: observation.deploymentID,
                        applicationUUID: observation.applicationUUID ?? previous.applicationUUID,
                        lifecycle: observation.lifecycle,
                        failureAcknowledged: false,
                        createdAt: observation.createdAt ?? previous.createdAt,
                        lastObservedAt: date,
                        terminalConfirmationPending: observation.terminalConfirmationPending ? true : nil
                    )
                    continue
                }
                guard previous.lifecycle.isActive || previous.lifecycle == .unknown else { continue }
                guard previous.lifecycle != observation.lifecycle else {
                    deployments[observation.deploymentID]?.applicationUUID = observation.applicationUUID ?? previous.applicationUUID
                    deployments[observation.deploymentID]?.lastObservedAt = date
                    deployments[observation.deploymentID]?.terminalConfirmationPending = observation.terminalConfirmationPending ? true : nil
                    continue
                }
                let transitionedFromActive = previous.lifecycle.isActive
                let hasPostBaselineCreation = observation.createdAt.map { $0 > (baselineAt ?? date) }
                    ?? (previous.lastObservedAt > (baselineAt ?? date))
                let isVerifiedTerminalOutcome = (observation.lifecycle == .succeeded || observation.lifecycle == .failed)
                    && !observation.terminalConfirmationPending
                let isNotificationWorthy = isVerifiedTerminalOutcome
                    && (transitionedFromActive || hasPostBaselineCreation)
                deployments[observation.deploymentID] = CoolifyTrackedDeployment(
                    id: observation.deploymentID,
                    applicationUUID: observation.applicationUUID ?? previous.applicationUUID,
                    lifecycle: observation.lifecycle,
                    failureAcknowledged: observation.lifecycle == .failed && !isNotificationWorthy,
                    createdAt: observation.createdAt ?? previous.createdAt,
                    lastObservedAt: date,
                    terminalConfirmationPending: observation.terminalConfirmationPending ? true : nil,
                    terminalFeedbackUntil: observation.lifecycle == .failed && isNotificationWorthy
                        ? date.addingTimeInterval(max(0, failureFeedbackDurationSeconds))
                        : previous.terminalFeedbackUntil
                )
                if observation.lifecycle == .succeeded && isNotificationWorthy {
                    recentSuccessUntil = date.addingTimeInterval(max(0, successFeedbackDurationSeconds))
                    recentSuccessDeploymentID = observation.deploymentID
                }
            } else {
                let predatesBaseline = observation.createdAt.map { $0 <= (baselineAt ?? date) } ?? true
                deployments[observation.deploymentID] = CoolifyTrackedDeployment(
                    id: observation.deploymentID,
                    applicationUUID: observation.applicationUUID,
                    lifecycle: observation.lifecycle,
                    failureAcknowledged: observation.lifecycle == .failed && predatesBaseline,
                    createdAt: observation.createdAt,
                    lastObservedAt: date,
                    terminalConfirmationPending: observation.terminalConfirmationPending ? true : nil,
                    terminalFeedbackUntil: observation.lifecycle == .failed
                        && !observation.terminalConfirmationPending
                        && !predatesBaseline
                        ? date.addingTimeInterval(max(0, failureFeedbackDurationSeconds))
                        : nil
                )
                if observation.lifecycle == .succeeded && !predatesBaseline {
                    recentSuccessUntil = date.addingTimeInterval(max(0, successFeedbackDurationSeconds))
                    recentSuccessDeploymentID = observation.deploymentID
                }
            }
        }
        lastSuccessfulSync = date
        pruneTerminalHistory()
    }

    mutating func acknowledgeFailures(at date: Date = Date()) {
        for id in deployments.keys where deployments[id]?.lifecycle == .failed {
            deployments[id]?.failureAcknowledged = true
            deployments[id]?.lastObservedAt = date
        }
    }

    var activeDeploymentsMissingFromNextSnapshot: [CoolifyTrackedDeployment] {
        deployments.values.filter { $0.lifecycle.isActive || $0.terminalConfirmationPending == true }
    }

    private mutating func pruneTerminalHistory() {
        let removable = deployments.values
            .filter { $0.lifecycle.isTerminal && ($0.lifecycle != .failed || $0.failureAcknowledged) }
            .sorted { $0.lastObservedAt > $1.lastObservedAt }
            .dropFirst(500)
        for item in removable { deployments.removeValue(forKey: item.id) }
    }
}

final class CoolifyStateStore {
    private let rootURL: URL
    private let fileManager: FileManager
    private var stateURL: URL { rootURL.appendingPathComponent("CoolifyDeployments.json") }

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.rootURL = support.appendingPathComponent("ShortDock", isDirectory: true)
        }
    }

    static func decodeArchive(_ data: Data) throws -> [String: CoolifyPersistedConnectionState] {
        let archive = try JSONDecoder().decode([String: CoolifyPersistedConnectionState].self, from: data)
        guard archive.allSatisfy({ connectionID, state in
            !connectionID.isEmpty && state.deployments.allSatisfy { id, deployment in
                !id.isEmpty && id == deployment.id
            }
        }) else {
            throw ExternalConnectionError.invalidConfiguration
        }
        return archive
    }

    static func encodeArchive(_ archive: [String: CoolifyPersistedConnectionState]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(archive)
    }

    func load(connectionID: String) throws -> CoolifyPersistedConnectionState {
        try ConfigurationFileLock.withExclusiveLock(rootURL: rootURL, fileManager: fileManager) {
            guard fileManager.fileExists(atPath: stateURL.path) else { return CoolifyPersistedConnectionState() }
            guard try stateURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  try stateURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw ExternalConnectionError.invalidConfiguration
            }
            let all = try Self.decodeArchive(Data(contentsOf: stateURL))
            return all[connectionID] ?? CoolifyPersistedConnectionState()
        }
    }

    func save(_ state: CoolifyPersistedConnectionState, connectionID: String) throws {
        try ConfigurationFileLock.withExclusiveLock(rootURL: rootURL, fileManager: fileManager) {
            var all: [String: CoolifyPersistedConnectionState] = [:]
            if fileManager.fileExists(atPath: stateURL.path) {
                guard try stateURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                      try stateURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw ExternalConnectionError.invalidConfiguration
                }
                all = try Self.decodeArchive(Data(contentsOf: stateURL))
            }
            all[connectionID] = state
            try AtomicConfigurationFile.replace(try Self.encodeArchive(all), at: stateURL)
        }
    }
}

struct CoolifyConnectionTestResult: Equatable, Sendable {
    let accessibleApplicationCount: Int
    let activeDeploymentCount: Int
}

struct CoolifyAPIObservation: Sendable {
    let deployments: [CoolifyDeploymentObservation]
    let requestCount: Int
    let responseBytes: Int
    let durationMilliseconds: Double
    let incompleteApplicationUUIDs: [String]
    let nextTerminalLookupCursor: Int?

    init(
        deployments: [CoolifyDeploymentObservation],
        requestCount: Int,
        responseBytes: Int,
        durationMilliseconds: Double,
        incompleteApplicationUUIDs: [String] = [],
        nextTerminalLookupCursor: Int? = nil
    ) {
        self.deployments = deployments
        self.requestCount = requestCount
        self.responseBytes = responseBytes
        self.durationMilliseconds = durationMilliseconds
        self.incompleteApplicationUUIDs = incompleteApplicationUUIDs
        self.nextTerminalLookupCursor = nextTerminalLookupCursor
    }
}

struct CoolifyApplicationDiscoveryObservation: Sendable {
    let applicationUUIDs: [String]
    let requestCount: Int
    let responseBytes: Int
    let durationMilliseconds: Double
}

private final class CoolifyAPIRequestMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var requests = 0
    private var bytes = 0

    func requestStarted() {
        lock.lock()
        requests += 1
        lock.unlock()
    }

    func responseReceived(byteCount: Int) {
        lock.lock()
        bytes += byteCount
        lock.unlock()
    }

    var snapshot: (requests: Int, responseBytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (requests, bytes)
    }
}

struct CoolifyDeploymentAPIClient: Sendable {
    static let recentHistoryTake = 25
    static let maximumTerminalLookupsPerActivePoll = 4
    static let maximumHistoryRequestsPerReconciliation = 200
    static let maximumConcurrentRequestsPerConnection = 3

    let connection: ExternalConnectionConfiguration
    let transport: any ExternalRequestTransport
    let historyRequestSpacing: TimeInterval

    init(
        connection: ExternalConnectionConfiguration,
        transport: any ExternalRequestTransport = URLSessionExternalRequestTransport(),
        historyRequestSpacing: TimeInterval = 0.1
    ) {
        self.connection = connection
        self.transport = transport
        self.historyRequestSpacing = max(0, historyRequestSpacing)
    }

    func testConnection(token: String) async throws -> CoolifyConnectionTestResult {
        let http = AuthenticatedExternalRequestClient(connection: connection, transport: transport)
        let resourcesData = try await http.get(path: ["resources"], token: token)
        try Task.checkCancellation()
        let resources = try JSONDecoder().decode(
            [CoolifyResourceDTO].self,
            from: resourcesData
        )
        let activeData = try await http.get(path: ["deployments"], token: token)
        try Task.checkCancellation()
        let active = try JSONDecoder().decode(
            [CoolifyDeploymentDTO].self,
            from: activeData
        )
        if let application = resources.first(where: \.isApplication) {
            let historyData = try await http.get(
                path: ["deployments", "applications", application.uuid],
                query: [
                    URLQueryItem(name: "skip", value: "0"),
                    URLQueryItem(name: "take", value: "1"),
                ],
                token: token
            )
            _ = try JSONDecoder().decode(CoolifyApplicationDeploymentHistoryDTO.self, from: historyData)
        }
        return CoolifyConnectionTestResult(
            accessibleApplicationCount: resources.filter(\.isApplication).count,
            activeDeploymentCount: active.count
        )
    }

    func discoverApplications(token: String) async throws -> CoolifyApplicationDiscoveryObservation {
        let started = ProcessInfo.processInfo.systemUptime
        let metrics = CoolifyAPIRequestMetrics()
        let http = AuthenticatedExternalRequestClient(connection: connection, transport: transport)
        metrics.requestStarted()
        let data = try await http.get(path: ["resources"], token: token)
        metrics.responseReceived(byteCount: data.count)
        let resources = try JSONDecoder().decode([CoolifyResourceDTO].self, from: data)
            .filter(\.isApplication)
        let measured = metrics.snapshot
        return CoolifyApplicationDiscoveryObservation(
            applicationUUIDs: resources.map(\.uuid),
            requestCount: measured.requests,
            responseBytes: measured.responseBytes,
            durationMilliseconds: max(0, ProcessInfo.processInfo.systemUptime - started) * 1_000
        )
    }

    func pollActiveDeployments(
        token: String,
        awaitingTerminalConfirmation: [CoolifyTrackedDeployment],
        terminalLookupCursor: Int = 0
    ) async throws -> CoolifyAPIObservation {
        let started = ProcessInfo.processInfo.systemUptime
        let metrics = CoolifyAPIRequestMetrics()
        let http = AuthenticatedExternalRequestClient(connection: connection, transport: transport)
        metrics.requestStarted()
        let activeData = try await http.get(path: ["deployments"], token: token)
        metrics.responseReceived(byteCount: activeData.count)
        let activeDTOs = try JSONDecoder().decode([CoolifyDeploymentDTO].self, from: activeData)
        var observations = activeDTOs.map { $0.observation(applicationUUID: nil) }
        let activeIDs = Set(activeDTOs.map(\.deploymentUUID))
        let missing = awaitingTerminalConfirmation
            .filter { !activeIDs.contains($0.id) }
            .sorted { $0.id < $1.id }
        let lookupCount = min(Self.maximumTerminalLookupsPerActivePoll, missing.count)
        let startIndex = missing.isEmpty ? 0 : terminalLookupCursor % missing.count
        let selected = (0..<lookupCount).map { missing[(startIndex + $0) % missing.count] }
        for (index, deployment) in selected.enumerated() {
            if index > 0 && historyRequestSpacing > 0 {
                try await Task.sleep(nanoseconds: UInt64(historyRequestSpacing * 1_000_000_000))
            }
            metrics.requestStarted()
            do {
                let data = try await http.get(path: ["deployments", deployment.id], token: token)
                metrics.responseReceived(byteCount: data.count)
                let details = try JSONDecoder().decode(CoolifyDeploymentDTO.self, from: data)
                let detailObservation = details.observation(applicationUUID: deployment.applicationUUID)
                if detailObservation.lifecycle == .unknown {
                    observations.append(CoolifyDeploymentObservation(
                        deploymentID: detailObservation.deploymentID,
                        applicationUUID: detailObservation.applicationUUID,
                        lifecycle: detailObservation.lifecycle,
                        createdAt: detailObservation.createdAt,
                        terminalConfirmationPending: true
                    ))
                } else {
                    observations.append(detailObservation)
                }
            } catch ExternalConnectionError.httpStatus(404) {
                observations.append(CoolifyDeploymentObservation(
                    deploymentID: deployment.id,
                    applicationUUID: deployment.applicationUUID,
                    lifecycle: .unknown,
                    createdAt: deployment.createdAt,
                    terminalConfirmationPending: true
                ))
            }
        }

        let measured = metrics.snapshot
        return CoolifyAPIObservation(
            deployments: observations,
            requestCount: measured.requests,
            responseBytes: measured.responseBytes,
            durationMilliseconds: max(0, ProcessInfo.processInfo.systemUptime - started) * 1_000,
            nextTerminalLookupCursor: missing.isEmpty ? nil : (startIndex + lookupCount) % missing.count
        )
    }

    func reconcileHistory(
        applicationUUIDs: [String],
        token: String
    ) async throws -> CoolifyAPIObservation {
        struct PaginationCursor {
            let applicationUUID: String
            let nextSkip: Int
        }

        let started = ProcessInfo.processInfo.systemUptime
        let metrics = CoolifyAPIRequestMetrics()
        let http = AuthenticatedExternalRequestClient(connection: connection, transport: transport)
        var observations: [CoolifyDeploymentObservation] = []
        var missingApplications: [String] = []
        var incompleteApplications = Set<String>()
        var pendingPages: [PaginationCursor] = []
        var attemptedApplications = Set<String>()
        var historyRequestCount = 0

        func waitBetweenRequests() async throws {
            try Task.checkCancellation()
            if historyRequestCount > 0 && historyRequestSpacing > 0 {
                try await Task.sleep(nanoseconds: UInt64(historyRequestSpacing * 1_000_000_000))
            }
        }

        func fetchPage(applicationUUID: String, skip: Int) async throws -> CoolifyApplicationDeploymentHistoryDTO? {
            try await waitBetweenRequests()
            try Task.checkCancellation()
            metrics.requestStarted()
            historyRequestCount += 1
            do {
                let data = try await http.get(
                    path: ["deployments", "applications", applicationUUID],
                    query: [
                        URLQueryItem(name: "skip", value: String(skip)),
                        URLQueryItem(name: "take", value: String(Self.recentHistoryTake)),
                    ],
                    token: token
                )
                metrics.responseReceived(byteCount: data.count)
                return try JSONDecoder().decode(CoolifyApplicationDeploymentHistoryDTO.self, from: data)
            } catch ExternalConnectionError.httpStatus(404) {
                missingApplications.append(applicationUUID)
                return nil
            }
        }

        for applicationUUID in applicationUUIDs {
            if historyRequestCount >= Self.maximumHistoryRequestsPerReconciliation { break }
            attemptedApplications.insert(applicationUUID)
            guard let page = try await fetchPage(applicationUUID: applicationUUID, skip: 0) else { continue }
            observations.append(contentsOf: page.deployments.map { $0.observation(applicationUUID: applicationUUID) })
            let countSuggestsMore = page.count.map { $0 > page.deployments.count } ?? false
            if page.deployments.count == Self.recentHistoryTake || countSuggestsMore {
                if page.deployments.isEmpty {
                    incompleteApplications.insert(applicationUUID)
                } else {
                    pendingPages.append(PaginationCursor(applicationUUID: applicationUUID, nextSkip: Self.recentHistoryTake))
                }
            }
        }

        while !pendingPages.isEmpty && historyRequestCount < Self.maximumHistoryRequestsPerReconciliation {
            try Task.checkCancellation()
            let cursor = pendingPages.removeFirst()
            guard let page = try await fetchPage(applicationUUID: cursor.applicationUUID, skip: cursor.nextSkip) else {
                continue
            }
            observations.append(contentsOf: page.deployments.map { $0.observation(applicationUUID: cursor.applicationUUID) })
            let countSuggestsMore = page.count.map { $0 > cursor.nextSkip + page.deployments.count } ?? false
            if page.deployments.count == Self.recentHistoryTake || countSuggestsMore {
                if page.deployments.isEmpty {
                    incompleteApplications.insert(cursor.applicationUUID)
                } else {
                    pendingPages.append(PaginationCursor(
                        applicationUUID: cursor.applicationUUID,
                        nextSkip: cursor.nextSkip + Self.recentHistoryTake
                    ))
                }
            }
        }

        let incomplete = incompleteApplications.union(pendingPages.map(\.applicationUUID))
            .union(applicationUUIDs.filter { !attemptedApplications.contains($0) })
            .union(missingApplications)
        let measured = metrics.snapshot
        return CoolifyAPIObservation(
            deployments: observations,
            requestCount: measured.requests,
            responseBytes: measured.responseBytes,
            durationMilliseconds: max(0, ProcessInfo.processInfo.systemUptime - started) * 1_000,
            incompleteApplicationUUIDs: incomplete.sorted()
        )
    }
}

private struct CoolifyResourceDTO: Decodable, Sendable {
    let uuid: String
    let type: String

    var isApplication: Bool {
        type.localizedCaseInsensitiveContains("application")
    }
}

private struct CoolifyApplicationDeploymentHistoryDTO: Decodable, Sendable {
    let count: Int?
    let deployments: [CoolifyDeploymentDTO]
}

private struct CoolifyDeploymentDTO: Decodable, Sendable {
    let deploymentUUID: String
    let applicationID: String?
    let status: String
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case deploymentUUID = "deployment_uuid"
        case applicationID = "application_id"
        case createdAt = "created_at"
        case status
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        deploymentUUID = try values.decode(String.self, forKey: .deploymentUUID)
        applicationID = try values.decodeIfPresent(String.self, forKey: .applicationID)
        status = try values.decode(String.self, forKey: .status)
        if let raw = try values.decodeIfPresent(String.self, forKey: .createdAt) {
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let standard = ISO8601DateFormatter()
            createdAt = fractional.date(from: raw) ?? standard.date(from: raw)
        } else {
            createdAt = nil
        }
    }

    func observation(applicationUUID: String?) -> CoolifyDeploymentObservation {
        CoolifyDeploymentObservation(
            deploymentID: deploymentUUID,
            applicationUUID: applicationUUID,
            lifecycle: CoolifyDeploymentLifecycle.map(apiStatus: status),
            createdAt: createdAt
        )
    }
}

struct CoolifyConnectionRuntimeSummary: Equatable, Sendable {
    let health: ExternalConnectionHealth
    let lastSuccessfulSync: Date?
    let message: String
    let lastPollMilliseconds: Double?
    let pollCount: Int
    let requestCount: Int
    let historyCoverageIncompleteApplicationCount: Int
}

@MainActor
final class CoolifyConnectionMonitor {
    nonisolated static let applicationDiscoveryRefreshInterval: TimeInterval = 300
    nonisolated static let historicalReconciliationInterval: TimeInterval = 300
    nonisolated static let rateLimitFallbackDelay: TimeInterval = 60

    let configuration: ExternalConnectionConfiguration
    private let stateStore: CoolifyStateStore
    private let credentialStore: any ExternalCredentialStoring
    private let transport: any ExternalRequestTransport
    private let activePollingInterval: TimeInterval
    private let discoveryInterval: TimeInterval
    private let historyInterval: TimeInterval
    private let historyRequestSpacing: TimeInterval
    private var successFeedbackDurationSeconds: TimeInterval
    private var state: CoolifyPersistedConnectionState
    private var cachedApplicationUUIDs: [String]?
    private var activePollingTask: Task<Void, Never>?
    private var activePollingTaskID: UUID?
    private var applicationDiscoveryTask: Task<Void, Never>?
    private var applicationDiscoveryTaskID: UUID?
    private var historyReconciliationTask: Task<Void, Never>?
    private var historyReconciliationTaskID: UUID?
    private var terminalFeedbackExpiryTask: Task<Void, Never>?
    private var activeFailureCount = 0
    private var discoveryFailureCount = 0
    private var historyFailureCount = 0
    private var historyCoverageIncompleteApplicationCount = 0
    private var terminalLookupCursor = 0
    private var rateLimitUntil: Date?
    private(set) var snapshot: CoolifyRadarSnapshot
    private(set) var summary: CoolifyConnectionRuntimeSummary
    private(set) var pollCount = 0
    private(set) var requestCount = 0
    private var isEnabled = false
    var onStateChange: ((CoolifyRadarSnapshot, CoolifyConnectionRuntimeSummary) -> Void)?

    init(
        configuration: ExternalConnectionConfiguration,
        stateStore: CoolifyStateStore,
        credentialStore: any ExternalCredentialStoring,
        transport: any ExternalRequestTransport = URLSessionExternalRequestTransport(),
        activePollingInterval: TimeInterval? = nil,
        discoveryInterval: TimeInterval = CoolifyConnectionMonitor.applicationDiscoveryRefreshInterval,
        historyInterval: TimeInterval = CoolifyConnectionMonitor.historicalReconciliationInterval,
        historyRequestSpacing: TimeInterval = 0.1,
        successFeedbackDurationSeconds: TimeInterval = 5
    ) throws {
        self.configuration = configuration
        self.stateStore = stateStore
        self.credentialStore = credentialStore
        self.transport = transport
        self.activePollingInterval = max(0.1, activePollingInterval ?? TimeInterval(configuration.pollingIntervalSeconds))
        self.discoveryInterval = max(0.1, discoveryInterval)
        self.historyInterval = max(0.1, historyInterval)
        self.historyRequestSpacing = max(0, historyRequestSpacing)
        self.successFeedbackDurationSeconds = min(60, max(1, successFeedbackDurationSeconds))
        state = try stateStore.load(connectionID: configuration.id)
        let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
        snapshot = state.snapshot(health: health)
        summary = CoolifyConnectionRuntimeSummary(
            health: health,
            lastSuccessfulSync: state.lastSuccessfulSync,
            message: "Waiting for device connection",
            lastPollMilliseconds: nil,
            pollCount: 0,
            requestCount: 0,
            historyCoverageIncompleteApplicationCount: 0
        )
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled {
            startActivePollingLoop()
            startApplicationDiscoveryLoop()
            if cachedApplicationUUIDs != nil { startHistoryReconciliationLoop() }
        } else {
            activePollingTask?.cancel()
            applicationDiscoveryTask?.cancel()
            historyReconciliationTask?.cancel()
            let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
            publish(health: health, message: "Polling paused while the device is disconnected", lastPollMilliseconds: summary.lastPollMilliseconds)
        }
    }

    func setSuccessFeedbackDuration(_ durationSeconds: TimeInterval) {
        successFeedbackDurationSeconds = min(60, max(1, durationSeconds))
    }

    private func startActivePollingLoop() {
        guard isEnabled, activePollingTask == nil else { return }
        let taskID = UUID()
        activePollingTaskID = taskID
        activePollingTask = Task { @MainActor [weak self] in
            await self?.activePollingLoop(taskID: taskID)
            guard let self, self.activePollingTaskID == taskID else { return }
            self.activePollingTask = nil
            self.activePollingTaskID = nil
            if self.isEnabled { self.startActivePollingLoop() }
        }
    }

    private func startApplicationDiscoveryLoop() {
        guard isEnabled, applicationDiscoveryTask == nil else { return }
        let taskID = UUID()
        applicationDiscoveryTaskID = taskID
        applicationDiscoveryTask = Task { @MainActor [weak self] in
            await self?.applicationDiscoveryLoop(taskID: taskID)
            guard let self, self.applicationDiscoveryTaskID == taskID else { return }
            self.applicationDiscoveryTask = nil
            self.applicationDiscoveryTaskID = nil
            if self.isEnabled { self.startApplicationDiscoveryLoop() }
        }
    }

    private func startHistoryReconciliationLoop() {
        guard isEnabled, cachedApplicationUUIDs != nil, historyReconciliationTask == nil else { return }
        let taskID = UUID()
        historyReconciliationTaskID = taskID
        historyReconciliationTask = Task { @MainActor [weak self] in
            await self?.historyReconciliationLoop(taskID: taskID)
            guard let self, self.historyReconciliationTaskID == taskID else { return }
            self.historyReconciliationTask = nil
            self.historyReconciliationTaskID = nil
            if self.isEnabled && self.cachedApplicationUUIDs != nil { self.startHistoryReconciliationLoop() }
        }
    }

    func acknowledgeFailures() {
        guard snapshot.unacknowledgedFailureCount > 0 else { return }
        let previousState = state
        state.acknowledgeFailures()
        guard persistState() else {
            state = previousState
            publish(health: snapshot.health, message: "Failure acknowledgment could not be saved to disk", lastPollMilliseconds: summary.lastPollMilliseconds)
            return
        }
        publish(health: snapshot.health, message: summary.message, lastPollMilliseconds: summary.lastPollMilliseconds)
    }

    private func activePollingLoop(taskID: UUID) async {
        while ownsActiveTask(taskID) {
            let started = ProcessInfo.processInfo.systemUptime
            var delay = activePollingInterval
            do {
                try await waitForRateLimit()
                guard let token = try credentialStore.credential(for: configuration.id) else {
                    throw ExternalConnectionError.credentialUnavailable
                }
                let observation = try await CoolifyDeploymentAPIClient(
                    connection: configuration,
                    transport: transport,
                    historyRequestSpacing: historyRequestSpacing
                ).pollActiveDeployments(
                    token: token,
                    awaitingTerminalConfirmation: state.activeDeploymentsMissingFromNextSnapshot,
                    terminalLookupCursor: terminalLookupCursor
                )
                guard ownsActiveTask(taskID) else { return }
                terminalLookupCursor = observation.nextTerminalLookupCursor ?? 0
                state.apply(
                    observation.deployments,
                    successFeedbackDurationSeconds: successFeedbackDurationSeconds,
                    failureFeedbackDurationSeconds: 5
                )
                let statePersisted = persistState()
                activeFailureCount = 0
                pollCount += 1
                requestCount += observation.requestCount
                publish(
                    health: healthAfterSuccessfulPoll(statePersisted: statePersisted),
                    message: statusMessage(statePersisted: statePersisted),
                    lastPollMilliseconds: observation.durationMilliseconds
                )
                scheduleTerminalFeedbackExpiry()
            } catch is CancellationError {
                return
            } catch {
                activeFailureCount += 1
                delay = recordFailure(error, interval: activePollingInterval, failures: activeFailureCount)
                let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
                publish(health: health, message: safeMessage(for: error), lastPollMilliseconds: nil)
            }
            guard ownsActiveTask(taskID) else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let remaining = max(0.1, delay - elapsed)
            guard await sleep(for: remaining) else { return }
        }
    }

    private func applicationDiscoveryLoop(taskID: UUID) async {
        while ownsDiscoveryTask(taskID) {
            let started = ProcessInfo.processInfo.systemUptime
            var delay = discoveryInterval
            do {
                try await waitForRateLimit()
                guard let token = try credentialStore.credential(for: configuration.id) else {
                    throw ExternalConnectionError.credentialUnavailable
                }
                let observation = try await CoolifyDeploymentAPIClient(
                    connection: configuration,
                    transport: transport,
                    historyRequestSpacing: historyRequestSpacing
                )
                    .discoverApplications(token: token)
                guard ownsDiscoveryTask(taskID) else { return }
                var unique: [String] = []
                var seen = Set<String>()
                for id in observation.applicationUUIDs where !id.isEmpty && seen.insert(id).inserted {
                    unique.append(id)
                }
                let applicationSetChanged = cachedApplicationUUIDs != unique
                cachedApplicationUUIDs = unique
                discoveryFailureCount = 0
                requestCount += observation.requestCount
                if applicationSetChanged { historyReconciliationTask?.cancel() }
                if historyReconciliationTask == nil { startHistoryReconciliationLoop() }
            } catch is CancellationError {
                return
            } catch {
                discoveryFailureCount += 1
                delay = recordFailure(error, interval: discoveryInterval, failures: discoveryFailureCount)
                let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
                publish(health: health, message: safeMessage(for: error), lastPollMilliseconds: nil)
            }
            guard ownsDiscoveryTask(taskID) else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            guard await sleep(for: max(0.1, delay - elapsed)) else { return }
        }
    }

    private func historyReconciliationLoop(taskID: UUID) async {
        while ownsHistoryTask(taskID) {
            let started = ProcessInfo.processInfo.systemUptime
            var delay = historyInterval
            do {
                try await waitForRateLimit()
                guard let token = try credentialStore.credential(for: configuration.id) else {
                    throw ExternalConnectionError.credentialUnavailable
                }
                guard let applicationUUIDs = cachedApplicationUUIDs else { return }
                let observation = try await CoolifyDeploymentAPIClient(
                    connection: configuration,
                    transport: transport,
                    historyRequestSpacing: historyRequestSpacing
                )
                    .reconcileHistory(applicationUUIDs: applicationUUIDs, token: token)
                guard ownsHistoryTask(taskID) else { return }
                state.apply(
                    observation.deployments,
                    successFeedbackDurationSeconds: successFeedbackDurationSeconds,
                    failureFeedbackDurationSeconds: 5
                )
                let statePersisted = persistState()
                historyFailureCount = 0
                historyCoverageIncompleteApplicationCount = observation.incompleteApplicationUUIDs.count
                requestCount += observation.requestCount
                publish(
                    health: healthAfterSuccessfulPoll(statePersisted: statePersisted),
                    message: statusMessage(statePersisted: statePersisted),
                    lastPollMilliseconds: observation.durationMilliseconds
                )
                scheduleTerminalFeedbackExpiry()
            } catch is CancellationError {
                return
            } catch {
                historyFailureCount += 1
                delay = recordFailure(error, interval: historyInterval, failures: historyFailureCount)
                let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
                publish(health: health, message: safeMessage(for: error), lastPollMilliseconds: nil)
            }
            guard ownsHistoryTask(taskID) else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            guard await sleep(for: max(0.1, delay - elapsed)) else { return }
        }
    }

    private func ownsActiveTask(_ id: UUID) -> Bool {
        isEnabled && activePollingTaskID == id && !Task.isCancelled
    }

    private func ownsDiscoveryTask(_ id: UUID) -> Bool {
        isEnabled && applicationDiscoveryTaskID == id && !Task.isCancelled
    }

    private func ownsHistoryTask(_ id: UUID) -> Bool {
        isEnabled && historyReconciliationTaskID == id && !Task.isCancelled
    }

    private func waitForRateLimit() async throws {
        while let until = rateLimitUntil {
            let remaining = until.timeIntervalSinceNow
            if remaining <= 0 {
                rateLimitUntil = nil
                return
            }
            try await Task.sleep(nanoseconds: UInt64(min(remaining, 86_400) * 1_000_000_000))
            try Task.checkCancellation()
        }
    }

    private func recordFailure(_ error: Error, interval: TimeInterval, failures: Int) -> TimeInterval {
        var delay = ExternalPollingBackoff.delay(interval: interval, consecutiveFailures: failures)
        if let connectionError = error as? ExternalConnectionError,
           case .rateLimited(let retryAfter) = connectionError {
            let cooldown = min(86_400, max(1, retryAfter ?? Self.rateLimitFallbackDelay))
            let proposedUntil = Date().addingTimeInterval(cooldown)
            if rateLimitUntil.map({ $0 < proposedUntil }) ?? true { rateLimitUntil = proposedUntil }
            delay = max(delay, cooldown)
        }
        return delay
    }

    private func safeMessage(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? ExternalConnectionError.transportUnavailable.localizedDescription
    }

    private func healthAfterSuccessfulPoll(statePersisted: Bool) -> ExternalConnectionHealth {
        guard statePersisted,
              activeFailureCount == 0,
              discoveryFailureCount == 0,
              historyFailureCount == 0,
              historyCoverageIncompleteApplicationCount == 0 else { return .stale }
        return .fresh
    }

    private func statusMessage(statePersisted: Bool) -> String {
        guard statePersisted else { return "State could not be saved to disk" }
        guard historyCoverageIncompleteApplicationCount > 0 else { return "Connected · read-only deployment status" }
        return "History reconciliation incomplete · \(historyCoverageIncompleteApplicationCount) application(s)"
    }

    private func sleep(for delay: TimeInterval) async -> Bool {
        do {
            try await Task.sleep(nanoseconds: UInt64(max(0.1, delay) * 1_000_000_000))
            return true
        } catch {
            return false
        }
    }

    private func scheduleTerminalFeedbackExpiry() {
        terminalFeedbackExpiryTask?.cancel()
        let now = Date()
        let expiresAt = ([state.recentSuccessUntil].compactMap { $0 }
            + state.deployments.values.compactMap(\.terminalFeedbackUntil))
            .filter { $0 > now }
            .min()
        guard let expiresAt else { return }
        terminalFeedbackExpiryTask = Task { @MainActor [weak self] in
            let delay = max(0, expiresAt.timeIntervalSinceNow)
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.publish(health: self.snapshot.health, message: self.summary.message, lastPollMilliseconds: self.summary.lastPollMilliseconds)
            self.scheduleTerminalFeedbackExpiry()
        }
    }

    private func persistState() -> Bool {
        do {
            try stateStore.save(state, connectionID: configuration.id)
            return true
        } catch {
            return false
        }
    }

    nonisolated static func shouldRefreshApplicationDiscovery(lastRefresh: Date?, now: Date) -> Bool {
        guard let lastRefresh else { return true }
        return now.timeIntervalSince(lastRefresh) >= applicationDiscoveryRefreshInterval
    }

    private func publish(health: ExternalConnectionHealth, message: String, lastPollMilliseconds: Double?) {
        snapshot = state.snapshot(health: health)
        summary = CoolifyConnectionRuntimeSummary(
            health: health,
            lastSuccessfulSync: state.lastSuccessfulSync,
            message: message,
            lastPollMilliseconds: lastPollMilliseconds,
            pollCount: pollCount,
            requestCount: requestCount,
            historyCoverageIncompleteApplicationCount: historyCoverageIncompleteApplicationCount
        )
        onStateChange?(snapshot, summary)
    }
}

enum CoolifyDeploymentRadarRenderer {
    private static let side: CGFloat = 64

    static func makeBitmap(snapshot: CoolifyRadarSnapshot, now: Date = Date()) -> NSBitmapImageRep? {
        let visual = snapshot.visualState(now: now)
        guard visual != .idle,
              let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(side),
                pixelsHigh: Int(side),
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

        switch visual {
        case .idle:
            break
        case .deploying(let count):
            drawCentered(countLabel(count), size: countFontSize(count), weight: .bold, color: NSColor(calibratedRed: 0.28, green: 0.62, blue: 1, alpha: 1), baseline: 21, in: context)
            drawCentered("deploying", size: 6.5, weight: .semibold, color: .white, baseline: 9, in: context)
        case .success:
            drawCheckmark(in: context)
            drawCentered("deployed", size: 6.5, weight: .semibold, color: .white, baseline: 9, in: context)
        case .failed(let count):
            drawCentered(countLabel(count), size: countFontSize(count), weight: .bold, color: NSColor(calibratedRed: 1, green: 0.25, blue: 0.28, alpha: 1), baseline: 21, in: context)
            drawCentered("failed", size: 6.5, weight: .semibold, color: .white, baseline: 9, in: context)
        case .unavailable:
            drawCentered("—", size: 25, weight: .medium, color: NSColor(calibratedWhite: 0.65, alpha: 1), baseline: 23, in: context)
            drawCentered("UNAVAILABLE", size: 5.5, weight: .semibold, color: NSColor(calibratedWhite: 0.72, alpha: 1), baseline: 10, in: context)
        case .stale:
            drawCentered("!", size: 25, weight: .bold, color: NSColor(calibratedRed: 0.96, green: 0.65, blue: 0.20, alpha: 1), baseline: 23, in: context)
            drawCentered("STALE", size: 6, weight: .semibold, color: NSColor(calibratedRed: 0.96, green: 0.65, blue: 0.20, alpha: 1), baseline: 10, in: context)
        case .unknown:
            drawCentered("?", size: 25, weight: .bold, color: NSColor(calibratedWhite: 0.76, alpha: 1), baseline: 23, in: context)
            drawCentered("UNKNOWN", size: 5.8, weight: .semibold, color: NSColor(calibratedWhite: 0.72, alpha: 1), baseline: 10, in: context)
        }
        if snapshot.health == .stale, visual != .stale {
            drawCentered("STALE", size: 4.7, weight: .bold, color: NSColor(calibratedRed: 0.96, green: 0.65, blue: 0.20, alpha: 1), baseline: 56, in: context)
        } else if snapshot.health == .unavailable, visual != .unavailable {
            drawCentered("OFFLINE", size: 4.7, weight: .bold, color: NSColor(calibratedWhite: 0.65, alpha: 1), baseline: 56, in: context)
        }
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private static func countLabel(_ count: Int) -> String { count > 99 ? "99+" : String(max(0, count)) }

    private static func countFontSize(_ count: Int) -> CGFloat {
        if count > 99 { return 23 }
        if count > 9 { return 28 }
        return 34
    }

    private static func drawCheckmark(in context: CGContext) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 16, y: 34))
        path.addLine(to: CGPoint(x: 27, y: 23))
        path.addLine(to: CGPoint(x: 49, y: 45))
        context.addPath(path)
        context.setStrokeColor(NSColor(calibratedRed: 0.27, green: 0.86, blue: 0.48, alpha: 1).cgColor)
        context.setLineWidth(5)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
    }

    private static func drawCentered(
        _ text: String,
        size: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        baseline: CGFloat,
        in context: CGContext
    ) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .kern: size <= 7 ? 0.15 : 0,
        ]
        let rendered = NSAttributedString(string: text, attributes: attributes)
        let width = rendered.size().width
        rendered.draw(at: CGPoint(x: (side - width) / 2, y: baseline))
    }
}
