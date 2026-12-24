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

        let windowSizes: [(String, CGFloat, CGFloat)] = [
            ("small", 960, 680),
            ("default", 1160, 800),
            ("large", 1440, 980),
        ]
        for (appearanceName, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            try setAppearance(appearanceName)
            for (sizeName, width, height) in windowSizes {
                model.selectControl("key2")
                try render(
                    MainView(model: model),
                    width: width,
                    height: height,
                    appearance: appearance,
                    to: output.appendingPathComponent("main-\(appearanceName)-\(sizeName).png")
                )
            }
        }

        try setAppearance("dark")
        model.selectControl("button7")
        try render(MainView(model: model), width: 960, height: 680, appearance: .darkAqua, to: output.appendingPathComponent("small-dark-button-action.png"))

        model.selectControl("knob2CW")
        try render(
            MainView(model: model),
            width: 960,
            height: 680,
            appearance: .darkAqua,
            to: output.appendingPathComponent("small-dark-rotary-preset.png")
        )
        if let feedback = SystemVolumeFeedbackRenderer.makeBitmap(
            state: SystemVolumeFeedbackState(volumePercent: 64, isMuted: false)
        ), let imageData = feedback.representation(using: .png, properties: [:]) {
            try imageData.write(to: output.appendingPathComponent("volume-feedback-lcd.png"), options: .atomic)
        }

        var shellProfile = profile
        shellProfile.setControl(ControlProfile(
            id: "key4",
            title: "Command",
            action: .shellCommand,
            shellCommand: "open -a \"Herdr\"",
            shellTimeoutSeconds: 300
        ), pageID: "page1")
        let shellModel = AppModel(previewProfile: shellProfile)
        shellModel.setPreviewRadarFrame(reviewRadarFrame())
        shellModel.selectControl("key4")
        try render(
            MainView(model: shellModel, initialShellSettingsExpanded: true),
            width: 960,
            height: 680,
            appearance: .darkAqua,
            to: output.appendingPathComponent("small-dark-shell-advanced.png")
        )

        var customTileProfile = profile
        let customTileConfiguration = CustomLiveTileConfiguration(
            command: "printf '%s\\n' '{\"version\":1,\"value\":\"42%\",\"label\":\"memory\",\"status\":\"normal\"}'",
            refreshIntervalSeconds: 30
        )
        customTileProfile.setControl(ControlProfile(
            id: "key1",
            title: "Memory",
            action: .shortcut,
            shortcut: "⌘⇧M",
            display: .customLiveTile,
            customLiveTile: customTileConfiguration
        ), pageID: "page1")
        let customTileModel = AppModel(previewProfile: customTileProfile)
        var customTileState = LiveTileState.unavailable
        customTileState.accept(LiveTilePayload(value: "42%", label: "memory", status: .normal))
        customTileModel.setPreviewLiveTileState(customTileState, for: .custom(customTileConfiguration))
        customTileModel.selectControl("key1")
        try render(
            MainView(model: customTileModel),
            width: 960,
            height: 680,
            appearance: .darkAqua,
            to: output.appendingPathComponent("small-dark-custom-live-tile.png")
        )

        var systemStatsProfile = profile
        var systemStatsConfiguration = SystemStatsConfiguration()
        systemStatsConfiguration.semanticColorsEnabled = true
        systemStatsProfile.setControl(ControlProfile(
            id: "key1",
            title: "System Stats",
            action: .shortcut,
            shortcut: "⌘S",
            display: .systemStats,
            systemStats: systemStatsConfiguration
        ), pageID: "page1")
        let systemStatsModel = AppModel(previewProfile: systemStatsProfile)
        var systemStatsState = LiveTileState.unavailable
        systemStatsState.accept(LiveTilePayload(
            value: "system",
            label: "system stats",
            systemStats: SystemStatsMetrics(cpuPercent: 34, ramPercent: 82, ssdPercent: 95)
        ))
        systemStatsModel.setPreviewLiveTileState(systemStatsState, for: .systemStats)
        systemStatsModel.selectControl("key1")
        try render(
            MainView(model: systemStatsModel),
            width: 960,
            height: 680,
            appearance: .darkAqua,
            to: output.appendingPathComponent("small-dark-system-stats.png")
        )

        var networkProfile = profile
        let networkConfiguration = NetworkLiveTileConfiguration(probeHost: "gateway.example")
        networkProfile.setControl(ControlProfile(
            id: "key1",
            title: "Network",
            action: .launchApp,
            appPath: "/System/Applications/Utilities/Console.app",
            display: .network,
            network: networkConfiguration
        ), pageID: "page1")
        let networkModel = AppModel(previewProfile: networkProfile)
        var networkState = LiveTileState.unavailable
        networkState.accept(LiveTilePayload(value: "network", label: "network", network: NetworkLiveMetrics(
            uploadBytesPerSecond: 12_400,
            downloadBytesPerSecond: 2_450_000,
            latencyMilliseconds: 38,
            connection: .connected,
            latencyFreshness: .current
        )))
        networkModel.setPreviewLiveTileState(networkState, for: .network(networkConfiguration))
        networkModel.selectControl("key1")
        try render(
            MainView(model: networkModel),
            width: 960,
            height: 680,
            appearance: .darkAqua,
            to: output.appendingPathComponent("small-dark-network-live-tile.png")
        )

        var pageTwoProfile = profile
        pageTwoProfile.activePageID = "page2"
        pageTwoProfile.pages[1].name = "Build"
        pageTwoProfile.setControl(ControlProfile(id: "key1"), pageID: "page2")
        pageTwoProfile.setControl(ControlProfile(id: "key2"), pageID: "page2")
        let pageTwoModel = AppModel(previewProfile: pageTwoProfile)
        pageTwoModel.selectControl("key1")
        try setAppearance("light")
        try render(MainView(model: pageTwoModel), width: 960, height: 680, appearance: .aqua, to: output.appendingPathComponent("small-light-empty-page.png"))

        try setAppearance("dark")
        try render(ActivityView(model: model), width: 660, height: 580, appearance: .darkAqua, to: output.appendingPathComponent("activity-dark-empty.png"))
        try setAppearance("light")
        try render(ActivityView(model: model), width: 560, height: 500, appearance: .aqua, to: output.appendingPathComponent("activity-light-minimum.png"))

        print("Rendered fourteen native SwiftUI review states across three window sizes and both appearances in \(output.path)")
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
        profile.setControl(ControlProfile(id: "key2", title: "Agent Radar", action: .shortcut, shortcut: "⌘⇧R", display: .agentRadar), pageID: "page1")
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
