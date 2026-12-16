import Foundation

/// `commandPalette`: whether the palette is on, the shortcut and the modifier pressed twice that open it anywhere, where
/// its commands come from, how many it lists and its clipboard history.
struct CommandPaletteConfiguration: Decodable, Equatable, Sendable {
    enum Source: String, CaseIterable, Decodable, Sendable {
        case menus, menuBarItems, windows, apps, dockedApps, toggles, audio, popups, reflexes, stableBar
    }

    /// Off by default: nothing opens the palette and it doesn't follow the app in front.
    var enabled = false
    /// Such as `cmd+shift+space`; nil leaves the palette to the command line, the StableBar menu and the HUD.
    var hotkey: HotKeyShortcut?
    /// A modifier pressed twice, such as `right cmd`, which opens the palette too.
    var doublePress: DoublePressKey?
    var sources: [Source] = Source.allCases
    var limit = 60
    var clipboard = ClipboardHistoryConfiguration()

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, hotkey, doublePress, sources, limit, clipboard
    }

    init(enabled: Bool = false) {
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hotkey = try values.decodeHotkey(forKey: .hotkey)
        doublePress = try values.decodeDoublePress(forKey: .doublePress)
        // Files written before `enabled` existed turned the palette on by giving it a shortcut or a double press.
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? (hotkey != nil || doublePress != nil)
        sources = try values.decodeIfPresent([Source].self, forKey: .sources) ?? Source.allCases
        let limit = try values.decodeIfPresent(Int.self, forKey: .limit) ?? 60
        guard (5...500).contains(limit) else {
            throw DecodingError.dataCorruptedError(forKey: .limit, in: values, debugDescription: "The palette lists 5 to 500 commands.")
        }
        self.limit = limit
        clipboard = try values.decodeIfPresent(ClipboardHistoryConfiguration.self, forKey: .clipboard) ?? ClipboardHistoryConfiguration()
    }

    /// The clipboard history's double press while it's on, unless the palette's own uses the same key, which then opens
    /// the palette only, so one double press never opens both.
    var clipboardDoublePress: DoublePressKey? {
        guard clipboard.enabled, let key = clipboard.doublePress else { return nil }
        return doublePress?.overlaps(key) == true ? nil : key
    }
}

/// `commandPalette.clipboard`: the clipboard history, which the palette lists from its own shortcut or double press. It
/// keeps text and images, in memory, for `hours`, and leaves out what `ignoreApps` copy, besides the password managers.
struct ClipboardHistoryConfiguration: Decodable, Equatable, Sendable {
    var enabled = false
    var hotkey: HotKeyShortcut?
    var doublePress: DoublePressKey?
    var limit = 50
    var hours = 24
    /// Bundle identifiers of apps whose copies it leaves out.
    var ignoreApps: [String] = []

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, hotkey, doublePress, limit, hours, ignoreApps
    }

    init(enabled: Bool = false) {
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        hotkey = try values.decodeHotkey(forKey: .hotkey)
        doublePress = try values.decodeDoublePress(forKey: .doublePress)
        limit = try values.decodeIfPresent(Int.self, forKey: .limit) ?? 50
        guard (5...500).contains(limit) else {
            throw DecodingError.dataCorruptedError(forKey: .limit, in: values, debugDescription: "The clipboard history keeps 5 to 500 copies.")
        }
        hours = try values.decodeIfPresent(Int.self, forKey: .hours) ?? 24
        guard (1...168).contains(hours) else {
            throw DecodingError.dataCorruptedError(forKey: .hours, in: values, debugDescription: "The clipboard history keeps copies 1 to 168 hours.")
        }
        ignoreApps = try values.decodeIfPresent([String].self, forKey: .ignoreApps) ?? []
    }
}

