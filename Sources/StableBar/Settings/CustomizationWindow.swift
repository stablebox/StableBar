import AppKit
import SwiftUI

@MainActor
final class CustomizationWindow: NSObject, NSWindowDelegate {
    private weak var store: BarStore?
    private var window: NSWindow?
    private var awaitingInitialFocus = false
    private(set) var editor: ConfigurationEditor?
    private let launchResume: ApplicationMoveLaunchResume
    /// Brings the window forward; tests keep it off screen.
    private let present: (NSWindow) -> Void
    private(set) lazy var applicationMove = ApplicationMoveController(error: launchResume.take(for: .settings)?.failure)

    init(store: BarStore? = nil, launchResume: ApplicationMoveLaunchResume = ApplicationMoveLaunchResume(),
         present: @escaping (NSWindow) -> Void = { window in
             NSApplication.shared.setActivationPolicy(.regular)
             NSApp.activate(ignoringOtherApps: true)
             window.makeKeyAndOrderFront(nil)
         }) {
        self.store = store
        self.launchResume = launchResume
        self.present = present
    }

    func show(store: BarStore, widgetID: String? = nil, groupID: String? = nil, section: CustomizationSection? = nil) {
        self.store = store
        store.widgetScripts.setInspectorOpen(true)
        if editor == nil {
            let editor = ConfigurationEditor(store: store, endEditing: { [weak self] in self?.window?.endEditing(for: nil) })
            self.editor = editor
            store.onEndCustomizationEditing = { [weak editor] in editor?.finishEditing() }
            store.onCustomizeProfile = { [weak editor] name in editor?.showProfile(name) }
        }
        if window == nil, let editor {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 760),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "StableBar Settings"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.delegate = self
            window.minSize = NSSize(width: 900, height: 620)
            window.isReleasedWhenClosed = false
            // Only the window's views keep the selection valid, and they were gone while it was closed.
            editor.keepSelection()
            window.contentView = NSHostingView(rootView: SettingsView(store: store, editor: editor,
                applicationMove: applicationMove, storePictures: StorePictures(files: StorePictureFiles(folder: StorePictureFiles.folder))))
            window.center()
            window.setFrameAutosaveName("StableBarSettings")
            store.windowClearance.keepClear(window)
            self.window = window
            awaitingInitialFocus = true
        }
        editor?.finishEditing()
        editor?.widgetTab = .content
        if let widgetID { editor?.showWidget(widgetID) }
        if let groupID { editor?.showGroup(groupID) }
        if let section { editor?.section = section }
        present(window!)
    }

    func showCrashes(store: BarStore) {
        show(store: store)
        editor?.showCrashes()
    }

    func showFeedback(store: BarStore) {
        show(store: store)
        editor?.showFeedback()
    }

    func showDescribed(_ id: String, store: BarStore) {
        show(store: store, section: .describeWidget)
        editor?.describedPage = .widget(id)
    }

    func showStatus(store: BarStore) {
        show(store: store)
        editor?.showStatus()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard awaitingInitialFocus, let window else { return }
        awaitingInitialFocus = false
        // AppKit's first text-field selection can open macOS suggestions before the user starts searching.
        window.makeFirstResponder(nil)
    }

    func windowWillClose(_ notification: Notification) {
        editor?.endProfileEditing()
        editor?.finishEditing()
        editor?.selectedPackageID = nil
        store?.configurationStore.flushCustomization()
        store?.configurationStore.showScreenSetup(ScreenSetup(NSScreen.screens.map(BarDisplay.init)))
        store?.customizationHistory.clearNotice()
        store?.widgetScripts.setInspectorOpen(false)
        if barShare.window == nil { NSApplication.shared.setActivationPolicy(.accessory) }
        // SwiftUI views in a closed window still observe the store and redraw. The editor outlives the window.
        window = nil
    }
}

enum CustomizationSection: String, Identifiable {
    case widgets = "Layout & widgets", appearance = "Appearance", position = "Position & visibility"
    case screens = "Screens", motion = "Hover & motion", profiles = "Profiles"
    case commandPalette = "Command palette", dropZone = "Drop zone", agents = "Coding agents"
    case packages = "Store", describeWidget = "Generate a widget", labs = "Labs"
    case general = "General", workspaces = "Workspace manager", assistants = "AI assistants", permissions = "Permissions"
    case configuration = "Configuration & sync", help = "Help & status", support = "Support StableBar"

