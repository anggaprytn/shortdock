import AppKit
import CoreFoundation
import Darwin
import Foundation

enum LiveTileStatus: String, Codable, CaseIterable, Sendable {
    case normal
    case warning
    case critical
    case error
}

struct LiveTilePayload: Equatable, Sendable {
    let version: Int
    let value: String
    let label: String?
    let status: LiveTileStatus?
    let systemStats: SystemStatsMetrics?
    let network: NetworkLiveMetrics?
    let spotify: SpotifyNowPlayingSnapshot?
    let coolify: CoolifyRadarSnapshot?

    init(
        version: Int = 1,
        value: String,
        label: String? = nil,
        status: LiveTileStatus? = nil,
        systemStats: SystemStatsMetrics? = nil,
        network: NetworkLiveMetrics? = nil,
        spotify: SpotifyNowPlayingSnapshot? = nil,
        coolify: CoolifyRadarSnapshot? = nil
    ) {
        self.version = version
        self.value = value
        self.label = label
        self.status = status
        self.systemStats = systemStats
        self.network = network
        self.spotify = spotify
        self.coolify = coolify
    }
}

enum LiveTileFreshness: Equatable {
    case fresh
    case stale
    case unavailable
}

enum LiveTileConnectionTestState: Equatable {
    case idle
    case running
    case succeeded(LiveTilePayload)
    case failed(String)
}

struct LiveTileState: Equatable {
    private(set) var payload: LiveTilePayload?
    private(set) var freshness: LiveTileFreshness
    private(set) var updatedAt: Date?

    static let unavailable = LiveTileState(payload: nil, freshness: .unavailable, updatedAt: nil)

    private init(payload: LiveTilePayload?, freshness: LiveTileFreshness, updatedAt: Date?) {
        self.payload = payload
        self.freshness = freshness
        self.updatedAt = updatedAt
    }

    mutating func accept(_ payload: LiveTilePayload, at date: Date = Date()) {
        self.payload = payload
        freshness = .fresh
        updatedAt = date
    }

    mutating func markCollectionFailed() {
        freshness = payload == nil ? .unavailable : .stale
    }

    mutating func markStaleIfOlder(than age: TimeInterval, now: Date = Date()) {
        guard payload != nil, let updatedAt, now.timeIntervalSince(updatedAt) > age else { return }
        freshness = .stale
    }
}

final class LiveTileCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false

    func cancel() {
        lock.lock()
        requested = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }
}

protocol LiveTileDataSource: Sendable {
    var executionKey: String { get }
    func collect(cancellation: LiveTileCancellationToken) throws -> LiveTilePayload
}

protocol LiveTileRenderer {
    func render(_ state: LiveTileState) -> NSBitmapImageRep?
}

enum LiveTileSourceKey: Hashable {
    case tokensToday
    case systemStats
    case network(NetworkLiveTileConfiguration)
    case custom(CustomLiveTileConfiguration)
    case spotifyNowPlaying
    case coolify(String)
    case analogClock
    case calendarDial

    var interval: TimeInterval {
        switch self {
        case .tokensToday: return 60
        case .systemStats: return SystemStatsSampler.cpuAndRAMRefreshInterval
        case .network: return NetworkLiveTileSampler.throughputRefreshInterval
        case .custom(let configuration): return TimeInterval(configuration.refreshIntervalSeconds)
        case .spotifyNowPlaying: return SpotifyNowPlayingProvider.refreshInterval
        case .coolify: return TimeInterval(ExternalConnectionConfiguration.defaultPollingIntervalSeconds)
        case .analogClock: return 60
        case .calendarDial: return 86_400
        }
    }

    var dataSource: (any LiveTileDataSource)? {
        switch self {
        case .tokensToday: return TokscaleLiveTileDataSource()
        case .systemStats: return SystemStatsLiveTileDataSource()
        case .network(let configuration): return NetworkLiveTileDataSource(configuration: configuration)
        case .custom(let configuration): return CustomLiveTileDataSource(configuration: configuration)
        case .spotifyNowPlaying: return SpotifyNowPlayingDataSource()
        case .coolify: return nil
        case .analogClock: return nil
        case .calendarDial: return nil
        }
    }

    var isExternallyPolled: Bool {
        if case .coolify = self { return true }
        return false
    }
}

