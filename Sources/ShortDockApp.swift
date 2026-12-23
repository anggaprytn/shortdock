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
                Text("ShortDock stays in the menu bar and runs macros while it is open.")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Profiles are local")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 4)
        }
        .padding(24)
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
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                Text("A lightweight control surface for your Stream Dock")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Circle()
                    .fill(model.device.isConnected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(model.device.isConnected ? "DEVICE CONNECTED" : "SEARCHING FOR DEVICE")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(0.8)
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
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("YOUR MACRO PAD")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .tracking(1.2)
                        .foregroundStyle(Color.cyan)
                    Text("Mirabox N3 · 6 LCD keys")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                }
                Spacer()
                Image(systemName: "cable.connector")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(model.device.isConnected ? Color.green : Color.secondary)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(1...6, id: \.self) { key in
                    let id = "key\(key)"
                    ControlTile(
                        id: id,
                        index: "\(key)",
                        title: model.control(id).title,
                        iconURL: model.iconURL(for: id),
                        isSelected: model.selectedControlID == id,
                        isPressed: false
                    ) { model.selectControl(id) }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("BOTTOM BUTTONS")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.9)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(7...9, id: \.self) { button in
                        let id = "button\(button)"
                        SmallControlButton(title: "B\(button)", selected: model.selectedControlID == id) {
                            model.selectControl(id)
                        }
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

            VStack(alignment: .leading, spacing: 6) {
                Text(model.device.status)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.device.isConnected ? Color.green : Color.secondary)
                if !model.device.deviceDescription.isEmpty {
                    Text(model.device.deviceDescription)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Text(model.device.recentEvent)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
            }
            .padding(.top, 3)
        }
        .padding(18)
        .background(panelBackground)
    }

    private var editorPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CONFIGURE CONTROL")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .tracking(1.2)
                        .foregroundStyle(Color.cyan)
                    Text(controlName(model.selectedControlID))
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                }
                Spacer()
                profileChooser
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 11) {
                    Text("Button label")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("For example: Build", text: Binding(
                        get: { selected.title },
                        set: { value in model.updateControl(model.selectedControlID) { $0.title = value } }
                    ))
                    .textFieldStyle(.roundedBorder)

                    Text("Action")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.top, 3)
                    Picker("Action", selection: Binding(
                        get: { selected.action },
                        set: { value in model.updateControl(model.selectedControlID) { $0.action = value } }
                    )) {
                        ForEach(ActionKind.allCases) { kind in Text(kind.title).tag(kind) }
                    }
                    .labelsHidden()

                    actionEditor
                }
            }
            .groupBoxStyle(ShortDockGroupBoxStyle())

            if selectedIsLCD {
                iconEditor
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Image(systemName: "waveform.path")
                        .foregroundStyle(Color.cyan)
                    Text(model.device.recentEvent)
                        .font(.system(size: 12, weight: .medium))
                }
                if !model.device.eventHistory.isEmpty {
                    Text(model.device.eventHistory.prefix(4).joined(separator: "  ·  "))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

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
                Text("ShortDock opens the selected app as your macOS user.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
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
        GroupBox {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.25))
                        .frame(width: 66, height: 66)
                    if let url = model.iconURL(for: model.selectedControlID), let image = NSImage(contentsOf: url) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                    } else {
                        Text(selected.title.isEmpty ? "ICON" : String(selected.title.prefix(6)))
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 60, height: 60)
                            .background(Color.cyan.opacity(0.32), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text("Key icon")
                        .font(.system(size: 13, weight: .semibold))
                    Text("ShortDock converts images to 64 × 64 JPEG for this pad.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Choose image…") { showingIconImporter = true }
                            .buttonStyle(.bordered)
                        Button("Upload text art") { model.uploadSelectedArt() }
                            .buttonStyle(.bordered)
                            .disabled(!model.device.isConnected)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .groupBoxStyle(ShortDockGroupBoxStyle())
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
    let id: String
    let index: String
    let title: String
    let iconURL: URL?
    let isSelected: Bool
    let isPressed: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isPressed ? Color.cyan.opacity(0.3) : Color.black.opacity(0.28))
                if let iconURL, let image = NSImage(contentsOf: iconURL) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(2)
                } else {
                    VStack(spacing: 5) {
                        Image(systemName: "square.fill")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(Color.cyan.opacity(0.8))
                        Text(title.isEmpty ? "KEY \(index)" : title.uppercased())
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(index)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.52), in: Capsule())
                    .padding(7)
            }
            .frame(height: 88)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isSelected ? Color.cyan : Color.white.opacity(0.08), lineWidth: isSelected ? 2 : 1)
            }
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
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.white.opacity(0.08))
                    .overlay { Text(title).font(.system(size: 12, weight: .bold, design: .rounded)) }
                    .frame(height: 28)
                Text("Button")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(5)
            .background(selected ? Color.cyan.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(selected ? Color.cyan : Color.white.opacity(0.07), lineWidth: 1) }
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
            Text("KNOB \(knob)")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.5)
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

private struct ShortDockGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            configuration.content
        }
        .padding(13)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.06), lineWidth: 1) }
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
