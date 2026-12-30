import Foundation

enum SettingsSearchResult: String, CaseIterable, Identifiable {
    case login, barVisibility, menuBar, windows, hover, commandPalette, contextualHUD, describeWidget, dropZone, autopilot, agents, sound, workspaces, assistants, access, configuration, commandLine, updates, help, feedback, support, uninstall
    case barSize, barLook, barPlacement, screenSetups, everyWidget, everyGroup, clockFormat, later, widgetContent, widgetStyle, widgetBehavior, addWidget
    case theme, colors, glass, popups, animation, trackpad, roles, workspaceStyle, modeAliases
    case profiles, library, store, packageUpdates, packageSources, status

    var id: String { rawValue }
    var title: String { details.0 }
    var section: CustomizationSection { details.1 }
    var path: String { details.2.isEmpty ? section.rawValue : "\(section.rawValue) › \(details.2)" }

    private var details: (String, CustomizationSection, String, String) {
        switch self {
        case .login: ("Open at login", .general, "", "startup launch")
        case .barVisibility: ("Auto-hide StableBar and show on full-screen apps", .position, "Bar visibility",
                              "autohide auto hide reveal hover push top edge display monitor fullscreen full screen spaces")
        case .menuBar: ("Native menu bar auto-hide and reveal delay", .position, "Native menu bar", "macOS automatically hide show hover throttle wait seconds milliseconds accessibility always invisible")
        case .windows: ("Keep windows clear of the bar", .position, "Windows and notifications", "windows notifications overlap clearance accessibility")
        case .hover: ("Hover delay and controls", .motion, "Hover", "tooltip wait milliseconds popup inline slider volume")
        case .commandPalette: ("Command palette", .labs, "Command palette",
                               "labs experimental fuzzy search menus commands shortcut hotkey double press keyboard launcher turn on off sources files suggestions favorites last search web google")
        case .contextualHUD: ("Contextual HUD strips", .labs, "Contextual HUD",
                              "labs experimental hud widget strip buttons call browser editor app in front settle delay")
        case .describeWidget: ("Describe a widget", .labs, "Describe a widget",
                               "labs experimental ai claude code codex chatgpt antigravity gemini model build create make write own custom widget words script generate your widgets")
        case .dropZone: ("Drop zone and shelf", .labs, "Drop zone",
                         "labs experimental drag drop files images shelf airdrop share convert jpeg png webp heic exif metadata pdf video compress zip ocr screenshot pinned")
        case .autopilot: ("Autopilot reflexes", .labs, "Autopilot",
                          "labs experimental reflex automation call meeting zoom presets screen share shield presentation battery desk external display portable")
        case .agents: ("Coding agents", .labs, "Coding agents",
                       "labs experimental claude code codex ai agent session hook approve deny permission request worktree open popup")
        case .sound: ("Sound ducking", .labs, "Sound", "labs experimental audio duck music lower call microphone volume mixer")
        case .workspaces: ("Workspace manager", .workspaces, "", "aerospace yabai omniwm rift kiwidesk spaces mission control desktops source rescan reconnect connection")
        case .assistants: ("AI assistants", .assistants, "", "ai claude code codex chatgpt antigravity gemini sign in login account connect install model thinking default")
        case .access: ("Permissions and setup", .permissions, "", "access accessibility device control data system app protection override privacy security calendar location automation denied desktop shortcuts keyboard spaces setup onboarding getting started run again")
        case .configuration: ("Configuration file", .configuration, "Configuration file", "json path reload finder temporary icloud sync macs")
        case .commandLine: ("Install the stablebar command", .configuration, "Command line", "terminal shell path cli script usr local bin")
        case .updates: ("Updates", .general, "", "version release beta stable automatic download about package notification")
        case .help: ("Help and questions", .help, "", "onboarding setup guide questions answers faq")
        case .feedback: ("Send feedback", .help, "Send feedback", "bug idea issue report github post")
        case .support: ("Buy us a coffee or star StableBar", .support, "", "donate donation sponsor tip ko-fi kofi github")
        case .uninstall: ("Uninstall StableBar", .general, "Uninstall", "remove delete trash app menu bar auto-hide restore login keychain homebrew")
        case .barSize: ("Bar height, side inset and margin", .appearance, "Bar style", "tall size px pt radius rounded corners inset spacing margin floating sides top bottom")
        case .barLook: ("Bar background and border", .appearance, "Bar style", "look color fill gradient edges line corners")
        case .barPlacement: ("Bar position", .position, "Position",
                            "placement position top bottom edge display below the menu bar offset")
        case .screenSetups: ("Shared or separate bar", .screens, "", "screen setup monitor laptop vertical own external")
        case .everyWidget: ("Look of every widget", .appearance, "All widgets", "defaults font size color padding corners shadow px pt")
        case .everyGroup: ("Look of every group", .appearance, "All groups", "groups defaults background border corners padding spacing px pt")
        case .clockFormat: ("Clock format", .widgets, "Clock & date › Content", "time date hour seconds")
        case .later: ("Later", .widgets, "Later › Content", "timer reminder idea snooze history apple intelligence ai")
        case .widgetContent: ("Widget content", .widgets, "Widget › Content", "bar text icon package settings location units")
        case .widgetStyle: ("Widget style", .widgets, "Widget › Style", "bar color gradient font size padding corners border px pt")
        case .widgetBehavior: ("Widget clicks, screens and position", .widgets, "Widget › Behavior", "bar click popup hover screens display position tooltip hide")
        case .addWidget: ("Add a widget", .widgets, "Add widget", "bar new widget clock battery calendar store package")
        case .theme: ("Theme", .appearance, "", "light dark automatic appearance wallpaper browse look save copy duplicate")
        case .colors: ("Theme colors", .appearance, "Theme colors", "tokens accent text surface palette contrast readable background")
        case .glass: ("Liquid Glass", .appearance, "Bar style", "transparency see-through blur glass tint")
        case .popups: ("Popup colors and spacing", .appearance, "All popups", "popover background border shadow weight padding spacing gap margin offset px pt")
        case .animation: ("Animation", .motion, "Animation", "motion smooth subtle snappy bouncy speed spring response damping transition fade unfold slide zoom popup morph sounds click haptic")
        case .trackpad: ("Trackpad gestures", .motion, "Trackpad gestures", "trackpad gestures scroll scrub force touch deep click peek pop rotate shelf pull notch brightness volume boost workspaces sensitivity empty bar")
        case .roles: ("Presentation roles", .appearance, "Advanced", "role time status style")
        case .workspaceStyle: ("Workspace look", .appearance, "All widgets", "defaults indicator empty focused")
        case .modeAliases: ("AeroSpace mode names", .appearance, "Advanced", "mode aliases mapping")
        case .profiles: ("Profiles", .profiles, "", "automatic conditions app battery power dark external display pinned delete remove")
        case .library: ("Installed packages", .packages, "Installed", "package version update uninstall settings credentials local folder built-in")
        case .store: ("Get widgets and themes from the Store", .packages, "", "store install download")
        case .packageUpdates: ("Widget and theme updates", .packages, "Updates", "package version new install")
        case .packageSources: ("Package sources", .packages, "Sources", "private team company source repository index token gitlab github")
        case .status: ("Status and troubleshooting", .help, "Status", "diagnostics error failed refresh snapshot event crash quit unexpectedly report bug issue")
        }
    }

    static func results(for query: String) -> [Self] {
        allCases.filter { $0.matches(query) }.sorted {
            $0.title.localizedStandardContains(query) && !$1.title.localizedStandardContains(query)
        }
    }

    func matches(_ query: String) -> Bool {
        let text = "\(title) \(path) \(details.3)"
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains($0) }
    }
}
