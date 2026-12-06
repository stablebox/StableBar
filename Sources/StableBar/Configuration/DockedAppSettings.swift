import Foundation

/// A `dockedApp` widget's `dock`: the real app it docks under its pill, and how its window slides out.
struct DockedAppSettings: Decodable, Equatable, Sendable {
    enum Placement: String, Decodable, Sendable, CaseIterable {
        /// Under the pill, kept on its screen.
        case pill
        /// Centered under the bar.
        case center
    }

    /// The app's bundle ID, such as `com.apple.Notes`, or the path of its `.app`.
    var app: String
    /// The window's size in points; without them, a size that fits the screen.
    var width: Double?
    var height: Double?
    /// Whether the window tucks away once another app comes to the front.
    var autoTuck = true
    /// Whether Escape tucks the window. Off by default, since apps such as Terminal use Escape.
    var tuckOnEscape = false
    var placement = Placement.pill
    /// The pill's text, from the widget's `text`; without it, the app's name.
    var label: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case app, width, height, autoTuck, tuckOnEscape, placement }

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
}
