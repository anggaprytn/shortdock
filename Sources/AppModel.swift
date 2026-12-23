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
    @Published private(set) var agentRadarConnected = false
    @Published private(set) var agentRadarSessionCount = 0
    @Published private(set) var agentRadarHiddenSessionCount = 0
    @Published private(set) var agentRadarHasActivity = false
    @Published private(set) var agentRadarHasCompletedResults = false
    @Published private(set) var agentRadarHasFailures = false
    @Published private(set) var agentRadarPreview: NSImage?
    @Published private(set) var radarBenchmarkRunning = false
    @Published private(set) var radarBenchmarkStatus: String?

    let device = DeviceController()
    let agentRadar = AgentRadarStore()
    private let profiles = ProfileStore()
    private let runner = MacroRunner()
    private let herdrProvider = HerdrCoreProvider()
    private let selectedProfileDefaultsKey = "ShortDock.selectedProfileName"
    private var herdrMonitoringStarted = false
    private var currentRadarFrame = AgentRadarFrame.empty
    private var displayedRadarFrames: [LCDArtworkSlot: AgentRadarFrame] = [:]
    private var pageTransitions = LCDPageTransitionCoordinator()
    private var radarBenchmarkTask: Task<Void, Never>?
    private var radarBenchmarkSlot: LCDArtworkSlot?
    private var radarBenchmarkShouldRestoreArtwork = true

    init(previewProfile: PadProfile? = nil) {
        if let previewProfile {
            profile = previewProfile
            profileNames = [previewProfile.name]
        } else {
            let initialNames = profiles.names()
            let preferredName = UserDefaults.standard.string(forKey: selectedProfileDefaultsKey)
            if let preferredName, let preferred = profiles.load(named: preferredName) {
                profile = preferred
                profileNames = initialNames
            } else if let initialName = initialNames.first, let initial = profiles.load(named: initialName) {
                profile = initial
                profileNames = initialNames
            } else {
                let starter = PadProfile.starter()
                try? profiles.save(starter)
                profile = starter
                profileNames = profiles.names()
            }
            UserDefaults.standard.set(profile.name, forKey: selectedProfileDefaultsKey)
        }

        runner.onStatus = { [weak self] text in self?.activity = text }
        runner.onShellRunningChanged = { [weak self] running in self?.shellCommandRunning = running }
        device.onControlEvent = { [weak self] id, isDown in
            guard isDown, let self else { return }
            let control = self.profile.control(id)
            let radarSlot = self.radarSlot(for: id)
            let visibleRadarFrame = radarSlot == nil ? nil : self.currentRadarFrame
            if let pageID = self.profile.pageID(for: id, action: control.action) {
                self.setActivePage(pageID)
                return
            }
            switch control.action {
            case .previousPage where id.hasPrefix("button"):
                self.movePage(by: -1)
                return
            case .nextPage where id.hasPrefix("button"):
                self.movePage(by: 1)
                return
            default:
                break
            }
            if PadPage.isLCDKey(id), !self.pageTransitions.isReady(
                profileID: self.profile.id,
                pageID: self.profile.activePageID
            ) { return }
            self.runner.run(control) { [weak self] dispatched in
                guard dispatched, let self, let radarSlot, let visibleRadarFrame,
                      self.profile.id == radarSlot.profileID,
                      self.profile.activePageID == radarSlot.pageID else { return }
                self.agentRadar.acknowledgeVisibleActionable(in: visibleRadarFrame)
                self.refreshRadarPresentation()
            }
        }
        device.onConnected = { [weak self] in self?.syncConfiguredImages() }
        device.onDisconnected = { [weak self] in
            guard let self else { return }
            self.pageTransitions.disconnect()
            self.displayedRadarFrames.removeAll()
            self.cancelRadarAnimationBenchmark(restoreArtwork: false)
        }
        herdrProvider.onUpdate = { [weak self] update in
            // Herdr delivers a sequence-ordered stream on one serial queue. Keep
            // that order when handing state changes to the main actor as well.
            DispatchQueue.main.async { @MainActor [weak self] in
                guard let self else { return }
                self.agentRadar.apply(update)
                self.refreshRadarPresentation()
            }
        }
        if previewProfile == nil {
            ensureAgentRadarMonitoringIfConfigured()
            device.start()
            device.setBrightness(profile.brightness)
        }
    }

