import AppKit

/// Turns `kill`, Control-C and a closing Terminal window into an ordinary quit, which stops the commands the bar runs.
/// They run in process groups of their own, so a signal that ends the bar doesn't reach them.
@MainActor
final class QuitSignals {
    private var sources: [DispatchSourceSignal] = []

    /// Calls `quit` on the main queue for the first of `signals`, once. After it, another SIGTERM or SIGINT ends the
    /// process at once, so a bar whose main thread hangs can still be stopped without a force quit.
    init(_ signals: [Int32] = [SIGTERM, SIGINT, SIGHUP], quit: @escaping @MainActor (Int32) -> Void = QuitSignals.quit(for:)) {
        for signal in signals {
            let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.sources.isEmpty else { return }
                    self.sources.forEach { $0.cancel() }
                    self.sources = []
                    quit(signal)
                }
            }
            source.resume()
            sources.append(source)
            // Runs as a signal handler on any thread, so it may only make async-signal-safe calls. Without `@Sendable` it
            // would be main-actor code, which checks its thread first.
            Darwin.signal(signal) { @Sendable signal in
                CrashRelaunch.quitting()
                Darwin.signal(signal, SIG_DFL)
                Darwin.signal(SIGTERM, SIG_DFL)
                Darwin.signal(SIGINT, SIG_DFL)
                // A closing Terminal window can send SIGHUP twice: from the shell and from the terminal itself.
                Darwin.signal(SIGHUP, SIG_IGN)
            }
        }
    }

    static func quit(for signal: Int32) {
        QuitLog.quit(.signal) {
            NSApp.terminate(nil)
            // AppKit returns only when it declines, such as while a sheet is open.
            Darwin.signal(signal, SIG_DFL)
            raise(signal)
        }
    }
}
