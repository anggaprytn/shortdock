import AppKit
import Darwin
import Foundation

private final class ResultBox {
    private let lock = NSLock()
    private var stored: ShellCommandResult?

    func put(_ result: ShellCommandResult) {
        lock.lock()
        stored = result
        lock.unlock()
    }

    var value: ShellCommandResult? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private struct FixtureExternalResponse {
    let data: Data
    let statusCode: Int
    let redirectURL: URL?
    let retryAfter: String?
}

private final class FixtureExternalRequestTransport: ExternalRequestTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String: FixtureExternalResponse] = [:]
    private var storedRequests: [URLRequest] = []
    private var activeRequests = 0
    private var peakActiveRequests = 0
    private var activeRequestsByPath: [String: Int] = [:]
    private var peakRequestsByPath: [String: Int] = [:]
    private let delayNanoseconds: UInt64

    init(delayNanoseconds: UInt64 = 0) {
        self.delayNanoseconds = delayNanoseconds
    }

    func set(
        _ path: String,
        json: String,
        statusCode: Int = 200,
        redirectURL: URL? = nil,
        query: [URLQueryItem] = [],
        retryAfter: String? = nil
    ) {
        lock.lock()
        let queryString = URLComponents(url: URL(string: "https://fixture.invalid\(path)")!, resolvingAgainstBaseURL: false)
        var keyedComponents = queryString!
        keyedComponents.queryItems = query.isEmpty ? nil : query
        let key = keyedComponents.path + (keyedComponents.percentEncodedQuery.map { "?\($0)" } ?? "")
        responses[key] = FixtureExternalResponse(
            data: Data(json.utf8),
            statusCode: statusCode,
            redirectURL: redirectURL,
            retryAfter: retryAfter
        )
        lock.unlock()
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests
    }

    var maximumConcurrentRequests: Int {
        lock.lock()
        defer { lock.unlock() }
        return peakActiveRequests
    }

    func maximumConcurrentRequests(forPath path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return peakRequestsByPath[path, default: 0]
    }

    func execute(_ request: URLRequest) async throws -> ExternalHTTPResponse {
        let path = request.url?.path ?? ""
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedQuery }
            .map { "?\($0)" } ?? ""
        let configured = beginRequest(request, path: path, key: path + query)
        if delayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        finishRequest(path: path)
        return ExternalHTTPResponse(
            data: configured.data,
            statusCode: configured.statusCode,
            finalURL: configured.redirectURL ?? request.url,
            retryAfter: configured.retryAfter
        )
    }

    private func beginRequest(_ request: URLRequest, path: String, key: String) -> FixtureExternalResponse {
        lock.lock()
        storedRequests.append(request)
        activeRequests += 1
        peakActiveRequests = max(peakActiveRequests, activeRequests)
        activeRequestsByPath[path, default: 0] += 1
        peakRequestsByPath[path] = max(peakRequestsByPath[path, default: 0], activeRequestsByPath[path, default: 0])
        let configured = responses[key] ?? responses[path] ?? FixtureExternalResponse(data: Data("[]".utf8), statusCode: 200, redirectURL: nil, retryAfter: nil)
        lock.unlock()
        return configured
    }

    private func finishRequest(path: String) {
        lock.lock()
        activeRequests -= 1
        activeRequestsByPath[path, default: 0] -= 1
        lock.unlock()
    }
}

private final class MemoryExternalCredentialStore: ExternalCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: [String: String] = [:]

    func credential(for connectionID: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return credentials[connectionID]
    }

    func setCredential(_ credential: String, for connectionID: String) throws {
        lock.lock()
        credentials[connectionID] = credential
        lock.unlock()
    }

    func removeCredential(for connectionID: String) throws {
        lock.lock()
        credentials.removeValue(forKey: connectionID)
        lock.unlock()
    }
}

private final class LiveTileConcurrencyProbe: LiveTileDataSource, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var active = 0
    private var peakActive = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var maximumConcurrentCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return peakActive
    }

    var executionKey: String { "probe" }

    func collect(cancellation: LiveTileCancellationToken) throws -> LiveTilePayload {
        lock.lock()
        calls += 1
        active += 1
        peakActive = max(peakActive, active)
        lock.unlock()

        Thread.sleep(forTimeInterval: 0.25)

        lock.lock()
        active -= 1
        lock.unlock()
        return LiveTilePayload(value: "1", label: "probe")
    }
}

private final class LiveTileExecutionConcurrencyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var peakActive = 0

    func recordCommand() {
        lock.lock()
        active += 1
        peakActive = max(peakActive, active)
        lock.unlock()
        Thread.sleep(forTimeInterval: 0.08)
        lock.lock()
        active -= 1
        lock.unlock()
    }

    var maximumConcurrentCommands: Int {
        lock.lock()
        defer { lock.unlock() }
        return peakActive
    }
}

