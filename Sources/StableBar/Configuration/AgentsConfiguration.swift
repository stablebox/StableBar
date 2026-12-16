import Foundation

/// `agents`: the shortcut that opens the Agents widget's popup, whether the bar plays a sound and opens the popup when a
/// coding agent's session needs you, finishes or fails, how the popup lists sessions, and when finished ones leave.
struct AgentsConfiguration: Decodable, Equatable, Sendable {
    var hotkey: HotKeyShortcut?
    var sounds = true
    var openPopup = false
    var groupByProject = false
    var showSource = false
    /// Seconds a finished session stays; without it, it stays until its agent quits or works again.
    var clearFinishedAfter: Double?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case hotkey, sounds, openPopup, groupByProject, showSource, clearFinishedAfter
    }

    init() {}

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hotkey = try values.decodeHotkey(forKey: .hotkey)
        sounds = try values.decodeIfPresent(Bool.self, forKey: .sounds) ?? true
        openPopup = try values.decodeIfPresent(Bool.self, forKey: .openPopup) ?? false
        groupByProject = try values.decodeIfPresent(Bool.self, forKey: .groupByProject) ?? false
        showSource = try values.decodeIfPresent(Bool.self, forKey: .showSource) ?? false
        clearFinishedAfter = try values.decodeIfPresent(Double.self, forKey: .clearFinishedAfter)
        if let clearFinishedAfter, clearFinishedAfter <= 0 {
            throw DecodingError.dataCorruptedError(forKey: .clearFinishedAfter, in: values, debugDescription: "clearFinishedAfter must be greater than zero.")
        }
    }
}
