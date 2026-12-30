import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var macOSVersion = MacOSVersion()
}

struct GeneralSettingsView: View {
    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }
    @Environment(\.macOSVersion) private var macOSVersion
    /// Observed, so the setup row's reminder to finish setup updates while Settings is open.
    @AppStorage(SetupProgress.skippedKey) private var setupSkipped = false
    @AppStorage(SetupProgress.completedKey) private var setupCompleted = false
    @State private var managerGap: ManagerGap?
    @State private var positionScreen: ScreenKind?

    var body: some View {
        let section = editor.section
        VStack(spacing: 0) {
            SettingsPageHeader(section.rawValue) {
                if section == .position { EditingMenu(editor: editor, screen: $positionScreen) }
            }
            if section == .position { EditingScopeLine(editor: editor, screen: $positionScreen, kept: "position") }
            Divider()
            ScrollViewReader { scroll in
                SettingsScrollView { _ in
                    VStack(spacing: 0) {
                        switch section {
                        case .workspaces: workspaces
                        case .assistants: AssistantsSettings(editor: editor)
                        case .permissions: access
                        case .configuration: configuration
                        case .motion: motion
                        case .position: position
                        default: general
                        }
                    }
                    .font(.system(size: 13))
                    .padding(.bottom, 28)
                }
                .task(id: editor.searchTarget) {
                    if let target = editor.searchTarget {
                        // A screen's own position settings don't list these, which apply to every screen.
                        if [.barVisibility, .menuBar, .windows].contains(SettingsSearchResult(rawValue: target)) { positionScreen = nil }
                        await Task.yield()
                        if Task.isCancelled { return }
                        scroll.scrollTo(target, anchor: .top)
                        editor.searchHighlight = target
                        editor.searchTarget = nil
                    }
                }
            }
        }
    }

    private var bar: StyleFields {
        StyleFields(store: store, path: "bar",
            values: (try? store.effectiveDocument["bar"]?.decoded([String: ConfigurationValue].self)) ?? [:],
            set: { editor.change(ConfigurationEdit(action: .bar, properties: $0)) },
            unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["bar": .object($0)])) })
    }

    @ViewBuilder private var general: some View {
        SettingsGroup("Startup") {
            LoginItemSettings()
        }
        .searchTarget(SettingsSearchResult.login.id)
        SettingsGroup("Updates") {
            AboutView(update: store.update).rows
            SettingRow(title: "Notify about package updates", hint: "Show a dismissible button in the bar. Checks hourly.") {
                Toggle("Notify about package updates", isOn: Binding(get: { store.packageLibrary.notifiesAboutUpdates },
                                                                    set: { store.packageLibrary.notifiesAboutUpdates = $0 }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        }
        .searchTarget(SettingsSearchResult.updates.id)
        SettingsGroup("Uninstall") {
            UninstallSettings(store: store)
        }
        .searchTarget(SettingsSearchResult.uninstall.id)
    }

    private var position: some View {
        let bar = editor.fields(["bar"], on: nil, values: editor.values("bar", on: nil))
        return PositionSettings(editor: editor, screen: $positionScreen) {
            SettingsGroup("Bar visibility") {
                bar.autoHideStableBar()
                bar.showOnFullScreen()
            }
            .searchTarget(SettingsSearchResult.barVisibility.id)
            SettingsGroup("Native menu bar") {
                MenuBarAutoHideSettings()
                bar.number("Reveal delay", "menuBarRevealDelay", default: 0, in: 0...10000, step: 100, unit: "ms",
                           hint: "Where StableBar auto-hides at the top, push up instead of waiting. 0 adds no delay. Requires Accessibility access.")
                bar.toggle("Always hide", "hideMenuBar", default: false,
                           hint: "Keep the macOS menu bar invisible while StableBar runs, even at the top edge.")
            }
            .searchTarget(SettingsSearchResult.menuBar.id)
            SettingsGroup("Windows and notifications") {
                bar.toggle("Keep windows clear of the bar", "keepWindowsClear", default: false,
                           hint: "Moves windows clear on displays where StableBar stays visible. Leave off if your window manager sets gaps.")
                if let managerGap {
                    HStack(spacing: 8) {
                        Label("\(managerGap.warning) \(managerGap.setting)", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(SettingsPalette.warning)
                        Spacer()
                        if let file = managerGap.configuration {
                            Button("Open \(file.lastPathComponent)") { openInTextEditor(file) }
                        }
                        Button("Check Again") { Task { await checkManagerGap() } }
                    }
                    .groupRow()
                }
                NotificationClearanceSettings(bar: bar, macOSVersion: macOSVersion)
            }
            .searchTarget(SettingsSearchResult.windows.id)
            .task(id: store.configuration?.bar.revealOnHover) { await checkManagerGap() }
        }
    }

    @ViewBuilder private var motion: some View {
        let bar = self.bar
        SettingsGroup("Hover") {
            bar.number("Delay", "hoverDelay", default: 400, in: 0...2000, step: 50, unit: "ms",
                       hint: "Wait before tooltips, hover controls and hover popups open. Once one shows, the next widget's opens at once.")
            bar.toggle("Open hover controls inline", "inlineHoverControls", default: false,
                       hint: "Hovering a slider widget, such as Sound, widens it in the bar instead of opening a tooltip.")
        }
        .searchTarget(SettingsSearchResult.hover.id)
        SettingsGroup("Animation") {
            let motion = (try? bar.values["motion"]?.decoded(BarMotion.self)) ?? .smooth
            bar.row("Motion", "motion") { _ in
                MotionPicker(selection: bar.stringBinding("motion", default: BarMotion.smooth.rawValue))
            }
            bar.choice("Popups", "popupTransition", choices: PopupTransition.allCases.map(\.rawValue), default: motion.popupTransition.rawValue)
            bar.toggle("Morph between popups", "morphPopups", default: true,
                       hint: "Opening another widget's popup or tooltip moves the open one into it.")
            bar.toggle("Sounds", "sounds", default: false,
                       hint: "Controls in popups click as a slider catches on a step and thunk as they hit an end, where a trackpad ticks.")
        }
        .searchTarget(SettingsSearchResult.animation.id)
        SettingsGroup("Trackpad gestures") {
            TrackpadSettings(editor: editor)
        }
        .searchTarget(SettingsSearchResult.trackpad.id)
    }

    private var workspaces: some View {
        SettingsGroup("Workspaces") {
            WorkspaceManagerSettings(editor: editor)
            connection
        }
        .searchTarget(SettingsSearchResult.workspaces.id)
    }

    private var access: some View {
        SettingsGroup("Access") {
            let finishing = SetupProgress.offersToFinish(skipped: setupSkipped, completed: setupCompleted)
            SettingRow(title: finishing ? "Finish setting up" : "Run setup again",
                       hint: (finishing ? "You skipped setup. It sets" : "Sets") + " up your widgets, theme and placement, and asks for the access your bar needs.") {
                Button("Open setup…") { NSApp.sendAction(#selector(AppDelegate.showSetup), to: NSApp.delegate, from: nil) }
            }
            let permissions = requiredPermissions
            if permissions.isEmpty {
                SettingRow(title: "Your current widgets don't need extra access") {}
            } else {
                VStack(spacing: 16) { SourcePermissionList(permissions: permissions) }.groupRow()
            }
            if store.configuration?.usesSpacesWorkspaces == true {
                DesktopShortcutSettings(workspaces: store.workspaceStore).groupRow()
            }
        }
        .searchTarget(SettingsSearchResult.access.id)
    }

    @ViewBuilder private var configuration: some View {
        SettingsGroup("Configuration file") {
            row {
                Text(store.configurationStore.configurationURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            } control: {
                Button("Open", action: store.openConfiguration)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.configurationStore.configurationURL]) }
                Button("Reload", action: store.configurationStore.reloadConfiguration)
            }
            ICloudSyncSettings(store: store)
        }
        .searchTarget(SettingsSearchResult.configuration.id)
        SettingsGroup("Command line") {
            CommandLineToolSettings()
        }
        .searchTarget(SettingsSearchResult.commandLine.id)
    }

    private var connection: some View {
        let workspaces = store.workspaceStore
        let (status, color): (String, Color) = switch workspaces.connectionStatus {
        case let .failed(error): (error, .red)
        case .connected: ("Connected", SettingsPalette.success)
        case .notInUse: ("Not in use", .secondary)
        }
        return row {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(status).textSelection(.enabled)
            }
        } control: {
            Button("Reconnect", action: workspaces.reconnect).disabled(!workspaces.isRunning)
        }
    }

    private func checkManagerGap() async {
        guard let configuration = store.configuration else { return }
        let gap = await store.windowClearance.checkManagerGap(configuration)
        if !Task.isCancelled { managerGap = gap }
    }

    private func row<Label: View, Control: View>(@ViewBuilder label: () -> Label, @ViewBuilder control: () -> Control) -> some View {
        LabeledContent {
            HStack(spacing: 8) { control() }
        } label: {
            label()
        }
    }

    private var requiredPermissions: [SourcePermission] {
        var permissions = store.registry.permissions(for: store.configuration)
        if store.configuration?.bar.keepWindowsClear == true
            || (macOSVersion.supportsNotificationClearance && store.configuration?.bar.keepNotificationsClear == true)
            || (store.configuration?.bar.menuBarRevealDelay ?? 0) > 0 || store.menuBarDelay.needsPush {
            permissions.removeAll { $0.privacyPane == SourcePermission.accessibility.privacyPane }
            permissions.append(SourcePermission(title: "Accessibility",
                detail: "StableBar needs access to move windows and notifications, show app menus, and delay the native menu bar.",
                symbol: "accessibility", privacyPane: "Privacy_Accessibility"))
        }
        return permissions
    }
}

/// Keeps a shared configuration's saved value visible even where notification clearance isn't available.
struct NotificationClearanceSettings: View {
    let bar: StyleFields
    let macOSVersion: MacOSVersion

    var hint: String { macOSVersion.supportsNotificationClearance ? "macOS 26 and later" : "Needs macOS 26 or later." }

    var body: some View {
        bar.toggle("Keep notifications clear of the bar", "keepNotificationsClear", default: false, hint: hint)
            .disabled(!macOSVersion.supportsNotificationClearance)
    }
}

struct SettingsSectionTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
    }
}

private struct MotionPicker: View {
    @Binding var selection: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            // Where the five segments would leave the row's title no room, the menu other choices use takes their place.
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented).labelsHidden().fixedSize()
                SettingsMenu(title: "Motion", selectedTitle: selection.capitalized) { picker.pickerStyle(.inline) }
            }
            Text(description).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var picker: some View {
        Picker("Motion", selection: $selection) {
            ForEach(BarMotion.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0.rawValue) }
        }
    }

    private var description: String {
        if reduceMotion { return "Reduce Motion is on in macOS" }
        switch BarMotion(rawValue: selection) ?? .smooth {
        case .none: return "Controls fade in place"
        case .subtle: return "Short, gentle movement"
        case .smooth: return "Glides to a stop"
        case .snappy: return "Quick and responsive"
        case .bouncy: return "Springs past the target and settles"
        }
    }
}
