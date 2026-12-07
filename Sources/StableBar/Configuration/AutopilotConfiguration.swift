import Foundation

/// `autopilot`: reflexes that change the Mac while something holds, such as a call, and put everything back after.
/// The presets are off until listed; a reflex of your own with a preset's id replaces it.
struct AutopilotConfiguration: Decodable, Equatable, Sendable {
    enum Preset: String, CaseIterable, Decodable, Sendable {
        case inCall, screenShield, desk, portable

        var reflex: AutopilotReflex {
            switch self {
            case .inCall:
                AutopilotReflex(id: rawValue, name: "In a Call", priority: 30, when: AutopilotTriggers(callActive: true),
                                actions: AutopilotActions(pauseMedia: true, duck: true, rewind: [AutopilotActions.callApp], keepAwake: true,
                                                          hideDesktopIcons: true, hud: [.builtIn(.onAir), .builtIn(.micMute), .builtIn(.replay)],
                                                          clearRewind: true))
            case .screenShield:
                AutopilotReflex(id: rawValue, name: "Screen Share Shield", priority: 40, when: AutopilotTriggers(screenSharing: true),
                                actions: AutopilotActions(hideDesktopIcons: true, profile: "presentation", tuckDocked: true, maskShelf: true))
            case .desk:
                AutopilotReflex(id: rawValue, name: "At the Desk", priority: 10,
                                when: AutopilotTriggers(onBattery: false, externalDisplayConnected: true), actions: AutopilotActions(profile: "desk"))
            case .portable:
                AutopilotReflex(id: rawValue, name: "On the Go", priority: 10, when: AutopilotTriggers(onBattery: true),
                                actions: AutopilotActions(profile: "portable", brightness: 0.7))
            }
        }
    }

    var enabled = true
    var presets: [Preset] = []
    var reflexes: [AutopilotReflex] = []

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, presets, reflexes
    }

    init(enabled: Bool = true, presets: [Preset] = [], reflexes: [AutopilotReflex] = []) {
        self.enabled = enabled
        self.presets = presets
        self.reflexes = reflexes
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        presets = try values.decodeIfPresent([Preset].self, forKey: .presets) ?? []
        if Set(presets).count != presets.count {
            throw DecodingError.dataCorruptedError(forKey: .presets, in: values, debugDescription: "Each preset is listed once.")
        }
        reflexes = try values.decodeIfPresent([AutopilotReflex].self, forKey: .reflexes) ?? []
        let ids = reflexes.map(\.id)
        if Set(ids).count != ids.count {
            throw DecodingError.dataCorruptedError(forKey: .reflexes, in: values, debugDescription: "Each reflex needs its own id.")
        }
    }

    /// The person's reflexes, then the presets they don't replace.
    var allReflexes: [AutopilotReflex] {
        reflexes + presets.map(\.reflex).filter { preset in !reflexes.contains { $0.id == preset.id } }
    }
}

struct AutopilotReflex: Decodable, Equatable, Sendable {
    enum Match: String, Decodable, Sendable {
        /// Every trigger holds.
        case all
        /// Any trigger holds.
        case any
    }

    let id: String
    var name: String?
    var enabled = true
    /// The higher wins when two reflexes change the same thing.
    var priority = 0
    var when: AutopilotTriggers
    var match = Match.all
    var actions: AutopilotActions

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, enabled, priority, when, match, actions
    }

    init(id: String, name: String? = nil, enabled: Bool = true, priority: Int = 0, when: AutopilotTriggers, match: Match = .all,
         actions: AutopilotActions) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.priority = priority
        self.when = when
        self.match = match
        self.actions = actions
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decodeIfPresent(String.self, forKey: .name)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        priority = try values.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        when = try values.decode(AutopilotTriggers.self, forKey: .when)
        match = try values.decodeIfPresent(Match.self, forKey: .match) ?? .all
        actions = try values.decode(AutopilotActions.self, forKey: .actions)
        guard !id.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "A reflex needs an id.")
        }
        // The command line takes what starts with - as an option.
        guard !id.hasPrefix("-") else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "A reflex's id can't start with -.")
        }
        guard when.isManual || when.isAutomatic else {
            throw DecodingError.dataCorruptedError(forKey: .when, in: values, debugDescription: "A reflex needs a trigger, or manual: true.")
        }
        guard !actions.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .actions, in: values, debugDescription: "A reflex needs an action.")
        }
    }

    var title: String { name ?? id }
}

