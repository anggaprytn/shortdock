import Darwin
import Foundation

struct HerdrProgramStatus: Decodable, Sendable {
    let state: String
    let kind: String?
}

struct HerdrTerminalSignal: Sendable, Equatable {
    let address: String
    let createdMS: UInt64
    let terminalState: String
    let statusState: String?
    let statusKind: String?
    let statusMS: UInt64?
    let hasReportedStatus: Bool
}

private struct HerdrTerminalRecord: Decodable {
    let address: String?
    let createdMS: UInt64?
    let state: String?
    let status: HerdrProgramStatus?
    let records: [String: HerdrProgramStatus]?
    let statusMS: UInt64?
    let reported: Bool?

    enum CodingKeys: String, CodingKey {
        case address
        case createdMS = "created_ms"
        case state
        case status
        case records
        case statusMS = "status_ms"
        case reported
    }

    func signal(fallbackAddress: String? = nil) -> HerdrTerminalSignal? {
        guard let address = address ?? fallbackAddress, !address.isEmpty else { return nil }
        let activeStatus = status ?? records?.values.first(where: { $0.state == "blocked" })
        return HerdrTerminalSignal(
            address: address,
            createdMS: createdMS ?? 0,
            terminalState: state ?? "live",
            statusState: activeStatus?.state,
            statusKind: activeStatus?.kind,
            statusMS: statusMS,
            hasReportedStatus: reported ?? (status != nil || !(records?.isEmpty ?? true))
        )
    }
}

private struct HerdrEventData: Decodable {
    let address: String?
    let createdMS: UInt64?
    let state: String?
    let status: HerdrProgramStatus?
    let records: [String: HerdrProgramStatus]?
    let statusMS: UInt64?
    let reported: Bool?

    enum CodingKeys: String, CodingKey {
        case address
        case createdMS = "created_ms"
        case state
        case status
        case records
        case statusMS = "status_ms"
        case reported
    }

    func signal(fallbackAddress: String) -> HerdrTerminalSignal? {
        let address = address ?? fallbackAddress
        guard !address.isEmpty else { return nil }
        let activeStatus = status ?? records?.values.first(where: { $0.state == "blocked" })
        return HerdrTerminalSignal(
            address: address,
            createdMS: createdMS ?? 0,
            terminalState: state ?? "live",
            statusState: activeStatus?.state,
            statusKind: activeStatus?.kind,
            statusMS: statusMS,
            hasReportedStatus: reported ?? (status != nil || !(records?.isEmpty ?? true))
        )
    }
}

private struct HerdrSubscribeResult: Decodable {
    let seq: UInt64
    let terminals: [HerdrTerminalRecord]
}

private struct HerdrEventParams: Decodable {
    let seq: UInt64?
    let type: String?
    let terminal: String?
    let data: HerdrEventData?
    let terminals: [HerdrTerminalRecord]?
}

private struct HerdrRPCMessage: Decodable {
    let id: Int?
    let method: String?
    let result: HerdrSubscribeResult?
    let params: HerdrEventParams?
}

/// Read-only client for Herdr Core's plain JSON-RPC event subscription.
/// The decoder intentionally retains only terminal IDs and OSC 7501 state;
/// it drops names, paths, argv, messages, and other terminal content.
final class HerdrCoreProvider {
    var onUpdate: ((AgentRadarSourceUpdate) -> Void)?

    private let queue = DispatchQueue(label: "local.shortdock.herdr-events", qos: .utility)
    private let lock = NSLock()
    private var started = false
    private var stopped = false
    private var activeDescriptor: Int32 = -1

