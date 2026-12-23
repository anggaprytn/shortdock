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

@main
struct Stage2Checks {
    static func main() {
        testHIDInputParser()
        testLegacyControlDecoding()
        testThreePageProfileMigration()
        testPageSpecificAndGlobalControls()
        testPageTransitionSafety()
        testBlankLCDArtwork()
        testAgentRadarJPEGPipelineOrientation()
        testArtworkOrientationThroughJPEGPipeline()
        testShellExitAndTimeout()
        testShellCancellationAndConcurrency()
        testCancellationStopsDescendant()
        print("Stage 2 checks passed")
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
            "key1":{"id":"key1","title":"Build","action":"shellCommand","shellCommand":"make","iconFilename":"build.png"},
            "key6":{"id":"key6","title":"Deploy","action":"shortcut","shortcut":"⌘D"},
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
        expect(transitions.isReady(for: activeSlot), "dynamic art for current profile/page/key is eligible")
        expect(!transitions.isReady(for: inactiveSlot), "inactive page dynamic art cannot overwrite visible artwork")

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
    }

    private static func testBlankLCDArtwork() {
        guard let bitmap = KeyArtRenderer.makeBlankBitmap(),
              let color = bitmap.colorAt(x: 32, y: 32)?.usingColorSpace(.deviceRGB) else {
            expect(false, "render an empty LCD key")
            return
        }
        expect(color.redComponent == 0 && color.greenComponent == 0 && color.blueComponent == 0, "empty LCD artwork is pure black")
    }

    private static func testArtworkOrientationThroughJPEGPipeline() {
        guard let source = asymmetricArtworkFixture(),
              let radarJPEG = LCDArtworkPipeline.makeDeviceJPEG(from: source, sourceKind: .agentRadar),
              let radarDecoded = NSBitmapImageRep(data: radarJPEG) else {
            expect(false, "asymmetric artwork passes through the N3 JPEG pipeline")
            return
        }

        // The panel rotates the dynamic output counterclockwise. The JPEG
        // raster therefore needs the inverse clockwise corner order.
        expectColor(radarDecoded, x: 8, y: 8, red: false, green: false, blue: true, "Agent Radar clockwise correction moves blue to top-left")
        expectColor(radarDecoded, x: 55, y: 8, red: true, green: false, blue: false, "Agent Radar clockwise correction moves red to top-right")
        expectColor(radarDecoded, x: 8, y: 55, red: true, green: true, blue: false, "Agent Radar clockwise correction moves yellow to bottom-left")
        expectColor(radarDecoded, x: 55, y: 55, red: false, green: true, blue: false, "Agent Radar clockwise correction moves green to bottom-right")

        let fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShortDock-orientation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let iconURL = fixtureDirectory.appendingPathComponent("asymmetric.png")
        guard (try? FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)) != nil,
              let png = source.representation(using: .png, properties: [:]),
              (try? png.write(to: iconURL, options: .atomic)) != nil,
              let configuredBitmap = KeyArtRenderer.makeBitmap(title: "", iconURL: iconURL),
              let configuredJPEG = LCDArtworkPipeline.makeDeviceJPEG(from: configuredBitmap, sourceKind: .configured),
              let configuredDecoded = NSBitmapImageRep(data: configuredJPEG) else {
            expect(false, "configured artwork passes through family transform, adapter correction, and JPEG")
            return
        }

        // Preserve the existing configured-art path: its family renderer and
        // N3 adapter correction still map the asymmetric source this way.
        expectColor(configuredDecoded, x: 8, y: 8, red: false, green: false, blue: true, "configured top-left follows N3 orientation")
        expectColor(configuredDecoded, x: 55, y: 8, red: true, green: false, blue: false, "configured top-right follows N3 orientation")
        expectColor(configuredDecoded, x: 8, y: 55, red: true, green: true, blue: false, "configured bottom-left follows N3 orientation")
        expectColor(configuredDecoded, x: 55, y: 55, red: false, green: true, blue: false, "configured bottom-right follows N3 orientation")
    }

    private static func testAgentRadarJPEGPipelineOrientation() {
        guard let preview = AgentRadarRenderer.makeBitmap(frame: AgentRadarRenderer.benchmarkFrame),
              let jpeg = LCDArtworkPipeline.makeDeviceJPEG(from: preview, sourceKind: .agentRadar),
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