#if SHORTDOCK_UI_REVIEW
    func setPreviewRadarFrame(_ frame: AgentRadarFrame) {
        currentRadarFrame = frame
        agentRadarConnected = true
        agentRadarSessionCount = frame.slots.compactMap { $0 }.count
        agentRadarHasActivity = !frame.isEmpty
        agentRadarHasCompletedResults = frame.slots.contains { $0?.state == .completed }
        agentRadarHasFailures = frame.slots.contains { $0?.state == .failed }
        if let bitmap = AgentRadarRenderer.makeBitmap(frame: frame) {
            let image = NSImage(size: NSSize(width: 64, height: 64))
            image.addRepresentation(bitmap)
            agentRadarPreview = image
        }
    }
#endif

    func control(_ id: String, pageID: String? = nil) -> ControlProfile {
        profile.control(id, pageID: pageID)
    }

    func cancelShellCommand() {
        runner.cancelShellCommand()
    }

    func updateControl(_ id: String, pageID: String? = nil, _ update: (inout ControlProfile) -> Void) {
        var value = profile.control(id, pageID: pageID)
        update(&value)
        value.id = id
        profile.setControl(value, pageID: pageID)
        persist()
    }

    func artworkSlot(for controlID: String) -> LCDArtworkSlot? {
        guard PadPage.isLCDKey(controlID) else { return nil }
        return LCDArtworkSlot(profileID: profile.id, pageID: profile.activePageID, keyID: controlID)
    }

    func radarSlot(for controlID: String, pageID: String? = nil) -> LCDArtworkSlot? {
        guard PadPage.isLCDKey(controlID) else { return nil }
        let selectedPageID = pageID ?? profile.activePageID
        guard profile.control(controlID, pageID: selectedPageID).agentRadarEnabled else { return nil }
        return LCDArtworkSlot(profileID: profile.id, pageID: selectedPageID, keyID: controlID)
    }

    func setAgentRadarEnabled(_ enabled: Bool, for controlID: String, pageID: String? = nil) {
        guard PadPage.isLCDKey(controlID) else { return }
        let selectedPageID = pageID ?? profile.activePageID
        updateControl(controlID, pageID: selectedPageID) { $0.agentRadarEnabled = enabled }
        if enabled { ensureAgentRadarMonitoringIfConfigured() }
        if selectedPageID == profile.activePageID { syncConfiguredImages(pageID: selectedPageID) }
    }

    func markVisibleCompletionsReviewed() {
        guard radarSlot(for: selectedControlID) != nil else { return }
        agentRadar.reviewVisibleCompletions(in: currentRadarFrame)
        refreshRadarPresentation()
    }

    func resolveVisibleFailures() {
        guard radarSlot(for: selectedControlID) != nil else { return }
        agentRadar.resolveVisibleFailures(in: currentRadarFrame)
        refreshRadarPresentation()
    }

    func startRadarAnimationBenchmark(fps: Int) {
        guard !radarBenchmarkRunning, [2, 4, 6, 8].contains(fps),
              let slot = radarSlot(for: selectedControlID), device.isConnected,
              pageTransitions.isReady(for: slot),
              let key = Int(slot.keyID.dropFirst(3)) else {
            radarBenchmarkStatus = "Connect the N3 and enable Agent Radar on an LCD key first"
            return
        }
        let profileID = slot.profileID
        let pageID = slot.pageID
        let frames = AgentRadarRenderer.breathingFrames(for: AgentRadarRenderer.benchmarkFrame)
        guard !frames.isEmpty else {
            radarBenchmarkStatus = "Could not prepare the benchmark frames"
            return
        }

        radarBenchmarkRunning = true
        radarBenchmarkSlot = slot
        radarBenchmarkShouldRestoreArtwork = true
        radarBenchmarkStatus = "Testing \(fps) fps for two 3-second cycles…"
        radarBenchmarkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let startedAt = ProcessInfo.processInfo.systemUptime
            let duration: TimeInterval = 6
            let interval = 1 / TimeInterval(fps)
            var sent = 0
            var failed = 0
            var slowestWrite: TimeInterval = 0

            while !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = now - startedAt
                guard elapsed < duration,
                      self.profile.id == profileID,
                      self.profile.activePageID == pageID,
                      self.device.isConnected,
                      self.pageTransitions.isReady(profileID: profileID, pageID: pageID) else { break }

                let phase = elapsed.truncatingRemainder(dividingBy: 3) / 3
                let frameIndex = min(frames.count - 1, Int(phase * Double(frames.count)))
                let writeStartedAt = ProcessInfo.processInfo.systemUptime
                let succeeded = await self.sendBenchmarkFrame(frames[frameIndex], to: key)
                let writeDuration = ProcessInfo.processInfo.systemUptime - writeStartedAt
                slowestWrite = max(slowestWrite, writeDuration)
                if succeeded { sent += 1 } else { failed += 1 }

                let remaining = writeStartedAt + interval - ProcessInfo.processInfo.systemUptime
                if remaining > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                    } catch {
                        break
                    }
                }
            }

            self.radarBenchmarkRunning = false
            self.radarBenchmarkTask = nil
            self.radarBenchmarkSlot = nil
            self.radarBenchmarkStatus = "HID writes accepted: \(sent) · failed: \(failed) · slowest \(Int((slowestWrite * 1000).rounded())) ms"
            let shouldRestoreArtwork = self.radarBenchmarkShouldRestoreArtwork
            self.radarBenchmarkShouldRestoreArtwork = true
            if shouldRestoreArtwork && self.profile.id == profileID && self.profile.activePageID == pageID {
                self.syncConfiguredImages(pageID: pageID)
            }
        }
    }

    func cancelRadarAnimationBenchmark(restoreArtwork: Bool = true) {
        guard radarBenchmarkRunning else { return }
        radarBenchmarkShouldRestoreArtwork = restoreArtwork
        radarBenchmarkTask?.cancel()
        radarBenchmarkStatus = "Stopping benchmark…"
    }

    private func sendBenchmarkFrame(_ bitmap: NSBitmapImageRep, to key: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            let queued = device.uploadArtwork(bitmap, to: key, sourceKind: .agentRadar) { succeeded in
                continuation.resume(returning: succeeded)
            }
            if !queued { continuation.resume(returning: false) }
        }
    }

    private func ensureAgentRadarMonitoringIfConfigured() {
        guard !herdrMonitoringStarted,
              profile.pages.contains(where: { page in
                  (1...6).contains { page.control("key\($0)").agentRadarEnabled }
              }) else { return }
        herdrMonitoringStarted = true
        herdrProvider.start()
    }

    private func refreshRadarPresentation() {
        let frame = agentRadar.displayFrame()
        currentRadarFrame = frame
        agentRadarConnected = agentRadar.isConnected
        agentRadarSessionCount = agentRadar.sessionCount
        agentRadarHiddenSessionCount = agentRadar.hiddenSessionCount
        agentRadarHasActivity = frame.slots.contains { $0 != nil }
        agentRadarHasCompletedResults = frame.slots.contains { $0?.state == .completed }
        agentRadarHasFailures = frame.slots.contains { $0?.state == .failed }
        if let bitmap = AgentRadarRenderer.makeBitmap(frame: frame) {
            let image = NSImage(size: NSSize(width: 64, height: 64))
            image.addRepresentation(bitmap)
            agentRadarPreview = image
        } else {
            agentRadarPreview = nil
        }
        uploadRadarOverlayIfNeeded(frame)
    }

    func setActivePage(_ pageID: String) {
        guard profile.selectPage(pageID) else { return }
        cancelRadarAnimationBenchmark(restoreArtwork: false)
        selectedControlID = "key1"
        persist()
        syncConfiguredImages()
    }

    func renamePage(_ pageID: String, to name: String) {
        guard let index = profile.visiblePages.firstIndex(where: { $0.id == pageID }) else { return }
        profile.pages[index].name = name
        persist()
    }

    private func movePage(by offset: Int) {
        guard profile.movePage(by: offset) else { return }
        persist()
        syncConfiguredImages()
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
        cancelRadarAnimationBenchmark(restoreArtwork: false)
        profile = profiles.create(named: name)
        UserDefaults.standard.set(profile.name, forKey: selectedProfileDefaultsKey)
        profileNames = profiles.names()
        selectedControlID = "key1"
        device.setBrightness(profile.brightness)
        ensureAgentRadarMonitoringIfConfigured()
        syncConfiguredImages()
        activity = "Created profile \(profile.name)"
    }

    func loadProfile(_ name: String) {
        guard let loaded = profiles.load(named: name) else { return }
        cancelRadarAnimationBenchmark(restoreArtwork: false)
        profile = loaded
        UserDefaults.standard.set(profile.name, forKey: selectedProfileDefaultsKey)
        selectedControlID = "key1"
        device.setBrightness(profile.brightness)
        ensureAgentRadarMonitoringIfConfigured()
        syncConfiguredImages()
        activity = "Loaded profile \(name)"
    }

    func importIcon(from url: URL, for slot: LCDArtworkSlot) {
        guard slot.profileID == profile.id, PadPage.isLCDKey(slot.keyID),
              let page = profile.pages.first(where: { $0.id == slot.pageID }) else {
            activity = "The selected key changed before the image was imported"
            return
        }
        guard let key = Int(slot.keyID.dropFirst(3)) else {
            activity = "Custom icons are available on LCD keys"
            return
        }
        do {
            let filename = try profiles.copyIcon(
                from: url,
                profileName: slot.profileID,
                pageID: slot.pageID,
                controlID: slot.keyID
            )
            updateControl(slot.keyID, pageID: slot.pageID) { $0.iconFilename = filename }
            guard profile.activePageID == slot.pageID else {
                activity = "Icon saved to \(page.name); the active page was left unchanged"
                return
            }
            syncConfiguredImages(pageID: slot.pageID)
            activity = device.isConnected
                ? "Icon saved; sending to key \(key)"
                : "Icon saved locally; it will send when the device reconnects"
        } catch {
            activity = "Could not import image: \(error.localizedDescription)"
        }
    }

    func removeIcon(for controlID: String) {
        updateControl(controlID) { $0.iconFilename = nil }
        if PadPage.isLCDKey(controlID) { syncConfiguredImages() }
        activity = "Removed the saved icon"
    }

    func iconURL(for controlID: String, pageID: String? = nil) -> URL? {
        let selectedPageID = pageID ?? profile.activePageID
        return profiles.iconURL(
            profileName: profile.name,
            pageID: selectedPageID,
            filename: profile.control(controlID, pageID: selectedPageID).iconFilename
        )
    }

    func uploadSelectedArt() {
        guard selectedControlID.hasPrefix("key"),
              let key = Int(selectedControlID.dropFirst(3)), (1...6).contains(key) else {
            activity = "Select one of the six LCD keys first"
            return
        }
        if radarSlot(for: selectedControlID) != nil {
            syncConfiguredImages()
        } else {
            uploadArt(for: key, pageID: profile.activePageID)
        }
    }

    func syncConfiguredImages(pageID requestedPageID: String? = nil) {
        cancelRadarAnimationBenchmark(restoreArtwork: false)
        guard device.isConnected else { return }
        let profileID = profile.id
        let pageID = requestedPageID ?? profile.activePageID
        guard pageID == profile.activePageID,
              let page = profile.pages.first(where: { $0.id == pageID }) else { return }

        let transition = pageTransitions.begin(profileID: profileID, pageID: pageID)
        device.setLatestArtworkVersion(transition.version)
        displayedRadarFrames = displayedRadarFrames.filter { $0.key.profileID != profileID }
        refreshRadarPresentationWithoutUpload()
        let radarFrame = currentRadarFrame
        var radarSlots: [LCDArtworkSlot: AgentRadarFrame] = [:]
        var images: [LCDArtworkUpload] = []
        for key in 1...6 {
            let id = "key\(key)"
            let control = profile.control(id, pageID: pageID)
            if control.agentRadarEnabled, !radarFrame.isEmpty {
                if let bitmap = AgentRadarRenderer.makeBitmap(frame: radarFrame) {
                    let slot = LCDArtworkSlot(profileID: profileID, pageID: pageID, keyID: id)
                    images.append(LCDArtworkUpload(key: key, bitmap: bitmap, sourceKind: .agentRadar))
                    radarSlots[slot] = radarFrame
                    continue
                }
            }
            if let bitmap = baseArtwork(for: key, pageID: pageID) ?? KeyArtRenderer.makeBlankBitmap() {
                images.append(LCDArtworkUpload(key: key, bitmap: bitmap, sourceKind: .configured))
            }
        }

        guard images.count == 6 else {
            _ = pageTransitions.finish(transition, succeeded: false)
            activity = "Could not prepare all six keys for page \(page.name)"
            return
        }

        let queued = device.uploadArtworkBatch(images, operationVersion: transition.version) { [weak self] succeeded in
            guard let self, self.pageTransitions.finish(transition, succeeded: succeeded) else { return }
            guard self.profile.id == profileID, self.profile.activePageID == pageID else { return }
            if succeeded {
                self.displayedRadarFrames.merge(radarSlots) { _, new in new }
                self.activity = "Synced page \(page.name) · HID writes accepted"
                self.uploadRadarOverlayIfNeeded(self.currentRadarFrame)
            } else {
                self.displayedRadarFrames = self.displayedRadarFrames.filter { $0.key.profileID != profileID }
                self.activity = "Page \(page.name) sync interrupted; LCD actions are paused until sync succeeds"
            }
        }
        if !queued {
            _ = pageTransitions.finish(transition, succeeded: false)
            activity = "Page \(page.name) is waiting for a successful device sync"
        } else {
            activity = "Syncing page \(page.name)…"
        }
    }

    func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    private func uploadArt(for key: Int, pageID: String) {
        let id = "key\(key)"
        guard profile.pages.contains(where: { $0.id == pageID }) else { return }
        let profileID = profile.id
        let control = profile.control(id, pageID: pageID)
        let title = control.title.isEmpty ? "Key \(key)" : control.title
        guard let bitmap = KeyArtRenderer.makeBitmap(title: title, iconURL: iconURL(for: id, pageID: pageID)) else {
            activity = "Could not render a 64 × 64 JPEG for key \(key)"
            return
        }
        let queued = device.uploadArtwork(bitmap, to: key, sourceKind: .configured) { [weak self] succeeded in
            guard let self, self.profile.id == profileID, self.profile.activePageID == pageID else { return }
            self.activity = succeeded ? "Sent key art to key \(key)" : "Could not send key art to key \(key)"
        }
        if queued, profile.id == profileID, profile.activePageID == pageID { activity = "Sending key art to key \(key)…" }
    }

    private func refreshRadarPresentationWithoutUpload() {
        currentRadarFrame = agentRadar.displayFrame()
        agentRadarConnected = agentRadar.isConnected
        agentRadarSessionCount = agentRadar.sessionCount
        agentRadarHiddenSessionCount = agentRadar.hiddenSessionCount
        agentRadarHasActivity = currentRadarFrame.slots.contains { $0 != nil }
        agentRadarHasCompletedResults = currentRadarFrame.slots.contains { $0?.state == .completed }
        agentRadarHasFailures = currentRadarFrame.slots.contains { $0?.state == .failed }
        if let bitmap = AgentRadarRenderer.makeBitmap(frame: currentRadarFrame) {
            let image = NSImage(size: NSSize(width: 64, height: 64))
            image.addRepresentation(bitmap)
            agentRadarPreview = image
        } else {
            agentRadarPreview = nil
        }
    }

    private func uploadRadarOverlayIfNeeded(_ frame: AgentRadarFrame) {
        guard device.isConnected,
              pageTransitions.isReady(profileID: profile.id, pageID: profile.activePageID) else { return }
        for key in 1...6 {
            let id = "key\(key)"
            guard let slot = radarSlot(for: id) else { continue }
            if radarBenchmarkRunning && radarBenchmarkSlot == slot { continue }
            if frame.isEmpty {
                guard displayedRadarFrames.removeValue(forKey: slot) != nil else { continue }
                guard let bitmap = baseArtwork(for: key, pageID: slot.pageID) else { continue }
                _ = device.uploadArtwork(bitmap, to: key, sourceKind: .configured)
                continue
            }
            guard displayedRadarFrames[slot] != frame,
                  let bitmap = AgentRadarRenderer.makeBitmap(frame: frame) else { continue }
            let profileID = slot.profileID
            let pageID = slot.pageID
            if device.uploadArtwork(bitmap, to: key, sourceKind: .agentRadar, completion: { [weak self] succeeded in
                guard let self, self.profile.id == profileID, self.profile.activePageID == pageID else { return }
                if !succeeded { self.displayedRadarFrames.removeValue(forKey: slot) }
            }) {
                displayedRadarFrames[slot] = frame
            }
        }
    }

    private func baseArtwork(for key: Int, pageID: String) -> NSBitmapImageRep? {
        let id = "key\(key)"
        let control = profile.control(id, pageID: pageID)
        let resolvedIconURL = iconURL(for: id, pageID: pageID)
        let hasConfiguredArt = resolvedIconURL != nil
            || !control.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasConfiguredArt else { return KeyArtRenderer.makeBlankBitmap() }
        return KeyArtRenderer.makeBitmap(
            title: control.title.isEmpty ? "Key \(key)" : control.title,
            iconURL: resolvedIconURL
        )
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
