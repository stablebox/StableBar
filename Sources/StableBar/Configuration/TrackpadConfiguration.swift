import Foundation

/// `trackpad`: direct trackpad gestures on the bar, widgets and shelf, such as scrubbing volume, brightness and
/// workspaces, twisting to rotate images and PDFs in the shelf, pulling the shelf or Quick toggles from empty bar
/// space, and Force Touch deep press.
struct TrackpadConfiguration: Decodable, Equatable, Sendable {
    enum PullAction: String, CaseIterable, Decodable, Equatable, Sendable {
        case auto, shelf, quickToggles, commandPalette, none

        var title: String {
            switch self {
            case .auto: "Automatic"
            case .shelf: "Shelf"
            case .quickToggles: "Quick toggles"
            case .commandPalette: "Command palette"
            case .none: "Off"
            }
        }
    }

    enum EmptyBarScrollAction: String, CaseIterable, Decodable, Equatable, Sendable {
        case none, brightness, volume, workspaces

        var title: String {
            switch self {
            case .none: "Off"
            case .brightness: "Display brightness"
            case .volume: "System volume"
            case .workspaces: "Switch workspaces"
            }
        }
    }

    enum EmptyBarForceClickAction: String, CaseIterable, Decodable, Equatable, Sendable {
        case editBar, commandPalette, shelf, none

        var title: String {
            switch self {
            case .editBar: "Edit Bar in Place"
            case .commandPalette: "Command palette"
            case .shelf: "Shelf"
            case .none: "Off"
            }
        }
    }

    static let sensitivityRange: ClosedRange<Double> = 0.5...2.0

    var enabled = true
    var widgetScroll = true
    var forceClick = true
    var shelfRotate = true
    var barPull = PullAction.auto
    var emptyBarScroll = EmptyBarScrollAction.none
    var emptyBarForceClick = EmptyBarForceClickAction.editBar
    /// Multiplies trackpad scroll responsiveness (0.5…2.0; higher values move further per finger distance).
    var sensitivity = 0.75

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, widgetScroll, forceClick, shelfRotate, barPull, emptyBarScroll, emptyBarForceClick, sensitivity
    }

    init() {}

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        widgetScroll = try values.decodeIfPresent(Bool.self, forKey: .widgetScroll) ?? true
        forceClick = try values.decodeIfPresent(Bool.self, forKey: .forceClick) ?? true
        shelfRotate = try values.decodeIfPresent(Bool.self, forKey: .shelfRotate) ?? true
        barPull = try values.decodeIfPresent(PullAction.self, forKey: .barPull) ?? .auto
        emptyBarScroll = try values.decodeIfPresent(EmptyBarScrollAction.self, forKey: .emptyBarScroll) ?? .none
        emptyBarForceClick = try values.decodeIfPresent(EmptyBarForceClickAction.self, forKey: .emptyBarForceClick) ?? .editBar
        let rawSensitivity = try values.decodeIfPresent(Double.self, forKey: .sensitivity) ?? sensitivity
        guard rawSensitivity.isFinite, Self.sensitivityRange.contains(rawSensitivity) else {
            throw DecodingError.dataCorruptedError(
                forKey: .sensitivity, in: values,
                debugDescription: "sensitivity must be from \(Self.sensitivityRange.lowerBound) to \(Self.sensitivityRange.upperBound)."
            )
        }
        sensitivity = rawSensitivity
    }
}
