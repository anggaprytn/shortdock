import Foundation

enum ActionKind: String, Codable, CaseIterable, Identifiable {
    case none
    case shortcut
    case launchApp
    case shellCommand
    case systemMediaKey
    case previousPage
    case nextPage
    case pageNavigation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "No action"
        case .shortcut: return "Keyboard shortcut"
        case .launchApp: return "Open an app"
        case .shellCommand: return "Run a shell command"
        case .systemMediaKey: return "Preset action"
        case .previousPage: return "Previous page"
        case .nextPage: return "Next page"
        case .pageNavigation: return "Activate its page"
        }
    }
}

enum SystemMediaKeyAction: String, Codable, CaseIterable, Identifiable {
    case previousTrack
    case playPause
    case nextTrack
    case volumeDown
    case toggleMute
    case volumeUp

    var id: String { rawValue }

    var isVolumeAction: Bool {
        switch self {
        case .volumeDown, .toggleMute, .volumeUp: return true
        case .previousTrack, .playPause, .nextTrack: return false
        }
    }

    var title: String {
        switch self {
        case .previousTrack: return "Previous track"
        case .playPause: return "Play / pause"
        case .nextTrack: return "Next track"
        case .volumeDown: return "Volume down"
        case .toggleMute: return "Mute / unmute"
        case .volumeUp: return "Volume up"
        }
    }

}

enum RotaryPreset: String, Codable, CaseIterable, Identifiable {
    case custom
    case spotify
    case systemVolume
    case workspaceNavigation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom: return "Custom"
        case .spotify: return "Spotify"
        case .systemVolume: return "System Volume"
        case .workspaceNavigation: return "Workspace Navigation"
        }
    }
}

enum DisplayKind: String, Codable, CaseIterable, Identifiable {
    case staticArtwork
    case agentRadar
    case tokensToday
    case systemStats
    case network
    case customLiveTile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .staticArtwork: return "Static artwork"
        case .agentRadar: return "Agent Radar"
        case .tokensToday: return "Tokens Today"
        case .systemStats: return "System Stats"
        case .network: return "Network"
        case .customLiveTile: return "Custom Live Tile"
        }
    }
}

struct NetworkLiveTileConfiguration: Codable, Equatable, Hashable {
    static let defaultProbeHost = "1.1.1.1"
    static let probePort = 443
    static let maximumProbeHostCharacters = 253

    var probeHost: String

    static var defaults: NetworkLiveTileConfiguration { NetworkLiveTileConfiguration() }

    init(probeHost: String = Self.defaultProbeHost) {
        self.probeHost = Self.normalized(probeHost)
    }

    mutating func setProbeHost(_ host: String) {
        probeHost = Self.normalized(host)
    }

    private enum CodingKeys: String, CodingKey {
        case probeHost
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(probeHost: (try? values.decode(String.self, forKey: .probeHost)) ?? Self.defaultProbeHost)
    }

    private static func normalized(_ host: String) -> String {
        String(host.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maximumProbeHostCharacters))
    }
}

enum SystemStatsMetric: String, Codable, CaseIterable, Identifiable, Hashable {
    case cpu
    case ram
    case ssd

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .ram: return "RAM"
        case .ssd: return "SSD"
        }
    }
}

enum SystemStatsSemanticColor: String, Codable, CaseIterable, Identifiable, Hashable {
    case amber
    case orange
    case yellow
    case red
    case magenta
    case blue
    case green

    var id: String { rawValue }

    var title: String { rawValue.capitalized }
}

struct SystemStatsConfiguration: Codable, Equatable, Hashable {
    static let defaultWarningThresholdPercent = 80
    static let defaultCriticalThresholdPercent = 90

    var metrics: Set<SystemStatsMetric>
    var semanticColorsEnabled: Bool
    var warningThresholdPercent: Int
    var criticalThresholdPercent: Int
    var warningColor: SystemStatsSemanticColor
    var criticalColor: SystemStatsSemanticColor