    static let groups: [(title: String, sections: [Self])] = [
        ("Your bar", [.widgets, .appearance, .position, .screens, .motion, .profiles]),
        ("Features", [.commandPalette, .dropZone, .agents]),
        ("Explore", [.packages, .describeWidget, .labs]),
        ("StableBar", [.general, .workspaces, .assistants, .permissions, .configuration, .help, .support])
    ]

    var id: Self { self }

    func bannerError(customization: String?, configuration: String?) -> String? {
        if self != .packages && self != .help { return customization ?? configuration }
        return customization == configuration ? nil : customization
    }

    /// The configuration's warning, on the sections that show its error.
    func bannerWarning(_ warning: String?) -> String? {
        self != .packages && self != .help ? warning : nil
    }

    /// Whether the feature this section sets up is on in `configuration`. Coding agents show only through their widget, so
    /// they count as on while it's turned on.
    func isOn(in configuration: Configuration) -> Bool {
        switch self {
        case .commandPalette: configuration.commandPalette.enabled
        case .dropZone: configuration.dropZone.enabled
        case .agents: configuration.widgets.contains { $0.enabled && $0.content == .agents }
        default: false
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .widgets: "menubar.rectangle"
        case .appearance: "paintpalette"
        case .position: "rectangle.topthird.inset.filled"
        case .screens: "display.2"
        case .motion: "cursorarrow.motionlines"
        case .profiles: "switch.2"
        case .workspaces: "rectangle.3.group"
        case .assistants: "brain"
        case .permissions: "hand.raised"
        case .configuration: "folder"
        case .commandPalette: "command"
        case .dropZone: "tray.and.arrow.down"
        case .agents: "sparkles"
        case .packages: "bag"
        case .describeWidget: "sparkles.rectangle.stack"
        case .labs: "flask"
        case .help: "questionmark.circle"
        case .support: "heart"
        }
    }
}

