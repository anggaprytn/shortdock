import AppKit
import SwiftUI

@main
struct RenderUIReview {
    @MainActor
    static func main() throws {
        _ = NSApplication.shared
        if CommandLine.arguments.count > 2 {
            let iconURL = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("Resources/AppIcon.icns")
            if let appIcon = NSImage(contentsOf: iconURL) { NSApp.applicationIconImage = appIcon }
        }
        let savedAppearance = UserDefaults.standard.object(forKey: "ShortDock.appearance")
        defer {
            if let savedAppearance {
                UserDefaults.standard.set(savedAppearance, forKey: "ShortDock.appearance")
            } else {
                UserDefaults.standard.removeObject(forKey: "ShortDock.appearance")
            }
            UserDefaults.standard.synchronize()
        }
        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build/verification/ui-review", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let profile = reviewProfile()
        let model = AppModel(previewProfile: profile)
        model.setPreviewRadarFrame(reviewRadarFrame())

        try setAppearance("dark")
        model.selectControl("key2")
        try render(MainView(model: model), width: 1160, height: 800, appearance: .darkAqua, to: output.appendingPathComponent("main-dark-radar.png"))

        try setAppearance("light")
        try render(MainView(model: model), width: 1160, height: 800, appearance: .aqua, to: output.appendingPathComponent("main-light-radar.png"))

        try setAppearance("dark")
        model.selectControl("button7")
        try render(MainView(model: model), width: 960, height: 680, appearance: .darkAqua, to: output.appendingPathComponent("minimum-dark-button-action.png"))

        var pageTwoProfile = profile
        pageTwoProfile.activePageID = "page2"
        pageTwoProfile.pages[1].name = "Build"
        pageTwoProfile.setControl(ControlProfile(id: "key1"), pageID: "page2")
        pageTwoProfile.setControl(ControlProfile(id: "key2"), pageID: "page2")
        let pageTwoModel = AppModel(previewProfile: pageTwoProfile)
        pageTwoModel.selectControl("key1")
        try render(MainView(model: pageTwoModel), width: 960, height: 680, appearance: .darkAqua, to: output.appendingPathComponent("minimum-dark-empty-page.png"))

        try render(ActivityView(model: model), width: 660, height: 580, appearance: .darkAqua, to: output.appendingPathComponent("activity-dark-empty.png"))
        try setAppearance("light")
        try render(ActivityView(model: model), width: 560, height: 500, appearance: .aqua, to: output.appendingPathComponent("activity-light-minimum.png"))

        print("Rendered six native SwiftUI review states in \(output.path)")
    }

    @MainActor
    private static func setAppearance(_ value: String) throws {
        UserDefaults.standard.set(value, forKey: "ShortDock.appearance")
        UserDefaults.standard.synchronize()
    }

    @MainActor
    private static func render<Content: View>(_ content: Content, width: CGFloat, height: CGFloat, appearance: NSAppearance.Name, to url: URL) throws {
        let hostingView = NSHostingView(rootView: content.frame(width: width, height: height))
        hostingView.appearance = NSAppearance(named: appearance)
        hostingView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hostingView.wantsLayer = true
        hostingView.layoutSubtreeIfNeeded()
        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        guard let bitmap = hostingView.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw NSError(domain: "ShortDock.UIReview", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not render \(url.lastPathComponent)"])
        }
        hostingView.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ShortDock.UIReview", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not encode \(url.lastPathComponent)"])
        }
        try png.write(to: url, options: .atomic)
    }

    private static func reviewProfile() -> PadProfile {
        var profile = PadProfile.starter(named: "Visual Review")
        profile.pages[0].name = "Work"
        profile.pages[1].name = "Build"
        profile.pages[2].name = "Stream"
        profile.setControl(ControlProfile(id: "key1", title: "Capture", action: .shortcut, shortcut: "⌘⇧C"), pageID: "page1")
        profile.setControl(ControlProfile(id: "key2", title: "Agent Radar", action: .shortcut, shortcut: "⌘⇧R", agentRadarEnabled: true), pageID: "page1")
        profile.setControl(ControlProfile(id: "key3", title: "Meet", action: .launchApp, appPath: "/Applications/Meet.app"), pageID: "page1")
        profile.setControl(ControlProfile(id: "key4", title: "Search", action: .shortcut, shortcut: "⌘K"), pageID: "page1")
        profile.setControl(ControlProfile(id: "button7", title: "Terminal", action: .launchApp, appPath: "/System/Applications/Utilities/Terminal.app"))
        profile.setControl(ControlProfile(id: "button8", action: .pageNavigation))
        profile.setControl(ControlProfile(id: "button9", title: "Build", action: .shellCommand, shellCommand: "swift build"))
        return profile
    }

    private static func reviewRadarFrame() -> AgentRadarFrame {
        let entries: [(String, AgentRadarState)] = [
            ("build", .running),
            ("test", .completed),
            ("review", .attention),
            ("lint", .failed),
            ("search", .unknown)
        ]
        let dots = entries.map { id, state in
            Optional(AgentRadarDot(sessionID: id, state: state, acknowledged: false, signalID: "review-\(id)"))
        }
        return AgentRadarFrame(slots: dots + Array(repeating: nil, count: 9 - dots.count))
    }
}