/// Shared scheduler for provider-backed tiles. One source refreshes at a time,
/// page changes cancel obsolete work, and no more than two local commands run
/// concurrently across all tile providers.
@MainActor
final class LiveTileMonitor {
    private let source: any LiveTileDataSource
    private let interval: TimeInterval
    private var refreshLoop: Task<Void, Never>?
    private var isRefreshing = false
    private var cancellationToken: LiveTileCancellationToken?
    private var generation: UInt64 = 0
    private var immediateRefreshCompletions: [(LiveTilePayload?) -> Void] = []

    private(set) var state = LiveTileState.unavailable
    private(set) var isEnabled = false
    var onStateChange: ((LiveTileState) -> Void)?

    init(source: any LiveTileDataSource, interval: TimeInterval, initialState: LiveTileState = .unavailable) {
        self.source = source
        self.interval = min(3_600, max(1, interval))
        state = initialState
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        generation &+= 1
        refreshLoop?.cancel()
        refreshLoop = nil
        if !enabled {
            cancellationToken?.cancel()
            let completions = immediateRefreshCompletions
            immediateRefreshCompletions.removeAll()
            completions.forEach { $0(nil) }
            return
        }

        let previousState = state
        state.markStaleIfOlder(than: interval * 2)
        if state != previousState { onStateChange?(state) }

        let activeGeneration = generation
        startRefreshLoop(generation: activeGeneration)
    }

    func requestImmediateRefresh(completion: ((LiveTilePayload?) -> Void)? = nil) {
        guard isEnabled else {
            completion?(nil)
            return
        }
        if let completion { immediateRefreshCompletions = [completion] }
        generation &+= 1
        cancellationToken?.cancel()
        refreshLoop?.cancel()
        let activeGeneration = generation
        startRefreshLoop(generation: activeGeneration)
    }

    func cancelPendingImmediateRefreshCompletions() {
        immediateRefreshCompletions.removeAll()
    }

    private func startRefreshLoop(generation activeGeneration: UInt64) {
        refreshLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isEnabled, self.generation == activeGeneration else { return }
                let startedAt = ProcessInfo.processInfo.systemUptime
                let didRun = await self.refresh(generation: activeGeneration)
                let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
                let delay = didRun
                    ? (elapsed < self.interval ? self.interval - elapsed : min(5, self.interval))
                    : 0.25
                do {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                } catch {
                    return
                }
            }
        }
    }

    private func refresh(generation requestedGeneration: UInt64) async -> Bool {
        guard isEnabled, generation == requestedGeneration, !isRefreshing else { return false }
        isRefreshing = true
        let token = LiveTileCancellationToken()
        cancellationToken = token
        let source = self.source
        let result = await Task.detached(priority: .utility) { () -> Result<LiveTilePayload, Error> in
            do {
                return .success(try LiveTileExecutionGate.run(
                    key: source.executionKey,
                    cancellation: token
                ) {
                    try source.collect(cancellation: token)
                })
            } catch {
                return .failure(error)
            }
        }.value
        if cancellationToken === token { cancellationToken = nil }
        isRefreshing = false

        guard isEnabled, generation == requestedGeneration else { return true }
        let previousState = state
        var refreshedPayload: LiveTilePayload?
        switch result {
        case .success(let payload):
            state.accept(payload)
            refreshedPayload = payload
        case .failure(let error as LiveTileExecutionError) where error == .alreadyRunning:
            return false
        case .failure:
            state.markCollectionFailed()
        }
        if state != previousState { onStateChange?(state) }
        let completions = immediateRefreshCompletions
        immediateRefreshCompletions.removeAll()
        completions.forEach { $0(refreshedPayload) }
        return true
    }
}

struct TokscaleLiveTileDataSource: LiveTileDataSource {
    static let refreshArguments = ["monthly", "--json", "--today", "--no-spinner", "--offline"]
    static let supportedClients = [
        "opencode", "claude", "codex", "copilot", "gemini", "cursor", "amp", "codebuff",
        "droid", "openclaw", "hermes", "pi", "prime-agent", "kimchi", "kimi", "qwen",
        "roocode", "kilocode", "kilo", "mux", "crush", "goose", "antigravity", "antigravity-cli",
        "antigravity-extension", "zed", "kiro", "trae", "warp", "cline", "gjc", "grok", "jcode",
        "micode", "micode-desktop", "commandcode", "junie", "zcode", "opencodereview", "codebuddy",
        "augment", "synthetic", "cherrystudio", "lmstudio", "unsloth", "hindsight", "muse", "aside",
        "vibe", "proma", "bb", "qoder", "capy", "devin-cloud", "factory-cloud", "raven",
    ]

