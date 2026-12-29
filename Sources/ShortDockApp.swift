import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum InterfaceAppearance: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "System"
        }
    }

    var symbol: String {
        switch self {
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

#if !SHORTDOCK_UI_REVIEW
@main
struct ShortDockApp: App {
    @NSApplicationDelegateAdaptor(ShortDockAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("ShortDock", id: "main") {
            MainView(model: model)
                .frame(minWidth: 960, minHeight: 680)
        }
        .defaultSize(width: 1160, height: 800)

        Window("Activity", id: "activity") {
            ActivityView(model: model)
                .frame(minWidth: 560, minHeight: 500)
        }
        .defaultSize(width: 660, height: 580)

        MenuBarExtra("ShortDock", systemImage: "square.grid.3x2.fill") {
            MenuBarStatusView(device: model.device)
        }
        .menuBarExtraStyle(.menu)
    }
}

final class ShortDockAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
#endif

@MainActor
struct MainView: View {
    @ObservedObject var model: AppModel
    @State private var shellSettingsExpanded: Bool
    @Environment(\.openWindow) private var openWindow
    @AppStorage("ShortDock.appearance") private var appearanceValue = InterfaceAppearance.dark.rawValue

    @State private var showingIconImporter = false
    @State private var showingNewProfile = false
    @State private var newProfileName = "Profile"
    @State private var pendingArtworkSlot: LCDArtworkSlot?
    @State private var customLiveTileCommandDraft = ""
    @State private var customLiveTileDraftSlot = ""
    @State private var networkProbeHostDraft = ""
    @State private var networkProbeHostDraftSlot = ""
    @State private var showingConnections = false

    init(model: AppModel, initialShellSettingsExpanded: Bool = false) {
        _model = ObservedObject(wrappedValue: model)
        _shellSettingsExpanded = State(initialValue: initialShellSettingsExpanded)
    }

    private var appearance: InterfaceAppearance {
        InterfaceAppearance(rawValue: appearanceValue) ?? .dark
    }

    private var selected: ControlProfile { model.control(model.selectedControlID) }
    private var selectedIsLCD: Bool { PadPage.isLCDKey(model.selectedControlID) }
    private var selectedKnobNumber: Int? { PadProfile.knobNumber(forControlID: model.selectedControlID) }

    private var shellEditorHeight: CGFloat {
        let commandLines = selected.shellCommand.components(separatedBy: .newlines)
        let displayLines = commandLines.reduce(0) { total, line in
            total + max(1, Int(ceil(Double(line.count) / 48)))
        }
        return min(132, max(48, CGFloat(displayLines) * 17 + 18))
    }

    private var availableActionKinds: [ActionKind] {
        ActionKind.allCases.filter { kind in
            if kind == .pageNavigation { return model.selectedControlID.hasPrefix("button") }
            if kind == .previousPage || kind == .nextPage { return selected.action == kind }
            return true
        }
    }

    private var configuredIconImage: NSImage? {
        guard selectedIsLCD, let iconURL = model.iconURL(for: model.selectedControlID) else { return nil }
        return NSImage(contentsOf: iconURL)
    }

    private var selectedPageNavigationDescription: String {
        guard let pageID = model.profile.pageID(for: model.selectedControlID, action: selected.action),
              let index = model.profile.visiblePages.firstIndex(where: { $0.id == pageID }) else {
            return "This button keeps its configured action."
        }
        let page = model.profile.visiblePages[index]
        let pageName = page.name.isEmpty ? "Page \(index + 1)" : page.name
        return "B\(Int(model.selectedControlID.dropFirst(6)) ?? 7) activates \(pageName)."
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if let issue = model.configurationIssue {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(issue)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        model.configurationIssue = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss configuration warning")
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .padding(.top, 10)
            }
            if model.importedLiveTileCommandsPaused {
                HStack(spacing: 8) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Imported custom Live Tile commands are paused.")
                        .font(.callout)
                    Spacer()
                    Button("Start visible tile commands") {
                        model.resumeImportedLiveTileCommands()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .padding(.top, 8)
            }
            Divider().padding(.top, 15)

            GeometryReader { geometry in
                let usableWidth = max(0, geometry.size.width - 18)
                let inspectorWidth = min(max(usableWidth * 0.4, 350), 440)
                let deviceWidth = max(0, usableWidth - inspectorWidth)
                HStack(alignment: .top, spacing: 18) {
                    devicePanel(width: deviceWidth, height: geometry.size.height)
                        .frame(width: deviceWidth, height: geometry.size.height, alignment: .topLeading)

                    ScrollView {
                        editorPanel
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .scrollIndicators(.automatic)
                    .frame(width: inspectorWidth, height: geometry.size.height)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor).opacity(0.65))
                            .frame(width: 1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 15)
            }

            Divider().padding(.top, 12)
            HStack(spacing: 8) {
                Circle()
                    .fill(model.hasConfiguredKeyboardShortcuts
                          ? (model.inputPermissionStatus.canPostEvents ? Color.green : Color.orange)
                          : (model.device.isConnected ? Color.green : Color.secondary.opacity(0.8)))
                    .frame(width: 7, height: 7)
                Text(model.hasConfiguredKeyboardShortcuts
                     ? (model.inputPermissionStatus.canPostEvents
                        ? "Keyboard shortcuts ready"
                        : model.inputPermissionStatus.eventPostingFailureMessage)
                     : model.activity)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.hasConfiguredKeyboardShortcuts && !model.inputPermissionStatus.canPostEvents {
                    Button("Open Accessibility settings") { model.openAccessibilitySettings() }
                        .buttonStyle(.link)
                }
            }
            .padding(.top, 10)
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(appearance.colorScheme)
        .fileImporter(isPresented: $showingIconImporter, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first, let slot = pendingArtworkSlot {
                    model.importIcon(from: url, for: slot)
                }
                pendingArtworkSlot = nil
            case .failure(let error):
                model.activity = "Image selection failed: \(error.localizedDescription)"
                pendingArtworkSlot = nil
            }
        }
        .sheet(item: $model.backupImportPreview) { preview in
            PortableBackupImportSheet(
                preview: preview,
                onCancel: model.cancelConfigurationBackupImport,
                onConfirm: model.confirmConfigurationBackupImport
            )
        }
        .alert("Create a profile", isPresented: $showingNewProfile) {
            TextField("Profile name", text: $newProfileName)
            Button("Create") { model.createProfile(named: newProfileName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Profiles are stored in Application Support/ShortDock.")
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)

            Text("ShortDock")
                .font(.title3.weight(.semibold))
                .tracking(-0.35)

            Spacer(minLength: 10)
            profileChooser
            DeviceConnectionBadge(device: model.device)

            Button {
                openWindow(id: "activity")
            } label: {
                Label("Activity", systemImage: "waveform.path")
            }
            .help("Open device events and Agent Radar diagnostics")

            Button {
                showingConnections = true
            } label: {
                Label("Connections", systemImage: "link")
            }
            .sheet(isPresented: $showingConnections) {
                ExternalConnectionsView(model: model)
                    .frame(width: 640, height: 610)
            }
            .help("Manage authenticated Live Tile connections")

            AppearanceMenu(selection: Binding(
                get: { appearanceValue },
                set: { model.setAppearancePreference($0) }
            ))

            DeviceConnectionButton(device: model.device, title: "Sync page") {
                model.syncConfiguredImages()
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)

            if model.shellCommandRunning {
                Button(role: .destructive) {
                    model.cancelShellCommand()
                } label: {
                    Label("Stop command", systemImage: "stop.fill")
                }
            }
        }
    }

    private func devicePanel(width: CGFloat, height: CGFloat) -> some View {
        let tileSide = min(
            210,
            min(max(72, (width - 58) / 3), max(72, (height - 356) / 2))
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Mirabox N3")
                    .font(.title2.weight(.semibold))
                    .tracking(-0.4)
            }

            pageTabs

            VStack(alignment: .leading, spacing: 9) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(tileSide), spacing: 8), count: 3), spacing: 7) {
                    ForEach(1...6, id: \.self) { key in
                        let id = "key\(key)"
                        let control = model.control(id)
                        ControlTile(
                            index: key,
                            title: control.title,
                            iconURL: model.iconURL(for: id),
                            isSelected: model.selectedControlID == id,
                            agentRadarImage: model.agentRadarPreview,
                            showsAgentRadar: control.display == .agentRadar && model.agentRadarHasActivity,
                            liveTileImage: model.liveTilePreview(for: control),
                            showsLiveTile: model.liveTileSourceKey(for: control) != nil
                                || model.isGlobalCoolifyOverlayVisible(for: control),
                            side: tileSide
                        ) {
                            model.selectControl(id)
                        }
                    }
                }

                Divider()

                HStack(spacing: 7) {
                    ForEach(7...9, id: \.self) { button in
                        let id = "button\(button)"
                        let control = model.control(id)
                        PhysicalButtonTile(
                            title: "B\(button)",
                            summary: actionSummary(for: id, control: control),
                            isSelected: model.selectedControlID == id
                        ) {
                            model.selectControl(id)
                        }
                    }
                }

                Divider()

                HStack(alignment: .top, spacing: 7) {
                    ForEach(1...3, id: \.self) { knob in
                        KnobPicker(knob: knob, selectedID: model.selectedControlID) {
                            model.selectControl($0)
                        }
                    }
                }
            }
            .padding(11)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("Brightness", systemImage: "sun.max")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text("\(model.profile.brightness)%")
                        .font(.callout.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { Double(model.profile.brightness) },
                    set: { model.setBrightness(Int($0.rounded())) }
                ), in: 0...100, step: 1)
                .tint(.cyan)
            }
            .padding(.horizontal, 2)
            .padding(.top, 1)
        }
    }

    private var pageTabs: some View {
        HStack(spacing: 5) {
            ForEach(0..<model.profile.visiblePages.count, id: \.self) { index in
                let page = model.profile.visiblePages[index]
                PageTab(
                    number: index + 1,
                    name: Binding(
                        get: { model.profile.visiblePages[index].name },
                        set: { model.renamePage(page.id, to: $0) }
                    ),
                    isActive: page.id == model.profile.activePageID
                ) {
                    model.setActivePage(page.id)
                }
            }
        }
        .padding(3)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var editorPanel: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 4) {
                Text(controlName(model.selectedControlID))
                    .font(.title2.weight(.semibold))
                    .tracking(-0.35)
                if selectedIsLCD {
                    Text(model.profile.activePage.name.isEmpty ? "Page \(activePageNumber)" : model.profile.activePage.name)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Global control")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            inspectorSection(title: "Label") {
                TextField("For example: Build", text: Binding(
                    get: { selected.title },
                    set: { value in model.updateControl(model.selectedControlID) { $0.title = value } }
                ))
                .textFieldStyle(.roundedBorder)
            }

            if let knob = selectedKnobNumber {
                rotaryPresetEditor(for: knob)
                if knob == 1 {
                    spotifyRotaryFeedbackEditor
                }
                if model.profile.controls.values.contains(where: { $0.action == .systemMediaKey && $0.systemMediaKey.isVolumeAction }) {
                    systemVolumeFeedbackEditor
                }
            }

            inspectorSection(title: "Action") {
                Picker("Action", selection: Binding(
                    get: { selected.action },
                    set: { value in model.updateControl(model.selectedControlID) { $0.action = value } }
                )) {
                    ForEach(availableActionKinds) { kind in Text(kind.title).tag(kind) }
                }
                .labelsHidden()
                actionEditor
            }

            if selectedIsLCD {
                displayEditor
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .padding(.vertical, 2)
    }

    private func rotaryPresetEditor(for knob: Int) -> some View {
        inspectorSection(title: "Rotary preset") {
            Picker("Preset", selection: Binding(
                get: { model.profile.rotaryPreset(forKnob: knob) },
                set: { model.applyRotaryPreset($0, toKnob: knob) }
            )) {
                ForEach(RotaryPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)

            Button {
                model.applyRecommendedRotarySetup()
            } label: {
                Label("Apply recommended setup", systemImage: "wand.and.stars")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .buttonStyle(.bordered)
            .help("Knob 1: Spotify · Knob 2: System Volume · Knob 3: Workspace Navigation")
            .accessibilityHint("Applies all three recommended rotary presets at once.")
        }
    }

    private var systemVolumeFeedbackEditor: some View {
        inspectorSection(title: "LCD volume feedback") {
            Toggle("Show current volume", isOn: Binding(
                get: { model.profile.systemVolumeFeedback.isEnabled },
                set: { enabled in
                    var configuration = model.profile.systemVolumeFeedback
                    configuration.isEnabled = enabled
                    model.setSystemVolumeFeedback(configuration)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            Picker("Display on", selection: Binding(
                get: { model.profile.systemVolumeFeedback.targetKey },
                set: { key in
                    var configuration = model.profile.systemVolumeFeedback
                    configuration.targetKey = key
                    model.setSystemVolumeFeedback(configuration)
                }
            )) {
                ForEach(1...6, id: \.self) { key in
                    Text("LCD Key \(key)").tag(key)
                }
            }
            .disabled(!model.profile.systemVolumeFeedback.isEnabled)
            .accessibilityHint("Temporarily displays the actual system volume on this key.")
        }
    }

    private var spotifyRotaryFeedbackEditor: some View {
        inspectorSection(title: "Spotify track feedback") {
            Toggle("Show track artwork", isOn: Binding(
                get: { model.profile.spotifyRotaryFeedback.isEnabled },
                set: { enabled in
                    var configuration = model.profile.spotifyRotaryFeedback
                    configuration.isEnabled = enabled
                    model.setSpotifyRotaryFeedback(configuration)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            Picker("Display on", selection: Binding(
                get: { model.profile.spotifyRotaryFeedback.targetKey },
                set: { key in
                    var configuration = model.profile.spotifyRotaryFeedback
                    configuration.targetKey = key
                    model.setSpotifyRotaryFeedback(configuration)
                }
            )) {
                ForEach(1...6, id: \.self) { key in
                    Text("LCD Key \(key)").tag(key)
                }
            }
            .disabled(!model.profile.spotifyRotaryFeedback.isEnabled)

            Stepper(value: Binding(
                get: { model.profile.spotifyRotaryFeedback.durationSeconds },
                set: { seconds in
                    var configuration = model.profile.spotifyRotaryFeedback
                    configuration.durationSeconds = seconds
                    model.setSpotifyRotaryFeedback(configuration)
                }
            ), in: SpotifyRotaryFeedbackConfiguration.allowedDurationSeconds) {
                Text("Duration · \(model.profile.spotifyRotaryFeedback.durationSeconds) seconds")
                    .font(.caption)
            }
            .disabled(!model.profile.spotifyRotaryFeedback.isEnabled)
            .accessibilityHint("Shows confirmed next or previous track artwork for this many seconds.")
        }
    }

    @ViewBuilder
    private func inspectorSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var actionEditor: some View {
        switch selected.action {
        case .none:
            Text("No action assigned.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .shortcut:
            VStack(alignment: .leading, spacing: 8) {
                TextField("⌘⇧4", text: Binding(
                    get: { selected.shortcut },
                    set: { value in model.updateControl(model.selectedControlID) { $0.shortcut = value } }
                ))
                .textFieldStyle(.roundedBorder)
                Text("Requires macOS keyboard event-posting access. This permission is used only by keyboard shortcut actions.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Use ⌘, ⇧, ⌥, or ⌃ with a letter, number, arrow, or F key.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Open Accessibility settings") { model.openAccessibilitySettings() }
                    .buttonStyle(.link)
            }
        case .systemMediaKey:
            VStack(alignment: .leading, spacing: 7) {
                Picker("Preset action", selection: Binding(
                    get: { selected.systemMediaKey },
                    set: { value in model.updateControl(model.selectedControlID) { $0.systemMediaKey = value } }
                )) {
                    ForEach(SystemMediaKeyAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                Text(systemMediaKeyDescription(selected.systemMediaKey))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .launchApp:
            HStack(spacing: 10) {
                Text(selected.appPath.isEmpty ? "No app selected" : URL(fileURLWithPath: selected.appPath).lastPathComponent)
                    .font(.callout)
                    .foregroundStyle(selected.appPath.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 5)
                Button("Choose app…") { chooseApplication() }
            }
        case .shellCommand:
            VStack(alignment: .leading, spacing: 7) {
                TextEditor(text: Binding(
                    get: { selected.shellCommand },
                    set: { value in model.updateControl(model.selectedControlID) { $0.shellCommand = value } }
                ))
                .font(.system(.callout, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(5)
                .frame(height: shellEditorHeight)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                DisclosureGroup("Advanced", isExpanded: $shellSettingsExpanded) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Runs in /bin/zsh as your macOS user while ShortDock is running.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text("Timeout")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Picker("Timeout", selection: Binding(
                                get: { selected.shellTimeoutSeconds ?? 60 },
                                set: { timeout in model.updateControl(model.selectedControlID) { $0.shellTimeoutSeconds = timeout } }
                            )) {
                                Text("15 seconds").tag(15)
                                Text("30 seconds").tag(30)
                                Text("1 minute").tag(60)
                                Text("2 minutes").tag(120)
                                Text("5 minutes").tag(300)
                            }
                            .labelsHidden()
                            .fixedSize()
                            Spacer(minLength: 0)
                        }
                    }
                }
                .font(.callout.weight(.medium))
                .tint(.secondary)
            }
        case .previousPage, .nextPage:
            Text("Changes the active LCD page when this button is pressed.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .pageNavigation:
            Text(selectedPageNavigationDescription)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var displayEditor: some View {
        inspectorSection(title: "Display") {
            Picker("Display", selection: Binding(
                get: { selected.display },
                set: { model.setDisplay($0, for: model.selectedControlID) }
            )) {
                ForEach(DisplayKind.allCases) { display in
                    Text(display.title).tag(display)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)

            switch selected.display {
            case .staticArtwork:
                staticArtworkEditor
            case .spotifyNowPlaying:
                spotifyNowPlayingDisplayEditor
            case .coolifyDeployments:
                coolifyDeploymentsDisplayEditor
            case .agentRadar:
                agentRadarDisplayEditor
            case .tokensToday:
                tokensTodayDisplayEditor
            case .systemStats:
                systemStatsDisplayEditor
            case .network:
                networkDisplayEditor
            case .customLiveTile:
                customLiveTileEditor
            case .analogClock:
                Text("Uses the current system time and local timezone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .calendarDial:
                HStack(alignment: .top, spacing: 10) {
                    if let image = model.liveTilePreview(for: selected) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    Text("Uses the current local date and timezone. It refreshes at midnight and when the system date or timezone changes.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var coolifyDeploymentsDisplayEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            if model.externalConnections.isEmpty {
                Label("Add a Coolify connection to start deployment monitoring.", systemImage: "link.badge.plus")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Manage Connections") { showingConnections = true }
                    .buttonStyle(.bordered)
            } else {
                Picker("Connection", selection: Binding(
                    get: { selected.coolifyConnectionID ?? "" },
                    set: { model.setCoolifyConnection($0.isEmpty ? nil : $0, for: model.selectedControlID) }
                )) {
                    Text("Not configured").tag("")
                    ForEach(model.externalConnections) { connection in
                        Text(connection.name).tag(connection.id)
                    }
                }
                if let connectionID = selected.coolifyConnectionID {
                    Text(model.coolifyConnectionStatusSummary(for: connectionID))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Manage Connections") { showingConnections = true }
                        .buttonStyle(.link)
                } else {
                    Text("Choose a shared connection for this key.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Text("Failures remain visible until this key is pressed. The key keeps its configured action.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var spotifyNowPlayingDisplayEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                if let image = model.liveTilePreview(for: selected) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 62, height: 62)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .accessibilityLabel("Spotify album artwork preview")
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let snapshot = model.spotifyNowPlayingSnapshot,
                       snapshot.state == .playing || snapshot.state == .paused {
                        Text(snapshot.title ?? "Unknown track")
                            .font(.callout.weight(.semibold))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let artist = snapshot.artist, !artist.isEmpty {
                            Text(artist)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        } else {
                            Text("Unknown artist")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        if let album = snapshot.album, !album.isEmpty {
                            Text(album)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Text(model.spotifyNowPlayingSourceSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()
            Text("Static artwork fallback")
                .font(.callout.weight(.medium))
            HStack(alignment: .top, spacing: 12) {
                ConfiguredLCDArtworkPreview(
                    image: configuredIconImage,
                    title: selected.title,
                    isEmpty: selected.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && configuredIconImage == nil
                )
                .frame(width: 62, height: 62)
                .accessibilityLabel("Static Spotify fallback artwork")

                Button("Choose image…") {
                    pendingArtworkSlot = model.artworkSlot(for: model.selectedControlID)
                    showingIconImporter = pendingArtworkSlot != nil
                }
                .buttonStyle(.bordered)
                Spacer(minLength: 0)
            }
            Text("The LCD shows album art while Spotify plays, keeps it while paused, and returns to this artwork when playback stops or art is unavailable.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var staticArtworkEditor: some View {
        HStack(alignment: .top, spacing: 12) {
            ConfiguredLCDArtworkPreview(
                image: configuredIconImage,
                title: selected.title,
                isEmpty: selected.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && configuredIconImage == nil
            )
            .frame(width: 62, height: 62)
            .accessibilityLabel("Static LCD artwork")

            VStack(alignment: .leading, spacing: 7) {
                Button("Choose image…") {
                    pendingArtworkSlot = model.artworkSlot(for: model.selectedControlID)
                    showingIconImporter = pendingArtworkSlot != nil
                }
                .buttonStyle(.bordered)

                DeviceConnectionButton(device: model.device, title: "Upload text art") {
                    model.uploadSelectedArt()
                }
                .buttonStyle(.bordered)
            }
            Spacer(minLength: 0)
        }
    }

    private var agentRadarDisplayEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if model.agentRadarHasActivity {
                        LCDArtworkPreview(image: model.agentRadarPreview, emptyLabel: "Waiting")
                            .accessibilityLabel("Agent Radar LCD preview")
                    } else {
                        ConfiguredLCDArtworkPreview(
                            image: configuredIconImage,
                            title: selected.title,
                            isEmpty: selected.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && configuredIconImage == nil
                        )
                        .accessibilityLabel("Static Agent Radar fallback artwork")
                    }
                }
                .frame(width: 62, height: 62)

                VStack(alignment: .leading, spacing: 5) {
                    Text("Live session state with static artwork fallback")
                        .font(.callout.weight(.medium))
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.agentRadarConnected ? Color.green : Color.secondary)
                            .frame(width: 7, height: 7)
                        Text(model.agentRadarConnected
                            ? "Herdr Core · \(model.agentRadarSessionCount) sessions"
                            : "Waiting for Herdr Core")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if model.agentRadarHiddenSessionCount > 0 {
                        Text("+\(model.agentRadarHiddenSessionCount) hidden")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 2)
                Spacer(minLength: 0)
            }

            if model.agentRadarHasActivity {
                if model.agentRadarHasCompletedResults {
                    Button("Mark visible results reviewed") { model.markVisibleCompletionsReviewed() }
                        .buttonStyle(.link)
                }
                if model.agentRadarHasFailures {
                    Button("Mark visible failures resolved") { model.resolveVisibleFailures() }
                        .buttonStyle(.link)
                }
            }
        }
    }

    private var tokensTodayDisplayEditor: some View {
        liveTilePreviewRow(
            image: model.tokensTodayPreview,
            summary: model.tokensTodaySourceSummary,
            accessibilityLabel: "Tokens Today LCD preview"
        )
    }

    private var systemStatsDisplayEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            liveTilePreviewRow(
                image: model.liveTilePreview(for: selected),
                summary: model.systemStatsSourceSummary,
                accessibilityLabel: "System Stats LCD preview"
            )

            HStack(spacing: 8) {
                Text("Metrics")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ForEach(SystemStatsMetric.allCases) { metric in
                    Toggle(metric.title, isOn: Binding(
                        get: { selected.systemStats.metrics.contains(metric) },
                        set: { enabled in
                            model.updateControl(model.selectedControlID) { control in
                                if enabled {
                                    control.systemStats.metrics.insert(metric)
                                } else if control.systemStats.metrics.count > 1 {
                                    control.systemStats.metrics.remove(metric)
                                }
                            }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                }
                Spacer(minLength: 0)
            }

            Toggle("Color elevated values", isOn: Binding(
                get: { selected.systemStats.semanticColorsEnabled },
                set: { enabled in
                    model.updateControl(model.selectedControlID) { $0.systemStats.semanticColorsEnabled = enabled }
                }
            ))
            .toggleStyle(.checkbox)
            .controlSize(.small)

            if selected.systemStats.semanticColorsEnabled {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("Warn ≥")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Warning threshold", selection: Binding(
                            get: { selected.systemStats.warningThresholdPercent },
                            set: { value in
                                model.updateControl(model.selectedControlID) { $0.systemStats.setWarningThreshold(value) }
                            }
                        )) {
                            ForEach([60, 70, 75, 80, 85, 90, 95], id: \.self) { value in
                                Text("\(value)%").tag(value)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Text("Color")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Warning color", selection: Binding(
                            get: { selected.systemStats.warningColor },
                            set: { value in model.updateControl(model.selectedControlID) { $0.systemStats.warningColor = value } }
                        )) {
                            ForEach(SystemStatsSemanticColor.allCases) { color in
                                Text(color.title).tag(color)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 6) {
                        Text("Critical ≥")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Critical threshold", selection: Binding(
                            get: { selected.systemStats.criticalThresholdPercent },
                            set: { value in
                                model.updateControl(model.selectedControlID) { $0.systemStats.setCriticalThreshold(value) }
                            }
                        )) {
                            let choices = Set([selected.systemStats.criticalThresholdPercent, 80, 85, 90, 95, 100]
                                .filter { $0 > selected.systemStats.warningThresholdPercent })
                            ForEach(choices.sorted(), id: \.self) { value in
                                Text("\(value)%").tag(value)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Text("Color")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Critical color", selection: Binding(
                            get: { selected.systemStats.criticalColor },
                            set: { value in model.updateControl(model.selectedControlID) { $0.systemStats.criticalColor = value } }
                        )) {
                            ForEach(SystemStatsSemanticColor.allCases) { color in
                                Text(color.title).tag(color)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Spacer(minLength: 0)
                    }
                }
            }

            Text("RAM excludes reclaimable file cache; SSD uses Data volume capacity.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var networkDisplayEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("TCP RTT target")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("1.1.1.1", text: networkProbeHostBinding)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 190)
                    .onSubmit(commitNetworkProbeHost)
                Text(":443")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("Apply", action: commitNetworkProbeHost)
                    .disabled(
                        NetworkLiveTileConfiguration(probeHost: networkProbeHostBinding.wrappedValue).probeHost
                            == selected.network.probeHost
                    )
            }

            Text("Measures a TCP connection to this host about every 15 seconds. Upload and download use native macOS interface counters.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            liveTilePreviewRow(
                image: model.liveTilePreview(for: selected),
                summary: model.networkSourceSummary,
                accessibilityLabel: "Network LCD preview"
            )
        }
    }

    private var customLiveTileEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Run a local command that prints one JSON object. Press action stays configured above.")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextEditor(text: customLiveTileCommandBinding)
                .font(.system(.callout, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(5)
                .frame(height: 64)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityLabel("Custom Live Tile command")

            HStack(spacing: 8) {
                Text("Refresh")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Picker("Refresh interval", selection: Binding(
                    get: { selected.customLiveTile.refreshIntervalSeconds },
                    set: { interval in
                        model.updateControl(model.selectedControlID) {
                            $0.customLiveTile.refreshIntervalSeconds = interval
                        }
                    }
                )) {
                    Text("10 sec").tag(10)
                    Text("30 sec").tag(30)
                    Text("1 min").tag(60)
                    Text("5 min").tag(300)
                    Text("15 min").tag(900)
                }
                .labelsHidden()
                .fixedSize()

                Spacer(minLength: 0)
                Button {
                    model.testCustomLiveTile(command: customLiveTileCommandBinding.wrappedValue)
                } label: {
                    if case .running = model.customLiveTileTestState {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Test command")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(customLiveTileCommandBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || model.isCustomLiveTileTestRunning)
            }

            Text("V1 · optional label/status · 8 sec timeout · 4 KB output")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            liveTilePreviewRow(
                image: model.liveTilePreview(for: selected),
                summary: model.customLiveTileSourceSummary,
                accessibilityLabel: "Custom Live Tile LCD preview"
            )
        }
    }

    private func liveTilePreviewRow(image: NSImage?, summary: String, accessibilityLabel: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            LCDArtworkPreview(image: image, emptyLabel: "Unavailable")
                .frame(width: 62, height: 62)
                .accessibilityLabel(accessibilityLabel)

            VStack(alignment: .leading, spacing: 5) {
                Text("Live LCD output")
                    .font(.callout.weight(.medium))
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
            Spacer(minLength: 0)
        }
    }

    private var customLiveTileCommandBinding: Binding<String> {
        let slot = "\(model.profile.id)|\(model.profile.activePageID)|\(model.selectedControlID)"
        return Binding(
            get: {
                customLiveTileDraftSlot == slot
                    ? customLiveTileCommandDraft
                    : selected.customLiveTile.command
            },
            set: { value in
                customLiveTileDraftSlot = slot
                customLiveTileCommandDraft = value
            }
        )
    }

    private var networkProbeHostBinding: Binding<String> {
        let slot = "\(model.profile.id)|\(model.profile.activePageID)|\(model.selectedControlID)"
        return Binding(
            get: {
                networkProbeHostDraftSlot == slot
                    ? networkProbeHostDraft
                    : selected.network.probeHost
            },
            set: { value in
                networkProbeHostDraftSlot = slot
                networkProbeHostDraft = value
            }
        )
    }

    private func commitNetworkProbeHost() {
        let host = NetworkLiveTileConfiguration(probeHost: networkProbeHostBinding.wrappedValue).probeHost
        networkProbeHostDraftSlot = "\(model.profile.id)|\(model.profile.activePageID)|\(model.selectedControlID)"
        networkProbeHostDraft = host
        model.updateControl(model.selectedControlID) { $0.network.setProbeHost(host) }
    }

    private var activePageNumber: Int {
        (model.profile.visiblePages.firstIndex(where: { $0.id == model.profile.activePageID }) ?? 0) + 1
    }

    private func actionSummary(for controlID: String, control: ControlProfile) -> String {
        switch control.action {
        case .none:
            return "No action"
        case .shortcut:
            return control.shortcut.isEmpty ? "Shortcut" : control.shortcut
        case .launchApp:
            return control.appPath.isEmpty ? "Open app" : URL(fileURLWithPath: control.appPath).deletingPathExtension().lastPathComponent
        case .shellCommand:
            let firstLine = control.shellCommand
                .split(whereSeparator: \.isNewline)
                .first
                .map(String.init) ?? ""
            let concise = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
            return concise.isEmpty ? "Command" : String(concise.prefix(16))
        case .systemMediaKey:
            return control.systemMediaKey.title
        case .previousPage:
            return "Previous page"
        case .nextPage:
            return "Next page"
        case .pageNavigation:
            guard let pageID = model.profile.pageID(for: controlID, action: control.action),
                  let index = model.profile.visiblePages.firstIndex(where: { $0.id == pageID }) else {
                return "Page navigation"
            }
            let page = model.profile.visiblePages[index]
            return page.name.isEmpty ? "Page \(index + 1)" : page.name
        }
    }

    private func systemMediaKeyDescription(_ action: SystemMediaKeyAction) -> String {
        switch action {
        case .previousTrack, .playPause, .nextTrack:
            return "Sends Spotify its supported AppleScript playback command. macOS may ask ShortDock for Automation access to Spotify."
        case .volumeDown, .toggleMute, .volumeUp:
            return "Adjusts the default output with Core Audio. Each rotary detent changes 2% of the full range; no desktop HUD is used."
        }
    }

    private func controlName(_ id: String) -> String {
        if id.hasPrefix("key"), let number = Int(id.dropFirst(3)) { return "LCD Key \(number)" }
        if id.hasPrefix("button") { return "Button B\(id.dropFirst(6))" }
        if id.hasSuffix("Press") { return "Knob \(id.dropFirst(4).dropLast(5)) · Press" }
        if id.hasSuffix("CW") { return "Knob \(id.dropFirst(4).dropLast(2)) · CW" }
        if id.hasSuffix("CCW") { return "Knob \(id.dropFirst(4).dropLast(3)) · CCW" }
        return "Control"
    }

    private var profileChooser: some View {
        Menu {
            ForEach(model.profileNames, id: \.self) { name in
                Button {
                    model.loadProfile(name)
                } label: {
                    if name == model.profile.name {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            Divider()
            Button {
                newProfileName = "Profile"
                showingNewProfile = true
            } label: {
                Label("New Profile…", systemImage: "plus")
            }
            Divider()
            Button {
                model.exportConfigurationBackup()
            } label: {
                Label("Export Backup…", systemImage: "square.and.arrow.up")
            }
            Button {
                model.chooseConfigurationBackupToImport()
            } label: {
                Label("Import Backup…", systemImage: "square.and.arrow.down")
            }
        } label: {
            Label(model.profile.name, systemImage: "square.stack.3d.up")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .help("Switch or create a local profile")
        .accessibilityLabel("Profile: \(model.profile.name)")
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.title = "Choose an application"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            model.updateControl(model.selectedControlID) { $0.appPath = url.path }
        }
    }
}

private struct PageTab: View {
    let number: Int
    @Binding var name: String
    let isActive: Bool
    let onSelect: () -> Void

    @FocusState private var isFocused: Bool
    @State private var isHovered = false

    private var title: String {
        name.isEmpty ? "Page \(number)" : name
    }

    private var tabShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
    }

    var body: some View {
        Group {
            if isActive {
                tabSurface(isActive: true, isHovered: isHovered) {
                    TextField("Page \(number)", text: $name)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .focused($isFocused)
                }
                .accessibilityLabel("Page \(number) name, active")
                .accessibilityAddTraits(.isSelected)
            } else {
                Button(action: onSelect) {
                    tabSurface(isActive: false, isHovered: false) {
                        Text(title)
                            .lineLimit(1)
                            .textSelection(.disabled)
                    }
                }
                .buttonStyle(SubtleButtonStyle(isHovered: isHovered, cornerRadius: 7))
                .focused($isFocused)
                .accessibilityLabel("Activate Page \(number): \(title)")
                .accessibilityHint("Switches to this page and synchronizes its LCD keys.")
            }
        }
        .onHover { isHovered = $0 }
    }

    private func tabSurface<Content: View>(
        isActive: Bool,
        isHovered: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .font(.callout.weight(isActive ? .semibold : .medium))
            .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(0.78))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background {
                if isActive {
                    tabShape.fill(Color.accentColor.opacity(0.12))
                }
            }
            .overlay {
                tabShape
                    .fill(Color.primary.opacity(isHovered ? 0.035 : 0))
                    .allowsHitTesting(false)
            }
            .overlay {
                tabShape
                    .stroke(isFocused ? Color.accentColor : .clear, lineWidth: isFocused ? 1.5 : 0)
                    .padding(1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

private struct SubtleButtonStyle: ButtonStyle {
    let isHovered: Bool
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.08 : (isHovered ? 0.035 : 0)))
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

private struct ControlTile: View {
    let index: Int
    let title: String
    let iconURL: URL?
    let isSelected: Bool
    let agentRadarImage: NSImage?
    let showsAgentRadar: Bool
    let liveTileImage: NSImage?
    let showsLiveTile: Bool
    let side: CGFloat
    let onSelect: () -> Void

    @State private var isHovered = false

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasConfiguredArtwork: Bool { !trimmedTitle.isEmpty || iconURL != nil }
    private var caption: String {
        if !trimmedTitle.isEmpty, iconURL != nil { return trimmedTitle }
        return "Key \(index)"
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 6) {
                ZStack {
                    Rectangle().fill(Color.black)

                    if showsLiveTile {
                        if let liveTileImage {
                            Image(nsImage: liveTileImage)
                                .resizable()
                                .interpolation(.none)
                                .scaledToFit()
                                .padding(5)
                        } else {
                            Text("UNAVAILABLE")
                                .font(.system(size: 6, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    } else if showsAgentRadar, let agentRadarImage {
                        Image(nsImage: agentRadarImage)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .padding(5)
                    } else if let iconURL, let image = NSImage(contentsOf: iconURL) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(5)
                    } else if hasConfiguredArtwork {
                        VStack(spacing: 6) {
                            Image(systemName: "square.fill")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(Color.cyan)
                            Text(trimmedTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                        }
                        .padding(10)
                    }
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(isSelected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isSelected ? 2 : 1)
                }

                Text(caption)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.78))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
                    .textSelection(.disabled)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleButtonStyle(isHovered: isHovered, cornerRadius: 8))
        .onHover { isHovered = $0 }
        .accessibilityLabel("LCD key \(index), \(caption)\(isSelected ? ", selected" : "")")
    }
}

private struct PhysicalButtonTile: View {
    let title: String
    let summary: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isSelected ? 1.5 : 1)
            }
            .contentShape(Rectangle())
            .textSelection(.disabled)
        }
        .buttonStyle(SubtleButtonStyle(isHovered: isHovered, cornerRadius: 7))
        .onHover { isHovered = $0 }
        .accessibilityLabel("\(title), configured action: \(summary)\(isSelected ? ", selected" : "")")
    }
}

private struct KnobPicker: View {
    let knob: Int
    let selectedID: String
    let select: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Knob \(knob)")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
            HStack(spacing: 4) {
                knobButton("knob\(knob)CCW", symbol: "arrow.counterclockwise", title: "CCW")
                knobButton("knob\(knob)Press", symbol: "circle.fill", title: "Press")
                knobButton("knob\(knob)CW", symbol: "arrow.clockwise", title: "CW")
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
    }

    private func knobButton(_ id: String, symbol: String, title: String) -> some View {
        Button { select(id) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 30)
                    .background(selectedID == id ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(selectedID == id ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.6), lineWidth: selectedID == id ? 1 : 0.75)
                    }
                Text(title)
                    .font(.caption.weight(selectedID == id ? .semibold : .regular))
                    .foregroundStyle(selectedID == id ? Color.accentColor : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Configure knob \(knob) \(title.lowercased())")
        .accessibilityLabel("Knob \(knob) \(title)")
    }
}

private struct LCDArtworkPreview: View {
    let image: NSImage?
    let emptyLabel: String

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
            } else if !emptyLabel.isEmpty {
                Text(emptyLabel)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        }
    }
}

private struct ConfiguredLCDArtworkPreview: View {
    let image: NSImage?
    let title: String
    let isEmpty: Bool

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(4)
            } else if !isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "square.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color.cyan)
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                }
                .padding(5)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        }
    }
}

private struct DeviceConnectionBadge: View {
    @ObservedObject var device: DeviceController

    private var title: String {
        if device.isConnected { return "Connected" }
        if device.status.hasPrefix("HID access failed") { return "HID access issue" }
        if device.status.hasPrefix("Device disconnected") { return "Reconnecting…" }
        return "Searching…"
    }

    private var color: Color {
        if device.isConnected { return .green }
        if device.status == "Looking for the Stream Dock…" { return .secondary }
        return .orange
    }

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 3)
        .help(device.status)
        .accessibilityElement(children: .combine)
    }
}

private struct DeviceConnectionButton: View {
    @ObservedObject var device: DeviceController
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .disabled(!device.isConnected)
    }
}

private struct AppearanceMenu: View {
    @Binding var selection: String

    private var appearance: InterfaceAppearance {
        InterfaceAppearance(rawValue: selection) ?? .dark
    }

    var body: some View {
        Menu {
            ForEach(InterfaceAppearance.allCases) { mode in
                Button {
                    selection = mode.rawValue
                } label: {
                    if mode == appearance {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Label(mode.title, systemImage: mode.symbol)
                    }
                }
            }
        } label: {
            Image(systemName: appearance.symbol)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .help("Appearance: \(appearance.title)")
        .accessibilityLabel("Appearance: \(appearance.title)")
    }
}

@MainActor
private struct ExternalConnectionsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedConnectionID: String?
    @State private var name = "Coolify"
    @State private var instanceURL = ""
    @State private var pollingIntervalSeconds = ExternalConnectionConfiguration.defaultPollingIntervalSeconds
    @State private var token = ""
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

    private var draftConfiguration: ExternalConnectionConfiguration {
        ExternalConnectionConfiguration(
            id: selectedConnectionID ?? "connection-test-\(UUID().uuidString)",
            provider: .coolify,
            name: name,
            instanceURL: instanceURL,
            pollingIntervalSeconds: pollingIntervalSeconds
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Connections")
                        .font(.title2.weight(.semibold))
                    Text("Authenticated providers shared by Live Tiles.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("New Coolify") { beginNewConnection() }
                    .buttonStyle(.bordered)
            }

            GroupBox("Global deployment overlay") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enabled", isOn: Binding(
                        get: { model.globalCoolifyDeploymentOverlay.isEnabled },
                        set: { enabled in updateGlobalOverlay { $0.isEnabled = enabled } }
                    ))
                    HStack(spacing: 16) {
                        Picker("Target LCD key", selection: Binding(
                            get: { model.globalCoolifyDeploymentOverlay.targetKey },
                            set: { key in updateGlobalOverlay { $0.targetKey = key } }
                        )) {
                            ForEach(1...6, id: \.self) { key in Text("Key \(key)").tag(key) }
                        }
                        .fixedSize()
                        Stepper(
                            "Success feedback · \(model.globalCoolifyDeploymentOverlay.successDurationSeconds) seconds",
                            value: Binding(
                                get: { model.globalCoolifyDeploymentOverlay.successDurationSeconds },
                                set: { duration in updateGlobalOverlay { $0.successDurationSeconds = duration } }
                            ),
                            in: GlobalCoolifyDeploymentOverlayConfiguration.minimumSuccessDurationSeconds...GlobalCoolifyDeploymentOverlayConfiguration.maximumSuccessDurationSeconds
                        )
                        .fixedSize()
                    }
                    Text("Deployment status can temporarily replace the selected key on any page. The key keeps its configured action.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            if !model.externalConnections.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(model.externalConnections) { connection in
                            Button {
                                load(connection)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(connection.name).font(.callout.weight(.semibold))
                                    Text(connection.instanceURL).font(.caption).lineLimit(1)
                                }
                                .frame(width: 150, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    selectedConnectionID == connection.id
                                        ? Color.accentColor.opacity(0.16)
                                        : Color(nsColor: .controlBackgroundColor),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }

            Form {
                TextField("Connection name", text: $name)
                    .textFieldStyle(.roundedBorder)
                TextField("Instance URL", text: $instanceURL, prompt: Text("https://coolify.example.com"))
                    .textFieldStyle(.roundedBorder)
                SecureField(
                    selectedConnectionID == nil ? "API token" : "Replace API token (leave blank to keep the saved token)",
                    text: $token
                )
                .textFieldStyle(.roundedBorder)
                Stepper(
                    "Polling interval · \(pollingIntervalSeconds) seconds",
                    value: $pollingIntervalSeconds,
                    in: ExternalConnectionConfiguration.minimumPollingIntervalSeconds...ExternalConnectionConfiguration.maximumPollingIntervalSeconds,
                    step: 5
                )
            }
            .formStyle(.grouped)
            .frame(height: 210)

            VStack(alignment: .leading, spacing: 4) {
                Text("Connection status")
                    .font(.callout.weight(.semibold))
                if let selectedConnectionID {
                    Text(model.coolifyConnectionStatusSummary(for: selectedConnectionID))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Not saved")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text("Use a Coolify API token with read permission only and access to the applications you want to monitor. Leave read:sensitive, write, delete, and deploy off. ShortDock only sends GET requests.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.callout)
                    .foregroundStyle(statusIsError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
            HStack {
                Button("Test Connection") { testConnection() }
                    .disabled(isTesting)
                if isTesting { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { saveConnection() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .onAppear {
            if let first = model.externalConnections.first { load(first) }
        }
    }

    private func beginNewConnection() {
        selectedConnectionID = nil
        name = "Coolify"
        instanceURL = ""
        pollingIntervalSeconds = ExternalConnectionConfiguration.defaultPollingIntervalSeconds
        token = ""
        statusMessage = nil
        statusIsError = false
    }

    private func updateGlobalOverlay(_ update: (inout GlobalCoolifyDeploymentOverlayConfiguration) -> Void) {
        var configuration = model.globalCoolifyDeploymentOverlay
        update(&configuration)
        model.setGlobalCoolifyDeploymentOverlay(configuration)
    }

    private func load(_ connection: ExternalConnectionConfiguration) {
        selectedConnectionID = connection.id
        name = connection.name
        instanceURL = connection.instanceURL
        pollingIntervalSeconds = connection.pollingIntervalSeconds
        token = ""
        statusMessage = nil
        statusIsError = false
    }

    private func testConnection() {
        let configuration = draftConfiguration
        isTesting = true
        statusMessage = nil
        statusIsError = false
        Task { @MainActor in
            defer { isTesting = false }
            do {
                let result = try await model.testCoolifyConnection(configuration: configuration, token: token)
                statusMessage = "Connection verified · \(result.accessibleApplicationCount) application(s) accessible · \(result.activeDeploymentCount) active deployment(s)."
            } catch {
                statusMessage = error.localizedDescription
                statusIsError = true
            }
        }
    }

    private func saveConnection() {
        do {
            let saved = try model.saveCoolifyConnection(
                id: selectedConnectionID,
                name: name,
                instanceURL: instanceURL,
                pollingIntervalSeconds: pollingIntervalSeconds,
                token: token
            )
            selectedConnectionID = saved.id
            token = ""
            statusMessage = "Saved · API token stored in macOS Keychain."
            statusIsError = false
        } catch {
            statusMessage = error.localizedDescription
            statusIsError = true
        }
    }
}

@MainActor
private struct PortableBackupImportSheet: View {
    let preview: PortableBackupPreview
    let onCancel: () -> Void
    let onConfirm: () -> Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Import ShortDock Backup")
                    .font(.title2.weight(.semibold))
                Text("Version \(preview.formatVersion) · configuration schema \(preview.schemaVersion)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Profiles and pages", systemImage: "square.stack.3d.up")
                        Spacer()
                        Text("\(preview.profiles.count) profile(s)")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(preview.profiles) { profile in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.id)
                                .font(.headline)
                            Text(profile.pageNames.joined(separator: " · "))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text("\(profile.actionCount) action mapping(s) · \(profile.displayCount) display(s) · \(profile.rotaryMappingCount) rotary mapping(s) · \(profile.artworkCount) artwork file(s)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            if profile.shellCommandCount > 0 {
                                Label("\(profile.shellCommandCount) shell command(s) stored; none will run during import", systemImage: "terminal")
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                            }
                            if profile.customLiveTileCommandCount > 0 {
                                Label("\(profile.customLiveTileCommandCount) custom tile command(s) stored; tiles remain paused after import", systemImage: "pause.circle")
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }

                    LabeledContent("Appearance", value: preview.preferences.appearance.capitalized)
                    LabeledContent("Selected profile", value: preview.preferences.selectedProfileName)
                    LabeledContent("Artwork files", value: "\(preview.artworkCount)")
                    LabeledContent(
                        "Agent Radar history",
                        value: preview.agentRadarSessionCount.map { "\($0) session(s)" } ?? "Not included"
                    )
                    LabeledContent("Provider connections", value: "\(preview.externalConnectionCount)")
                    LabeledContent(
                        "Coolify deployment state",
                        value: "\(preview.coolifyTrackedDeploymentCount) tracked · \(preview.coolifyUnacknowledgedFailureCount) unacknowledged failure(s)"
                    )
                }
            }

            Text("Import replaces profiles, pages, mappings, artwork, preferences, provider connection settings, and Coolify failure state. A recovery snapshot will be created first. API tokens stay in macOS Keychain and must be re-entered if they are unavailable. Shell actions are stored without running. Custom Live Tile commands stay paused after import until you start them.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                Button("Cancel") {
                    onCancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Replace with Backup", role: .destructive) {
                    if onConfirm() { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560, height: 600)
    }
}

@MainActor
struct ActivityView: View {
    @ObservedObject var model: AppModel
    @AppStorage("ShortDock.appearance") private var appearanceValue = InterfaceAppearance.dark.rawValue

    private var appearance: InterfaceAppearance {
        InterfaceAppearance(rawValue: appearanceValue) ?? .dark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Activity")
                        .font(.title2.weight(.semibold))
                        .tracking(-0.35)
                    Text("Device events and adaptive display diagnostics")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                AppearanceMenu(selection: Binding(
                    get: { appearanceValue },
                    set: { model.setAppearancePreference($0) }
                ))
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    activitySection(title: "Device status") {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(model.device.isConnected ? Color.green : Color.orange)
                                .frame(width: 8, height: 8)
                            Text(model.device.isConnected ? "Connected" : model.device.status)
                                .font(.callout.weight(.medium))
                        }
                        Text(model.activity)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("Successful HID writes do not confirm physical rendering.")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                    }

                    if model.hasConfiguredKeyboardShortcuts {
                        activitySection(title: "Keyboard shortcut permission") {
                            HStack(spacing: 14) {
                                Label(
                                    model.inputPermissionStatus.accessibilityTrusted ? "AXIsProcessTrusted: true" : "AXIsProcessTrusted: false",
                                    systemImage: model.inputPermissionStatus.accessibilityTrusted ? "checkmark.circle.fill" : "xmark.circle.fill"
                                )
                                .foregroundStyle(model.inputPermissionStatus.accessibilityTrusted ? Color.green : Color.orange)
                                Label(
                                    model.inputPermissionStatus.canPostEvents ? "Event posting: allowed" : "Event posting: blocked",
                                    systemImage: model.inputPermissionStatus.canPostEvents ? "checkmark.circle.fill" : "xmark.circle.fill"
                                )
                                .foregroundStyle(model.inputPermissionStatus.canPostEvents ? Color.green : Color.orange)
                            }
                            .font(.callout)
                            Text("Bundle: \(Bundle.main.bundleIdentifier ?? "unknown")")
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Text("Executable: \(Bundle.main.executableURL?.path ?? "unknown")")
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            if !model.inputPermissionStatus.canPostEvents {
                                Button("Open Accessibility settings") { model.openAccessibilitySettings() }
                                    .buttonStyle(.link)
                            }
                        }
                    }

                    activitySection(title: "Agent Radar benchmark") {
                        Text(benchmarkTargetDescription)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            if model.radarBenchmarkRunning {
                                Button("Stop benchmark") { model.cancelRadarAnimationBenchmark() }
                                    .buttonStyle(.bordered)
                            } else {
                                Menu("Run benchmark") {
                                    ForEach([2, 4, 6, 8], id: \.self) { fps in
                                        Button("\(fps) fps · 6 seconds") {
                                            model.startRadarAnimationBenchmark(fps: fps)
                                        }
                                    }
                                }
                                .disabled(!model.device.isConnected)
                            }

                            if let status = model.radarBenchmarkStatus {
                                Text(status)
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }

                    activitySection(title: "Recent HID input") {
                        if model.device.eventHistory.isEmpty {
                            ContentUnavailableView("No HID events yet", systemImage: "waveform.path", description: Text("Button and rotary input will appear here while ShortDock is monitoring the N3."))
                                .frame(minHeight: 120)
                        } else {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(model.device.eventHistory.enumerated()), id: \.offset) { _, event in
                                    Text(event)
                                        .font(.system(.callout, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 9)
                                    if event != model.device.eventHistory.last {
                                        Divider()
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
            .scrollIndicators(.automatic)
        }
        .padding(22)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(appearance.colorScheme)
    }

    private var benchmarkTargetDescription: String {
        guard PadPage.isLCDKey(model.selectedControlID) else {
            return "Select an Agent Radar LCD key in the configuration window."
        }
        let keyNumber = Int(model.selectedControlID.dropFirst(3)) ?? 0
        let key = model.control(model.selectedControlID)
        guard key.display == .agentRadar else {
            return "LCD Key \(keyNumber) is selected. Enable Agent Radar on it to run a benchmark."
        }
        return "LCD Key \(keyNumber) on \(model.profile.activePage.name) is selected."
    }

    @ViewBuilder
    private func activitySection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MenuBarStatusView: View {
    @ObservedObject var device: DeviceController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(device.status)
            .font(.callout.weight(.medium))
        Divider()
        Button("Open configuration") { openWindow(id: "main") }
        Button("Open Activity") { openWindow(id: "activity") }
        Button("Quit ShortDock") { NSApp.terminate(nil) }
    }
}