    static var defaults: SystemStatsConfiguration { SystemStatsConfiguration() }

    init(
        metrics: Set<SystemStatsMetric> = Set(SystemStatsMetric.allCases),
        semanticColorsEnabled: Bool = false,
        warningThresholdPercent: Int = Self.defaultWarningThresholdPercent,
        criticalThresholdPercent: Int = Self.defaultCriticalThresholdPercent,
        warningColor: SystemStatsSemanticColor = .amber,
        criticalColor: SystemStatsSemanticColor = .red
    ) {
        self.metrics = metrics.isEmpty ? [.cpu] : metrics
        self.semanticColorsEnabled = semanticColorsEnabled
        self.warningThresholdPercent = min(99, max(1, warningThresholdPercent))
        self.criticalThresholdPercent = min(100, max(self.warningThresholdPercent + 1, criticalThresholdPercent))
        self.warningColor = warningColor
        self.criticalColor = criticalColor
    }

    private enum CodingKeys: String, CodingKey {
        case metrics, semanticColorsEnabled, warningThresholdPercent, criticalThresholdPercent
        case warningColor, criticalColor
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            metrics: (try? values.decode(Set<SystemStatsMetric>.self, forKey: .metrics)) ?? Set(SystemStatsMetric.allCases),
            semanticColorsEnabled: (try? values.decode(Bool.self, forKey: .semanticColorsEnabled)) ?? false,
            warningThresholdPercent: (try? values.decode(Int.self, forKey: .warningThresholdPercent)) ?? Self.defaultWarningThresholdPercent,
            criticalThresholdPercent: (try? values.decode(Int.self, forKey: .criticalThresholdPercent)) ?? Self.defaultCriticalThresholdPercent,
            warningColor: (try? values.decode(SystemStatsSemanticColor.self, forKey: .warningColor)) ?? .amber,
            criticalColor: (try? values.decode(SystemStatsSemanticColor.self, forKey: .criticalColor)) ?? .red
        )
    }

    mutating func setWarningThreshold(_ value: Int) {
        warningThresholdPercent = min(99, max(1, value))
        criticalThresholdPercent = max(criticalThresholdPercent, warningThresholdPercent + 1)
    }

    mutating func setCriticalThreshold(_ value: Int) {
        criticalThresholdPercent = min(100, max(warningThresholdPercent + 1, value))
    }
}

struct CustomLiveTileConfiguration: Codable, Equatable, Hashable {
    static let minimumRefreshIntervalSeconds = 10
    static let maximumRefreshIntervalSeconds = 3_600
    static let defaultRefreshIntervalSeconds = 60
    static let maximumCommandCharacters = 4_096

    var command: String
    var refreshIntervalSeconds: Int

    init(command: String = "", refreshIntervalSeconds: Int = Self.defaultRefreshIntervalSeconds) {
        self.command = command
        self.refreshIntervalSeconds = min(
            Self.maximumRefreshIntervalSeconds,
            max(Self.minimumRefreshIntervalSeconds, refreshIntervalSeconds)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case command, refreshIntervalSeconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            command: (try? values.decode(String.self, forKey: .command)) ?? "",
            refreshIntervalSeconds: (try? values.decode(Int.self, forKey: .refreshIntervalSeconds))
                ?? Self.defaultRefreshIntervalSeconds
        )
    }
}

struct ControlProfile: Codable, Equatable, Identifiable {
    var id: String
    var title: String = ""
    var action: ActionKind = .none
    var shortcut: String = "⌘K"
    var appPath: String = ""
    var shellCommand: String = ""
    var shellTimeoutSeconds: Int? = nil
    var systemMediaKey: SystemMediaKeyAction = .playPause
    var iconFilename: String? = nil
    var display: DisplayKind = .staticArtwork
    var systemStats = SystemStatsConfiguration.defaults
    var network = NetworkLiveTileConfiguration.defaults
    var customLiveTile = CustomLiveTileConfiguration()