    private let executableURL: URL?
    private let timeout: TimeInterval

    var executionKey: String { "tokscale" }

    init(executableURL: URL? = nil, timeout: TimeInterval = 20) {
        self.executableURL = executableURL
        self.timeout = min(20, max(1, timeout))
    }

    /// Retained for the specialized Tokscale parser checks and provider callers.
    func collect() throws -> Int64 {
        try collectTokenCount(cancellation: LiveTileCancellationToken())
    }

    func collect(cancellation: LiveTileCancellationToken) throws -> LiveTilePayload {
        let total = try collectTokenCount(cancellation: cancellation)
        return LiveTilePayload(value: TokensTodayArtworkRenderer.format(total), label: "tokens today")
    }

    private func collectTokenCount(cancellation: LiveTileCancellationToken) throws -> Int64 {
        guard let executableURL = executableURL ?? TokscaleExecutableResolver.resolve() else {
            throw TokscaleCollectionError.executableNotFound
        }
        let arguments = Self.refreshArguments + ["--client", Self.supportedClients.joined(separator: ",")]
        do {
            let result = try BoundedSubprocessRunner.run(
                executableURL: executableURL,
                arguments: arguments,
                timeout: timeout,
                maximumOutputBytes: 262_144,
                cancellation: cancellation,
                workingDirectoryURL: FileManager.default.temporaryDirectory,
                environmentOverrides: ["TOKSCALE_NATIVE_TIMEOUT_MS": "15000"]
            )
            guard result.status == 0 else {
                throw TokscaleCollectionError.commandFailed(
                    result.status,
                    String(data: result.stderr.prefix(2_048), encoding: .utf8) ?? ""
                )
            }
            return try Self.tokenCount(in: result.stdout)
        } catch let error as TokscaleCollectionError {
            throw error
        } catch LiveTileExecutionError.timedOut {
            throw TokscaleCollectionError.timedOut
        } catch LiveTileExecutionError.outputTooLarge {
            throw TokscaleCollectionError.outputTooLarge
        } catch LiveTileExecutionError.cancelled {
            throw TokscaleCollectionError.cancelled
        } catch {
            throw TokscaleCollectionError.launchFailed
        }
    }

    static func tokenCount(in json: Data) throws -> Int64 {
        guard let object = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              let entries = object["entries"] as? [[String: Any]] else {
            throw TokscaleCollectionError.invalidOutput
        }

        let bucketNames = ["input", "output", "cacheRead", "cacheWrite", "reasoning"]
        var total: Int64 = 0
        for entry in entries {
            for bucketName in bucketNames {
                guard let number = entry[bucketName] as? NSNumber else { continue }
                let bucket = number.int64Value
                guard bucket >= 0 else { throw TokscaleCollectionError.invalidOutput }
                let (sum, overflow) = total.addingReportingOverflow(bucket)
                guard !overflow else { throw TokscaleCollectionError.invalidOutput }
                total = sum
            }
        }
        return total
    }
}

enum TokscaleCollectionError: Error, Equatable {
    case executableNotFound
    case timedOut
    case outputTooLarge
    case commandFailed(Int32, String)
    case invalidOutput
    case cancelled
    case launchFailed
}

enum TokscaleExecutableResolver {
    static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let fileManager = FileManager.default
        var paths: [String] = []
        if let override = environment["SHORTDOCK_TOKSCALE_PATH"], !override.isEmpty {
            paths.append(override)
        }
        if let path = environment["PATH"] {
            paths.append(contentsOf: path.split(separator: ":").map(String.init).map { "\($0)/tokscale" })
        }
        paths.append(contentsOf: [
            "/opt/homebrew/bin/tokscale",
            "/usr/local/bin/tokscale",
            homeDirectory.appendingPathComponent(".bun/bin/tokscale").path,
            homeDirectory.appendingPathComponent(".local/bin/tokscale").path,
        ])

