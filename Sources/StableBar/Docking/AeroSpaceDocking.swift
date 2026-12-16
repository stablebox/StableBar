import AppKit

/// Hands a docked window over from AeroSpace, which otherwise lays it back into its tile on its own workspace and
/// switches to that workspace once the app comes to the front. The window floats on the workspace showing on the
/// screen it docks on, and Accessibility places it there. AeroSpace can't change a hidden or minimized window, and
/// moves a hidden window into the target workspace's tiling, so handover runs once the window is unhidden and
/// unminimized.
@MainActor
enum AeroSpaceDocking {
    enum ReadyState: Equatable {
        /// AeroSpace isn't running, so Accessibility manages the window on its own.
        case notManaged
        /// The window already floats on `workspace`, or is still hidden there since StableBar floated it.
        case ready(workspace: String)
        /// AeroSpace needs to float or move the window once it's unhidden and unminimized.
        case needsHandover
    }

    enum Outcome: Equatable {
        /// The window floats on `workspace`, or AeroSpace isn't managing it when `workspace` is nil.
        case ready(workspace: String?)
        /// AeroSpace doesn't know the window yet, or still sees it hidden or minimized: ask again shortly.
        case notYet
        /// AeroSpace is running, but its CLI failed or timed out.
        case failed
    }

    enum WindowState: Equatable {
        /// AeroSpace isn't running.
        case unmanaged
        /// The window floats on a workspace currently showing on a display.
        case floatingVisible(workspace: String)
        /// The window floats on a workspace that isn't showing on any display.
        case floatingHidden(workspace: String)
        /// AeroSpace laid the window into a tile or accordion.
        case tiled(workspace: String)
        /// AeroSpace sees the window in a native macOS state (hidden app, minimized or fullscreen).
        case native(workspace: String, layout: String)
        /// AeroSpace answered cleanly and doesn't list this window (e.g. minimized or closed).
        case absent
        /// AeroSpace is still running, but the query failed or timed out.
        case unknown
    }

    /// Bound each local AeroSpace CLI query so a wedged server never stalls reveal or tuck.
    private static let commandTimeout: Double = 2

    private struct DeadlineExceeded: Error {}

    private static func timeout(until deadline: ContinuousClock.Instant?) throws -> Double {
        guard let deadline else { return commandTimeout }
        let remaining = ContinuousClock.now.duration(to: deadline)
        let seconds = Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18
        guard seconds > 0.05 else { throw DeadlineExceeded() }
        return min(commandTimeout, seconds)
    }

    /// The workspace each window StableBar floated floats on, by AeroSpace's window ID.
    private static var floated: [Int: String] = [:]

    static var isRunning: Bool { executable() != nil }

    static func remember(windowID: Int?, workspace: String) {
        guard let windowID else { return }
        floated[windowID] = workspace
    }

    static func forget(windowID: Int?) {
        guard let windowID else { return }
        floated[windowID] = nil
    }

    /// Whether the app's window already floats where `prepare` would put it, as after an earlier reveal on the same
    /// workspace. AeroSpace lists a hidden app's windows, so this asks before the app unhides and the window shows.
    static func isReady(pid: pid_t, windowID: Int?, title: String?, screen: Int,
                        deadline: ContinuousClock.Instant? = nil) async -> ReadyState {
        guard let executable = executable() else { return .notManaged }
        async let windowLookup = try? window(pid: pid, windowID: windowID, title: title, executable: executable, deadline: deadline)
        async let targetLookup = try? workspace(screen: screen, executable: executable, deadline: deadline)
        guard let window = await windowLookup, let target = await targetLookup else { return .needsHandover }
        guard window.workspace == target else { return .needsHandover }
        if window.isFloating { return .ready(workspace: target) }
        if window.isOfHiddenApp && floated[window.id] == target { return .ready(workspace: target) }
        return .needsHandover
    }

