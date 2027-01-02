import Foundation

let spacemanBundleID = "anomaly.spaceman"

/// The workspaces in the last line of `spaceman ctl subscribe`. Each line is a whole snapshot, so nothing is queried.
struct SpacemanWorkspaces {
    private struct Snapshot: Decodable {
        let focused: Focus?
        /// Set on an empty workspace too, and nil on a display Spaceman doesn't manage.
        let focusedWorkspace: FocusedSpace?
        let workspaces: [Space]

        struct Focus: Decodable { let windowId: Int }
        struct FocusedSpace: Decodable { let workspace: String; let display: String }
        struct Space: Decodable { let id: String; let display: String; let visible: Bool; let windows: [Window] }
        struct Window: Decodable { let id: Int; let bundleId: String? }
    }

    private var snapshot: Snapshot?
    private var appNames: [String: String] = [:]

    var hasSnapshot: Bool { snapshot != nil }

    mutating func receive(_ line: Data) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        snapshot = try decoder.decode(Snapshot.self, from: line)
    }

    /// Nil before the first snapshot. `screens` are the displays' IDs in the order of `NSScreen.screens`. With separate
    /// workspaces on each display, a number repeats: the main display keeps it, and display 2's `1` is named `2:1`.
    mutating func workspaces(screens: [String], appName: (String) -> String?) -> [Workspace]? {
        guard let snapshot else { return nil }
        let counts = Dictionary(snapshot.workspaces.map { ($0.id, 1) }, uniquingKeysWith: +)
        return snapshot.workspaces.compactMap { space in
            guard let screen = screens.firstIndex(of: space.display) else { return nil }
            let name = screen > 0 && counts[space.id]! > 1 ? "\(screen + 1):\(space.id)" : space.id
            var apps: [WorkspaceApp] = []
            var seen = Set<String>()
            let windows = space.windows.map { window in
                let bundleID = window.bundleId ?? "Unknown app"
                let app = WorkspaceApp(workspace: name, name: self.name(of: bundleID, appName), bundleID: bundleID)
                if seen.insert(bundleID).inserted { apps.append(app) }
                return WorkspaceWindow(id: window.id, title: "", app: app, isFocused: window.id == snapshot.focused?.windowId)
            }
            let focus = snapshot.focusedWorkspace
            return Workspace(name: name, isFocused: focus?.workspace == space.id && focus?.display == space.display,
                             isVisible: space.visible, monitor: screen + 1,
                             apps: apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                             windows: windows, displayName: name == space.id ? nil : space.id, spacemanDisplay: space.display)
        }
    }

    private mutating func name(of bundleID: String, _ appName: (String) -> String?) -> String {
        if let name = appNames[bundleID] { return name }
        guard let name = appName(bundleID) else { return bundleID }
        appNames[bundleID] = name
        return name
    }
}

/// What Spaceman calls a display: its UUID, or its number when macOS has no UUID for it.
func spacemanDisplayID(uuid: UUID?, number: UInt32) -> String { uuid?.uuidString ?? String(number) }

/// What to say when `ctl subscribe` ended before its first snapshot because Spaceman is older than 0.4, which brought
/// it; nil for any other reason.
func spacemanUpdateRequest(_ executable: String) async -> String? {
    guard let output = try? await runCommand(executable, arguments: ["--version"], timeout: 5) else { return nil }
    let version = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace).last?.split(separator: ".").compactMap { Int($0) } ?? []
    guard version.count > 1, (version[0], version[1]) < (0, 4) else { return nil }
    return "StableBar needs Spaceman 0.4 or later. Update Spaceman to show its workspaces."
}
