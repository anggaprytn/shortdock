import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var profile: PadProfile
    @Published var profileNames: [String]
    @Published var selectedControlID = "key1"
    @Published var activity = "Profiles are saved locally as you edit."
    @Published private(set) var inputPermissionStatus = InputPermissionStatus.current()
    @Published var shellCommandRunning = false
    @Published private(set) var agentRadarConnected = false
    @Published private(set) var agentRadarSessionCount = 0
    @Published private(set) var agentRadarHiddenSessionCount = 0
    @Published private(set) var agentRadarHasActivity = false
    @Published private(set) var agentRadarHasCompletedResults = false
    @Published private(set) var agentRadarHasFailures = false
    @Published private(set) var agentRadarPreview: NSImage?
    @Published var configurationIssue: String?
    @Published var backupImportPreview: PortableBackupPreview?
    @Published private(set) var importedLiveTileCommandsPaused = false
    @Published private(set) var liveTileStates: [LiveTileSourceKey: LiveTileState] = [:]
    @Published private(set) var liveTilePreviews: [LiveTileSourceKey: NSImage] = [:]
    @Published private(set) var externalConnections: [ExternalConnectionConfiguration] = []
    @Published private(set) var globalCoolifyDeploymentOverlay = GlobalCoolifyDeploymentOverlayConfiguration.defaults
    @Published private(set) var coolifyConnectionRuntime: [String: CoolifyConnectionRuntimeSummary] = [:]
    @Published private(set) var customLiveTileTestState: LiveTileConnectionTestState = .idle
    @Published private(set) var radarBenchmarkRunning = false
    @Published private(set) var radarBenchmarkStatus: String?

    let device = DeviceController()
    let agentRadar = AgentRadarStore()
    private let profiles = ProfileStore()
    private let externalConnectionStore = ExternalConnectionStore()
    private let externalCredentialStore: any ExternalCredentialStoring = KeychainCredentialStore()
    private let coolifyStateStore = CoolifyStateStore()
    private let runner = MacroRunner()
    private let herdrProvider = HerdrCoreProvider()
    private let liveTileRenderer = UniversalLiveTileRenderer()
    private let systemStatsRenderer = SystemStatsArtworkRenderer()
    private let networkLiveTileRenderer = NetworkLiveTileArtworkRenderer()
    private let analogClockTicker = AnalogClockMinuteTicker()
    private let calendarDialTicker = CalendarDialMidnightTicker()
    private let selectedProfileDefaultsKey = "ShortDock.selectedProfileName"
    private var herdrMonitoringStarted = false
    private var currentRadarFrame = AgentRadarFrame.empty
    private var displayedRadarFrames: [LCDArtworkSlot: AgentRadarFrame] = [:]
    private var liveTileMonitors: [LiveTileSourceKey: LiveTileMonitor] = [:]
    private var coolifyConnectionMonitors: [String: CoolifyConnectionMonitor] = [:]
    private var displayedLiveTileArtwork: [LCDArtworkSlot: Data] = [:]
    private var displayedGlobalCoolifyOverlays: [LCDArtworkSlot: Data] = [:]
    private var liveTileTestToken: LiveTileCancellationToken?
    private var liveTileTestGeneration: UInt64 = 0
    private var pageTransitions = LCDPageTransitionCoordinator()
    private var systemVolumeFeedbackSession: SystemVolumeFeedbackSession?
    private var systemVolumeFeedbackTask: Task<Void, Never>?
    private var systemVolumeFeedbackGeneration: UInt64 = 0
    private var systemVolumeFeedbackState = SystemVolumeFeedbackState.unavailable
    private var spotifyRotaryFeedbackSession: SpotifyRotaryFeedbackSession?
    private var spotifyRotaryFeedbackTask: Task<Void, Never>?
    private var spotifyRotaryFeedbackRetryTask: Task<Void, Never>?
    private var spotifyRotaryFeedbackRequestTask: Task<Void, Never>?
    private var spotifyRotaryFeedbackRequestToken: LiveTileCancellationToken?
    private var spotifyRotaryFeedbackGeneration: UInt64 = 0
    private var deferredTransientArtworkRestores: Set<LCDArtworkSlot> = []
    private var radarBenchmarkTask: Task<Void, Never>?
    private var radarBenchmarkSlot: LCDArtworkSlot?
    private var radarBenchmarkShouldRestoreArtwork = true
    private var appActivationObserver: NSObjectProtocol?
    private var workspaceWillSleepObserver: NSObjectProtocol?
    private var workspaceDidWakeObserver: NSObjectProtocol?
    private var systemClockObserver: NSObjectProtocol?
    private var systemTimeZoneObserver: NSObjectProtocol?
    private var calendarDayObserver: NSObjectProtocol?
    private var backupInspection: PortableBackupInspection?
    private var configurationWritesBlocked = false

    init(previewProfile: PadProfile? = nil) {
        if let previewProfile {
            profile = previewProfile
            profileNames = [previewProfile.name]
        } else {
            do {
                let initialNames = try profiles.names()
                profileNames = initialNames
                if initialNames.isEmpty {
                    let starter = PadProfile.starter()
                    try profiles.save(starter, reason: "initial-profile")
                    profile = starter
                    profileNames = try profiles.names()
                    UserDefaults.standard.set(profile.name, forKey: selectedProfileDefaultsKey)
                } else {
                    let preferredName = UserDefaults.standard.string(forKey: selectedProfileDefaultsKey)
                    let candidates = preferredName.map { initialNames.contains($0) ? [$0] : initialNames } ?? initialNames
                    var loaded: LoadedProfile?
                    var failedProfiles: [String] = []
                    for name in candidates {
                        do {
                            loaded = try profiles.load(named: name)
                            break
                        } catch {
                            failedProfiles.append("\(name): \(error.localizedDescription)")
                            if preferredName == name { break }
                        }
                    }
                    if let loaded {
                        var selectedProfile = loaded.profile
                        let workspaceMigrationNeeded = selectedProfile.migrateWorkspaceNavigationPresetMappings()
                        if loaded.requiresSchemaMigration || workspaceMigrationNeeded {
                            do {
                                try profiles.save(
                                    selectedProfile,
                                    preferences: PortableAppPreferences(
                                        appearance: UserDefaults.standard.string(forKey: ShortDockPreferenceKeys.appearance) ?? "dark",
                                        selectedProfileName: selectedProfile.name
                                    ),
                                    reason: "schema-migration"
                                )
                            } catch {
                                configurationIssue = "Loaded \(selectedProfile.name), but its safe migration could not be saved. The original is preserved. \(error.localizedDescription)"
                                configurationWritesBlocked = true
                            }
                        }
                        profile = selectedProfile
                        if let failure = failedProfiles.first {
                            configurationIssue = "Some saved profiles could not be loaded and remain untouched. \(failure)"
                            configurationWritesBlocked = true
                        } else if let preferredName, !initialNames.contains(preferredName) {
                            configurationIssue = "The previously selected profile ‘\(preferredName)’ is missing. Loaded \(selectedProfile.name); other files were left untouched."
                        }
                        profileNames = try profiles.names()
                        UserDefaults.standard.set(profile.name, forKey: selectedProfileDefaultsKey)
                    } else {
                        let damagedName = preferredName ?? initialNames.first ?? "Default"
                        profile = PadProfile.starter(named: damagedName)
                        configurationWritesBlocked = true
                        configurationIssue = "No saved profile could be read. Existing files were preserved and will not be replaced by defaults. \(failedProfiles.joined(separator: " · "))"
                    }
                }
            } catch {
                profile = PadProfile.starter()
                profileNames = []
                configurationWritesBlocked = true
                configurationIssue = "Configuration storage could not be read. ShortDock is using an in-memory safe view and will not save defaults. \(error.localizedDescription)"
            }
        }

        if let radarIssue = agentRadar.persistenceIssue {
            if let configurationIssue {
                self.configurationIssue = "\(configurationIssue) \(radarIssue)"
            } else {
                configurationIssue = radarIssue
            }
        }
        if previewProfile == nil {
            do {
                let archive = try externalConnectionStore.load()
                externalConnections = archive.connections
                globalCoolifyDeploymentOverlay = archive.globalDeploymentOverlay
            } catch {
                let message = "Saved Connections could not be read. Existing settings were left untouched. \(error.localizedDescription)"
                configurationIssue = configurationIssue.map { "\($0) \(message)" } ?? message
            }
        }
        agentRadar.onPersistenceIssue = { [weak self] issue in
            self?.configurationIssue = issue
        }

        runner.onStatus = { [weak self] text in
            self?.activity = text
            self?.device.recordActionTrace(text)
        }
        runner.onShellRunningChanged = { [weak self] running in self?.shellCommandRunning = running }
        device.onControlEvent = { [weak self] id, isDown in
            guard let self else { return }
            let control = self.profile.control(id)
            guard isDown else {
                self.device.recordActionTrace("\(id) released · action runs on press only")
                return
            }
            if PadPage.isLCDKey(id) {
                self.acknowledgeCoolifyFailures(for: control, controlID: id, pageID: self.profile.activePageID)
            }
            self.device.recordActionTrace("Resolved \(id) → \(Self.actionDescription(control))")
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
            let eventProfileID = self.profile.id
            let eventPageID = self.profile.activePageID
            let knownSpotifyTrackID = self.spotifyNowPlayingSnapshot?.trackID
            let showsVolumeFeedback = Self.isSystemVolumeFeedbackAction(id: id, control: control)
            let requestsSpotifyRefresh = control.action == .systemMediaKey
                && [.previousTrack, .playPause, .nextTrack].contains(control.systemMediaKey)
            let spotifyRotaryFeedbackAction = PadProfile.spotifyRotaryFeedbackAction(for: id, control: control)
            let cancelsPendingSpotifyFeedback = id == "knob1Press"
                && control.action == .systemMediaKey
                && control.systemMediaKey == .playPause
            self.runner.run(control) { [weak self] dispatched in
                guard dispatched, let self else { return }
                if showsVolumeFeedback,
                   self.profile.id == eventProfileID,
                   self.profile.activePageID == eventPageID {
                    self.showSystemVolumeFeedback(profileID: eventProfileID, pageID: eventPageID)
                }
                if requestsSpotifyRefresh {
                    if cancelsPendingSpotifyFeedback {
                        self.cancelPendingSpotifyRotaryFeedbackRefresh()
                    }
                    if let spotifyRotaryFeedbackAction,
                       self.profile.spotifyRotaryFeedback.isEnabled,
                       self.profile.id == eventProfileID,
                       self.profile.activePageID == eventPageID {
                        self.beginSpotifyRotaryFeedback(
                            action: spotifyRotaryFeedbackAction,
                            knownPreviousTrackID: knownSpotifyTrackID,
                            profileID: eventProfileID,
                            pageID: eventPageID
                        )
                    } else {
                        self.requestSpotifyNowPlayingRefresh()
                    }
                }
                guard let radarSlot, let visibleRadarFrame,
                      self.profile.id == radarSlot.profileID,
                      self.profile.activePageID == radarSlot.pageID else { return }
                self.agentRadar.acknowledgeVisibleActionable(in: visibleRadarFrame)
                self.refreshRadarPresentation()
            }
        }
        device.onConnected = { [weak self] in
            self?.syncConfiguredImages()
            self?.configureLiveTileMonitoring()
        }
        device.onDisconnected = { [weak self] in
            guard let self else { return }
            self.cancelSystemVolumeFeedback(restoreUnderlying: false)
            self.cancelSpotifyRotaryFeedback(restoreUnderlying: false)
            self.pageTransitions.disconnect()
            self.displayedRadarFrames.removeAll()
            self.displayedLiveTileArtwork.removeAll()
            self.displayedGlobalCoolifyOverlays.removeAll()
            self.analogClockTicker.setEnabled(false)
            self.calendarDialTicker.setEnabled(false)
            self.cancelCustomLiveTileTest()
            self.liveTileMonitors.values.forEach { $0.setEnabled(false) }
            self.liveTileMonitors.removeAll()
            self.coolifyConnectionMonitors.values.forEach { $0.setEnabled(false) }
            self.invalidateSpotifyNowPlayingState()
            self.cancelRadarAnimationBenchmark(restoreArtwork: false)
        }
        appActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshInputPermissionStatus()
                self.calendarDialTicker.refreshImmediately()
            }
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceWillSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: NSWorkspace.shared,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.liveTileMonitors.values.forEach { $0.setEnabled(false) }
                self.liveTileMonitors.removeAll()
                self.analogClockTicker.setEnabled(false)
                self.calendarDialTicker.setEnabled(false)
                self.coolifyConnectionMonitors.values.forEach { $0.setEnabled(false) }
                self.cancelSystemVolumeFeedback(restoreUnderlying: false)
                self.cancelSpotifyRotaryFeedback(restoreUnderlying: false)
                self.invalidateSpotifyNowPlayingState()
            }
        }
        workspaceDidWakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: NSWorkspace.shared,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, self.device.isConnected else { return }
                self.syncConfiguredImages()
                self.configureLiveTileMonitoring()
            }
        }
        systemClockObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.analogClockTicker.refreshImmediately()
                self?.calendarDialTicker.refreshImmediately()
            }
        }
        systemTimeZoneObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.analogClockTicker.refreshImmediately()
                self?.calendarDialTicker.refreshImmediately()
            }
        }
        calendarDayObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.calendarDialTicker.refreshImmediately() }
        }
        analogClockTicker.onMinute = { [weak self] in
            guard let self else { return }
            self.refreshLiveTilePreview(for: .analogClock)
            self.uploadLiveTileArtworkIfNeeded()
        }
        calendarDialTicker.onDateChanged = { [weak self] in
            guard let self else { return }
            self.refreshLiveTilePreview(for: .calendarDial)
            self.uploadLiveTileArtworkIfNeeded()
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
        refreshLiveTilePreviews()
        configureLiveTileMonitoring()
    }

    deinit {
        if let appActivationObserver {
            NotificationCenter.default.removeObserver(appActivationObserver)
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        if let workspaceWillSleepObserver { workspaceCenter.removeObserver(workspaceWillSleepObserver) }
        if let workspaceDidWakeObserver { workspaceCenter.removeObserver(workspaceDidWakeObserver) }
        if let systemClockObserver { NotificationCenter.default.removeObserver(systemClockObserver) }
        if let systemTimeZoneObserver { NotificationCenter.default.removeObserver(systemTimeZoneObserver) }
        if let calendarDayObserver { NotificationCenter.default.removeObserver(calendarDayObserver) }
    }

    func refreshInputPermissionStatus() {
        let refreshed = InputPermissionStatus.current()
        guard refreshed != inputPermissionStatus else { return }
        inputPermissionStatus = refreshed
        activity = "macOS input permissions updated · \(refreshed.summary)"
    }

    var hasConfiguredKeyboardShortcuts: Bool {
        profile.controls.values.contains { $0.action == .shortcut }
            || profile.pages.contains { page in page.controls.values.contains { $0.action == .shortcut } }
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
            agentRadarPreview = LCDArtworkPipeline.previewImage(from: bitmap)
        }
    }

    func setPreviewLiveTileState(_ state: LiveTileState, for key: LiveTileSourceKey) {
        var states = liveTileStates
        states[key] = state
        liveTileStates = states
        refreshLiveTilePreview(for: key)
    }