        for path in paths where fileManager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        return latestBunCachedExecutable(homeDirectory: homeDirectory, fileManager: fileManager)
    }

    private static func latestBunCachedExecutable(homeDirectory: URL, fileManager: FileManager) -> URL? {
        let cacheRoot = homeDirectory
            .appendingPathComponent(".bun/install/cache/@tokscale", isDirectory: true)
        guard let children = try? fileManager.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let candidates = children
            .filter { $0.lastPathComponent.hasPrefix("cli-darwin-arm64@") }
            .map { $0.appendingPathComponent("bin/tokscale") }
            .filter { fileManager.isExecutableFile(atPath: $0.path) }
        return candidates.max { left, right in
            left.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                .localizedStandardCompare(right.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent) == .orderedAscending
        }
    }
}

struct CustomLiveTileDataSource: LiveTileDataSource {
    static let timeoutSeconds: TimeInterval = 8
    static let maximumOutputBytes = 4_096

    let configuration: CustomLiveTileConfiguration
    private let timeout: TimeInterval

    init(configuration: CustomLiveTileConfiguration, timeout: TimeInterval = Self.timeoutSeconds) {
        self.configuration = configuration
        self.timeout = min(Self.timeoutSeconds, max(0.1, timeout))
    }

    var executionKey: String { "custom:\(configuration.command)" }

    func collect(cancellation: LiveTileCancellationToken) throws -> LiveTilePayload {
        let command = configuration.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { throw LiveTileExecutionError.emptyCommand }
        guard command.count <= CustomLiveTileConfiguration.maximumCommandCharacters else {
            throw LiveTileExecutionError.commandTooLong
        }
        let result = try BoundedSubprocessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-lc", command],
            timeout: timeout,
            maximumOutputBytes: Self.maximumOutputBytes,
            cancellation: cancellation
        )
        guard result.status == 0 else {
            let details = String(data: result.stderr.prefix(512), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw LiveTileExecutionError.commandFailed(result.status, details)
        }
        return try Self.validate(result.stdout)
    }

    func collect() throws -> LiveTilePayload {
        try collect(cancellation: LiveTileCancellationToken())
    }

    static func validate(_ json: Data) throws -> LiveTilePayload {
        guard json.count <= maximumOutputBytes else { throw LiveTileExecutionError.outputTooLarge }
        guard let object = try? JSONSerialization.jsonObject(with: json),
              let fields = object as? [String: Any] else {
            throw LiveTileExecutionError.invalidJSON
        }
        guard let version = fields["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(),
              version.doubleValue == 1 else {
            throw LiveTileExecutionError.unsupportedVersion
        }
        guard let rawValue = fields["value"] as? String else {
            throw LiveTileExecutionError.invalidValue
        }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 10, !value.contains(where: \.isNewline),
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw LiveTileExecutionError.invalidValue
        }

        let label: String?
        if let rawLabel = fields["label"] {
            guard !(rawLabel is NSNull), let text = rawLabel as? String else {
                throw LiveTileExecutionError.invalidLabel
            }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count <= 15, !cleaned.contains(where: \.isNewline),
                  !cleaned.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw LiveTileExecutionError.invalidLabel
            }
            label = cleaned.isEmpty ? nil : cleaned
        } else {
            label = nil
        }

        let status: LiveTileStatus?
        if let rawStatus = fields["status"] {
            guard !(rawStatus is NSNull), let text = rawStatus as? String,
                  let validStatus = LiveTileStatus(rawValue: text.lowercased()) else {
                throw LiveTileExecutionError.invalidStatus
            }
            status = validStatus
        } else {
            status = nil
        }

        return LiveTilePayload(version: 1, value: value, label: label, status: status)
    }
}

enum LiveTileExecutionError: Error, Equatable, LocalizedError {
    case emptyCommand
    case commandTooLong
    case invalidJSON
    case unsupportedVersion
    case invalidValue
    case invalidLabel
    case invalidStatus
    case timedOut
    case outputTooLarge
    case commandFailed(Int32, String)
    case cancelled
    case alreadyRunning
    case launchFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .emptyCommand: return "Enter a command before testing the tile."
        case .commandTooLong: return "The command is longer than 4,096 characters."
        case .invalidJSON: return "Output is not valid JSON."
        case .unsupportedVersion: return "Output must contain version: 1."
        case .invalidValue: return "Output needs a single-line value of 10 characters or fewer."
        case .invalidLabel: return "The optional label must be a single-line string of 15 characters or fewer."
        case .invalidStatus: return "Status must be normal, warning, critical, or error."
        case .timedOut: return "The command stopped after 8 seconds."
        case .outputTooLarge: return "Output exceeded 4 KB."
        case .commandFailed(let code, let details):
            return details.isEmpty ? "The command exited with status \(code)." : "The command exited with status \(code): \(details)"
        case .cancelled: return "The command was stopped because its page or configuration changed."
        case .alreadyRunning: return "This command is already running."
        case .launchFailed(let code): return "The command could not start (error \(code))."
        }
    }
}

