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
    let unknownDeploymentCount: Int
    let recentSuccessUntil: Date?
    let lastSuccessfulSync: Date?
    let health: ExternalConnectionHealth

    var blocksNonessentialOverlays: Bool { unacknowledgedFailureCount > 0 }

    func visualState(now: Date = Date()) -> CoolifyRadarVisualState {
        if unacknowledgedFailureCount > 0 { return .failed(unacknowledgedFailureCount) }
        if activeDeploymentCount > 0 { return .deploying(activeDeploymentCount) }
        if let recentSuccessUntil, recentSuccessUntil > now { return .success }
        if health == .unavailable { return .unavailable }
        if health == .stale { return .stale }
        if unknownDeploymentCount > 0 { return .unknown }
        return .idle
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
}

struct CoolifyTrackedDeployment: Codable, Equatable, Sendable {
    var id: String
    var applicationUUID: String?
    var lifecycle: CoolifyDeploymentLifecycle
    var failureAcknowledged: Bool
    var createdAt: Date?
    var lastObservedAt: Date
}

struct CoolifyPersistedConnectionState: Codable, Equatable, Sendable {
    var baselineEstablished = false
    var baselineAt: Date?
    var deployments: [String: CoolifyTrackedDeployment] = [:]
    var recentSuccessUntil: Date?
    var lastSuccessfulSync: Date?

    func snapshot(health: ExternalConnectionHealth) -> CoolifyRadarSnapshot {
        CoolifyRadarSnapshot(
            activeDeploymentCount: deployments.values.filter { $0.lifecycle.isActive }.count,
            unacknowledgedFailureCount: deployments.values.filter {
                $0.lifecycle == .failed && !$0.failureAcknowledged
            }.count,
            unknownDeploymentCount: deployments.values.filter { $0.lifecycle == .unknown }.count,
            recentSuccessUntil: recentSuccessUntil,
            lastSuccessfulSync: lastSuccessfulSync,
            health: health
        )
    }