struct SettingsView: View {
    let store: BarStore
    @Bindable var editor: ConfigurationEditor
    @State var applicationMove: ApplicationMoveController? = ApplicationMoveController()
    @State var storePictures = StorePictures()
    @State private var optionHeld = false
    @State private var flagsMonitor: Any?
    @State private var highlightedResult = 0

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 900
            HStack(spacing: 0) {
                if !compact {
                    SettingsNavigation(editor: editor, compact: false, highlightedResult: $highlightedResult)
                    Divider()
                }
                VStack(spacing: 0) {
                    if compact {
                        SettingsNavigation(editor: editor, compact: true, highlightedResult: $highlightedResult)
                        Divider()
                    }
                    if editor.editingProfile != nil {
                        ProfileEditingBanner(editor: editor).padding(12)
                    }
                    page
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .overlay(alignment: .bottom) { messages }
                    Divider()
                    footer
                }
            }
            .overlay(alignment: compact ? .topTrailing : .topLeading) {
                if !editor.search.isEmpty {
                    Color.clear.contentShape(Rectangle()).onTapGesture { editor.search = "" }
                        .padding(.top, 44)
                    SettingsSearchResults(editor: editor, highlightedResult: $highlightedResult).padding(.horizontal, 10).padding(.top, 44)
                }
            }
        }
        .frame(minWidth: 380)
        .background(SettingsPalette.background)
        .environment(store)
        .environment(applicationMove)
        .environment(\.showsValueSources, editor.showsValueSources || optionHeld)
        .environment(\.searchHighlight, editor.searchHighlight)
        .task(id: editor.searchHighlight) {
            guard editor.searchHighlight != nil else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            editor.searchHighlight = nil
        }
        .onAppear {
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                optionHeld = event.modifierFlags.contains(.option)
                return event
            }
        }
        .onDisappear {
            if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
            optionHeld = false
            storePictures.stop()
        }
        .onChange(of: editor.section) {
            editor.finishEditing()
            if editor.section != .packages { editor.selectedPackageID = nil }
            if ![.appearance, .packages].contains(editor.section) { storePictures.stop() }
        }
        .onChange(of: store.configuration?.widgets.map(\.id)) { editor.keepSelection() }
        .onChange(of: editor.search) { highlightedResult = 0 }
    }

    @ViewBuilder private var page: some View {
        switch editor.section {
        case .widgets, .screens: WidgetsView(editor: editor)
        case .appearance: AppearanceView(editor: editor, pictures: storePictures)
        case .profiles: ProfilesView(editor: editor)
        case .packages: PackagesView(store: store, selectedPackageID: editor.selectedPackageID, searchTarget: $editor.searchTarget,
                                     gallery: editor.gallery, pictures: storePictures)
        case .commandPalette: FeaturePage(editor.section.rawValue) { CommandPaletteSettings(editor: editor) }
        case .dropZone: FeaturePage(editor.section.rawValue) { DropZoneSettings(editor: editor) }
        case .agents: FeaturePage(editor.section.rawValue) { AgentsSettings(editor: editor) }
        case .describeWidget: DescribeWidgetView(editor: editor)
        case .labs: LabsSettingsView(editor: editor)
        case .help: HelpView(editor: editor)
        case .support: SupportView()
        case .general, .position, .motion, .workspaces, .assistants, .permissions, .configuration:
            GeneralSettingsView(editor: editor).id(editor.section)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            ControlGroup {
                Button("Undo", systemImage: "arrow.uturn.backward", action: editor.undo)
                    .keyboardShortcut("z").disabled(!editor.history.canUndo).help("Undo (⌘Z)")
                Button("Redo", systemImage: "arrow.uturn.forward", action: editor.redo)
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!editor.history.canRedo).help("Redo (⇧⌘Z)")
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .fixedSize()
            if editor.error != nil {
                Text("Change not saved").foregroundStyle(.red)
            }
            Spacer()
            if showsValueSources {
                Button(editor.showsValueSources ? "Hide where values come from" : "Show where values come from") {
                    editor.showsValueSources.toggle()
                }
                .buttonStyle(.link)
                Text("or hold ⌥").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(SettingsPalette.sidebar)
    }

    /// Whether the page has values whose sources it can show.
    private var showsValueSources: Bool {
        switch editor.section {
        case .widgets, .appearance, .position, .motion, .commandPalette, .dropZone, .agents: true
        case .labs: editor.labsFeature != nil
        default: false
        }
    }

    private var messages: some View {
        VStack(spacing: 0) {
            if let error = editor.section.bannerError(customization: editor.error, configuration: store.configurationError) {
                Divider()
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.red.opacity(0.1))
            } else if let warning = editor.section.bannerWarning(store.configurationWarning) {
                Divider()
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(SettingsPalette.warning)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(SettingsPalette.warning.opacity(0.1))
            }
            if let notice = editor.history.notice {
                Divider()
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            if !store.configurationStore.sessionEdits.isEmpty {
                Divider()
                commandLineNotice
            }
        }
        .background(.bar)
    }

    private var commandLineNotice: some View {
        HStack(spacing: 10) {
            Text("Command-line changes are temporary. Save or discard them separately.")
                .font(.callout)
            Spacer()
            Button("Discard", action: editor.discardCommandLineChanges)
                .accessibilityLabel("Discard command-line changes")
            Button("Save", action: editor.saveCommandLineChanges)
                .accessibilityLabel("Save command-line changes")
                .keyboardShortcut("s")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

private struct SettingsNavigation: View {
    @Bindable var editor: ConfigurationEditor
    let compact: Bool
    @Binding var highlightedResult: Int
    @Environment(BarStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searching: Bool

    var body: some View {
        if compact {
            HStack {
                Menu {
                    ForEach(CustomizationSection.groups, id: \.title) { group in
                        Section(group.title) {
                            ForEach(group.sections) { section in
                                let count = section == .help ? attentionCount : 0
                                Button(count > 0 ? "\(section.rawValue) (\(count))" : section.rawValue, systemImage: section.symbol) {
                                    open(section)
                                }
                            }
                        }
                        ForEach(group.sections.filter { $0 == .appearance || $0 == .labs }) { section in
                            Section(section.rawValue) { subpages(of: section) }
                        }
                    }
                } label: {
                    let section = editor.section
                    Label(section.rawValue, systemImage: section.symbol)
                }
                .fixedSize()
                attentionBadge
                Spacer()
                search.frame(maxWidth: 190)
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .background(SettingsPalette.sidebar)
        } else {
            VStack(spacing: 0) {
                search.padding(.top, 12).padding(.bottom, 4)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(CustomizationSection.groups, id: \.title) { group in
                            Text(group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 8)
                                .padding(.top, 12)
                                .padding(.bottom, 3)
                            ForEach(group.sections) { section in
                                row(section)
                                if editor.section == section { subpages(of: section) }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                    .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3), value: editor.section)
                }
            }
            .padding(.horizontal, 10)
            .frame(width: 216)
            .background(SettingsPalette.sidebar)
        }
    }

    private func open(_ section: CustomizationSection) {
        editor.finishEditing()
        editor.search = ""
        editor.searchTarget = nil
        if section == .appearance { editor.appearanceTab = .themes }
        if section == .labs { editor.labsFeature = nil }
        editor.section = section
    }

    /// Whether the open section shows one of its sub-pages rather than its own page.
    private var showsSubpage: Bool {
        switch editor.section {
        case .appearance: editor.appearanceTab != .themes
        case .labs: editor.labsFeature != nil
        default: false
        }
    }

    @ViewBuilder private func subpages(of section: CustomizationSection) -> some View {
        switch section {
        case .appearance:
            ForEach(AppearanceTab.allCases.filter { $0 != .themes }, id: \.self) { tab in
                subpage(tab.title, symbol: tab.symbol, selected: editor.appearanceTab == tab) {
                    open(section)
                    editor.appearanceTab = tab
                }
            }
        case .labs:
            ForEach(LabsFeature.allCases, id: \.self) { feature in
                subpage(feature.title, symbol: feature.symbol, selected: editor.labsFeature == feature,
                        on: store.configuration.map(feature.isOn) ?? false) {
                    open(section)
                    editor.labsFeature = feature
                }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func subpage(_ title: String, symbol: String?, selected: Bool, on: Bool = false,
                                      open: @escaping () -> Void) -> some View {
        if compact {
            Button(title, action: open)
        } else {
            Button(action: open) {
                ListRow(selected: selected) { _ in
                    Group {
                        if let symbol { Image(systemName: symbol) } else { Text("Aa").font(.system(size: 9, weight: .semibold)) }
                    }
                    .frame(width: 16, height: 26)
                    .foregroundStyle(selected ? .white : .secondary)
                    .padding(.leading, 28)
                    .padding(.trailing, 6)
                    Text(title)
                        .lineLimit(1)
                        .foregroundStyle(selected ? .white : .primary)
                    Spacer(minLength: 6)
                    if on { onDot(selected: selected) }
                }
                .font(.system(size: 12, weight: selected ? .medium : .regular))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
        }
    }

    private func onDot(selected: Bool) -> some View {
        Circle().fill(selected ? Color.white : SettingsPalette.success).frame(width: 6, height: 6)
            .padding(.trailing, 4)
            .help("On")
            .accessibilityLabel("On")
    }

    private func row(_ section: CustomizationSection) -> some View {
        let selected = editor.section == section && !showsSubpage
        return Button { open(section) } label: {
            ListRow(selected: selected) { _ in
                Image(systemName: section.symbol)
                    .frame(width: 20, height: 32)
                    .foregroundStyle(selected ? .white : Color.accentColor)
                    .padding(.horizontal, 8)
                Text(section.rawValue)
                    .lineLimit(1)
                    .foregroundStyle(selected ? .white : .primary)
                Spacer(minLength: 0)
                if section == .help { attentionBadge }
                if store.configuration.map(section.isOn) ?? false { onDot(selected: selected) }
            }
            .font(.system(size: 13, weight: selected ? .medium : .regular))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// How many widgets Help & status lists as needing attention.
    private var attentionCount: Int {
        (store.configuration?.widgets ?? []).filter { store.widgetScripts.widgetStatus(for: $0).needsAttention }.count
    }

    @ViewBuilder private var attentionBadge: some View {
        let count = attentionCount
        if count > 0 {
            Text("\(count)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 17, minHeight: 17)
                .background(SettingsPalette.warning, in: Capsule())
        }
    }

    private var search: some View {
        SettingsSearchField(text: $editor.search, prompt: "Search settings")
            .focused($searching)
            .onSubmit {
                let results = editor.searchResults
                if highlightedResult < results.count { editor.showSetting(results[highlightedResult]) }
            }
            .onKeyPress(.downArrow) { moveHighlight(1) }
            .onKeyPress(.upArrow) { moveHighlight(-1) }
            .background { Button("") { searching = true }.keyboardShortcut("f").hidden() }
    }

    private func moveHighlight(_ step: Int) -> KeyPress.Result {
        let count = editor.searchResults.count
        guard count > 0 else { return .ignored }
        highlightedResult = min(max(highlightedResult + step, 0), count - 1)
        return .handled
    }
}

private struct SettingsSearchResults: View {
    let editor: ConfigurationEditor
    @Binding var highlightedResult: Int

    var body: some View {
        let results = editor.searchResults
        VStack(alignment: .leading, spacing: 0) {
            if results.isEmpty {
                Text("No matching settings").font(.callout).foregroundStyle(.secondary).padding(8)
            }
            ForEach(Array(results.enumerated()), id: \.element) { index, result in
                SearchResultRow(result: result, highlighted: index == highlightedResult) { editor.showSetting(result) }
                    .onHover { if $0 { highlightedResult = index } }
            }
        }
        .padding(5)
        .frame(width: 300, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).pixelBorder(SettingsPalette.groupBorder))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
    }
}

private struct SearchResultRow: View {
    let result: SettingsSearchResult
    let highlighted: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title)
                Text(result.path).font(.caption).foregroundStyle(highlighted ? .white.opacity(0.8) : .secondary)
            }
            .foregroundStyle(highlighted ? .white : .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(highlighted ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension WidgetPosition {
    var menuTitle: String {
        switch self {
        case .notchLeft: "Left of Notch"
        case .notchRight: "Right of Notch"
        default: title
        }
    }

    var title: String {
        switch self {
        case .left: "Left"
        case .notchLeft: "Left of notch"
        case .center: "Center"
        case .notchRight: "Right of notch"
        case .right: "Right"
        }
    }
}

@MainActor
struct StyleFields {
    let store: BarStore
    let path: String
    var defaultsPath: String?
    var widgetID: String?
    let values: [String: ConfigurationValue]
    let set: ([String: ConfigurationValue]) -> Void
    /// Removes the given keys, set to `null`, from the main file.
    let unset: ([String: ConfigurationValue]) -> Void

    func color(_ title: String, _ key: String) -> some View {
        let property = property(key)
        return SettingRow(title: title, property: property, source: store.propertySourceText(property),
                          reset: property.saved.map { saved in { reset(saved) } }) {
            FillButton(title: title, value: fill(key, property), drawn: property.editingValue, tokens: store.themeTokenColors,
                       allowsGradient: ["background", "popupBackground", "tooltipBackground"].contains(key), allowsNone: key != "foreground") {
                set([key: $0])
            }
        }
    }

    private func fill(_ key: String, _ property: PropertySources) -> ConfigurationValue? {
        origin(key, property).flatMap(\.token).map { .string("@token.\($0)") } ?? property.editingFill
    }

    /// Shows the hover background the bar draws and where it comes from, and sets it so it wins.
    func hoverBackground(_ title: String) -> some View {
        let drawn = HoverBackgroundRow.drawn(in: store.effectiveDocument, widget: widgetID)
        var values = values
        values["hoverBackground"] = drawn?.value
        let property = store.propertySources(path: path, key: "hoverBackground", defaultsPath: defaultsPath,
                                             widgetID: widgetID, values: values, hover: true)
        let origin = property.saved?.origin ?? drawn.flatMap { store.origins[$0.path] }
        let value = origin?.token.map { .string("@token.\($0)") } ?? property.editingFill
        return SettingRow(title: title, property: property, source: store.propertySourceText(property),
                          reset: property.saved.map { source in { resetHoverBackground(source) } }) {
            FillButton(title: title, value: value, tokens: store.themeTokenColors, allowsGradient: true, allowsNone: true) {
                set(HoverBackgroundRow.properties($0))
            }
        }
    }

    func resetHoverBackground(_ source: PropertyValueSource) {
        if source.value == .null, source.path.last != "hoverBackground" {
            reset(source)
        } else {
            unset(HoverBackgroundRow.reset)
        }
    }

    /// `clamped` shows a value outside `range` at its nearest end, for a setting whose reader clamps it the same way.
    func number(_ title: String, _ key: String, default fallback: Double, in range: ClosedRange<Double> = 0...200,
                step: Double = 1, unit: String = "pt", slider: Bool = false, hint: String? = nil, clamped: Bool = false) -> some View {
        NumberDraft(value: numberBinding(key, default: fallback, clampedTo: clamped ? range : nil)) { binding in
            row(title, key, scrub: Scrub(value: binding, range: range, step: step), hint: hint) { _ in
                NumberField(title: title, value: binding, range: range, step: step, unit: unit, slider: slider)
            }
        }
    }

    /// Horizontal and vertical padding in one row, each with its own revert arrow.
    func padding(default horizontal: Double, _ vertical: Double) -> some View {
        SettingRow(title: "Padding") {
            HStack(spacing: 8) {
                paddingField("Sides", "paddingHorizontal", default: horizontal)
                paddingField("Top and bottom", "paddingVertical", default: vertical)
            }
        }
    }

    func autoHideStableBar() -> some View {
        let key = "revealOnHover"
        var options: [(title: String, value: ConfigurationValue)] = [
            ("Off", .array([])), ("All displays", .string("all")), ("External displays", .string("external"))
        ]
        options += ScreenKind.allCases.map { ($0.title, .string($0.selection)) }
        options += NSScreen.screens.enumerated().compactMap { index, screen in
            guard let uuid = screen.displayUUID else { return nil }
            let title = "\(screen.localizedName) (\(index + 1))"
            return (title, .object(["displays": .array([.string(uuid.uuidString)])]))
        }
        return row("Auto-hide StableBar", key, hint: "Pause at the edge for StableBar. Push farther up for the hidden macOS menu bar. The second gesture needs Accessibility access.") { _ in
            let saved = property(key).editingValue
            let value = saved == .null ? .array([]) : saved ?? .array([])
            let title = options.first { $0.value == value }?.title ?? "Custom displays"
            SettingsMenu(title: "Auto-hide StableBar", selectedTitle: title) {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    Button(option.title) { set([key: option.value]) }
                }
            }
        }
    }

    func showOnFullScreen() -> some View {
        toggle("Show on full-screen apps", "showOnFullScreen", default: false,
               hint: "Keep StableBar available over full-screen apps and slide shows.")
    }

    /// The bar's margin: one value for every side, or the sides and the top and bottom each their own once set apart.
    func margin() -> some View {
        let apart = ["marginHorizontal", "marginVertical"].contains { values[$0].map { $0 != .null } ?? false }
        let margin = if case let .number(value) = property("margin").editingValue { value } else { 0.0 }
        return Group {
            if apart {
                SettingRow(title: "Margin", hint: "Floats the bar in from the screen edges") {
                    HStack(spacing: 8) {
                        paddingField("Sides", "marginHorizontal", default: margin, in: 0...40)
                        paddingField("Top and bottom", "marginVertical", default: margin, in: 0...40)
                    }
                }
            } else {
                number("Margin", "margin", default: 0, in: 0...40, hint: "Floats the bar in from the screen edges")
            }
            SettingRow(title: "Separate sides and top and bottom") {
                Toggle("Separate sides and top and bottom", isOn: Binding(get: { apart }, set: { apart in
                    if apart {
                        set(["marginHorizontal": .number(margin), "marginVertical": .number(margin)])
                    } else {
                        // A null hides a value that a theme or an included file sets, which removing this layer's can't.
                        let axes: [String: ConfigurationValue] = ["marginHorizontal": .null, "marginVertical": .null]
                        if axes.keys.contains(where: { property($0).inheritedValue != nil }) { set(axes) } else { unset(axes) }
                    }
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
    }

    private func paddingField(_ label: String, _ key: String, default fallback: Double, in range: ClosedRange<Double> = 0...30) -> some View {
        let property = property(key)
        let title = styleTitle([key])
        return NumberDraft(value: numberBinding(key, property, default: fallback)) { value in
            HStack(spacing: 6) {
                RevertSettingButton(title: title, property: property, reset: property.saved.map { saved in { reset(saved) } })
                Text(label).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize().scrubbing(Scrub(value: value, range: range))
                NumberField(title: title, value: value, range: range)
            }
        }
    }

    func font(_ families: [String]) -> some View {
        row("Font", "fontName") { _ in
            let selection = stringBinding("fontName", default: "system")
            let name = selection.wrappedValue
            choiceMenu("Font", selection: selection, selectedTitle: name == "system" ? "System" : name) {
                Text("System").tag("system")
                Divider()
                ForEach(name == "system" || families.contains(name) ? families : [name] + families, id: \.self) { Text($0).tag($0) }
            }
        }
    }

    func toggle(_ title: String, _ key: String, default fallback: Bool, hint: String? = nil) -> some View {
        row(title, key, hint: hint) { _ in
            let isOn = if case let .bool(value) = property(key).editingValue { value } else { fallback }
            Toggle(title, isOn: Binding(get: { isOn }, set: { if $0 != isOn { set([key: .bool($0)]) } }).animation(.snappy(duration: 0.2)))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    func percentage(_ title: String, _ key: String, default fallback: Double, in range: ClosedRange<Double> = 0...1,
                    clamped: Bool = false) -> some View {
        row(title, key) { _ in
            NumberDraft(value: numberBinding(key, default: fallback, clampedTo: clamped ? range : nil)) { value in
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 * 100).rounded() / 100 }),
                           in: range, step: 0.05)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 140)
                    Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }
    }

    func choice(_ title: String, _ key: String, choices: [String], default fallback: String, hint: String? = nil,
                name: @escaping (String) -> String = \.capitalized) -> some View {
        row(title, key, hint: hint) { _ in
            let selection = stringBinding(key, default: fallback)
            choiceMenu(title, selection: selection, selectedTitle: name(selection.wrappedValue)) {
                ForEach(choices, id: \.self) { Text(name($0)).tag($0) }
            }
        }
    }

    func weight() -> some View {
        row("Weight", "fontWeight") { _ in
            let selection = stringBinding("fontWeight", default: "regular")
            choiceMenu("Weight", selection: selection, selectedTitle: selection.wrappedValue.capitalized) {
                ForEach(fontWeights, id: \.name) { Text($0.name.capitalized).tag($0.name) }
            }
        }
    }

    private func choiceMenu<Choices: View>(_ title: String, selection: Binding<String>, selectedTitle: String,
                                          @ViewBuilder choices: () -> Choices) -> some View {
        SettingsMenu(title: title, selectedTitle: selectedTitle) {
            Picker(title, selection: selection, content: choices).pickerStyle(.inline)
        }
    }

    func stringBinding(_ key: String, default fallback: String) -> Binding<String> {
        let value = if case let .string(value) = property(key).editingValue { value } else { fallback }
        return Binding(get: { value }, set: { if $0 != value { set([key: .string($0)]) } })
    }

    func numberBinding(_ key: String, default fallback: Double, clampedTo range: ClosedRange<Double>? = nil) -> Binding<Double> {
        numberBinding(key, property(key), default: fallback, clampedTo: range)
    }

    private func numberBinding(_ key: String, _ property: PropertySources, default fallback: Double,
                               clampedTo range: ClosedRange<Double>? = nil) -> Binding<Double> {
        let saved = if case let .number(number) = property.editingValue { number } else { fallback }
        let value = range.map { min(max(saved, $0.lowerBound), $0.upperBound) } ?? saved
        return Binding(get: { value }, set: { if $0 != value { set([key: .number($0)]) } })
    }

    func row<Control: View>(_ title: String, _ key: String, scrub: Scrub? = nil, hint: String? = nil,
                            @ViewBuilder control: (ConfigurationOrigin?) -> Control) -> some View {
        let property = property(key)
        return SettingRow(title: title, property: property, source: store.propertySourceText(property),
                          reset: property.saved.map { saved in { reset(saved) } }, scrub: scrub, hint: hint) {
            control(origin(key, property))
        }
    }

    private func origin(_ key: String, _ property: PropertySources) -> ConfigurationOrigin? {
        if let widgetID, path == "widgets.\(widgetID)" { return property.saved?.origin ?? property.sources.last?.origin }
        let role = widgetID.flatMap { id in store.configuration?.widgets.first { $0.id == id }?.role }
        return property.saved?.origin ?? store.origins["\(path).\(key)"]
            ?? role.flatMap { store.origins["roles.\($0.rawValue).\(key)"] } ?? defaultsPath.flatMap { store.origins["\($0).\(key)"] }
    }

    func property(_ key: String) -> PropertySources {
        store.propertySources(path: path, key: key, defaultsPath: defaultsPath, widgetID: widgetID, values: values)
    }

    func reset(_ source: PropertyValueSource) {
        do { try store.removePropertySource(source) }
        catch { store.customizationHistory.error = errorMessage(error) }
    }
}

struct OverrideRow<Control: View>: View {
    let title: String
    let source: String?
    let reset: (() -> Void)?
    var sourceDetails: PropertySourceView? = nil
    @ViewBuilder let control: Control

    var body: some View {
        SettingRow(title: title, property: sourceDetails?.property, source: source, reset: reset) { control }
    }
}

struct TokenPicker: View {
    let token: String?
    let color: HexColor
    let set: (ConfigurationValue) -> Void

    var selection: Binding<String> {
        Binding(get: { token ?? "" }, set: {
            guard $0 != (token ?? "") else { return }
            set($0.isEmpty ? color.configurationValue : .string("@token.\($0)"))
        })
    }

    var body: some View {
        Picker("Color", selection: selection) {
            ForEach(themeTokens, id: \.name) { Text($0.title).tag($0.name) }
            if let token, !themeTokens.contains(where: { $0.name == token }) { Text(token).tag(token) }
            Divider()
            Text("Custom").tag("")
        }
        .labelsHidden()
        .fixedSize()
    }
}

struct ColorWells: View {
    let color: HexColor?
    let set: (ConfigurationValue) -> Void

    var body: some View {
        let shown = color ?? HexColor(0)
        Image(systemName: "sun.max").foregroundStyle(.secondary)
        ColorPicker("Light", selection: Binding(get: { HexColor(shown.light).color }, set: {
            set(HexColor(light: rgba($0), dark: color?.dark ?? rgba($0)).configurationValue)
        }))
        .labelsHidden()
        .help("Color in the light appearance")
        Image(systemName: "moon").foregroundStyle(.secondary)
        ColorPicker("Dark", selection: Binding(get: { HexColor(shown.dark).color }, set: {
            set(HexColor(light: color?.light ?? rgba($0), dark: rgba($0)).configurationValue)
        }))
        .labelsHidden()
        .help("Color in the dark appearance")
    }
}

private func rgba(_ color: Color) -> UInt32 {
    let color = NSColor(color).usingColorSpace(.sRGB)!
    let byte = { (component: CGFloat) in UInt32((min(max(component, 0), 1) * 255).rounded()) }
    return byte(color.redComponent) << 24 | byte(color.greenComponent) << 16 | byte(color.blueComponent) << 8 | byte(color.alphaComponent)
}

extension HexColor {
    var configurationValue: ConfigurationValue {
        light == dark ? .string(String(format: "#%08x", light))
            : .object(["light": .string(String(format: "#%08x", light)), "dark": .string(String(format: "#%08x", dark))])
    }
}

extension BarStore {
    func sourceText(_ origin: ConfigurationOrigin) -> String {
        let file = origin.file
        let packages = configurationStore.configurationURL.deletingLastPathComponent().appending(path: "packages").standardizedFileURL.path
        let text: String
        if file == configurationStore.configurationURL.standardizedFileURL.path {
            text = "your configuration"
        } else if let themes = configurationStore.themesDirectory?.standardizedFileURL.path, file.hasPrefix(themes + "/") {
            let id = file.dropFirst(themes.count + 1).prefix { $0 != "/" }
            text = id == "built-in" ? "the fallback" : "the \(id.capitalized) theme"
        } else if file.hasPrefix(packages + "/") {
            text = "the \(file.dropFirst(packages.count + 1).prefix { $0 != "/" }) package"
        } else {
            text = URL(filePath: file).lastPathComponent
        }
        return origin.detail.isEmpty ? text : "\(text) \(origin.detail)"
    }

    func setsInMainFile(_ origin: ConfigurationOrigin) -> Bool {
        origin.file == configurationStore.configurationURL.standardizedFileURL.path && (origin.detail.isEmpty || origin.detail == "(widget override)")
    }
}
