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
final class MacroRunner {
    var onStatus: ((String) -> Void)?
    var onShellRunningChanged: ((Bool) -> Void)?

    private let shellCommands = ShellCommandRunner()
    private let spotifyPlaybackQueue = DispatchQueue(label: "local.shortdock.spotify-playback", qos: .userInitiated)
    private let workspaceNavigationQueue = DispatchQueue(label: "local.shortdock.workspace-navigation", qos: .userInitiated)
    private let workspaceNavigationSlots = DispatchSemaphore(value: 8)
    private var activeShellCommandID: UUID?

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
            guard InputPermissionStatus.current().canPostEvents else {
                onStatus?(InputPermissionStatus.current().eventPostingFailureMessage)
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
            onStatus?("Posted shortcut \(control.shortcut) · macOS does not confirm the target app handled it")
            onDispatch(true)
        case .systemMediaKey:
            runSystemAction(control.systemMediaKey, onDispatch: onDispatch)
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
            if let script = PadProfile.workspaceNavigationAppleScriptSource(from: command) {
                runWorkspaceNavigation(script, onDispatch: onDispatch)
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

    private func runWorkspaceNavigation(_ source: String, onDispatch: @escaping (Bool) -> Void) {
        guard workspaceNavigationSlots.wait(timeout: .now()) == .success else {
            onStatus?("Workspace navigation queue full · wait for pending actions to finish")
            onDispatch(false)
            return
        }

        workspaceNavigationQueue.async { [weak self] in
            guard let self else { return }
            defer { self.workspaceNavigationSlots.signal() }

            let message: String
            let succeeded: Bool
            if let appleScript = NSAppleScript(source: source) {
                var errorInfo: NSDictionary?
                _ = appleScript.executeAndReturnError(&errorInfo)
                if errorInfo == nil {
                    message = "System Events accepted the workspace command"
                    succeeded = true
                } else {
                    let detail = errorInfo?.description ?? "AppleScript returned no details"
                    if detail.localizedCaseInsensitiveContains("not authorized") || detail.contains("-1743") {
                        message = "Allow ShortDock to control System Events in System Settings → Privacy & Security → Automation."
                    } else {
                        message = "Workspace navigation failed · \(detail)"
                    }
                    succeeded = false
                }
            } else {
                message = "Could not compile the workspace navigation AppleScript"
                succeeded = false
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onStatus?(message)
                onDispatch(succeeded)
            }
        }
    }

    private func runSystemAction(_ action: SystemMediaKeyAction, onDispatch: @escaping (Bool) -> Void) {
        switch action {
        case .volumeUp:
            runVolumeAction(action, onDispatch: onDispatch) {
                try SystemVolumeController.adjustVolume(byDetents: 1)
            }
        case .volumeDown:
            runVolumeAction(action, onDispatch: onDispatch) {
                try SystemVolumeController.adjustVolume(byDetents: -1)
            }
        case .toggleMute:
            runVolumeAction(action, onDispatch: onDispatch) {
                try SystemVolumeController.toggleMute()
            }
        case .previousTrack, .playPause, .nextTrack:
            runSpotifyPlayback(action, onDispatch: onDispatch)
        }
    }

    private func runVolumeAction(
        _ action: SystemMediaKeyAction,
        onDispatch: @escaping (Bool) -> Void,
        operation: () throws -> SystemVolumeFeedbackState
    ) {
        do {
            let state = try operation()
            switch action {
            case .toggleMute:
                if let isMuted = state.isMuted {
                    onStatus?(isMuted ? "Output muted" : "Output unmuted")
                } else {
                    onStatus?("Mute changed · the output did not report its new mute state")
                }
            case .volumeUp, .volumeDown:
                if let volume = state.volumePercent {
                    onStatus?("Output volume \(volume)%")
                } else {
                    onStatus?("Output volume changed · the output did not report its new level")
                }
            case .previousTrack, .playPause, .nextTrack:
                break
            }
            onDispatch(true)
        } catch {
            onStatus?("System volume action unavailable · \(error.localizedDescription)")
            // Keep the short LCD feedback path so unsupported devices show their
            // actual readable level, or “Unavailable” when they expose none.
            onDispatch(true)
        }
    }

    private func runSpotifyPlayback(_ action: SystemMediaKeyAction, onDispatch: @escaping (Bool) -> Void) {
        guard let script = Self.spotifyScriptSource(for: action) else {
            onDispatch(false)
            return
        }

        spotifyPlaybackQueue.async { [weak self] in
            let message: String
            let succeeded: Bool
            if let appleScript = NSAppleScript(source: script) {
                var errorInfo: NSDictionary?
                _ = appleScript.executeAndReturnError(&errorInfo)
                succeeded = errorInfo == nil
                if succeeded {
                    message = "Spotify · \(action.title)"
                } else if let detail = errorInfo?.description,
                          detail.localizedCaseInsensitiveContains("not authorized") || detail.contains("-1743") {
                    message = "Allow ShortDock to control Spotify in System Settings → Privacy & Security → Automation."
                } else {
                    message = "Spotify action failed · \(errorInfo?.description ?? "AppleScript returned no result")"
                }
            } else {
                succeeded = false
                message = "Could not compile the Spotify playback command."
            }

            DispatchQueue.main.async { [weak self] in
                self?.onStatus?(message)
                onDispatch(succeeded)
            }
        }
    }

    static func spotifyScriptSource(for action: SystemMediaKeyAction) -> String? {
        let command: String
        switch action {
        case .previousTrack: command = "previous track"
        case .playPause: command = "playpause"
        case .nextTrack: command = "next track"
        case .volumeDown, .toggleMute, .volumeUp: return nil
        }
        return "tell application \"Spotify\" to \(command)"
    }
}