    func start() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        queue.async { [weak self] in self?.run() }
    }

    func stop() {
        lock.lock()
        stopped = true
        let descriptor = activeDescriptor
        activeDescriptor = -1
        lock.unlock()
        if descriptor >= 0 {
            shutdown(descriptor, SHUT_RDWR)
        }
    }

    private func run() {
        var backoff: TimeInterval = 1
        while !isStopped {
            guard let path = HerdrSocketPath.resolve(), let descriptor = Self.connect(path: path) else {
                publish(.availability(connected: false))
                pause(backoff)
                backoff = min(backoff * 2, 30)
                continue
            }

            setActiveDescriptor(descriptor)
            let shouldReconnect = consumeSubscription(descriptor)
            clearActiveDescriptor(descriptor)
            close(descriptor)
            if !isStopped { publish(.availability(connected: false)) }
            if shouldReconnect { backoff = 1 }
            pause(backoff)
            if shouldReconnect { backoff = min(backoff * 2, 30) }
        }
    }

    private func consumeSubscription(_ descriptor: Int32) -> Bool {
        let request = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"events.subscribe\",\"params\":{}}\n"
        var reader = HerdrLineReader()
        guard Self.sendAll(Data(request.utf8), to: descriptor),
              case .line(let firstLine) = reader.read(from: descriptor, timeout: 10),
              let reply = try? JSONDecoder().decode(HerdrRPCMessage.self, from: firstLine),
              let result = reply.result else { return false }

        var lastSequence = result.seq
        var generationsByAddress: [String: UInt64] = [:]
        var liveByAddress: [String: Bool] = [:]
        let snapshot = Self.normalizedSnapshot(
            result.terminals.compactMap { $0.signal() },
            generationsByAddress: &generationsByAddress,
            liveByAddress: &liveByAddress
        )
        publish(.availability(connected: true))
        publish(.snapshot(snapshot))
        var lastMessageAt = ProcessInfo.processInfo.systemUptime

        while !isStopped {
            let line: Data
            switch reader.read(from: descriptor, timeout: 1) {
            case .line(let value):
                line = value
            case .closed:
                return false
            case .timedOut:
                if ProcessInfo.processInfo.systemUptime - lastMessageAt > 45 { return false }
                continue
            }
            lastMessageAt = ProcessInfo.processInfo.systemUptime
            guard let message = try? JSONDecoder().decode(HerdrRPCMessage.self, from: line),
                  let method = message.method,
                  let params = message.params else { continue }

            switch method {
            case "heartbeat":
                let sequence = params.seq ?? lastSequence
                // The subscription is unfiltered, so its heartbeat sequence must
                // match the last delivered event. A larger value means the local
                // projection may have missed data; reconnect for a fresh snapshot.
                guard sequence <= lastSequence else { return false }
                publish(.heartbeat)
            case "missed":
                guard let sequence = params.seq, let terminals = params.terminals else { return false }
                lastSequence = sequence
                generationsByAddress.removeAll(keepingCapacity: true)
                liveByAddress.removeAll(keepingCapacity: true)
                let snapshot = Self.normalizedSnapshot(
                    terminals.compactMap { $0.signal() },
                    generationsByAddress: &generationsByAddress,
                    liveByAddress: &liveByAddress
                )
                publish(.snapshot(snapshot))
            case "event":
                guard let sequence = params.seq, let type = params.type else { continue }
                guard sequence > lastSequence else { continue }
                // A sequence gap means the local projection may be incomplete. Reconnect for a fresh snapshot.
                guard sequence == lastSequence + 1 else { return false }
                lastSequence = sequence
                guard let terminal = params.terminal else { continue }
                let record = params.data?.signal(fallbackAddress: terminal)
                switch type {
                case "created", "restarted":
                    guard let record else { continue }
                    let source = Self.normalizedSession(
                        record,
                        generationsByAddress: &generationsByAddress,
                        liveByAddress: &liveByAddress,
                        sequence: sequence
                    )
                    publish(.event(.upsert(source)))
                case "status":
                    guard let record else { continue }
                    var current = record
                    current = HerdrTerminalSignal(
                        address: terminal,
                        createdMS: current.createdMS,
                        terminalState: liveByAddress[terminal] == false ? "finished" : "live",
                        statusState: current.statusState,
                        statusKind: current.statusKind,
                        statusMS: current.statusMS,
                        hasReportedStatus: current.hasReportedStatus
                    )
                    let source = Self.normalizedSession(
                        current,
                        generationsByAddress: &generationsByAddress,
                        liveByAddress: &liveByAddress,
                        sequence: sequence
                    )
                    publish(.event(.upsert(source)))
                case "lost":
                    liveByAddress[terminal] = true
                    publish(.event(.lost(sessionID: Self.sessionID(for: terminal, generationsByAddress: generationsByAddress))))
                case "finished":
                    liveByAddress[terminal] = false
                    publish(.event(.finished(sessionID: Self.sessionID(for: terminal, generationsByAddress: generationsByAddress))))
                case "removed":
                    publish(.event(.removed(sessionID: Self.sessionID(for: terminal, generationsByAddress: generationsByAddress))))
                    generationsByAddress.removeValue(forKey: terminal)
                    liveByAddress.removeValue(forKey: terminal)
                default:
                    continue
                }
            default:
                continue
            }
        }
        return false
    }

    private func publish(_ update: AgentRadarSourceUpdate) {
        onUpdate?(update)
    }

    private static func normalizedSnapshot(
        _ terminals: [HerdrTerminalSignal],
        generationsByAddress: inout [String: UInt64],
        liveByAddress: inout [String: Bool]
    ) -> [AgentRadarSourceSession] {
        generationsByAddress.removeAll(keepingCapacity: true)
        liveByAddress.removeAll(keepingCapacity: true)
        return terminals.compactMap { terminal in
            normalizedSession(
                terminal,
                generationsByAddress: &generationsByAddress,
                liveByAddress: &liveByAddress,
                sequence: nil
            )
        }.filter(\.isRelevant)
    }

    private static func normalizedSession(
        _ terminal: HerdrTerminalSignal,
        generationsByAddress: inout [String: UInt64],
        liveByAddress: inout [String: Bool],
        sequence: UInt64?
    ) -> AgentRadarSourceSession {
        let generation = terminal.createdMS == 0
            ? (generationsByAddress[terminal.address] ?? 0)
            : terminal.createdMS
        if terminal.createdMS > 0 { generationsByAddress[terminal.address] = terminal.createdMS }
        liveByAddress[terminal.address] = terminal.terminalState == "live"
        let state = radarState(for: terminal.statusState)
        let revision = terminal.statusMS.map { "status-\($0)" }
            ?? sequence.map { "event-\($0)" }
        let changedAt = terminal.statusMS.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
        return AgentRadarSourceSession(
            id: sessionID(for: terminal.address, generation: generation),
            state: state,
            kind: terminal.statusKind,
            revision: state == .unknown ? nil : revision,
            changedAt: changedAt,
            isLive: terminal.terminalState == "live",
            isRelevant: terminal.hasReportedStatus
        )
    }

    private static func sessionID(for address: String, generationsByAddress: [String: UInt64]) -> String {
        sessionID(for: address, generation: generationsByAddress[address] ?? 0)
    }

    private static func sessionID(for address: String, generation: UInt64) -> String {
        "\(address)#\(generation)"
    }

    private static func radarState(for source: String?) -> AgentRadarState {
        switch source {
        case "working": return .running
        case "done": return .completed
        case "blocked": return .attention
        case "error": return .failed
        default: return .unknown
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func setActiveDescriptor(_ descriptor: Int32) {
        lock.lock()
        activeDescriptor = descriptor
        lock.unlock()
    }

    private func clearActiveDescriptor(_ descriptor: Int32) {
        lock.lock()
        if activeDescriptor == descriptor { activeDescriptor = -1 }
        lock.unlock()
    }

    private func pause(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while !isStopped && Date() < deadline {
            Thread.sleep(forTimeInterval: min(0.1, deadline.timeIntervalSinceNow))
        }
    }

    private static func connect(path: String) -> Int32? {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        let copied = path.withCString { source in
            withUnsafeMutablePointer(to: &address.sun_path) { pathPointer in
                pathPointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: pathPointer.pointee)) {
                    strlcpy($0, source, MemoryLayout.size(ofValue: pathPointer.pointee))
                }
            }
        }
        guard copied < MemoryLayout.size(ofValue: address.sun_path) else {
            close(descriptor)
            return nil
        }
        var noSignal: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(descriptor)
            return nil
        }
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return descriptor
    }

    private static func sendAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return false }
            var sent = 0
            while sent < rawBuffer.count {
                let count = send(descriptor, base.advanced(by: sent), rawBuffer.count - sent, 0)
                if count <= 0 { return false }
                sent += count
            }
            return true
        }
    }

}