    mutating func apply(_ observations: [CoolifyDeploymentObservation], at date: Date = Date()) {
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
                    lastObservedAt: date
                )
            }
            baselineEstablished = true
            baselineAt = date
            recentSuccessUntil = nil
            lastSuccessfulSync = date
            pruneTerminalHistory()
            return
        }

        for observation in unique.values {
            if let previous = deployments[observation.deploymentID] {
                guard previous.lifecycle.isActive || previous.lifecycle == .unknown else { continue }
                guard previous.lifecycle != observation.lifecycle else {
                    deployments[observation.deploymentID]?.applicationUUID = observation.applicationUUID ?? previous.applicationUUID
                    deployments[observation.deploymentID]?.lastObservedAt = date
                    continue
                }
                let transitionedFromActive = previous.lifecycle.isActive
                let hasPostBaselineCreation = observation.createdAt.map { $0 > (baselineAt ?? date) }
                    ?? (previous.lastObservedAt > (baselineAt ?? date))
                let isNotificationWorthy = transitionedFromActive || hasPostBaselineCreation
                deployments[observation.deploymentID] = CoolifyTrackedDeployment(
                    id: observation.deploymentID,
                    applicationUUID: observation.applicationUUID ?? previous.applicationUUID,
                    lifecycle: observation.lifecycle,
                    failureAcknowledged: observation.lifecycle == .failed && !isNotificationWorthy,
                    createdAt: observation.createdAt ?? previous.createdAt,
                    lastObservedAt: date
                )
                if observation.lifecycle == .succeeded && isNotificationWorthy {
                    recentSuccessUntil = date.addingTimeInterval(5)
                }
            } else {
                let predatesBaseline = observation.createdAt.map { $0 <= (baselineAt ?? date) } ?? true
                deployments[observation.deploymentID] = CoolifyTrackedDeployment(
                    id: observation.deploymentID,
                    applicationUUID: observation.applicationUUID,
                    lifecycle: observation.lifecycle,
                    failureAcknowledged: observation.lifecycle == .failed && predatesBaseline,
                    createdAt: observation.createdAt,
                    lastObservedAt: date
                )
                if observation.lifecycle == .succeeded && !predatesBaseline {
                    recentSuccessUntil = date.addingTimeInterval(5)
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
        deployments.values.filter { $0.lifecycle.isActive }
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
    let applicationUUIDs: [String]
    let didRefreshApplicationDiscovery: Bool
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
    static let maximumConcurrentApplicationHistoryRequests = 4

    let connection: ExternalConnectionConfiguration
    let transport: any ExternalRequestTransport

    init(
        connection: ExternalConnectionConfiguration,
        transport: any ExternalRequestTransport = URLSessionExternalRequestTransport()
    ) {
        self.connection = connection
        self.transport = transport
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

    func collect(
        token: String,
        knownActiveDeployments: [CoolifyTrackedDeployment],
        cachedApplicationUUIDs: [String]? = nil
    ) async throws -> CoolifyAPIObservation {
        let metrics = CoolifyAPIRequestMetrics()
        if let cachedApplicationUUIDs {
            do {
                return try await collect(
                    token: token,
                    knownActiveDeployments: knownActiveDeployments,
                    applicationUUIDs: cachedApplicationUUIDs,
                    didRefreshApplicationDiscovery: false,
                    metrics: metrics
                )
            } catch ExternalConnectionError.httpStatus(404) {
                // A cached application may have been removed or access may have
                // changed. Refresh discovery and retry this poll once so one
                // stale UUID cannot keep the whole connection unavailable.
                return try await collect(
                    token: token,
                    knownActiveDeployments: knownActiveDeployments,
                    applicationUUIDs: nil,
                    didRefreshApplicationDiscovery: true,
                    metrics: metrics
                )
            }
        }
        return try await collect(
            token: token,
            knownActiveDeployments: knownActiveDeployments,
            applicationUUIDs: nil,
            didRefreshApplicationDiscovery: true,
            metrics: metrics
        )
    }

    private func collect(
        token: String,
        knownActiveDeployments: [CoolifyTrackedDeployment],
        applicationUUIDs cachedApplicationUUIDs: [String]?,
        didRefreshApplicationDiscovery: Bool,
        metrics: CoolifyAPIRequestMetrics
    ) async throws -> CoolifyAPIObservation {
        let started = ProcessInfo.processInfo.systemUptime
        let http = AuthenticatedExternalRequestClient(connection: connection, transport: transport)
        let applicationUUIDs: [String]
        if let cachedApplicationUUIDs {
            applicationUUIDs = cachedApplicationUUIDs
        } else {
            metrics.requestStarted()
            let resourcesData = try await http.get(path: ["resources"], token: token)
            metrics.responseReceived(byteCount: resourcesData.count)
            let resources = try JSONDecoder().decode(
                [CoolifyResourceDTO].self,
                from: resourcesData
            ).filter(\.isApplication)
            applicationUUIDs = resources.map(\.uuid)
        }
        metrics.requestStarted()
        let activeData = try await http.get(path: ["deployments"], token: token)
        metrics.responseReceived(byteCount: activeData.count)
        let activeDTOs = try JSONDecoder().decode(
            [CoolifyDeploymentDTO].self,
            from: activeData
        )
        let history = try await fetchRecentApplicationHistory(
            applicationUUIDs: applicationUUIDs,
            http: http,
            token: token,
            metrics: metrics
        )

        var byID: [String: CoolifyDeploymentObservation] = [:]
        for applicationUUID in applicationUUIDs {
            for deployment in history[applicationUUID] ?? [] {
                byID[deployment.deploymentUUID] = deployment.observation(applicationUUID: applicationUUID)
            }
        }
        for deployment in activeDTOs {
            byID[deployment.deploymentUUID] = deployment.observation(
                applicationUUID: byID[deployment.deploymentUUID]?.applicationUUID
            )
        }

        let activeIDs = Set(activeDTOs.map(\.deploymentUUID))
        let observedIDs = Set(byID.keys)
        let noLongerListed = knownActiveDeployments.filter { !activeIDs.contains($0.id) && !observedIDs.contains($0.id) }
        for deployment in noLongerListed {
            metrics.requestStarted()
            do {
                let data = try await http.get(path: ["deployments", deployment.id], token: token)
                metrics.responseReceived(byteCount: data.count)
                let details = try JSONDecoder().decode(
                    CoolifyDeploymentDTO.self,
                    from: data
                )
                byID[deployment.id] = details.observation(applicationUUID: deployment.applicationUUID)
            } catch ExternalConnectionError.httpStatus(404) {
                byID[deployment.id] = CoolifyDeploymentObservation(
                    deploymentID: deployment.id,
                    applicationUUID: deployment.applicationUUID,
                    lifecycle: .unknown,
                    createdAt: nil
                )
            }
        }

        let measured = metrics.snapshot
        return CoolifyAPIObservation(
            deployments: Array(byID.values),
            applicationUUIDs: applicationUUIDs,
            didRefreshApplicationDiscovery: didRefreshApplicationDiscovery,
            requestCount: measured.requests,
            responseBytes: measured.responseBytes,
            durationMilliseconds: max(0, ProcessInfo.processInfo.systemUptime - started) * 1_000
        )
    }

    private func fetchRecentApplicationHistory(
        applicationUUIDs: [String],
        http: AuthenticatedExternalRequestClient,
        token: String,
        metrics: CoolifyAPIRequestMetrics
    ) async throws -> [String: [CoolifyDeploymentDTO]] {
        var result: [String: [CoolifyDeploymentDTO]] = [:]
        let limit = Self.maximumConcurrentApplicationHistoryRequests
        for offset in stride(from: 0, to: applicationUUIDs.count, by: limit) {
            try Task.checkCancellation()
            let batch = Array(applicationUUIDs[offset..<min(applicationUUIDs.count, offset + limit)])
            let batchResults = try await withThrowingTaskGroup(of: (String, [CoolifyDeploymentDTO]).self) { group in
                for applicationUUID in batch {
                    group.addTask {
                        try Task.checkCancellation()
                        metrics.requestStarted()
                        let data = try await http.get(
                            path: ["deployments", "applications", applicationUUID],
                            query: [
                                URLQueryItem(name: "skip", value: "0"),
                                URLQueryItem(name: "take", value: String(Self.recentHistoryTake)),
                            ],
                            token: token
                        )
                        metrics.responseReceived(byteCount: data.count)
                        let page = try JSONDecoder().decode(CoolifyApplicationDeploymentHistoryDTO.self, from: data)
                        return (applicationUUID, page.deployments)
                    }
                }
                var values: [(String, [CoolifyDeploymentDTO])] = []
                for try await value in group { values.append(value) }
                return values
            }
            for (id, deployments) in batchResults {
                result[id] = deployments
            }
        }
        return result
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
}

@MainActor
final class CoolifyConnectionMonitor {
    nonisolated static let applicationDiscoveryRefreshInterval: TimeInterval = 60

    let configuration: ExternalConnectionConfiguration
    private let stateStore: CoolifyStateStore
    private let credentialStore: any ExternalCredentialStoring
    private let transport: any ExternalRequestTransport
    private var state: CoolifyPersistedConnectionState
    private var cachedApplicationUUIDs: [String]?
    private var applicationDiscoveryRefreshedAt: Date?
    private var pollingTask: Task<Void, Never>?
    private var pollingTaskID: UUID?
    private var successExpiryTask: Task<Void, Never>?
    private var failureCount = 0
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
        transport: any ExternalRequestTransport = URLSessionExternalRequestTransport()
    ) throws {
        self.configuration = configuration
        self.stateStore = stateStore
        self.credentialStore = credentialStore
        self.transport = transport
        state = try stateStore.load(connectionID: configuration.id)
        let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
        snapshot = state.snapshot(health: health)
        summary = CoolifyConnectionRuntimeSummary(
            health: health,
            lastSuccessfulSync: state.lastSuccessfulSync,
            message: "Waiting for device connection",
            lastPollMilliseconds: nil,
            pollCount: 0,
            requestCount: 0
        )
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled {
            if pollingTask == nil { startPollingLoop() }
        } else {
            pollingTask?.cancel()
            let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
            publish(health: health, message: "Polling paused while the device is disconnected", lastPollMilliseconds: summary.lastPollMilliseconds)
        }
    }

    private func startPollingLoop() {
        guard isEnabled, pollingTask == nil else { return }
        let taskID = UUID()
        pollingTaskID = taskID
        pollingTask = Task { @MainActor [weak self] in
            await self?.pollLoop()
            guard let self, self.pollingTaskID == taskID else { return }
            self.pollingTask = nil
            self.pollingTaskID = nil
            if self.isEnabled { self.startPollingLoop() }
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

    private func pollLoop() async {
        while isEnabled && !Task.isCancelled {
            let started = ProcessInfo.processInfo.systemUptime
            var delay = TimeInterval(configuration.pollingIntervalSeconds)
            do {
                guard let token = try credentialStore.credential(for: configuration.id) else {
                    throw ExternalConnectionError.credentialUnavailable
                }
                let shouldRefreshApplicationDiscovery = Self.shouldRefreshApplicationDiscovery(
                    lastRefresh: applicationDiscoveryRefreshedAt,
                    now: Date()
                )
                let observation = try await CoolifyDeploymentAPIClient(connection: configuration, transport: transport).collect(
                    token: token,
                    knownActiveDeployments: state.activeDeploymentsMissingFromNextSnapshot,
                    cachedApplicationUUIDs: shouldRefreshApplicationDiscovery ? nil : cachedApplicationUUIDs
                )
                guard isEnabled && !Task.isCancelled else { return }
                if observation.didRefreshApplicationDiscovery {
                    cachedApplicationUUIDs = observation.applicationUUIDs
                    applicationDiscoveryRefreshedAt = Date()
                }
                state.apply(observation.deployments)
                let statePersisted = persistState()
                failureCount = 0
                pollCount += 1
                requestCount += observation.requestCount
                publish(
                    health: statePersisted ? .fresh : .stale,
                    message: statePersisted ? "Connected · read-only deployment status" : "State could not be saved to disk",
                    lastPollMilliseconds: observation.durationMilliseconds
                )
                scheduleSuccessExpiry()
            } catch is CancellationError {
                return
            } catch let error as ExternalConnectionError {
                failureCount += 1
                delay = ExternalPollingBackoff.delay(
                    interval: TimeInterval(configuration.pollingIntervalSeconds),
                    consecutiveFailures: failureCount
                )
                let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
                publish(health: health, message: error.localizedDescription, lastPollMilliseconds: nil)
            } catch {
                failureCount += 1
                delay = ExternalPollingBackoff.delay(
                    interval: TimeInterval(configuration.pollingIntervalSeconds),
                    consecutiveFailures: failureCount
                )
                let health: ExternalConnectionHealth = state.lastSuccessfulSync == nil ? .unavailable : .stale
                publish(health: health, message: ExternalConnectionError.transportUnavailable.localizedDescription, lastPollMilliseconds: nil)
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let remaining = max(0.1, delay - elapsed)
            do {
                try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            } catch {
                return
            }
        }
    }

    private func scheduleSuccessExpiry() {
        successExpiryTask?.cancel()
        guard let expiresAt = state.recentSuccessUntil, expiresAt > Date() else { return }
        successExpiryTask = Task { @MainActor [weak self] in
            let delay = max(0, expiresAt.timeIntervalSinceNow)
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch { return }
            guard let self, self.state.recentSuccessUntil == expiresAt else { return }
            self.publish(health: self.snapshot.health, message: self.summary.message, lastPollMilliseconds: self.summary.lastPollMilliseconds)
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
            requestCount: requestCount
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