    private enum CodingKeys: String, CodingKey {
        case id, title, action, shortcut, appPath, shellCommand, shellTimeoutSeconds, systemMediaKey, iconFilename
        case display, systemStats, network, customLiveTile
        // Read-only aliases used by profiles saved before display selection was unified.
        case agentRadarEnabled, liveTile
    }

    init(
        id: String,
        title: String = "",
        action: ActionKind = .none,
        shortcut: String = "⌘K",
        appPath: String = "",
        shellCommand: String = "",
        shellTimeoutSeconds: Int? = nil,
        systemMediaKey: SystemMediaKeyAction = .playPause,
        iconFilename: String? = nil,
        display: DisplayKind = .staticArtwork,
        systemStats: SystemStatsConfiguration = .defaults,
        network: NetworkLiveTileConfiguration = .defaults,
        customLiveTile: CustomLiveTileConfiguration = CustomLiveTileConfiguration()
    ) {
        self.id = id
        self.title = title
        self.action = action
        self.shortcut = shortcut
        self.appPath = appPath
        self.shellCommand = shellCommand
        self.shellTimeoutSeconds = shellTimeoutSeconds
        self.systemMediaKey = systemMediaKey
        self.iconFilename = iconFilename
        self.display = display
        self.systemStats = systemStats
        self.network = network
        self.customLiveTile = customLiveTile
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
        action = try values.decodeIfPresent(ActionKind.self, forKey: .action) ?? .none
        shortcut = try values.decodeIfPresent(String.self, forKey: .shortcut) ?? "⌘K"
        appPath = try values.decodeIfPresent(String.self, forKey: .appPath) ?? ""
        shellCommand = try values.decodeIfPresent(String.self, forKey: .shellCommand) ?? ""
        shellTimeoutSeconds = try values.decodeIfPresent(Int.self, forKey: .shellTimeoutSeconds)
        systemMediaKey = try values.decodeIfPresent(SystemMediaKeyAction.self, forKey: .systemMediaKey) ?? .playPause
        iconFilename = try values.decodeIfPresent(String.self, forKey: .iconFilename)
        systemStats = (try? values.decode(SystemStatsConfiguration.self, forKey: .systemStats))
            ?? .defaults
        network = (try? values.decode(NetworkLiveTileConfiguration.self, forKey: .network))
            ?? .defaults
        customLiveTile = (try? values.decode(CustomLiveTileConfiguration.self, forKey: .customLiveTile))
            ?? CustomLiveTileConfiguration()

        let savedDisplay = (try? values.decodeIfPresent(DisplayKind.self, forKey: .display)) ?? nil
        if let savedDisplay {
            display = savedDisplay
        } else {
            let legacyLiveTile = (try? values.decodeIfPresent(String.self, forKey: .liveTile)) ?? nil
            let legacyAgentRadar = (try? values.decodeIfPresent(Bool.self, forKey: .agentRadarEnabled)) ?? false
            // Older code rendered Tokens Today before Agent Radar when both flags
            // were set, so retain that precedence for malformed or hand-edited files.
            if legacyLiveTile == "tokensToday" {
                display = .tokensToday
            } else if legacyAgentRadar {
                display = .agentRadar
            } else {
                display = .staticArtwork
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(title, forKey: .title)
        try values.encode(action, forKey: .action)
        try values.encode(shortcut, forKey: .shortcut)
        try values.encode(appPath, forKey: .appPath)
        try values.encode(shellCommand, forKey: .shellCommand)
        try values.encodeIfPresent(shellTimeoutSeconds, forKey: .shellTimeoutSeconds)
        if action == .systemMediaKey { try values.encode(systemMediaKey, forKey: .systemMediaKey) }
        try values.encodeIfPresent(iconFilename, forKey: .iconFilename)
        try values.encode(display, forKey: .display)
        if systemStats != .defaults {
            try values.encode(systemStats, forKey: .systemStats)
        }
        if network != .defaults {
            try values.encode(network, forKey: .network)
        }
        if customLiveTile != CustomLiveTileConfiguration() {
            try values.encode(customLiveTile, forKey: .customLiveTile)
        }
    }
}

struct LCDArtworkSlot: Hashable {
    let profileID: String
    let pageID: String
    let keyID: String
}

struct PadPage: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var controls: [String: ControlProfile]

    init(id: String, name: String, controls: [String: ControlProfile] = [:]) {
        self.id = id
        self.name = name
        var complete = controls
        for key in 1...6 {
            let keyID = "key\(key)"
            if complete[keyID] == nil { complete[keyID] = ControlProfile(id: keyID) }
        }
        self.controls = complete.filter { Self.isLCDKey($0.key) }
    }

    func control(_ id: String) -> ControlProfile {
        controls[id] ?? ControlProfile(id: id)
    }

    static func isLCDKey(_ id: String) -> Bool {
        guard id.hasPrefix("key"), let number = Int(id.dropFirst(3)) else { return false }
        return (1...6).contains(number)
    }
}

struct PadProfile: Codable, Equatable, Identifiable {
    private static let workspaceNavigationScripts: [String: String] = [
        "CCW": "tell application \"System Events\" to key code 123 using control down",
        "Press": "tell application \"System Events\" to key code 126 using control down",
        "CW": "tell application \"System Events\" to key code 124 using control down",
    ]