    /// Prepares the app's window that Accessibility docks, matched by `windowID` (falling back to `title`), for the
    /// screen at `screen` in `NSScreen.screens`. Without AeroSpace, the window is left to Accessibility.
    static func prepare(pid: pid_t, windowID: Int?, title: String?, screen: Int,
                        deadline: ContinuousClock.Instant? = nil) async -> Outcome {
        guard let executable = executable() else { return .ready(workspace: nil) }
        do {
            guard let window = try await window(pid: pid, windowID: windowID, title: title, executable: executable, deadline: deadline),
                  !window.isOfHiddenApp, !window.isMinimized else { return .notYet }
            if window.isFullscreen { return .ready(workspace: window.workspace) }
            // A screen AeroSpace doesn't list yet, such as one just connected, would leave the window on its own workspace.
            guard let target = try await workspace(screen: screen, executable: executable, deadline: deadline) else { return .notYet }
            for arguments in commands(for: window, workspace: target) {
                let limit = try timeout(until: deadline)
                _ = try await runCommand(executable, arguments: arguments, timeout: limit)
            }
            floated[window.id] = target
            return .ready(workspace: target)
        } catch {
            // If AeroSpace quit mid-call, let Accessibility proceed; otherwise report failure so handover stays bounded.
            return Self.executable() == nil ? .ready(workspace: nil) : .failed
        }
    }

    /// Current layout and visibility of the docked window in AeroSpace.
    static func state(pid: pid_t, windowID: Int?, title: String?,
                      deadline: ContinuousClock.Instant? = nil) async -> WindowState {
        guard let executable = executable() else { return .unmanaged }
        do {
            let limit = try timeout(until: deadline)
            async let windowsOutput = runCommand(executable, arguments: [
                "list-windows", "--monitor", "all", "--pid", String(pid), "--format",
                "%{window-id}\t%{workspace}\t%{window-layout}\t%{window-title}"
            ], timeout: limit)
            async let visibleOutput = runCommand(executable, arguments: [
                "list-workspaces", "--monitor", "all", "--visible", "--format",
                "%{workspace}\t%{monitor-appkit-nsscreen-screens-id}"
            ], timeout: limit)
            let list = String(decoding: try await windowsOutput, as: UTF8.self)
            let visible = Self.visibleWorkspaces(in: String(decoding: try await visibleOutput, as: UTF8.self))
            switch Window.match(in: list, windowID: windowID, title: title) {
            case let .found(window):
                return classify(window, visibleWorkspaces: visible)
            case .absent:
                return .absent
            case .ambiguous:
                return .unknown
            }
        } catch {
            return Self.executable() == nil ? .unmanaged : .unknown
        }
    }

    /// Names of workspaces currently visible across all monitors, or nil if AeroSpace didn't answer.
    static func currentVisibleWorkspaces() async -> Set<String>? {
        guard let executable = executable() else { return nil }
        guard let output = try? await runCommand(executable, arguments: [
            "list-workspaces", "--monitor", "all", "--visible", "--format",
            "%{workspace}\t%{monitor-appkit-nsscreen-screens-id}"
        ], timeout: commandTimeout) else { return nil }
        return visibleWorkspaces(in: String(decoding: output, as: UTF8.self))
    }

    /// The workspace currently showing on `screen`, or nil if AeroSpace isn't running or didn't answer.
    static func workspace(forScreen screen: Int, deadline: ContinuousClock.Instant? = nil) async -> String? {
        guard let executable = executable() else { return nil }
        return try? await workspace(screen: screen, executable: executable, deadline: deadline)
    }

    /// Lightweight on-demand subscription for bars without a Workspaces widget; runs only while a docked window is out.
    private static var watcher: (token: UUID, task: Task<Void, Never>, process: Process?)?