enum LiveTileExecutionGate {
    private static let semaphore = DispatchSemaphore(value: 2)
    private static let lock = NSLock()
    private static var activeKeys = Set<String>()

    static func run<T>(
        key: String,
        cancellation: LiveTileCancellationToken,
        operation: () throws -> T
    ) throws -> T {
        lock.lock()
        guard !activeKeys.contains(key) else {
            lock.unlock()
            throw LiveTileExecutionError.alreadyRunning
        }
        activeKeys.insert(key)
        lock.unlock()
        defer {
            lock.lock()
            activeKeys.remove(key)
            lock.unlock()
        }

        while semaphore.wait(timeout: .now() + 0.05) == .timedOut {
            if cancellation.isCancelled { throw LiveTileExecutionError.cancelled }
        }
        defer { semaphore.signal() }
        guard !cancellation.isCancelled else { throw LiveTileExecutionError.cancelled }
        return try operation()
    }
}

private enum BoundedSubprocessRunner {
    struct Result {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    static func run(
        executableURL: URL,
        arguments: [String],
        timeout: TimeInterval,
        maximumOutputBytes: Int,
        cancellation: LiveTileCancellationToken,
        workingDirectoryURL: URL? = nil,
        environmentOverrides: [String: String] = [:]
    ) throws -> Result {
        guard !cancellation.isCancelled else { throw LiveTileExecutionError.cancelled }
        var stdoutPipe: [Int32] = [0, 0]
        var stderrPipe: [Int32] = [0, 0]
        guard pipe(&stdoutPipe) == 0 else { throw LiveTileExecutionError.launchFailed(errno) }
        guard pipe(&stderrPipe) == 0 else {
            close(stdoutPipe[0]); close(stdoutPipe[1])
            throw LiveTileExecutionError.launchFailed(errno)
        }
        defer {
            if stdoutPipe[0] >= 0 { close(stdoutPipe[0]) }
            if stdoutPipe[1] >= 0 { close(stdoutPipe[1]) }
            if stderrPipe[0] >= 0 { close(stderrPipe[0]) }
            if stderrPipe[1] >= 0 { close(stderrPipe[1]) }
        }
        _ = fcntl(stdoutPipe[0], F_SETFL, O_NONBLOCK)
        _ = fcntl(stderrPipe[0], F_SETFL, O_NONBLOCK)

        var actions: posix_spawn_file_actions_t? = nil
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            throw LiveTileExecutionError.launchFailed(errno)
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let workingDirectoryURL {
            let changeDirectoryResult = workingDirectoryURL.path.withCString {
                posix_spawn_file_actions_addchdir_np(&actions, $0)
            }
            guard changeDirectoryResult == 0 else {
                throw LiveTileExecutionError.launchFailed(changeDirectoryResult)
            }
        }
        let stdinResult = "/dev/null".withCString {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, $0, O_RDONLY, 0)
        }
        guard stdinResult == 0,
              posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], STDERR_FILENO) == 0,
              posix_spawn_file_actions_addclose(&actions, stdoutPipe[0]) == 0,
              posix_spawn_file_actions_addclose(&actions, stderrPipe[0]) == 0,
              posix_spawn_file_actions_addclose(&actions, stdoutPipe[1]) == 0,
              posix_spawn_file_actions_addclose(&actions, stderrPipe[1]) == 0 else {
            throw LiveTileExecutionError.launchFailed(errno)
        }

        var attributes: posix_spawnattr_t? = nil
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw LiveTileExecutionError.launchFailed(errno)
        }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) == 0 else {
            throw LiveTileExecutionError.launchFailed(errno)
        }

        let processArguments = [executableURL.path] + arguments
        let allocatedArguments = processArguments.map { strdup($0)! }
        defer { allocatedArguments.forEach { free($0) } }
        var argv: [UnsafeMutablePointer<CChar>?] = allocatedArguments.map(Optional.some)
        argv.append(nil)

        var environment = ProcessInfo.processInfo.environment
        for (key, value) in environmentOverrides { environment[key] = value }
        let allocatedEnvironment = environment.map { strdup("\($0.key)=\($0.value)")! }
        defer { allocatedEnvironment.forEach { free($0) } }
        var envp: [UnsafeMutablePointer<CChar>?] = allocatedEnvironment.map(Optional.some)
        envp.append(nil)

        let executable = strdup(executableURL.path)!
        defer { free(executable) }
        var processID: pid_t = 0
        let spawnResult = argv.withUnsafeMutableBufferPointer { argvBuffer in
            envp.withUnsafeMutableBufferPointer { environmentBuffer in
                posix_spawn(
                    &processID,
                    executable,
                    &actions,
                    &attributes,
                    argvBuffer.baseAddress!,
                    environmentBuffer.baseAddress!
                )
            }
        }
        guard spawnResult == 0 else { throw LiveTileExecutionError.launchFailed(spawnResult) }
        close(stdoutPipe[1])
        stdoutPipe[1] = -1
        close(stderrPipe[1])
        stderrPipe[1] = -1

        let deadline = ProcessInfo.processInfo.systemUptime + max(0.1, timeout)
        var stdout = Data()
        var stderr = Data()
        var stdoutClosed = false
        var stderrClosed = false
        var processStatus: Int32?
        var parentFinishedAt: TimeInterval?
        while true {
            stdoutClosed = drain(stdoutPipe[0], into: &stdout) || stdoutClosed
            guard stdout.count + stderr.count <= maximumOutputBytes else {
                terminateAndReap(processID)
                throw LiveTileExecutionError.outputTooLarge
            }
            stderrClosed = drain(stderrPipe[0], into: &stderr) || stderrClosed
            guard stdout.count + stderr.count <= maximumOutputBytes else {
                terminateAndReap(processID)
                throw LiveTileExecutionError.outputTooLarge
            }
            if cancellation.isCancelled {
                terminateAndReap(processID)
                throw LiveTileExecutionError.cancelled
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                terminateAndReap(processID)
                throw LiveTileExecutionError.timedOut
            }

            if processStatus == nil {
                var status: Int32 = 0
                let waitResult = waitpid(processID, &status, WNOHANG)
                if waitResult == processID {
                    processStatus = status
                    parentFinishedAt = ProcessInfo.processInfo.systemUptime
                } else if waitResult == -1 && errno != EINTR {
                    terminateAndReap(processID)
                    throw LiveTileExecutionError.launchFailed(errno)
                }
            }
            if processStatus != nil && stdoutClosed && stderrClosed { break }
            if let parentFinishedAt,
               ProcessInfo.processInfo.systemUptime - parentFinishedAt > 0.25 {
                // A shell may leave a background child holding the output pipe.
                // Stop the whole process group so it cannot outlive this refresh.
                _ = kill(-processID, SIGTERM)
                usleep(50_000)
                _ = kill(-processID, SIGKILL)
                stdoutClosed = drain(stdoutPipe[0], into: &stdout) || stdoutClosed
                stderrClosed = drain(stderrPipe[0], into: &stderr) || stderrClosed
                break
            }
            usleep(10_000)
        }
        guard let processStatus else { throw LiveTileExecutionError.launchFailed(ECHILD) }
        return Result(status: exitCode(processStatus), stdout: stdout, stderr: stderr)
    }

    private static func drain(_ descriptor: Int32, into data: inout Data) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 1_024)
        let count = buffer.withUnsafeMutableBufferPointer { pointer in
            read(descriptor, pointer.baseAddress, pointer.count)
        }
        if count > 0 { data.append(contentsOf: buffer.prefix(count)) }
        if count == 0 { return true }
        if count < 0 && errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK { return true }
        return false
    }

    private static func terminateAndReap(_ processID: pid_t) {
        _ = kill(-processID, SIGTERM)
        let graceDeadline = ProcessInfo.processInfo.systemUptime + 0.25
        var hasReaped = false
        while ProcessInfo.processInfo.systemUptime < graceDeadline {
            var status: Int32 = 0
            let result = waitpid(processID, &status, WNOHANG)
            if result == processID || (result == -1 && errno == ECHILD) {
                hasReaped = true
                break
            }
            usleep(10_000)
        }
        _ = kill(-processID, SIGKILL)
        if !hasReaped {
            var status: Int32 = 0
            while waitpid(processID, &status, 0) == -1 && errno == EINTR {}
        }
    }

    private static func exitCode(_ status: Int32) -> Int32 {
        if (status & 0x7f) == 0 { return (status >> 8) & 0xff }
        return 128 + (status & 0x7f)
    }
}

