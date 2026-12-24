import ApplicationServices
import CoreGraphics
import Foundation

/// Reports the two macOS checks relevant to synthetic keyboard events. They
/// are kept separate because AX trust and Core Graphics event-post access can
/// disagree after a bundle is rebuilt or its signing identity changes.
struct InputPermissionStatus: Equatable {
    let accessibilityTrusted: Bool
    let canPostEvents: Bool

    static func current() -> InputPermissionStatus {
        InputPermissionStatus(
            accessibilityTrusted: AXIsProcessTrusted(),
            canPostEvents: CGPreflightPostEventAccess()
        )
    }

    var summary: String {
        switch (accessibilityTrusted, canPostEvents) {
        case (true, true): return "Accessibility and event posting allowed"
        case (true, false): return "Accessibility trusted · event posting blocked"
        case (false, true): return "Event posting allowed · Accessibility trust not reported"
        case (false, false): return "Keyboard event posting access required"
        }
    }

    var eventPostingFailureMessage: String {
        "Keyboard shortcut actions need event-posting access. Enable the canonical ShortDock app in Privacy & Security → Accessibility, then return here to refresh permission status."
    }
}
