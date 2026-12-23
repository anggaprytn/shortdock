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
            MenuBarStatusView(model: model)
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

    private var selected: ControlProfile { model.control(model.selectedControlID) }
    private var selectedIsLCD: Bool { model.selectedControlID.hasPrefix("key") }
    private var deviceStatusDetail: String? {
        let status = model.device.status
        guard status != "Looking for the Stream Dock…", !status.hasPrefix("Connected ·") else { return nil }
        return status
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

            HStack(spacing: 8) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .foregroundStyle(Color.cyan)
                Text("ShortDock runs from the menu bar.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 4)
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
        .fileImporter(isPresented: $showingIconImporter, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { model.importIcon(from: url, for: model.selectedControlID) }
            case .failure(let error):
                model.activity = "Image selection failed: \(error.localizedDescription)"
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
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(LinearGradient(colors: [Color.cyan.opacity(0.9), Color.blue.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 48, height: 48)
                Image(systemName: "square.grid.3x2.fill")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("ShortDock")
                    .font(.system(size: 23, weight: .bold, design: .rounded))
            }
            Spacer()
            HStack(spacing: 8) {
                Circle()
                    .fill(model.device.isConnected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(model.device.isConnected ? "Connected" : "Searching…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.device.isConnected ? Color.green : Color.orange)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.06), in: Capsule())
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
            Text("Mirabox N3")
                .font(.system(size: 17, weight: .semibold, design: .rounded))

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(1...6, id: \.self) { key in
                    let id = "key\(key)"
                    ControlTile(
                        index: "\(key)",
                        title: model.control(id).title,
                        iconURL: model.iconURL(for: id),
                        isSelected: model.selectedControlID == id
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

            if let deviceStatusDetail {
                Text(deviceStatusDetail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(18)
        .background(panelBackground)
    }

    private var editorPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(controlName(model.selectedControlID))
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                Spacer()
                profileChooser
            }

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
                        ForEach(ActionKind.allCases) { kind in Text(kind.title).tag(kind) }
                    }
                    .frame(maxWidth: 245)
                }
                actionEditor
            }

            if selectedIsLCD {
                iconEditor
            }

            if !model.device.eventHistory.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Label(model.device.recentEvent, systemImage: "waveform.path")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    let previousEvents = model.device.eventHistory.dropFirst().prefix(3)
                    if !previousEvents.isEmpty {
                        Text(previousEvents.joined(separator: "  ·  "))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 0)
            HStack {
                Text(model.activity)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Sync configured keys") { model.syncConfiguredImages() }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.cyan.opacity(0.85))
                    .disabled(!model.device.isConnected)
            }
        }
        .padding(18)
        .background(panelBackground)
    }

    @ViewBuilder
    private var actionEditor: some View {
        switch selected.action {
        case .none:
            Text("Choose a shortcut, app, or command to run when this control is pressed.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 5)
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
        }
    }

    private var iconEditor: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.25))
                if let url = model.iconURL(for: model.selectedControlID), let image = NSImage(contentsOf: url) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                } else {
                    Text(selected.title.isEmpty ? "ICON" : String(selected.title.prefix(6)))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.cyan.opacity(0.32), in: RoundedRectangle(cornerRadius: 7))
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 7) {
                Button("Choose image…") { showingIconImporter = true }
                    .buttonStyle(.bordered)
                Button("Upload text art") { model.uploadSelectedArt() }
                    .buttonStyle(.bordered)
                    .disabled(!model.device.isConnected)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var profileChooser: some View {
        HStack(spacing: 7) {
            Picker("Profile", selection: Binding(
                get: { model.profile.name },
                set: { model.loadProfile($0) }
            )) {
                ForEach(model.profileNames, id: \.self) { name in Text(name).tag(name) }
            }
            .frame(width: 150)
            Button {
                newProfileName = "Profile"
                showingNewProfile = true
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.bordered)
            .help("Create a local profile")
        }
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

private struct ControlTile: View {
    let index: String
    let title: String
    let iconURL: URL?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(0.28))
                    if let iconURL, let image = NSImage(contentsOf: iconURL) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(8)
                    } else {
                        VStack(spacing: 7) {
                            Image(systemName: "square.fill")
                                .font(.system(size: 22, weight: .light))
                                .foregroundStyle(Color.cyan.opacity(0.8))
                            Text(title.isEmpty ? "Key" : title)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white.opacity(0.88))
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
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1) }
            .frame(maxWidth: .infinity)
            .background(selected ? Color.cyan.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(selected ? Color.cyan : .clear, lineWidth: 1.5) }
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
                    .frame(width: 28, height: 28)
                    .background(selectedID == id ? Color.cyan.opacity(0.35) : Color.white.opacity(0.08), in: Circle())
                    .overlay { Circle().stroke(selectedID == id ? Color.cyan : Color.white.opacity(0.08), lineWidth: 1) }
                Text(title)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help("Configure knob \(knob) \(title.lowercased())")
    }
}

private struct MenuBarStatusView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.device.status)
            .font(.system(size: 12, weight: .medium))
        if !model.device.recentEvent.isEmpty {
            Text(model.device.recentEvent)
                .font(.system(size: 11))
        }
        Divider()
        Button("Open configuration") { openWindow(id: "main") }
        Button("Quit ShortDock") { NSApp.terminate(nil) }
    }
}