struct UniversalLiveTileRenderer: LiveTileRenderer {
    private let side: CGFloat = 64

    func render(_ state: LiveTileState) -> NSBitmapImageRep? {
        let size = Int(side)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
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

        let displayValue = state.payload?.value ?? "—"
        let valueColor = state.freshness == .stale
            ? NSColor(calibratedWhite: 0.62, alpha: 1)
            : NSColor(calibratedWhite: 0.96, alpha: 1)
        var fontSize: CGFloat = 25
        var value = Self.attributed(displayValue, size: fontSize, color: valueColor, weight: .bold)
        while value.size().width > side - 4, fontSize > 8 {
            fontSize -= 1
            value = Self.attributed(displayValue, size: fontSize, color: valueColor, weight: .bold)
        }
        let valueSize = value.size()
        value.draw(at: CGPoint(x: (side - valueSize.width) / 2, y: 22))

        let labelText = state.payload?.label ?? "live tile"
        let label = Self.attributed(String(labelText.prefix(15)).lowercased(), size: 6.4, color: NSColor(calibratedWhite: 0.54, alpha: 1), weight: .medium)
        let labelSize = label.size()
        label.draw(at: CGPoint(x: (side - labelSize.width) / 2, y: 8))

        let statusText: String
        let semanticStatus: LiveTileStatus?
        switch state.freshness {
        case .fresh:
            statusText = state.payload?.status?.rawValue.uppercased() ?? ""
            semanticStatus = state.payload?.status
        case .stale:
            statusText = "STALE"
            semanticStatus = nil
        case .unavailable:
            statusText = "UNAVAILABLE"
            semanticStatus = nil
        }
        if !statusText.isEmpty {
            let status = Self.attributed(statusText, size: 5.5, color: NSColor(calibratedWhite: 0.48, alpha: 1), weight: .medium)
            let statusSize = status.size()
            let groupWidth = statusSize.width + (semanticStatus == nil ? 0 : 5)
            let originX = (side - groupWidth) / 2
            if let semanticStatus {
                let color: NSColor
                switch semanticStatus {
                case .normal: color = NSColor(calibratedRed: 0.25, green: 0.8, blue: 0.46, alpha: 1)
                case .warning: color = NSColor(calibratedRed: 0.95, green: 0.7, blue: 0.24, alpha: 1)
                case .critical, .error: color = NSColor(calibratedRed: 0.94, green: 0.31, blue: 0.28, alpha: 1)
                }
                graphics.cgContext.setFillColor(color.cgColor)
                graphics.cgContext.fillEllipse(in: CGRect(x: originX, y: 55, width: 3, height: 3))
            }
            status.draw(at: CGPoint(x: originX + (semanticStatus == nil ? 0 : 5), y: 54))
        }

        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    static func fingerprint(of bitmap: NSBitmapImageRep) -> Data? {
        guard let bytes = bitmap.bitmapData else { return nil }
        return Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    private static func attributed(_ string: String, size: CGFloat, color: NSColor, weight: NSFont.Weight) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }
}

struct TokensTodayArtworkRenderer: LiveTileRenderer {
    private let renderer = UniversalLiveTileRenderer()

    func render(_ state: LiveTileState) -> NSBitmapImageRep? { renderer.render(state) }

    static func format(_ value: Int64) -> String {
        guard value >= 1_000 else { return String(max(0, value)) }
        let units: [(threshold: Double, suffix: String)] = [
            (1_000_000_000_000, "T"),
            (1_000_000_000, "B"),
            (1_000_000, "M"),
            (1_000, "K"),
        ]
        let number = Double(value)
        guard let unit = units.first(where: { number >= $0.threshold }) else { return String(value) }
        let scaled = number / unit.threshold
        let rounded = scaled < 100 ? (scaled * 10).rounded() / 10 : scaled.rounded()
        let text = String(
            format: rounded.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.1f",
            locale: Locale(identifier: "en_US_POSIX"),
            rounded
        )
        return "\(text)\(unit.suffix)"
    }

    static func fingerprint(of bitmap: NSBitmapImageRep) -> Data? {
        UniversalLiveTileRenderer.fingerprint(of: bitmap)
    }
}