extension KeyedDecodingContainer {
    func decodeHotkey(forKey key: Key) throws -> HotKeyShortcut? {
        guard let text = try decodeIfPresent(String.self, forKey: key) else { return nil }
        guard let shortcut = HotKeyShortcut(text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self,
                debugDescription: "A hotkey is modifiers and a key joined with +, such as cmd+shift+space or ctrl+opt+p.")
        }
        return shortcut
    }

    fileprivate func decodeDoublePress(forKey key: Key) throws -> DoublePressKey? {
        guard let text = try decodeIfPresent(String.self, forKey: key) else { return nil }
        guard let double = DoublePressKey(text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self,
                debugDescription: "doublePress is a modifier key, cmd, opt, ctrl, shift or fn, with left or right before any but fn for one side, such as right cmd.")
        }
        return double
    }
}

/// `contextualHUD`: the strips the contextual HUD widget shows for the app in front, from its built-in presets and
/// the person's own rules, which come first.
struct ContextualHUDConfiguration: Decodable, Equatable, Sendable {
    enum Preset: String, CaseIterable, Decodable, Sendable {
        /// Call apps: what the camera and microphone do, the microphone's level, a mute, the camera mirror, the meeting's
        /// countdown and a replay.
        case call
        /// Browsers: the tab's sound, its volume and its boost, a clean copy of its address and Picture in Picture.
        case browser
        /// Editors, terminals and developer tools: the branch and CI of the project in front, the palette and the
        /// docked apps.
        case editor

        var rule: ContextualHUDRule {
            switch self {
            case .call:
                ContextualHUDRule(id: "call", title: "Call", apps: DuckingRule.callApps,
                                  items: [.builtIn(.privacy), .builtIn(.micLevel), .builtIn(.micMute), .builtIn(.cameraMirror),
                                          .builtIn(.meeting), .builtIn(.replay)])
            case .browser:
                ContextualHUDRule(id: "browser", title: "Browser",
                                  apps: ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
                                         "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.Browser", "company.thebrowser.dia",
                                         "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen",
                                         "com.kagi.kagimacOS", "org.chromium.Chromium", "com.ardia.browser"],
                                  items: [.builtIn(.appMute), .builtIn(.appVolume), .builtIn(.appBoost), .builtIn(.cleanURL), .builtIn(.pip)])
            case .editor:
                ContextualHUDRule(id: "editor", title: "Editor",
                                  apps: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.apple.dt.Xcode", "dev.zed.Zed",
                                         "com.todesktop.230313mzl4w4u92", "com.sublimetext.4", "com.jetbrains.*", "com.google.android.studio",
                                         "com.panic.Nova", "com.exafunction.windsurf", "com.apple.Terminal", "com.googlecode.iterm2",
                                         "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "com.github.wez.wezterm", "net.kovidgoyal.kitty",
                                         "org.alacritty", "com.superlogical.rex"],
                                  categories: ["developer-tools"],
                                  items: [.builtIn(.git), .builtIn(.ci), .builtIn(.palette), .builtIn(.tuckDocked)])
            }
        }
    }

    var presets: [Preset] = Preset.allCases
    /// Seconds an app stays in front before its strip shows, so switching through apps doesn't flash strips.
    var settle = 0.3
    var rules: [ContextualHUDRule] = []

    enum CodingKeys: String, CodingKey, CaseIterable {
        case presets, settle, rules
    }

    init() {}

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        presets = try values.decodeIfPresent([Preset].self, forKey: .presets) ?? Preset.allCases
        let settle = try values.decodeIfPresent(Double.self, forKey: .settle) ?? 0.3
        guard (0...5).contains(settle) else {
            throw DecodingError.dataCorruptedError(forKey: .settle, in: values, debugDescription: "settle is 0 to 5 seconds.")
        }
        self.settle = settle
        rules = try values.decodeIfPresent([ContextualHUDRule].self, forKey: .rules) ?? []
        let ids = rules.map(\.id)
        if Set(ids).count != ids.count {
            throw DecodingError.dataCorruptedError(forKey: .rules, in: values, debugDescription: "Each contextual HUD rule needs its own id.")
        }
    }

    /// The person's rules, then the presets', in the order they're checked.
    var allRules: [ContextualHUDRule] { rules + presets.map(\.rule) }
}

