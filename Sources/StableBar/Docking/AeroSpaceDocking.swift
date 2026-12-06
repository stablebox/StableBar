import AppKit

/// Hands a docked window over from AeroSpace, which otherwise lays it back into its tile on its own workspace and
/// switches to that workspace once the app comes to the front. The window floats on the workspace showing on the
/// screen it docks on, and Accessibility places it there. AeroSpace can't change a hidden app's window, and moves a
/// hidden window into the target workspace's tiling, so this runs once the app has unhidden.
@MainActor
enum AeroSpaceDocking {
    enum Outcome: Equatable {
        /// The window floats on the right workspace, or AeroSpace doesn't manage it.
        case ready
        /// AeroSpace doesn't know the window yet, or still sees its app hidden: ask again shortly.
        case notYet
    }

    /// The workspace each window StableBar floated floats on, by AeroSpace's window ID.
    private static var floated: [Int: String] = [:]

    /// Whether the app's window already floats where `prepare` would put it, as after an earlier reveal on the same
    /// workspace. AeroSpace lists a hidden app's windows, so this asks before the app unhides and the window shows.
    static func isReady(pid: pid_t, title: String?, screen: Int) async -> Bool {
        guard let executable = executable() else { return true }
        guard let window = try? await window(pid: pid, title: title, executable: executable),
              let target = try? await workspace(screen: screen, executable: executable) else { return false }
        return floated[window.id] == target && window.workspace == target && !window.isTiled
    }

    /// Prepares the app's window that Accessibility docks, `title` picking it among the app's windows, for the screen
    /// at `screen` in `NSScreen.screens`. Without AeroSpace, or when a command fails, the window is left to
    /// Accessibility, as before.
    static func prepare(pid: pid_t, title: String?, screen: Int) async -> Outcome {
        guard let executable = executable() else { return .ready }
        do {
            guard let window = try await window(pid: pid, title: title, executable: executable), !window.isOfHiddenApp else { return .notYet }
            guard window.canFloat else { return .ready }
            // A screen AeroSpace doesn't list yet, such as one just connected, would leave the window on its own workspace.
            guard let target = try await workspace(screen: screen, executable: executable) else { return .notYet }
            for arguments in commands(window: window.id, workspace: target) {
                _ = try await runCommand(executable, arguments: arguments)
            }
            floated[window.id] = target
        } catch {}
        return .ready
    }

    /// AeroSpace's command while AeroSpace runs.
    private static func executable() -> String? {
        guard WorkspaceSource.aerospace.isRunning else { return nil }
        return WorkspaceSource.aerospace.executable(path: shellEnvironment.withLock { $0["PATH"] ?? "" })
    }

    private static func window(pid: pid_t, title: String?, executable: String) async throws -> Window? {
        let windows = try await runCommand(executable, arguments: ["list-windows", "--monitor", "all", "--pid", String(pid), "--format",
                                                                   "%{window-id}\t%{workspace}\t%{window-layout}\t%{window-title}"])
        return Window.pick(in: String(decoding: windows, as: UTF8.self), title: title)
    }

    private static func workspace(screen: Int, executable: String) async throws -> String? {
        let visible = try await runCommand(executable, arguments: ["list-workspaces", "--monitor", "all", "--visible", "--format",
                                                                   "%{workspace}\t%{monitor-appkit-nsscreen-screens-id}"])
        return workspace(in: String(decoding: visible, as: UTF8.self), screen: screen)
    }

    /// A window as `list-windows` prints it.
    struct Window: Equatable {
        let id: Int
        let workspace: String
        let layout: String
        let title: String

        /// A hidden app's windows wait outside every layout until AeroSpace notices the app unhide.
        var isOfHiddenApp: Bool { layout.hasSuffix("hidden_app") }
        /// AeroSpace won't change the layout of a minimized or full-screen window.
        var canFloat: Bool { !layout.hasPrefix("macos_native") }
        /// Laid out in a tile, as AeroSpace can put a window StableBar floated back.
        var isTiled: Bool { layout.hasSuffix("_tiles") || layout.hasSuffix("_accordion") }

        /// The window titled `title`, as Accessibility names the one it moves. Without a match, the app's only window, or
        /// the first when Accessibility named none; nil when another of several windows may be the one, such as two
        /// with that title, so the caller asks again once the titles agree.
        static func pick(in list: String, title: String?) -> Window? {
            let windows = list.split(separator: "\n").compactMap { line -> Window? in
                let fields = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 3, let id = Int(fields[0]) else { return nil }
                return Window(id: id, workspace: fields[1], layout: fields[2], title: fields.count > 3 ? fields[3] : "")
            }
            let matches = windows.filter { $0.title == title }
            if matches.count == 1 || matches.count > 1 && title?.isEmpty != false { return matches.first }
            if !matches.isEmpty { return nil }
            return windows.count == 1 || title?.isEmpty != false ? windows.first : nil
        }
    }

    /// The workspace showing on the screen at `screen` in `NSScreen.screens`, which AeroSpace counts from 1.
    nonisolated static func workspace(in visible: String, screen: Int) -> String? {
        visible.split(separator: "\n").lazy.compactMap { line -> String? in
            let fields = line.split(separator: "\t").map(String.init)
            return fields.count == 2 && Int(fields[1]) == screen + 1 ? fields[0] : nil
        }.first
    }

    /// Floats the window first, so moving it never puts it into the target workspace's tiling.
    nonisolated static func commands(window: Int, workspace: String) -> [[String]] {
        [["layout", "--window-id", String(window), "floating"], ["move-node-to-workspace", "--window-id", String(window), "--", workspace]]
    }
}
