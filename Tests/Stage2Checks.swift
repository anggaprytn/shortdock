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

    private static func testHIDInputParser() {
        let down = HIDInputParser.parse(report(code: 3, state: 1))
        expect(down == HIDInputEvent(controlID: "key3", isDown: true, label: "Key 3 pressed"), "LCD key down")

        let up = HIDInputParser.parse(report(code: 3, state: 0))
        expect(up == HIDInputEvent(controlID: "key3", isDown: false, label: "Key 3 released"), "LCD key up")

        let bottom = HIDInputParser.parse(report(code: 0x30, state: 0))
        expect(bottom?.controlID == "button8" && bottom?.isDown == true, "release-only lower button mapping")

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
