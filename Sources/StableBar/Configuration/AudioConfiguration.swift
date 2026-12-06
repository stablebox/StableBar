import Foundation

/// The configuration's `audio`: when the mixer ducks some apps under others, and which apps keep the last seconds of
/// their sound in memory for a replay. Each app's volume, boost and leveling are chosen in the Sound details and kept
/// with the mixer's other choices.
struct AudioConfiguration: Decodable, Equatable, Sendable {
    var ducking = DuckingRule()
    var rewind = RewindSettings()

    enum CodingKeys: String, CodingKey, CaseIterable { case ducking, rewind }

    init() {}

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        ducking = try values.decodeIfPresent(DuckingRule.self, forKey: .ducking) ?? DuckingRule()
        rewind = try values.decodeIfPresent(RewindSettings.self, forKey: .rewind) ?? RewindSettings()
    }
}

/// When and how far the mixer lowers some apps, such as music, while something more important plays.
struct DuckingRule: Decodable, Equatable, Sendable {
    /// The apps music players are, which ducking lowers unless the configuration names others.
    static let musicApps = ["com.apple.Music", "com.spotify.client", "com.apple.podcasts", "com.apple.TV", "com.tidal.desktop",
                            "com.deezer.deezer-desktop"]
    /// Apps that make calls, whose sound ducks the others unless the configuration names others.
    static let callApps = ["us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime", "com.tinyspeck.slackmacgap",
                           "com.hnc.Discord", "Cisco-Systems.Spark"]

    /// The ranges the mixer keeps the numbers to, which Labs shows them within too.
    static let levels = 0.0...1
    static let fades = 0.0...10
    static let holds = 0.0...60

    var enabled = false
    /// The volume ducked apps play at, from 0 to 1.
    var level = 0.15
    /// Seconds the fade down and back up takes.
    var fade = 0.4
    /// Seconds ducking waits after its reason ends before fading back up, so a pause in a conversation doesn't bring
    /// the music back.
    var hold = 1.5
    /// Whether an app using the microphone ducks the others.
    var microphone = true
    /// Apps whose sound ducks the others while they play.
    var priorityApps = callApps
    /// The apps ducking lowers.
    var apps = musicApps

    enum CodingKeys: String, CodingKey, CaseIterable { case enabled, level, fade, hold, microphone, priorityApps, apps }

    init() {}

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        level = Self.clamp(try values.decodeIfPresent(Double.self, forKey: .level) ?? 0.15, to: Self.levels)
        fade = Self.clamp(try values.decodeIfPresent(Double.self, forKey: .fade) ?? 0.4, to: Self.fades)
        hold = Self.clamp(try values.decodeIfPresent(Double.self, forKey: .hold) ?? 1.5, to: Self.holds)
        microphone = try values.decodeIfPresent(Bool.self, forKey: .microphone) ?? true
        priorityApps = try values.decodeIfPresent([String].self, forKey: .priorityApps) ?? Self.callApps
        apps = try values.decodeIfPresent([String].self, forKey: .apps) ?? Self.musicApps
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Which apps keep their last seconds of sound in memory, so the Sound details can play them again.
struct RewindSettings: Decodable, Equatable, Sendable {
    /// Apps by bundle ID. The Sound details can turn it on for others.
    var apps: [String] = []
    /// How many seconds each keeps, at most 30.
    var seconds = AudioRewindBuffer.maximumSeconds

    enum CodingKeys: String, CodingKey, CaseIterable { case apps, seconds }

    init() {}

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        apps = try values.decodeIfPresent([String].self, forKey: .apps) ?? []
        seconds = min(max(try values.decodeIfPresent(Double.self, forKey: .seconds) ?? AudioRewindBuffer.maximumSeconds, 1),
                      AudioRewindBuffer.maximumSeconds)
    }
}
