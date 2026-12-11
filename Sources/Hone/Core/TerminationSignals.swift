import AppKit

/// SIGTERM and SIGINT quit Hone the way the menu does, so `applicationWillTerminate` runs and
/// puts the key mapping and the system's hotkeys back. Left alone they end the process on
/// the spot, and with a block on that is a keyboard stuck swapped.
@MainActor
enum TerminationSignals {
    private static var sources: [DispatchSourceSignal] = []

    static func install() {
        guard sources.isEmpty else { return }
        for number in [SIGTERM, SIGINT] {
            // The default action would win over the source otherwise. A handler that does
            // nothing, not `SIG_IGN`: ignored signals are inherited by the processes Hone
            // starts, and its watchdogs could then never be stopped with a SIGTERM.
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            sources.append(source)
        }
    }
}