/// A strip of the contextual HUD and the apps it shows for: by bundle identifier, with `*` at the end for any that
/// begins so, or by the App Store category the app declares, such as `developer-tools`.
struct ContextualHUDRule: Decodable, Equatable, Sendable {
    let id: String
    var title: String?
    var apps: [String] = []
    var categories: [String] = []
    var items: [ContextualHUDItem]

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, title, apps, categories, items
    }

    init(id: String, title: String? = nil, apps: [String] = [], categories: [String] = [], items: [ContextualHUDItem]) {
        self.id = id
        self.title = title
        self.apps = apps
        self.categories = categories
        self.items = items
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        apps = try values.decodeIfPresent([String].self, forKey: .apps) ?? []
        categories = try values.decodeIfPresent([String].self, forKey: .categories) ?? []
        items = try values.decode([ContextualHUDItem].self, forKey: .items)
        guard !id.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "A contextual HUD rule needs an id.")
        }
        guard !apps.isEmpty || !categories.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .apps, in: values, debugDescription: "A contextual HUD rule needs apps or categories.")
        }
        guard !items.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .items, in: values, debugDescription: "A contextual HUD rule needs items.")
        }
    }

    /// Whether the rule covers the app with this bundle identifier and App Store category, such as
    /// `public.app-category.developer-tools`.
    func matches(bundleID: String, category: String?) -> Bool {
        let app = bundleID.lowercased()
        if apps.contains(where: { pattern in
            let pattern = pattern.lowercased()
            return pattern.hasSuffix("*") ? app.hasPrefix(String(pattern.dropLast())) : app == pattern
        }) { return true }
        guard let category = category?.lowercased() else { return false }
        return categories.contains { $0.lowercased() == category || "public.app-category." + $0.lowercased() == category }
    }
}

/// A button of a contextual HUD strip: one StableBar knows, by name, or the person's own, which runs a command or
/// presses a menu item of the app in front, such as `File › Export…`.
enum ContextualHUDItem: Decodable, Equatable, Sendable {
    enum BuiltIn: String, CaseIterable, Decodable, Sendable {
        /// Lights while the microphone or camera is in use.
        case privacy
        /// Shows ON AIR while the microphone or camera is in use.
        case onAir
        case micMute, cameraMirror
        /// The microphone's level as it hears you, live.
        case micLevel
        /// Plays the app's last 15 seconds again from its rewind buffer.
        case replay
        case appMute, appVolume, appBoost
        /// Ducks other sounds, or stops.
        case duck
        case palette
        /// Tucks every docked app away.
        case tuckDocked
        /// The branch of the project in the front window and how many files changed.
        case git
        /// Whether GitHub Actions pass on the project's current commit.
        case ci
        /// Copies the front tab's address without its tracking parameters.
        case cleanURL
        /// Puts the front tab's video in Picture in Picture.
        case pip
        /// The time to the next meeting, or left in the current one.
        case meeting
    }

    case builtIn(BuiltIn)
    case custom(title: String, symbol: String?, command: String?, menu: String?)

    enum CodingKeys: String, CodingKey, CaseIterable {
        case title, symbol, command, menu
    }

    init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            guard let builtIn = BuiltIn(rawValue: name) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Unknown HUD item \(name). Use one of \(BuiltIn.allCases.map(\.rawValue).joined(separator: ", ")), or an object."))
            }
            self = .builtIn(builtIn)
            return
        }
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let command = try values.decodeIfPresent(String.self, forKey: .command)
        let menu = try values.decodeIfPresent(String.self, forKey: .menu)
        guard (command == nil) != (menu == nil) else {
            throw DecodingError.dataCorruptedError(forKey: .command, in: values, debugDescription: "A HUD item runs a command or presses a menu item, one of the two.")
        }
        self = .custom(title: try values.decode(String.self, forKey: .title), symbol: try values.decodeIfPresent(String.self, forKey: .symbol),
                       command: command, menu: menu)
    }

    /// A menu item's path as written, such as `File › Export…` or `File > Export...`, split into its titles.
    static func menuPath(_ text: String) -> [String] {
        text.replacingOccurrences(of: "›", with: ">").split(separator: ">")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
