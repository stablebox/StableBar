import AppKit

struct SpacemanScreen {
    let id: String
    let name: String
    let monitor: Int
    var frame: CGRect?

    @MainActor static func connected() -> [Self] {
        NSScreen.screens.enumerated().compactMap { index, screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let display = number.uint32Value
            let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue()
            let id = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? String(display)
            return Self(id: id, name: screen.localizedName, monitor: index + 1, frame: CGDisplayBounds(display))
        }
    }
}

@MainActor
final class SpacemanWorkspaces {
    private let command: @MainActor (String, [String]) async throws -> Data
    private let screens: @MainActor () -> [SpacemanScreen]
    private let windowFrame: @MainActor (CGWindowID) async -> CGRect?
    private var cachedCatalog: (catalog: SpacemanCatalog, expires: ContinuousClock.Instant)?

    init(screens: @escaping @MainActor () -> [SpacemanScreen] = SpacemanScreen.connected,
         windowFrame: @escaping @MainActor (CGWindowID) async -> CGRect? = { window in
             try? await BlockingWork.run {
                 let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]]
                 guard let record = records?.first, record[kCGWindowIsOnscreen as String] as? Bool == true,
                       let bounds = record[kCGWindowBounds as String] as? NSDictionary else { return nil }
                 return CGRect(dictionaryRepresentation: bounds)
             }
         },
         command: @escaping @MainActor (String, [String]) async throws -> Data = {
        try await runCommand($0, arguments: $1, timeout: 5)
    }) {
        self.screens = screens
        self.windowFrame = windowFrame
        self.command = command
    }

    func reset() { cachedCatalog = nil }

    func read(_ executable: String, now: ContinuousClock.Instant = .now) async throws -> [Workspace] {
        async let live = command(executable, ["ctl", "debug"])
        let catalog: SpacemanCatalog
        let expires: ContinuousClock.Instant
        if let cachedCatalog, cachedCatalog.expires > now {
            (catalog, expires) = cachedCatalog
        } else {
            async let list = command(executable, ["workspaces", "list", "--json"])
            async let perDisplay = readsPerDisplaySetting(executable)
            (catalog, expires) = (try await SpacemanCatalog(list: list, perDisplay: perDisplay), now + .seconds(30))
        }
        let snapshot = try await JSONDecoder().decode(SpacemanSnapshot.self, from: live)
        let floatFrame: CGRect? = if let window = snapshot.focusedFloat { await windowFrame(window) } else { nil }
        try Task.checkCancellation()
        cachedCatalog = (catalog, expires)
        return snapshot.workspaces(catalog: catalog, screens: screens(), floatFrame: floatFrame)
    }

    func select(_ workspace: Workspace, executable: String) async throws {
        let id = workspace.label
        if Int(id) != nil, screens().count > 1, try await readsPerDisplaySetting(executable) {
            throw CommandFailure(message: "Use a Spaceman shortcut to switch numbered workspaces when each display has its own set.")
        }
        try Task.checkCancellation()
        _ = try await command(executable, ["ctl", "switch-target", id])
    }

    private func readsPerDisplaySetting(_ executable: String) async throws -> Bool {
        struct Setting: Decodable { let value: Bool }
        let output = try await command(executable, ["config", "get", "per_display_workspaces", "--json"])
        return try JSONDecoder().decode(Setting.self, from: output).value
    }
}

private struct SpacemanWorkspaceID: Decodable, Equatable {
    let label: String
    let isNumbered: Bool

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Int.self), (1...10).contains(number) {
            label = String(number)
            isNumbered = true
        } else if let letter = try? value.decode(String.self), letter.utf8.count == 1,
                  let byte = letter.utf8.first, (65...90).contains(byte) {
            label = letter
            isNumbered = false
        } else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Expected a Spaceman workspace from 1 to 10 or A to Z.")
        }
    }
}

