import Foundation

/// Opens a bar again after it crashes or is force quit. Each bar starts a helper, StableBar's own binary, that waits on a
/// pipe only the bar writes to. A bar that ends on purpose says so on the pipe first, so a pipe that closes without a
/// word means the bar ended some other way.
enum CrashRelaunch {
    /// A bar that ends this soon after opening stays closed, so a crash at launch doesn't repeat.
    static let minimumRun: Duration = .seconds(60)
    nonisolated(unsafe) private static var toHelper: Int32 = -1

    /// Starts the helper for the bar of `configuration`. Quitting, `kill`, Control-C and closing its Terminal window end
    /// the bar on purpose; a crash and a force quit don't.
    static func start(configuration: URL) {
        var ends: [Int32] = [0, 0]
        // Run outside an app, as from a build folder, it has no app to open again.
        guard Bundle.main.bundleURL.pathExtension == "app", let executable = Bundle.main.executablePath, pipe(&ends) == 0 else { return }
        // A script the bar runs mustn't keep the pipe open once the bar is gone, and writing to a helper that's gone
        // mustn't end the bar.
        _ = fcntl(ends[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(ends[1], F_SETNOSIGPIPE, 1)
        try? spawnDetached(executable, arguments: ["--config", configuration.path, "--relaunch-after-crash"], input: ends[0])
        close(ends[0])
        toHelper = ends[1]
        for signal in [SIGTERM, SIGINT, SIGHUP] {
            Darwin.signal(signal) { signal in
                CrashRelaunch.quitting()
                Darwin.signal(signal, SIG_DFL)
                raise(signal)
            }
        }
    }

    /// Tells the helper the bar ends on purpose.
    static func quitting() {
        var quit = UInt8(ascii: "q")
        _ = write(toHelper, &quit, 1)
    }

    /// Run by the helper: waits until the bar ends, and tells whether it ended without saying so after running long
    /// enough to open again.
    static func barEndedUnexpectedly() -> Bool {
        let started = ContinuousClock.now
        let said = FileHandle.standardInput.readDataToEndOfFile()
        return said.isEmpty && ContinuousClock.now - started >= minimumRun
    }

    static func reopen(configuration: URL) async {
        _ = try? await runCommand("/usr/bin/open", arguments: ["-n", Bundle.main.bundlePath, "--args", "--config", configuration.path],
                                  timeout: 15)
    }
}
