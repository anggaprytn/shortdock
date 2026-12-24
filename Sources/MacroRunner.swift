import AppKit
import CoreGraphics
import Foundation

struct ParsedShortcut {
    let keyCode: UInt16
    let flags: CGEventFlags
}

enum ShortcutParser {
    private static let keyCodes: [String: UInt16] = [
        "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7,
        "C": 8, "V": 9, "B": 11, "Q": 12, "W": 13, "E": 14, "R": 15, "Y": 16,
        "T": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "9": 25, "7": 26, "8": 28, "0": 29, "O": 31, "U": 32, "I": 34,
        "P": 35, "L": 37, "J": 38, "K": 40, "N": 45, "M": 46,
        "TAB": 48, "SPACE": 49, "ESC": 53, "RETURN": 36, "ENTER": 36,
        "←": 123, "→": 124, "↓": 125, "↑": 126,
        "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97,
        "F7": 98, "F8": 100, "F9": 101, "F10": 109, "F11": 103, "F12": 111,
    ]

    static func parse(_ source: String) -> ParsedShortcut? {
        var text = source.uppercased().filter { !$0.isWhitespace }
        var flags: CGEventFlags = []
        let modifiers: [(String, CGEventFlags)] = [
            ("⌘", .maskCommand), ("⇧", .maskShift), ("⌥", .maskAlternate), ("⌃", .maskControl),
        ]
        for (symbol, flag) in modifiers where text.contains(symbol) {
            flags.insert(flag)
            text = text.replacingOccurrences(of: symbol, with: "")
        }
        guard let keyCode = keyCodes[text] else { return nil }
        return ParsedShortcut(keyCode: keyCode, flags: flags)
    }
}

@MainActor
private final class NativeMediaKeyDispatchQueue {
    var onStatus: ((String) -> Void)?

    private var accumulator = SystemMediaKeyBurstAccumulator()
    private var completions: [[(Bool) -> Void]] = []
    private var flushScheduled = false

    func enqueue(_ action: SystemMediaKeyAction, onDispatch: @escaping (Bool) -> Void) {
        let burstIndex = accumulator.append(action)
        if completions.count <= burstIndex { completions.append([]) }
        completions[burstIndex].append(onDispatch)

        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.flush()
        }
    }

    private func flush() {
        flushScheduled = false
        let bursts = accumulator.drain()
        let callbacks = completions
        completions.removeAll(keepingCapacity: true)

        for (index, burst) in bursts.enumerated() {
            let result = NativeMediaKeyPoster.post(burst.action, repeating: burst.count)
            switch result {
            case .posted:
                callbacks[index].forEach { $0(true) }
            case .permissionRequired:
                onStatus?("Allow ShortDock under Privacy & Security → Accessibility to send media keys")
                callbacks[index].forEach { $0(false) }
            case .eventCreationFailed:
                onStatus?("macOS could not create the system media key event")
                callbacks[index].forEach { $0(false) }
            }
        }
    }
}

@MainActor
final class MacroRunner {
    var onStatus: ((String) -> Void)?
    var onShellRunningChanged: ((Bool) -> Void)?

    private let shellCommands = ShellCommandRunner()
    private let nativeMediaKeys = NativeMediaKeyDispatchQueue()
    private var activeShellCommandID: UUID?

    init() {
        nativeMediaKeys.onStatus = { [weak self] message in self?.onStatus?(message) }
    }

    deinit {
        shellCommands.cancelCurrent()
    }

    func cancelShellCommand() {
        guard shellCommands.cancelCurrent() else { return }
        onStatus?("Stopping shell command…")
    }

    func run(_ control: ControlProfile, onDispatch: @escaping (Bool) -> Void = { _ in }) {
        switch control.action {
        case .none:
            onDispatch(false)
            return
        case .previousPage, .nextPage, .pageNavigation:
            onDispatch(false)
            return
        case .shortcut:
            guard let shortcut = ShortcutParser.parse(control.shortcut) else {
                onStatus?("Enter a shortcut such as ⌘⇧4")
                onDispatch(false)
                return
            }
            guard CGPreflightPostEventAccess() else {
                onStatus?("macOS Accessibility permission is needed for keyboard shortcuts")
                onDispatch(false)
                return
            }
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.keyCode, keyDown: false) else {
                onStatus?("Could not create the keyboard event")
                onDispatch(false)
                return
            }
            down.flags = shortcut.flags
            up.flags = shortcut.flags
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            onStatus?("Sent \(control.shortcut)")
            onDispatch(true)
        case .systemMediaKey:
            nativeMediaKeys.enqueue(control.systemMediaKey, onDispatch: onDispatch)
        case .launchApp:
            guard !control.appPath.isEmpty else {
                onStatus?("Choose an application first")
                onDispatch(false)
                return
            }
            let url = URL(fileURLWithPath: control.appPath)
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                let message = error == nil ? "Opened \(url.deletingPathExtension().lastPathComponent)" : "Could not open app: \(error!.localizedDescription)"
                DispatchQueue.main.async { [weak self] in
                    self?.onStatus?(message)
                    onDispatch(error == nil)
                }
            }
        case .shellCommand:
            let command = control.shellCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else {
                onDispatch(false)
                return
            }
            let timeout = TimeInterval(control.shellTimeoutSeconds ?? 60)
            let runID = UUID()
            guard shellCommands.start(command: command, timeout: timeout, completion: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, self.activeShellCommandID == runID else { return }
                    self.activeShellCommandID = nil
                    self.onShellRunningChanged?(false)
                    switch result {
                    case .exited(0): self.onStatus?("Command finished")
                    case .exited(let code): self.onStatus?("Command exited with status \(code)")
                    case .timedOut: self.onStatus?("Command stopped after its time limit")
                    case .cancelled: self.onStatus?("Command cancelled")
                    case .launchFailed(let code): self.onStatus?("Could not start command · error \(code)")
                    }
                }
            }) else {
                onStatus?("A shell command is already running")
                onDispatch(false)
                return
            }
            activeShellCommandID = runID
            onShellRunningChanged?(true)
            onStatus?("Running command · stops after \(Int(timeout)) seconds")
            onDispatch(true)
        }
    }
}