/// What a reflex waits for. Each set trigger is a condition; `match` says whether all or any must hold. `manual`
/// reflexes run only when turned on, from the command line, the palette or Settings.
struct AutopilotTriggers: Decodable, Equatable, Sendable {
    var micActive: Bool?
    var cameraActive: Bool?
    /// A call app runs while the microphone or camera is in use.
    var callActive: Bool?
    /// Set with `StableBar --sharing on`, since macOS doesn't tell other apps when the screen is shared.
    var screenSharing: Bool?
    var onBattery: Bool?
    var externalDisplayConnected: Bool?
    var wifiSSID: [String]?
    /// Bundle identifiers, with `*` at the end for any that begins so.
    var frontApp: [String]?
    /// An event with attendees or a link is on in Calendar now, once StableBar may read calendars.
    var meetingInProgress: Bool?
    var manual: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case micActive, cameraActive, callActive, screenSharing, onBattery, externalDisplayConnected, wifiSSID, frontApp, meetingInProgress, manual
    }

    init(micActive: Bool? = nil, cameraActive: Bool? = nil, callActive: Bool? = nil, screenSharing: Bool? = nil, onBattery: Bool? = nil,
         externalDisplayConnected: Bool? = nil, wifiSSID: [String]? = nil, frontApp: [String]? = nil, meetingInProgress: Bool? = nil,
         manual: Bool? = nil) {
        self.micActive = micActive
        self.cameraActive = cameraActive
        self.callActive = callActive
        self.screenSharing = screenSharing
        self.onBattery = onBattery
        self.externalDisplayConnected = externalDisplayConnected
        self.wifiSSID = wifiSSID
        self.frontApp = frontApp
        self.meetingInProgress = meetingInProgress
        self.manual = manual
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        micActive = try values.decodeIfPresent(Bool.self, forKey: .micActive)
        cameraActive = try values.decodeIfPresent(Bool.self, forKey: .cameraActive)
        callActive = try values.decodeIfPresent(Bool.self, forKey: .callActive)
        screenSharing = try values.decodeIfPresent(Bool.self, forKey: .screenSharing)
        onBattery = try values.decodeIfPresent(Bool.self, forKey: .onBattery)
        externalDisplayConnected = try values.decodeIfPresent(Bool.self, forKey: .externalDisplayConnected)
        wifiSSID = try values.decodeIfPresent([String].self, forKey: .wifiSSID)
        frontApp = try values.decodeIfPresent([String].self, forKey: .frontApp)
        meetingInProgress = try values.decodeIfPresent(Bool.self, forKey: .meetingInProgress)
        manual = try values.decodeIfPresent(Bool.self, forKey: .manual)
    }

    var isManual: Bool { manual == true }
    var isAutomatic: Bool { !isManual && !checks(AutopilotFacts()).isEmpty }
    var watchesWiFi: Bool { wifiSSID != nil }
    var watchesMeetings: Bool { meetingInProgress != nil }

    func matches(_ facts: AutopilotFacts, match: AutopilotReflex.Match) -> Bool {
        let checks = checks(facts)
        guard !isManual, !checks.isEmpty else { return false }
        return match == .all ? checks.allSatisfy { $0 } : checks.contains(true)
    }

    private func checks(_ facts: AutopilotFacts) -> [Bool] {
        var checks: [Bool?] = [micActive.map { $0 == facts.microphone }, cameraActive.map { $0 == facts.camera },
                               callActive.map { $0 == facts.callActive }, screenSharing.map { $0 == facts.screenSharing },
                               onBattery.map { $0 == facts.onBattery }, externalDisplayConnected.map { $0 == facts.externalDisplay },
                               meetingInProgress.map { $0 == facts.meeting }]
        checks.append(wifiSSID.map { names in facts.wifi.map(names.contains) ?? false })
        checks.append(frontApp.map { patterns in
            guard let app = facts.frontApp?.lowercased() else { return false }
            return patterns.contains { pattern in
                let pattern = pattern.lowercased()
                return pattern.hasSuffix("*") ? app.hasPrefix(String(pattern.dropLast())) : app == pattern
            }
        })
        return checks.compactMap { $0 }
    }
}