    var name: String
    var brightness: Int
    var controls: [String: ControlProfile]
    var pages: [PadPage]
    var activePageID: String
    var rotaryPresets: [String: RotaryPreset]
    var systemVolumeFeedback: SystemVolumeFeedbackConfiguration

    private enum CodingKeys: String, CodingKey {
        case name, brightness, controls, pages, activePageID, rotaryPresets, systemVolumeFeedback
    }

    var id: String { name }

    static let pageIDs = ["page1", "page2", "page3"]

    init(
        name: String,
        brightness: Int,
        controls: [String: ControlProfile],
        pages: [PadPage]? = nil,
        activePageID: String? = nil,
        rotaryPresets: [String: RotaryPreset] = [:],
        systemVolumeFeedback: SystemVolumeFeedbackConfiguration = SystemVolumeFeedbackConfiguration()
    ) {
        self.name = name
        self.brightness = brightness

        let legacyKeys = controls.filter { PadPage.isLCDKey($0.key) }
        let sourcePages: [PadPage]
        if let pages, !pages.isEmpty {
            sourcePages = pages
        } else {
            sourcePages = [PadPage(id: "page1", name: "Page 1", controls: legacyKeys)]
        }
        let fixedPages = (0..<3).map { index in
            let source = sourcePages.indices.contains(index) ? sourcePages[index] : nil
            let sourceID = source?.id ?? ""
            let sourceName = source?.name ?? ""
            return PadPage(
                id: sourceID.isEmpty ? Self.pageIDs[index] : sourceID,
                name: sourceName.isEmpty ? "Page \(index + 1)" : sourceName,
                controls: source?.controls ?? [:]
            )
        }
        self.pages = fixedPages + Array(sourcePages.dropFirst(3))
        self.controls = controls.filter { !PadPage.isLCDKey($0.key) }
        self.rotaryPresets = Dictionary(uniqueKeysWithValues: (1...3).map { knob in
            let key = Self.rotaryPresetKey(for: knob)
            return (key, rotaryPresets[key] ?? .custom)
        })
        self.systemVolumeFeedback = systemVolumeFeedback

        if let activePageID, let oldIndex = sourcePages.firstIndex(where: { $0.id == activePageID }), oldIndex < 3 {
            self.activePageID = self.pages[oldIndex].id
        } else if let activePageID, fixedPages.contains(where: { $0.id == activePageID }) {
            self.activePageID = activePageID
        } else {
            self.activePageID = fixedPages[0].id
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let name = try values.decode(String.self, forKey: .name)
        let brightness = try values.decodeIfPresent(Int.self, forKey: .brightness) ?? 50
        let controls = try values.decodeIfPresent([String: ControlProfile].self, forKey: .controls) ?? [:]
        let pages = try values.decodeIfPresent([PadPage].self, forKey: .pages)
        let activePageID = try values.decodeIfPresent(String.self, forKey: .activePageID)
        let rotaryPresets = try values.decodeIfPresent([String: RotaryPreset].self, forKey: .rotaryPresets) ?? [:]
        let systemVolumeFeedback = (try? values.decode(SystemVolumeFeedbackConfiguration.self, forKey: .systemVolumeFeedback))
            ?? SystemVolumeFeedbackConfiguration()
        self.init(
            name: name,
            brightness: brightness,
            controls: controls,
            pages: pages,
            activePageID: activePageID,
            rotaryPresets: rotaryPresets,
            systemVolumeFeedback: systemVolumeFeedback
        )
    }

    static func workspaceNavigationShellCommand(for direction: String) -> String? {
        guard let script = workspaceNavigationScripts[direction] else { return nil }
        return "osascript -e '\(script)'"
    }

    static func workspaceNavigationAppleScriptSource(from shellCommand: String) -> String? {
        workspaceNavigationScripts.first { workspaceNavigationShellCommand(for: $0.key) == shellCommand }?.value
    }

    @discardableResult
    mutating func migrateWorkspaceNavigationPresetMappings() -> Bool {
        let legacyShortcuts = ["CCW": "⌃←", "Press": "⌃↑", "CW": "⌃→"]
        var changed = false

        for knob in 1...3 where rotaryPreset(forKnob: knob) == .workspaceNavigation {
            for (direction, shortcut) in legacyShortcuts {
                let id = "knob\(knob)\(direction)"
                guard var control = controls[id],
                      control.action == .shortcut,
                      control.shortcut == shortcut,
                      let command = Self.workspaceNavigationShellCommand(for: direction) else { continue }
                control.action = .shellCommand
                control.shellCommand = command
                controls[id] = control
                changed = true
            }

            let mappingsMigrated = legacyShortcuts.keys.allSatisfy { direction in
                let control = self.control("knob\(knob)\(direction)")
                guard let expectedCommand = Self.workspaceNavigationShellCommand(for: direction) else { return false }
                return control.action == .shellCommand
                    && control.shellCommand == expectedCommand
            }
            if !mappingsMigrated {
                rotaryPresets[Self.rotaryPresetKey(for: knob)] = .custom
                changed = true
            }
        }

        return changed
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(name, forKey: .name)
        try values.encode(brightness, forKey: .brightness)
        try values.encode(controls, forKey: .controls)
        try values.encode(pages, forKey: .pages)
        try values.encode(activePageID, forKey: .activePageID)
        try values.encode(rotaryPresets, forKey: .rotaryPresets)
        if systemVolumeFeedback != SystemVolumeFeedbackConfiguration() {
            try values.encode(systemVolumeFeedback, forKey: .systemVolumeFeedback)
        }
    }

    var activePage: PadPage {
        visiblePages.first(where: { $0.id == activePageID }) ?? visiblePages[0]
    }

    var visiblePages: [PadPage] { Array(pages.prefix(3)) }

    @discardableResult
    mutating func selectPage(_ pageID: String) -> Bool {
        guard visiblePages.contains(where: { $0.id == pageID }), activePageID != pageID else { return false }
        activePageID = pageID
        return true
    }

    @discardableResult
    mutating func movePage(by offset: Int) -> Bool {
        let pages = visiblePages
        guard pages.count > 1,
              let currentIndex = pages.firstIndex(where: { $0.id == activePageID }) else { return false }
        let nextIndex = (currentIndex + offset % pages.count + pages.count) % pages.count
        return selectPage(pages[nextIndex].id)
    }

    static func starter(named name: String = "Default") -> PadProfile {
        var controls: [String: ControlProfile] = [:]
        for button in 7...9 {
            let id = "button\(button)"
            controls[id] = ControlProfile(id: id)
        }
        controls["button7"]?.action = .pageNavigation
        controls["button8"]?.action = .pageNavigation
        controls["button9"]?.action = .pageNavigation
        for knob in 1...3 {
            for suffix in ["Press", "CW", "CCW"] {
                let id = "knob\(knob)\(suffix)"
                controls[id] = ControlProfile(id: id)
            }
        }
        let pages = Self.pageIDs.enumerated().map { index, id in
            PadPage(id: id, name: "Page \(index + 1)")
        }
        return PadProfile(name: name, brightness: 50, controls: controls, pages: pages)
    }

    func control(_ id: String, pageID: String? = nil) -> ControlProfile {
        if PadPage.isLCDKey(id) {
            let selectedPageID = pageID ?? activePageID
            return pages.first(where: { $0.id == selectedPageID })?.control(id) ?? ControlProfile(id: id)
        }
        return controls[id] ?? ControlProfile(id: id)
    }

    mutating func setControl(_ control: ControlProfile, pageID: String? = nil) {
        if PadPage.isLCDKey(control.id) {
            let selectedPageID = pageID ?? activePageID
            guard let index = pages.firstIndex(where: { $0.id == selectedPageID }) else { return }
            pages[index].controls[control.id] = control
        } else {
            let previous = controls[control.id] ?? ControlProfile(id: control.id)
            controls[control.id] = control
            if Self.rotaryActionChanged(previous, control),
               let knob = Self.knobNumber(forControlID: control.id) {
                rotaryPresets[Self.rotaryPresetKey(for: knob)] = .custom
            }
        }
    }

    func rotaryPreset(forKnob knob: Int) -> RotaryPreset {
        rotaryPresets[Self.rotaryPresetKey(for: knob)] ?? .custom
    }

    mutating func setRotaryPreset(_ preset: RotaryPreset, forKnob knob: Int) {
        guard (1...3).contains(knob) else { return }
        rotaryPresets[Self.rotaryPresetKey(for: knob)] = preset
    }

    mutating func applyRotaryPreset(_ preset: RotaryPreset, toKnob knob: Int) {
        guard (1...3).contains(knob) else { return }
        guard preset != .custom else {
            setRotaryPreset(.custom, forKnob: knob)
            return
        }

        let mappings: [(String, ActionKind, String?, SystemMediaKeyAction?)]
        switch preset {
        case .custom:
            return
        case .spotify:
            mappings = [
                ("CCW", .systemMediaKey, nil, .previousTrack),
                ("Press", .systemMediaKey, nil, .playPause),
                ("CW", .systemMediaKey, nil, .nextTrack),
            ]
        case .systemVolume:
            mappings = [
                ("CCW", .systemMediaKey, nil, .volumeDown),
                ("Press", .systemMediaKey, nil, .toggleMute),
                ("CW", .systemMediaKey, nil, .volumeUp),
            ]
        case .workspaceNavigation:
            mappings = [
                ("CCW", .shellCommand, nil, nil),
                ("Press", .shellCommand, nil, nil),
                ("CW", .shellCommand, nil, nil),
            ]
        }

        for (direction, action, shortcut, mediaKey) in mappings {
            let id = "knob\(knob)\(direction)"
            var control = self.control(id)
            control.action = action
            if let shortcut { control.shortcut = shortcut }
            if let mediaKey { control.systemMediaKey = mediaKey }
            if preset == .workspaceNavigation,
               let shellCommand = Self.workspaceNavigationShellCommand(for: direction) {
                control.shellCommand = shellCommand
            }
            setControl(control)
        }
        setRotaryPreset(preset, forKnob: knob)
    }

    mutating func applyRecommendedRotarySetup() {
        applyRotaryPreset(.spotify, toKnob: 1)
        applyRotaryPreset(.systemVolume, toKnob: 2)
        applyRotaryPreset(.workspaceNavigation, toKnob: 3)
    }

    static func knobNumber(forControlID id: String) -> Int? {
        guard id.hasPrefix("knob"),
              let number = Int(id.dropFirst(4).prefix(while: \.isNumber)),
              (1...3).contains(number) else { return nil }
        return number
    }

    private static func rotaryPresetKey(for knob: Int) -> String { "knob\(knob)" }

    private static func rotaryActionChanged(_ lhs: ControlProfile, _ rhs: ControlProfile) -> Bool {
        lhs.action != rhs.action
            || lhs.shortcut != rhs.shortcut
            || lhs.appPath != rhs.appPath
            || lhs.shellCommand != rhs.shellCommand
            || lhs.shellTimeoutSeconds != rhs.shellTimeoutSeconds
            || lhs.systemMediaKey != rhs.systemMediaKey
    }

    func pageID(for controlID: String, action: ActionKind) -> String? {
        guard action == .pageNavigation else { return nil }
        switch controlID {
        case "button7": return visiblePages[0].id
        case "button8": return visiblePages[1].id
        case "button9": return visiblePages[2].id
        default: return nil
        }
    }
}

final class ProfileStore {
    private let rootURL: URL
    private let profilesURL: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        rootURL = support.appendingPathComponent("ShortDock", isDirectory: true)
        profilesURL = rootURL.appendingPathComponent("Profiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: profilesURL, withIntermediateDirectories: true)
    }

