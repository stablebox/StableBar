import Foundation

enum SettingsSearchResult: String, CaseIterable, Identifiable {
    case login, barVisibility, menuBar, windows, hover, commandPalette, contextualHUD, dropZone, autopilot, agents, sound, workspaces, access, configuration, commandLine, updates, help, feedback, uninstall
    case barSize, barLook, barPlacement, screenSetups, everyWidget, everyGroup, widgetContent, widgetStyle, widgetBehavior, addWidget
    case theme, colors, glass, popups, animation, roles, workspaceStyle, modeAliases
    case profiles, library, store, packageSources, status

    var id: String { rawValue }
    var title: String { details.0 }
    var section: CustomizationSection { details.1 }
    var path: String { details.2 }

    private var details: (String, CustomizationSection, String, String) {
        switch self {
        case .login: ("Open at login", .general, "General", "startup launch")
        case .barVisibility: ("Auto-hide StableBar and show on full-screen apps", .general, "General › Bar visibility",
                              "autohide auto hide reveal hover push top edge display monitor fullscreen full screen spaces")
        case .menuBar: ("Native menu bar auto-hide and reveal delay", .general, "General › Native menu bar", "macOS automatically hide show hover throttle wait seconds milliseconds accessibility always invisible")
        case .windows: ("Keep windows clear of the bar", .general, "General", "windows notifications overlap clearance accessibility")
        case .hover: ("Hover delay and controls", .general, "General › Hover", "tooltip wait milliseconds popup inline slider volume")
        case .commandPalette: ("Command palette", .labs, "Labs › Command palette",
                               "labs experimental fuzzy search menus commands shortcut hotkey double press keyboard launcher turn on off sources files suggestions favorites last search web google")
        case .contextualHUD: ("Contextual HUD strips", .labs, "Labs › Contextual HUD",
                              "labs experimental hud widget strip buttons call browser editor app in front settle delay")
        case .dropZone: ("Drop zone and shelf", .labs, "Labs › Drop zone",
                         "labs experimental drag drop files images shelf airdrop share convert jpeg png webp exif metadata")
        case .autopilot: ("Autopilot reflexes", .labs, "Labs › Autopilot",
                          "labs experimental reflex automation call meeting zoom presets screen share shield presentation battery desk external display portable")
        case .agents: ("Coding agents", .labs, "Labs › Coding agents",
                       "labs experimental claude code codex ai agent session hook approve deny permission request worktree open popup")
        case .sound: ("Sound ducking", .labs, "Labs › Sound", "labs experimental audio duck music lower call microphone volume mixer")
        case .workspaces: ("Workspace manager", .general, "General", "aerospace yabai omniwm rift kiwidesk spaces mission control desktops source rescan reconnect connection")
        case .access: ("Permissions and setup", .general, "General › Access", "access accessibility device control data system app protection override privacy security calendar location automation denied desktop shortcuts keyboard spaces setup onboarding getting started run again")
        case .configuration: ("Configuration file", .general, "General", "json path reload finder temporary icloud sync macs")
        case .commandLine: ("Install the stablebar command", .general, "General › Command line", "terminal shell path cli script usr local bin")
        case .updates: ("Updates", .general, "General", "version release beta stable automatic download about package notification")
        case .help: ("Help and questions", .help, "Help", "onboarding setup guide star github questions answers faq")
        case .feedback: ("Send feedback", .help, "Help › Send feedback", "bug idea issue report github post")
        case .uninstall: ("Uninstall StableBar", .general, "General › Uninstall", "remove delete trash app menu bar auto-hide restore login keychain homebrew")
        case .barSize: ("Bar height, side inset and margin", .appearance, "Appearance › Bar", "tall size px pt radius rounded corners inset spacing margin floating sides top bottom")
        case .barLook: ("Bar background and border", .appearance, "Appearance › Bar", "look color fill gradient edges line corners")
        case .barPlacement: ("Bar position", .appearance, "Appearance › Bar",
                            "placement position top bottom edge display below the menu bar offset")
        case .screenSetups: ("Own bar for these screens", .widgets, "Widgets › Screens", "screen setup monitor laptop vertical shared external")
        case .everyWidget: ("Look of every widget", .appearance, "Appearance › Widgets", "defaults font size color padding corners shadow px pt")
        case .everyGroup: ("Look of every group", .appearance, "Appearance › Groups", "groups defaults background border corners padding spacing px pt")
        case .widgetContent: ("Widget content", .widgets, "Widgets › Widget › Content", "bar text icon clock date format package settings location units")
        case .widgetStyle: ("Widget style", .widgets, "Widgets › Widget › Style", "bar color gradient font size padding corners border px pt")
        case .widgetBehavior: ("Widget clicks, screens and position", .widgets, "Widgets › Widget › Behavior", "bar click popup hover screens display position tooltip hide")
        case .addWidget: ("Add a widget", .widgets, "Widgets › Add widget", "bar new widget clock battery calendar store package")
        case .theme: ("Theme", .appearance, "Appearance", "light dark automatic appearance wallpaper browse look save copy duplicate")
        case .colors: ("Theme colors", .appearance, "Appearance › Theme colors", "tokens accent text surface palette contrast readable background")
        case .glass: ("Liquid Glass", .appearance, "Appearance › Bar", "transparency see-through blur glass tint")
        case .popups: ("Popup colors and spacing", .appearance, "Appearance › Popups", "popover background border shadow weight padding spacing gap margin offset px pt")
        case .animation: ("Animation", .general, "General › Animation", "motion smooth subtle snappy bouncy speed spring response damping transition fade unfold slide zoom popup morph sounds click haptic")
        case .roles: ("Presentation roles", .appearance, "Appearance › Advanced", "role time status style")
        case .workspaceStyle: ("Workspace look", .appearance, "Appearance › Widgets", "defaults indicator empty focused")
        case .modeAliases: ("AeroSpace mode names", .appearance, "Appearance › Advanced", "mode aliases mapping")
        case .profiles: ("Profiles", .profiles, "Profiles", "automatic conditions app battery power dark external display pinned delete remove")
        case .library: ("Installed packages", .packages, "Store › Installed", "package version update uninstall settings credentials local folder built-in")
        case .store: ("Get widgets and themes from the Store", .packages, "Store", "store install download")
        case .packageSources: ("Package sources", .packages, "Store › Sources", "private team company source repository index token gitlab github")
        case .status: ("Status and troubleshooting", .help, "Help › Status", "diagnostics error failed refresh snapshot event crash quit unexpectedly report bug issue")
        }
    }

    func matches(_ query: String) -> Bool {
        let text = "\(title) \(path) \(details.3)"
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains($0) }
    }
}