/// What a reflex changes while it runs. Autopilot notes how each was before and puts it back when the reflex stops,
/// unless you changed it yourself in the meantime.
struct AutopilotActions: Decodable, Equatable, Sendable {
    /// In `rewind`, the call app that runs now.
    static let callApp = "callApp"

    var pauseMedia = false
    var duck = false
    var muteApps: [String] = []
    var rewind: [String] = []
    var keepAwake = false
    var hideDesktopIcons = false
    var hud: [ContextualHUDItem]?
    /// The name of a profile to use, which must exist, except for a preset's.
    var profile: String?
    var hideWidgets: [String] = []
    var tuckDocked = false
    var maskShelf = false
    /// The name of an output device, such as MacBook Pro Speakers.
    var audioOutput: String?
    /// The built-in display's brightness, from 0 to 1.
    var brightness: Double?
    var command: String?
    var revertCommand: String?
    /// Forgets the rewound sound once the reflex stops.
    var clearRewind = false

    enum CodingKeys: String, CodingKey, CaseIterable {
        case pauseMedia, duck, muteApps, rewind, keepAwake, hideDesktopIcons, hud, profile, hideWidgets, tuckDocked, maskShelf, audioOutput
        case brightness, command, revertCommand, clearRewind
    }

    init(pauseMedia: Bool = false, duck: Bool = false, muteApps: [String] = [], rewind: [String] = [], keepAwake: Bool = false,
         hideDesktopIcons: Bool = false, hud: [ContextualHUDItem]? = nil, profile: String? = nil, hideWidgets: [String] = [],
         tuckDocked: Bool = false, maskShelf: Bool = false, audioOutput: String? = nil, brightness: Double? = nil, command: String? = nil,
         revertCommand: String? = nil, clearRewind: Bool = false) {
        self.pauseMedia = pauseMedia
        self.duck = duck
        self.muteApps = muteApps
        self.rewind = rewind
        self.keepAwake = keepAwake
        self.hideDesktopIcons = hideDesktopIcons
        self.hud = hud
        self.profile = profile
        self.hideWidgets = hideWidgets
        self.tuckDocked = tuckDocked
        self.maskShelf = maskShelf
        self.audioOutput = audioOutput
        self.brightness = brightness
        self.command = command
        self.revertCommand = revertCommand
        self.clearRewind = clearRewind
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pauseMedia = try values.decodeIfPresent(Bool.self, forKey: .pauseMedia) ?? false
        duck = try values.decodeIfPresent(Bool.self, forKey: .duck) ?? false
        muteApps = try values.decodeIfPresent([String].self, forKey: .muteApps) ?? []
        rewind = try values.decodeIfPresent([String].self, forKey: .rewind) ?? []
        keepAwake = try values.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? false
        hideDesktopIcons = try values.decodeIfPresent(Bool.self, forKey: .hideDesktopIcons) ?? false
        hud = try values.decodeIfPresent([ContextualHUDItem].self, forKey: .hud)
        profile = try values.decodeIfPresent(String.self, forKey: .profile)
        hideWidgets = try values.decodeIfPresent([String].self, forKey: .hideWidgets) ?? []
        tuckDocked = try values.decodeIfPresent(Bool.self, forKey: .tuckDocked) ?? false
        maskShelf = try values.decodeIfPresent(Bool.self, forKey: .maskShelf) ?? false
        audioOutput = try values.decodeIfPresent(String.self, forKey: .audioOutput)
        brightness = try values.decodeIfPresent(Double.self, forKey: .brightness)
        command = try values.decodeIfPresent(String.self, forKey: .command)
        revertCommand = try values.decodeIfPresent(String.self, forKey: .revertCommand)
        clearRewind = try values.decodeIfPresent(Bool.self, forKey: .clearRewind) ?? false
        if let brightness, !(0...1).contains(brightness) {
            throw DecodingError.dataCorruptedError(forKey: .brightness, in: values, debugDescription: "brightness is 0 to 1.")
        }
    }

    var isEmpty: Bool { self == AutopilotActions(clearRewind: clearRewind) }
}