    func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: profilesURL, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func load(named name: String) -> PadProfile? {
        guard let data = try? Data(contentsOf: profileURL(for: name)),
              var profile = try? JSONDecoder().decode(PadProfile.self, from: data) else {
            return nil
        }
        if profile.migrateWorkspaceNavigationPresetMappings() {
            try? save(profile)
        }
        return profile
    }

    func save(_ profile: PadProfile) throws {
        try FileManager.default.createDirectory(at: profilesURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)
        try data.write(to: profileURL(for: profile.name), options: .atomic)
    }

    func create(named requestedName: String) -> PadProfile {
        let base = requestedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Profile" : requestedName
        let existing = Set(names().map { $0.lowercased() })
        var name = base
        var suffix = 2
        while existing.contains(name.lowercased()) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        let profile = PadProfile.starter(named: name)
        try? save(profile)
        return profile
    }

    func copyIcon(from sourceURL: URL, profileName: String, pageID: String, controlID: String) throws -> String {
        let assetsDirectory = pageDirectory(profileName: profileName, pageID: pageID)
            .appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.isEmpty ? "img" : sourceURL.pathExtension.lowercased()
        let filename = "\(safeComponent(controlID))-\(UUID().uuidString.prefix(8)).\(ext)"
        let destination = assetsDirectory.appendingPathComponent(filename)
        let didStartScope = sourceURL.startAccessingSecurityScopedResource()
        defer { if didStartScope { sourceURL.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return filename
    }

    func iconURL(profileName: String, pageID: String, filename: String?) -> URL? {
        guard let filename, !filename.contains("/"), !filename.contains("\\") else { return nil }
        let pageURL = pageDirectory(profileName: profileName, pageID: pageID)
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: pageURL.path) { return pageURL }

        // Older profiles kept key artwork in the profile-level assets folder.
        let legacyURL = directoryURL(for: profileName)
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: legacyURL.path) ? legacyURL : nil
    }

    private func profileURL(for name: String) -> URL {
        profilesURL.appendingPathComponent(safeComponent(name)).appendingPathExtension("json")
    }

    private func directoryURL(for name: String) -> URL {
        profilesURL.appendingPathComponent(safeComponent(name), isDirectory: true)
    }

    private func pageDirectory(profileName: String, pageID: String) -> URL {
        directoryURL(for: profileName)
            .appendingPathComponent("pages", isDirectory: true)
            .appendingPathComponent(safeComponent(pageID), isDirectory: true)
    }

    private func safeComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Profile" : cleaned
    }
}
