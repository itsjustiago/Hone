import XCTest
@testable import Hone

/// The decisions of the watchdog that reopens Hone when it dies in the middle of a block, and
/// the `sh` it runs. Nothing here opens an app: the launcher is a fake, and the script's
/// "opener" is a script of the test's own that writes down what it was given.
@MainActor
final class SecureInputWatchdogTests: XCTestCase {
    private final class FakeLauncher {
        var spawned: [(script: String, host: pid_t, marker: String, arguments: [String])] = []
        var terminated: [(pid: pid_t, marker: String)] = []
        var running: Set<pid_t> = []
        var nextPID: pid_t = 900
        var refuses = false

        var launcher: SecureInputWatchdog.Launcher {
            .init(spawn: { script, host, marker, arguments in
                self.spawned.append((script, host, marker, arguments))
                guard !self.refuses else { return nil }
                self.nextPID += 1
                self.running.insert(self.nextPID)
                return self.nextPID
            }, terminate: { pid, marker in
                self.terminated.append((pid, marker))
                self.running.remove(pid)
            }, isRunning: { self.running.contains($0) })
        }
    }

    private let fake = FakeLauncher()

    private func watchdog(bundle: String = "/Applications/Hone.app") -> SecureInputWatchdog {
        SecureInputWatchdog(launcher: fake.launcher, hostPID: 4321, bundlePath: bundle, stamp: "/tmp/stamp")
    }

    // MARK: Decisions

    func testItStartsOnceWithTheAppAndTheHostAsArguments() {
        let dog = watchdog()
        dog.update(needed: true)
        dog.update(needed: true)
        XCTAssertEqual(fake.spawned.count, 1, "already running: not a second one")
        XCTAssertEqual(fake.spawned.first?.host, 4321)
        XCTAssertEqual(fake.spawned.first?.marker, SecureInputWatchdog.marker)
        XCTAssertEqual(fake.spawned.first?.script, SecureInputWatchdog.script)
        XCTAssertEqual(fake.spawned.first?.arguments,
                       ["/Applications/Hone.app", "/tmp/stamp", "/usr/bin/open", "Hone"])
    }

    func testItStartsAgainIfItDied() {
        let dog = watchdog()
        dog.update(needed: true)
        fake.running = []
        dog.update(needed: true)
        XCTAssertEqual(fake.spawned.count, 2)
    }

    func testItStopsWhenThereIsNothingToPutBack() {
        let dog = watchdog()
        dog.update(needed: true)
        dog.update(needed: false)
        dog.update(needed: false)
        XCTAssertEqual(fake.terminated.count, 1)
        XCTAssertEqual(fake.terminated.first?.pid, 901)
        XCTAssertEqual(fake.terminated.first?.marker, SecureInputWatchdog.marker)
        dog.update(needed: true)
        XCTAssertEqual(fake.spawned.count, 2, "and it can be needed again")
    }

    func testStoppingWithoutStartingDoesNothing() {
        let dog = watchdog()
        dog.stop()
        dog.update(needed: false)
        XCTAssertTrue(fake.terminated.isEmpty)
    }

    func testAHoneThatIsNotAnAppHasNothingToReopen() {
        for path in ["/tmp/.build/debug", "/usr/local/bin", ""] {
            let dog = watchdog(bundle: path)
            dog.update(needed: true)
            dog.update(needed: false)
        }
        XCTAssertTrue(fake.spawned.isEmpty)
        XCTAssertTrue(fake.terminated.isEmpty)
    }

    func testAStartThatFailedHasNothingToStop() {
        fake.refuses = true
        let dog = watchdog()
        dog.update(needed: true)
        dog.update(needed: false)
        XCTAssertTrue(fake.terminated.isEmpty)
    }

    // MARK: The script

    func testTheScriptCannotBeMistakenForHone() {
        let script = SecureInputWatchdog.script
        XCTAssertFalse(script.contains("Hone.app/Contents/MacOS/Hone"))
        XCTAssertFalse(script.contains("Contents/MacOS"))
        XCTAssertFalse(SecureInputWatchdog.marker.contains("Contents/MacOS"))
        // Nothing is pasted into it: the app, the opener and the name only come as arguments.
        XCTAssertFalse(script.contains("/usr/bin/open"))
        XCTAssertFalse(script.contains("/Applications"))
    }

    func testTheScriptIsValidShell() throws {
        let status = try run("/bin/sh", ["-n", "-c", SecureInputWatchdog.script])
        XCTAssertEqual(status, 0)
    }