private enum HerdrLineRead {
    case line(Data)
    case timedOut
    case closed
}

private struct HerdrLineReader {
    private var pending = Data()

    mutating func read(from descriptor: Int32, timeout: TimeInterval) -> HerdrLineRead {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var buffer = [UInt8](repeating: 0, count: 4096)
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let newline = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[..<newline])
                pending.removeSubrange(...newline)
                return .line(line)
            }
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                recv(descriptor, rawBuffer.baseAddress, rawBuffer.count, 0)
            }
            if count > 0 {
                pending.append(contentsOf: buffer.prefix(count))
                if pending.count > 4_194_304 { return .closed }
            } else if count == 0 {
                return .closed
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                return .closed
            }
        }
        if let newline = pending.firstIndex(of: 0x0A) {
            let line = Data(pending[..<newline])
            pending.removeSubrange(...newline)
            return .line(line)
        }
        return .timedOut
    }
}

private enum HerdrSocketPath {
    static func resolve() -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let explicit = environment["HC_SOCKET"], !explicit.isEmpty { return explicit }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let session = environment["HC_SESSION"].flatMap { $0.isEmpty ? nil : $0 } ?? "default"
        let configHome = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".config", isDirectory: true)
        let configURL = configHome.appendingPathComponent("herdr-core/config.toml")
        if let configured = configuredSocket(in: configURL) { return configured }

        let stateHome = environment["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".local/state", isDirectory: true)
        let stateDirectory = stateHome.appendingPathComponent("herdr-core/\(session)", isDirectory: true)
        let runtime = environment["XDG_RUNTIME_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let systemRuntime = URL(fileURLWithPath: "/run/user/\(getuid())", isDirectory: true)
        let runtimeDirectory = runtime ?? (FileManager.default.fileExists(atPath: systemRuntime.path) ? systemRuntime : nil)
        let socketDirectory = runtimeDirectory?.appendingPathComponent("herdr-core", isDirectory: true) ?? stateDirectory
        return socketDirectory.appendingPathComponent("\(session).sock").path
    }

    private static func configuredSocket(in url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let separator = line.firstIndex(of: "=") else { continue }
            guard line[..<separator].trimmingCharacters(in: .whitespaces) == "socket" else { continue }
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            guard value.first == "\"" else { return nil }
            var escaped = false
            var closingQuote: String.Index?
            for index in value.indices.dropFirst() {
                let character = value[index]
                if character == "\"" && !escaped {
                    closingQuote = index
                    break
                }
                if character == "\\" && !escaped { escaped = true } else { escaped = false }
            }
            guard let closingQuote else { return nil }
            let literal = String(value[...closingQuote])
            return try? JSONDecoder().decode(String.self, from: Data(literal.utf8))
        }
        return nil
    }
}
