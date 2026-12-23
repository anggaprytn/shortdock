import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct ShortDockApp: App {
    @NSApplicationDelegateAdaptor(ShortDockAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("ShortDock", id: "main") {
            MainView(model: model)
                .frame(minWidth: 960, minHeight: 680)
        }
        .defaultSize(width: 1060, height: 760)

        MenuBarExtra("ShortDock", systemImage: "square.grid.3x2.fill") {
            MenuBarStatusView(device: model.device)
        }
        .menuBarExtraStyle(.menu)
    }
}

final class ShortDockAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@MainActor
struct MainView: View {
    @ObservedObject var model: AppModel
    @State private var showingIconImporter = false
    @State private var showingNewProfile = false
    @State private var newProfileName = "Profile"
    @State private var pendingArtworkSlot: LCDArtworkSlot?

    private var selected: ControlProfile { model.control(model.selectedControlID) }
    private var selectedIsLCD: Bool { PadPage.isLCDKey(model.selectedControlID) }
    private var availableActionKinds: [ActionKind] {
        ActionKind.allCases.filter { kind in
            if kind == .pageNavigation { return model.selectedControlID.hasPrefix("button") }
            if kind == .previousPage || kind == .nextPage { return selected.action == kind }
            return true
        }
    }
    private var previewTitle: String {
        let title = selected.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return String(title.prefix(6)) }
        return selected.action == .none ? "Add action" : selected.action.title
    }
    private var selectedPageNavigationDescription: String {
        guard let pageID = model.profile.pageID(for: model.selectedControlID, action: selected.action),
              let index = model.profile.visiblePages.firstIndex(where: { $0.id == pageID }) else {
            return "This physical button is not mapped to a page."
        }
        let page = model.profile.visiblePages[index]
        return "B\(Int(model.selectedControlID.dropFirst(6)) ?? 7) activates \(page.name.isEmpty ? "Page \(index + 1)" : page.name)."
    }

    var body: some View {
        VStack(spacing: 18) {
            topBar

            HStack(alignment: .top, spacing: 18) {
                devicePanel
                    .frame(width: 430)
                editorPanel
                    .frame(maxWidth: .infinity, minHeight: 565)
            }
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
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
        .alert("Create a profile", isPresented: $showingNewProfile) {
            TextField("Profile name", text: $newProfileName)
            Button("Create") { model.createProfile(named: newProfileName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Profiles are stored in Application Support/ShortDock.")
        }
        .preferredColorScheme(.dark)
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(LinearGradient(colors: [Color.cyan.opacity(0.9), Color.blue.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 42, height: 42)
                Image(systemName: "square.grid.3x2.fill")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
            }
            Text("ShortDock")
                .font(.system(size: 22, weight: .bold, design: .rounded))
            Spacer()
            profileChooser
            DeviceConnectionBadge(device: model.device)
            if model.shellCommandRunning {
                Button {
                    model.cancelShellCommand()
                } label: {
                    Label("Stop command", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
    }

    private var devicePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Mirabox N3")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    ForEach(0..<model.profile.visiblePages.count, id: \.self) { index in
                        let page = model.profile.visiblePages[index]
                        if page.id == model.profile.activePageID {
                            TextField("Page \(index + 1)", text: Binding(
                                get: { model.profile.pages[index].name },
                                set: { model.renamePage(page.id, to: $0) }
                            ))
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(Color.cyan.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(Color.cyan.opacity(0.65), lineWidth: 1)
                            }
                            .accessibilityLabel("Page \(index + 1) name, active")
                        } else {
                            Button {
                                model.setActivePage(page.id)
                            } label: {
                                Text(page.name.isEmpty ? "Page \(index + 1)" : page.name)
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .lineLimit(1)
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, minHeight: 28)
                                    .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Activate Page \(index + 1): \(page.name)")
                        }
                    }
                }
                .frame(width: 222)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(1...6, id: \.self) { key in
                    let id = "key\(key)"
                    let control = model.control(id)
                    ControlTile(
                        index: "\(key)",
                        title: control.title,
                        iconURL: model.iconURL(for: id),
                        actionKind: control.action,
                        isSelected: model.selectedControlID == id,
                        agentRadarImage: model.agentRadarPreview,
                        showsAgentRadar: control.agentRadarEnabled && model.agentRadarHasActivity
                    ) { model.selectControl(id) }
                }
            }

            HStack(spacing: 8) {
                ForEach(7...9, id: \.self) { button in
                    let id = "button\(button)"
                    SmallControlButton(title: "B\(button)", selected: model.selectedControlID == id) {
                        model.selectControl(id)
                    }
                }
            }

            HStack(alignment: .top, spacing: 10) {
                ForEach(1...3, id: \.self) { knob in
                    KnobPicker(knob: knob, selectedID: model.selectedControlID) { model.selectControl($0) }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Brightness", systemImage: "sun.max.fill")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text("\(model.profile.brightness)%")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.cyan)
                }
                Slider(value: Binding(
                    get: { Double(model.profile.brightness) },
                    set: { model.setBrightness(Int($0.rounded())) }
                ), in: 0...100, step: 1)
                .tint(Color.cyan)
            }
            .padding(.top, 2)

            DeviceStatusMessage(device: model.device)
        }
        .padding(18)
        .background(panelBackground)
    }

    private var editorPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(controlName(model.selectedControlID))
                .font(.system(size: 21, weight: .bold, design: .rounded))

            VStack(alignment: .leading, spacing: 10) {
                Text("Label")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("For example: Build", text: Binding(
                    get: { selected.title },
                    set: { value in model.updateControl(model.selectedControlID) { $0.title = value } }
                ))
                .textFieldStyle(.roundedBorder)

                HStack {
                    Text("Action")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("Action", selection: Binding(
                        get: { selected.action },
                        set: { value in model.updateControl(model.selectedControlID) { $0.action = value } }
                    )) {
                        ForEach(availableActionKinds) { kind in Text(kind.title).tag(kind) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 245)
                }
                actionEditor
            }

            if selectedIsLCD {
                iconEditor
                agentRadarEditor
            }

            DeviceEventSummary(device: model.device)

            Spacer(minLength: 0)
            HStack {
                Text(model.activity)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                DeviceConnectionButton(device: model.device, title: "Sync current page") {
                    model.syncConfiguredImages()
                }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.cyan.opacity(0.85))
            }
        }
        .padding(18)
        .background(panelBackground)
    }

    @ViewBuilder
    private var actionEditor: some View {
        switch selected.action {
        case .none:
            EmptyView()
        case .shortcut:
            VStack(alignment: .leading, spacing: 9) {
                TextField("⌘⇧4", text: Binding(
                    get: { selected.shortcut },
                    set: { value in model.updateControl(model.selectedControlID) { $0.shortcut = value } }
                ))
                .textFieldStyle(.roundedBorder)
                Text("Use ⌘, ⇧, ⌥, and ⌃ with a letter, number, or F key.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button("Open Accessibility settings") { model.openAccessibilitySettings() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
            .padding(.top, 5)
        case .launchApp:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(selected.appPath.isEmpty ? "No app selected" : URL(fileURLWithPath: selected.appPath).lastPathComponent)
                        .font(.system(size: 12))
                        .foregroundStyle(selected.appPath.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    Button("Choose app…") { chooseApplication() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.top, 5)
        case .shellCommand:
            VStack(alignment: .leading, spacing: 7) {
                TextEditor(text: Binding(
                    get: { selected.shellCommand },
                    set: { value in model.updateControl(model.selectedControlID) { $0.shellCommand = value } }
                ))
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(5)
                .frame(minHeight: 92)
                .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                Text("Runs in /bin/zsh as your macOS user while ShortDock is running.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text("Stop after")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Shell command timeout", selection: Binding(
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
                    .frame(width: 150)
                    Spacer()
                }
            }
            .padding(.top, 5)
        case .previousPage, .nextPage:
            Text("Changes the active LCD page when this control is pressed.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.top, 5)
        case .pageNavigation:
            Text(selectedPageNavigationDescription)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.top, 5)
        }
    }

    private var iconEditor: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.25))
                if selected.agentRadarEnabled, model.agentRadarHasActivity, let radarImage = model.agentRadarPreview {
                    Image(nsImage: radarImage)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: 60, height: 60)
                } else if let url = model.iconURL(for: model.selectedControlID), let image = NSImage(contentsOf: url) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                } else {
                    Text(previewTitle)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .foregroundStyle(selected.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : Color.white)
                        .padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.cyan.opacity(0.32), in: RoundedRectangle(cornerRadius: 7))
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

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
        .padding(.vertical, 4)
    }

    private var agentRadarEditor: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: Binding(
                get: { selected.agentRadarEnabled },
                set: { model.setAgentRadarEnabled($0, for: model.selectedControlID) }
            )) {
                Label("Agent Radar", systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(model.radarBenchmarkRunning)

            HStack(spacing: 6) {
                Circle()
                    .fill(model.agentRadarConnected ? Color.green : Color.secondary)
                    .frame(width: 6, height: 6)
                Text(model.agentRadarConnected
                    ? "Herdr Core · \(model.agentRadarSessionCount) sessions"
                    : "Waiting for Herdr Core")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                if model.agentRadarHiddenSessionCount > 0 {
                    Text("· \(model.agentRadarHiddenSessionCount) hidden")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if selected.agentRadarEnabled {
                Text("Only Herdr-reported sessions are shown; idle states stay gray.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                if model.agentRadarHasCompletedResults {
                    Button("Mark visible results reviewed") { model.markVisibleCompletionsReviewed() }
                        .buttonStyle(.link)
                        .font(.system(size: 10, weight: .medium))
                }
                if model.agentRadarHasFailures {
                    Button("Mark visible failures resolved") { model.resolveVisibleFailures() }
                        .buttonStyle(.link)
                        .font(.system(size: 10, weight: .medium))
                }
                HStack {
                    if model.radarBenchmarkRunning {
                        Button("Stop breathing benchmark") { model.cancelRadarAnimationBenchmark() }
                            .buttonStyle(.link)
                            .font(.system(size: 10, weight: .medium))
                    } else {
                        Menu("Benchmark breathing") {
                            ForEach([2, 4, 6, 8], id: \.self) { fps in
                                Button("\(fps) fps · 6 seconds") {
                                    model.startRadarAnimationBenchmark(fps: fps)
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .font(.system(size: 10, weight: .medium))
                        .disabled(!model.device.isConnected)
                    }
                    Spacer()
                }
                if let status = model.radarBenchmarkStatus {
                    Text(status)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, 2)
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
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "square.stack.3d.up")
                    .foregroundStyle(Color.cyan)
                Text(model.profile.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .frame(minWidth: 150, maxWidth: 190, minHeight: 34)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .help("Switch or create a local profile")
        .accessibilityLabel("Profile: \(model.profile.name)")
    }

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.86))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            }
    }

    private func controlName(_ id: String) -> String {
        if id.hasPrefix("key"), let number = Int(id.dropFirst(3)) { return "LCD key \(number)" }
        if id.hasPrefix("button") { return "Bottom button \(id.dropFirst(6))" }
        if id.hasSuffix("Press") { return "Knob \(id.dropFirst(4).dropLast(5)) press" }
        if id.hasSuffix("CW") { return "Knob \(id.dropFirst(4).dropLast(2)) clockwise" }
        if id.hasSuffix("CCW") { return "Knob \(id.dropFirst(4).dropLast(3)) counterclockwise" }
        return "Control"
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
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 34)
        .background(Color.white.opacity(0.05), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

private struct DeviceStatusMessage: View {
    @ObservedObject var device: DeviceController

    var body: some View {
        if !device.isConnected && device.status != "Looking for the Stream Dock…" {
            Text(device.status)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}

private struct DeviceEventSummary: View {
    @ObservedObject var device: DeviceController

    var body: some View {
        if !device.eventHistory.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Label(device.recentEvent, systemImage: "waveform.path")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                let previousEvents = device.eventHistory.dropFirst().prefix(3)
                if !previousEvents.isEmpty {
                    Text(previousEvents.joined(separator: "  ·  "))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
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

private struct ControlTile: View {
    let index: String
    let title: String
    let iconURL: URL?
    let actionKind: ActionKind
    let isSelected: Bool
    let agentRadarImage: NSImage?
    let showsAgentRadar: Bool
    let onSelect: () -> Void

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isEmpty: Bool {
        trimmedTitle.isEmpty && iconURL == nil && actionKind == .none
    }
    private var displayTitle: String {
        if !trimmedTitle.isEmpty { return trimmedTitle }
        return actionKind == .none ? "Add action" : actionKind.title
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isEmpty ? Color.black : (isSelected ? Color.cyan.opacity(0.10) : Color.black.opacity(0.28)))
                    if showsAgentRadar, let agentRadarImage {
                        Image(nsImage: agentRadarImage)
                            .resizable()
                            .interpolation(.none)
                            .padding(8)
                    } else if let iconURL, let image = NSImage(contentsOf: iconURL) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(8)
                    } else if !isEmpty {
                        VStack(spacing: 7) {
                            Image(systemName: "square.fill")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(isSelected ? Color.cyan : Color.cyan.opacity(0.8))
                            Text(displayTitle)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(trimmedTitle.isEmpty ? Color.secondary : Color.white.opacity(0.88))
                        }
                        .padding(10)
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(isSelected ? Color.cyan : Color.white.opacity(0.08), lineWidth: isSelected ? 2 : 1)
                }
                Text("Key \(index)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(isSelected ? Color.cyan : .secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

private struct SmallControlButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(
                    selected ? Color.cyan.opacity(0.14) : Color.white.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(selected ? Color.cyan : Color.white.opacity(0.08), lineWidth: selected ? 1.5 : 1)
                }
        }
        .buttonStyle(.plain)
    }
}

private struct KnobPicker: View {
    let knob: Int
    let selectedID: String
    let select: (String) -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                knobButton("knob\(knob)CCW", symbol: "arrow.counterclockwise", title: "CCW")
                knobButton("knob\(knob)Press", symbol: "circle.fill", title: "Press")
                knobButton("knob\(knob)CW", symbol: "arrow.clockwise", title: "CW")
            }
            Text("Knob \(knob)")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func knobButton(_ id: String, symbol: String, title: String) -> some View {
        Button { select(id) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(selectedID == id ? Color.cyan.opacity(0.35) : Color.white.opacity(0.08), in: Circle())
                    .overlay { Circle().stroke(selectedID == id ? Color.cyan : Color.white.opacity(0.08), lineWidth: 1) }
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help("Configure knob \(knob) \(title.lowercased())")
    }
}

private struct MenuBarStatusView: View {
    @ObservedObject var device: DeviceController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(device.status)
            .font(.system(size: 12, weight: .medium))
        if !device.eventHistory.isEmpty {
            Text(device.recentEvent)
                .font(.system(size: 11))
        }
        Divider()
        Button("Open configuration") { openWindow(id: "main") }
        Button("Quit ShortDock") { NSApp.terminate(nil) }
    }
}
