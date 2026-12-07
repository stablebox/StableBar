import Foundation

/// An app in a `dockedApp` widget's `apps`: the real app it docks, and how its window slides out under its icon.
struct DockedAppSettings: Decodable, Equatable, Sendable {
    enum Placement: String, Decodable, Sendable, CaseIterable {
        /// Under the app's icon, kept on its screen.
        case pill
        /// Centered under the bar.
        case center
    }

    /// The app's bundle ID, such as `com.apple.Notes`, or the path of its `.app`.
    var app: String
    /// The window's size in points; without them, 900 points wide and 60% of the screen high, within the screen.
    var width: Double?
    var height: Double?
    /// Whether the window tucks away once another app comes to the front.
    var autoTuck = true
    /// Whether Escape tucks the window. Off by default, since apps such as Terminal use Escape.
    var tuckOnEscape = false
    var placement = Placement.pill

    enum CodingKeys: String, CodingKey, CaseIterable { case app, width, height, autoTuck, tuckOnEscape, placement }

    /// A width or height entered in Settings, where 0 is the default size. Under 200 isn't a size, so a step up from
    /// the default lands on 200 and a step down from 200 on the default.
    static func size(_ size: Double, after current: Double?) -> Double? {
        if size >= 200 { return size.rounded() }
        return size > (current ?? 0) ? 200 : nil
    }

    init(app: String, width: Double? = nil, height: Double? = nil, autoTuck: Bool = true, tuckOnEscape: Bool = false,
         placement: Placement = .pill) {
        self.app = app
        self.width = width
        self.height = height
        self.autoTuck = autoTuck
        self.tuckOnEscape = tuckOnEscape
        self.placement = placement
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        app = try values.decode(String.self, forKey: .app).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !app.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .app, in: values, debugDescription: "Name an app by bundle ID, such as com.apple.Notes, or by path.")
        }
        for key in [CodingKeys.width, .height] {
            if let size = try values.decodeIfPresent(Double.self, forKey: key), !(200...10_000).contains(size) {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "A docked window is 200 to 10000 points wide and high.")
            }
        }
        width = try values.decodeIfPresent(Double.self, forKey: .width)
        height = try values.decodeIfPresent(Double.self, forKey: .height)
        autoTuck = try values.decodeIfPresent(Bool.self, forKey: .autoTuck) ?? true
        tuckOnEscape = try values.decodeIfPresent(Bool.self, forKey: .tuckOnEscape) ?? false
        placement = try values.decodeIfPresent(Placement.self, forKey: .placement) ?? .pill
    }

    /// Whether `app` is a path rather than a bundle ID.
    var isPath: Bool { app.contains("/") || app.hasSuffix(".app") }

    /// The settings as a configuration file writes them, leaving out the defaults.
    var configurationValue: ConfigurationValue {
        var object: [String: ConfigurationValue] = [CodingKeys.app.stringValue: .string(app)]
        if let width { object[CodingKeys.width.stringValue] = .number(width) }
        if let height { object[CodingKeys.height.stringValue] = .number(height) }
        if !autoTuck { object[CodingKeys.autoTuck.stringValue] = .bool(false) }
        if tuckOnEscape { object[CodingKeys.tuckOnEscape.stringValue] = .bool(true) }
        if placement != .pill { object[CodingKeys.placement.stringValue] = .string(placement.rawValue) }
        return .object(object)
    }
}
