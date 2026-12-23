import AppKit
import Combine
import Foundation

@MainActor
final class AppModel: ObservableObject {
    @Published var profile: PadProfile
    @Published var profileNames: [String]
    @Published var selectedControlID = "key1"
    @Published var activity = "Profiles are saved locally as you edit."
    @Published var shellCommandRunning = false

    let device = DeviceController()
    private let profiles = ProfileStore()
    private let runner = MacroRunner()

    init() {
        let initialNames = profiles.names()
        if let initialName = initialNames.first, let initial = profiles.load(named: initialName) {
            profile = initial
            profileNames = initialNames
        } else {
            let starter = PadProfile.starter()
            try? profiles.save(starter)
            profile = starter
            profileNames = profiles.names()
        }

        runner.onStatus = { [weak self] text in self?.activity = text }
        runner.onShellRunningChanged = { [weak self] running in self?.shellCommandRunning = running }
        device.onControlEvent = { [weak self] id, isDown in
            guard isDown, let self else { return }
            self.runner.run(self.profile.control(id))
        }
        device.onConnected = { [weak self] in self?.syncConfiguredImages() }
        device.start()
        device.setBrightness(profile.brightness)
    }

    func control(_ id: String) -> ControlProfile {
        profile.control(id)
    }

    func cancelShellCommand() {
        runner.cancelShellCommand()
    }

    func updateControl(_ id: String, _ update: (inout ControlProfile) -> Void) {
        var value = profile.control(id)
        update(&value)
        value.id = id
        profile.controls[id] = value
        persist()
    }

    func setBrightness(_ value: Int) {
        profile.brightness = min(100, max(0, value))
        device.setBrightness(profile.brightness)
        persist()
    }

    func selectControl(_ id: String) {
        selectedControlID = id
    }

    func createProfile(named name: String = "Profile") {
        profile = profiles.create(named: name)
        profileNames = profiles.names()
        selectedControlID = "key1"
        device.setBrightness(profile.brightness)
        activity = "Created profile \(profile.name)"
    }

    func loadProfile(_ name: String) {
        guard let loaded = profiles.load(named: name) else { return }
        profile = loaded
        selectedControlID = "key1"
        device.setBrightness(profile.brightness)
        syncConfiguredImages()
        activity = "Loaded profile \(name)"
    }

    func importIcon(from url: URL, for controlID: String) {
        guard controlID.hasPrefix("key"), let key = Int(controlID.dropFirst(3)), (1...6).contains(key) else {
            activity = "Custom icons are available on LCD keys"
            return
        }
        do {
            let filename = try profiles.copyIcon(from: url, profileName: profile.name, controlID: controlID)
            updateControl(controlID) { $0.iconFilename = filename }
            uploadArt(for: key)
            activity = device.isConnected ? "Icon saved; sending to key \(key)" : "Icon saved locally; it will send when the device reconnects"
        } catch {
            activity = "Could not import image: \(error.localizedDescription)"
        }
    }

    func removeIcon(for controlID: String) {
        updateControl(controlID) { $0.iconFilename = nil }
        activity = "Removed the saved icon; upload text art to replace the current device image"
    }

    func iconURL(for controlID: String) -> URL? {
        profiles.iconURL(profileName: profile.name, filename: profile.control(controlID).iconFilename)
    }

    func uploadSelectedArt() {
        guard selectedControlID.hasPrefix("key"),
              let key = Int(selectedControlID.dropFirst(3)), (1...6).contains(key) else {
            activity = "Select one of the six LCD keys first"
            return
        }
        uploadArt(for: key)
    }

    func syncConfiguredImages() {
        guard device.isConnected else { return }
        var images: [(key: Int, bitmap: NSBitmapImageRep)] = []
        for key in 1...6 {
            let id = "key\(key)"
            let control = profile.control(id)
            guard control.iconFilename != nil || !control.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let bitmap = KeyArtRenderer.makeBitmap(title: control.title.isEmpty ? "Key \(key)" : control.title, iconURL: iconURL(for: id)) {
                images.append((key, bitmap))
            }
        }
        guard !images.isEmpty else { return }

        let imageCount = images.count
        var completed = 0
        var failed = 0
        let finishImage: (Bool) -> Void = { [weak self] succeeded in
            guard let self else { return }
            completed += 1
            if !succeeded { failed += 1 }
            guard completed == imageCount else { return }
            let sent = imageCount - failed
            self.activity = failed == 0
                ? "Synced \(sent) configured key image\(sent == 1 ? "" : "s")"
                : "Sent \(sent) of \(imageCount) configured key images"
        }
        for image in images {
            if !device.uploadArtwork(image.bitmap, to: image.key, completion: finishImage) { finishImage(false) }
        }
        if completed < imageCount { activity = "Sending \(imageCount) configured key image\(imageCount == 1 ? "" : "s")…" }
    }

    func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    private func uploadArt(for key: Int) {
        let id = "key\(key)"
        let control = profile.control(id)
        let title = control.title.isEmpty ? "Key \(key)" : control.title
        guard let bitmap = KeyArtRenderer.makeBitmap(title: title, iconURL: iconURL(for: id)) else {
            activity = "Could not render a 64 × 64 JPEG for key \(key)"
            return
        }
        let queued = device.uploadArtwork(bitmap, to: key) { [weak self] succeeded in
            self?.activity = succeeded ? "Sent key art to key \(key)" : "Could not send key art to key \(key)"
        }
        if queued { activity = "Sending key art to key \(key)…" }
    }

    private func persist() {
        do {
            try profiles.save(profile)
            profileNames = profiles.names()
        } catch {
            activity = "Could not save profile: \(error.localizedDescription)"
        }
    }
}