private final class LiveTileCommandResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<LiveTilePayload, Error>?

    func put(_ result: Result<LiveTilePayload, Error>) {
        lock.lock()
        stored = result
        lock.unlock()
    }

    var value: Result<LiveTilePayload, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private final class LockedFailureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0

    func increment() {
        lock.lock()
        stored += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private final class LockedCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    func finish() {
        lock.lock()
        stored = true
        lock.unlock()
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

@main
struct Stage2Checks {
    @MainActor
    static func main() {
        testHIDInputParser()
        testLegacyControlDecoding()
        testThreePageProfileMigration()
        testPageSpecificAndGlobalControls()
        testConfigurationDurabilityAndPortableBackups()
        runCoolifyAsyncFixtures()
        testRotaryPresetsAndCustomization()
        testWorkspaceNavigationMigration()
        testWorkspaceNavigationCommandMappings()
        testSpotifyPlaybackScripts()
        testAnalogClockSelectionAndMinuteSchedule()
        testAnalogClockArtworkAndJPEGFixtures()
        testCalendarDialSelectionAndMidnightSchedule()
        testCalendarDialArtworkAndJPEGFixtures()
        testGlobalCoolifyDeploymentOverlayConfigurationAndArbitration()
        testSpotifyNowPlayingArtwork()
        if ProcessInfo.processInfo.environment["SHORTDOCK_SPOTIFY_LIVE_VALIDATION"] == "1" {
            testSpotifyLiveProviderAndOutputFrames()
        }
        testSystemVolumeControlMath()
        testSystemVolumeFeedback()
        testSpotifyRotaryFeedback()
        testPageTransitionSafety()
        testBlankLCDArtwork()
        testLiveTileFormattingAndState()
        testSystemStatsConfigurationAndNativeCalculations()
        testSystemStatsArtworkAndSamplingOverhead()
        testNetworkConfigurationAndIndependentAction()
        testNetworkCounterCalculationsAndInterfaceTransitions()
        testNetworkSamplingCadenceTimeoutAndReconnect()
        testNetworkArtworkAndSamplingOverhead()
        testCustomLiveTileContractAndMigration()
        testCustomLiveTileCommandExecution()
        testCustomLiveTileCancellationStopsDescendants()
        testLocalLiveTileExamples()
        testLiveTileGlobalConcurrencyBound()
        testLiveTileImmediateRefreshCompletion()
        testLiveTileRuntimeOverhead()
        testLiveTileTimezoneRollover()
        testTokscaleDailyAggregation()
        testTokscaleCommandFailureAndMissingDependency()
        testLiveTileMonitorDoesNotOverlapRefreshes()
        testTokensTodayArtworkStateAndBlackBackground()
        testAgentRadarCurrentStateProjection()
        testAgentRadarJPEGPipelineOrientation()
        testArtworkOrientationThroughJPEGPipeline()
        testShellExitAndTimeout()
        testShellCancellationAndConcurrency()
        testCancellationStopsDescendant()
        print("Stage 2 checks passed")
    }

    @MainActor
    private static func runCoolifyAsyncFixtures() {
        let completion = LockedCompletion()
        Task { @MainActor in
            await testCoolifyAPIAndLifecycleFixtures()
            await testCoolifyConnectionPollingLifecycle()
            testCoolifyArtworkStates()
            completion.finish()
        }
        while !completion.isFinished {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private static func testConfigurationDurabilityAndPortableBackups() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShortDock-Configuration-checks-\(UUID().uuidString)", isDirectory: true)
        let sourceRoot = base.appendingPathComponent("Source", isDirectory: true)
        let destinationRoot = base.appendingPathComponent("Destination", isDirectory: true)
        let damagedRoot = base.appendingPathComponent("Damaged", isDirectory: true)
        let migrationRoot = base.appendingPathComponent("Migration", isDirectory: true)
        let rotationRoot = base.appendingPathComponent("Rotation", isDirectory: true)
        let incompatibleRoot = base.appendingPathComponent("Incompatible", isDirectory: true)
        let concurrentRoot = base.appendingPathComponent("Concurrent", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        do {
            let source = ProfileStore(rootURL: sourceRoot)
            let executionMarker = base.appendingPathComponent("import-command-ran.txt")
            let sharedConnection = ExternalConnectionConfiguration(
                id: "portable-coolify",
                name: "Production Coolify",
                instanceURL: "https://coolify.example.test",
                pollingIntervalSeconds: 15
            )
            var primary = PadProfile.starter(named: "Primary")
            primary.pages[0].name = "Studio"
            primary.pages[1].name = "Research"
            primary.pages[2].name = "Operations"
            var key = primary.control("key1", pageID: "page1")
            key.title = "Network"
            key.action = .shellCommand
            key.shellCommand = "touch '\(executionMarker.path)'"
            key.display = .network
            key.network = NetworkLiveTileConfiguration(probeHost: "gateway.example")
            key.customLiveTile = CustomLiveTileConfiguration(command: "touch '\(executionMarker.path)'", refreshIntervalSeconds: 15)
            key.iconFilename = "key1-art.png"
            primary.setControl(key, pageID: "page1")
            var pageTwoKey = primary.control("key2", pageID: "page2")
            pageTwoKey.action = .shortcut
            pageTwoKey.shortcut = "⌘R"
            pageTwoKey.display = .network
            pageTwoKey.network = NetworkLiveTileConfiguration(probeHost: "edge.example")
            primary.setControl(pageTwoKey, pageID: "page2")
            var spotifyKey = primary.control("key4", pageID: "page2")
            spotifyKey.display = .spotifyNowPlaying
            primary.setControl(spotifyKey, pageID: "page2")
            var pageThreeKey = primary.control("key3", pageID: "page3")
            pageThreeKey.action = .systemMediaKey
            pageThreeKey.systemMediaKey = .playPause
            pageThreeKey.display = .systemStats
            pageThreeKey.systemStats = SystemStatsConfiguration(metrics: [.ram], semanticColorsEnabled: true)
            primary.setControl(pageThreeKey, pageID: "page3")
            var coolifyKey = primary.control("key4", pageID: "page3")
            coolifyKey.display = .coolifyDeployments
            coolifyKey.coolifyConnectionID = sharedConnection.id
            primary.setControl(coolifyKey, pageID: "page3")
            primary.setControl(ControlProfile(id: "knob1CW", action: .shortcut, shortcut: "⌘+") )
            primary.setControl(ControlProfile(id: "knob2CCW", action: .systemMediaKey, systemMediaKey: .volumeDown))

            let assetDirectory = source.profileDirectoryURL(for: primary.name)
                .appendingPathComponent("pages", isDirectory: true)
                .appendingPathComponent("page1", isDirectory: true)
                .appendingPathComponent("assets", isDirectory: true)
            try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
            try Data([0x89, 0x50, 0x4e, 0x47]).write(to: assetDirectory.appendingPathComponent("key1-art.png"))
            try source.save(primary, preferences: PortableAppPreferences(appearance: "dark", selectedProfileName: "Primary"))
            _ = try source.create(named: "Secondary")
            try Data(#"{"sessions":[]}"#.utf8).write(to: sourceRoot.appendingPathComponent("AgentRadar.json"))
            try ExternalConnectionStore(rootURL: sourceRoot).save(ExternalConnectionArchive(connections: [sharedConnection]))
            var coolifyState = CoolifyPersistedConnectionState()
            let coolifyBaseline = Date(timeIntervalSince1970: 1_700_000_000)
            coolifyState.apply([
                CoolifyDeploymentObservation(
                    deploymentID: "portable-active",
                    applicationUUID: "app-1",
                    lifecycle: .running,
                    createdAt: coolifyBaseline
                )
            ], at: coolifyBaseline)
            coolifyState.apply([
                CoolifyDeploymentObservation(
                    deploymentID: "portable-active",
                    applicationUUID: "app-1",
                    lifecycle: .failed,
                    createdAt: coolifyBaseline.addingTimeInterval(1)
                )
            ], at: coolifyBaseline.addingTimeInterval(1))
            try CoolifyStateStore(rootURL: sourceRoot).save(coolifyState, connectionID: sharedConnection.id)
            let portableCredentials = MemoryExternalCredentialStore()
            try portableCredentials.setCredential("portable-secret-token", for: sharedConnection.id)

            let archiveURL = base.appendingPathComponent("portable.shortdock")
            try PortableBackupArchive.export(
                store: source,
                preferences: PortableAppPreferences(appearance: "light", selectedProfileName: "Secondary"),
                to: archiveURL
            )
            let inspection = try PortableBackupArchive.inspect(archiveAt: archiveURL)
            expect(inspection.preview.profiles.count == 2, "portable backup previews every profile")
            expect(inspection.preview.profiles.first(where: { $0.id == "Primary" })?.pageNames == ["Studio", "Research", "Operations"], "portable preview lists every saved page")
            expect(inspection.preview.profiles.first(where: { $0.id == "Primary" })?.shellCommandCount == 1, "portable preview identifies executable actions without running them")
            expect(inspection.preview.customLiveTileCommandCount == 1, "portable preview identifies custom Live Tile commands")
            expect(inspection.preview.agentRadarSessionCount == 0, "portable backup includes validated Agent Radar state")
            expect(inspection.preview.externalConnectionCount == 1, "portable backup preserves non-secret provider connection settings")
            expect(inspection.preview.coolifyTrackedDeploymentCount == 1 && inspection.preview.coolifyUnacknowledgedFailureCount == 1, "portable preview includes the tracked Coolify failure and acknowledgment state")
            let archivedConnectionData = try Data(contentsOf: inspection.stagingDirectoryURL.appendingPathComponent("Connections.json"))
            expect(String(data: archivedConnectionData, encoding: .utf8)?.contains("portable-secret-token") != true, "portable backup excludes Keychain API credentials")

            let invalidArchiveURL = base.appendingPathComponent("invalid.shortdock")
            try Data("not a ZIP archive".utf8).write(to: invalidArchiveURL)
            do {
                _ = try PortableBackupArchive.inspect(archiveAt: invalidArchiveURL)
                expect(false, "invalid portable archive is rejected before import")
            } catch {
                expect(true, "invalid portable archive is rejected before import")
            }

            let destination = ProfileStore(rootURL: destinationRoot)
            _ = try destination.create(named: "Old")
            try CoolifyStateStore(rootURL: destinationRoot).save(CoolifyPersistedConnectionState(), connectionID: "old-connection")
            let restoredPreferences = try destination.applyBackup(
                inspection,
                currentPreferences: PortableAppPreferences(appearance: "dark", selectedProfileName: "Old")
            )
            let restored = try destination.load(named: "Primary").profile
            let restoredConnections = try ExternalConnectionStore(rootURL: destinationRoot).load().connections
            let restoredCoolifyState = try CoolifyStateStore(rootURL: destinationRoot).load(connectionID: sharedConnection.id)
            let restoredNames = try destination.names().sorted()
            let fullSnapshotCount = try destination.snapshotCount(fullConfiguration: true)
            expect(restoredPreferences == PortableAppPreferences(appearance: "light", selectedProfileName: "Secondary"), "portable backup restores application preferences")
            expect(restoredNames == ["Primary", "Secondary"], "portable backup replaces all profiles")
            expect(restored.pages[0].control("key1").network.probeHost == "gateway.example", "portable backup preserves Live Tile configuration")
            expect(restored.pages[1].control("key2").network.probeHost == "edge.example", "portable backup preserves page-specific Network configuration")
            expect(restored.pages[1].control("key4").display == .spotifyNowPlaying, "portable backup preserves Spotify tile selection")
            expect(restored.pages[2].control("key3").systemStats == SystemStatsConfiguration(metrics: [.ram], semanticColorsEnabled: true), "portable backup preserves page-specific System Stats configuration")
            expect(restored.pages[2].control("key4").display == .coolifyDeployments && restored.pages[2].control("key4").coolifyConnectionID == sharedConnection.id, "portable backup preserves Coolify tile selection and connection reference")
            expect(restored.pages[0].control("key1").shellCommand == "touch '\(executionMarker.path)'", "portable backup preserves configured actions")
            expect(restored.control("knob1CW").shortcut == "⌘+", "portable backup preserves rotary mappings")
            expect(restored.control("knob2CCW").systemMediaKey == .volumeDown, "portable backup preserves rotary media actions")
            expect(restoredConnections == [sharedConnection], "portable restore reinstates non-secret connection settings")
            expect(restoredCoolifyState.snapshot(health: .fresh).unacknowledgedFailureCount == 1, "portable restore preserves Coolify failure acknowledgment state")
            let restoredAsset = destination.profileDirectoryURL(for: "Primary")
                .appendingPathComponent("pages", isDirectory: true)
                .appendingPathComponent("page1", isDirectory: true)
                .appendingPathComponent("assets", isDirectory: true)
                .appendingPathComponent("key1-art.png")
            expect(FileManager.default.fileExists(atPath: restoredAsset.path), "portable backup carries artwork with relative references")
            expect(FileManager.default.fileExists(atPath: destinationRoot.appendingPathComponent("AgentRadar.json").path), "portable restore includes Agent Radar archive")
            let fullSnapshotRoot = destinationRoot.appendingPathComponent("Backups/Automatic/Full", isDirectory: true)
            let fullSnapshot = try FileManager.default.contentsOfDirectory(at: fullSnapshotRoot, includingPropertiesForKeys: nil).first
            expect(fullSnapshot.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("CoolifyDeployments.json").path) } == true, "pre-import recovery snapshot includes Coolify failure state")
            expect(fullSnapshotCount == 1, "portable restore snapshots the replaced configuration")
            expect(!FileManager.default.fileExists(atPath: executionMarker.path), "preview and import never execute stored shell commands")

            let damaged = ProfileStore(rootURL: damagedRoot)
            var brokenProfile = PadProfile.starter(named: "Broken")
            try damaged.save(brokenProfile)
            let brokenURL = damagedRoot.appendingPathComponent("Profiles", isDirectory: true).appendingPathComponent("Broken.json")
            let unreadableData = Data("{not-json".utf8)
            try unreadableData.write(to: brokenURL, options: .atomic)
            brokenProfile.pages[0].name = "Replacement"
            do {
                try damaged.save(brokenProfile)
                expect(false, "unreadable profile cannot be silently replaced")
            } catch {
                expect((try? Data(contentsOf: brokenURL)) == unreadableData, "failed replacement preserves the original unreadable bytes")
                expect((try? damaged.snapshotCount()) == 1, "failed replacement keeps a recovery snapshot")
            }

            let damagedCoolifyRoot = base.appendingPathComponent("Damaged-Coolify", isDirectory: true)
            let damagedCoolifyURL = damagedCoolifyRoot.appendingPathComponent("CoolifyDeployments.json")
            let damagedCoolifyData = Data("{not-json".utf8)
            try FileManager.default.createDirectory(at: damagedCoolifyRoot, withIntermediateDirectories: true)
            try damagedCoolifyData.write(to: damagedCoolifyURL, options: .atomic)
            do {
                try CoolifyStateStore(rootURL: damagedCoolifyRoot).save(CoolifyPersistedConnectionState(), connectionID: "preserve-corruption")
                expect(false, "unreadable Coolify failure state cannot be silently replaced")
            } catch {
                expect((try? Data(contentsOf: damagedCoolifyURL)) == damagedCoolifyData, "failed Coolify state replacement preserves the original unreadable bytes")
            }

            let migrating = ProfileStore(rootURL: migrationRoot)
            let legacy = PadProfile.starter(named: "Legacy")
            var legacyObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as! [String: Any]
            legacyObject.removeValue(forKey: "schemaVersion")
            let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
            let migrationURL = migrationRoot.appendingPathComponent("Profiles", isDirectory: true).appendingPathComponent("Legacy.json")
            try FileManager.default.createDirectory(at: migrationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try legacyData.write(to: migrationURL, options: .atomic)
            let loadedLegacy = try migrating.load(named: "Legacy")
            expect(loadedLegacy.requiresSchemaMigration, "legacy profile is recognized as requiring migration")
            try migrating.save(loadedLegacy.profile, reason: "schema-migration")
            let migrationSnapshotCount = try migrating.snapshotCount()
            expect(migrationSnapshotCount == 1, "schema migration snapshots the original profile first")
            let migratedObject = try JSONSerialization.jsonObject(with: Data(contentsOf: migrationURL)) as? [String: Any]
            expect((migratedObject?["schemaVersion"] as? Int) == PadProfile.currentSchemaVersion, "successful migration writes the supported schema")

            let incompatible = ProfileStore(rootURL: incompatibleRoot)
            let tooNewProfile = PadProfile.starter(named: "Future")
            try incompatible.save(tooNewProfile)
            let incompatibleURL = incompatibleRoot.appendingPathComponent("Profiles", isDirectory: true).appendingPathComponent("Future.json")
            var futureObject = try JSONSerialization.jsonObject(with: Data(contentsOf: incompatibleURL)) as! [String: Any]
            futureObject["schemaVersion"] = PadProfile.currentSchemaVersion + 1
            let futureData = try JSONSerialization.data(withJSONObject: futureObject)
            try futureData.write(to: incompatibleURL, options: .atomic)
            do {
                try incompatible.save(tooNewProfile)
                expect(false, "unsupported newer schema cannot be silently overwritten")
            } catch {
                expect((try? Data(contentsOf: incompatibleURL)) == futureData, "failed migration preserves unsupported configuration bytes")
            }

            let concurrent = ProfileStore(rootURL: concurrentRoot)
            try concurrent.save(PadProfile.starter(named: "Concurrent"))
            let failures = LockedFailureCounter()
            DispatchQueue.concurrentPerform(iterations: 8) { index in
                var revision = PadProfile.starter(named: "Concurrent")
                revision.pages[0].name = "Writer \(index)"
                do {
                    try ProfileStore(rootURL: concurrentRoot).save(revision)
                } catch {
                    failures.increment()
                }
            }
            let concurrentResult = try concurrent.load(named: "Concurrent").profile
            expect(failures.value == 0, "concurrent profile writers serialize successfully")
            expect(concurrentResult.pages[0].name.hasPrefix("Writer "), "concurrent profile writes leave a valid complete profile")

            let rotating = ProfileStore(rootURL: rotationRoot)
            var rotatingProfile = PadProfile.starter(named: "Rotating")
            try rotating.save(rotatingProfile)
            for index in 0..<14 {
                rotatingProfile.pages[0].name = "Revision \(index)"
                try rotating.save(rotatingProfile)
            }
            let rotatingSnapshotCount = try rotating.snapshotCount()
            expect(rotatingSnapshotCount == ProfileStore.automaticSnapshotLimit, "automatic profile backups stay within the rotating limit")
            expect(!FileManager.default.fileExists(atPath: executionMarker.path), "backup round-trip leaves executable configuration dormant")
        } catch {
            expect(false, "configuration durability and portable backup checks complete: \(error)")
        }
    }

    private static func testLegacyControlDecoding() {
        let legacy = Data(#"{"id":"key1","title":"Build","action":"shellCommand","shortcut":"⌘K","appPath":"","shellCommand":"make"}"#.utf8)
        do {
            let control = try JSONDecoder().decode(ControlProfile.self, from: legacy)
            expect(control.shellCommand == "make" && control.shellTimeoutSeconds == nil, "existing profile without timeout field")
        } catch {
            expect(false, "existing profile decodes: \(error)")
        }
    }

    private static func testThreePageProfileMigration() {
        let legacy = Data(#"""
        {
          "name":"Studio",
          "brightness":37,
          "controls":{
            "key1":{"id":"key1","title":"Build","action":"shellCommand","shellCommand":"make","iconFilename":"build.png","agentRadarEnabled":true},
            "key6":{"id":"key6","title":"Deploy","action":"shortcut","shortcut":"⌘D","liveTile":"tokensToday"},
            "button7":{"id":"button7","action":"shortcut","shortcut":"⌘B"},
            "button8":{"id":"button8","action":"launchApp","appPath":"/Applications/Notes.app"},
            "button9":{"id":"button9","action":"none"},
            "knob1CW":{"id":"knob1CW","action":"shortcut","shortcut":"⌘+"}
          }
        }
        """#.utf8)
        do {
            let profile = try JSONDecoder().decode(PadProfile.self, from: legacy)
            expect(profile.pages.count == 3, "legacy profile expands to exactly three pages")
            expect(profile.pages.map(\.id) == ["page1", "page2", "page3"], "legacy page IDs are stable")
            expect(profile.control("key1").title == "Build", "legacy key label moves to Page 1")
            expect(profile.control("key1").shellCommand == "make", "legacy key action settings move to Page 1")
            expect(profile.control("key1").iconFilename == "build.png", "legacy icon reference is preserved")
            expect(profile.control("key1").display == .agentRadar, "legacy Agent Radar flag migrates into the display choice")
            expect(profile.control("key6").display == .tokensToday, "legacy Tokens Today selection migrates into the display choice")
            expect(profile.control("key6").shortcut == "⌘D", "all six legacy LCD mappings are retained")
            expect(profile.control("key1", pageID: "page2").title.isEmpty, "Page 2 starts with empty LCD keys")
            expect(profile.control("key1", pageID: "page3").action == .none, "Page 3 starts with no key action")
            expect(profile.control("button7").action == .shortcut, "custom B7 mapping is preserved")
            expect(profile.control("button8").appPath == "/Applications/Notes.app", "custom B8 mapping is preserved")
            expect(profile.control("button9").action == .none, "B9 no-action mapping is preserved")
            expect(profile.control("knob1CW").shortcut == "⌘+", "rotary mapping is preserved")

            var selected = profile
            expect(selected.selectPage("page3"), "select Page 3")
            let roundTrip = try JSONDecoder().decode(PadProfile.self, from: JSONEncoder().encode(selected))
            expect(roundTrip.activePageID == "page3", "active page persists through profile encoding")
            expect(roundTrip.control("key1", pageID: "page1").title == "Build", "page migration survives profile round trip")
        } catch {
            expect(false, "legacy profile migrates: \(error)")
        }

        let existingPage = PadPage(id: "legacy-page-id", name: "Tools", controls: [
            "key2": ControlProfile(id: "key2", title: "Terminal", iconFilename: "terminal.png"),
        ])
        let existing = PadProfile(
            name: "Existing",
            brightness: 50,
            controls: ["button8": ControlProfile(id: "button8", action: .shortcut, shortcut: "⌘8")],
            pages: [existingPage],
            activePageID: "legacy-page-id"
        )
        expect(existing.pages[0].id == "legacy-page-id", "existing page ID is retained for icon paths")
        expect(existing.pages[0].name == "Tools", "existing custom page name is retained")
        expect(existing.activePageID == "legacy-page-id", "existing active page remains selected")
        expect(existing.control("key2").iconFilename == "terminal.png", "existing page icon reference is retained")
        expect(existing.pages.count == 3, "existing one-page profile gains two empty pages")
        expect(existing.pageID(for: "button7", action: .pageNavigation) == "legacy-page-id", "B7 targets the existing Page 1 ID")

        let extraPage = PadPage(id: "legacy-page-4", name: "Saved extra", controls: [
            "key3": ControlProfile(id: "key3", title: "Keep this mapping", iconFilename: "old-page.png"),
        ])
        let profileWithOlderExtraPage = PadProfile(
            name: "Older",
            brightness: 50,
            controls: [:],
            pages: [existingPage, PadPage(id: "p2", name: "Two"), PadPage(id: "p3", name: "Three"), extraPage],
            activePageID: "legacy-page-4"
        )
        expect(profileWithOlderExtraPage.visiblePages.count == 3, "only three pages are exposed in the device UI")
        expect(profileWithOlderExtraPage.pages.last?.control("key3").iconFilename == "old-page.png", "older extra-page configuration remains stored")
        expect(profileWithOlderExtraPage.activePageID == "legacy-page-id", "unsupported extra-page active state falls back to Page 1")
    }

    private static func testPageSpecificAndGlobalControls() {
        let page1 = PadPage(id: "page1", name: "One", controls: [
            "key1": ControlProfile(id: "key1", title: "Build", action: .shortcut, shortcut: "⌘B"),
        ])
        let page2 = PadPage(id: "page2", name: "Two", controls: [
            "key1": ControlProfile(id: "key1", title: "Test", action: .shellCommand, shellCommand: "swift test"),
        ])
        let profile = PadProfile(name: "Work", brightness: 50, controls: [
            "knob1CW": ControlProfile(id: "knob1CW", action: .shortcut, shortcut: "⌘+")
        ], pages: [page1, page2])

        expect(profile.control("key1", pageID: "page1").shortcut == "⌘B", "Page 1 action mapping is independent")
        expect(profile.control("key1", pageID: "page2").shellCommand == "swift test", "Page 2 action mapping is independent")
        expect(profile.control("knob1CW", pageID: "page1") == profile.control("knob1CW", pageID: "page2"), "rotary mapping remains global")

        let tileWithAction = ControlProfile(id: "key3", action: .shortcut, shortcut: "⌘3", display: .tokensToday)
        expect(tileWithAction.display == .tokensToday && tileWithAction.action == .shortcut && tileWithAction.shortcut == "⌘3", "display selection remains independent from the press action")
        if let encoded = try? JSONEncoder().encode(tileWithAction),
           let decoded = try? JSONDecoder().decode(ControlProfile.self, from: encoded) {
            expect(decoded == tileWithAction, "display and key action persist together in profiles")
            let object = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any]
            expect(object?["display"] as? String == "tokensToday", "new profiles persist the unified display kind")
            expect(object?["liveTile"] == nil && object?["agentRadarEnabled"] == nil, "new profiles write only the unified display field")
        } else {
            expect(false, "display profile setting round trips")
        }

        let starter = PadProfile.starter()
        expect(starter.pages.count == 3, "new profiles start with three pages")
        expect(starter.pageID(for: "button7", action: starter.control("button7").action) == starter.pages[0].id, "B7 maps directly to Page 1")
        expect(starter.pageID(for: "button8", action: starter.control("button8").action) == starter.pages[1].id, "B8 maps directly to Page 2")
        expect(starter.pageID(for: "button9", action: starter.control("button9").action) == starter.pages[2].id, "B9 maps directly to Page 3")
        expect(starter.pageID(for: "button7", action: .shortcut) == nil, "custom B7 actions do not switch pages")
        expect(starter.pageID(for: "key1", action: .pageNavigation) == nil, "LCD key events never trigger page navigation")
        expect(starter.pageID(for: "knob1CW", action: .pageNavigation) == nil, "encoder events never trigger page navigation")
        var samePage = starter
        expect(!samePage.selectPage(samePage.activePageID), "selecting the active page is a no-op")
    }

    private static func testCoolifyAPIAndLifecycleFixtures() async {
        let connection = ExternalConnectionConfiguration(
            id: "coolify-fixture",
            name: "Fixture Coolify",
            instanceURL: "https://coolify.example.test",
            pollingIntervalSeconds: 10
        )
        expect((try? connection.validatedOrigin().absoluteString) == "https://coolify.example.test", "Coolify connection accepts a validated HTTPS origin")
        expect((try? ExternalConnectionConfiguration(instanceURL: "http://coolify.example.test").validatedOrigin()) == nil, "Coolify connection rejects cleartext HTTP")
        expect((try? ExternalConnectionConfiguration(instanceURL: "https://user@coolify.example.test").validatedOrigin()) == nil, "Coolify connection rejects URL credentials")
        expect((try? ExternalConnectionConfiguration(instanceURL: "https://coolify.example.test/path").validatedOrigin()) == nil, "Coolify connection rejects unexpected URL paths")
        expect((try? ExternalConnectionConfiguration(instanceURL: "https://coolify.example.test/?token=x").validatedOrigin()) == nil, "Coolify connection rejects query strings")
        expect(ExternalConnectionConfiguration().pollingIntervalSeconds == 10, "Coolify connection defaults to 10-second polling")

        expect(CoolifyDeploymentLifecycle.map(apiStatus: "queued") == .queued, "Coolify queued status is distinct")
        expect(CoolifyDeploymentLifecycle.map(apiStatus: "in_progress") == .running, "Coolify in-progress status is distinct")
        expect(CoolifyDeploymentLifecycle.map(apiStatus: "finished") == .succeeded, "Coolify finished status is the documented successful terminal state")
        expect(CoolifyDeploymentLifecycle.map(apiStatus: "failed") == .failed, "Coolify failed status is distinct")
        expect(CoolifyDeploymentLifecycle.map(apiStatus: "cancelled-by-user") == .cancelled, "Coolify cancellation is distinct from failure and success")
        expect(CoolifyDeploymentLifecycle.map(apiStatus: "future-state") == .unknown, "Unknown Coolify status is never inferred as success")
        expect(ExternalPollingBackoff.delay(interval: 10, consecutiveFailures: 1) == 10, "first Coolify retry uses the configured polling interval")
        expect(ExternalPollingBackoff.delay(interval: 10, consecutiveFailures: 2) == 20, "Coolify retry backoff doubles after a failure")
        expect(ExternalPollingBackoff.delay(interval: 10, consecutiveFailures: 20) == 300, "Coolify retry backoff is capped at five minutes")
        let discoveryTime = Date(timeIntervalSince1970: 100)
        expect(CoolifyConnectionMonitor.shouldRefreshApplicationDiscovery(lastRefresh: nil, now: discoveryTime), "Coolify discovery refreshes on the first poll")
        expect(!CoolifyConnectionMonitor.shouldRefreshApplicationDiscovery(lastRefresh: discoveryTime, now: discoveryTime.addingTimeInterval(299.9)), "Coolify discovery cache remains valid before its five-minute refresh")
        expect(CoolifyConnectionMonitor.shouldRefreshApplicationDiscovery(lastRefresh: discoveryTime, now: discoveryTime.addingTimeInterval(300)), "Coolify discovery refreshes at the five-minute boundary")

        var profile = PadProfile.starter(named: "Shared Coolify")
        var firstKey = profile.control("key1", pageID: "page1")
        firstKey.action = .systemMediaKey
        firstKey.systemMediaKey = .nextTrack
        firstKey.display = .coolifyDeployments
        firstKey.coolifyConnectionID = connection.id
        profile.setControl(firstKey, pageID: "page1")
        var secondKey = profile.control("key2", pageID: "page1")
        secondKey.display = .coolifyDeployments
        secondKey.coolifyConnectionID = connection.id
        profile.setControl(secondKey, pageID: "page1")
        var pageTwoKey = profile.control("key4", pageID: "page2")
        pageTwoKey.display = .coolifyDeployments
        pageTwoKey.coolifyConnectionID = connection.id
        profile.setControl(pageTwoKey, pageID: "page2")
        expect(CoolifyDeploymentRadar.connectionIDs(in: profile) == Set([connection.id]), "Coolify connection references deduplicate across keys and profile pages")
        let decoded = try? JSONDecoder().decode(ControlProfile.self, from: JSONEncoder().encode(firstKey))
        expect(decoded?.action == .systemMediaKey && decoded?.systemMediaKey == .nextTrack && decoded?.display == .coolifyDeployments && decoded?.coolifyConnectionID == connection.id, "Coolify display selection persists independently from its configured action")

        let transport = FixtureExternalRequestTransport()
        let resourcesFixture = #"[{"uuid":"app-1","name":"API","type":"App\\Models\\Application"},{"uuid":"service-1","name":"Database","type":"App\\Models\\Service"}]"#
        transport.set("/api/v1/resources", json: resourcesFixture)
        transport.set("/api/v1/deployments", json: #"[{"deployment_uuid":"active-1","application_id":"10","status":"in_progress","created_at":"2023-11-14T22:13:20Z"}]"#)
        transport.set("/api/v1/deployments/applications/app-1", json: #"{"count":0,"deployments":[]}"#)
        let client = CoolifyDeploymentAPIClient(connection: connection, transport: transport)
        do {
            let result = try await client.testConnection(token: "fixture-token")
            expect(result.accessibleApplicationCount == 1 && result.activeDeploymentCount == 1, "read-only Coolify test verifies accessible applications and active deployments")
        } catch {
            expect(false, "valid fixture credentials pass the Coolify read-only connection test: \(error)")
        }
        for request in transport.requests {
            expect(request.httpMethod == "GET", "Coolify monitoring fixture only sends GET requests")
            expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token", "Coolify credentials stay in the Bearer header")
            expect(request.url?.host == "coolify.example.test", "Coolify authorization is attached only to the configured origin")
        }

        let baselineTime = Date(timeIntervalSince1970: 1_700_000_000)
        var state = CoolifyPersistedConnectionState()
        state.apply([
            CoolifyDeploymentObservation(deploymentID: "baseline-failure", applicationUUID: "app-1", lifecycle: .failed, createdAt: baselineTime.addingTimeInterval(-60)),
            CoolifyDeploymentObservation(deploymentID: "baseline-success", applicationUUID: "app-1", lifecycle: .succeeded, createdAt: baselineTime.addingTimeInterval(-90)),
            CoolifyDeploymentObservation(deploymentID: "active-1", applicationUUID: "app-1", lifecycle: .running, createdAt: baselineTime.addingTimeInterval(-10)),
            CoolifyDeploymentObservation(deploymentID: "active-2", applicationUUID: "app-1", lifecycle: .queued, createdAt: baselineTime.addingTimeInterval(-5)),
        ], at: baselineTime)
        expect(state.snapshot(health: .fresh, now: baselineTime).unacknowledgedFailureCount == 0, "initial Coolify baseline does not notify old failures")
        expect(state.snapshot(health: .fresh, now: baselineTime).recentFailureCount == 0, "initial Coolify baseline does not create terminal overlay feedback")
        expect(state.recentSuccessUntil == nil, "initial Coolify baseline does not show historical successful deployments")
        expect(state.snapshot(health: .fresh).activeDeploymentCount == 2, "multiple active Coolify deployments are counted together")

        let unusedLogs = String(repeating: "fixture-log-", count: 256)
        let unusedConfiguration = String(repeating: "fixture-config-", count: 256)
        let historyRows: [[String: Any]] = [
            ["deployment_uuid": "active-1", "application_id": "10", "status": "finished", "created_at": "2023-11-14T22:13:21Z", "logs": unusedLogs, "configuration_snapshot": unusedConfiguration],
            ["deployment_uuid": "active-2", "application_id": "10", "status": "cancelled-by-user", "created_at": "2023-11-14T22:13:22Z", "logs": unusedLogs, "configuration_snapshot": unusedConfiguration],
            ["deployment_uuid": "fast-failure", "application_id": "10", "status": "failed", "created_at": "2023-11-14T22:13:23Z", "logs": unusedLogs, "configuration_snapshot": unusedConfiguration],
            ["deployment_uuid": "cancelled-1", "application_id": "10", "status": "cancelled-by-user", "created_at": "2023-11-14T22:13:24Z", "logs": unusedLogs, "configuration_snapshot": unusedConfiguration],
        ]
        let historyFixture = try! JSONSerialization.data(withJSONObject: ["count": historyRows.count, "deployments": historyRows])
        let historyFixtureString = String(data: historyFixture, encoding: .utf8)!
        var leanHistoryRows = historyRows
        for index in leanHistoryRows.indices {
            leanHistoryRows[index].removeValue(forKey: "logs")
            leanHistoryRows[index].removeValue(forKey: "configuration_snapshot")
        }
        let leanHistoryFixture = try! JSONSerialization.data(withJSONObject: ["count": leanHistoryRows.count, "deployments": leanHistoryRows])
        let unusedFixtureBytes = historyFixture.count - leanHistoryFixture.count
        transport.set("/api/v1/deployments", json: "[]")
        transport.set("/api/v1/deployments/applications/app-1", json: historyFixtureString)
        do {
            let discovery = try await client.discoverApplications(token: "fixture-token")
            let active = try await client.pollActiveDeployments(token: "fixture-token", awaitingTerminalConfirmation: [])
            let observation = try await client.reconcileHistory(applicationUUIDs: discovery.applicationUUIDs, token: "fixture-token")
            state.apply(observation.deployments, at: baselineTime.addingTimeInterval(10))
            let snapshot = state.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(10))
            expect(discovery.requestCount == 1 && active.requestCount == 1 && observation.requestCount == 1, "Coolify uses independent one-request discovery, active, and history fixture operations")
            expect(discovery.responseBytes + active.responseBytes + observation.responseBytes == resourcesFixture.utf8.count + 2 + historyFixture.count, "Coolify fixture measures full responses, including ignored fields")
            expect(unusedFixtureBytes > 20_000, "Coolify fixture includes measurable unused logs and configuration snapshot payload")
            expect(snapshot.activeDeploymentCount == 0, "completed and cancelled deployments leave the active deployment count")
            expect(snapshot.unacknowledgedFailureCount == 1, "a fast failed deployment found in history becomes visible")
            expect(snapshot.recentFailureCount == 1, "a newly discovered post-baseline failure receives a temporary feedback deadline")
            expect(snapshot.visualState(now: baselineTime.addingTimeInterval(10)) == .failed(1), "unacknowledged Coolify failures outrank active and recent-success states")
            expect(snapshot.blocksNonessentialOverlays, "unacknowledged Coolify failure blocks Spotify and volume overlays on its key")
            expect(state.deployments["cancelled-1"]?.lifecycle == .cancelled, "cancelled deployments remain explicitly recorded")
            expect(state.recentSuccessUntil == baselineTime.addingTimeInterval(15), "verified successful completion is shown for five seconds")
            let failureFeedbackUntil = state.deployments["fast-failure"]?.terminalFeedbackUntil
            state.apply(observation.deployments + active.deployments + observation.deployments, at: baselineTime.addingTimeInterval(11))
            expect(state.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(11)).unacknowledgedFailureCount == 1, "duplicate response records do not duplicate failure counts")
            expect(state.deployments["fast-failure"]?.terminalFeedbackUntil == failureFeedbackUntil, "repeated polling does not restart failure feedback")
            let repeatedHistory = try await client.reconcileHistory(applicationUUIDs: discovery.applicationUUIDs, token: "fixture-token")
            expect(repeatedHistory.requestCount == 1 && state.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(11)).unacknowledgedFailureCount == 1, "historical and active polling deduplicate notification state by deployment ID")
            expect(state.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(16)).recentFailureCount == 0, "failure feedback expires independently of its retained failure history")
            let combinedBytes = discovery.responseBytes + active.responseBytes + observation.responseBytes
            print(String(format: "Coolify one-app fixture payload: %d bytes across 3 independently scheduled GETs, including %d unused log/config bytes", combinedBytes, unusedFixtureBytes))
        } catch {
            expect(false, "deployment history fixture detects rapid terminal transitions: \(error)")
        }

        for applicationCount in [1, 10, 25, 50] {
            let fixtureTransport = FixtureExternalRequestTransport()
            let applicationIDs = (1...applicationCount).map { "app-\($0)" }
            let resources = applicationIDs.map { ["uuid": $0, "name": $0, "type": "application"] }
            let resourcesData = try! JSONSerialization.data(withJSONObject: resources)
            fixtureTransport.set("/api/v1/resources", json: String(data: resourcesData, encoding: .utf8)!)
            fixtureTransport.set("/api/v1/deployments", json: "[]")
            for id in applicationIDs {
                fixtureTransport.set("/api/v1/deployments/applications/\(id)", json: #"{"count":0,"deployments":[]}"#)
            }
            let countClient = CoolifyDeploymentAPIClient(connection: connection, transport: fixtureTransport, historyRequestSpacing: 0)
            do {
                let discovery = try await countClient.discoverApplications(token: "fixture-token")
                let active = try await countClient.pollActiveDeployments(token: "fixture-token", awaitingTerminalConfirmation: [])
                let history = try await countClient.reconcileHistory(applicationUUIDs: discovery.applicationUUIDs, token: "fixture-token")
                let priorAuditDaily = (applicationCount + 1) * 8_640 + 1_440
                let activeDaily = 86_400 / connection.pollingIntervalSeconds
                let discoveryDaily = Int(86_400 / CoolifyConnectionMonitor.applicationDiscoveryRefreshInterval)
                let historyDaily = applicationCount * Int(86_400 / CoolifyConnectionMonitor.historicalReconciliationInterval)
                let optimizedDaily = activeDaily + discoveryDaily + historyDaily
                expect(discovery.requestCount == 1 && active.requestCount == 1 && history.requestCount == applicationCount, "Coolify fixture measures one active GET and one history GET per application for \(applicationCount) apps")
                expect(priorAuditDaily == (applicationCount + 1) * 8_640 + 1_440, "previous audit daily volume formula includes one history request per ten-second poll")
                expect(optimizedDaily == 8_640 + 288 + applicationCount * 288, "optimized daily volume uses independent 10-second and five-minute schedules")
                print("Coolify \(applicationCount) apps: prior \(priorAuditDaily) → optimized \(optimizedDaily) GETs/day idle; active fixture \(active.requestCount), history fixture \(history.requestCount)")
            } catch {
                expect(false, "Coolify request-count fixture runs for \(applicationCount) apps: \(error)")
            }
        }

        do {
            let paginatedTransport = FixtureExternalRequestTransport(delayNanoseconds: 1_000_000)
            let firstPage = (0..<25).map { index in
                ["deployment_uuid": "old-\(index)", "application_id": "10", "status": "finished", "created_at": "2023-11-14T22:13:20Z"]
            }
            let secondPage = (0..<5).map { index in
                ["deployment_uuid": index == 0 ? "late-failure" : "tail-\(index)", "application_id": "10", "status": index == 0 ? "failed" : "finished", "created_at": "2023-11-14T22:13:30Z"]
            }
            let firstPageData = try JSONSerialization.data(withJSONObject: ["count": 30, "deployments": firstPage])
            let secondPageData = try JSONSerialization.data(withJSONObject: ["count": 30, "deployments": secondPage])
            paginatedTransport.set("/api/v1/deployments/applications/app-page", json: String(data: firstPageData, encoding: .utf8)!)
            paginatedTransport.set(
                "/api/v1/deployments/applications/app-page",
                json: String(data: secondPageData, encoding: .utf8)!,
                query: [URLQueryItem(name: "skip", value: "25"), URLQueryItem(name: "take", value: "25")]
            )
            let paginated = try await CoolifyDeploymentAPIClient(
                connection: connection,
                transport: paginatedTransport,
                historyRequestSpacing: 0
            ).reconcileHistory(applicationUUIDs: ["app-page"], token: "fixture-token")
            expect(paginated.requestCount == 2, "history reconciliation follows skip/take pagination past the first 25 records")
            expect(paginated.deployments.contains(where: { $0.deploymentID == "late-failure" }), "a failure beyond the first history page is discovered")
            expect(paginated.incompleteApplicationUUIDs.isEmpty, "all fixture pages are accounted for before history is marked complete")
            var shortLivedState = CoolifyPersistedConnectionState()
            shortLivedState.apply([], at: baselineTime)
            shortLivedState.apply(paginated.deployments, at: baselineTime.addingTimeInterval(300))
            expect(shortLivedState.snapshot(health: .fresh).unacknowledgedFailureCount == 1, "historical reconciliation reports a short-lived terminal failure missed by active polling")

            let fullPageRows = (0..<25).map { index in
                ["deployment_uuid": "page-item-\(index)", "application_id": "10", "status": "finished", "created_at": "2023-11-14T22:13:20Z"]
            }
            let fullPageData = try JSONSerialization.data(withJSONObject: ["count": 500, "deployments": fullPageRows])
            let budgetTransport = FixtureExternalRequestTransport()
            let appIDs = (1...50).map { "app-\($0)" }
            for id in appIDs {
                budgetTransport.set("/api/v1/deployments/applications/\(id)", json: String(data: fullPageData, encoding: .utf8)!)
            }
            let budgetResult = try await CoolifyDeploymentAPIClient(
                connection: connection,
                transport: budgetTransport,
                historyRequestSpacing: 0
            ).reconcileHistory(applicationUUIDs: appIDs, token: "fixture-token")
            expect(budgetResult.requestCount == CoolifyDeploymentAPIClient.maximumHistoryRequestsPerReconciliation, "history pagination stops at the per-reconciliation request budget")
            expect(budgetResult.incompleteApplicationUUIDs.count == 50, "budget-limited pagination marks every unfinished application incomplete")
            expect(budgetTransport.maximumConcurrentRequests == 1, "historical application requests are serialized to avoid bursts")
        } catch {
            expect(false, "Coolify pagination and history request-budget fixtures run: \(error)")
        }

        do {
            let terminalTransport = FixtureExternalRequestTransport()
            terminalTransport.set("/api/v1/deployments", json: "[]")
            terminalTransport.set("/api/v1/deployments/vanished", json: #"{"deployment_uuid":"vanished","application_id":"10","status":"finished","created_at":"2023-11-14T22:13:30Z"}"#)
            let knownActive = CoolifyTrackedDeployment(
                id: "vanished",
                applicationUUID: "app-1",
                lifecycle: .running,
                failureAcknowledged: false,
                createdAt: baselineTime,
                lastObservedAt: baselineTime
            )
            let confirmed = try await CoolifyDeploymentAPIClient(connection: connection, transport: terminalTransport).pollActiveDeployments(
                token: "fixture-token",
                awaitingTerminalConfirmation: [knownActive]
            )
            expect(confirmed.requestCount == 2 && confirmed.deployments.first(where: { $0.deploymentID == "vanished" })?.lifecycle == .succeeded, "disappeared active deployment receives an explicit terminal detail lookup")

            let removedApplicationTransport = FixtureExternalRequestTransport()
            removedApplicationTransport.set("/api/v1/deployments/applications/missing-app", json: #"{"message":"Not found"}"#, statusCode: 404)
            let missingApp = try await CoolifyDeploymentAPIClient(connection: connection, transport: removedApplicationTransport, historyRequestSpacing: 0)
                .reconcileHistory(applicationUUIDs: ["missing-app"], token: "fixture-token")
            expect(missingApp.incompleteApplicationUUIDs == ["missing-app"], "a stale app UUID is explicitly marked unreconciled for the next discovery refresh")
            expect(missingApp.requestCount == 1 && removedApplicationTransport.requests.count == 1, "history 404 does not trigger an unbounded discovery retry loop")

            let missingDeploymentTransport = FixtureExternalRequestTransport()
            missingDeploymentTransport.set("/api/v1/deployments", json: "[]")
            missingDeploymentTransport.set("/api/v1/deployments/vanished", json: #"{"message":"Not found"}"#, statusCode: 404)
            let missingConfirmation = try await CoolifyDeploymentAPIClient(connection: connection, transport: missingDeploymentTransport)
                .pollActiveDeployments(token: "fixture-token", awaitingTerminalConfirmation: [knownActive])
            let unknown = missingConfirmation.deployments.first(where: { $0.deploymentID == "vanished" })
            expect(unknown?.lifecycle == .unknown && unknown?.terminalConfirmationPending == true, "404 is visible as unknown and remains queued for explicit terminal confirmation")

            let boundedTerminalTransport = FixtureExternalRequestTransport()
            boundedTerminalTransport.set("/api/v1/deployments", json: "[]")
            let pendingDeployments = (0..<6).map { index in
                CoolifyTrackedDeployment(
                    id: "pending-\(index)",
                    applicationUUID: "app-1",
                    lifecycle: .running,
                    failureAcknowledged: false,
                    createdAt: baselineTime,
                    lastObservedAt: baselineTime
                )
            }
            for deployment in pendingDeployments {
                boundedTerminalTransport.set(
                    "/api/v1/deployments/\(deployment.id)",
                    json: #"{"deployment_uuid":"\#(deployment.id)","application_id":"10","status":"finished","created_at":"2023-11-14T22:13:30Z"}"#
                )
            }
            let boundedClient = CoolifyDeploymentAPIClient(connection: connection, transport: boundedTerminalTransport, historyRequestSpacing: 0)
            let firstConfirmationBatch = try await boundedClient.pollActiveDeployments(
                token: "fixture-token",
                awaitingTerminalConfirmation: pendingDeployments
            )
            let nextCursor = firstConfirmationBatch.nextTerminalLookupCursor ?? 0
            let remainingPending = Array(pendingDeployments.dropFirst(CoolifyDeploymentAPIClient.maximumTerminalLookupsPerActivePoll))
            let secondConfirmationBatch = try await boundedClient.pollActiveDeployments(
                token: "fixture-token",
                awaitingTerminalConfirmation: remainingPending,
                terminalLookupCursor: nextCursor
            )
            expect(firstConfirmationBatch.requestCount == 5 && secondConfirmationBatch.requestCount == 3, "terminal detail checks are capped at four per active poll and continue next cycle")
            expect(firstConfirmationBatch.deployments.filter { $0.lifecycle == .succeeded }.count == 4 && secondConfirmationBatch.deployments.filter { $0.lifecycle == .succeeded }.count == 2, "bounded terminal lookup batches explicitly confirm all tracked deployments")
        } catch {
            expect(false, "Coolify terminal confirmation and stale discovery fixtures run: \(error)")
        }

        var oldFailure = CoolifyPersistedConnectionState()
        oldFailure.apply([], at: baselineTime)
        oldFailure.apply([
            CoolifyDeploymentObservation(deploymentID: "old-failure", applicationUUID: "app-1", lifecycle: .failed, createdAt: baselineTime.addingTimeInterval(-1))
        ], at: baselineTime.addingTimeInterval(1))
        expect(oldFailure.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(1)).unacknowledgedFailureCount == 0, "history first observed after baseline does not alert on an older failure")
        expect(oldFailure.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(1)).recentFailureCount == 0, "history first observed after baseline does not create a failure overlay")
        oldFailure.apply([
            CoolifyDeploymentObservation(deploymentID: "unknown-1", applicationUUID: "app-1", lifecycle: .unknown, createdAt: baselineTime.addingTimeInterval(2))
        ], at: baselineTime.addingTimeInterval(2))
        expect(oldFailure.snapshot(health: .fresh).unknownDeploymentCount == 1, "unmapped terminal status remains visibly unknown")
        expect(oldFailure.snapshot(health: .stale).visualState(now: baselineTime.addingTimeInterval(3)) == .stale, "stale provider data remains distinguishable from confirmed idle")

        var pendingTerminalState = CoolifyPersistedConnectionState()
        pendingTerminalState.apply([
            CoolifyDeploymentObservation(deploymentID: "pending-terminal", applicationUUID: "app-1", lifecycle: .running, createdAt: baselineTime)
        ], at: baselineTime)
        pendingTerminalState.apply([
            CoolifyDeploymentObservation(
                deploymentID: "pending-terminal",
                applicationUUID: "app-1",
                lifecycle: .failed,
                createdAt: baselineTime,
                terminalConfirmationPending: true
            )
        ], at: baselineTime.addingTimeInterval(1))
        expect(pendingTerminalState.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(1)).recentFailureCount == 0,
               "an unverified terminal observation does not trigger failure feedback")

        var concurrentState = CoolifyPersistedConnectionState()
        concurrentState.apply([
            CoolifyDeploymentObservation(deploymentID: "concurrent-failure", applicationUUID: "app-1", lifecycle: .running, createdAt: baselineTime),
            CoolifyDeploymentObservation(deploymentID: "concurrent-success", applicationUUID: "app-1", lifecycle: .running, createdAt: baselineTime),
        ], at: baselineTime)
        concurrentState.apply([
            CoolifyDeploymentObservation(deploymentID: "concurrent-failure", applicationUUID: "app-1", lifecycle: .failed, createdAt: baselineTime),
            CoolifyDeploymentObservation(deploymentID: "concurrent-success", applicationUUID: "app-1", lifecycle: .running, createdAt: baselineTime),
        ], at: baselineTime.addingTimeInterval(1))
        let overlapping = concurrentState.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(1))
        let overlappingOverlay = CoolifyGlobalDeploymentOverlayArbiter.overlaySnapshot(
            enabled: true,
            configuredConnectionCount: 1,
            snapshots: [overlapping],
            now: baselineTime.addingTimeInterval(1)
        )
        expect(overlapping.activeDeploymentCount == 1 && overlappingOverlay?.visualState(now: baselineTime.addingTimeInterval(1)) == .deploying(1),
               "concurrent active deployments keep deploying feedback visible while another deployment fails")
        let terminalAt = baselineTime.addingTimeInterval(2)
        concurrentState.apply([
            CoolifyDeploymentObservation(deploymentID: "concurrent-failure", applicationUUID: "app-1", lifecycle: .failed, createdAt: baselineTime),
            CoolifyDeploymentObservation(deploymentID: "concurrent-success", applicationUUID: "app-1", lifecycle: .succeeded, createdAt: baselineTime),
        ], at: terminalAt)
        let concurrentTerminal = concurrentState.snapshot(health: .fresh, now: terminalAt)
        expect(concurrentTerminal.recentFailureCount == 1 && concurrentTerminal.recentSuccessUntil == terminalAt.addingTimeInterval(5),
               "concurrent verified terminal outcomes keep independent feedback deadlines")
        concurrentState.apply([
            CoolifyDeploymentObservation(deploymentID: "concurrent-failure", applicationUUID: "app-1", lifecycle: .failed, createdAt: baselineTime),
            CoolifyDeploymentObservation(deploymentID: "concurrent-success", applicationUUID: "app-1", lifecycle: .succeeded, createdAt: baselineTime),
        ], at: terminalAt.addingTimeInterval(1))
        expect(concurrentState.deployments["concurrent-failure"]?.terminalFeedbackUntil == baselineTime.addingTimeInterval(6),
               "repeated concurrent polling does not restart either terminal timer")
        expect(concurrentState.recentSuccessUntil == terminalAt.addingTimeInterval(5),
               "repeated concurrent polling does not restart the independent success timer")

        let persistenceBenchmarkRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShortDock-Coolify-Persistence-Benchmark-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: persistenceBenchmarkRoot) }
        do {
            var largeState = CoolifyPersistedConnectionState()
            largeState.apply((0..<341).map { index in
                CoolifyDeploymentObservation(
                    deploymentID: "benchmark-\(index)",
                    applicationUUID: "app-\(index % 10)",
                    lifecycle: .succeeded,
                    createdAt: baselineTime.addingTimeInterval(TimeInterval(index))
                )
            }, at: baselineTime)
            let stateStore = CoolifyStateStore(rootURL: persistenceBenchmarkRoot)
            let wallStart = ProcessInfo.processInfo.systemUptime
            let cpuStart = processCPUTime()
            for _ in 0..<10 {
                try stateStore.save(largeState, connectionID: "benchmark-connection")
            }
            let wallMilliseconds = (ProcessInfo.processInfo.systemUptime - wallStart) * 1_000
            let cpuMilliseconds = (processCPUTime() - cpuStart) * 1_000
            print(String(format: "Coolify persistence fixture: 341 deployments · %.2f ms wall / %.2f ms CPU per atomic save", wallMilliseconds / 10, cpuMilliseconds / 10))
        } catch {
            expect(false, "Coolify deployment state persistence benchmark runs: \(error)")
        }

        let persistenceRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShortDock-Coolify-Acknowledgment-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: persistenceRoot) }
        do {
            let stateStore = CoolifyStateStore(rootURL: persistenceRoot)
            var persistedFailure = CoolifyPersistedConnectionState()
            persistedFailure.apply([], at: baselineTime)
            persistedFailure.apply([
                CoolifyDeploymentObservation(
                    deploymentID: "new-failure",
                    applicationUUID: "app-1",
                    lifecycle: .failed,
                    createdAt: baselineTime.addingTimeInterval(1)
                )
            ], at: baselineTime.addingTimeInterval(1))
            try stateStore.save(persistedFailure, connectionID: connection.id)
            let restartedState = try stateStore.load(connectionID: connection.id)
            let restartedSnapshot = restartedState.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(1))
            expect(restartedSnapshot.unacknowledgedFailureCount == 1 && restartedSnapshot.blocksNonessentialOverlays, "unacknowledged Coolify failure survives application restart")
            expect(restartedSnapshot.recentFailureCount == 1, "a newly verified failure keeps only its remaining feedback window across restart")
            expect(restartedState.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(7)).recentFailureCount == 0,
                   "restarting after feedback expiry does not replay a historical failure")

            var acknowledgedState = restartedState
            acknowledgedState.acknowledgeFailures(at: baselineTime.addingTimeInterval(2))
            try stateStore.save(acknowledgedState, connectionID: connection.id)
            let acknowledgedAfterRestart = try stateStore.load(connectionID: connection.id)
            expect(acknowledgedAfterRestart.snapshot(health: .fresh).unacknowledgedFailureCount == 0, "failure acknowledgment survives another application restart")
            expect(acknowledgedAfterRestart.deployments["new-failure"]?.lifecycle == .failed, "acknowledgment never marks a failed deployment as resolved")
            expect(!acknowledgedAfterRestart.snapshot(health: .fresh).blocksNonessentialOverlays, "acknowledged failures release Spotify and volume overlay priority")
            expect(acknowledgedAfterRestart.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(2)).recentFailureCount == 1,
                   "acknowledgment does not control or restart the independent five-second terminal feedback window")
            expect(acknowledgedAfterRestart.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(2)).blocksNonessentialOverlays,
                   "verified failure feedback keeps priority until its timer expires")

            let legacyFailure = CoolifyTrackedDeployment(
                id: "legacy-unacknowledged",
                applicationUUID: "app-1",
                lifecycle: .failed,
                failureAcknowledged: false,
                createdAt: baselineTime,
                lastObservedAt: baselineTime
            )
            var legacyState = CoolifyPersistedConnectionState()
            legacyState.baselineEstablished = true
            legacyState.baselineAt = baselineTime
            legacyState.deployments[legacyFailure.id] = legacyFailure
            let legacyData = try JSONEncoder().encode(legacyState)
            let legacyArchive = try JSONDecoder().decode(CoolifyPersistedConnectionState.self, from: legacyData)
            let legacySnapshot = legacyArchive.snapshot(health: .fresh, now: baselineTime.addingTimeInterval(100))
            expect(legacySnapshot.unacknowledgedFailureCount == 1 && legacySnapshot.recentFailureCount == 0,
                   "legacy unacknowledged failure history remains stored without replaying a notification")
            expect(CoolifyGlobalDeploymentOverlayArbiter.overlaySnapshot(
                enabled: true,
                configuredConnectionCount: 1,
                snapshots: [legacySnapshot],
                now: baselineTime.addingTimeInterval(100)
            ) == nil, "legacy unacknowledged failures cannot occupy the global overlay after upgrade")
        } catch {
            expect(false, "Coolify failure acknowledgment persistence fixtures run: \(error)")
        }

        let invalidTransport = FixtureExternalRequestTransport()
        invalidTransport.set("/api/v1/resources", json: #"{"message":"Unauthenticated."}"#, statusCode: 401)
        do {
            _ = try await CoolifyDeploymentAPIClient(connection: connection, transport: invalidTransport).testConnection(token: "invalid-fixture-token")
            expect(false, "invalid fixture credentials are rejected")
        } catch let error as ExternalConnectionError {
            expect(error == .httpStatus(401), "invalid fixture credentials report an authentication failure without logging the token")
        } catch {
            expect(false, "invalid fixture credentials return a safe provider error")
        }

        let rateLimitTransport = FixtureExternalRequestTransport()
        rateLimitTransport.set("/api/v1/resources", json: #"{"message":"Slow down"}"#, statusCode: 429, retryAfter: "17")
        do {
            _ = try await AuthenticatedExternalRequestClient(connection: connection, transport: rateLimitTransport)
                .get(path: ["resources"], token: "fixture-token")
            expect(false, "Coolify rate limits surface a retry delay")
        } catch let error as ExternalConnectionError {
            if case .rateLimited(let retryAfter) = error {
                expect(retryAfter == 17, "Retry-After seconds are preserved for the shared cooldown")
            } else {
                expect(false, "HTTP 429 is represented as a rate-limit condition")
            }
        } catch {
            expect(false, "Coolify rate limit returns a safe provider error")
        }

        let redirectTransport = FixtureExternalRequestTransport()
        redirectTransport.set(
            "/api/v1/resources",
            json: "[]",
            redirectURL: URL(string: "https://unrelated.example.test/api/v1/resources")
        )
        do {
            _ = try await AuthenticatedExternalRequestClient(connection: connection, transport: redirectTransport)
                .get(path: ["resources"], token: "fixture-token")
            expect(false, "redirects to unrelated hosts are rejected")
        } catch let error as ExternalConnectionError {
            expect(error == .invalidResponse, "authorization redirect protection rejects an unrelated final host")
        } catch {
            expect(false, "unrelated-host redirect fails with a safe error")
        }
        expect(redirectTransport.requests.count == 1 && redirectTransport.requests[0].url?.host == "coolify.example.test", "the Bearer request is never retargeted to an unrelated host")
    }

    @MainActor
    private static func testCoolifyConnectionPollingLifecycle() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShortDock-Coolify-Polling-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let connection = ExternalConnectionConfiguration(
            id: "poll-fixture",
            name: "Polling fixture",
            instanceURL: "https://coolify.example.test"
        )
        let credentials = MemoryExternalCredentialStore()
        try? credentials.setCredential("fixture-token", for: connection.id)
        let transport = FixtureExternalRequestTransport(delayNanoseconds: 5_000_000)
        transport.set("/api/v1/resources", json: #"[{"uuid":"app-1","name":"API","type":"application"}]"#)
        transport.set("/api/v1/deployments", json: "[]")
        transport.set("/api/v1/deployments/applications/app-1", json: #"{"count":0,"deployments":[]}"#)

        do {
            let monitor = try CoolifyConnectionMonitor(
                configuration: connection,
                stateStore: CoolifyStateStore(rootURL: root),
                credentialStore: credentials,
                transport: transport
            )
            monitor.setEnabled(true)
            try await Task.sleep(nanoseconds: 60_000_000)
            monitor.setEnabled(false)
            let disconnectedRequestCount = transport.requests.count
            try await Task.sleep(nanoseconds: 20_000_000)
            expect(transport.requests.count == disconnectedRequestCount, "Coolify polling is paused while the physical device is disconnected")
            expect(monitor.pollCount == 1 && monitor.requestCount == 3, "independent startup schedules complete one active, discovery, and history request")
            expect(monitor.summary.health == .stale, "device disconnection pauses Coolify polling and marks data stale")

            monitor.setEnabled(true)
            try await Task.sleep(nanoseconds: 60_000_000)
            expect(monitor.pollCount == 2 && monitor.snapshot.health == .fresh, "device reconnection immediately refreshes the persisted Coolify state")
            monitor.setEnabled(false)
            transport.set("/api/v1/deployments", json: #"{"message":"Unavailable"}"#, statusCode: 503)
            monitor.setEnabled(true)
            try await Task.sleep(nanoseconds: 25_000_000)
            expect(monitor.pollCount == 2 && monitor.summary.health == .stale, "Coolify network outage retains the last confirmed state as stale")
            monitor.setEnabled(false)
            transport.set("/api/v1/deployments", json: "[]")
            monitor.setEnabled(true)
            try await Task.sleep(nanoseconds: 60_000_000)
            expect(monitor.pollCount == 3 && monitor.snapshot.health == .fresh, "Coolify polling recovers after connectivity returns")
            expect(monitor.requestCount == 11, "Coolify runtime counts independent active, discovery, and history requests across reconnection")

            let scheduleRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ShortDock-Coolify-Schedules-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: scheduleRoot) }
            let scheduleTransport = FixtureExternalRequestTransport(delayNanoseconds: 8_000_000)
            scheduleTransport.set("/api/v1/resources", json: #"[{"uuid":"app-1","name":"API","type":"application"}]"#)
            scheduleTransport.set("/api/v1/deployments", json: #"[{"deployment_uuid":"fast","application_id":"10","status":"in_progress","created_at":"2026-12-25T00:00:00Z"}]"#)
            scheduleTransport.set("/api/v1/deployments/applications/app-1", json: #"{"count":1,"deployments":[{"deployment_uuid":"fast","application_id":"10","status":"failed","created_at":"2026-12-25T00:00:00Z"}]}"#)
            let scheduleMonitor = try CoolifyConnectionMonitor(
                configuration: connection,
                stateStore: CoolifyStateStore(rootURL: scheduleRoot),
                credentialStore: credentials,
                transport: scheduleTransport,
                activePollingInterval: 0.14,
                discoveryInterval: 0.22,
                historyInterval: 0.30,
                historyRequestSpacing: 0
            )
            let scheduleStarted = ProcessInfo.processInfo.systemUptime
            scheduleMonitor.setEnabled(true)
            while scheduleMonitor.snapshot.activeDeploymentCount == 0 && ProcessInfo.processInfo.systemUptime - scheduleStarted < 0.5 {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            let activeDetectionMilliseconds = (ProcessInfo.processInfo.systemUptime - scheduleStarted) * 1_000
            while scheduleMonitor.snapshot.unacknowledgedFailureCount == 0 && ProcessInfo.processInfo.systemUptime - scheduleStarted < 0.5 {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            let historicalDetectionMilliseconds = (ProcessInfo.processInfo.systemUptime - scheduleStarted) * 1_000
            try await Task.sleep(nanoseconds: 500_000_000)
            expect(activeDetectionMilliseconds < 100, "global active deployment is detected promptly from the independent active schedule")
            expect(historicalDetectionMilliseconds < 250, "short-lived failed deployment is recovered by historical reconciliation after discovery")
            expect(scheduleTransport.requests.filter { $0.url?.path == "/api/v1/deployments" }.count >= 4, "active deployment polling continues more frequently than history reconciliation")
            expect(scheduleTransport.requests.filter { $0.url?.path == "/api/v1/resources" }.count >= 3, "application discovery follows its own slower schedule")
            expect(scheduleTransport.requests.filter { $0.url?.path == "/api/v1/deployments/applications/app-1" }.count >= 2, "historical reconciliation follows its own five-minute-equivalent schedule")
            expect(scheduleTransport.maximumConcurrentRequests(forPath: "/api/v1/deployments") == 1, "active polling never overlaps its own cycles")
            expect(scheduleTransport.maximumConcurrentRequests(forPath: "/api/v1/resources") == 1, "application discovery never overlaps its own cycles")
            expect(scheduleTransport.maximumConcurrentRequests(forPath: "/api/v1/deployments/applications/app-1") == 1, "historical reconciliation never overlaps its own cycles")
            expect(scheduleTransport.maximumConcurrentRequests <= CoolifyDeploymentAPIClient.maximumConcurrentRequestsPerConnection, "independent Coolify schedules remain within the shared request concurrency bound")
            scheduleMonitor.setEnabled(false)
            let stoppedAt = scheduleTransport.requests.count
            try await Task.sleep(nanoseconds: 150_000_000)
            expect(scheduleTransport.requests.count == stoppedAt, "all Coolify schedules stop on disconnect without background requests")

            let expiryRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ShortDock-Coolify-Success-Expiry-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: expiryRoot) }
            let expiryCreatedAt = Date()
            var expiryState = CoolifyPersistedConnectionState()
            expiryState.apply([], at: expiryCreatedAt.addingTimeInterval(-60))
            expiryState.apply([
                CoolifyDeploymentObservation(
                    deploymentID: "history-success",
                    applicationUUID: "app-1",
                    lifecycle: .unknown,
                    createdAt: expiryCreatedAt
                )
            ], at: expiryCreatedAt)
            let expiryStore = CoolifyStateStore(rootURL: expiryRoot)
            do {
                try expiryStore.save(expiryState, connectionID: connection.id)
            } catch {
                expect(false, "seed a persisted unknown Coolify outcome for the success-expiry fixture: \(error)")
            }
            let expiryDate = ISO8601DateFormatter().string(from: expiryCreatedAt)
            let expiryTransport = FixtureExternalRequestTransport()
            expiryTransport.set("/api/v1/resources", json: #"[{"uuid":"app-1","name":"API","type":"application"}]"#)
            expiryTransport.set("/api/v1/deployments", json: "[]")
            expiryTransport.set(
                "/api/v1/deployments/applications/app-1",
                json: #"{"count":1,"deployments":[{"deployment_uuid":"history-success","application_id":"10","status":"finished","created_at":"\#(expiryDate)"}]}"#
            )
            let expiryMonitor = try CoolifyConnectionMonitor(
                configuration: connection,
                stateStore: expiryStore,
                credentialStore: credentials,
                transport: expiryTransport,
                activePollingInterval: 5,
                discoveryInterval: 5,
                historyInterval: 5,
                historyRequestSpacing: 0,
                successFeedbackDurationSeconds: 1
            )
            var historySuccessDisplayedAt: TimeInterval?
            var historySuccessExpired = false
            expiryMonitor.onStateChange = { snapshot, _ in
                let visualState = snapshot.visualState()
                if visualState == .success && historySuccessDisplayedAt == nil {
                    historySuccessDisplayedAt = ProcessInfo.processInfo.systemUptime
                } else if historySuccessDisplayedAt != nil && visualState == .idle {
                    historySuccessExpired = true
                }
            }
            let expiryStarted = ProcessInfo.processInfo.systemUptime
            expiryMonitor.setEnabled(true)
            while !historySuccessExpired && ProcessInfo.processInfo.systemUptime - expiryStarted < 3 {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            expiryMonitor.setEnabled(false)
            expect(historySuccessDisplayedAt != nil, "historical reconciliation displays a verified success event")
            expect(historySuccessExpired, "historical reconciliation schedules success expiry without waiting for another Coolify poll")

            let failureExpiryRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ShortDock-Coolify-Failure-Expiry-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: failureExpiryRoot) }
            let failureCreatedAt = Date()
            var failureExpiryState = CoolifyPersistedConnectionState()
            failureExpiryState.apply([
                CoolifyDeploymentObservation(
                    deploymentID: "verified-failure",
                    applicationUUID: "app-1",
                    lifecycle: .running,
                    createdAt: failureCreatedAt.addingTimeInterval(-10)
                )
            ], at: failureCreatedAt.addingTimeInterval(-5))
            let failureExpiryStore = CoolifyStateStore(rootURL: failureExpiryRoot)
            try failureExpiryStore.save(failureExpiryState, connectionID: connection.id)
            let failureExpiryTransport = FixtureExternalRequestTransport()
            failureExpiryTransport.set("/api/v1/resources", json: "[]")
            failureExpiryTransport.set("/api/v1/deployments", json: "[]")
            failureExpiryTransport.set(
                "/api/v1/deployments/verified-failure",
                json: #"{"deployment_uuid":"verified-failure","application_id":"10","status":"failed","created_at":"\#(ISO8601DateFormatter().string(from: failureCreatedAt.addingTimeInterval(-10)))"}"#
            )
            let failureExpiryMonitor = try CoolifyConnectionMonitor(
                configuration: connection,
                stateStore: failureExpiryStore,
                credentialStore: credentials,
                transport: failureExpiryTransport,
                activePollingInterval: 30,
                discoveryInterval: 30,
                historyInterval: 30,
                historyRequestSpacing: 0
            )
            var failureOverlayDisplayed = false
            var failureOverlayRestored = false
            var activePollCountAtRestore: Int?
            failureExpiryMonitor.onStateChange = { snapshot, _ in
                if snapshot.recentFailureCount > 0 { failureOverlayDisplayed = true }
                if failureOverlayDisplayed,
                   snapshot.recentFailureCount == 0,
                   CoolifyGlobalDeploymentOverlayArbiter.overlaySnapshot(
                       enabled: true,
                       configuredConnectionCount: 1,
                       snapshots: [snapshot]
                   ) == nil {
                    failureOverlayRestored = true
                    activePollCountAtRestore = failureExpiryMonitor.pollCount
                }
            }
            let failureExpiryStarted = ProcessInfo.processInfo.systemUptime
            failureExpiryMonitor.setEnabled(true)
            while !failureOverlayRestored && ProcessInfo.processInfo.systemUptime - failureExpiryStarted < 7 {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            failureExpiryMonitor.setEnabled(false)
            expect(failureOverlayDisplayed, "a newly confirmed failure produces temporary red feedback")
            expect(failureOverlayRestored, "failed feedback restores the underlying display automatically after five seconds")
            expect(activePollCountAtRestore == 1, "failure restoration is driven by its expiry timer without another Coolify poll")
            print(String(format: "Coolify schedule fixture latency: active %.1f ms; historical %.1f ms; peak concurrent GETs %d", activeDetectionMilliseconds, historicalDetectionMilliseconds, scheduleTransport.maximumConcurrentRequests))
            let measuredCPUStart = processCPUTime()
            let renderStart = ProcessInfo.processInfo.systemUptime
            for _ in 0..<100 {
                _ = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: CoolifyRadarSnapshot(
                    activeDeploymentCount: 3,
                    unacknowledgedFailureCount: 0,
                    unknownDeploymentCount: 0,
                    recentSuccessUntil: nil,
                    lastSuccessfulSync: Date(),
                    health: .fresh
                ))
            }
            let renderElapsed = ProcessInfo.processInfo.systemUptime - renderStart
            let renderCPU = (processCPUTime() - measuredCPUStart) * 1_000
            let stableState = CoolifyRadarSnapshot(
                activeDeploymentCount: 3,
                unacknowledgedFailureCount: 0,
                unknownDeploymentCount: 0,
                recentSuccessUntil: nil,
                lastSuccessfulSync: Date(),
                health: .fresh
            )
            var previousFingerprint = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: stableState)
                .flatMap(UniversalLiveTileRenderer.fingerprint)
            var lcdFrameChanges = 1
            for second in 1...10 {
                let next = CoolifyRadarSnapshot(
                    activeDeploymentCount: 3,
                    unacknowledgedFailureCount: 0,
                    unknownDeploymentCount: 0,
                    recentSuccessUntil: nil,
                    lastSuccessfulSync: stableState.lastSuccessfulSync?.addingTimeInterval(TimeInterval(second)),
                    health: .fresh
                )
                let fingerprint = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: next)
                    .flatMap(UniversalLiveTileRenderer.fingerprint)
                if fingerprint != previousFingerprint {
                    lcdFrameChanges += 1
                    previousFingerprint = fingerprint
                }
            }
            expect(lcdFrameChanges == 1, "steady Coolify data avoids redundant LCD writes across ten polls")
            expect(renderElapsed < 5, "100 Coolify 64 × 64 frames render within a bounded fixture interval")
            print(String(format: "Coolify fixtures: independent active/discovery/history schedules · %.2f ms active fixture wall time · 100-frame render %.3f ms each / %.2f ms CPU · %d LCD frames / 10 unchanged polls · peak RSS %.1f MB", monitor.summary.lastPollMilliseconds ?? 0, renderElapsed * 10, renderCPU, lcdFrameChanges, peakResidentSetMegabytes()))

            monitor.setEnabled(false)
            expect(transport.maximumConcurrentRequests <= CoolifyDeploymentAPIClient.maximumConcurrentRequestsPerConnection, "reconnect and recovery remain within the shared request concurrency bound")
            expect(transport.maximumConcurrentRequests(forPath: "/api/v1/deployments") == 1, "active deployment cycles never overlap after reconnect")
        } catch {
            expect(false, "Coolify polling lifecycle fixture runs: \(error)")
        }
    }

    @MainActor
    private static func testCoolifyArtworkStates() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let idle = CoolifyRadarSnapshot(activeDeploymentCount: 0, unacknowledgedFailureCount: 0, unknownDeploymentCount: 0, recentSuccessUntil: nil, lastSuccessfulSync: now, health: .fresh)
        let active = CoolifyRadarSnapshot(activeDeploymentCount: 2, unacknowledgedFailureCount: 0, unknownDeploymentCount: 0, recentSuccessUntil: nil, lastSuccessfulSync: now, health: .fresh)
        let success = CoolifyRadarSnapshot(activeDeploymentCount: 0, unacknowledgedFailureCount: 0, unknownDeploymentCount: 0, recentSuccessUntil: now.addingTimeInterval(5), lastSuccessfulSync: now, health: .fresh)
        let failed = CoolifyRadarSnapshot(activeDeploymentCount: 0, unacknowledgedFailureCount: 3, unknownDeploymentCount: 0, recentSuccessUntil: nil, lastSuccessfulSync: now, health: .fresh)
        let unavailable = CoolifyRadarSnapshot(activeDeploymentCount: 0, unacknowledgedFailureCount: 0, unknownDeploymentCount: 0, recentSuccessUntil: nil, lastSuccessfulSync: nil, health: .unavailable)
        let stale = CoolifyRadarSnapshot(activeDeploymentCount: 0, unacknowledgedFailureCount: 0, unknownDeploymentCount: 0, recentSuccessUntil: nil, lastSuccessfulSync: now, health: .stale)
        let unknown = CoolifyRadarSnapshot(activeDeploymentCount: 0, unacknowledgedFailureCount: 0, unknownDeploymentCount: 1, recentSuccessUntil: nil, lastSuccessfulSync: now, health: .fresh)

        expect(CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: idle, now: now) == nil, "confirmed idle returns to the configured Coolify artwork")
        guard let activeBitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: active, now: now),
              let successBitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: success, now: now),
              let failureBitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: failed, now: now),
              let unavailableBitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: unavailable, now: now),
              let staleBitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: stale, now: now),
              let unknownBitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: unknown, now: now),
              let offlineActiveBitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: CoolifyRadarSnapshot(
                activeDeploymentCount: 2,
                unacknowledgedFailureCount: 0,
                unknownDeploymentCount: 0,
                recentSuccessUntil: nil,
                lastSuccessfulSync: now.addingTimeInterval(-30),
                health: .unavailable
              ), now: now) else {
            expect(false, "all non-idle Coolify states render at native resolution")
            return
        }
        let frames = [activeBitmap, successBitmap, failureBitmap, unavailableBitmap, staleBitmap, unknownBitmap]
        expect(frames.allSatisfy { $0.pixelsWide == 64 && $0.pixelsHigh == 64 }, "deploying, success, failure, unavailable, stale, and unknown art are 64 × 64")
        expect(containsBluePixel(activeBitmap, yRange: 15..<52), "deploying state uses large blue count typography")
        expect(containsGreenPixel(successBitmap, yRange: 15..<52), "success state contains a green checkmark")
        expect(containsRedPixel(failureBitmap, yRange: 15..<52), "failed state uses a large red count")
        expect(containsForegroundPixel(unavailableBitmap, yRange: 8..<55), "unavailable state has a restrained visible indicator")
        expect(containsChromaticPixel(staleBitmap, yRange: 8..<55), "stale state uses a distinct amber indicator")
        expect(containsForegroundPixel(unknownBitmap, yRange: 8..<55), "unknown deployment state has a visible indicator")
        for bitmap in frames {
            let background = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB)
            expect((background?.redComponent ?? 1) < 0.02 && (background?.greenComponent ?? 1) < 0.02 && (background?.blueComponent ?? 1) < 0.02, "Coolify LCD state uses a pure black background")
        }
        expect(CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: failed, now: now).flatMap(UniversalLiveTileRenderer.fingerprint) == CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: failed, now: now).flatMap(UniversalLiveTileRenderer.fingerprint), "unchanged Coolify state produces an identical LCD fingerprint")

        let artworkDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/verification/coolify-artwork", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
            let artwork: [(String, NSBitmapImageRep)] = [
                ("deploying-2.png", activeBitmap),
                ("success.png", successBitmap),
                ("failed-3.png", failureBitmap),
                ("unavailable.png", unavailableBitmap),
                ("stale.png", staleBitmap),
                ("unknown.png", unknownBitmap),
                ("deploying-offline.png", offlineActiveBitmap),
            ]
            for (name, bitmap) in artwork {
                guard bitmap.pixelsWide == 64, bitmap.pixelsHigh == 64,
                      let data = bitmap.representation(using: .png, properties: [:]) else {
                    expect(false, "Coolify \(name) fixture exports as a native 64 × 64 PNG")
                    continue
                }
                try data.write(to: artworkDirectory.appendingPathComponent(name), options: .atomic)
            }
        } catch {
            expect(false, "Coolify state artwork fixtures are saved for visual review: \(error)")
        }
    }

    private static func testRotaryPresetsAndCustomization() {
        let legacy = Data(#"{"name":"Legacy","brightness":40,"controls":{"knob1CCW":{"id":"knob1CCW","action":"shortcut","shortcut":"⌘←"},"knob1CW":{"id":"knob1CW","action":"shellCommand","shellCommand":"echo keep"}}}"#.utf8)
        do {
            var profile = try JSONDecoder().decode(PadProfile.self, from: legacy)
            expect(profile.rotaryPreset(forKnob: 1) == .custom, "legacy rotary preset metadata defaults to Custom")
            expect(profile.control("knob1CCW").shortcut == "⌘←", "preset migration preserves existing rotary shortcuts")
            expect(profile.control("knob1CW").shellCommand == "echo keep", "preset migration preserves existing rotary shell commands")

            profile.applyRotaryPreset(.spotify, toKnob: 1)
            expect(profile.rotaryPreset(forKnob: 1) == .spotify, "Spotify preset selection persists on its knob")
            expect(profile.control("knob1CCW").action == .systemMediaKey && profile.control("knob1CCW").systemMediaKey == .previousTrack, "Spotify CCW maps to previous track")
            expect(profile.control("knob1Press").action == .systemMediaKey && profile.control("knob1Press").systemMediaKey == .playPause, "Spotify press maps to play and pause")
            expect(profile.control("knob1CW").action == .systemMediaKey && profile.control("knob1CW").systemMediaKey == .nextTrack, "Spotify CW maps to next track")
            expect(profile.control("knob1CW", pageID: "page1") == profile.control("knob1CW", pageID: "page3"), "rotary presets remain global across physical pages")

            profile.applyRotaryPreset(.systemVolume, toKnob: 2)
            expect(profile.control("knob2CCW").systemMediaKey == .volumeDown, "System Volume CCW maps to Core Audio volume down")
            expect(profile.control("knob2Press").systemMediaKey == .toggleMute, "System Volume press maps to native mute toggle")
            expect(profile.control("knob2CW").systemMediaKey == .volumeUp, "System Volume CW maps to Core Audio volume up")

            profile.applyRotaryPreset(.workspaceNavigation, toKnob: 3)
            expect(profile.control("knob3CCW").action == .shellCommand && profile.control("knob3CCW").shellCommand == PadProfile.workspaceNavigationShellCommand(for: "CCW"), "Workspace Navigation CCW uses the validated previous Space command")
            expect(profile.control("knob3Press").action == .shellCommand && profile.control("knob3Press").shellCommand == PadProfile.workspaceNavigationShellCommand(for: "Press"), "Workspace Navigation press uses the validated Mission Control command")
            expect(profile.control("knob3CW").action == .shellCommand && profile.control("knob3CW").shellCommand == PadProfile.workspaceNavigationShellCommand(for: "CW"), "Workspace Navigation CW uses the validated next Space command")

            let encoded = try JSONEncoder().encode(profile)
            var roundTrip = try JSONDecoder().decode(PadProfile.self, from: encoded)
            expect(roundTrip == profile, "all rotary preset mappings persist in a profile round trip")
            expect(roundTrip.control("knob1CCW").systemMediaKey == .previousTrack, "new media key mappings persist")

            var customized = roundTrip.control("knob2CW")
            customized.action = .shortcut
            customized.shortcut = "⌘+"
            roundTrip.setControl(customized)
            expect(roundTrip.rotaryPreset(forKnob: 2) == .custom, "editing an individual knob action switches its selector to Custom")
            expect(roundTrip.control("knob2CCW").systemMediaKey == .volumeDown, "individual customization leaves other knob directions intact")

            let beforeCustomSelection = roundTrip.control("knob2CCW")
            roundTrip.applyRotaryPreset(.custom, toKnob: 2)
            expect(roundTrip.control("knob2CCW") == beforeCustomSelection, "selecting Custom retains the current action mappings")

            var recommended = PadProfile.starter()
            recommended.applyRecommendedRotarySetup()
            expect(recommended.rotaryPreset(forKnob: 1) == .spotify, "recommended setup assigns Spotify to Knob 1")
            expect(recommended.rotaryPreset(forKnob: 2) == .systemVolume, "recommended setup assigns System Volume to Knob 2")
            expect(recommended.rotaryPreset(forKnob: 3) == .workspaceNavigation, "recommended setup assigns Workspace Navigation to Knob 3")
        } catch {
            expect(false, "rotary presets migrate and persist: \(error)")
        }
    }

    private static func testSystemVolumeControlMath() {
        expect(SystemMediaKeyAction.volumeUp.isVolumeAction, "volume actions are identified for LCD feedback")
        expect(SystemMediaKeyAction.toggleMute.isVolumeAction, "mute actions use the same LCD feedback path")
        expect(!SystemMediaKeyAction.playPause.isVolumeAction, "Spotify playback does not show volume feedback")
        expect(abs(SystemVolumeController.adjustedScalar(0.50, byDetents: 1) - 0.52) < 0.0001, "one clockwise detent adjusts two percent of full scale")
        expect(abs(SystemVolumeController.adjustedScalar(0.50, byDetents: -1) - 0.48) < 0.0001, "one counterclockwise detent adjusts two percent of full scale")
        expect(SystemVolumeController.adjustedScalar(0.99, byDetents: 1) == 1, "volume adjustment clamps at the output maximum")
        expect(SystemVolumeController.adjustedScalar(0.01, byDetents: -1) == 0, "volume adjustment clamps at silence")

        var scalar: Float32 = 0.5
        let started = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<10_000 { scalar = SystemVolumeController.adjustedScalar(scalar, byDetents: -1) }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        print(String(format: "Core Audio rotary math: 10,000 ordered detents in %.3f ms", elapsed))
        expect(scalar == 0, "continuous volume detents remain ordered and bounded")
    }

    private static func testWorkspaceNavigationCommandMappings() {
        let actions: [(String, String, String)] = [
            ("CCW", "osascript -e 'tell application \"System Events\" to key code 123 using control down'", "tell application \"System Events\" to key code 123 using control down"),
            ("Press", "osascript -e 'tell application \"System Events\" to key code 126 using control down'", "tell application \"System Events\" to key code 126 using control down"),
            ("CW", "osascript -e 'tell application \"System Events\" to key code 124 using control down'", "tell application \"System Events\" to key code 124 using control down"),
        ]
        for (direction, expectedCommand, expectedSource) in actions {
            let command = PadProfile.workspaceNavigationShellCommand(for: direction)
            expect(command == expectedCommand, "Workspace Navigation \(direction) stores the validated osascript command")
            expect(command.flatMap { PadProfile.workspaceNavigationAppleScriptSource(from: $0) } == expectedSource, "Workspace Navigation \(direction) routes the exact built-in command to System Events")
        }
        expect(PadProfile.workspaceNavigationShellCommand(for: "unknown") == nil, "unknown workspace directions do not produce commands")

        if let generic = ShortcutParser.parse("⌘K") {
            expect(generic.keyCode == 40 && generic.flags == .maskCommand, "generic keyboard shortcut parsing remains available")
        } else {
            expect(false, "generic keyboard shortcuts still parse")
        }
    }

    private static func testWorkspaceNavigationMigration() {
        let legacy = Data(#"{"name":"Legacy","brightness":40,"controls":{"knob1CCW":{"id":"knob1CCW","action":"shortcut","shortcut":"⌘←"},"knob2CW":{"id":"knob2CW","action":"shellCommand","shellCommand":"echo preserve"},"knob3CCW":{"id":"knob3CCW","action":"shortcut","shortcut":"⌃←"},"knob3Press":{"id":"knob3Press","action":"shortcut","shortcut":"⌃↑"},"knob3CW":{"id":"knob3CW","action":"shortcut","shortcut":"⌃→"}},"rotaryPresets":{"knob1":"custom","knob2":"custom","knob3":"workspaceNavigation"}}"#.utf8)
        do {
            var profile = try JSONDecoder().decode(PadProfile.self, from: legacy)
            expect(profile.migrateWorkspaceNavigationPresetMappings(), "legacy Workspace Navigation shortcuts migrate")
            expect(profile.rotaryPreset(forKnob: 3) == .workspaceNavigation, "migrated preset remains Workspace Navigation")
            expect(profile.rotaryPreset(forKnob: 1) == .custom, "unrelated custom rotary preset remains unchanged")
            expect(profile.control("knob1CCW").shortcut == "⌘←", "unrelated custom shortcut remains unchanged")
            expect(profile.control("knob2CW").shellCommand == "echo preserve", "unrelated custom shell action remains unchanged")
            for (direction, expectedSource) in [
                ("CCW", "tell application \"System Events\" to key code 123 using control down"),
                ("Press", "tell application \"System Events\" to key code 126 using control down"),
                ("CW", "tell application \"System Events\" to key code 124 using control down"),
            ] {
                let control = profile.control("knob3\(direction)")
                expect(control.action == .shellCommand, "migrated Workspace Navigation \(direction) uses shell command execution")
                expect(PadProfile.workspaceNavigationAppleScriptSource(from: control.shellCommand) == expectedSource, "migrated Workspace Navigation \(direction) stores the validated command")
            }
            expect(!profile.migrateWorkspaceNavigationPresetMappings(), "Workspace Navigation migration is idempotent")

            var partial = PadProfile.starter()
            partial.setRotaryPreset(.workspaceNavigation, forKnob: 3)
            partial.setControl(ControlProfile(id: "knob3CCW", action: .shortcut, shortcut: "⌃←"))
            partial.setControl(ControlProfile(id: "knob3Press", action: .shortcut, shortcut: "⌃↑"))
            partial.setControl(ControlProfile(id: "knob3CW", action: .shellCommand, shellCommand: "echo keep custom CW"))
            partial.setRotaryPreset(.workspaceNavigation, forKnob: 3)
            expect(partial.migrateWorkspaceNavigationPresetMappings(), "matching directions migrate from a partly customized preset")
            expect(partial.control("knob3CW").shellCommand == "echo keep custom CW", "custom Workspace Navigation direction is not overwritten")
            expect(partial.rotaryPreset(forKnob: 3) == .custom, "partly customized migrated preset is labelled Custom")
        } catch {
            expect(false, "Workspace Navigation preset migration: \(error)")
        }
    }

    @MainActor
    private static func testSpotifyPlaybackScripts() {
        let commands: [(SystemMediaKeyAction, String)] = [
            (.previousTrack, "tell application \"Spotify\" to previous track"),
            (.playPause, "tell application \"Spotify\" to playpause"),
            (.nextTrack, "tell application \"Spotify\" to next track"),
        ]
        let spotifyInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") != nil
        var compiledScripts = 0
        for (action, expectedSource) in commands {
            let source = MacroRunner.spotifyScriptSource(for: action)
            expect(source == expectedSource, "Spotify \(action.title) uses its supported AppleScript command")
            if spotifyInstalled,
               let source,
               let script = NSAppleScript(source: source) {
                var errorInfo: NSDictionary?
                let compiled = script.compileAndReturnError(&errorInfo)
                expect(compiled, "Spotify \(action.title) AppleScript compiles without sending an event")
                if compiled { compiledScripts += 1 }
            }
        }
        print(spotifyInstalled
              ? "Spotify AppleScript syntax checks: \(compiledScripts)/3 compiled without playback events"
              : "Spotify AppleScript syntax compilation skipped; Spotify is not installed")
        expect(MacroRunner.spotifyScriptSource(for: .volumeUp) == nil, "volume actions never construct AppleScript or native media events")
        expect(LiveTileSourceKey.spotifyNowPlaying.interval == 2.5, "Spotify Now Playing polls every 2.5 seconds")
        if spotifyInstalled {
            let metadataScript = NSAppleScript(source: SpotifyNowPlayingProvider.metadataAppleScriptSource)
            var metadataCompileError: NSDictionary?
            expect(metadataScript?.compileAndReturnError(&metadataCompileError) == true, "Spotify playback metadata AppleScript compiles without sending an event")
        } else {
            print("Spotify metadata AppleScript dictionary compilation skipped; Spotify is not installed")
        }
        for property in ["player state", "current track", "id of currentTrack", "name of currentTrack", "artist of currentTrack", "album of currentTrack", "artwork url of currentTrack"] {
            expect(SpotifyNowPlayingProvider.metadataAppleScriptSource.contains(property), "Spotify metadata query includes \(property)")
        }
        expect(SpotifyNowPlayingDataSource().executionKey == "spotify-now-playing", "Spotify tiles share one serialized provider execution key")
        expect(DisplayKind.allCases.contains(.spotifyNowPlaying), "Spotify Now Playing appears in the unified Display selector")
        let independentConfiguration = ControlProfile(
            id: "key1",
            action: .systemMediaKey,
            systemMediaKey: .nextTrack,
            display: .spotifyNowPlaying
        )
        let decodedConfiguration = try? JSONDecoder().decode(ControlProfile.self, from: JSONEncoder().encode(independentConfiguration))
        expect(decodedConfiguration?.action == .systemMediaKey && decodedConfiguration?.systemMediaKey == .nextTrack && decodedConfiguration?.display == .spotifyNowPlaying, "Spotify display and playback action save independently")
    }

    @MainActor
    private static func testAnalogClockSelectionAndMinuteSchedule() {
        expect(DisplayKind.allCases.contains(.analogClock), "Analog Clock appears in the unified Display selector")
        expect(DisplayKind.analogClock.title == "Analog Clock", "Analog Clock selector label is concise")
        expect(LiveTileSourceKey.analogClock.dataSource == nil, "Analog Clock uses no polling provider")
        expect(LiveTileSourceKey.analogClock.interval == 60, "Analog Clock has at most one minute frame cadence")

        let configured = ControlProfile(
            id: "key1",
            action: .shellCommand,
            shellCommand: "printf independent",
            display: .analogClock
        )
        let decoded = try? JSONDecoder().decode(ControlProfile.self, from: JSONEncoder().encode(configured))
        expect(
            decoded?.action == .shellCommand
                && decoded?.shellCommand == "printf independent"
                && decoded?.display == .analogClock,
            "Analog Clock and its control action persist independently"
        )

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let sample = Date(timeIntervalSince1970: 1_704_067_297.25)
        expect(
            abs(AnalogClockMinuteTicker.intervalUntilNextMinuteBoundary(after: sample, calendar: utc) - 22.75) < 0.001,
            "Analog Clock schedules from the current second to the next minute boundary"
        )
        let exactBoundary = Date(timeIntervalSince1970: 1_704_067_320)
        expect(
            abs(AnalogClockMinuteTicker.intervalUntilNextMinuteBoundary(after: exactBoundary, calendar: utc) - 60) < 0.001,
            "Analog Clock schedules the next frame one minute after an exact boundary"
        )

        let ticker = AnalogClockMinuteTicker()
        var refreshCount = 0
        ticker.onMinute = { refreshCount += 1 }
        ticker.setEnabled(true)
        expect(refreshCount == 1, "enabling a visible Analog Clock refreshes immediately")
        ticker.refreshImmediately()
        expect(refreshCount == 2, "clock and timezone changes can refresh an enabled Analog Clock immediately")
        ticker.setEnabled(false)
        ticker.refreshImmediately()
        expect(refreshCount == 2 && !ticker.isEnabled, "inactive Analog Clock stops and ignores refresh requests")
    }

    private static func testAnalogClockArtworkAndJPEGFixtures() {
        let samples: [(String, Int, Int)] = [
            ("12-00", 12, 0),
            ("03-15", 3, 15),
            ("06-30", 6, 30),
            ("09-45", 9, 45),
            ("10-10", 10, 10),
            ("11-59", 11, 59),
        ]
        let outputDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHORTDOCK_ANALOG_CLOCK_OUTPUT"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("ShortDock-Analog-Clock-Review", isDirectory: true).path,
            isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        } catch {
            expect(false, "create the Analog Clock native artwork review folder: \(error)")
            return
        }

        for (name, hour, minute) in samples {
            guard let bitmap = AnalogClockArtworkRenderer.makeBitmap(hour: hour, minute: minute) else {
                expect(false, "render Analog Clock at \(name.replacingOccurrences(of: "-", with: ":"))")
                continue
            }
            expect(bitmap.pixelsWide == 64 && bitmap.pixelsHigh == 64, "Analog Clock \(name) uses native 64 × 64 LCD pixels")
            expectBlackPixel(bitmap, x: 0, y: 0, named: "Analog Clock \(name) background")
            expectBlackPixel(bitmap, x: 63, y: 63, named: "Analog Clock \(name) opposite corner")
            expectBrightNeutralPixelAt(bitmap, x: 32, y: 32, named: "Analog Clock \(name) center pivot")
            expectClockMarkers(bitmap, named: name)
            expectClockEdgePadding(bitmap, named: name)
            expectNoChromaticClockPixels(bitmap, named: name)

            if name == "03-15" {
                expectBrightNeutralPixelAt(bitmap, x: 47, y: 31, named: "03:15 minute hand extends beyond the hour hand", minimumBrightness: 0.6)
                expectBrightNeutralPixelAt(bitmap, x: 43, y: 33, named: "03:15 hour hand follows the minute proportion", minimumBrightness: 0.6)
            } else if name == "06-30" {
                expectBrightNeutralPixelAt(bitmap, x: 32, y: 46, named: "06:30 minute hand points down", minimumBrightness: 0.6)
                expectBrightNeutralPixelAt(bitmap, x: 30, y: 39, named: "06:30 hour hand follows the minute proportion", minimumBrightness: 0.6)
            }

            guard let png = bitmap.representation(using: .png, properties: [:]),
                  let jpeg = LCDArtworkPipeline.makeDeviceJPEG(from: bitmap),
                  let decodedJPEG = NSBitmapImageRep(data: jpeg) else {
                expect(false, "encode Analog Clock \(name) through the canonical JPEG pipeline")
                continue
            }
            expect(decodedJPEG.pixelsWide == 64 && decodedJPEG.pixelsHigh == 64, "Analog Clock \(name) device JPEG remains 64 × 64")
            expectClockMarkers(decodedJPEG, named: "\(name) device JPEG", channelTolerance: 0.08)
            do {
                try png.write(to: outputDirectory.appendingPathComponent("analog-clock-\(name).png"), options: .atomic)
                try jpeg.write(to: outputDirectory.appendingPathComponent("analog-clock-\(name)-device.jpg"), options: .atomic)
            } catch {
                expect(false, "write Analog Clock \(name) review fixtures: \(error)")
            }
            expectN3DeviceOrientation(bitmap, named: "Analog Clock \(name)")
        }

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        var jakarta = utc
        jakarta.timeZone = TimeZone(identifier: "Asia/Jakarta")!
        let referenceDate = Date(timeIntervalSince1970: 1_704_067_200)
        let utcArtwork = AnalogClockArtworkRenderer.makeBitmap(at: referenceDate, calendar: utc)
        let localArtwork = AnalogClockArtworkRenderer.makeBitmap(at: referenceDate, calendar: jakarta)
        expect(
            utcArtwork.flatMap(UniversalLiveTileRenderer.fingerprint) != localArtwork.flatMap(UniversalLiveTileRenderer.fingerprint),
            "Analog Clock artwork follows the selected local timezone"
        )
        print("Analog Clock visual fixtures: six canonical 64 × 64 PNGs and device JPEGs saved to \(outputDirectory.path)")
    }

    @MainActor
    private static func testCalendarDialSelectionAndMidnightSchedule() {
        expect(DisplayKind.allCases.contains(.calendarDial), "Calendar Dial appears in the unified Display selector")
        expect(DisplayKind.calendarDial.title == "Calendar Dial", "Calendar Dial selector label is concise")
        expect(LiveTileSourceKey.calendarDial.dataSource == nil, "Calendar Dial uses no polling provider")

        let configured = ControlProfile(
            id: "key6",
            action: .shellCommand,
            shellCommand: "printf independent",
            display: .calendarDial
        )
        let decoded = try? JSONDecoder().decode(ControlProfile.self, from: JSONEncoder().encode(configured))
        expect(
            decoded?.action == .shellCommand
                && decoded?.shellCommand == "printf independent"
                && decoded?.display == .calendarDial,
            "Calendar Dial and its control action persist independently"
        )

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = utc.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12))!
        let parts = CalendarDialArtworkRenderer.dateParts(for: date, calendar: utc, locale: Locale(identifier: "en_US_POSIX"))
        expect(parts.dayNumber == "25", "Calendar Dial uses the date in its supplied local calendar")
        expect(parts.mondayFirstWeekdayIndex == 4, "Calendar Dial weekday markers are ordered Monday through Sunday")
        expect(parts.caption == "fri · dec", "Calendar Dial caption uses a lowercase short weekday and month")
        expect(abs(CalendarDialMidnightTicker.intervalUntilNextMidnight(after: date, calendar: utc) - 43_200) < 0.001,
               "Calendar Dial schedules at the next local midnight")

        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let springForwardStart = losAngeles.date(from: DateComponents(year: 2025, month: 3, day: 9, hour: 0))!
        expect(abs(CalendarDialMidnightTicker.intervalUntilNextMidnight(after: springForwardStart, calendar: losAngeles) - 23 * 3_600) < 0.001,
               "Calendar Dial midnight scheduling follows the local DST day length")

        let ticker = CalendarDialMidnightTicker()
        var refreshCount = 0
        ticker.onDateChanged = { refreshCount += 1 }
        ticker.setEnabled(true)
        expect(refreshCount == 1, "enabling a visible Calendar Dial refreshes immediately")
        ticker.refreshImmediately()
        expect(refreshCount == 2, "date, timezone, activation, and wake changes can refresh an enabled Calendar Dial")
        ticker.setEnabled(false)
        ticker.refreshImmediately()
        expect(refreshCount == 2 && !ticker.isEnabled, "inactive Calendar Dial stops and ignores refresh requests")
    }

    private static func testCalendarDialArtworkAndJPEGFixtures() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let sampleDate = utc.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12))!
        let outputDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHORTDOCK_CALENDAR_DIAL_OUTPUT"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("ShortDock-Calendar-Dial-Review", isDirectory: true).path,
            isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        } catch {
            expect(false, "create the Calendar Dial native artwork review folder: \(error)")
            return
        }

        guard let bitmap = CalendarDialArtworkRenderer.makeBitmap(
            at: sampleDate,
            calendar: utc,
            locale: Locale(identifier: "en_US_POSIX")
        ) else {
            expect(false, "render Calendar Dial at native resolution")
            return
        }
        expect(bitmap.pixelsWide == 64 && bitmap.pixelsHigh == 64, "Calendar Dial uses native 64 × 64 LCD pixels")
        expectBlackPixel(bitmap, x: 0, y: 0, named: "Calendar Dial background")
        expectBlackPixel(bitmap, x: 63, y: 63, named: "Calendar Dial opposite corner")

        let weekdayCenters = [6, 15, 23, 32, 41, 49, 58]
        for (index, x) in weekdayCenters.enumerated() {
            var brightest = 0.0
            var closestGrayDistance = Double.greatestFiniteMagnitude
            for offsetX in -1...1 {
                for offsetY in -1...1 {
                    guard let color = bitmap.colorAt(x: x + offsetX, y: 8 + offsetY)?.usingColorSpace(.deviceRGB) else { continue }
                    brightest = max(brightest, min(color.redComponent, min(color.greenComponent, color.blueComponent)))
                    if abs(color.redComponent - color.greenComponent) < 0.04,
                       abs(color.greenComponent - color.blueComponent) < 0.04 {
                        closestGrayDistance = min(closestGrayDistance, abs(color.redComponent - 68.0 / 255.0))
                    }
                }
            }
            if index == 4 {
                expect(brightest > 0.94,
                       "Friday marker is white")
            } else {
                expect(closestGrayDistance < 0.04,
                       "weekday marker \(index + 1) uses #444444")
            }
        }

        var dateInk = 0
        var captionInk = 0
        for y in 18..<45 {
            for x in 9..<55 {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.redComponent > 0.76 { dateInk += 1 }
            }
        }
        for y in 49..<60 {
            for x in 8..<56 {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.redComponent > 0.76 { captionInk += 1 }
            }
        }
        expect(dateInk > 35, "Calendar Dial date number is large and centered")
        expect(captionInk > 12, "Calendar Dial weekday and month caption is visible beneath the date")

        guard let png = bitmap.representation(using: .png, properties: [:]),
              let jpeg = LCDArtworkPipeline.makeDeviceJPEG(from: bitmap),
              let decodedJPEG = NSBitmapImageRep(data: jpeg) else {
            expect(false, "encode Calendar Dial through the canonical LCD JPEG pipeline")
            return
        }
        expect(decodedJPEG.pixelsWide == 64 && decodedJPEG.pixelsHigh == 64, "Calendar Dial device JPEG remains 64 × 64")
        expectN3DeviceOrientation(bitmap, named: "Calendar Dial")
        do {
            try png.write(to: outputDirectory.appendingPathComponent("calendar-dial-fri-dec-25.png"), options: .atomic)
            try jpeg.write(to: outputDirectory.appendingPathComponent("calendar-dial-fri-dec-25-device.jpg"), options: .atomic)
        } catch {
            expect(false, "write Calendar Dial native review fixtures: \(error)")
        }

        let nextDay = utc.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 12))!
        let nextDateBitmap = CalendarDialArtworkRenderer.makeBitmap(at: nextDay, calendar: utc, locale: Locale(identifier: "en_US_POSIX"))
        if let nextDateBitmap,
           let originalFingerprint = UniversalLiveTileRenderer.fingerprint(of: bitmap),
           let nextFingerprint = UniversalLiveTileRenderer.fingerprint(of: nextDateBitmap) {
            expect(nextFingerprint != originalFingerprint, "Calendar Dial renders the new local date after a midnight rollover")
        } else {
            expect(false, "Calendar Dial renders the new local date after a midnight rollover")
        }
    }

    private static func testGlobalCoolifyDeploymentOverlayConfigurationAndArbitration() {
        let defaults = GlobalCoolifyDeploymentOverlayConfiguration.defaults
        expect(defaults.isEnabled, "global Coolify deployment overlay is enabled by default")
        expect(defaults.targetKey == 6, "global Coolify deployment overlay defaults to Key 6")
        expect(defaults.successDurationSeconds == 5, "global Coolify success feedback defaults to five seconds")
        let clamped = GlobalCoolifyDeploymentOverlayConfiguration(targetKey: 8, successDurationSeconds: 0)
        expect(clamped.targetKey == 6 && clamped.successDurationSeconds == 1, "overlay settings stay within valid LCD key and duration ranges")

        let legacyArchive = Data("{\"schemaVersion\":1,\"connections\":[]}".utf8)
        let migratedArchive = try? JSONDecoder().decode(ExternalConnectionArchive.self, from: legacyArchive)
        expect(migratedArchive?.globalDeploymentOverlay == .defaults, "existing Coolify connection settings receive the global overlay defaults")
        let configuredArchive = ExternalConnectionArchive(
            connections: [ExternalConnectionConfiguration(id: "overlay", instanceURL: "https://coolify.example")],
            globalDeploymentOverlay: GlobalCoolifyDeploymentOverlayConfiguration(targetKey: 4, successDurationSeconds: 9)
        )
        let roundTrip = try? JSONDecoder().decode(ExternalConnectionArchive.self, from: JSONEncoder().encode(configuredArchive))
        expect(roundTrip == configuredArchive, "global overlay options persist beside shared Coolify connections")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func snapshot(
            active: Int = 0,
            failed: Int = 0,
            recentFailure: Int = 0,
            unknown: Int = 0,
            successUntil: Date? = nil,
            health: ExternalConnectionHealth = .fresh
        ) -> CoolifyRadarSnapshot {
            CoolifyRadarSnapshot(
                activeDeploymentCount: active,
                unacknowledgedFailureCount: failed,
                recentFailureCount: recentFailure,
                unknownDeploymentCount: unknown,
                recentSuccessUntil: successUntil,
                lastSuccessfulSync: now,
                health: health
            )
        }
        func overlay(
            _ snapshots: [CoolifyRadarSnapshot],
            enabled: Bool = true,
            at date: Date = now
        ) -> CoolifyRadarSnapshot? {
            CoolifyGlobalDeploymentOverlayArbiter.overlaySnapshot(
                enabled: enabled,
                configuredConnectionCount: snapshots.count,
                snapshots: snapshots,
                now: date
            )
        }

        let successUntil = now.addingTimeInterval(5)
        expect(overlay([snapshot(successUntil: successUntil)])?.visualState(now: now) == .success,
               "confirmed success shows the existing green artwork during its feedback window")
        expect(overlay([snapshot(active: 2, successUntil: successUntil)])?.visualState(now: now) == .deploying(2),
               "active deployments take priority over concurrent success feedback")
        expect(overlay([snapshot(active: 2, recentFailure: 1, successUntil: successUntil)])?.visualState(now: now) == .deploying(2),
               "confirmed active deployments take priority over concurrent terminal feedback")
        expect(overlay([snapshot(recentFailure: 1, successUntil: successUntil)])?.visualState(now: now) == .failed(1),
               "a newly verified failure takes priority over concurrent success feedback")
        expect(snapshot(recentFailure: 1).blocksNonessentialOverlays,
               "temporary verified failure feedback takes priority over other LCD overlays")
        expect(overlay([snapshot(failed: 1)]) == nil,
               "historical unacknowledged failures do not create global feedback")
        expect(snapshot(failed: 1).visualState(now: now) == .failed(1),
               "the configured Coolify display can retain its separate failure history")
        expect(overlay([snapshot(unknown: 1, successUntil: successUntil)]) == nil,
               "unknown deployment state cannot occupy the global overlay")
        expect(snapshot(unknown: 1, successUntil: successUntil).visualState(now: now) == .unknown,
               "the dedicated Coolify display never renders an unrelated unknown state as success")
        expect(overlay([snapshot(active: 1, successUntil: successUntil)])?.visualState(now: now) == .deploying(1),
               "active deployment takes priority over a concurrent verified success")
        expect(overlay([snapshot(successUntil: now)]) == nil, "expired success feedback restores the underlying display")
        expect(overlay([snapshot(recentFailure: 1, successUntil: successUntil)])?.visualState(now: now.addingTimeInterval(2)) == .failed(1),
               "success remains recorded while a recent verified failure temporarily suppresses it")
        expect(overlay([snapshot(successUntil: successUntil)], at: now.addingTimeInterval(2))?.visualState(now: now.addingTimeInterval(2)) == .success,
               "a success suppressed by a higher-priority failure reappears if it is still within its lifetime")
        expect(overlay([snapshot(active: 1, successUntil: successUntil)], at: now.addingTimeInterval(2))?.visualState(now: now.addingTimeInterval(2)) == .deploying(1),
               "an active deployment suppresses success while it remains active")
        expect(overlay([snapshot(successUntil: successUntil)], at: now.addingTimeInterval(3))?.visualState(now: now.addingTimeInterval(3)) == .success,
               "success becomes visible when an active deployment ends before success expiry")
        expect(overlay([snapshot(successUntil: successUntil)], at: now.addingTimeInterval(6)) == nil,
               "an expired suppressed success is not replayed after a higher-priority overlay disappears")
        expect(overlay([snapshot(active: 1, successUntil: successUntil)], at: now.addingTimeInterval(6))?.visualState(now: now.addingTimeInterval(6)) == .deploying(1),
               "active state remains visible after a suppressed success expires")
        expect(overlay([snapshot(successUntil: successUntil)], at: now.addingTimeInterval(6)) == nil,
               "removing an active overlay after success expiry restores underlying artwork")
        expect(overlay([snapshot(active: 1, health: .stale)]) == nil, "monitoring outages do not imply deployment completion or override artwork")
        expect(overlay([snapshot(failed: 1, health: .unavailable)]) == nil, "disconnected Coolify does not override the underlying display")
        expect(overlay([snapshot(active: 1)], enabled: false) == nil, "disabling the global overlay restores the underlying display")
        expect(CoolifyGlobalDeploymentOverlayArbiter.overlaySnapshot(
            enabled: true, configuredConnectionCount: 2, snapshots: [snapshot(active: 1)], now: now
        ) == nil, "a missing connection monitor cannot be treated as successful or complete")

        var profile = PadProfile.starter(named: "Global Overlay")
        for page in profile.visiblePages {
            var calendarKey = profile.control("key6", pageID: page.id)
            calendarKey.display = .calendarDial
            calendarKey.action = .shellCommand
            calendarKey.shellCommand = "printf \(page.id)"
            profile.setControl(calendarKey, pageID: page.id)
            let targetSlot = LCDArtworkSlot(profileID: profile.id, pageID: page.id, keyID: "key6")
            let otherSlot = LCDArtworkSlot(profileID: profile.id, pageID: page.id, keyID: "key5")
            expect(profile.control("key6", pageID: page.id).display == .calendarDial
                && profile.control("key6", pageID: page.id).action == .shellCommand,
                   "Calendar Dial remains the independent underlying display on \(page.name)")
            expect(CoolifyGlobalDeploymentOverlayArbiter.targetsKey(
                Int(targetSlot.keyID.dropFirst(3)) ?? 0, enabled: true, targetKey: 6
            ), "global deployment overlay targets Key 6 on \(page.name)")
            expect(!CoolifyGlobalDeploymentOverlayArbiter.targetsKey(
                Int(otherSlot.keyID.dropFirst(3)) ?? 0, enabled: true, targetKey: 6
            ), "global deployment overlay leaves other keys alone on \(page.name)")
            let displayDate = CalendarDialArtworkRenderer.makeBitmap(
                at: now,
                calendar: .current,
                locale: Locale(identifier: "en_US_POSIX")
            )
            let latestUnderlyingDate = CalendarDialArtworkRenderer.makeBitmap(
                at: now.addingTimeInterval(86_400),
                calendar: .current,
                locale: Locale(identifier: "en_US_POSIX")
            )
            expect(overlay([snapshot(successUntil: successUntil)], at: now.addingTimeInterval(6)) == nil,
                   "expired Coolify feedback yields the underlying Calendar Dial on \(page.name)")
            expect(displayDate?.pixelsWide == 64 && latestUnderlyingDate?.pixelsWide == 64
                && latestUnderlyingDate?.pixelsHigh == 64,
                   "Calendar Dial restores a fresh native-resolution date on \(page.name)")
            if let displayDate, let latestUnderlyingDate,
               let displayedFingerprint = UniversalLiveTileRenderer.fingerprint(of: displayDate),
               let restoredFingerprint = UniversalLiveTileRenderer.fingerprint(of: latestUnderlyingDate) {
                expect(displayedFingerprint != restoredFingerprint,
                       "Calendar Dial restoration uses the latest date instead of the earlier frame on \(page.name)")
            } else {
                expect(false, "Calendar Dial restoration uses the latest date instead of the earlier frame on \(page.name)")
            }
        }

        var state = CoolifyPersistedConnectionState()
        let beganAt = now.addingTimeInterval(-10)
        state.apply([
            CoolifyDeploymentObservation(deploymentID: "successful", applicationUUID: nil, lifecycle: .running, createdAt: beganAt)
        ], at: beganAt)
        state.apply([
            CoolifyDeploymentObservation(deploymentID: "successful", applicationUUID: nil, lifecycle: .succeeded, createdAt: beganAt)
        ], at: now, successFeedbackDurationSeconds: 9)
        expect(state.recentSuccessUntil == now.addingTimeInterval(9), "configured success duration reaches the existing Coolify state")
        expect(state.recentSuccessDeploymentID == "successful", "success feedback remains associated with its confirmed deployment")
        let restoredSuccessState = try? JSONDecoder().decode(CoolifyPersistedConnectionState.self, from: JSONEncoder().encode(state))
        expect(restoredSuccessState?.recentSuccessDeploymentID == "successful", "success feedback identity survives persistence")
        state.apply([
            CoolifyDeploymentObservation(deploymentID: "successful", applicationUUID: nil, lifecycle: .succeeded, createdAt: beganAt)
        ], at: now.addingTimeInterval(2), successFeedbackDurationSeconds: 9)
        expect(state.recentSuccessUntil == now.addingTimeInterval(9), "repeated success observations do not extend the feedback lifetime")
        var legacyState = CoolifyPersistedConnectionState()
        legacyState.baselineEstablished = true
        legacyState.recentSuccessUntil = now.addingTimeInterval(5)
        let decodedLegacyState = try? JSONDecoder().decode(CoolifyPersistedConnectionState.self, from: JSONEncoder().encode(legacyState))
        expect(decodedLegacyState?.recentSuccessDeploymentID == nil, "older persisted Coolify state remains readable without a success identity")
        state.apply([
            CoolifyDeploymentObservation(deploymentID: "unknown-next", applicationUUID: nil, lifecycle: .unknown, createdAt: now)
        ], at: now.addingTimeInterval(1))
        expect(state.recentSuccessUntil == now.addingTimeInterval(9), "an unrelated unknown outcome does not erase a verified success event")
        expect(overlay([state.snapshot(health: .fresh, now: now.addingTimeInterval(1))], at: now.addingTimeInterval(1)) == nil,
               "an unrelated unknown outcome suppresses global success without occupying the overlay")
        expect(state.snapshot(health: .fresh, now: now.addingTimeInterval(1)).visualState(now: now.addingTimeInterval(1)) == .unknown,
               "the dedicated Coolify display can still identify an unrelated unknown outcome")
        var unknownOnlyState = CoolifyPersistedConnectionState()
        unknownOnlyState.apply([], at: now)
        unknownOnlyState.apply([
            CoolifyDeploymentObservation(deploymentID: "unknown-only", applicationUUID: nil, lifecycle: .unknown, createdAt: now.addingTimeInterval(1))
        ], at: now.addingTimeInterval(1))
        expect(unknownOnlyState.recentSuccessUntil == nil,
               "an unknown deployment outcome never creates a success feedback event")

        var failureState = CoolifyPersistedConnectionState()
        failureState.apply([], at: now)
        failureState.apply([
            CoolifyDeploymentObservation(deploymentID: "success-with-failure", applicationUUID: nil, lifecycle: .running, createdAt: now.addingTimeInterval(1))
        ], at: now.addingTimeInterval(1))
        failureState.apply([
            CoolifyDeploymentObservation(deploymentID: "success-with-failure", applicationUUID: nil, lifecycle: .succeeded, createdAt: now.addingTimeInterval(1))
        ], at: now.addingTimeInterval(2))
        let successExpiry = now.addingTimeInterval(7)
        failureState.apply([
            CoolifyDeploymentObservation(deploymentID: "unrelated-failure", applicationUUID: nil, lifecycle: .failed, createdAt: now.addingTimeInterval(3))
        ], at: now.addingTimeInterval(3))
        expect(failureState.recentSuccessUntil == successExpiry,
               "an unrelated failed deployment does not invalidate a separately verified success")
        expect(overlay([failureState.snapshot(health: .fresh, now: now.addingTimeInterval(3))])?.visualState(now: now.addingTimeInterval(3)) == .failed(1),
               "a concurrent failure suppresses success without deleting the success event")
        failureState.acknowledgeFailures(at: now.addingTimeInterval(4))
        expect(overlay([failureState.snapshot(health: .fresh, now: now.addingTimeInterval(4))], at: now.addingTimeInterval(4))?.visualState(now: now.addingTimeInterval(4)) == .failed(1),
               "acknowledgment does not dismiss or restart temporary failure feedback")
        expect(overlay([failureState.snapshot(health: .fresh, now: now.addingTimeInterval(7))], at: now.addingTimeInterval(7))?.visualState(now: now.addingTimeInterval(7)) == .failed(1),
               "failure feedback keeps its own five-second window after success expires")
        expect(overlay([failureState.snapshot(health: .fresh, now: now.addingTimeInterval(9))], at: now.addingTimeInterval(9)) == nil,
               "both terminal outcomes expire without requiring acknowledgment")

        var correctedState = CoolifyPersistedConnectionState()
        correctedState.apply([], at: now)
        correctedState.apply([
            CoolifyDeploymentObservation(deploymentID: "corrected", applicationUUID: nil, lifecycle: .running, createdAt: now.addingTimeInterval(1))
        ], at: now.addingTimeInterval(1))
        correctedState.apply([
            CoolifyDeploymentObservation(deploymentID: "corrected", applicationUUID: nil, lifecycle: .succeeded, createdAt: now.addingTimeInterval(1))
        ], at: now.addingTimeInterval(2))
        correctedState.apply([
            CoolifyDeploymentObservation(deploymentID: "corrected", applicationUUID: nil, lifecycle: .failed, createdAt: now.addingTimeInterval(1))
        ], at: now.addingTimeInterval(3))
        expect(correctedState.recentSuccessUntil == nil && correctedState.recentSuccessDeploymentID == nil,
               "explicit correction of the same deployment removes its success feedback")
        expect(correctedState.snapshot(health: .fresh).unacknowledgedFailureCount == 1,
               "corrected success becomes an unresolved failure")
    }

    private static func expectClockMarkers(
        _ bitmap: NSBitmapImageRep,
        named name: String,
        channelTolerance: Double = 0.02
    ) {
        for (x, y, label) in [(32, 8, "12 o'clock"), (55, 31, "3 o'clock"), (32, 54, "6 o'clock"), (9, 31, "9 o'clock")] {
            expectBrightNeutralPixelAt(bitmap, x: x, y: y, named: "Analog Clock \(name) has white \(label) marker")
        }
        for index in [1, 2, 4, 5, 7, 8, 10, 11] {
            let angle = Double(index) * .pi / 6
            let radius = 23.8
            let x = Int((32 + sin(angle) * radius).rounded())
            let y = Int((63 - (32 + cos(angle) * radius)).rounded())
            var brightestNeutralMarkerPixel = 0.0
            for offsetX in -1...1 {
                for offsetY in -1...1 {
                    guard let color = bitmap.colorAt(x: x + offsetX, y: y + offsetY)?.usingColorSpace(.deviceRGB) else { continue }
                    guard color.redComponent < 0.76,
                          abs(color.redComponent - color.greenComponent) < channelTolerance,
                          abs(color.greenComponent - color.blueComponent) < channelTolerance else { continue }
                    brightestNeutralMarkerPixel = max(brightestNeutralMarkerPixel, color.redComponent)
                }
            }
            expect(brightestNeutralMarkerPixel > 0.3, "Analog Clock \(name) retains visible gray hour marker \(index)")
        }
    }

    private static func expectClockEdgePadding(_ bitmap: NSBitmapImageRep, named name: String) {
        var minimumX = bitmap.pixelsWide
        var maximumX = -1
        var minimumY = bitmap.pixelsHigh
        var maximumY = -1
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      max(color.redComponent, max(color.greenComponent, color.blueComponent)) > 0.1 else { continue }
                minimumX = min(minimumX, x)
                maximumX = max(maximumX, x)
                minimumY = min(minimumY, y)
                maximumY = max(maximumY, y)
            }
        }
        expect(minimumX >= 5 && minimumX <= 7, "Analog Clock \(name) keeps balanced left edge padding")
        expect(maximumX >= 56 && maximumX <= 58, "Analog Clock \(name) keeps balanced right edge padding")
        expect(minimumY >= 5 && minimumY <= 7, "Analog Clock \(name) keeps balanced lower edge padding")
        expect(maximumY >= 56 && maximumY <= 58, "Analog Clock \(name) keeps balanced upper edge padding")
    }

    private static func expectNoChromaticClockPixels(_ bitmap: NSBitmapImageRep, named name: String) {
        var containsColor = false
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if abs(color.redComponent - color.greenComponent) > 0.01
                    || abs(color.greenComponent - color.blueComponent) > 0.01 {
                    containsColor = true
                    break
                }
            }
            if containsColor { break }
        }
        expect(!containsColor, "Analog Clock \(name) contains monochrome artwork only")
    }

    private static func expectBlackPixel(_ bitmap: NSBitmapImageRep, x: Int, y: Int, named name: String) {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
            expect(false, "read \(name)")
            return
        }
        expect(max(color.redComponent, max(color.greenComponent, color.blueComponent)) < 0.01, "\(name) is pure black")
    }

    private static func expectBrightNeutralPixelAt(
        _ bitmap: NSBitmapImageRep,
        x: Int,
        y: Int,
        named name: String,
        minimumBrightness: Double = 0.82
    ) {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
            expect(false, "read \(name)")
            return
        }
        expect(
            color.redComponent > minimumBrightness
                && color.greenComponent > minimumBrightness
                && color.blueComponent > minimumBrightness
                && abs(color.redComponent - color.greenComponent) < 0.03
                && abs(color.greenComponent - color.blueComponent) < 0.03,
            "\(name) (sample RGB \(String(format: "%.2f/%.2f/%.2f", color.redComponent, color.greenComponent, color.blueComponent)))"
        )
    }

    @MainActor
    private static func testSpotifyNowPlayingArtwork() {
        guard let source = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 64,
            pixelsHigh: 64,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: source) else {
            expect(false, "create a native album artwork fixture")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.setFillColor(NSColor(calibratedRed: 0.14, green: 0.47, blue: 0.76, alpha: 1).cgColor)
        graphics.cgContext.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        NSGraphicsContext.restoreGraphicsState()
        guard let imageData = source.representation(using: .png, properties: [:]) else {
            expect(false, "encode native album artwork fixture")
            return
        }

        let playing = SpotifyNowPlayingSnapshot(
            state: .playing,
            trackID: "spotify:track:fixture",
            title: "Fixture track",
            artist: "Fixture artist",
            album: "Fixture album",
            artworkURL: "fixture://album/playing",
            artworkData: imageData
        )
        let paused = SpotifyNowPlayingSnapshot(
            state: .paused,
            trackID: playing.trackID,
            title: playing.title,
            artist: playing.artist,
            album: playing.album,
            artworkURL: "fixture://album/paused",
            artworkData: imageData
        )
        guard let playingBitmap = SpotifyNowPlayingArtworkRenderer.render(playing),
              let pausedBitmap = SpotifyNowPlayingArtworkRenderer.render(paused),
              let fallbackBitmap = KeyArtRenderer.makeBitmap(title: "MUSIC", iconURL: nil),
              playingBitmap.pixelsWide == 64,
              playingBitmap.pixelsHigh == 64,
              pausedBitmap.pixelsWide == 64,
              pausedBitmap.pixelsHigh == 64,
              let playingFingerprint = UniversalLiveTileRenderer.fingerprint(of: playingBitmap),
              let pausedFingerprint = UniversalLiveTileRenderer.fingerprint(of: pausedBitmap),
              let fallbackFingerprint = UniversalLiveTileRenderer.fingerprint(of: fallbackBitmap) else {
            expect(false, "render playing, paused, and configured fallback artwork at 64 × 64")
            return
        }
        expect(SpotifyNowPlayingArtworkRenderer.isValidArtworkData(imageData), "bounded Image I/O validation accepts a normal cover image")
        expect(playingFingerprint != pausedFingerprint, "pause indicator changes only the paused artwork frame")
        expect(playingFingerprint != fallbackFingerprint && pausedFingerprint != fallbackFingerprint, "static fallback remains distinct from album artwork")
        expect(SpotifyNowPlayingArtworkRenderer.render(.status(.stopped)) == nil, "stopped playback selects the configured static fallback")
        if let preserved = playingBitmap.colorAt(x: 12, y: 12)?.usingColorSpace(.deviceRGB) {
            expect(abs(preserved.redComponent - 0.14) < 0.08 && abs(preserved.greenComponent - 0.47) < 0.08 && abs(preserved.blueComponent - 0.76) < 0.08, "playing artwork preserves its album color")
        } else {
            expect(false, "read a rendered album artwork pixel")
        }

        if let outputDirectory = ProcessInfo.processInfo.environment["SHORTDOCK_SPOTIFY_ARTWORK_OUTPUT"] {
            let outputURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
                for (name, bitmap) in [("spotify-fixture-playing", playingBitmap), ("spotify-fixture-paused", pausedBitmap), ("spotify-fixture-fallback", fallbackBitmap)] {
                    guard let png = bitmap.representation(using: .png, properties: [:]) else { continue }
                    try png.write(to: outputURL.appendingPathComponent("\(name).png"), options: .atomic)
                }
            } catch {
                expect(false, "write Spotify LCD review artwork: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private static func testSpotifyLiveProviderAndOutputFrames() {
        guard NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.spotify.client" }) else {
            print("Spotify live provider validation skipped; Spotify is not running and was not launched")
            return
        }
        let provider = SpotifyNowPlayingProvider()
        let startedAt = ProcessInfo.processInfo.systemUptime
        let cpuStartedAt = processCPUTime()
        var latest = SpotifyNowPlayingSnapshot.status(.unavailable)
        for pollIndex in 0..<3 {
            latest = provider.poll(cancellation: LiveTileCancellationToken())
            if pollIndex < 2 { Thread.sleep(forTimeInterval: SpotifyNowPlayingProvider.refreshInterval) }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        let cpuMilliseconds = (processCPUTime() - cpuStartedAt) * 1_000
        let diagnostics = provider.diagnostics()
        expect(latest.state == .playing || latest.state == .paused, "live Spotify provider reads current playback state")
        expect(latest.trackID?.hasPrefix("spotify:track:") == true, "live Spotify provider reads a track ID")
        expect(latest.title?.isEmpty == false && latest.artist?.isEmpty == false && latest.album?.isEmpty == false, "live Spotify provider reads title, artist, and album")
        expect(latest.artworkURL?.hasPrefix("https://") == true && latest.artworkData?.isEmpty == false, "live Spotify provider fetches the current album cover")
        expect(diagnostics.artworkDownloadAttempts <= 1, "unchanged track identity does not redownload its cover during three polls")
        expect(diagnostics.cachedArtworkEntries <= 16 && diagnostics.cachedArtworkBytes <= 8 * 1_024 * 1_024, "Spotify artwork memory stays within its local cache bound")

        let playingSnapshot = SpotifyNowPlayingSnapshot(
            state: .playing,
            trackID: latest.trackID,
            title: latest.title,
            artist: latest.artist,
            album: latest.album,
            artworkURL: latest.artworkURL,
            artworkData: latest.artworkData
        )
        if let playingBitmap = SpotifyNowPlayingArtworkRenderer.render(playingSnapshot),
           let playingJPEG = LCDArtworkPipeline.makeDeviceJPEG(from: playingBitmap) {
            let pausedSnapshot = SpotifyNowPlayingSnapshot(
                state: .paused,
                trackID: latest.trackID,
                title: latest.title,
                artist: latest.artist,
                album: latest.album,
                artworkURL: latest.artworkURL,
                artworkData: latest.artworkData
            )
            let pausedBitmap = SpotifyNowPlayingArtworkRenderer.render(pausedSnapshot)
            let store = ProfileStore()
            let selectedName = UserDefaults.standard.string(forKey: "ShortDock.selectedProfileName")
            var profile: PadProfile?
            if let selectedName, let loaded = try? store.load(named: selectedName) {
                profile = loaded.profile
            }
            if profile == nil,
               let names = try? store.names(),
               let name = names.first,
               let loaded = try? store.load(named: name) {
                profile = loaded.profile
            }
            let activePageID = profile?.activePageID ?? "page1"
            let fallbackControl = profile?.control("key1", pageID: activePageID)
            let fallbackURL = profile.flatMap { selectedProfile in
                store.iconURL(profileName: selectedProfile.name, pageID: activePageID, filename: fallbackControl?.iconFilename)
            }
            let fallbackTitle = fallbackControl?.title ?? "Fallback"
            let fallbackBitmap = KeyArtRenderer.makeBitmap(
                title: fallbackTitle.isEmpty ? "Fallback" : fallbackTitle,
                iconURL: fallbackURL
            )

            if let outputDirectory = ProcessInfo.processInfo.environment["SHORTDOCK_SPOTIFY_ARTWORK_OUTPUT"] {
                let outputURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
                    let frames: [(String, NSBitmapImageRep?)] = [
                        ("spotify-live-playing", playingBitmap),
                        ("spotify-live-paused", pausedBitmap),
                        ("spotify-live-fallback", fallbackBitmap),
                    ]
                    for (name, candidate) in frames {
                        guard let bitmap = candidate,
                              let png = bitmap.representation(using: .png, properties: [:]) else { continue }
                        try png.write(to: outputURL.appendingPathComponent("\(name).png"), options: .atomic)
                    }
                } catch {
                    expect(false, "write live Spotify LCD review artwork: \(error.localizedDescription)")
                }
            }

            let pausedJPEG = pausedBitmap.flatMap { LCDArtworkPipeline.makeDeviceJPEG(from: $0) }
            let fallbackJPEG = fallbackBitmap.flatMap { LCDArtworkPipeline.makeDeviceJPEG(from: $0) }
            var changedFrames = 0
            var previousFrame: Data?
            for frame in [playingJPEG, playingJPEG, playingJPEG, pausedJPEG, pausedJPEG, fallbackJPEG, fallbackJPEG].compactMap({ $0 }) {
                if frame != previousFrame { changedFrames += 1 }
                previousFrame = frame
            }
            expect(changedFrames == 3, "stable Spotify polls deduplicate LCD output to playing, paused, and fallback transitions")
            print("Spotify output-frame review: \(changedFrames) serialized LCD updates / 7 stable and transition frames")
        } else {
            expect(false, "render the live Spotify cover and feed it through the N3 JPEG pipeline")
        }

        print(String(format: "Spotify 3-poll review: %.2f ms mean provider time (%.2f ms max) · %.2f ms process CPU · %d artwork request(s) · %d cache hit(s) · %d cached bytes · %.1f MB peak RSS", diagnostics.totalPollMilliseconds / 3, diagnostics.maximumPollMilliseconds, cpuMilliseconds, diagnostics.artworkDownloadAttempts, diagnostics.artworkCacheHits, diagnostics.cachedArtworkBytes, peakResidentSetMegabytes()))
        print(String(format: "Spotify 3-poll cadence review: %.2f seconds total at %.1f-second intervals", elapsed, SpotifyNowPlayingProvider.refreshInterval))
        print("Spotify live metadata verified: \(latest.state.rawValue) · \(latest.title ?? "(no title)") · \(latest.artist ?? "(no artist)") · \(latest.album ?? "(no album)") · \(latest.artworkURL ?? "(no artwork URL)")")
    }

    @MainActor
    private static func testSystemVolumeFeedback() {
        let defaultConfiguration = SystemVolumeFeedbackConfiguration()
        expect(defaultConfiguration.isEnabled && defaultConfiguration.targetKey == 3, "LCD volume feedback defaults to enabled on Key 3")
        expect(SystemVolumeFeedbackConfiguration(targetKey: 9).targetKey == 6, "volume feedback target is clamped to a real LCD key")
        let configured = SystemVolumeFeedbackConfiguration(isEnabled: false, targetKey: 5)
        if let encoded = try? JSONEncoder().encode(configured),
           let decoded = try? JSONDecoder().decode(SystemVolumeFeedbackConfiguration.self, from: encoded) {
            expect(decoded == configured, "volume feedback target and disabled state persist")
        } else {
            expect(false, "volume feedback configuration encodes and decodes")
        }
        var profile = PadProfile.starter()
        profile.systemVolumeFeedback = configured
        let restoredProfile = (try? JSONDecoder().decode(PadProfile.self, from: JSONEncoder().encode(profile)))
        expect(restoredProfile?.systemVolumeFeedback == configured, "LCD feedback target persists with the profile")

        var session = SystemVolumeFeedbackSession(
            slot: LCDArtworkSlot(profileID: "Work", pageID: "page1", keyID: "key3"),
            generation: 4,
            interactionUptime: 10
        )
        expect(session.expiresAtUptime == 12, "LCD feedback begins with a two second dismissal deadline")
        session.recordInteraction(at: 11.5)
        expect(session.expiresAtUptime == 13.5 && !session.hasExpired(at: 13.4), "each volume interaction resets the dismissal timer")
        expect(session.hasExpired(at: 13.5), "LCD feedback expires at the reset deadline")
        expect(session.slot != LCDArtworkSlot(profileID: "Work", pageID: "page2", keyID: "key3"), "volume feedback remains isolated to its physical page")

        expect(SystemVolumeController.percent(from: 0) == 0, "Core Audio zero scalar maps to zero percent")
        expect(SystemVolumeController.percent(from: 1) == 100, "Core Audio full scalar maps to one hundred percent")
        expect(SystemVolumeController.percent(from: 1.5) == 100, "Core Audio values are clamped for LCD output")
        expect(SystemVolumeController.percent(from: .nan) == nil, "invalid Core Audio values are treated as unavailable")

        guard let normal = SystemVolumeFeedbackRenderer.makeBitmap(
            state: SystemVolumeFeedbackState(volumePercent: 42, isMuted: false)
        ), let muted = SystemVolumeFeedbackRenderer.makeBitmap(
            state: SystemVolumeFeedbackState(volumePercent: 42, isMuted: true)
        ), let normalFingerprint = UniversalLiveTileRenderer.fingerprint(of: normal),
           let mutedFingerprint = UniversalLiveTileRenderer.fingerprint(of: muted) else {
            expect(false, "volume feedback artwork renders normal and muted states")
            return
        }
        expect(normalFingerprint != mutedFingerprint, "muted LCD feedback has a distinct presentation")
        expectColor(normal, x: 0, y: 0, red: false, green: false, blue: false, "volume feedback background is pure black")
        let updated = SystemVolumeFeedbackRenderer.makeBitmap(state: SystemVolumeFeedbackState(volumePercent: 56, isMuted: false))
            .flatMap(UniversalLiveTileRenderer.fingerprint(of:))
        expect(updated != normalFingerprint, "actual volume changes produce a refreshed LCD frame")
        var actualState = SystemVolumeFeedbackState.unavailable
        let readStartedAt = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<100 { actualState = SystemVolumeController.read() }
        let readDuration = Double(DispatchTime.now().uptimeNanoseconds - readStartedAt) / 1_000_000
        print(String(format: "Core Audio volume reads: 100 in %.3f ms", readDuration))
        print("System volume read available: \(actualState.volumePercent != nil) · mute state available: \(actualState.isMuted != nil)")
    }

    @MainActor
    private static func testSpotifyRotaryFeedback() {
        let defaults = SpotifyRotaryFeedbackConfiguration()
        expect(defaults.isEnabled, "Spotify rotary artwork feedback defaults to enabled")
        expect(defaults.targetKey == 5, "Spotify rotary artwork feedback defaults to LCD Key 5")
        expect(defaults.durationSeconds == 5, "Spotify rotary artwork feedback defaults to five seconds")
        expect(SpotifyRotaryFeedbackConfiguration(targetKey: 9).targetKey == 6, "Spotify feedback target clamps to a real LCD key")
        expect(SpotifyRotaryFeedbackConfiguration(durationSeconds: 0).durationSeconds == 1, "Spotify feedback duration clamps to at least one second")
        expect(SpotifyRotaryFeedbackConfiguration(durationSeconds: 60).durationSeconds == 30, "Spotify feedback duration has a bounded maximum")

        let configured = SpotifyRotaryFeedbackConfiguration(isEnabled: false, targetKey: 2, durationSeconds: 9)
        var profile = PadProfile.starter()
        profile.spotifyRotaryFeedback = configured
        let restoredProfile = try? JSONDecoder().decode(PadProfile.self, from: JSONEncoder().encode(profile))
        expect(restoredProfile?.spotifyRotaryFeedback == configured, "Spotify feedback enable state, target, and duration persist in a profile round trip")

        let next = ControlProfile(id: "knob1CW", action: .systemMediaKey, systemMediaKey: .nextTrack)
        let previous = ControlProfile(id: "knob1CCW", action: .systemMediaKey, systemMediaKey: .previousTrack)
        expect(PadProfile.spotifyRotaryFeedbackAction(for: "knob1CW", control: next) == .nextTrack, "Knob 1 clockwise next-track action enables Spotify artwork feedback")
        expect(PadProfile.spotifyRotaryFeedbackAction(for: "knob1CCW", control: previous) == .previousTrack, "Knob 1 counterclockwise previous-track action enables Spotify artwork feedback")
        expect(PadProfile.spotifyRotaryFeedbackAction(for: "knob1CW", control: previous) == nil, "Knob 1 clockwise previous-track action does not trigger feedback")
        expect(PadProfile.spotifyRotaryFeedbackAction(for: "knob1CCW", control: next) == nil, "Knob 1 counterclockwise next-track action does not trigger feedback")
        expect(PadProfile.spotifyRotaryFeedbackAction(for: "knob1Press", control: ControlProfile(id: "knob1Press", action: .systemMediaKey, systemMediaKey: .playPause)) == nil, "Knob 1 play-pause does not trigger artwork feedback")
        expect(PadProfile.spotifyRotaryFeedbackAction(for: "knob2CW", control: ControlProfile(id: "knob2CW", action: .systemMediaKey, systemMediaKey: .nextTrack)) == nil, "other knobs do not trigger Spotify artwork feedback")

        let slot = LCDArtworkSlot(profileID: "Work", pageID: "page1", keyID: "key5")
        let original = SpotifyNowPlayingSnapshot(
            state: .playing,
            trackID: "spotify:track:first",
            title: "First",
            artist: "Artist",
            album: "Album",
            artworkURL: "https://scdn.co/first.jpg",
            artworkData: Data([1])
        )
        let resulting = SpotifyNowPlayingSnapshot(
            state: .paused,
            trackID: "spotify:track:second",
            title: "Second",
            artist: "Artist",
            album: "Album",
            artworkURL: "https://scdn.co/second.jpg",
            artworkData: Data([2])
        )
        var session = SpotifyRotaryFeedbackSession(
            slot: slot,
            generation: 1,
            snapshot: original,
            durationSeconds: 5,
            confirmedAtUptime: 10
        )
        expect(session.expiresAtUptime == 15, "Spotify artwork feedback starts its five-second timer after track confirmation")
        session.recordConfirmedTrack(resulting, durationSeconds: 5, at: 12)
        expect(session.snapshot.trackID == resulting.trackID && session.expiresAtUptime == 17, "confirmed rapid track changes replace artwork and reset the timer")
        expect(!session.hasExpired(at: 16.99) && session.hasExpired(at: 17), "Spotify artwork feedback expires at the reset deadline")
        expect(session.slot == slot, "Spotify artwork feedback stays on its configured active-page key")
    }

    private static func testPageTransitionSafety() {
        var transitions = LCDPageTransitionCoordinator()
        let first = transitions.begin(profileID: "Work", pageID: "page1")
        expect(!transitions.isReady(profileID: "Work", pageID: "page1"), "LCD actions stay gated while artwork is syncing")

        let second = transitions.begin(profileID: "Work", pageID: "page2")
        expect(!transitions.finish(first, succeeded: true), "superseded page completion cannot activate old mappings")
        expect(!transitions.isReady(profileID: "Work", pageID: "page1"), "old page is not made ready by a stale batch")
        expect(transitions.finish(second, succeeded: true), "latest page batch completes")
        expect(transitions.isReady(profileID: "Work", pageID: "page2"), "latest page becomes actionable after sync")

        let activeSlot = LCDArtworkSlot(profileID: "Work", pageID: "page2", keyID: "key1")
        let inactiveSlot = LCDArtworkSlot(profileID: "Work", pageID: "page1", keyID: "key1")
        expect(transitions.isReady(for: activeSlot), "Live Tile art on the selected page is eligible after page sync")
        expect(!transitions.isReady(for: inactiveSlot), "Live Tile art from an inactive page cannot overwrite visible artwork")

        let gate = ArtworkVersionGate()
        gate.setLatest(first.version)
        expect(gate.isLatest(first.version), "current page batch may continue")
        gate.setLatest(second.version)
        expect(!gate.isLatest(first.version), "stale image batch is cancelled after a newer selection")
        expect(gate.isLatest(second.version), "latest image batch remains eligible")

        let failed = transitions.begin(profileID: "Work", pageID: "page3")
        expect(transitions.finish(failed, succeeded: false), "failed sync is recorded")
        expect(transitions.isFailed, "failed sync is visible to transition state")
        expect(!transitions.isReady(profileID: "Work", pageID: "page3"), "failed or interrupted page keeps LCD actions gated")

        let retry = transitions.begin(profileID: "Work", pageID: "page3")
        expect(transitions.finish(retry, succeeded: true), "manual sync can recover an interrupted page")
        expect(transitions.isReady(profileID: "Work", pageID: "page3"), "successful retry enables current page actions")
        transitions.disconnect()
        expect(!transitions.isReady(profileID: "Work", pageID: "page3"), "disconnect invalidates the visible-page state")
        let reconnect = transitions.begin(profileID: "Work", pageID: "page3")
        expect(!transitions.finish(retry, succeeded: true), "pre-reconnect completion cannot activate a page")
        expect(transitions.finish(reconnect, succeeded: true), "reconnect resync restores the active page")
        let restoredLiveTile = LCDArtworkSlot(profileID: "Work", pageID: "page3", keyID: "key2")
        expect(transitions.isReady(for: restoredLiveTile), "Live Tile art is eligible again after reconnect restoration")
    }

    private static func testBlankLCDArtwork() {
        guard let bitmap = KeyArtRenderer.makeBlankBitmap(),
              let color = bitmap.colorAt(x: 32, y: 32)?.usingColorSpace(.deviceRGB) else {
            expect(false, "render an empty LCD key")
            return
        }
        expect(color.redComponent == 0 && color.greenComponent == 0 && color.blueComponent == 0, "empty LCD artwork is pure black")
    }

    private static func testLiveTileFormattingAndState() {
        expect(TokensTodayArtworkRenderer.format(0) == "0", "zero usage is rendered as zero")
        expect(TokensTodayArtworkRenderer.format(999) == "999", "sub-thousand usage remains exact")
        expect(TokensTodayArtworkRenderer.format(1_000) == "1K", "one thousand uses compact K formatting")
        expect(TokensTodayArtworkRenderer.format(1_200) == "1.2K", "thousands keep one decimal below 100")
        expect(TokensTodayArtworkRenderer.format(842_000) == "842K", "hundreds of thousands use compact K formatting")
        expect(TokensTodayArtworkRenderer.format(12_400_000) == "12.4M", "millions use one decimal below 100")
        expect(TokensTodayArtworkRenderer.format(1_200_000_000) == "1.2B", "billions use one decimal below 100")

        var state = LiveTileState.unavailable
        expect(state.payload == nil && state.freshness == .unavailable, "initial data is unavailable rather than zero")
        state.accept(LiveTilePayload(value: "842K", label: "tokens today"), at: Date(timeIntervalSince1970: 100))
        expect(state.payload?.value == "842K" && state.freshness == .fresh, "successful collection records a fresh value")
        state.markCollectionFailed()
        expect(state.payload?.value == "842K" && state.freshness == .stale, "collection failure preserves the previous value as stale")
        state.accept(LiveTilePayload(value: "0", label: "tokens today"), at: Date(timeIntervalSince1970: 200))
        expect(state.payload?.value == "0" && state.freshness == .fresh, "a successful zero clears stale state")
        state.markStaleIfOlder(than: 60, now: Date(timeIntervalSince1970: 261))
        expect(state.freshness == .stale, "a value older than two refresh intervals is marked stale on page restoration")
    }

    private static func testCustomLiveTileContractAndMigration() {
        let payload = try? CustomLiveTileDataSource.validate(Data(#"{"version":1,"value":"42%","label":"memory","status":"normal"}"#.utf8))
        expect(payload == LiveTilePayload(value: "42%", label: "memory", status: .normal), "version 1 custom tile payload validates with optional label and status")

        let malformed: [(String, LiveTileExecutionError)] = [
            ("not json", .invalidJSON),
            (#"{"version":2,"value":"42%"}"#, .unsupportedVersion),
            (#"{"version":1,"value":42}"#, .invalidValue),
            (#"{"version":1,"value":"42%","label":3}"#, .invalidLabel),
            (#"{"version":1,"value":"12345678901"}"#, .invalidValue),
            (#"{"version":1,"value":"42%","label":"abcdefghijklmnop"}"#, .invalidLabel),
            (#"{"version":1,"value":"42%","status":"urgent"}"#, .invalidStatus),
            (#"{"version":true,"value":"42%"}"#, .unsupportedVersion),
        ]
        for (json, expectedError) in malformed {
            do {
                _ = try CustomLiveTileDataSource.validate(Data(json.utf8))
                expect(false, "malformed custom JSON is rejected: \(expectedError)")
            } catch let error as LiveTileExecutionError {
                expect(error == expectedError, "malformed custom JSON reports \(expectedError)")
            } catch {
                expect(false, "malformed custom JSON returns a validation error")
            }
        }

        let clampedLow = CustomLiveTileConfiguration(command: "printf ok", refreshIntervalSeconds: 1)
        let clampedHigh = CustomLiveTileConfiguration(command: "printf ok", refreshIntervalSeconds: 99_999)
        expect(clampedLow.refreshIntervalSeconds == 10, "custom refresh interval cannot run more often than every 10 seconds")
        expect(clampedHigh.refreshIntervalSeconds == 3_600, "custom refresh interval is bounded to one hour")

        let legacyRadar = Data(#"{"id":"key2","action":"shortcut","agentRadarEnabled":true}"#.utf8)
        let legacyBoth = Data(#"{"id":"key2","action":"shortcut","agentRadarEnabled":true,"liveTile":"tokensToday"}"#.utf8)
        do {
            let radar = try JSONDecoder().decode(ControlProfile.self, from: legacyRadar)
            let both = try JSONDecoder().decode(ControlProfile.self, from: legacyBoth)
            expect(radar.display == .agentRadar, "legacy Agent Radar profiles migrate safely")
            expect(both.display == .tokensToday, "migration keeps the old Tokens Today rendering precedence")
        } catch {
            expect(false, "legacy display settings decode safely: \(error)")
        }

        let customJSON = Data(#"{"id":"key4","title":"Memory","action":"shortcut","shortcut":"⌘4","display":"customLiveTile","customLiveTile":{"command":"printf fixture","refreshIntervalSeconds":30}}"#.utf8)
        if let custom = try? JSONDecoder().decode(ControlProfile.self, from: customJSON) {
            expect(custom.display == .customLiveTile && custom.customLiveTile.command == "printf fixture", "custom command configuration decodes from a profile")
            expect(custom.action == .shortcut && custom.shortcut == "⌘4", "custom display migration preserves the independent press action")
        } else {
            expect(false, "custom display profile decodes")
        }
    }

    private static func testSystemStatsConfigurationAndNativeCalculations() {
        let defaults = SystemStatsConfiguration.defaults
        expect(defaults.metrics == Set(SystemStatsMetric.allCases), "System Stats defaults to all three metrics")
        expect(!defaults.semanticColorsEnabled, "System Stats defaults to monochrome")
        expect(LiveTileSourceKey.systemStats.interval == 2, "CPU and RAM use a shared two-second System Stats refresh")
        expect(SystemStatsSampler.storageRefreshInterval == 60, "SSD capacity refreshes at a one-minute interval")

        let previous = SystemStatsCPUCounters(user: 100, system: 100, idle: 800, nice: 0)
        let current = SystemStatsCPUCounters(user: 200, system: 100, idle: 900, nice: 0)
        expect(SystemStatsSampler.utilizationPercent(previous: previous, current: current) == 50, "CPU utilization uses busy and total counter deltas")
        expect(SystemStatsSampler.shouldResetCPUBaseline(previousSampleUptime: nil, now: 1), "first CPU sample seeds counter deltas")
        expect(!SystemStatsSampler.shouldResetCPUBaseline(previousSampleUptime: 10, now: 12), "regular two-second CPU samples retain their baseline")
        expect(SystemStatsSampler.shouldResetCPUBaseline(previousSampleUptime: 10, now: 15), "page or device gaps reset CPU deltas before monitoring resumes")
        let idle = SystemStatsCPUCounters(user: 100, system: 100, idle: 1_000, nice: 0)
        expect(SystemStatsSampler.utilizationPercent(previous: previous, current: idle) == 0, "idle CPU deltas render as zero utilization")
        let wrappedPrevious = SystemStatsCPUCounters(user: UInt32.max - 10, system: 0, idle: 100, nice: 0)
        let wrappedCurrent = SystemStatsCPUCounters(user: 10, system: 0, idle: 200, nice: 0)
        expect(SystemStatsSampler.utilizationPercent(previous: wrappedPrevious, current: wrappedCurrent) == 17, "CPU counter wrap uses unsigned sampling deltas")

        let ram = SystemStatsSampler.memoryUtilizationPercent(
            totalBytes: 16_000,
            activePages: 4,
            inactivePages: 3,
            speculativePages: 1,
            wiredPages: 2,
            compressedPages: 2,
            purgeablePages: 1,
            externalPages: 2,
            pageSize: 1_000
        )
        expect(ram == 56, "RAM utilization excludes purgeable and file-backed reclaimable pages")
        expect(SystemStatsSampler.storageUtilizationPercent(totalBlocks: 1_000, availableBlocks: 250) == 75, "SSD utilization uses total minus available Data-volume blocks")
        expect(SystemStatsSampler.storageUtilizationPercent(totalBlocks: 0, availableBlocks: 0) == nil, "invalid storage capacity stays unavailable")

        var configuration = SystemStatsConfiguration(metrics: [.cpu, .ram])
        configuration.semanticColorsEnabled = true
        configuration.setWarningThreshold(90)
        expect(configuration.metrics == [.cpu, .ram] && configuration.criticalThresholdPercent > 90, "per-key metric and threshold preferences remain bounded")
        let control = ControlProfile(id: "key2", action: .shortcut, shortcut: "⌘2", display: .systemStats, systemStats: configuration)
        if let encoded = try? JSONEncoder().encode(control),
           let decoded = try? JSONDecoder().decode(ControlProfile.self, from: encoded) {
            expect(decoded.display == .systemStats && decoded.systemStats == configuration, "System Stats display preferences round trip per key")
            expect(decoded.action == .shortcut && decoded.shortcut == "⌘2", "System Stats preserves the independently configured press action")
        } else {
            expect(false, "System Stats settings encode and decode")
        }
        let legacy = Data(#"{"id":"key3","display":"systemStats"}"#.utf8)
        if let decoded = try? JSONDecoder().decode(ControlProfile.self, from: legacy) {
            expect(decoded.systemStats == .defaults, "System Stats profiles without options receive monochrome defaults")
        } else {
            expect(false, "System Stats display decodes without settings")
        }
    }

    private static func testSystemStatsArtworkAndSamplingOverhead() {
        let renderer = SystemStatsArtworkRenderer()
        var state = LiveTileState.unavailable
        state.accept(LiveTilePayload(
            value: "system",
            label: "system stats",
            systemStats: SystemStatsMetrics(cpuPercent: 37, ramPercent: 81, ssdPercent: 96)
        ))
        let monochrome = renderer.render(state, configuration: .defaults)
        var semanticConfiguration = SystemStatsConfiguration()
        semanticConfiguration.semanticColorsEnabled = true
        let semantic = renderer.render(state, configuration: semanticConfiguration)
        var staleState = state
        staleState.markCollectionFailed()
        let stale = renderer.render(staleState, configuration: .defaults)
        let unavailable = renderer.render(.unavailable, configuration: .defaults)
        guard let monochrome,
              let semantic,
              let stale,
              let unavailable,
              monochrome.pixelsWide == 64,
              monochrome.pixelsHigh == 64,
              let corner = monochrome.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB),
              let freshFingerprint = UniversalLiveTileRenderer.fingerprint(of: monochrome),
              let semanticFingerprint = UniversalLiveTileRenderer.fingerprint(of: semantic),
              let staleFingerprint = UniversalLiveTileRenderer.fingerprint(of: stale),
              let unavailableFingerprint = UniversalLiveTileRenderer.fingerprint(of: unavailable) else {
            expect(false, "render 64 × 64 System Stats fresh, semantic, stale, and unavailable states")
            return
        }
        expect(corner.redComponent == 0 && corner.greenComponent == 0 && corner.blueComponent == 0, "System Stats uses a pure black LCD background")
        expect(freshFingerprint != semanticFingerprint, "configured semantic colors distinguish elevated values")
        expect(freshFingerprint != staleFingerprint, "stale System Stats values have a distinct rendered state")
        expect(staleFingerprint != unavailableFingerprint, "stale values remain distinguishable from unavailable samples")
        expect(!containsChromaticPixel(monochrome), "default System Stats values remain monochrome")
        expect(containsChromaticPixel(semantic), "semantic colors appear only in elevated resource values")
        expect(!containsChromaticPixel(semantic, yRange: 8..<24), "CPU remains monochrome below the warning threshold")
        expect(containsChromaticPixel(semantic, yRange: 24..<40), "RAM warning color appears in the middle row")
        expect(containsChromaticPixel(semantic, yRange: 40..<56), "SSD critical color appears in the bottom row")
        expect(
            containsForegroundPixel(monochrome, yRange: 8..<24)
                && containsForegroundPixel(monochrome, yRange: 24..<40)
                && containsForegroundPixel(monochrome, yRange: 40..<56),
            "CPU, RAM, and SSD render in three separate vertical rows"
        )
        expect(
            UniversalLiveTileRenderer.fingerprint(of: renderer.render(state, configuration: .defaults)!) == freshFingerprint,
            "unchanged System Stats content keeps the same render fingerprint"
        )

        let sampler = SystemStatsSampler()
        let startedAt = ProcessInfo.processInfo.systemUptime
        var successfulSamples = 0
        var latestSample: SystemStatsMetrics?
        for _ in 0..<100 {
            if let sample = try? sampler.sample(now: startedAt) {
                successfulSamples += 1
                latestSample = sample
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        expect(successfulSamples == 100 && elapsed < 5, "100 native System Stats samples complete within a bounded review interval")
        print(String(format: "System Stats native collection overhead: %.3f ms per sample", elapsed * 10))
        Thread.sleep(forTimeInterval: SystemStatsSampler.cpuAndRAMRefreshInterval)
        latestSample = try? sampler.sample()
        if let latestSample {
            print("System Stats native sample: CPU \(latestSample.cpuPercent.map { "\($0)%" } ?? "—") · RAM \(latestSample.ramPercent.map { "\($0)%" } ?? "—") · SSD \(latestSample.ssdPercent.map { "\($0)%" } ?? "—")")
        }
    }

    private static func testNetworkConfigurationAndIndependentAction() {
        expect(LiveTileSourceKey.network(.defaults).interval == 1, "Network throughput samples once per second")
        expect(NetworkLatencyProbe.refreshInterval == 15, "Network RTT probe cadence is fifteen seconds")
        expect(NetworkLatencyProbe.timeoutSeconds <= 1, "Network RTT probe has a sub-second timeout")
        expect(NetworkLiveTileConfiguration(probeHost: "  example.com  ").probeHost == "example.com", "network probe host is trimmed")

        let configuration = NetworkLiveTileConfiguration(probeHost: "gateway.example")
        let control = ControlProfile(
            id: "key4",
            action: .launchApp,
            appPath: "/System/Applications/Utilities/Console.app",
            display: .network,
            network: configuration
        )
        if let encoded = try? JSONEncoder().encode(control),
           let decoded = try? JSONDecoder().decode(ControlProfile.self, from: encoded) {
            expect(decoded.display == .network && decoded.network == configuration, "Network display and probe host persist per key")
            expect(decoded.action == .launchApp && decoded.appPath == control.appPath, "Network display keeps its independent press action")
            expect(decoded != ControlProfile(id: "key4", action: .launchApp, appPath: control.appPath), "Network configuration does not collapse into action settings")
        } else {
            expect(false, "Network display profile round trips")
        }
        let legacyNetwork = Data(#"{"id":"key5","display":"network"}"#.utf8)
        if let decoded = try? JSONDecoder().decode(ControlProfile.self, from: legacyNetwork) {
            expect(decoded.network == .defaults, "Network profiles without probe settings receive the default target")
        } else {
            expect(false, "Network display decodes without optional configuration")
        }
    }

    private static func testNetworkCounterCalculationsAndInterfaceTransitions() {
        var sampler = NetworkThroughputSampler()
        let first = NetworkInterfaceByteCounters(name: "en0", receivedBytes: 2_000, transmittedBytes: 1_000)
        let baseline = sampler.sample([first], now: 10)
        expect(baseline.connection == .connected && baseline.uploadBytesPerSecond == nil, "first network sample seeds an unavailable rate baseline")

        let second = NetworkInterfaceByteCounters(name: "en0", receivedBytes: 3_500, transmittedBytes: 2_000)
        let regular = sampler.sample([second], now: 11)
        expect(regular.uploadBytesPerSecond == 1_000 && regular.downloadBytesPerSecond == 1_500, "native counter deltas map transmit to upload and receive to download")

        let reset = sampler.sample([
            NetworkInterfaceByteCounters(name: "en0", receivedBytes: 100, transmittedBytes: 100)
        ], now: 12)
        expect(reset.uploadBytesPerSecond == nil && reset.downloadBytesPerSecond == nil, "counter resets seed a fresh baseline instead of wrapping")
        let afterReset = sampler.sample([
            NetworkInterfaceByteCounters(name: "en0", receivedBytes: 300, transmittedBytes: 500)
        ], now: 13)
        expect(afterReset.uploadBytesPerSecond == 400 && afterReset.downloadBytesPerSecond == 200, "rates recover after a counter reset")

        let afterSleep = sampler.sample([
            NetworkInterfaceByteCounters(name: "en0", receivedBytes: 1_300, transmittedBytes: 1_500)
        ], now: 20)
        expect(afterSleep.uploadBytesPerSecond == nil && afterSleep.downloadBytesPerSecond == nil, "a long sleep or sampling gap resets throughput deltas")
        var wakeSampler = NetworkThroughputSampler()
        _ = wakeSampler.sample([
            NetworkInterfaceByteCounters(name: "en0", receivedBytes: 10_000, transmittedBytes: 10_000)
        ], now: 50, wallNow: 1_000)
        let afterWake = wakeSampler.sample([
            NetworkInterfaceByteCounters(name: "en0", receivedBytes: 10_500, transmittedBytes: 10_500)
        ], now: 51, wallNow: 1_030)
        expect(afterWake.uploadBytesPerSecond == nil, "wall-clock sleep detection resets throughput even if the monotonic clock barely advances")
        let interfaceChange = sampler.sample([
            NetworkInterfaceByteCounters(name: "en1", receivedBytes: 5_000, transmittedBytes: 5_000)
        ], now: 21)
        expect(interfaceChange.didChangeInterfaces && interfaceChange.uploadBytesPerSecond == nil, "interface transitions do not mix unrelated counters")
        let disconnected = sampler.sample([], now: 22)
        expect(disconnected.connection == .disconnected && disconnected.uploadBytesPerSecond == nil, "no eligible interface is distinct from zero throughput")
        let reconnected = sampler.sample([
            NetworkInterfaceByteCounters(name: "en1", receivedBytes: 5_000, transmittedBytes: 5_000)
        ], now: 23)
        expect(reconnected.connection == .connected && reconnected.uploadBytesPerSecond == nil, "reconnect starts with a fresh counter baseline")

        let selected = NetworkInterfaceSelector.select(from: [
            NetworkInterfaceByteCounters(name: "en0", receivedBytes: 100, transmittedBytes: 100),
            NetworkInterfaceByteCounters(name: "utun2", receivedBytes: 200, transmittedBytes: 200),
            NetworkInterfaceByteCounters(name: "utun9", receivedBytes: 300, transmittedBytes: 300),
            NetworkInterfaceByteCounters(name: "lo0", receivedBytes: 400, transmittedBytes: 400, isLoopback: true),
        ])
        expect(selected.map(\.name) == ["en0"], "physical counters are preferred so idle VPN tunnels cannot hide link traffic")
        let tunnelFallback = NetworkInterfaceSelector.select(from: [
            NetworkInterfaceByteCounters(name: "utun2", receivedBytes: 600, transmittedBytes: 600),
            NetworkInterfaceByteCounters(name: "utun9", receivedBytes: 300, transmittedBytes: 300),
        ])
        expect(tunnelFallback.map(\.name) == ["utun2"], "without physical interfaces the tunnel with observed traffic is selected")
        let disconnectedInterfaces = NetworkInterfaceSelector.select(from: [
            NetworkInterfaceByteCounters(name: "en0", receivedBytes: 0, transmittedBytes: 0, isRunning: false),
            NetworkInterfaceByteCounters(name: "lo0", receivedBytes: 0, transmittedBytes: 0, isLoopback: true),
        ])
        expect(disconnectedInterfaces.isEmpty, "down and loopback interfaces are excluded from network throughput")

        expect(NetworkLiveTileArtworkRenderer.formatThroughput(0) == "0B/s", "zero throughput remains a measured zero")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(999) == "999B/s", "sub-kilobyte throughput uses compact bytes per second")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(1_000) == "1.0KB/s", "kilobyte throughput uses adaptive decimal precision")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(1_250_000) == "1.3MB/s", "megabyte throughput rounds to a glanceable tenth")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(2_000_000_000) == "2.0GB/s", "gigabyte throughput scales to compact units")
    }

    private static func testNetworkSamplingCadenceTimeoutAndReconnect() {
        var interfaces = [NetworkInterfaceByteCounters(name: "en0", receivedBytes: 1_000, transmittedBytes: 1_000)]
        var probeResults: [Int?] = [24, nil, 18]
        var probeHosts: [String] = []
        var probeTimeouts: [TimeInterval] = []
        let sampler = NetworkLiveTileSampler(
            interfaceSnapshotProvider: { interfaces },
            latencyProbe: { host, port, timeout, _ in
                probeHosts.append("\(host):\(port)")
                probeTimeouts.append(timeout)
                return probeResults.isEmpty ? nil : probeResults.removeFirst()
            }
        )
        let configuration = NetworkLiveTileConfiguration(probeHost: "rtt.example")
        func sample(_ now: TimeInterval) -> NetworkLiveMetrics? {
            try? sampler.sample(configuration: configuration, now: now, cancellation: LiveTileCancellationToken())
        }

        let initial = sample(100)
        expect(initial?.latencyMilliseconds == 24 && initial?.latencyFreshness == .current, "first connected network sample performs a fresh latency probe")
        let zero = sample(101)
        expect(zero?.uploadBytesPerSecond == 0 && zero?.downloadBytesPerSecond == 0, "unchanged counters render as connected zero throughput")
        _ = sample(114)
        expect(probeHosts.count == 1, "latency probes do not repeat before the fifteen-second interval")
        let timedOut = sample(115)
        expect(timedOut?.latencyMilliseconds == 24 && timedOut?.latencyFreshness == .stale, "failed latency probes retain the last RTT as stale data")
        expect(probeHosts == ["rtt.example:443", "rtt.example:443"], "latency probe calls the configured destination and port")
        expect(probeTimeouts.allSatisfy { $0 > 0 && $0 <= 1 }, "every latency attempt receives a bounded timeout")

        interfaces = [NetworkInterfaceByteCounters(name: "en1", receivedBytes: 20_000, transmittedBytes: 20_000)]
        let changed = sample(116)
        expect(changed?.uploadBytesPerSecond == nil && changed?.latencyMilliseconds == 18, "interface changes reset throughput and probe the new path immediately")
        interfaces = []
        let offline = sample(117)
        expect(offline?.connection == .disconnected && offline?.latencyMilliseconds == nil, "disconnect clears rates and latency state explicitly")
        interfaces = [NetworkInterfaceByteCounters(name: "en1", receivedBytes: 21_000, transmittedBytes: 21_000)]
        let reconnected = sample(118)
        expect(reconnected?.connection == .connected && reconnected?.uploadBytesPerSecond == nil, "device or network reconnect cannot reuse an old throughput baseline")
    }

    private static func testNetworkArtworkAndSamplingOverhead() {
        let renderer = NetworkLiveTileArtworkRenderer()
        let metrics = NetworkLiveMetrics(
            uploadBytesPerSecond: 0,
            downloadBytesPerSecond: 1_250_000,
            latencyMilliseconds: 38,
            connection: .connected,
            latencyFreshness: .current
        )
        var state = LiveTileState.unavailable
        state.accept(LiveTilePayload(value: "network", label: "network", network: metrics))
        let fresh = renderer.render(state)
        var staleState = state
        staleState.markCollectionFailed()
        let stale = renderer.render(staleState)
        let disconnectedMetrics = NetworkLiveMetrics(
            uploadBytesPerSecond: nil,
            downloadBytesPerSecond: nil,
            latencyMilliseconds: nil,
            connection: .disconnected,
            latencyFreshness: .unavailable
        )
        var disconnectedState = LiveTileState.unavailable
        disconnectedState.accept(LiveTilePayload(value: "network", label: "network", network: disconnectedMetrics))
        let disconnected = renderer.render(disconnectedState)
        guard let fresh,
              let stale,
              let disconnected,
              fresh.pixelsWide == 64,
              fresh.pixelsHigh == 64,
              let corner = fresh.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB),
              let freshFingerprint = UniversalLiveTileRenderer.fingerprint(of: fresh),
              let staleFingerprint = UniversalLiveTileRenderer.fingerprint(of: stale),
              let disconnectedFingerprint = UniversalLiveTileRenderer.fingerprint(of: disconnected) else {
            expect(false, "render fresh, stale, and disconnected Network artwork at 64 × 64")
            return
        }
        expect(corner.redComponent == 0 && corner.greenComponent == 0 && corner.blueComponent == 0, "Network uses a pure black LCD background")
        expect(freshFingerprint != staleFingerprint && freshFingerprint != disconnectedFingerprint, "fresh, stale, and disconnected Network states render distinctly")
        expect(containsRedPixel(fresh, yRange: 6..<26), "upload row includes a red upward arrow")
        expect(containsBluePixel(fresh, yRange: 21..<41), "download row includes a blue downward arrow")
        expect(containsGreenPixel(fresh, yRange: 46..<62), "low RTT uses a semantic green latency color")
        if let uploadArrow = pixelXBounds(in: fresh, yRange: 6..<26, matching: Self.isRedPixel),
           let uploadValue = pixelXBounds(in: fresh, yRange: 6..<26, matching: Self.isBrightNeutralPixel) {
            expect(uploadArrow.upperBound < uploadValue.lowerBound, "upload value stays clear of its arrow")
        } else {
            expect(false, "upload arrow and value have measurable pixel bounds")
        }
        if let downloadArrow = pixelXBounds(in: fresh, yRange: 21..<41, matching: Self.isBluePixel),
           let downloadValue = pixelXBounds(in: fresh, yRange: 21..<41, matching: Self.isBrightNeutralPixel) {
            expect(downloadArrow.upperBound < downloadValue.lowerBound, "download value stays clear of its arrow")
        } else {
            expect(false, "download arrow and value have measurable pixel bounds")
        }
        expect(!hasInk(fresh, inX: 0..<6) && !hasInk(fresh, inX: 58..<64), "Network artwork keeps six black pixels of outer horizontal padding")
        expect(UniversalLiveTileRenderer.fingerprint(of: renderer.render(state)!) == freshFingerprint, "unchanged Network values keep the same artwork fingerprint")

        expect(NetworkLiveTileArtworkRenderer.formatThroughput(0) == "0B/s", "zero throughput uses compact bytes per second")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(999) == "999B/s", "sub-kilobyte throughput stays compact")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(1_000) == "1.0KB/s", "small kilobyte values keep one decimal place")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(16_300) == "16KB/s", "larger kilobyte values drop excess precision")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(99_900) == "100KB/s", "adaptive precision stays compact near the unit boundary")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(999_999) == "1.0MB/s", "rounded unit boundaries promote cleanly")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(1_250_000) == "1.3MB/s", "megabyte throughput rounds to a tenth")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(2_000_000_000) == "2.0GB/s", "gigabyte throughput uses compact units")
        expect(NetworkLiveTileArtworkRenderer.formatThroughput(UInt64.max) == "18EB/s", "maximum counters retain a bounded display width")

        func networkState(
            upload: UInt64,
            download: UInt64,
            latency: Int
        ) -> LiveTileState {
            var fixture = LiveTileState.unavailable
            fixture.accept(LiveTilePayload(value: "network", label: "network", network: NetworkLiveMetrics(
                uploadBytesPerSecond: upload,
                downloadBytesPerSecond: download,
                latencyMilliseconds: latency,
                connection: .connected,
                latencyFreshness: .current
            )))
            return fixture
        }
        let artworkFixtures: [(String, LiveTileState)] = [
            ("zero", networkState(upload: 0, download: 0, latency: 38)),
            ("low", networkState(upload: 52, download: 16_300, latency: 54)),
            ("high", networkState(upload: 86_600_000, download: UInt64.max, latency: 148)),
            ("unavailable", .unavailable),
        ]
        var reviewOutputURL: URL?
        if let outputDirectory = ProcessInfo.processInfo.environment["SHORTDOCK_NETWORK_ARTWORK_OUTPUT"] {
            let outputURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
                reviewOutputURL = outputURL
            } catch {
                expect(false, "create Network artwork review folder: \(error.localizedDescription)")
            }
        }
        let arrowRows: [(Range<Int>, (NSColor) -> Bool)] = [
            (6..<26, Self.isRedPixel),
            (21..<41, Self.isBluePixel),
        ]
        for (name, fixture) in artworkFixtures {
            guard let bitmap = renderer.render(fixture), bitmap.pixelsWide == 64, bitmap.pixelsHigh == 64 else {
                expect(false, "render the \(name) Network artwork fixture at 64 × 64")
                continue
            }
            if name == "low" {
                expect(containsChromaticPixel(bitmap, yRange: 46..<62), "mid-range RTT keeps its amber semantic color")
            } else if name == "high" {
                expect(containsRedPixel(bitmap, yRange: 46..<62), "high RTT keeps its red semantic color")
            }
            expect(!hasInk(bitmap, inX: 0..<6) && !hasInk(bitmap, inX: 58..<64), "\(name) artwork keeps six black pixels of outer horizontal padding")
            for (row, arrowMatches) in arrowRows {
                if let arrowBounds = pixelXBounds(in: bitmap, yRange: row, matching: arrowMatches),
                   let valueBounds = pixelXBounds(in: bitmap, yRange: row, matching: Self.isBrightNeutralPixel) {
                    expect(arrowBounds.upperBound < valueBounds.lowerBound, "\(name) value stays clear of its arrow")
                } else {
                    expect(false, "\(name) arrow and value have measurable pixel bounds")
                }
            }
            if let reviewOutputURL,
               let png = bitmap.representation(using: .png, properties: [:]) {
                do {
                    try png.write(to: reviewOutputURL.appendingPathComponent("network-\(name).png"), options: .atomic)
                } catch {
                    expect(false, "write \(name) Network artwork PNG: \(error.localizedDescription)")
                }
            }
        }

        let stableSampler = NetworkLiveTileSampler(
            interfaceSnapshotProvider: { [NetworkInterfaceByteCounters(name: "en0", receivedBytes: 50_000, transmittedBytes: 40_000)] },
            latencyProbe: { _, _, _, _ in 25 }
        )
        let stableConfiguration = NetworkLiveTileConfiguration()
        let startedAt = ProcessInfo.processInfo.systemUptime
        var lastFingerprint: Data?
        var changedFrames = 0
        let cpuBefore = processCPUTime()
        for index in 0..<100 {
            if let sampled = try? stableSampler.sample(
                configuration: stableConfiguration,
                now: startedAt + Double(index),
                cancellation: LiveTileCancellationToken()
            ) {
                var sampledState = LiveTileState.unavailable
                sampledState.accept(LiveTilePayload(value: "network", label: "network", network: sampled))
                if let fingerprint = renderer.render(sampledState).flatMap(UniversalLiveTileRenderer.fingerprint(of:)),
                   fingerprint != lastFingerprint {
                    changedFrames += 1
                    lastFingerprint = fingerprint
                }
            }
        }
        let cpuMilliseconds = (processCPUTime() - cpuBefore) * 1_000
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        var processUsage = rusage()
        _ = getrusage(RUSAGE_SELF, &processUsage)
        let peakRSSMegabytes = Double(processUsage.ru_maxrss) / 1_048_576
        expect(changedFrames <= 2, "stable one-second samples deduplicate unchanged Network LCD artwork")
        expect(elapsed < 5, "100 in-memory Network samples and artwork renders complete within a bounded review interval")
        print(String(format: "Network 100-sample review: %.3f ms wall/sample · %.3f ms process CPU total · peak RSS %.1f MB · %d LCD frames / 100 samples", elapsed * 10, cpuMilliseconds, peakRSSMegabytes, changedFrames))

        let nativeStart = ProcessInfo.processInfo.systemUptime
        let nativeCPUStart = processCPUTime()
        var nativeReadCount = 0
        var firstNativeReadFailure: String?
        for _ in 0..<100 {
            do {
                _ = try NetworkInterfaceCounterReader.read()
                nativeReadCount += 1
            } catch {
                if firstNativeReadFailure == nil { firstNativeReadFailure = error.localizedDescription }
            }
        }
        let nativeElapsed = ProcessInfo.processInfo.systemUptime - nativeStart
        let nativeCPUMilliseconds = (processCPUTime() - nativeCPUStart) * 1_000
        expect(nativeReadCount == 100 && nativeElapsed < 5, "100 native 64-bit interface counter snapshots complete\(firstNativeReadFailure.map { ": \($0)" } ?? "")")
        print(String(format: "Native interface counter reads: %.3f ms wall/sample · %.3f ms process CPU total", nativeElapsed * 10, nativeCPUMilliseconds))
    }

    private static func processCPUTime() -> TimeInterval {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return TimeInterval(usage.ru_utime.tv_sec) + TimeInterval(usage.ru_utime.tv_usec) / 1_000_000
            + TimeInterval(usage.ru_stime.tv_sec) + TimeInterval(usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func peakResidentSetMegabytes() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_maxrss) / 1_048_576
    }

    private static func pixelXBounds(
        in bitmap: NSBitmapImageRep,
        yRange: Range<Int>,
        matching predicate: (NSColor) -> Bool
    ) -> ClosedRange<Int>? {
        var minimumX: Int?
        var maximumX: Int?
        for y in yRange {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      predicate(color) else { continue }
                minimumX = min(minimumX ?? x, x)
                maximumX = max(maximumX ?? x, x)
            }
        }
        guard let minimumX, let maximumX else { return nil }
        return minimumX...maximumX
    }

    private static func hasInk(_ bitmap: NSBitmapImageRep, inX xRange: Range<Int>) -> Bool {
        for x in xRange {
            for y in 0..<bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent > 0.02 || color.greenComponent > 0.02 || color.blueComponent > 0.02 { return true }
            }
        }
        return false
    }

    private static func isRedPixel(_ color: NSColor) -> Bool {
        color.redComponent > 0.35
            && color.redComponent > color.greenComponent * 1.45
            && color.redComponent > color.blueComponent * 1.45
    }

    private static func isBluePixel(_ color: NSColor) -> Bool {
        color.blueComponent > 0.35
            && color.blueComponent > color.redComponent * 1.35
            && color.blueComponent > color.greenComponent * 1.15
    }

    private static func isBrightNeutralPixel(_ color: NSColor) -> Bool {
        color.redComponent > 0.35
            && color.greenComponent > 0.35
            && color.blueComponent > 0.35
            && abs(color.redComponent - color.greenComponent) < 0.10
            && abs(color.greenComponent - color.blueComponent) < 0.10
    }

    private static func containsRedPixel(_ bitmap: NSBitmapImageRep, yRange: Range<Int>) -> Bool {
        for y in yRange {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent > 0.35
                    && color.redComponent > color.greenComponent * 1.45
                    && color.redComponent > color.blueComponent * 1.45 { return true }
            }
        }
        return false
    }

    private static func containsBluePixel(_ bitmap: NSBitmapImageRep, yRange: Range<Int>) -> Bool {
        for y in yRange {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.blueComponent > 0.55 && color.blueComponent > color.redComponent * 1.25 { return true }
            }
        }
        return false
    }

    private static func containsGreenPixel(_ bitmap: NSBitmapImageRep, yRange: Range<Int>) -> Bool {
        for y in yRange {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.greenComponent > 0.55 && color.greenComponent > color.redComponent * 1.25 { return true }
            }
        }
        return false
    }

    private static func containsChromaticPixel(_ bitmap: NSBitmapImageRep, yRange: Range<Int>? = nil) -> Bool {
        for y in yRange ?? (0..<bitmap.pixelsHigh) {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if abs(color.redComponent - color.greenComponent) > 0.08
                    || abs(color.greenComponent - color.blueComponent) > 0.08 { return true }
            }
        }
        return false
    }

    private static func containsForegroundPixel(_ bitmap: NSBitmapImageRep, yRange: Range<Int>) -> Bool {
        for y in yRange {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if max(color.redComponent, max(color.greenComponent, color.blueComponent)) > 0.25 { return true }
            }
        }
        return false
    }

    private static func testCustomLiveTileCommandExecution() {
        let valid = CustomLiveTileDataSource(configuration: CustomLiveTileConfiguration(
            command: "printf '%s\\n' '{\"version\":1,\"value\":\"42%\",\"label\":\"fixture\",\"status\":\"normal\"}'"
        ))
        do {
            let payload = try valid.collect()
            expect(payload.value == "42%" && payload.label == "fixture", "custom command returns structured tile output")
        } catch {
            expect(false, "deterministic custom command runs: \(error)")
        }

        let invalid = CustomLiveTileDataSource(configuration: CustomLiveTileConfiguration(command: "printf 'not json'"))
        do {
            _ = try invalid.collect()
            expect(false, "custom command rejects malformed output")
        } catch LiveTileExecutionError.invalidJSON {
            expect(true, "malformed command output is rejected")
        } catch {
            expect(false, "malformed command output reports a JSON validation error: \(error)")
        }

        let failed = CustomLiveTileDataSource(configuration: CustomLiveTileConfiguration(command: "exit 7"))
        do {
            _ = try failed.collect()
            expect(false, "custom command exit failures are reported")
        } catch LiveTileExecutionError.commandFailed(7, _) {
            expect(true, "custom command non-zero exit is reported")
        } catch {
            expect(false, "custom command non-zero exit reports its code: \(error)")
        }

        let excessive = CustomLiveTileDataSource(configuration: CustomLiveTileConfiguration(command: "printf '%5000s' ''"))
        do {
            _ = try excessive.collect()
            expect(false, "custom command output is capped")
        } catch LiveTileExecutionError.outputTooLarge {
            expect(true, "custom command output above 4 KB is stopped")
        } catch {
            expect(false, "large custom command output reports a size limit: \(error)")
        }

        let hanging = CustomLiveTileDataSource(
            configuration: CustomLiveTileConfiguration(command: "exec /bin/sleep 5"),
            timeout: 0.3
        )
        let startedAt = ProcessInfo.processInfo.systemUptime
        do {
            _ = try hanging.collect()
            expect(false, "custom command timeout is bounded")
        } catch LiveTileExecutionError.timedOut {
            expect(ProcessInfo.processInfo.systemUptime - startedAt < 2, "custom command terminates promptly at its timeout")
        } catch {
            expect(false, "custom timeout reports a time limit: \(error)")
        }

        let empty = CustomLiveTileDataSource(configuration: CustomLiveTileConfiguration())
        do {
            _ = try empty.collect()
            expect(false, "an unconfigured command does not execute")
        } catch LiveTileExecutionError.emptyCommand {
            expect(true, "an empty custom tile command is rejected before launch")
        } catch {
            expect(false, "empty command reports a configuration error: \(error)")
        }
    }

    private static func testLocalLiveTileExamples() {
        let memoryCommand = #"""
        free=$(memory_pressure -Q | awk -F': ' '/System-wide memory free percentage:/ {gsub("%", "", $2); print $2; exit}')
        case "$free" in ''|*[!0-9]*) exit 1;; esac
        if [ "$free" -le 10 ]; then tile_status=critical; elif [ "$free" -le 20 ]; then tile_status=warning; else tile_status=normal; fi
        printf '{"version":1,"value":"%s%%","label":"mem free","status":"%s"}\n' "$free" "$tile_status"
        """#
        let diskCommand = #"""
        used=$(df -P /System/Volumes/Data | awk 'NR == 2 {gsub("%", "", $5); print $5}')
        case "$used" in ''|*[!0-9]*) exit 1;; esac
        if [ "$used" -ge 95 ]; then tile_status=critical; elif [ "$used" -ge 80 ]; then tile_status=warning; else tile_status=normal; fi
        printf '{"version":1,"value":"%s%%","label":"disk used","status":"%s"}\n' "$used" "$tile_status"
        """#
        let fixtureCommand = "printf '%s\\n' '{\"version\":1,\"value\":\"42%\",\"label\":\"fixture\",\"status\":\"normal\"}'"

        for (name, command, label) in [
            ("macOS memory pressure", memoryCommand, "mem free"),
            ("local disk utilization", diskCommand, "disk used"),
            ("deterministic fixture", fixtureCommand, "fixture"),
        ] {
            do {
                let payload = try CustomLiveTileDataSource(configuration: CustomLiveTileConfiguration(command: command)).collect()
                expect(payload.version == 1 && payload.label == label && payload.status != nil, "\(name) example returns valid version 1 JSON")
            } catch {
                expect(false, "\(name) example executes through the universal tile contract: \(error)")
            }
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        for _ in 0..<5 { _ = try? CustomLiveTileDataSource(configuration: CustomLiveTileConfiguration(command: fixtureCommand)).collect() }
        let averageMilliseconds = (ProcessInfo.processInfo.systemUptime - startedAt) * 200
        print(String(format: "Live Tile local command overhead: %.2f ms per fixture refresh", averageMilliseconds))
    }

    private static func testCustomLiveTileCancellationStopsDescendants() {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("shortdock-live-tile-child-\(UUID().uuidString).txt")
        let token = LiveTileCancellationToken()
        let box = LiveTileCommandResultBox()
        let finished = DispatchSemaphore(value: 0)
        let source = CustomLiveTileDataSource(configuration: CustomLiveTileConfiguration(
            command: "(sleep 1; echo alive > '\(marker.path)') & wait"
        ))
        DispatchQueue.global(qos: .utility).async {
            do {
                box.put(.success(try source.collect(cancellation: token)))
            } catch {
                box.put(.failure(error))
            }
            finished.signal()
        }
        usleep(150_000)
        token.cancel()
        expect(finished.wait(timeout: .now() + 2) == .success, "obsolete custom command cancellation completes promptly")
        if case .failure(LiveTileExecutionError.cancelled)? = box.value {
            expect(true, "obsolete custom command reports cancellation")
        } else {
            expect(false, "obsolete custom command stops before returning a value")
        }
        usleep(1_100_000)
        let childSurvived = FileManager.default.fileExists(atPath: marker.path)
        try? FileManager.default.removeItem(at: marker)
        expect(!childSurvived, "obsolete custom command cancellation stops descendants")
    }

    private static func testLiveTileGlobalConcurrencyBound() {
        let recorder = LiveTileExecutionConcurrencyRecorder()
        DispatchQueue.concurrentPerform(iterations: 6) { index in
            let token = LiveTileCancellationToken()
            do {
                try LiveTileExecutionGate.run(key: "concurrency-probe-\(index)", cancellation: token) {
                    recorder.recordCommand()
                }
            } catch {
                expect(false, "global Live Tile command gate accepts a bounded refresh: \(error)")
            }
        }
        expect(recorder.maximumConcurrentCommands <= 2 && recorder.maximumConcurrentCommands > 0, "no more than two Live Tile commands execute at once")
    }

    private static func testLiveTileTimezoneRollover() {
        let timeZone = TimeZone(identifier: "Asia/Jakarta")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let beforeMidnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 23, minute: 59))!
        let afterMidnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 0, minute: 1))!

        expect(calendar.component(.day, from: beforeMidnight) == 24, "local daily report is still on the previous day before midnight")
        expect(calendar.component(.day, from: afterMidnight) == 25, "local daily report advances after midnight")
        expect(TokscaleLiveTileDataSource.refreshArguments.contains("--today"), "every report asks Tokscale for the current local day")

        var state = LiveTileState.unavailable
        state.accept(LiveTilePayload(value: "842K", label: "tokens today"), at: beforeMidnight)
        state.accept(LiveTilePayload(value: "0", label: "tokens today"), at: afterMidnight)
        expect(state.payload?.value == "0" && state.freshness == .fresh, "daily usage may reset to zero after local midnight")
    }

    private static func testTokscaleDailyAggregation() {
        let json = Data(#"{"entries":[{"client":"codex","input":10,"output":5,"cacheRead":100,"cacheWrite":20,"reasoning":1,"cost":12.5},{"client":"claude","input":20,"output":5,"cacheRead":200,"cacheWrite":40,"reasoning":4,"cost":99}],"totalCost":111.5,"warnings":[]}"#.utf8)
        do {
            let total = try TokscaleLiveTileDataSource.tokenCount(in: json)
            expect(total == 405, "daily aggregation sums token buckets across clients and models")
        } catch {
            expect(false, "Tokscale JSON token aggregation parses: \(error)")
        }

        let empty = Data(#"{"entries":[],"totalCost":0}"#.utf8)
        do {
            let total = try TokscaleLiveTileDataSource.tokenCount(in: empty)
            expect(total == 0, "valid empty Tokscale output is legitimate zero usage")
        } catch {
            expect(false, "empty Tokscale JSON parses as zero: \(error)")
        }
    }

    private static func testTokscaleCommandFailureAndMissingDependency() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShortDock-Tokscale-checks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let argumentLog = directory.appendingPathComponent("arguments.txt")
            let successScript = directory.appendingPathComponent("tokscale-success")
            let script = "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(argumentLog.path)'\nprintf '%s' '{\"entries\":[{\"input\":3,\"output\":2,\"cacheRead\":5,\"cacheWrite\":1,\"reasoning\":4}]}'\n"
            try script.write(to: successScript, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: successScript.path)
            let result = try TokscaleLiveTileDataSource(executableURL: successScript).collect()
            expect(result == 15, "Tokscale executable output flows through the normalized data source")
            let arguments = (try? String(contentsOf: argumentLog, encoding: .utf8)) ?? ""
            expect(arguments.contains("--today") && arguments.contains("--offline") && arguments.contains("--client"), "Tokscale runs a local daily JSON report across supported clients")

            let failureScript = directory.appendingPathComponent("tokscale-failure")
            try "#!/bin/sh\nprintf 'fixture failure' >&2\nexit 7\n".write(to: failureScript, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failureScript.path)
            do {
                _ = try TokscaleLiveTileDataSource(executableURL: failureScript).collect()
                expect(false, "non-zero Tokscale exit is a collection failure")
            } catch let error as TokscaleCollectionError {
                if case .commandFailed(7, _) = error {
                    expect(true, "non-zero Tokscale exit is reported")
                } else {
                    expect(false, "non-zero Tokscale exit is reported")
                }
            }

            let hangingScript = directory.appendingPathComponent("tokscale-hanging")
            try "#!/bin/sh\nexec /bin/sleep 5\n".write(to: hangingScript, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hangingScript.path)
            do {
                _ = try TokscaleLiveTileDataSource(executableURL: hangingScript, timeout: 1).collect()
                expect(false, "Tokscale subprocess has a finite execution timeout")
            } catch TokscaleCollectionError.timedOut {
                expect(true, "Tokscale subprocess is terminated at its execution timeout")
            }

            let missingHome = directory.appendingPathComponent("empty-home", isDirectory: true)
            try FileManager.default.createDirectory(at: missingHome, withIntermediateDirectories: true)
            let resolved = TokscaleExecutableResolver.resolve(environment: ["PATH": ""], homeDirectory: missingHome)
            expect(resolved == nil, "missing Tokscale dependency is detected without a fallback process")
        } catch {
            expect(false, "Tokscale process fixtures run: \(error)")
        }
    }

    @MainActor
    private static func testLiveTileMonitorDoesNotOverlapRefreshes() {
        let source = LiveTileConcurrencyProbe()
        let monitor = LiveTileMonitor(source: source, interval: 60)
        monitor.setEnabled(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        monitor.setEnabled(false)
        monitor.setEnabled(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        monitor.setEnabled(false)
        expect(source.callCount >= 1 && source.maximumConcurrentCalls == 1, "Live Tile refreshes never overlap across disable and re-enable")
    }

    @MainActor
    private static func testLiveTileImmediateRefreshCompletion() {
        let source = LiveTileConcurrencyProbe()
        let monitor = LiveTileMonitor(source: source, interval: 60)
        var refreshedValue: String?
        monitor.setEnabled(true)
        monitor.requestImmediateRefresh { payload in refreshedValue = payload?.value }
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        monitor.setEnabled(false)
        expect(refreshedValue == "1", "an immediate Live Tile refresh returns its fresh payload without waiting for the regular interval")
        expect(source.maximumConcurrentCalls == 1, "an immediate refresh cancels stale work without overlapping provider calls")
    }

    private static func testTokensTodayArtworkStateAndBlackBackground() {
        let renderer = TokensTodayArtworkRenderer()
        var freshState = LiveTileState.unavailable
        freshState.accept(LiveTilePayload(value: "12.4M", label: "tokens today"))
        var staleState = freshState
        staleState.markCollectionFailed()

        guard let fresh = renderer.render(freshState),
              let stale = renderer.render(staleState),
              let unavailable = renderer.render(.unavailable),
              let zero = renderer.render({ var state = LiveTileState.unavailable; state.accept(LiveTilePayload(value: "0", label: "tokens today")); return state }()),
              let corner = fresh.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB),
              let freshFingerprint = TokensTodayArtworkRenderer.fingerprint(of: fresh),
              let staleFingerprint = TokensTodayArtworkRenderer.fingerprint(of: stale),
              let unavailableFingerprint = TokensTodayArtworkRenderer.fingerprint(of: unavailable),
              let zeroFingerprint = TokensTodayArtworkRenderer.fingerprint(of: zero) else {
            expect(false, "render Tokens Today live, stale, unavailable, and zero states")
            return
        }
        expect(corner.redComponent == 0 && corner.greenComponent == 0 && corner.blueComponent == 0, "Tokens Today artwork has a pure black background")
        expect(freshFingerprint != staleFingerprint, "stale data has a distinct rendered appearance")
        expect(unavailableFingerprint != zeroFingerprint, "unavailable data looks different from legitimate zero usage")
        expect(TokensTodayArtworkRenderer.fingerprint(of: renderer.render(freshState)!) == freshFingerprint, "unchanged rendered content keeps the same fingerprint")
    }

    private static func testLiveTileRuntimeOverhead() {
        let renderer = UniversalLiveTileRenderer()
        var state = LiveTileState.unavailable
        state.accept(LiveTilePayload(value: "42%", label: "memory", status: .normal))
        let startedAt = ProcessInfo.processInfo.systemUptime
        var rendered = 0
        for _ in 0..<100 where renderer.render(state) != nil { rendered += 1 }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        expect(rendered == 100 && elapsed < 5, "100 tile frames render within a bounded review interval")
        print(String(format: "Live Tile render overhead: %.2f ms per 64 × 64 frame", elapsed * 10))
    }

    private static func testArtworkOrientationThroughJPEGPipeline() {
        guard let source = asymmetricArtworkFixture(),
              let previewBitmap = LCDArtworkPipeline.previewImage(from: source)
                .representations.compactMap({ $0 as? NSBitmapImageRep }).first else {
            expect(false, "asymmetric artwork passes through the N3 JPEG pipeline")
            return
        }

        expectColor(previewBitmap, x: 8, y: 8, red: true, green: false, blue: false, "software preview preserves canonical top-left")
        expectColor(previewBitmap, x: 55, y: 8, red: false, green: true, blue: false, "software preview preserves canonical top-right")
        expectColor(previewBitmap, x: 8, y: 55, red: false, green: false, blue: true, "software preview preserves canonical bottom-left")
        expectColor(previewBitmap, x: 55, y: 55, red: true, green: true, blue: false, "software preview preserves canonical bottom-right")
        expectN3DeviceOrientation(source, named: "asymmetric static artwork")

        let fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShortDock-orientation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let iconURL = fixtureDirectory.appendingPathComponent("asymmetric.png")
        guard (try? FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)) != nil,
              let png = source.representation(using: .png, properties: [:]),
              (try? png.write(to: iconURL, options: .atomic)) != nil,
              let configuredBitmap = KeyArtRenderer.makeBitmap(title: "", iconURL: iconURL),
              configuredBitmap.pixelsWide == 64,
              configuredBitmap.pixelsHigh == 64 else {
            expect(false, "configured artwork stays canonical until the shared device JPEG boundary")
            return
        }

        expectColor(configuredBitmap, x: 8, y: 8, red: true, green: false, blue: false, "configured renderer keeps canonical top-left for software preview")
        expectColor(configuredBitmap, x: 55, y: 8, red: false, green: true, blue: false, "configured renderer keeps canonical top-right for software preview")
        expectColor(configuredBitmap, x: 8, y: 55, red: false, green: false, blue: true, "configured renderer keeps canonical bottom-left for software preview")
        expectColor(configuredBitmap, x: 55, y: 55, red: true, green: true, blue: false, "configured renderer keeps canonical bottom-right for software preview")
        expectN3DeviceOrientation(configuredBitmap, named: "configured static artwork")

        let idleSnapshot = CoolifyRadarSnapshot(
            activeDeploymentCount: 0,
            unacknowledgedFailureCount: 0,
            unknownDeploymentCount: 0,
            recentSuccessUntil: nil,
            lastSuccessfulSync: Date(),
            health: .fresh
        )
        expect(CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: idleSnapshot) == nil, "Coolify idle fallback uses original configured canonical artwork")
        let idlePreview = LCDArtworkPipeline.previewImage(from: configuredBitmap)
        guard let idlePreviewBitmap = idlePreview.representations.compactMap({ $0 as? NSBitmapImageRep }).first else {
            expect(false, "Coolify idle preview and device output share one canonical source")
            return
        }
        expectColor(idlePreviewBitmap, x: 8, y: 8, red: true, green: false, blue: false, "Coolify idle software preview keeps canonical logo orientation")
        expectN3DeviceOrientation(configuredBitmap, named: "Coolify idle fallback")

        let deploying = CoolifyRadarSnapshot(
            activeDeploymentCount: 2,
            unacknowledgedFailureCount: 0,
            unknownDeploymentCount: 0,
            recentSuccessUntil: nil,
            lastSuccessfulSync: Date(),
            health: .fresh
        )
        let success = CoolifyRadarSnapshot(
            activeDeploymentCount: 0,
            unacknowledgedFailureCount: 0,
            unknownDeploymentCount: 0,
            recentSuccessUntil: Date().addingTimeInterval(5),
            lastSuccessfulSync: Date(),
            health: .fresh
        )
        let failed = CoolifyRadarSnapshot(
            activeDeploymentCount: 0,
            unacknowledgedFailureCount: 3,
            unknownDeploymentCount: 0,
            recentSuccessUntil: nil,
            lastSuccessfulSync: Date(),
            health: .fresh
        )
        let unavailable = CoolifyRadarSnapshot(
            activeDeploymentCount: 0,
            unacknowledgedFailureCount: 0,
            unknownDeploymentCount: 0,
            recentSuccessUntil: nil,
            lastSuccessfulSync: nil,
            health: .unavailable
        )
        let stale = CoolifyRadarSnapshot(
            activeDeploymentCount: 0,
            unacknowledgedFailureCount: 0,
            unknownDeploymentCount: 0,
            recentSuccessUntil: nil,
            lastSuccessfulSync: Date().addingTimeInterval(-120),
            health: .stale
        )
        let coolifyStates: [(String, CoolifyRadarSnapshot)] = [
            ("Coolify deploying", deploying),
            ("Coolify success", success),
            ("Coolify failed", failed),
            ("Coolify unavailable", unavailable),
            ("Coolify stale", stale),
        ]
        for (name, snapshot) in coolifyStates {
            if let bitmap = CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: snapshot) {
                expectN3DeviceOrientation(bitmap, named: name)
            } else {
                expect(false, "\(name) artwork reaches the common N3 rendering boundary")
            }
        }

        if let bitmap = AgentRadarRenderer.makeBitmap(frame: AgentRadarRenderer.benchmarkFrame) {
            expectN3DeviceOrientation(bitmap, named: "Agent Radar")
        } else {
            expect(false, "Agent Radar artwork reaches the common N3 rendering boundary")
        }

        var tokensState = LiveTileState.unavailable
        tokensState.accept(LiveTilePayload(value: "12.4M", label: "tokens today"))
        if let bitmap = TokensTodayArtworkRenderer().render(tokensState) {
            expectN3DeviceOrientation(bitmap, named: "Tokens Today")
        } else {
            expect(false, "Tokens Today artwork reaches the common N3 rendering boundary")
        }

        var systemState = LiveTileState.unavailable
        systemState.accept(LiveTilePayload(
            value: "system",
            label: "system stats",
            systemStats: SystemStatsMetrics(cpuPercent: 37, ramPercent: 81, ssdPercent: 96)
        ))
        if let bitmap = SystemStatsArtworkRenderer().render(systemState) {
            expectN3DeviceOrientation(bitmap, named: "System Stats")
        } else {
            expect(false, "System Stats artwork reaches the common N3 rendering boundary")
        }

        let networkMetrics = NetworkLiveMetrics(
            uploadBytesPerSecond: 125_000,
            downloadBytesPerSecond: 1_250_000,
            latencyMilliseconds: 38,
            connection: .connected,
            latencyFreshness: .current
        )
        var networkState = LiveTileState.unavailable
        networkState.accept(LiveTilePayload(value: "network", label: "network", network: networkMetrics))
        if let bitmap = NetworkLiveTileArtworkRenderer().render(networkState) {
            expectN3DeviceOrientation(bitmap, named: "Network")
        } else {
            expect(false, "Network artwork reaches the common N3 rendering boundary")
        }

        let spotifySnapshot = SpotifyNowPlayingSnapshot(
            state: .playing,
            trackID: "spotify:track:orientation-fixture",
            title: "Orientation fixture",
            artist: "Stage Two",
            album: "Asymmetric artwork",
            artworkURL: "fixture://orientation/asymmetric",
            artworkData: png
        )
        if let bitmap = SpotifyNowPlayingArtworkRenderer.render(spotifySnapshot) {
            expectN3DeviceOrientation(bitmap, named: "Spotify Now Playing")
            expectN3DeviceOrientation(bitmap, named: "Spotify transient rotary artwork")
        } else {
            expect(false, "Spotify and transient feedback artwork reach the common N3 rendering boundary")
        }

        if let bitmap = SystemVolumeFeedbackRenderer.makeBitmap(
            state: SystemVolumeFeedbackState(volumePercent: 42, isMuted: false)
        ) {
            expectN3DeviceOrientation(bitmap, named: "System Volume overlay")
        } else {
            expect(false, "System Volume artwork reaches the common N3 rendering boundary")
        }

        // Page switches and HID reconnects both rebuild the visible batch from
        // canonical bitmaps and serialize through the same DeviceController
        // JPEG boundary. These fixtures guard those replayed upload frames.
        expectN3DeviceOrientation(configuredBitmap, named: "page switch static upload")
        expectN3DeviceOrientation(
            CoolifyDeploymentRadarRenderer.makeBitmap(snapshot: failed) ?? configuredBitmap,
            named: "device reconnection restored upload"
        )
    }

    private static func expectN3DeviceOrientation(_ canonical: NSBitmapImageRep, named name: String) {
        guard canonical.pixelsWide == 64,
              canonical.pixelsHigh == 64,
              let jpeg = LCDArtworkPipeline.makeDeviceJPEG(from: canonical),
              let encoded = NSBitmapImageRep(data: jpeg) else {
            expect(false, "\(name) artwork produces a 64 × 64 N3 JPEG")
            return
        }

        // The N3 panel rotates the submitted raster counterclockwise. The
        // encoder must therefore rotate clockwise once; this coordinate map
        // detects quarter turns, mirrors, and a second application.
        var totalError = 0.0
        var samples = 0
        for y in stride(from: 4, through: 59, by: 3) {
            for x in stride(from: 4, through: 59, by: 3) {
                guard let expected = canonical.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let actual = encoded.colorAt(x: 63 - y, y: x)?.usingColorSpace(.deviceRGB) else { continue }
                totalError += abs(expected.redComponent - actual.redComponent)
                    + abs(expected.greenComponent - actual.greenComponent)
                    + abs(expected.blueComponent - actual.blueComponent)
                samples += 3
            }
        }
        let meanAbsoluteChannelError = samples == 0 ? 1 : totalError / Double(samples)
        expect(meanAbsoluteChannelError < 0.075, "\(name) preview artwork matches one hardware orientation correction (MAE \(String(format: "%.3f", meanAbsoluteChannelError)))")
        saveOrientationArtworkForReview(canonical, named: name)
    }

    private static func saveOrientationArtworkForReview(_ bitmap: NSBitmapImageRep, named name: String) {
        let filename = name.lowercased().replacingOccurrences(of: " ", with: "-") + ".png"
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/verification/artwork-orientation", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                expect(false, "\(name) canonical artwork exports for visual orientation review")
                return
            }
            try png.write(to: directory.appendingPathComponent(filename), options: .atomic)
        } catch {
            expect(false, "\(name) canonical artwork saves for visual orientation review: \(error)")
        }
    }

    private static func testAgentRadarJPEGPipelineOrientation() {
        guard let preview = AgentRadarRenderer.makeBitmap(frame: AgentRadarRenderer.benchmarkFrame),
              let jpeg = LCDArtworkPipeline.makeDeviceJPEG(from: preview),
              let decoded = NSBitmapImageRep(data: jpeg) else {
            expect(false, "asymmetric Agent Radar frame passes through the JPEG pipeline")
            return
        }

        let probes: [(String, (NSColor) -> Double)] = [
            ("running green", { Double($0.greenComponent - max($0.redComponent, $0.blueComponent)) }),
            ("completed blue", { Double($0.blueComponent - max($0.redComponent, $0.greenComponent)) }),
            ("attention amber", { Double(min($0.redComponent, $0.greenComponent) - $0.blueComponent) }),
            ("failed red", { Double($0.redComponent - max($0.greenComponent, $0.blueComponent)) }),
        ]
        for (name, score) in probes {
            guard let point = strongestPixel(in: preview, score: score),
                  let expected = preview.colorAt(x: point.x, y: point.y)?.usingColorSpace(.deviceRGB),
                  let actual = decoded.colorAt(x: preview.pixelsWide - 1 - point.y, y: point.x)?.usingColorSpace(.deviceRGB) else {
                expect(false, "find \(name) in the asymmetric preview")
                continue
            }
            let matches = abs(expected.redComponent - actual.redComponent) < 0.25
                && abs(expected.greenComponent - actual.greenComponent) < 0.25
                && abs(expected.blueComponent - actual.blueComponent) < 0.25
            expect(matches, "JPEG clockwise correction preserves the \(name) preview slot")
        }
    }

    @MainActor
    private static func testAgentRadarCurrentStateProjection() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShortDock-AgentRadar-checks-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let archiveURL = root.appendingPathComponent("AgentRadar.json")
        let store = AgentRadarStore(archiveURL: archiveURL)
        let workers = (0..<9).map { index in
            radarSource("worker-\(index)", state: .running, revision: "working-1")
        }
        let historicalFailures = (0..<3).map { index in
            radarSource("old-failure-\(index)", state: .failed, revision: "error-1")
        }
        let idleSessions = (0..<17).map { index in
            radarSource("idle-\(index)", state: .unknown)
        }

        store.apply(.snapshot(workers + historicalFailures + idleSessions))
        let beforeReconciliation = store.displayFrame()
        let priorDots = beforeReconciliation.slots.compactMap { $0 }
        expect(store.sessionCount == 29 && store.hiddenSessionCount == 20, "Agent Radar reproduces 29 tracked sessions with 20 hidden")
        expect(priorDots.filter { $0.state == .running }.count == 6, "three current failures displace three of nine workers before reconciliation")
        expect(priorDots.filter { $0.state == .failed }.count == 3, "current failures remain visible above working sessions")

        store.apply(.snapshot(workers + idleSessions))
        let reconciled = store.displayFrame()
        let reconciledDots = reconciled.slots.compactMap { $0 }
        expect(reconciledDots.count == 9 && reconciledDots.allSatisfy { $0.state == .running }, "nine working agents fill the radar after absent historical failures are reconciled")
        expect(store.hiddenSessionCount == 17, "non-actionable idle sessions remain behind the nine working agents")
        let recentlyCompleted = radarSource("recently-completed", state: .completed, revision: "done-1")
        store.apply(.snapshot(workers + idleSessions + [recentlyCompleted]))
        let workersAheadOfCompletion = store.displayFrame()
        expect(workersAheadOfCompletion.slots.compactMap { $0 }.allSatisfy { $0.state == .running }, "temporary completion feedback does not displace nine working agents")
        expect(store.hiddenSessionCount == 18, "completed feedback remains bounded and hidden behind nine working agents")
        let savedArchive = readAgentRadarArchive(at: archiveURL)
        expect(savedArchive?.history.filter { $0.state == .failed }.count == 3, "reconciled failure events remain in persistent history")
        expect(savedArchive?.sessions.contains { $0.state == .failed } == false, "historical failures are excluded from the current session projection")

        let legacyURL = root.appendingPathComponent("Legacy.json")
        let legacyID = "legacy-failure"
        let legacySession = AgentRadarSession(
            id: legacyID,
            state: .failed,
            kind: nil,
            signalID: "\(legacyID)|failed|status-old|",
            acknowledgedSignalID: nil,
            reviewedSignalID: nil,
            resolvedSignalID: nil,
            completedUntil: nil,
            changedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sourceIsLive: false,
            isRelevant: true,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_001)
        )
        guard let encodedLegacy = try? JSONEncoder().encode(AgentRadarArchive(sessions: [legacySession])),
              var legacyObject = (try? JSONSerialization.jsonObject(with: encodedLegacy)) as? [String: Any] else {
            expect(false, "legacy Agent Radar archive fixture encodes")
            return
        }
        legacyObject.removeValue(forKey: "history")
        guard let legacyData = try? JSONSerialization.data(withJSONObject: legacyObject) else {
            expect(false, "legacy Agent Radar archive fixture removes the new history field")
            return
        }
        try? legacyData.write(to: legacyURL, options: .atomic)
        let migrated = AgentRadarStore(archiveURL: legacyURL)
        expect(migrated.displayFrame().isEmpty, "an archived legacy failure waits for authoritative state before taking a slot")
        migrated.apply(.snapshot([radarSource("legacy-session-now-working", state: .running, revision: "working-1")]))
        expect(readAgentRadarArchive(at: legacyURL)?.history.contains { $0.sessionID == legacyID && $0.state == .failed } == true, "legacy failure records migrate into independent persistent history")

        let recoveryURL = root.appendingPathComponent("Recovery.json")
        let recovery = AgentRadarStore(archiveURL: recoveryURL)
        let recoveredID = "recovered-session"
        recovery.apply(.snapshot([radarSource(recoveredID, state: .failed, revision: "error-1")]))
        expect(recovery.displayFrame().slots.compactMap { $0 }.contains { $0.sessionID == recoveredID && $0.state == .failed }, "a current failed session is visible")
        recovery.apply(.event(.upsert(radarSource(recoveredID, state: .running, revision: "working-2"))))
        expect(recovery.displayFrame().slots.compactMap { $0 }.contains { $0.sessionID == recoveredID && $0.state == .running }, "a recovered session immediately projects its current working state")
        expect(readAgentRadarArchive(at: recoveryURL)?.history.map(\.state).contains(.failed) == true, "recovery keeps the earlier failure in independent history")

        let concurrencyURL = root.appendingPathComponent("Concurrency.json")
        let concurrency = AgentRadarStore(archiveURL: concurrencyURL)
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let concurrentWorkers = (0..<12).map { index in
            radarSource("parallel-\(String(format: "%02d", index))", state: .running, revision: "working-1", changedAt: timestamp)
        }
        concurrency.apply(.snapshot(concurrentWorkers))
        let initialConcurrentFrame = concurrency.displayFrame()
        let initialConcurrentIDs = initialConcurrentFrame.slots.compactMap { $0 }.map(\.sessionID)
        expect(initialConcurrentIDs.count == 9 && Set(initialConcurrentIDs).count == 9, "more than nine concurrent agents produce nine distinct visible dots")
        expect(concurrency.hiddenSessionCount == 3, "agents beyond nine are counted as hidden")
        let stablePrefix = Array(initialConcurrentFrame.slots.prefix(7).compactMap { $0?.sessionID })

        let failedID = "parallel-failure"
        let blockedID = "parallel-blocked"
        concurrency.apply(.event(.upsert(radarSource(failedID, state: .failed, revision: "error-1", changedAt: timestamp))))
        concurrency.apply(.event(.upsert(radarSource(blockedID, state: .attention, revision: "blocked-1", kind: "permission", changedAt: timestamp))))
        let actionableFrame = concurrency.displayFrame()
        let actionableDots = actionableFrame.slots.compactMap { $0 }
        expect(actionableDots.contains { $0.sessionID == failedID && $0.state == .failed }, "a current failed session stays visible with more than nine active agents")
        expect(actionableDots.contains { $0.sessionID == blockedID && $0.state == .attention }, "a current blocked session stays visible with more than nine active agents")
        expect(actionableDots.filter { $0.state == .running }.count == 7, "active failures displace only the lowest-priority working sessions")
        expect(Array(actionableFrame.slots.prefix(7).compactMap { $0?.sessionID }) == stablePrefix, "existing visible sessions keep their slot positions when actionable sessions arrive")
        concurrency.acknowledgeVisibleActionable(in: actionableFrame)
        expect(concurrency.displayFrame().slots.compactMap { $0 }.filter { $0.sessionID == failedID || $0.sessionID == blockedID }.allSatisfy(\.acknowledged), "visible blocked and failed sessions accept acknowledgement")
        concurrency.resolveVisibleFailures(in: concurrency.displayFrame())
        expect(concurrency.displayFrame().slots.compactMap { $0 }.contains { $0.sessionID == failedID } == false, "a resolved current failure leaves the active projection")
        concurrency.apply(.event(.removed(sessionID: blockedID)))
        expect(concurrency.displayFrame().slots.compactMap { $0 }.contains { $0.sessionID == blockedID } == false, "a removed blocked session leaves the active projection")

        let staleURL = root.appendingPathComponent("Stale.json")
        let stale = AgentRadarStore(archiveURL: staleURL)
        let staleFailure = radarSource("stale-failure", state: .failed, revision: "error-1")
        stale.apply(.snapshot([staleFailure]))
        stale.apply(.availability(connected: false))
        expect(stale.displayFrame().isEmpty, "a disconnected provider does not leave stale failures in active slots")
        stale.apply(.snapshot([staleFailure]))
        expect(stale.displayFrame().slots.compactMap { $0 }.contains { $0.state == .failed }, "a reconnect snapshot restores a still-current failure")
        stale.apply(.event(.removed(sessionID: staleFailure.id)))
        expect(stale.displayFrame().isEmpty, "a removed failure no longer occupies a radar slot")
        expect(readAgentRadarArchive(at: staleURL)?.history.contains { $0.state == .failed } == true, "removed failures remain available in persistent history")

        let completionURL = root.appendingPathComponent("Completion.json")
        let completion = AgentRadarStore(archiveURL: completionURL)
        let completedID = "recent-completion"
        let completed = radarSource(completedID, state: .completed, revision: "done-1")
        completion.apply(.snapshot([completed]))
        expect(completion.displayFrame().slots.compactMap { $0 }.contains { $0.state == .completed }, "recent completions receive temporary feedback")
        completion.apply(.snapshot([]))
        expect(completion.displayFrame().slots.compactMap { $0 }.contains { $0.state == .completed }, "completion feedback survives a missing terminal until its retention expires")
        completion.apply(.event(.removed(sessionID: completedID)))
        expect(completion.displayFrame().isEmpty, "an explicitly removed completion no longer occupies a radar slot")
        let expiredURL = root.appendingPathComponent("Expired.json")
        let expired = AgentRadarStore(archiveURL: expiredURL)
        expired.apply(.snapshot([radarSource("expired-completion", state: .completed, revision: "done-old", changedAt: Date().addingTimeInterval(-16 * 60))]))
        expect(expired.displayFrame().isEmpty, "expired completion feedback no longer occupies a radar slot")
        expect(readAgentRadarArchive(at: expiredURL)?.history.contains { $0.state == .completed } == true, "expired completion history remains independent from display feedback")
    }

    private static func radarSource(
        _ id: String,
        state: AgentRadarState,
        revision: String? = nil,
        kind: String? = nil,
        changedAt: Date? = Date(),
        isLive: Bool = true,
        isRelevant: Bool = true
    ) -> AgentRadarSourceSession {
        AgentRadarSourceSession(
            id: id,
            state: state,
            kind: kind,
            revision: revision,
            changedAt: changedAt,
            isLive: isLive,
            isRelevant: isRelevant
        )
    }

    private static func readAgentRadarArchive(at url: URL) -> AgentRadarArchive? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AgentRadarArchive.self, from: data)
    }

    private static func strongestPixel(
        in bitmap: NSBitmapImageRep,
        score: (NSColor) -> Double
    ) -> (x: Int, y: Int)? {
        var strongest: (x: Int, y: Int, score: Double)?
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let value = score(color)
                if strongest == nil || value > strongest!.score {
                    strongest = (x, y, value)
                }
            }
        }
        guard let strongest, strongest.score > 0.1 else { return nil }
        return (strongest.x, strongest.y)
    }

    private static func asymmetricArtworkFixture() -> NSBitmapImageRep? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 64,
            pixelsHigh: 64,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        for y in 0..<64 {
            for x in 0..<64 {
                let color: NSColor
                switch (x < 20, y < 20) {
                case (true, true): color = NSColor(calibratedRed: 1, green: 0, blue: 0, alpha: 1)
                case (false, true): color = NSColor(calibratedRed: 0, green: 1, blue: 0, alpha: 1)
                case (true, false): color = NSColor(calibratedRed: 0, green: 0, blue: 1, alpha: 1)
                case (false, false): color = NSColor(calibratedRed: 1, green: 1, blue: 0, alpha: 1)
                }
                bitmap.setColor(color, atX: x, y: y)
            }
        }
        return bitmap
    }

    private static func expectColor(
        _ bitmap: NSBitmapImageRep,
        x: Int,
        y: Int,
        red: Bool,
        green: Bool,
        blue: Bool,
        _ label: String
    ) {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
            expect(false, label)
            return
        }
        let matches = (color.redComponent > 0.7) == red
            && (color.greenComponent > 0.7) == green
            && (color.blueComponent > 0.7) == blue
        if !matches {
            fputs("\(label): sampled RGB \(color.redComponent),\(color.greenComponent),\(color.blueComponent)\n", stderr)
        }
        expect(matches, label)
    }

    private static func testHIDInputParser() {
        let down = HIDInputParser.parse(report(code: 3, state: 1))
        expect(down == HIDInputEvent(controlID: "key3", isDown: true, label: "Key 3 pressed"), "LCD key down")

        let up = HIDInputParser.parse(report(code: 3, state: 0))
        expect(up == HIDInputEvent(controlID: "key3", isDown: false, label: "Key 3 released"), "LCD key up")

        let bottom = HIDInputParser.parse(report(code: 0x30, state: 0))
        expect(bottom?.controlID == "button8" && bottom?.isDown == true, "release-only lower button mapping")
        expect(HIDInputParser.parse(report(code: 0x25, state: 0))?.controlID == "button7", "B7 input code")
        expect(HIDInputParser.parse(report(code: 0x31, state: 0))?.controlID == "button9", "B9 input code")

        let knobPress = HIDInputParser.parse(report(code: 0x35, state: 0))
        expect(knobPress?.controlID == "knob2Press" && knobPress?.isDown == false, "encoder press release edge")

        let rotation = HIDInputParser.parse(report(code: 0x61, state: 0))
        expect(rotation?.controlID == "knob3CW" && rotation?.isDown == true, "encoder clockwise detent")

        let rotaryMappings: [(UInt8, String)] = [
            (0x90, "knob1CCW"), (0x33, "knob1Press"), (0x91, "knob1CW"),
            (0x50, "knob2CCW"), (0x35, "knob2Press"), (0x51, "knob2CW"),
            (0x60, "knob3CCW"), (0x34, "knob3Press"), (0x61, "knob3CW"),
        ]
        for (code, expectedControl) in rotaryMappings {
            let parsed = HIDInputParser.parse(report(code: code, state: 1))
            expect(parsed?.controlID == expectedControl, "raw rotary code 0x\(String(code, radix: 16)) maps to \(expectedControl)")
        }
        for (code, expectedControl) in [(UInt8(0x33), "knob1Press"), (0x35, "knob2Press"), (0x34, "knob3Press")] {
            let released = HIDInputParser.parse(report(code: code, state: 0))
            expect(released?.controlID == expectedControl && released?.isDown == false, "\(expectedControl) release is captured without dispatching a second press")
        }

        expect(HIDInputParser.parse(Array(repeating: 0, count: 11)) == nil, "reject non-ACK report")
        expect(HIDInputParser.parse([0x41, 0x43, 0x4B]) == nil, "reject short report")
    }

    private static func testShellExitAndTimeout() {
        let successful = awaitResult(command: "exit 0", timeout: 5)
        expect(successful == .exited(0), "successful shell command")

        let failed = awaitResult(command: "exit 7", timeout: 5)
        expect(failed == .exited(7), "non-zero shell exit status")

        let start = DispatchTime.now().uptimeNanoseconds
        let timedOut = awaitResult(command: "sleep 5", timeout: 1)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
        expect(timedOut == .timedOut, "shell timeout result")
        expect(elapsed < 3, "shell timeout is bounded")
    }

    private static func testShellCancellationAndConcurrency() {
        let runner = ShellCommandRunner()
        let box = ResultBox()
        let finished = DispatchSemaphore(value: 0)
        expect(runner.start(command: "sleep 10", timeout: 30) { result in
            box.put(result)
            finished.signal()
        }, "start long command")

        expect(!runner.start(command: "exit 0", timeout: 5) { _ in }, "reject overlapping shell command")
        expect(runner.cancelCurrent(), "request shell cancellation")
        expect(finished.wait(timeout: .now() + 3) == .success, "cancelled command completes promptly")
        expect(box.value == .cancelled, "cancelled shell result")
    }

    private static func testCancellationStopsDescendant() {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("shortdock-stage2-child-\(UUID().uuidString).txt")
        let runner = ShellCommandRunner()
        let box = ResultBox()
        let finished = DispatchSemaphore(value: 0)
        let command = "(sleep 2; echo alive > \(marker.path)) & wait"
        expect(runner.start(command: command, timeout: 30) { result in
            box.put(result)
            finished.signal()
        }, "start parent and child command")
        usleep(150_000)
        expect(runner.cancelCurrent(), "cancel parent and child command")
        expect(finished.wait(timeout: .now() + 3) == .success, "parent and child command completes promptly")
        expect(box.value == .cancelled, "parent and child command reports cancellation")
        usleep(2_200_000)
        let childSurvived = FileManager.default.fileExists(atPath: marker.path)
        try? FileManager.default.removeItem(at: marker)
        expect(!childSurvived, "cancellation stops shell descendants")
    }

    private static func awaitResult(command: String, timeout: TimeInterval) -> ShellCommandResult? {
        let runner = ShellCommandRunner()
        let box = ResultBox()
        let finished = DispatchSemaphore(value: 0)
        guard runner.start(command: command, timeout: timeout, completion: { result in
            box.put(result)
            finished.signal()
        }) else { return nil }
        guard finished.wait(timeout: .now() + 8) == .success else { return nil }
        return box.value
    }

    private static func report(code: UInt8, state: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[0] = 0x41
        bytes[1] = 0x43
        bytes[2] = 0x4B
        bytes[9] = code
        bytes[10] = state
        return bytes
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
        guard condition() else {
            fputs("FAILED: \(label)\n", stderr)
            exit(1)
        }
    }
}