#endif

    func control(_ id: String, pageID: String? = nil) -> ControlProfile {
        profile.control(id, pageID: pageID)
    }

    var tokensTodayState: LiveTileState {
        liveTileStates[.tokensToday] ?? .unavailable
    }

    var tokensTodayPreview: NSImage? {
        liveTilePreviews[.tokensToday]
    }

    var isCustomLiveTileTestRunning: Bool {
        if case .running = customLiveTileTestState { return true }
        return false
    }

    func liveTileSourceKey(for control: ControlProfile) -> LiveTileSourceKey? {
        switch control.display {
        case .tokensToday:
            return .tokensToday
        case .systemStats:
            return .systemStats
        case .network:
            return .network(control.network)
        case .customLiveTile:
            return .custom(control.customLiveTile)
        case .spotifyNowPlaying:
            return .spotifyNowPlaying
        case .analogClock:
            return .analogClock
        case .calendarDial:
            return .calendarDial
        case .coolifyDeployments:
            guard let connectionID = control.coolifyConnectionID, !connectionID.isEmpty else { return nil }
            return .coolify(connectionID)
        case .staticArtwork, .agentRadar:
            return nil
        }
    }

    func liveTilePreview(for control: ControlProfile) -> NSImage? {
        if let keyNumber = Int(control.id.dropFirst(3)),
           (1...6).contains(keyNumber),
           let overlay = globalCoolifyOverlayBitmap(for: keyNumber) {
            return Self.image(from: overlay)
        }
        guard let key = liveTileSourceKey(for: control) else { return nil }
        if key == .spotifyNowPlaying {
            let state = liveTileStates[key] ?? .unavailable
            if let bitmap = SpotifyNowPlayingArtworkRenderer.render(state.payload?.spotify) {
                return Self.image(from: bitmap)
            }
            guard let keyNumber = Int(control.id.dropFirst(3)), (1...6).contains(keyNumber),
                  let bitmap = KeyArtRenderer.makeBitmap(
                    title: control.title.isEmpty ? "Key \(keyNumber)" : control.title,
                    iconURL: iconURL(for: control.id, pageID: profile.activePageID)
                  ) else { return nil }
            return Self.image(from: bitmap)
        }
        if case .coolify = key {
            let snapshot = liveTileStates[key]?.payload?.coolify ?? CoolifyRadarSnapshot(
                activeDeploymentCount: 0,
                unacknowledgedFailureCount: 0,
                unknownDeploymentCount: 0,
                recentSuccessUntil: nil,
                lastSuccessfulSync: nil,
                health: .unavailable
            )
            if let bitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: snapshot) {
                return Self.image(from: bitmap)
            }
            guard let keyNumber = Int(control.id.dropFirst(3)), (1...6).contains(keyNumber),
                  let bitmap = baseArtwork(for: keyNumber, pageID: profile.activePageID) else { return nil }
            return Self.image(from: bitmap)
        }
        if control.display == .systemStats {
            return makeSystemStatsPreview(
                state: liveTileStates[key] ?? .unavailable,
                configuration: control.systemStats
            )
        }
        return liveTilePreviews[key]
    }

    func isGlobalCoolifyOverlayVisible(for control: ControlProfile) -> Bool {
        guard let keyNumber = Int(control.id.dropFirst(3)),
              (1...6).contains(keyNumber) else { return false }
        return globalCoolifyOverlayBitmap(for: keyNumber) != nil
    }

    var spotifyNowPlayingSnapshot: SpotifyNowPlayingSnapshot? {
        liveTileStates[.spotifyNowPlaying]?.payload?.spotify
    }

    var spotifyNowPlayingSourceSummary: String {
        guard let snapshot = spotifyNowPlayingSnapshot else { return "Waiting for Spotify playback metadata" }
        switch snapshot.state {
        case .playing:
            return snapshot.hasDisplayableArtwork ? "Playing · album artwork live" : "Playing · static artwork fallback"
        case .paused:
            return snapshot.hasDisplayableArtwork ? "Paused · album artwork retained" : "Paused · static artwork fallback"
        case .stopped:
            return "Spotify stopped · static artwork shown"
        case .closed:
            return "Spotify is closed · static artwork shown"
        case .automationDenied:
            return "Spotify Automation access was denied · static artwork shown"
        case .unavailable:
            return "Spotify metadata unavailable · static artwork shown"
        }
    }

    func liveTileState(for control: ControlProfile) -> LiveTileState {
        guard let key = liveTileSourceKey(for: control) else { return .unavailable }
        return liveTileStates[key] ?? .unavailable
    }

    func setCoolifyConnection(_ connectionID: String?, for controlID: String, pageID: String? = nil) {
        updateControl(controlID, pageID: pageID) { control in
            control.coolifyConnectionID = connectionID
        }
        configureCoolifyConnectionMonitoring()
        refreshLiveTilePreviews()
        uploadLiveTileArtworkIfNeeded()
    }

    func setGlobalCoolifyDeploymentOverlay(_ configuration: GlobalCoolifyDeploymentOverlayConfiguration) {
        let normalized = GlobalCoolifyDeploymentOverlayConfiguration(
            isEnabled: configuration.isEnabled,
            targetKey: configuration.targetKey,
            successDurationSeconds: configuration.successDurationSeconds
        )
        guard globalCoolifyDeploymentOverlay != normalized else { return }
        let archive = ExternalConnectionArchive(
            connections: externalConnections,
            globalDeploymentOverlay: normalized
        )
        do {
            try externalConnectionStore.save(archive)
            globalCoolifyDeploymentOverlay = normalized
            configureCoolifyConnectionMonitoring()
            if device.isConnected { syncConfiguredImages() }
        } catch {
            configurationIssue = "Global Coolify deployment overlay settings were not saved. \(error.localizedDescription)"
        }
    }

    func coolifyConnectionStatusSummary(for connectionID: String) -> String {
        if let runtime = coolifyConnectionRuntime[connectionID] {
            let lastSync = runtime.lastSuccessfulSync.map(Self.shortDateTime) ?? "never"
            switch runtime.health {
            case .fresh:
                return runtime.message == "Connected · read-only deployment status"
                    ? "Connected · last sync \(lastSync)"
                    : "\(runtime.message) · last sync \(lastSync)"
            case .stale: return "\(runtime.message) · last successful sync \(lastSync)"
            case .unavailable: return runtime.message
            }
        }
        do {
            return try externalCredentialStore.credential(for: connectionID) == nil
                ? "Credential re-entry required"
                : "Waiting for device connection"
        } catch {
            return "Keychain credential unavailable"
        }
    }

    func testCoolifyConnection(
        configuration: ExternalConnectionConfiguration,
        token: String
    ) async throws -> CoolifyConnectionTestResult {
        _ = try configuration.validatedOrigin()
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedToken: String?
        if cleanToken.isEmpty {
            storedToken = try externalCredentialStore.credential(for: configuration.id)
        } else {
            storedToken = cleanToken
        }
        guard let storedToken, !storedToken.isEmpty else { throw ExternalConnectionError.credentialUnavailable }
        return try await CoolifyDeploymentAPIClient(connection: configuration).testConnection(token: storedToken)
    }

    @discardableResult
    func saveCoolifyConnection(
        id: String?,
        name: String,
        instanceURL: String,
        pollingIntervalSeconds: Int,
        token: String
    ) throws -> ExternalConnectionConfiguration {
        let connectionID = id ?? UUID().uuidString
        let configuration = ExternalConnectionConfiguration(
            id: connectionID,
            provider: .coolify,
            name: name,
            instanceURL: instanceURL,
            pollingIntervalSeconds: pollingIntervalSeconds
        )
        _ = try configuration.validatedOrigin()
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            try externalCredentialStore.setCredential(cleanToken, for: connectionID)
        } else if try externalCredentialStore.credential(for: connectionID) == nil {
            throw ExternalConnectionError.credentialUnavailable
        }

        var connections = externalConnections.filter { $0.id != connectionID }
        connections.append(configuration)
        connections.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let archive = ExternalConnectionArchive(
            connections: connections,
            globalDeploymentOverlay: globalCoolifyDeploymentOverlay
        )
        try externalConnectionStore.save(archive)
        externalConnections = connections
        configureCoolifyConnectionMonitoring()
        return configuration
    }

    private static func shortDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private static func image(from bitmap: NSBitmapImageRep) -> NSImage {
        LCDArtworkPipeline.previewImage(from: bitmap)
    }

    private func invalidateSpotifyNowPlayingState() {
        var states = liveTileStates
        states[.spotifyNowPlaying] = .unavailable
        liveTileStates = states
        var previews = liveTilePreviews
        previews.removeValue(forKey: .spotifyNowPlaying)
        liveTilePreviews = previews
    }

    private func requestSpotifyNowPlayingRefresh() {
        requestSpotifyNowPlayingRefresh(completion: nil)
    }

    private func requestSpotifyNowPlayingRefresh(
        completion: ((SpotifyNowPlayingSnapshot?) -> Void)?
    ) {
        if let monitor = liveTileMonitors[.spotifyNowPlaying], monitor.isEnabled {
            monitor.requestImmediateRefresh { payload in
                completion?(payload?.spotify)
            }
            return
        }
        guard let completion else { return }

        spotifyRotaryFeedbackRequestToken?.cancel()
        spotifyRotaryFeedbackRequestTask?.cancel()
        let token = LiveTileCancellationToken()
        spotifyRotaryFeedbackRequestToken = token
        let source = SpotifyNowPlayingDataSource()
        spotifyRotaryFeedbackRequestTask = Task { @MainActor [weak self] in
            let payload = await Task.detached(priority: .userInitiated) { () -> LiveTilePayload? in
                let deadline = ProcessInfo.processInfo.systemUptime + 10
                while !token.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
                    do {
                        return try LiveTileExecutionGate.run(
                            key: source.executionKey,
                            cancellation: token
                        ) {
                            try source.collect(cancellation: token)
                        }
                    } catch let error as LiveTileExecutionError where error == .alreadyRunning {
                        do {
                            try await Task.sleep(nanoseconds: 100_000_000)
                        } catch {
                            return nil
                        }
                    } catch {
                        return nil
                    }
                }
                return nil
            }.value
            guard let self, self.spotifyRotaryFeedbackRequestToken === token else { return }
            self.spotifyRotaryFeedbackRequestToken = nil
            self.spotifyRotaryFeedbackRequestTask = nil
            completion(payload?.spotify)
        }
    }

    private func beginSpotifyRotaryFeedback(
        action: SystemMediaKeyAction,
        knownPreviousTrackID: String?,
        profileID: String,
        pageID: String
    ) {
        let configuration = profile.spotifyRotaryFeedback
        guard configuration.isEnabled,
              action == .nextTrack || action == .previousTrack,
              profile.id == profileID,
              profile.activePageID == pageID,
              device.isConnected,
              (1...6).contains(configuration.targetKey) else { return }

        cancelPendingSpotifyRotaryFeedbackRefresh()
        spotifyRotaryFeedbackGeneration &+= 1
        let generation = spotifyRotaryFeedbackGeneration
        let slot = LCDArtworkSlot(
            profileID: profileID,
            pageID: pageID,
            keyID: "key\(configuration.targetKey)"
        )
        requestSpotifyNowPlayingRefresh { [weak self] snapshot in
            self?.handleSpotifyRotaryFeedbackRefresh(
                snapshot,
                knownPreviousTrackID: knownPreviousTrackID,
                slot: slot,
                generation: generation,
                attempt: 0
            )
        }
    }

    private func handleSpotifyRotaryFeedbackRefresh(
        _ snapshot: SpotifyNowPlayingSnapshot?,
        knownPreviousTrackID: String?,
        slot: LCDArtworkSlot,
        generation: UInt64,
        attempt: Int
    ) {
        guard spotifyRotaryFeedbackGeneration == generation,
              profile.id == slot.profileID,
              profile.activePageID == slot.pageID,
              profile.spotifyRotaryFeedback.isEnabled,
              profile.spotifyRotaryFeedback.targetKey == Int(slot.keyID.dropFirst(3)),
              device.isConnected else { return }

        if let snapshot,
           snapshot.state == .playing || snapshot.state == .paused,
           let trackID = snapshot.trackID,
           knownPreviousTrackID.map({ $0 != trackID }) ?? true {
            if snapshot.hasDisplayableArtwork {
                showSpotifyRotaryFeedback(snapshot, slot: slot, generation: generation)
                return
            }
            guard snapshot.artworkURL != nil else { return }
        } else if let snapshot,
                  snapshot.state != .playing && snapshot.state != .paused {
            return
        }

        guard attempt < 8 else { return }
        spotifyRotaryFeedbackRetryTask?.cancel()
        spotifyRotaryFeedbackRetryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
                return
            }
            guard let self, self.spotifyRotaryFeedbackGeneration == generation else { return }
            self.requestSpotifyNowPlayingRefresh { [weak self] nextSnapshot in
                self?.handleSpotifyRotaryFeedbackRefresh(
                    nextSnapshot,
                    knownPreviousTrackID: knownPreviousTrackID,
                    slot: slot,
                    generation: generation,
                    attempt: attempt + 1
                )
            }
        }
    }

    private func showSpotifyRotaryFeedback(
        _ snapshot: SpotifyNowPlayingSnapshot,
        slot: LCDArtworkSlot,
        generation: UInt64
    ) {
        let configuration = profile.spotifyRotaryFeedback
        guard configuration.isEnabled,
              !hasCriticalCoolifyFailure(profile.control(slot.keyID, pageID: slot.pageID), slot: slot) else { return }

        if radarBenchmarkSlot == slot { cancelRadarAnimationBenchmark(restoreArtwork: false) }
        spotifyRotaryFeedbackTask?.cancel()
        spotifyRotaryFeedbackSession = SpotifyRotaryFeedbackSession(
            slot: slot,
            generation: generation,
            snapshot: snapshot,
            durationSeconds: configuration.durationSeconds,
            confirmedAtUptime: ProcessInfo.processInfo.systemUptime
        )
        uploadSpotifyRotaryFeedbackArtwork(for: slot)
        let duration = UInt64(configuration.durationSeconds) * 1_000_000_000
        spotifyRotaryFeedbackTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: duration)
            } catch {
                return
            }
            self?.finishSpotifyRotaryFeedback(generation: generation)
        }
    }

    private func uploadSpotifyRotaryFeedbackArtwork(for slot: LCDArtworkSlot) {
        guard let session = spotifyRotaryFeedbackSession,
              session.slot == slot,
              !hasCriticalCoolifyFailure(profile.control(slot.keyID, pageID: slot.pageID), slot: slot),
              systemVolumeFeedbackSession?.slot != slot,
              device.isConnected,
              profile.id == slot.profileID,
              profile.activePageID == slot.pageID,
              pageTransitions.isReady(for: slot),
              let key = Int(slot.keyID.dropFirst(3)),
              let bitmap = SpotifyNowPlayingArtworkRenderer.render(session.snapshot) else { return }
        _ = device.uploadArtwork(
            bitmap,
            to: key,
            updatesStatus: false
        )
    }

    private func finishSpotifyRotaryFeedback(generation: UInt64) {
        guard let session = spotifyRotaryFeedbackSession,
              session.generation == generation else { return }
        spotifyRotaryFeedbackTask = nil
        spotifyRotaryFeedbackSession = nil
        restoreUnderlyingArtwork(for: session.slot)
    }

    private func cancelSpotifyRotaryFeedback(restoreUnderlying: Bool) {
        let previous = spotifyRotaryFeedbackSession
        cancelPendingSpotifyRotaryFeedbackRefresh()
        spotifyRotaryFeedbackTask?.cancel()
        spotifyRotaryFeedbackTask = nil
        spotifyRotaryFeedbackSession = nil
        if restoreUnderlying, let previous {
            restoreUnderlyingArtwork(for: previous.slot)
        } else if let previous {
            deferredTransientArtworkRestores.remove(previous.slot)
        }
    }

    private func cancelPendingSpotifyRotaryFeedbackRefresh() {
        spotifyRotaryFeedbackGeneration &+= 1
        spotifyRotaryFeedbackRetryTask?.cancel()
        spotifyRotaryFeedbackRequestToken?.cancel()
        spotifyRotaryFeedbackRequestTask?.cancel()
        spotifyRotaryFeedbackRetryTask = nil
        spotifyRotaryFeedbackRequestToken = nil
        spotifyRotaryFeedbackRequestTask = nil
        liveTileMonitors[.spotifyNowPlaying]?.cancelPendingImmediateRefreshCompletions()
    }

    func cancelShellCommand() {
        runner.cancelShellCommand()
    }

    func updateControl(_ id: String, pageID: String? = nil, _ update: (inout ControlProfile) -> Void) {
        let previous = profile.control(id, pageID: pageID)
        var value = profile.control(id, pageID: pageID)
        update(&value)
        value.id = id
        profile.setControl(value, pageID: pageID)
        persist()
        let displayChanged = previous.display != value.display
        let liveTileChanged = previous.customLiveTile != value.customLiveTile
        let systemStatsChanged = previous.systemStats != value.systemStats
        let networkChanged = previous.network != value.network
        if displayChanged || liveTileChanged || systemStatsChanged || networkChanged {
            cancelCustomLiveTileTest()
            if value.display == .agentRadar { ensureAgentRadarMonitoringIfConfigured() }
            if let sourceKey = liveTileSourceKey(for: value) { refreshLiveTilePreview(for: sourceKey) }
            if PadPage.isLCDKey(id), (pageID ?? profile.activePageID) == profile.activePageID {
                configureLiveTileMonitoring()
                syncConfiguredImages()
            }
        }
    }

    func applyRotaryPreset(_ preset: RotaryPreset, toKnob knob: Int) {
        guard (1...3).contains(knob) else { return }
        profile.applyRotaryPreset(preset, toKnob: knob)
        persist()
        activity = preset == .custom ? "Knob \(knob) is set to Custom" : "Applied \(preset.title) to Knob \(knob)"
    }

    func applyRecommendedRotarySetup() {
        profile.applyRecommendedRotarySetup()
        persist()
        activity = "Applied recommended rotary setup"
    }

    func setSystemVolumeFeedback(_ configuration: SystemVolumeFeedbackConfiguration) {
        guard profile.systemVolumeFeedback != configuration else { return }
        profile.systemVolumeFeedback = configuration
        persist()
        cancelSystemVolumeFeedback(restoreUnderlying: true)
    }

    func setSpotifyRotaryFeedback(_ configuration: SpotifyRotaryFeedbackConfiguration) {
        guard profile.spotifyRotaryFeedback != configuration else { return }
        profile.spotifyRotaryFeedback = configuration
        persist()
        cancelSpotifyRotaryFeedback(restoreUnderlying: true)
    }

    func artworkSlot(for controlID: String) -> LCDArtworkSlot? {
        guard PadPage.isLCDKey(controlID) else { return nil }
        return LCDArtworkSlot(profileID: profile.id, pageID: profile.activePageID, keyID: controlID)
    }

    func radarSlot(for controlID: String, pageID: String? = nil) -> LCDArtworkSlot? {
        guard PadPage.isLCDKey(controlID) else { return nil }
        let selectedPageID = pageID ?? profile.activePageID
        guard profile.control(controlID, pageID: selectedPageID).display == .agentRadar else { return nil }
        return LCDArtworkSlot(profileID: profile.id, pageID: selectedPageID, keyID: controlID)
    }

    func setDisplay(_ display: DisplayKind, for controlID: String, pageID: String? = nil) {
        guard PadPage.isLCDKey(controlID) else { return }
        let selectedPageID = pageID ?? profile.activePageID
        updateControl(controlID, pageID: selectedPageID) { $0.display = display }
    }

    func testCustomLiveTile(command: String) {
        guard PadPage.isLCDKey(selectedControlID),
              control(selectedControlID).display == .customLiveTile else { return }
        cancelCustomLiveTileTest()
        let slot = LCDArtworkSlot(profileID: profile.id, pageID: profile.activePageID, keyID: selectedControlID)
        let interval = control(selectedControlID).customLiveTile.refreshIntervalSeconds
        let configuration = CustomLiveTileConfiguration(command: command, refreshIntervalSeconds: interval)
        let source = CustomLiveTileDataSource(configuration: configuration)
        let token = LiveTileCancellationToken()
        liveTileTestToken = token
        liveTileTestGeneration &+= 1
        let generation = liveTileTestGeneration
        customLiveTileTestState = .running

        Task.detached(priority: .utility) { [weak self] in
            let result: Result<LiveTilePayload, Error>
            do {
                result = .success(try LiveTileExecutionGate.run(
                    key: source.executionKey,
                    cancellation: token
                ) {
                    try source.collect(cancellation: token)
                })
            } catch {
                result = .failure(error)
            }
            await self?.completeCustomLiveTileTest(result, configuration: configuration, slot: slot, generation: generation)
        }
    }

    @MainActor
    private func completeCustomLiveTileTest(
        _ result: Result<LiveTilePayload, Error>,
        configuration: CustomLiveTileConfiguration,
        slot: LCDArtworkSlot,
        generation: UInt64
    ) {
        guard liveTileTestGeneration == generation,
              profile.id == slot.profileID,
              profile.activePageID == slot.pageID,
              selectedControlID == slot.keyID else { return }
        liveTileTestToken = nil
        updateControl(slot.keyID, pageID: slot.pageID) { $0.customLiveTile = configuration }
        switch result {
        case .success(let payload):
            customLiveTileTestState = .succeeded(payload)
            var states = liveTileStates
            var state = states[.custom(configuration)] ?? .unavailable
            state.accept(payload)
            states[.custom(configuration)] = state
            liveTileStates = states
            refreshLiveTilePreview(for: .custom(configuration))
            uploadLiveTileArtworkIfNeeded()
        case .failure(let error):
            customLiveTileTestState = .failed(error.localizedDescription)
        }
    }

    func cancelCustomLiveTileTest() {
        liveTileTestToken?.cancel()
        liveTileTestToken = nil
        liveTileTestGeneration &+= 1
        customLiveTileTestState = .idle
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
        guard systemVolumeFeedbackSession?.slot != slot else {
            radarBenchmarkStatus = "LCD volume feedback is active on this key"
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
            let queued = device.uploadArtwork(bitmap, to: key) { succeeded in
                continuation.resume(returning: succeeded)
            }
            if !queued { continuation.resume(returning: false) }
        }
    }

    private func ensureAgentRadarMonitoringIfConfigured() {
        guard !herdrMonitoringStarted,
              profile.pages.contains(where: { page in
                  (1...6).contains { page.control("key\($0)").display == .agentRadar }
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
            agentRadarPreview = LCDArtworkPipeline.previewImage(from: bitmap)
        } else {
            agentRadarPreview = nil
        }
        uploadRadarOverlayIfNeeded(frame)
    }

    func setActivePage(_ pageID: String) {
        guard profile.selectPage(pageID) else { return }
        invalidateSpotifyNowPlayingState()
        cancelSystemVolumeFeedback(restoreUnderlying: false)
        cancelSpotifyRotaryFeedback(restoreUnderlying: false)
        cancelCustomLiveTileTest()
        cancelRadarAnimationBenchmark(restoreArtwork: false)
        selectedControlID = "key1"
        persist()
        configureLiveTileMonitoring()
        refreshLiveTilePreviews()
        syncConfiguredImages()
    }

    func renamePage(_ pageID: String, to name: String) {
        guard let index = profile.visiblePages.firstIndex(where: { $0.id == pageID }) else { return }
        profile.pages[index].name = name
        persist()
    }

    private func movePage(by offset: Int) {
        guard profile.movePage(by: offset) else { return }
        invalidateSpotifyNowPlayingState()
        cancelSystemVolumeFeedback(restoreUnderlying: false)
        cancelSpotifyRotaryFeedback(restoreUnderlying: false)
        cancelCustomLiveTileTest()
        persist()
        configureLiveTileMonitoring()
        refreshLiveTilePreviews()
        syncConfiguredImages()
    }

    func setBrightness(_ value: Int) {
        profile.brightness = min(100, max(0, value))
        device.setBrightness(profile.brightness)
        persist()
    }

    func selectControl(_ id: String) {
        if selectedControlID != id { cancelCustomLiveTileTest() }
        selectedControlID = id
    }

    func createProfile(named name: String = "Profile") {
        cancelSystemVolumeFeedback(restoreUnderlying: false)
        cancelSpotifyRotaryFeedback(restoreUnderlying: false)
        cancelRadarAnimationBenchmark(restoreArtwork: false)
        cancelCustomLiveTileTest()
        do {
            profile = try profiles.create(named: name)
            invalidateSpotifyNowPlayingState()
            UserDefaults.standard.set(profile.name, forKey: selectedProfileDefaultsKey)
            profileNames = try profiles.names()
            selectedControlID = "key1"
            configurationWritesBlocked = false
            configurationIssue = nil
            device.setBrightness(profile.brightness)
            ensureAgentRadarMonitoringIfConfigured()
            configureLiveTileMonitoring()
            refreshLiveTilePreviews()
            syncConfiguredImages()
            activity = "Created profile \(profile.name)"
        } catch {
            activity = "Could not create a profile: \(error.localizedDescription)"
            configurationIssue = error.localizedDescription
        }
    }

    func loadProfile(_ name: String) {
        let loaded: LoadedProfile
        do {
            loaded = try profiles.load(named: name)
        } catch {
            configurationIssue = "Profile ‘\(name)’ remains unchanged. \(error.localizedDescription)"
            activity = configurationIssue ?? "Could not load profile \(name)"
            return
        }
        cancelSystemVolumeFeedback(restoreUnderlying: false)
        cancelSpotifyRotaryFeedback(restoreUnderlying: false)
        cancelRadarAnimationBenchmark(restoreArtwork: false)
        cancelCustomLiveTileTest()
        var newProfile = loaded.profile
        let needsWorkspaceMigration = newProfile.migrateWorkspaceNavigationPresetMappings()
        if loaded.requiresSchemaMigration || needsWorkspaceMigration {
            do {
                try profiles.save(newProfile, preferences: portablePreferences(selectedProfileName: newProfile.name), reason: "schema-migration")
            } catch {
                configurationIssue = "Profile ‘\(name)’ loaded, but migration was not saved. The original file remains intact. \(error.localizedDescription)"
                activity = configurationIssue ?? "Could not migrate profile \(name)"
                configurationWritesBlocked = true
                return
            }
        }
        profile = newProfile
        invalidateSpotifyNowPlayingState()
        UserDefaults.standard.set(profile.name, forKey: selectedProfileDefaultsKey)
        selectedControlID = "key1"
        configurationWritesBlocked = false
        configurationIssue = nil
        device.setBrightness(profile.brightness)
        ensureAgentRadarMonitoringIfConfigured()
        configureLiveTileMonitoring()
        refreshLiveTilePreviews()
        syncConfiguredImages()
        activity = "Loaded profile \(name)"
    }

    func exportConfigurationBackup() {
        let panel = NSSavePanel()
        panel.title = "Export ShortDock Backup"
        panel.nameFieldStringValue = "ShortDock-Backup.shortdock"
        panel.allowedContentTypes = [UTType(filenameExtension: "shortdock") ?? .zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try PortableBackupArchive.export(
                store: profiles,
                preferences: portablePreferences(),
                to: destination,
                allowReplacingExistingFile: true
            )
            activity = "Exported a portable backup with \(profileNames.count) profile(s)"
        } catch {
            activity = "Backup export failed: \(error.localizedDescription)"
            configurationIssue = error.localizedDescription
        }
    }

    func chooseConfigurationBackupToImport() {
        let panel = NSOpenPanel()
        panel.title = "Preview ShortDock Backup"
        panel.allowedContentTypes = [UTType(filenameExtension: "shortdock") ?? .zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            backupInspection = try PortableBackupArchive.inspect(archiveAt: url)
            backupImportPreview = backupInspection?.preview
            activity = "Backup validated · review its contents before replacing configuration"
        } catch {
            backupInspection = nil
            backupImportPreview = nil
            activity = "Backup import stopped: \(error.localizedDescription)"
            configurationIssue = error.localizedDescription
        }
    }

    func cancelConfigurationBackupImport() {
        backupImportPreview = nil
        backupInspection = nil
    }

    func confirmConfigurationBackupImport() -> Bool {
        guard let backupInspection else { return false }
        let currentPreferences = portablePreferences()
        let importedCustomLiveTileCommandCount = backupInspection.preview.customLiveTileCommandCount
        do {
            let selectedProfileURL = backupInspection.stagingDirectoryURL
                .appendingPathComponent("Profiles", isDirectory: true)
                .appendingPathComponent(backupInspection.preferences.selectedProfileName)
                .appendingPathExtension("json")
            let restoredProfile = try ProfileFileValidator.decode(
                Data(contentsOf: selectedProfileURL),
                expectedName: backupInspection.preferences.selectedProfileName
            ).profile
            let restoredPreferences = try profiles.applyBackup(backupInspection, currentPreferences: currentPreferences)
            cancelSystemVolumeFeedback(restoreUnderlying: false)
            cancelSpotifyRotaryFeedback(restoreUnderlying: false)
            cancelRadarAnimationBenchmark(restoreArtwork: false)
            cancelCustomLiveTileTest()
            coolifyConnectionMonitors.values.forEach { $0.setEnabled(false) }
            coolifyConnectionMonitors.removeAll()
            coolifyConnectionRuntime = [:]
            liveTileMonitors.values.forEach { $0.setEnabled(false) }
            liveTileMonitors.removeAll()
            liveTileStates = [:]
            liveTilePreviews = [:]
            displayedLiveTileArtwork.removeAll()
            displayedRadarFrames.removeAll()

            profile = restoredProfile
            profileNames = backupInspection.preview.profiles.map(\.id)
            externalConnections = try externalConnectionStore.load().connections
            selectedControlID = "key1"
            UserDefaults.standard.set(restoredPreferences.appearance, forKey: ShortDockPreferenceKeys.appearance)
            UserDefaults.standard.set(profile.name, forKey: selectedProfileDefaultsKey)
            configurationWritesBlocked = false
            configurationIssue = nil
            importedLiveTileCommandsPaused = importedCustomLiveTileCommandCount > 0
            backupImportPreview = nil
            self.backupInspection = nil
            do {
                try agentRadar.reloadPersistedArchive()
            } catch {
                configurationIssue = "The profile backup was restored, but Agent Radar history could not be reloaded. \(error.localizedDescription)"
            }
            device.setBrightness(profile.brightness)
            ensureAgentRadarMonitoringIfConfigured()
            configureLiveTileMonitoring()
            refreshLiveTilePreviews()
            syncConfiguredImages()
            activity = "Imported backup · restored \(profileNames.count) profile(s); imported shell commands were not run"
            return true
        } catch {
            activity = "Backup restore failed: \(error.localizedDescription)"
            configurationIssue = "The current configuration was preserved. \(error.localizedDescription)"
            return false
        }
    }

    func resumeImportedLiveTileCommands() {
        guard importedLiveTileCommandsPaused else { return }
        importedLiveTileCommandsPaused = false
        configureLiveTileMonitoring()
        activity = "Started imported custom Live Tile commands for visible keys"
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
        if radarSlot(for: selectedControlID) != nil || liveTileSourceKey(for: control(selectedControlID)) != nil {
            syncConfiguredImages()
        } else {
            uploadArt(for: key, pageID: profile.activePageID)
        }
    }

    func syncConfiguredImages(pageID requestedPageID: String? = nil) {
        cancelRadarAnimationBenchmark(restoreArtwork: false)
        guard device.isConnected else {
            analogClockTicker.setEnabled(false)
            liveTileMonitors.values.forEach { $0.setEnabled(false) }
            liveTileMonitors.removeAll()
            return
        }
        let profileID = profile.id
        let pageID = requestedPageID ?? profile.activePageID
        guard pageID == profile.activePageID,
              let page = profile.pages.first(where: { $0.id == pageID }) else { return }

        let transition = pageTransitions.begin(profileID: profileID, pageID: pageID)
        device.setLatestArtworkVersion(transition.version)
        displayedRadarFrames = displayedRadarFrames.filter { $0.key.profileID != profileID }
        displayedLiveTileArtwork = displayedLiveTileArtwork.filter { $0.key.profileID != profileID }
        displayedGlobalCoolifyOverlays = displayedGlobalCoolifyOverlays.filter { $0.key.profileID != profileID }
        refreshRadarPresentationWithoutUpload()
        let radarFrame = currentRadarFrame
        let globalOverlaySnapshot = activeGlobalCoolifyOverlaySnapshot()
        var radarSlots: [LCDArtworkSlot: AgentRadarFrame] = [:]
        var liveTileSlots: [LCDArtworkSlot: Data] = [:]
        var globalOverlaySlots: [LCDArtworkSlot: Data] = [:]
        var images: [LCDArtworkUpload] = []
        var volumeFeedbackSlotIncluded: LCDArtworkSlot?
        var spotifyFeedbackSlotIncluded: LCDArtworkSlot?
        for key in 1...6 {
            let id = "key\(key)"
            let slot = LCDArtworkSlot(profileID: profileID, pageID: pageID, keyID: id)
            let control = profile.control(id, pageID: pageID)
            if hasCriticalCoolifyFailure(control, slot: slot) {
                if systemVolumeFeedbackSession?.slot == slot { cancelSystemVolumeFeedback(restoreUnderlying: false) }
                if spotifyRotaryFeedbackSession?.slot == slot { cancelSpotifyRotaryFeedback(restoreUnderlying: false) }
            }
            if let session = systemVolumeFeedbackSession,
               session.slot == slot,
               let bitmap = SystemVolumeFeedbackRenderer.makeBitmap(state: systemVolumeFeedbackState) {
                images.append(LCDArtworkUpload(key: key, bitmap: bitmap))
                volumeFeedbackSlotIncluded = slot
                continue
            }
            if let session = spotifyRotaryFeedbackSession,
               session.slot == slot,
               let bitmap = SpotifyNowPlayingArtworkRenderer.render(session.snapshot) {
                images.append(LCDArtworkUpload(key: key, bitmap: bitmap))
                spotifyFeedbackSlotIncluded = slot
                continue
            }
            if CoolifyGlobalDeploymentOverlayArbiter.targetsKey(
                key,
                enabled: globalCoolifyDeploymentOverlay.isEnabled,
                targetKey: globalCoolifyDeploymentOverlay.targetKey
            ), let globalOverlaySnapshot,
               let bitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: globalOverlaySnapshot),
               let fingerprint = liveTileDisplayFingerprint(of: bitmap) {
                images.append(LCDArtworkUpload(key: key, bitmap: bitmap))
                globalOverlaySlots[slot] = fingerprint
                continue
            }
            if let sourceKey = liveTileSourceKey(for: control) {
                let state = liveTileStates[sourceKey] ?? .unavailable
                if let presentation = liveTilePresentation(
                    for: key,
                    pageID: pageID,
                    control: control,
                    state: state
                ), let fingerprint = liveTileDisplayFingerprint(of: presentation) {
                    images.append(LCDArtworkUpload(
                        key: key,
                        bitmap: presentation
                    ))
                    liveTileSlots[slot] = fingerprint
                    continue
                }
            }
            if control.display == .agentRadar, !radarFrame.isEmpty {
                if let bitmap = AgentRadarRenderer.makeBitmap(frame: radarFrame) {
                    images.append(LCDArtworkUpload(key: key, bitmap: bitmap))
                    radarSlots[slot] = radarFrame
                    continue
                }
            }
            if let bitmap = baseArtwork(for: key, pageID: pageID) ?? KeyArtRenderer.makeBlankBitmap() {
                images.append(LCDArtworkUpload(key: key, bitmap: bitmap))
            }
        }

        guard images.count == 6 else {
            _ = pageTransitions.finish(transition, succeeded: false)
            activity = "Could not prepare all six keys for page \(page.name)"
            return
        }
        let includedVolumeFeedbackSlot = volumeFeedbackSlotIncluded
        let includedSpotifyFeedbackSlot = spotifyFeedbackSlotIncluded

        let queued = device.uploadArtworkBatch(images, operationVersion: transition.version) { [weak self] succeeded in
            guard let self, self.pageTransitions.finish(transition, succeeded: succeeded) else { return }
            guard self.profile.id == profileID, self.profile.activePageID == pageID else { return }
            if succeeded {
                self.displayedRadarFrames.merge(radarSlots) { _, new in new }
                self.displayedLiveTileArtwork.merge(liveTileSlots) { _, new in new }
                self.displayedGlobalCoolifyOverlays.merge(globalOverlaySlots) { _, new in new }
                self.activity = "Synced page \(page.name) · HID writes accepted"
                self.reconcileTransientArtworkAfterPageSync(
                    profileID: profileID,
                    pageID: pageID,
                    includedSlots: [includedVolumeFeedbackSlot, includedSpotifyFeedbackSlot].compactMap { $0 }
                )
                self.uploadRadarOverlayIfNeeded(self.currentRadarFrame)
                self.uploadLiveTileArtworkIfNeeded()
            } else {
                self.displayedRadarFrames = self.displayedRadarFrames.filter { $0.key.profileID != profileID }
                self.displayedLiveTileArtwork = self.displayedLiveTileArtwork.filter { $0.key.profileID != profileID }
                self.displayedGlobalCoolifyOverlays = self.displayedGlobalCoolifyOverlays.filter { $0.key.profileID != profileID }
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
        activity = "Opened Privacy & Security → Accessibility · permission status refreshes when ShortDock becomes active"
        NSWorkspace.shared.open(url)
    }

    private func uploadArt(for key: Int, pageID: String) {
        let id = "key\(key)"
        guard profile.pages.contains(where: { $0.id == pageID }) else { return }
        let slot = LCDArtworkSlot(profileID: profile.id, pageID: pageID, keyID: id)
        if systemVolumeFeedbackSession?.slot == slot {
            uploadSystemVolumeFeedbackArtwork(for: slot)
            return
        }
        if spotifyRotaryFeedbackSession?.slot == slot {
            uploadSpotifyRotaryFeedbackArtwork(for: slot)
            return
        }
        let profileID = profile.id
        let control = profile.control(id, pageID: pageID)
        let title = control.title.isEmpty ? "Key \(key)" : control.title
        guard let bitmap = KeyArtRenderer.makeBitmap(title: title, iconURL: iconURL(for: id, pageID: pageID)) else {
            activity = "Could not render a 64 × 64 JPEG for key \(key)"
            return
        }
        let queued = device.uploadArtwork(bitmap, to: key) { [weak self] succeeded in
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
            agentRadarPreview = LCDArtworkPipeline.previewImage(from: bitmap)
        } else {
            agentRadarPreview = nil
        }
    }

    private func uploadRadarOverlayIfNeeded(_ frame: AgentRadarFrame) {
        guard device.isConnected,
              pageTransitions.isReady(profileID: profile.id, pageID: profile.activePageID) else { return }
        let globalOverlaySnapshot = activeGlobalCoolifyOverlaySnapshot()
        for key in 1...6 {
            let id = "key\(key)"
            guard let slot = radarSlot(for: id) else { continue }
            if CoolifyGlobalDeploymentOverlayArbiter.targetsKey(
                key,
                enabled: globalCoolifyDeploymentOverlay.isEnabled,
                targetKey: globalCoolifyDeploymentOverlay.targetKey
            ) {
                if let globalOverlaySnapshot,
                   let bitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: globalOverlaySnapshot),
                   let fingerprint = liveTileDisplayFingerprint(of: bitmap) {
                    if globalOverlaySnapshot.unacknowledgedFailureCount > 0 {
                        if systemVolumeFeedbackSession?.slot == slot { cancelSystemVolumeFeedback(restoreUnderlying: false) }
                        if spotifyRotaryFeedbackSession?.slot == slot { cancelSpotifyRotaryFeedback(restoreUnderlying: false) }
                    } else if systemVolumeFeedbackSession?.slot == slot || spotifyRotaryFeedbackSession?.slot == slot {
                        continue
                    }
                    if displayedGlobalCoolifyOverlays[slot] != fingerprint {
                        uploadGlobalCoolifyOverlay(bitmap, key: key, slot: slot, fingerprint: fingerprint)
                    }
                    continue
                }
                if displayedGlobalCoolifyOverlays.removeValue(forKey: slot) != nil {
                    restoreUnderlyingArtwork(for: slot)
                    continue
                }
            }
            if systemVolumeFeedbackSession?.slot == slot { continue }
            if spotifyRotaryFeedbackSession?.slot == slot { continue }
            if radarBenchmarkRunning && radarBenchmarkSlot == slot { continue }
            if frame.isEmpty {
                guard displayedRadarFrames.removeValue(forKey: slot) != nil else { continue }
                guard let bitmap = baseArtwork(for: key, pageID: slot.pageID) else { continue }
                _ = device.uploadArtwork(bitmap, to: key)
                continue
            }
            guard displayedRadarFrames[slot] != frame,
                  let bitmap = AgentRadarRenderer.makeBitmap(frame: frame) else { continue }
            let profileID = slot.profileID
            let pageID = slot.pageID
            if device.uploadArtwork(bitmap, to: key, completion: { [weak self] succeeded in
                guard let self, self.profile.id == profileID, self.profile.activePageID == pageID else { return }
                if !succeeded { self.displayedRadarFrames.removeValue(forKey: slot) }
            }) {
                displayedRadarFrames[slot] = frame
            }
        }
    }

    private func uploadLiveTileArtworkIfNeeded() {
        guard device.isConnected,
              pageTransitions.isReady(profileID: profile.id, pageID: profile.activePageID) else { return }
        let profileID = profile.id
        let pageID = profile.activePageID
        let globalOverlaySnapshot = activeGlobalCoolifyOverlaySnapshot()
        for key in 1...6 {
            let id = "key\(key)"
            let slot = LCDArtworkSlot(profileID: profileID, pageID: pageID, keyID: id)
            let control = profile.control(id, pageID: pageID)
            if CoolifyGlobalDeploymentOverlayArbiter.targetsKey(
                key,
                enabled: globalCoolifyDeploymentOverlay.isEnabled,
                targetKey: globalCoolifyDeploymentOverlay.targetKey
            ) {
                if let globalOverlaySnapshot,
                   let bitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: globalOverlaySnapshot),
                   let fingerprint = liveTileDisplayFingerprint(of: bitmap) {
                    if globalOverlaySnapshot.unacknowledgedFailureCount > 0 {
                        if systemVolumeFeedbackSession?.slot == slot { cancelSystemVolumeFeedback(restoreUnderlying: false) }
                        if spotifyRotaryFeedbackSession?.slot == slot { cancelSpotifyRotaryFeedback(restoreUnderlying: false) }
                    } else if systemVolumeFeedbackSession?.slot == slot || spotifyRotaryFeedbackSession?.slot == slot {
                        continue
                    }
                    if displayedGlobalCoolifyOverlays[slot] != fingerprint {
                        uploadGlobalCoolifyOverlay(bitmap, key: key, slot: slot, fingerprint: fingerprint)
                    }
                    continue
                }
                if displayedGlobalCoolifyOverlays.removeValue(forKey: slot) != nil {
                    restoreUnderlyingArtwork(for: slot)
                    continue
                }
            }
            if hasCriticalCoolifyFailure(control, slot: slot) {
                if systemVolumeFeedbackSession?.slot == slot { cancelSystemVolumeFeedback(restoreUnderlying: false) }
                if spotifyRotaryFeedbackSession?.slot == slot { cancelSpotifyRotaryFeedback(restoreUnderlying: false) }
            } else {
                if systemVolumeFeedbackSession?.slot == slot { continue }
                if spotifyRotaryFeedbackSession?.slot == slot { continue }
            }
            guard let sourceKey = liveTileSourceKey(for: control) else { continue }
            let state = liveTileStates[sourceKey] ?? .unavailable
            guard let presentation = liveTilePresentation(
                for: key,
                pageID: pageID,
                control: control,
                state: state
            ), let fingerprint = liveTileDisplayFingerprint(of: presentation) else { continue }
            guard displayedLiveTileArtwork[slot] != fingerprint else { continue }
            if device.uploadArtwork(
                presentation,
                to: key,
                completion: { [weak self] succeeded in
                guard let self, self.profile.id == profileID, self.profile.activePageID == pageID else { return }
                if !succeeded { self.displayedLiveTileArtwork.removeValue(forKey: slot) }
            }) {
                displayedLiveTileArtwork[slot] = fingerprint
            }
        }
    }

    private func showSystemVolumeFeedback(profileID: String, pageID: String) {
        let configuration = profile.systemVolumeFeedback
        guard configuration.isEnabled,
              profile.id == profileID,
              profile.activePageID == pageID,
              (1...6).contains(configuration.targetKey),
              device.isConnected else { return }

        let slot = LCDArtworkSlot(
            profileID: profileID,
            pageID: pageID,
            keyID: "key\(configuration.targetKey)"
        )
        guard !hasCriticalCoolifyFailure(profile.control(slot.keyID, pageID: slot.pageID), slot: slot) else { return }
        if radarBenchmarkSlot == slot { cancelRadarAnimationBenchmark(restoreArtwork: false) }
        let now = ProcessInfo.processInfo.systemUptime
        if var session = systemVolumeFeedbackSession, session.slot == slot {
            session.recordInteraction(at: now)
            systemVolumeFeedbackSession = session
        } else {
            if systemVolumeFeedbackSession != nil {
                cancelSystemVolumeFeedback(restoreUnderlying: true)
            }
            systemVolumeFeedbackGeneration &+= 1
            systemVolumeFeedbackSession = SystemVolumeFeedbackSession(
                slot: slot,
                generation: systemVolumeFeedbackGeneration,
                interactionUptime: now
            )
            systemVolumeFeedbackState = SystemVolumeController.read()
            uploadSystemVolumeFeedbackArtwork(for: slot)
        }

        guard systemVolumeFeedbackTask == nil,
              let session = systemVolumeFeedbackSession else { return }
        let generation = session.generation
        systemVolumeFeedbackTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let interval: UInt64 = self?.systemVolumeFeedbackState.volumePercent == nil
                        ? 100_000_000
                        : 33_000_000
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    return
                }
                guard let self,
                      let current = self.systemVolumeFeedbackSession,
                      current.generation == generation else { return }
                guard self.device.isConnected else {
                    self.cancelSystemVolumeFeedback(restoreUnderlying: false)
                    return
                }
                if current.hasExpired(at: ProcessInfo.processInfo.systemUptime) {
                    self.finishSystemVolumeFeedback(generation: generation)
                    return
                }

                let state = SystemVolumeController.read()
                if state != self.systemVolumeFeedbackState {
                    self.systemVolumeFeedbackState = state
                    self.uploadSystemVolumeFeedbackArtwork(for: current.slot)
                }
            }
        }
    }

    private func uploadSystemVolumeFeedbackArtwork(for slot: LCDArtworkSlot) {
        guard systemVolumeFeedbackSession?.slot == slot,
              !hasCriticalCoolifyFailure(profile.control(slot.keyID, pageID: slot.pageID), slot: slot),
              device.isConnected,
              profile.id == slot.profileID,
              profile.activePageID == slot.pageID,
              pageTransitions.isReady(for: slot),
              let key = Int(slot.keyID.dropFirst(3)),
              let bitmap = SystemVolumeFeedbackRenderer.makeBitmap(state: systemVolumeFeedbackState) else { return }
        _ = device.uploadArtwork(
            bitmap,
            to: key,
            updatesStatus: false
        )
    }

    private func finishSystemVolumeFeedback(generation: UInt64) {
        guard let session = systemVolumeFeedbackSession,
              session.generation == generation else { return }
        systemVolumeFeedbackGeneration &+= 1
        systemVolumeFeedbackTask = nil
        systemVolumeFeedbackSession = nil
        systemVolumeFeedbackState = .unavailable
        restoreUnderlyingArtwork(for: session.slot)
    }

    private func cancelSystemVolumeFeedback(restoreUnderlying: Bool) {
        let previous = systemVolumeFeedbackSession
        systemVolumeFeedbackGeneration &+= 1
        systemVolumeFeedbackTask?.cancel()
        systemVolumeFeedbackTask = nil
        systemVolumeFeedbackSession = nil
        systemVolumeFeedbackState = .unavailable
        if restoreUnderlying, let previous {
            restoreUnderlyingArtwork(for: previous.slot)
        } else if let previous {
            deferredTransientArtworkRestores.remove(previous.slot)
        }
    }

    private func reconcileTransientArtworkAfterPageSync(
        profileID: String,
        pageID: String,
        includedSlots: [LCDArtworkSlot]
    ) {
        if let session = systemVolumeFeedbackSession,
           session.slot.profileID == profileID,
           session.slot.pageID == pageID {
            uploadSystemVolumeFeedbackArtwork(for: session.slot)
        }
        if let session = spotifyRotaryFeedbackSession,
           session.slot.profileID == profileID,
           session.slot.pageID == pageID {
            uploadSpotifyRotaryFeedbackArtwork(for: session.slot)
        }
        let deferred = deferredTransientArtworkRestores.filter {
            $0.profileID == profileID && $0.pageID == pageID
        }
        let slotsToReconcile = Set(includedSlots.filter {
            $0.profileID == profileID && $0.pageID == pageID
        }).union(deferred)
        for slot in slotsToReconcile {
            restoreUnderlyingArtwork(for: slot)
        }
    }

    private func restoreUnderlyingArtwork(for slot: LCDArtworkSlot) {
        guard profile.id == slot.profileID,
              profile.activePageID == slot.pageID,
              let key = Int(slot.keyID.dropFirst(3)),
              (1...6).contains(key) else {
            deferredTransientArtworkRestores.remove(slot)
            return
        }
        guard device.isConnected else { return }
        guard pageTransitions.isReady(for: slot) else {
            deferredTransientArtworkRestores.insert(slot)
            return
        }

        let control = profile.control(slot.keyID, pageID: slot.pageID)
        if hasCriticalCoolifyFailure(control, slot: slot) {
            if systemVolumeFeedbackSession?.slot == slot { cancelSystemVolumeFeedback(restoreUnderlying: false) }
            if spotifyRotaryFeedbackSession?.slot == slot { cancelSpotifyRotaryFeedback(restoreUnderlying: false) }
        }

        if systemVolumeFeedbackSession?.slot == slot {
            deferredTransientArtworkRestores.remove(slot)
            uploadSystemVolumeFeedbackArtwork(for: slot)
            return
        }
        if spotifyRotaryFeedbackSession?.slot == slot {
            deferredTransientArtworkRestores.remove(slot)
            uploadSpotifyRotaryFeedbackArtwork(for: slot)
            return
        }

        if isGlobalCoolifyOverlayTarget(slot),
           let snapshot = activeGlobalCoolifyOverlaySnapshot(),
           let bitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: snapshot),
           let fingerprint = liveTileDisplayFingerprint(of: bitmap) {
            displayedRadarFrames.removeValue(forKey: slot)
            displayedLiveTileArtwork.removeValue(forKey: slot)
            uploadGlobalCoolifyOverlay(bitmap, key: key, slot: slot, fingerprint: fingerprint)
            deferredTransientArtworkRestores.remove(slot)
            return
        }
        displayedGlobalCoolifyOverlays.removeValue(forKey: slot)

        if let sourceKey = liveTileSourceKey(for: control),
           let presentation = liveTilePresentation(
               for: key,
               pageID: slot.pageID,
               control: control,
               state: liveTileStates[sourceKey] ?? .unavailable
           ),
           let fingerprint = liveTileDisplayFingerprint(of: presentation) {
            displayedRadarFrames.removeValue(forKey: slot)
            displayedLiveTileArtwork[slot] = fingerprint
            _ = device.uploadArtwork(
                presentation,
                to: key,
                updatesStatus: false
            )
            deferredTransientArtworkRestores.remove(slot)
            return
        }

        if control.display == .agentRadar, !currentRadarFrame.isEmpty,
           let bitmap = AgentRadarRenderer.makeBitmap(frame: currentRadarFrame) {
            displayedLiveTileArtwork.removeValue(forKey: slot)
            displayedRadarFrames[slot] = currentRadarFrame
            _ = device.uploadArtwork(bitmap, to: key, updatesStatus: false)
            deferredTransientArtworkRestores.remove(slot)
            return
        }

        displayedLiveTileArtwork.removeValue(forKey: slot)
        displayedRadarFrames.removeValue(forKey: slot)
        if let bitmap = baseArtwork(for: key, pageID: slot.pageID) ?? KeyArtRenderer.makeBlankBitmap() {
            _ = device.uploadArtwork(bitmap, to: key, updatesStatus: false)
            deferredTransientArtworkRestores.remove(slot)
        }
    }

    private func uploadGlobalCoolifyOverlay(
        _ bitmap: NSBitmapImageRep,
        key: Int,
        slot: LCDArtworkSlot,
        fingerprint: Data
    ) {
        let profileID = slot.profileID
        let pageID = slot.pageID
        if device.uploadArtwork(bitmap, to: key, updatesStatus: false, completion: { [weak self] succeeded in
            guard let self,
                  self.profile.id == profileID,
                  self.profile.activePageID == pageID,
                  !succeeded,
                  self.displayedGlobalCoolifyOverlays[slot] == fingerprint else { return }
            self.displayedGlobalCoolifyOverlays.removeValue(forKey: slot)
        }) {
            displayedGlobalCoolifyOverlays[slot] = fingerprint
        }
    }

    private func activeGlobalCoolifyOverlaySnapshot(now: Date = Date()) -> CoolifyRadarSnapshot? {
        guard device.isConnected,
              globalCoolifyDeploymentOverlay.isEnabled,
              !externalConnections.isEmpty else { return nil }
        let snapshots = externalConnections.compactMap { coolifyConnectionMonitors[$0.id]?.snapshot }
        return CoolifyGlobalDeploymentOverlayArbiter.overlaySnapshot(
            enabled: globalCoolifyDeploymentOverlay.isEnabled,
            configuredConnectionCount: externalConnections.count,
            snapshots: snapshots,
            now: now
        )
    }

    private func globalCoolifyOverlayBitmap(for key: Int) -> NSBitmapImageRep? {
        guard CoolifyGlobalDeploymentOverlayArbiter.targetsKey(
            key,
            enabled: globalCoolifyDeploymentOverlay.isEnabled,
            targetKey: globalCoolifyDeploymentOverlay.targetKey
        ), let snapshot = activeGlobalCoolifyOverlaySnapshot() else { return nil }
        return CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: snapshot)
    }

    private func isGlobalCoolifyOverlayTarget(_ slot: LCDArtworkSlot) -> Bool {
        guard slot.profileID == profile.id,
              slot.pageID == profile.activePageID,
              let key = Int(slot.keyID.dropFirst(3)) else { return false }
        return CoolifyGlobalDeploymentOverlayArbiter.targetsKey(
            key,
            enabled: globalCoolifyDeploymentOverlay.isEnabled,
            targetKey: globalCoolifyDeploymentOverlay.targetKey
        )
    }

    private func hasCriticalCoolifyFailure(_ control: ControlProfile, slot: LCDArtworkSlot? = nil) -> Bool {
        if control.display == .coolifyDeployments,
           let connectionID = control.coolifyConnectionID,
           let snapshot = liveTileStates[.coolify(connectionID)]?.payload?.coolify,
           snapshot.blocksNonessentialOverlays {
            return true
        }
        guard let slot,
              isGlobalCoolifyOverlayTarget(slot),
              let snapshot = activeGlobalCoolifyOverlaySnapshot() else { return false }
        return snapshot.blocksNonessentialOverlays
    }

    private func preemptNonessentialOverlays(for pageID: String, connectionID: String) {
        guard profile.activePageID == pageID else { return }
        for key in 1...6 {
            let control = profile.control("key\(key)", pageID: pageID)
            guard control.display == .coolifyDeployments,
                  control.coolifyConnectionID == connectionID,
                  hasCriticalCoolifyFailure(control) else { continue }
            let slot = LCDArtworkSlot(profileID: profile.id, pageID: pageID, keyID: control.id)
            if systemVolumeFeedbackSession?.slot == slot { cancelSystemVolumeFeedback(restoreUnderlying: false) }
            if spotifyRotaryFeedbackSession?.slot == slot { cancelSpotifyRotaryFeedback(restoreUnderlying: false) }
        }
        let globalTargetKey = globalCoolifyDeploymentOverlay.targetKey
        let globalSlot = LCDArtworkSlot(profileID: profile.id, pageID: pageID, keyID: "key\(globalTargetKey)")
        if isGlobalCoolifyOverlayTarget(globalSlot),
           activeGlobalCoolifyOverlaySnapshot()?.blocksNonessentialOverlays == true {
            if systemVolumeFeedbackSession?.slot == globalSlot { cancelSystemVolumeFeedback(restoreUnderlying: false) }
            if spotifyRotaryFeedbackSession?.slot == globalSlot { cancelSpotifyRotaryFeedback(restoreUnderlying: false) }
        }
    }

    private static func isSystemVolumeFeedbackAction(id: String, control: ControlProfile) -> Bool {
        PadProfile.knobNumber(forControlID: id) != nil
            && control.action == .systemMediaKey
            && control.systemMediaKey.isVolumeAction
    }

    private func configureLiveTileMonitoring() {
        let hasActiveAnalogClock = profile.activePage.controls.values.contains { $0.display == .analogClock }
        analogClockTicker.setEnabled(device.isConnected && hasActiveAnalogClock)
        let hasActiveCalendarDial = profile.activePage.controls.values.contains { $0.display == .calendarDial }
        calendarDialTicker.setEnabled(device.isConnected && hasActiveCalendarDial)
        let activeKeys = Set(profile.activePage.controls.values.compactMap { control -> LiveTileSourceKey? in
            guard let key = liveTileSourceKey(for: control) else { return nil }
            if case .custom(let configuration) = key {
                guard !importedLiveTileCommandsPaused else { return nil }
                let command = configuration.command.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !command.isEmpty,
                      command.count <= CustomLiveTileConfiguration.maximumCommandCharacters else { return nil }
            }
            return key
        }).filter { $0 != .analogClock && $0 != .calendarDial && !$0.isExternallyPolled }
        configureCoolifyConnectionMonitoring()
        for (key, monitor) in liveTileMonitors where !activeKeys.contains(key) {
            monitor.setEnabled(false)
        }
        liveTileMonitors = liveTileMonitors.filter { activeKeys.contains($0.key) }

        guard device.isConnected else {
            liveTileMonitors.values.forEach { $0.setEnabled(false) }
            liveTileMonitors.removeAll()
            return
        }
        for key in activeKeys {
            let monitor: LiveTileMonitor
            if let existing = liveTileMonitors[key] {
                monitor = existing
            } else {
                guard let source = key.dataSource else { continue }
                let initialState = liveTileStates[key] ?? .unavailable
                monitor = LiveTileMonitor(source: source, interval: key.interval, initialState: initialState)
                monitor.onStateChange = { [weak self] state in
                    guard let self else { return }
                    var states = self.liveTileStates
                    states[key] = state
                    self.liveTileStates = states
                    self.refreshLiveTilePreview(for: key)
                    self.uploadLiveTileArtworkIfNeeded()
                }
                liveTileMonitors[key] = monitor
                refreshLiveTilePreview(for: key)
            }
            monitor.setEnabled(true)
        }
    }

    private func configureCoolifyConnectionMonitoring() {
        var referencedIDs = CoolifyDeploymentRadar.connectionIDs(in: profile)
        if globalCoolifyDeploymentOverlay.isEnabled {
            referencedIDs.formUnion(externalConnections.map(\.id))
        }
        let configurations = Dictionary(uniqueKeysWithValues: externalConnections.map { ($0.id, $0) })
        let successDuration = TimeInterval(globalCoolifyDeploymentOverlay.successDurationSeconds)

        for (id, monitor) in coolifyConnectionMonitors where !referencedIDs.contains(id) || configurations[id] == nil {
            monitor.setEnabled(false)
        }
        guard device.isConnected else {
            coolifyConnectionMonitors.values.forEach { $0.setEnabled(false) }
            return
        }

        for id in referencedIDs {
            guard let configuration = configurations[id] else { continue }
            if let existing = coolifyConnectionMonitors[id], existing.configuration != configuration {
                existing.setEnabled(false)
                coolifyConnectionMonitors.removeValue(forKey: id)
            }
            let monitor: CoolifyConnectionMonitor
            if let existing = coolifyConnectionMonitors[id] {
                monitor = existing
                monitor.setSuccessFeedbackDuration(successDuration)
            } else {
                do {
                    monitor = try CoolifyConnectionMonitor(
                        configuration: configuration,
                        stateStore: coolifyStateStore,
                        credentialStore: externalCredentialStore,
                        successFeedbackDurationSeconds: successDuration
                    )
                } catch {
                    coolifyConnectionRuntime[id] = CoolifyConnectionRuntimeSummary(
                        health: .unavailable,
                        lastSuccessfulSync: nil,
                        message: "Saved deployment state could not be read",
                        lastPollMilliseconds: nil,
                        pollCount: 0,
                        requestCount: 0,
                        historyCoverageIncompleteApplicationCount: 0
                    )
                    continue
                }
                monitor.onStateChange = { [weak self] snapshot, summary in
                    guard let self else { return }
                    self.coolifyConnectionRuntime[id] = summary
                    self.applyCoolifySnapshot(snapshot, connectionID: id)
                }
                coolifyConnectionMonitors[id] = monitor
                coolifyConnectionRuntime[id] = monitor.summary
                applyCoolifySnapshot(monitor.snapshot, connectionID: id)
            }
            monitor.setEnabled(true)
        }
    }

    private func applyCoolifySnapshot(_ snapshot: CoolifyRadarSnapshot, connectionID: String) {
        let key = LiveTileSourceKey.coolify(connectionID)
        var state = liveTileStates[key] ?? .unavailable
        state.accept(LiveTilePayload(
            value: "coolify",
            label: "deployments",
            coolify: snapshot
        ))
        if snapshot.health != .fresh { state.markCollectionFailed() }
        var states = liveTileStates
        states[key] = state
        liveTileStates = states
        refreshLiveTilePreview(for: key)
        if snapshot.unacknowledgedFailureCount > 0 {
            preemptNonessentialOverlays(for: profile.activePageID, connectionID: connectionID)
        }
        uploadLiveTileArtworkIfNeeded()
    }

    private func acknowledgeCoolifyFailures(for control: ControlProfile, controlID: String, pageID: String) {
        var monitorsToAcknowledge: [String: CoolifyConnectionMonitor] = [:]
        if control.display == .coolifyDeployments,
           let connectionID = control.coolifyConnectionID,
           let monitor = coolifyConnectionMonitors[connectionID],
           monitor.snapshot.unacknowledgedFailureCount > 0 {
            monitorsToAcknowledge[connectionID] = monitor
        }
        if let key = Int(controlID.dropFirst(3)),
           CoolifyGlobalDeploymentOverlayArbiter.targetsKey(
               key,
               enabled: globalCoolifyDeploymentOverlay.isEnabled,
               targetKey: globalCoolifyDeploymentOverlay.targetKey
           ) {
            for connection in externalConnections {
                guard let monitor = coolifyConnectionMonitors[connection.id],
                      monitor.snapshot.unacknowledgedFailureCount > 0 else { continue }
                monitorsToAcknowledge[connection.id] = monitor
            }
        }
        guard !monitorsToAcknowledge.isEmpty else { return }
        monitorsToAcknowledge.values.forEach { $0.acknowledgeFailures() }
        device.recordActionTrace("Acknowledged visible Coolify deployment failure indicator on \(controlID) · action continues")
    }

    private func refreshLiveTilePreviews() {
        for key in Set(liveTileStates.keys).union(profile.activePage.controls.values.compactMap(liveTileSourceKey(for:))) {
            refreshLiveTilePreview(for: key)
        }
    }

    private func refreshLiveTilePreview(for key: LiveTileSourceKey) {
        if key == .spotifyNowPlaying { return }
        if key == .analogClock {
            guard let bitmap = AnalogClockArtworkRenderer.makeBitmap() else { return }
            var previews = liveTilePreviews
            previews[key] = LCDArtworkPipeline.previewImage(from: bitmap)
            liveTilePreviews = previews
            return
        }
        if key == .calendarDial {
            guard let bitmap = CalendarDialArtworkRenderer.makeBitmap() else { return }
            var previews = liveTilePreviews
            previews[key] = LCDArtworkPipeline.previewImage(from: bitmap)
            liveTilePreviews = previews
            return
        }
        let state = liveTileStates[key] ?? .unavailable
        let bitmap: NSBitmapImageRep?
        if key == .systemStats {
            bitmap = systemStatsRenderer.render(state, configuration: .defaults)
        } else if case .network = key {
            bitmap = networkLiveTileRenderer.render(state)
        } else if case .coolify = key {
            bitmap = CoolifyDeploymentRadarRenderer.makeBitmap(
                snapshot: state.payload?.coolify ?? CoolifyRadarSnapshot(
                    activeDeploymentCount: 0,
                    unacknowledgedFailureCount: 0,
                    unknownDeploymentCount: 0,
                    recentSuccessUntil: nil,
                    lastSuccessfulSync: nil,
                    health: .unavailable
                )
            )
        } else {
            bitmap = liveTileRenderer.render(state)
        }
        guard let bitmap else {
            var previews = liveTilePreviews
            previews.removeValue(forKey: key)
            liveTilePreviews = previews
            return
        }
        var previews = liveTilePreviews
        previews[key] = LCDArtworkPipeline.previewImage(from: bitmap)
        liveTilePreviews = previews
    }

    private func liveTileArtwork(_ state: LiveTileState, control: ControlProfile) -> NSBitmapImageRep? {
        if control.display == .analogClock {
            return AnalogClockArtworkRenderer.makeBitmap()
        }
        if control.display == .calendarDial {
            return CalendarDialArtworkRenderer.makeBitmap()
        }
        if control.display == .spotifyNowPlaying {
            return SpotifyNowPlayingArtworkRenderer.render(state.payload?.spotify)
        }
        if control.display == .systemStats {
            return systemStatsRenderer.render(state, configuration: control.systemStats)
        }
        if control.display == .network {
            return networkLiveTileRenderer.render(state)
        }
        if control.display == .coolifyDeployments {
            let snapshot = state.payload?.coolify ?? CoolifyRadarSnapshot(
                activeDeploymentCount: 0,
                unacknowledgedFailureCount: 0,
                unknownDeploymentCount: 0,
                recentSuccessUntil: nil,
                lastSuccessfulSync: nil,
                health: .unavailable
            )
            return CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: snapshot)
        }
        return liveTileRenderer.render(state)
    }

    private func liveTilePresentation(
        for key: Int,
        pageID: String,
        control: ControlProfile,
        state: LiveTileState
    ) -> NSBitmapImageRep? {
        if let bitmap = liveTileArtwork(state, control: control) {
            return bitmap
        }
        if control.display == .spotifyNowPlaying || control.display == .coolifyDeployments,
           let fallback = baseArtwork(for: key, pageID: pageID) {
            return fallback
        }
        return nil
    }

    private func liveTileDisplayFingerprint(of bitmap: NSBitmapImageRep) -> Data? {
        UniversalLiveTileRenderer.fingerprint(of: bitmap)
    }

    private func makeSystemStatsPreview(state: LiveTileState, configuration: SystemStatsConfiguration) -> NSImage? {
        guard let bitmap = systemStatsRenderer.render(state, configuration: configuration) else { return nil }
        return LCDArtworkPipeline.previewImage(from: bitmap)
    }

    var tokensTodaySourceSummary: String {
        switch tokensTodayState.freshness {
        case .fresh:
            return "Tokscale · updated"
        case .stale:
            return "Stale · last value retained"
        case .unavailable:
            return TokscaleExecutableResolver.resolve() == nil
                ? "Tokscale executable not found"
                : "Waiting for Tokscale data"
        }
    }

    var customLiveTileSourceSummary: String {
        if case .running = customLiveTileTestState {
            return "Running configured command…"
        }
        let key = LiveTileSourceKey.custom(control(selectedControlID).customLiveTile)
        let freshness = liveTileStates[key]?.freshness ?? .unavailable
        if case .failed(let message) = customLiveTileTestState, freshness == .unavailable { return message }
        switch freshness {
        case .fresh:
            if case .succeeded(let payload) = customLiveTileTestState { return "Valid JSON · \(payload.value)" }
            return "Command · updated"
        case .stale: return "Stale · last value retained"
        case .unavailable: return "Test a command to validate its JSON output"
        }
    }

    var systemStatsSourceSummary: String {
        switch liveTileStates[.systemStats]?.freshness ?? .unavailable {
        case .fresh:
            return "CPU/RAM 2 sec · SSD 60 sec"
        case .stale:
            return "Stale · last samples retained"
        case .unavailable:
            return "Waiting for native macOS counters"
        }
    }

    var networkSourceSummary: String {
        let configuration = control(selectedControlID).network
        let target = configuration.probeHost.isEmpty
            ? "No RTT target configured"
            : "TCP RTT target \(configuration.probeHost):\(NetworkLiveTileConfiguration.probePort)"
        let state = liveTileStates[.network(configuration)] ?? .unavailable
        switch state.freshness {
        case .stale:
            return "Stale · last network sample retained · \(target)"
        case .unavailable:
            return "Waiting for an active interface · \(target)"
        case .fresh:
            if state.payload?.network?.connection == .disconnected {
                return "Disconnected · \(target)"
            }
            return "Native counters · 1 sec · RTT probe about every 15 sec · \(target)"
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
        guard !configurationWritesBlocked else {
            activity = "Configuration is read-only until you load a valid profile or create a new one."
            return
        }
        do {
            try profiles.save(profile, preferences: portablePreferences())
            profileNames = try profiles.names()
        } catch {
            activity = "Could not save profile: \(error.localizedDescription)"
            configurationIssue = error.localizedDescription
            configurationWritesBlocked = true
        }
    }

    func setAppearancePreference(_ appearance: String) {
        let currentAppearance = UserDefaults.standard.string(forKey: ShortDockPreferenceKeys.appearance) ?? "dark"
        guard ["dark", "light", "system"].contains(appearance),
              currentAppearance != appearance else { return }
        do {
            try profiles.captureFullSnapshot(preferences: portablePreferences(), reason: "before-preference-change")
            UserDefaults.standard.set(appearance, forKey: ShortDockPreferenceKeys.appearance)
        } catch {
            configurationIssue = "Appearance was not changed because the current configuration could not be snapshotted. \(error.localizedDescription)"
        }
    }

    private func portablePreferences(selectedProfileName: String? = nil) -> PortableAppPreferences {
        PortableAppPreferences(
            appearance: UserDefaults.standard.string(forKey: ShortDockPreferenceKeys.appearance) ?? "dark",
            selectedProfileName: selectedProfileName ?? profile.name
        )
    }

    private static func actionDescription(_ control: ControlProfile) -> String {
        switch control.action {
        case .none: return "No action"
        case .shortcut: return "Shortcut \(control.shortcut)"
        case .systemMediaKey:
            switch control.systemMediaKey {
            case .previousTrack, .playPause, .nextTrack:
                return "Spotify · \(control.systemMediaKey.title)"
            case .volumeDown, .toggleMute, .volumeUp:
                return "Core Audio · \(control.systemMediaKey.title)"
            }
        case .launchApp:
            return control.appPath.isEmpty
                ? "Launch app · no app selected"
                : "Launch app · \(URL(fileURLWithPath: control.appPath).lastPathComponent)"
        case .shellCommand: return control.shellCommand.isEmpty ? "Shell command · empty" : "Shell command"
        case .previousPage: return "Previous page"
        case .nextPage: return "Next page"
        case .pageNavigation: return "Page navigation"
        }
    }
}