    static func watchWorkspaces(_ active: Bool, onChange: @escaping @MainActor @Sendable () -> Void) {
        guard active else {
            if let existing = watcher {
                watcher = nil
                existing.task.cancel()
                if let process = existing.process, process.isRunning { process.terminate() }
            }
            return
        }
        guard watcher == nil else { return }
        let token = UUID()
        let task = Task {
            defer {
                if watcher?.token == token { watcher = nil }
            }
            var backoff: Duration = .seconds(1)
            while !Task.isCancelled, watcher?.token == token {
                guard let executable = executable() else {
                    try? await Task.sleep(for: backoff)
                    backoff = min(backoff * 2, .seconds(10))
                    continue
                }
                let stream = Process()
                let output = Pipe()
                stream.executableURL = URL(filePath: executable)
                stream.arguments = ["subscribe", "focused-workspace-changed", "focused-monitor-changed", "--no-send-initial"]
                stream.standardOutput = output
                stream.standardError = FileHandle.nullDevice
                let lines = AsyncStream<Void> { continuation in
                    output.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        if data.isEmpty { continuation.finish(); return }
                        if data.contains(10) { continuation.yield(()) }
                    }
                    continuation.onTermination = { _ in output.fileHandleForReading.readabilityHandler = nil }
                }
                let started = ContinuousClock.now
                do {
                    try stream.run()
                } catch {
                    output.fileHandleForReading.readabilityHandler = nil
                    try? await Task.sleep(for: backoff)
                    backoff = min(backoff * 2, .seconds(10))
                    continue
                }
                if watcher?.token == token {
                    watcher?.process = stream
                    // Reconcile once connected so a switch that landed during reveal or an AeroSpace restart isn't missed.
                    onChange()
                } else {
                    output.fileHandleForReading.readabilityHandler = nil
                    if stream.isRunning { stream.terminate() }
                    return
                }
                var receivedEvent = false
                for await _ in lines {
                    if Task.isCancelled || watcher?.token != token { break }
                    receivedEvent = true
                    onChange()
                }
                output.fileHandleForReading.readabilityHandler = nil
                if stream.isRunning { stream.terminate() }
                if watcher?.token == token { watcher?.process = nil }
                guard !Task.isCancelled, watcher?.token == token else { break }
                if receivedEvent || started.duration(to: .now) >= .seconds(5) {
                    backoff = .seconds(1)
                }
                try? await Task.sleep(for: backoff)
                backoff = min(backoff * 2, .seconds(10))
            }
        }
        watcher = (token, task, nil)
    }

    /// AeroSpace's command while AeroSpace runs.
    private static func executable() -> String? {
        guard WorkspaceSource.aerospace.isRunning else { return nil }
        return WorkspaceSource.aerospace.executable(path: shellEnvironment.withLock { $0["PATH"] ?? "" })
    }

    private static func window(pid: pid_t, windowID: Int?, title: String?, executable: String,
                               deadline: ContinuousClock.Instant? = nil) async throws -> Window? {
        let limit = try timeout(until: deadline)
        let windows = try await runCommand(executable, arguments: [
            "list-windows", "--monitor", "all", "--pid", String(pid), "--format",
            "%{window-id}\t%{workspace}\t%{window-layout}\t%{window-title}"
        ], timeout: limit)
        return Window.pick(in: String(decoding: windows, as: UTF8.self), windowID: windowID, title: title)
    }

    private static func workspace(screen: Int, executable: String,
                                  deadline: ContinuousClock.Instant? = nil) async throws -> String? {
        let limit = try timeout(until: deadline)
        let visible = try await runCommand(executable, arguments: [
            "list-workspaces", "--monitor", "all", "--visible", "--format",
            "%{workspace}\t%{monitor-appkit-nsscreen-screens-id}"
        ], timeout: limit)
        return workspace(in: String(decoding: visible, as: UTF8.self), screen: screen)
    }

    /// A window as `list-windows` prints it.
    struct Window: Equatable {
        let id: Int
        let workspace: String
        let layout: String
        let title: String

        var isFloating: Bool { layout == "floating" }
        /// A hidden app's windows wait outside every layout until AeroSpace notices the app unhide.
        var isOfHiddenApp: Bool { layout.hasSuffix("hidden_app") }
        var isMinimized: Bool { layout.hasSuffix("minimized") }
        var isFullscreen: Bool { layout.hasSuffix("fullscreen") }
        /// AeroSpace won't change the layout of a hidden, minimized or full-screen window.
        var canFloat: Bool { !layout.hasPrefix("macos_native") }
        /// Laid out in a tile, as AeroSpace can put a window StableBar floated back.
        var isTiled: Bool { layout.hasSuffix("_tiles") || layout.hasSuffix("_accordion") }

        enum Match: Equatable {
            case found(Window)
            case absent
            case ambiguous
        }

        /// Distinguishes an unambiguous match, confirmed absence, and ambiguous multi-window fallback so callers
        /// don't mistake an ambiguous title lookup for a closed or minimized window.
        static func match(in list: String, windowID: Int? = nil, title: String?) -> Match {
            let windows = list.split(separator: "\n").compactMap { line -> Window? in
                let fields = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 3, let id = Int(fields[0]) else { return nil }
                return Window(id: id, workspace: fields[1], layout: fields[2], title: fields.count > 3 ? fields[3] : "")
            }
            if let windowID {
                return windows.first { $0.id == windowID }.map(Match.found) ?? .absent
            }
            guard !windows.isEmpty else { return .absent }
            let matches = windows.filter { $0.title == title }
            if matches.count == 1, let only = matches.first { return .found(only) }
            if matches.count > 1 { return .ambiguous }
            if windows.count == 1, let only = windows.first { return .found(only) }
            return .ambiguous
        }

        /// Matches by exact `windowID` when known; otherwise falls back to matching `title`, or the app's only window.
        /// Nil when `windowID` isn't listed yet, or when another of several windows may be the one.
        static func pick(in list: String, windowID: Int? = nil, title: String?) -> Window? {
            if case let .found(window) = match(in: list, windowID: windowID, title: title) { return window }
            return nil
        }
    }

    nonisolated static func classify(_ window: Window, visibleWorkspaces: Set<String>) -> WindowState {
        if window.isTiled { return .tiled(workspace: window.workspace) }
        if !window.canFloat { return .native(workspace: window.workspace, layout: window.layout) }
        return visibleWorkspaces.contains(window.workspace)
            ? .floatingVisible(workspace: window.workspace)
            : .floatingHidden(workspace: window.workspace)
    }

    nonisolated static func visibleWorkspaces(in visible: String) -> Set<String> {
        Set(visible.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(separator: "\t").map(String.init)
            return fields.count == 2 ? fields[0] : nil
        })
    }

    /// The workspace showing on the screen at `screen` in `NSScreen.screens`, which AeroSpace counts from 1.
    nonisolated static func workspace(in visible: String, screen: Int) -> String? {
        visible.split(separator: "\n").lazy.compactMap { line -> String? in
            let fields = line.split(separator: "\t").map(String.init)
            return fields.count == 2 && Int(fields[1]) == screen + 1 ? fields[0] : nil
        }.first
    }

    /// Minimal commands needed to make `window` float on `workspace`: skips already-satisfied steps so AeroSpace
    /// doesn't restore `lastFloatingSize` unnecessarily, and joins float + move with `&&` in one `eval` when safe so
    /// the move runs only if floating succeeds.
    nonisolated static func commands(for window: Window, workspace: String) -> [[String]] {
        let needsFloat = !window.isFloating
        let needsMove = window.workspace != workspace
        if needsFloat && needsMove {
            if isSafeEvalToken(workspace) {
                return [["eval", "layout --window-id \(window.id) floating && move-node-to-workspace --window-id \(window.id) -- \(workspace)"]]
            }
            return commands(window: window.id, workspace: workspace)
        }
        if needsFloat { return [["layout", "--window-id", String(window.id), "floating"]] }
        if needsMove { return [["move-node-to-workspace", "--window-id", String(window.id), "--", workspace]] }
        return []
    }

    /// Floats the window first, so moving it never puts it into the target workspace's tiling.
    nonisolated static func commands(window: Int, workspace: String) -> [[String]] {
        [["layout", "--window-id", String(window), "floating"], ["move-node-to-workspace", "--window-id", String(window), "--", workspace]]
    }

    private nonisolated static func isSafeEvalToken(_ token: String) -> Bool {
        !token.isEmpty && token.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == "."
        }
    }
}