private struct SpacemanCatalog {
    struct Entry: Decodable {
        let workspace: SpacemanWorkspaceID
        let monitor: String
    }

    private struct List: Decodable { let workspaces: [Entry] }
    let entries: [Entry]
    let perDisplay: Bool

    init(list: Data, perDisplay: Bool) throws {
        entries = try JSONDecoder().decode(List.self, from: list).workspaces
        self.perDisplay = perDisplay
    }
}

private struct SpacemanSnapshot: Decodable {
    struct Display: Decodable {
        let id: String
        let workspace: SpacemanWorkspaceID
        let frame: Frame
    }

    struct Frame: Decodable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    struct Window: Decodable, Equatable {
        let id: Int
        enum CodingKeys: String, CodingKey { case id = "window_id" }
    }

    struct Tile: Decodable {
        let workspace: SpacemanWorkspaceID
        let window: Window
        let frame: Frame
    }
    struct FloatingWindow: Decodable {
        let window: Window
        let parkedOriginalFrame: Frame?

        enum CodingKeys: String, CodingKey {
            case window
            case parkedOriginalFrame = "parked_original_frame"
        }
    }

    let displays: [Display]
    let tiles: [Tile]
    let focused: Window?
    let floating: [FloatingWindow]?

    var focusedFloat: CGWindowID? {
        guard displays.count > 1, let focused,
              floating?.contains(where: { $0.window == focused && $0.parkedOriginalFrame == nil }) == true else { return nil }
        return CGWindowID(exactly: focused.id)
    }

    func workspaces(catalog: SpacemanCatalog, screens: [SpacemanScreen], floatFrame: CGRect?) -> [Workspace] {
        guard let main = screens.first else { return [] }
        let focusedDisplay = focusedDisplay(screens: screens, floatFrame: floatFrame)
        var entries = catalog.entries
        for display in displays where !entries.contains(where: { $0.workspace == display.workspace }) {
            entries.append(.init(workspace: display.workspace, monitor: display.id))
        }
        return entries.flatMap { entry in
            let id = entry.workspace
            let perDisplay = catalog.perDisplay && id.isNumbered
            let visibleDisplay = displays.first { $0.workspace == id }
            let assigned: SpacemanScreen?
            switch entry.monitor {
            case "main": assigned = main
            case "secondary": assigned = screens.dropFirst().first
            default: assigned = screens.first { $0.id.caseInsensitiveCompare(entry.monitor) == .orderedSame || $0.name == entry.monitor }
            }
            let visibleScreen = visibleDisplay.flatMap { display in
                screens.first { $0.id.caseInsensitiveCompare(display.id) == .orderedSame }
            }
            return (perDisplay ? screens : [visibleScreen ?? assigned ?? main]).map { screen in
                let display = displays.first { $0.id.caseInsensitiveCompare(screen.id) == .orderedSame }
                let visible = display?.workspace == id
                return Workspace(name: id.label, isFocused: visible && display?.id == focusedDisplay?.id,
                                 isVisible: visible, monitor: screen.monitor, displayScope: perDisplay ? screen.id : nil)
            }
        }
    }

    private func focusedDisplay(screens: [SpacemanScreen], floatFrame: CGRect?) -> Display? {
        if displays.count == 1 { return displays.first }
        if let floatFrame {
            let center = CGPoint(x: floatFrame.midX, y: floatFrame.midY)
            if let display = displays.first(where: { $0.frame.rect.contains(center) }) { return display }
            if let screen = screens.first(where: { $0.frame?.contains(center) == true }) {
                return displays.first { $0.id.caseInsensitiveCompare(screen.id) == .orderedSame }
            }
        }
        return displays.first { display in
            tiles.contains { tile in
                let frame = tile.frame.rect
                return tile.window == focused && tile.workspace == display.workspace
                    && display.frame.rect.contains(CGPoint(x: frame.midX, y: frame.midY))
            }
        }
    }
}
