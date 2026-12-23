import Darwin
import Foundation

enum ShellCommandResult: Equatable {
    case exited(Int32)
    case timedOut
    case cancelled
    case launchFailed(Int32)
}

private final class ShellCancellationToken: @unchecked Sendable {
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

/// Runs one user-configured shell command at a time. Each command is placed in
/// its own process group so timeout and cancellation also stop its descendants.
final class ShellCommandRunner: @unchecked Sendable {
    private struct ActiveCommand {
        let id: UUID
        let token: ShellCancellationToken
    }

    private let queue = DispatchQueue(label: "local.shortdock.shell-command", qos: .userInitiated)
    private let lock = NSLock()
    private var activeCommand: ActiveCommand?

    /// Returns false when another shell command is already active.
    @discardableResult
    func start(
        command: String,
        timeout: TimeInterval,
        completion: @escaping (ShellCommandResult) -> Void
    ) -> Bool {
        lock.lock()
        guard activeCommand == nil else {
            lock.unlock()
            return false
        }
        let id = UUID()
        let token = ShellCancellationToken()
        activeCommand = ActiveCommand(id: id, token: token)
        lock.unlock()

        let boundedTimeout = min(300, max(1, timeout))
        queue.async {
            let result = Self.execute(command: command, timeout: boundedTimeout, token: token)
            self.lock.lock()
            if self.activeCommand?.id == id { self.activeCommand = nil }
            self.lock.unlock()
            completion(result)
        }
        return true
    }

    @discardableResult
    func cancelCurrent() -> Bool {
        lock.lock()
        guard let activeCommand else {
            lock.unlock()
            return false
        }
        activeCommand.token.cancel()
        lock.unlock()
        return true
    }

    private static func execute(command: String, timeout: TimeInterval, token: ShellCancellationToken) -> ShellCommandResult {
        guard !token.isCancelled else { return .cancelled }

        var actions: posix_spawn_file_actions_t? = nil
        guard posix_spawn_file_actions_init(&actions) == 0 else { return .launchFailed(errno) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let stdoutResult = "/dev/null".withCString {
            posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, $0, O_WRONLY, 0)
        }
        let stderrResult = "/dev/null".withCString {
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, $0, O_WRONLY, 0)
        }
        guard stdoutResult == 0, stderrResult == 0 else { return .launchFailed(errno) }

        var attributes: posix_spawnattr_t? = nil
        guard posix_spawnattr_init(&attributes) == 0 else { return .launchFailed(errno) }
        defer { posix_spawnattr_destroy(&attributes) }
        let setGroupResult = posix_spawnattr_setpgroup(&attributes, 0)
        let setFlagsResult = posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        guard setGroupResult == 0, setFlagsResult == 0 else { return .launchFailed(errno) }

        let arguments = ["/bin/zsh", "-lc", command]
        let allocatedArguments = arguments.map { strdup($0)! }
        defer { allocatedArguments.forEach { free($0) } }
        var argv: [UnsafeMutablePointer<CChar>?] = allocatedArguments.map(Optional.some)
        argv.append(nil)
        let executable = strdup("/bin/zsh")!
        defer { free(executable) }

        var pid: pid_t = 0
        let spawnResult = argv.withUnsafeMutableBufferPointer { buffer in
            posix_spawn(&pid, executable, &actions, &attributes, buffer.baseAddress!, environ)
        }
        guard spawnResult == 0 else { return .launchFailed(spawnResult) }

        let duration = UInt64(timeout * 1_000_000_000)
        let deadline = DispatchTime.now().uptimeNanoseconds &+ duration
        while true {
            var status: Int32 = 0
            let waitResult = waitpid(pid, &status, WNOHANG)
            if waitResult == pid { return exitResult(status) }
            if waitResult == -1 && errno != EINTR {
                _ = terminateAndReap(pid)
                return .launchFailed(errno)
            }
            if token.isCancelled { return terminateAndReap(pid, result: .cancelled) }
            if DispatchTime.now().uptimeNanoseconds >= deadline {
                return terminateAndReap(pid, result: .timedOut)
            }
            usleep(25_000)
        }
    }

    private static func terminateAndReap(_ pid: pid_t, result: ShellCommandResult = .cancelled) -> ShellCommandResult {
        _ = kill(-pid, SIGTERM)
        let graceDeadline = DispatchTime.now().uptimeNanoseconds &+ 250_000_000
        while DispatchTime.now().uptimeNanoseconds < graceDeadline {
            var status: Int32 = 0
            let waitResult = waitpid(pid, &status, WNOHANG)
            if waitResult == pid { return result }
            if waitResult == -1 && errno != EINTR { break }
            usleep(20_000)
        }

        _ = kill(-pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        return result
    }

    private static func exitResult(_ status: Int32) -> ShellCommandResult {
        if (status & 0x7f) == 0 {
            return .exited((status >> 8) & 0xff)
        }
        return .exited(128 + (status & 0x7f))
    }
}