    // MARK: The script, run

    private var scratch: URL!
    private var launched: [Process] = []

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("hone-watchdog-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        // Only what this test started, by its own PID.
        for process in launched where process.isRunning { process.terminate() }
        launched = []
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    @discardableResult
    private func run(_ path: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        launched.append(process)
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The opener of these tests: writes each argument it is given on a line.
    private func makeOpener(into file: URL) throws -> String {
        let opener = scratch.appendingPathComponent("opener")
        let body = "#!/bin/sh\nprintf '%s\\n' \"$@\" >> '\(file.path)'\n"
        try body.write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        return opener.path
    }

    /// A stand-in for Hone: a process of its own that lives `seconds`, under a name of its own
    /// (a link to `sleep`) when it is to be found by name.
    private func makeProcess(named name: String? = nil, seconds: Int) throws -> Process {
        var path = "/bin/sleep"
        if let name {
            let link = scratch.appendingPathComponent(name)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/bin/sleep")
            path = link.path
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["\(seconds)"]
        try process.run()
        launched.append(process)
        return process
    }

    private struct Scenario {
        let host: Process
        let script: Process
        let opened: URL
        let stamp: URL
    }

    /// Starts the real script against a fake Hone that dies after `seconds`.
    private func start(app: String = "/Applications/Hone Test.app", name: String,
                       stampAge: TimeInterval?, seconds: Int = 2) throws -> Scenario {
        let id = UUID().uuidString.prefix(6)
        let opened = scratch.appendingPathComponent("opened-\(id)")
        let stamp = scratch.appendingPathComponent("stamp-\(id)")
        if let stampAge {
            try Data().write(to: stamp)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -stampAge)],
                                                  ofItemAtPath: stamp.path)
        }
        let host = try makeProcess(seconds: seconds)
        let script = Process()
        script.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The same shape CrashWatchdog gives it: `sh -c script marker hostPID extra...`.
        script.arguments = ["-c", SecureInputWatchdog.script, SecureInputWatchdog.marker,
                            "\(host.processIdentifier)", app, stamp.path, try makeOpener(into: opened), name]
        try script.run()
        launched.append(script)
        return Scenario(host: host, script: script, opened: opened, stamp: stamp)
    }

    private func opened(_ scenario: Scenario) -> [String] {
        ((try? String(contentsOf: scenario.opened, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    private func finish(_ scenarios: [Scenario]) {
        for scenario in scenarios { scenario.script.waitUntilExit() }
    }

    private func absentName() -> String { "hnt" + UUID().uuidString.prefix(8).lowercased() }

    func testTheScriptOpensTheAppOnlyAfterHoneIsGone() throws {
        let scenario = try start(name: absentName(), stampAge: nil, seconds: 3)
        Thread.sleep(forTimeInterval: 1.6) // longer than what the script itself sleeps
        XCTAssertTrue(scenario.host.isRunning)
        XCTAssertTrue(scenario.script.isRunning, "it is waiting")
        XCTAssertEqual(opened(scenario), [], "Hone is still there: nothing is opened")

        finish([scenario])
        XCTAssertEqual(opened(scenario), ["/Applications/Hone Test.app"])
        XCTAssertEqual(scenario.script.terminationStatus, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: scenario.stamp.path), "dated for the next one")
    }

    func testTheScriptDoesNotOpenAnotherHoneOverTheOneThatIsAlreadyThere() throws {
        let name = absentName()
        let other = try makeProcess(named: name, seconds: 30)
        let scenario = try start(name: name, stampAge: nil)
        finish([scenario])
        XCTAssertTrue(other.isRunning)
        XCTAssertEqual(opened(scenario), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: scenario.stamp.path))
    }

    func testTheScriptDoesNotOpenTwiceInAMinute() throws {
        let recent = try start(name: absentName(), stampAge: 5)
        let old = try start(name: absentName(), stampAge: 120)
        finish([recent, old])
        XCTAssertEqual(opened(recent), [], "it died again right after the last reopen")
        XCTAssertEqual(opened(old), ["/Applications/Hone Test.app"])
    }

    func testTheScriptTakesThePathAsAnArgumentAndNothingMore() throws {
        let nasty = "/tmp/a b/$(touch \(scratch.path)/pwned)`x`'\";.app"
        let scenario = try start(app: nasty, name: absentName(), stampAge: nil)
        finish([scenario])
        XCTAssertEqual(opened(scenario), [nasty])
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.appendingPathComponent("pwned").path))
    }
}
