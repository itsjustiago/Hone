import Foundation
import SleepyKit

/// Opens Hone again if it dies in the middle of a block.
///
/// During a block Hone has the HID mapping swapped and the system's own hotkeys off. Both
/// outlive the process, and a Hone that is killed (Force Quit, a crash, a SIGKILL) can't put
/// them back, so the keyboard stays wrong until something opens Hone. This is a small detached
/// `sh` (the machinery of the Sleepy watchdog) that exists only while there is something to
/// put back: when Hone's PID is gone it opens the app, and the launch's `recover()` does the
/// rest. A quit the normal way stops it first (`SecureInputFallback.shutDown`).
@MainActor
final class SecureInputWatchdog {
    /// Starts and stops the `sh`; tests pass their own, nothing there opens anything.
    struct Launcher {
        var spawn: (_ script: String, _ hostPID: pid_t, _ marker: String, _ arguments: [String]) -> pid_t?
        var terminate: (_ pid: pid_t, _ marker: String) -> Void
        var isRunning: (pid_t) -> Bool

        static let system = Launcher(
            spawn: { CrashWatchdog.spawn(script: $0, hostPID: $1, marker: $2, extraArguments: $3) },
            terminate: { CrashWatchdog.terminate(pid: $0, marker: $1) },
            isRunning: { kill($0, 0) == 0 })
    }

    /// In `$0` of the `sh`, which is how the one that is ours is told apart.
    static let marker = "hone-secure-input-watchdog"

    /// No second reopen within this many seconds, so a Hone that dies on launch can't loop.
    static let reopenGuard = 60

    /// What is run to open the app, and the name of the process to look for.
    static let opener = "/usr/bin/open"
    static let processName = "Hone"

    /// `$1` Hone's PID, `$2` the app, `$3` the file that dates the last reopen, `$4` the
    /// command that opens it, `$5` the name of Hone's process. All arguments, nothing is
    /// pasted into the script.
    ///
    /// It must not carry `Hone.app/Contents/MacOS/Hone` anywhere: the pattern other tools use
    /// to find Hone's own process would take it too.
    static let script = """
        host=$1; app=$2; stamp=$3; opener=$4; name=$5
        while kill -0 "$host" 2>/dev/null; do sleep 1; done
        sleep 1
        /usr/bin/pgrep -x -U "$(/usr/bin/id -u)" "$name" >/dev/null 2>&1 && exit 0
        now=$(/bin/date +%s)
        last=$(/usr/bin/stat -f %m "$stamp" 2>/dev/null || echo 0)
        [ $((now - last)) -lt \(reopenGuard) ] && exit 0
        /usr/bin/touch "$stamp"
        exec "$opener" "$app"
        """

    private let launcher: Launcher
    private let hostPID: pid_t
    /// `nil` when Hone isn't running from an app (tests, `swift run`): nothing to reopen.
    private let appPath: String?
    private let stamp: String
    private var pid: pid_t?

    static let shared = SecureInputWatchdog(launcher: .system, hostPID: getpid(),
                                            bundlePath: Bundle.main.bundlePath)

    init(launcher: Launcher, hostPID: pid_t, bundlePath: String,
         stamp: String = NSTemporaryDirectory() + "hone-secure-input-reopened") {
        self.launcher = launcher
        self.hostPID = hostPID
        appPath = bundlePath.hasSuffix(".app") ? bundlePath : nil
        self.stamp = stamp
    }

    /// There is something to put back, or there isn't.
    func update(needed: Bool) {
        needed ? start() : stop()
    }

    func stop() {
        guard let pid else { return }
        self.pid = nil
        launcher.terminate(pid, Self.marker)
    }

    private func start() {
        guard let appPath else { return }
        if let pid, launcher.isRunning(pid) { return }
        pid = launcher.spawn(Self.script, hostPID, Self.marker,
                             [appPath, stamp, Self.opener, Self.processName])
    }
}
