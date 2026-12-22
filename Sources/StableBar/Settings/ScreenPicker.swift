import AppKit
import SwiftUI

extension ScreenKind {
    var screens: [NSScreen] { NSScreen.screens.filter { ScreenKind(BarDisplay(screen: $0)) == self } }

    var name: String {
        switch self {
        case .laptop: "Laptop"
        case .monitor, .vertical: screens.count == 1 ? screens[0].localizedName : title
        }
    }

    var screenTitle: String { self == .laptop ? "Laptop screen" : name }

    var phrase: String {
        switch self {
        case .laptop: "the laptop screen"
        case .monitor, .vertical: screens.count == 1 ? "the \(name)" : title.lowercased()
        }
    }

    var symbol: String {
        switch self {
        case .laptop: "laptopcomputer"
        case .monitor: "display"
        case .vertical: "rectangle.portrait"
        }
    }

    var display: BarDisplay {
        screens.first.map(BarDisplay.init) ?? BarDisplay(id: 0, isBuiltIn: self == .laptop, isMain: false, notch: nil, isPortrait: self == .vertical)
    }
}

struct ScreenBand: View {
    let editor: ConfigurationEditor
    let kinds: [ScreenKind]
    let screen: ScreenKind
    private var store: BarStore { editor.store }

    var body: some View {
        let title = Group {
            if kinds.count > 1 {
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(kinds, id: \.self) { kind in
                        ScreenThumbnail(store: store, kind: kind, selected: kind == screen) { editor.barScreen = kind }
                    }
                }
            } else {
                Text(CustomizationSection.widgets.rawValue).font(.system(size: 15, weight: .semibold))
            }
        }
        let setup = store.configurationStore.screenSetup
        let previewing = setup != nil && setup != ScreenSetup(NSScreen.screens.map(BarDisplay.init))
        let scope = VStack(alignment: .leading, spacing: 3) {
            if kinds.count > 1 || editor.hasSetups || store.profiles.contains(where: { $0.when?.onlyTheme == nil }) || previewing {
                editingMenu
            }
            if previewing {
                Text("Previewing a setup that isn’t connected").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { title; Spacer(); scope; shareButton; editButton }
            VStack(alignment: .leading, spacing: 8) {
                title
                HStack { scope; Spacer(); editButton }
            }
        }
    }

    private var shareButton: some View {
        Button("Share My Bar…") { barShare.show(store: store, screen: screen.screens[0]) }
            .disabled(screen.screens.isEmpty || store.configuration == nil)
    }

    private var editButton: some View {
        Button(store.barEditing.menuTitle, action: store.barEditing.toggle)
            .disabled(!store.barEditing.isAvailable)
    }

    /// What the page edits: the screen whose bar shows, the setup whose bar it is, and the profile, as Appearance's menu says it.
    private var editingMenu: some View {
        let setup = store.configurationStore.screenSetup
        let ownBars = store.configurationStore.screenSetupsWithOwnBars
        let profile = editor.editingProfile
        var parts = [screen.screenTitle]
        if let setup { parts.append(ownBars.contains(setup) ? "own bar" : "shared bar") }
        if let profile { parts.append("profile \(profile)") }
        return Menu {
            if kinds.count > 1 {
                Section("Screens") {
                    Picker("Screens", selection: Binding(get: { screen }, set: { editor.barScreen = $0 })) {
                        ForEach(kinds, id: \.self) { Text($0.screenTitle).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
            }
            if let setup { Section("Screen setups") { setupItems(setup) } }
            Section("Profile") {
                Picker("Profile", selection: Binding(get: { profile ?? "" }, set: {
                    if $0 != (profile ?? "") { $0.isEmpty ? editor.endProfileEditing() : editor.editBar(for: $0) }
                })) {
                    Text("No profile").tag("")
                    ForEach(store.profiles.filter { $0.when?.onlyTheme == nil }, id: \.name) { Text($0.name).tag($0.name) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
        } label: {
            Text("Editing: \(parts.joined(separator: ", "))")
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
    }

    @ViewBuilder private func setupItems(_ setup: ScreenSetup) -> some View {
        let displays = NSScreen.screens.map(BarDisplay.init)
        let connected = ScreenSetup(displays)
        let ownBars = store.configurationStore.screenSetupsWithOwnBars
        let name = { (setup: ScreenSetup) in setup.title + (setup == connected ? " (connected)" : "") }
        ForEach(store.configurationStore.screenSetupsToEdit(connected: displays), id: \.fileName) { option in
            Toggle("\(name(option)) · \(ownBars.contains(option) ? "own bar" : "shared bar")",
                   isOn: Binding(get: { option == setup }, set: { _ in store.configurationStore.showScreenSetup(option) }))
        }
    }
}

struct ScreensSettings<Preview: View>: View {
    let editor: ConfigurationEditor
    let kinds: [ScreenKind]
    let screen: ScreenKind
    @ViewBuilder let preview: Preview
    @State private var sharing: ScreenSetup?

    private var configuration: ConfigurationStore { editor.store.configurationStore }

    var body: some View {
        let displays = NSScreen.screens.map(BarDisplay.init)
        let connected = ScreenSetup(displays)
        let setups = configuration.screenSetupsToEdit(connected: displays)
        VStack(spacing: 0) {
            SettingsPageHeader(CustomizationSection.screens.rawValue)
            Divider()
            SettingsScrollView { _ in
                VStack(alignment: .leading, spacing: 0) {
                    Text("By default, your bar follows you from one display to another. Create a separate bar if you want different widgets or a different theme when you plug in a monitor.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                    if let setup = configuration.screenSetup {
                        SettingsGroup("Screen setup") {
                            if setups.count > 1 || setup != connected {
                                ForEach(setups, id: \.fileName) { option in
                                    Button { configuration.showScreenSetup(option) } label: {
                                        LabeledContent {
                                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor).opacity(option == setup ? 1 : 0)
                                        } label: {
                                            Text(option == connected ? "\(option.title) · Connected" : option.title)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(option == setup ? .isSelected : [])
                                }
                            }
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    ForEach(kinds, id: \.self) { kind in
                                        ScreenThumbnail(store: editor.store, kind: kind, selected: kind == screen) { editor.barScreen = kind }
                                    }
                                }
                                preview
                                    .environment(\.showsHandleBand, false)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                            .groupRow()
                        }
                        barOptions(setup)
                    }
                }
                .font(.system(size: 13))
                .padding(.top, 16)
                .padding(.bottom, 28)
            }
        }
        .onChange(of: editor.searchTarget, initial: true) {
            if editor.searchTarget == SettingsSearchResult.screenSetups.id { editor.searchTarget = nil }
        }
        .confirmationDialog("Use the shared bar for \(sharing?.title.lowercased() ?? "")?", isPresented: Binding(
            get: { sharing != nil }, set: { if !$0 { sharing = nil } }), presenting: sharing) { setup in
            Button("Use Shared Bar", role: .destructive) {
                do {
                    try configuration.useSharedBar(for: setup)
                    if setup != connected { configuration.showScreenSetup(connected) }
                } catch { editor.error = errorMessage(error) }
            }
        } message: { _ in
            Text("The separate bar for this setup will move to the Trash.")
        }
    }

    private func barOptions(_ setup: ScreenSetup) -> some View {
        let own = configuration.configurationURL != configuration.sharedConfigurationURL
        let others = configuration.screenSetupsWithOwnBars.filter { $0 != setup }
        return SettingsGroup("Bar for this setup") {
            SettingRow(title: own ? "Separate bar" : "Shared bar",
                       hint: own ? "Changes in Layout & widgets apply only to this setup. StableBar switches bars when you connect or disconnect a display."
                                 : "Edits apply to every setup that uses the shared bar. A separate bar starts as a copy.") {
                if own {
                    Button("Use shared bar…") { sharing = setup }
                } else {
                    Button("Create separate bar") { createBar() }
                }
            }
            if !own, !others.isEmpty {
                SettingRow(title: "Start from another setup") {
                    Menu("Copy from") {
                        ForEach(others, id: \.fileName) { other in
                            Button(other.title) { createBar(copying: configuration.ownBarURL(for: other)) }
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private func createBar(copying source: URL? = nil) {
        do { try configuration.giveScreenSetupItsOwnBar(copying: source) }
        catch { editor.error = errorMessage(error) }
    }
}

private struct ScreenThumbnail: View {
    let store: BarStore
    let kind: ScreenKind
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        let size = switch kind {
        case .laptop: CGSize(width: 82, height: 52)
        case .monitor: CGSize(width: 96, height: 54)
        case .vertical: CGSize(width: 36, height: 56)
        }
        let notched = kind.display.notch != nil
        VStack(spacing: 4) {
            Button(action: select) {
                SampleWallpaper()
                    .overlay(alignment: .top) {
                        HStack(spacing: 2) {
                            blocks([.left, .notchLeft])
                            Spacer(minLength: 0)
                            if notched {
                                blocks([.notchRight, .center, .right])
                            } else {
                                blocks([.center])
                                Spacer(minLength: 0)
                                blocks([.right])
                            }
                        }
                        .padding(.horizontal, 2)
                        .frame(height: 8)
                        .background(barColor, in: RoundedRectangle(cornerRadius: min(3, store.barPresentation.barStyle(on: kind).cornerRadius ?? 0)))
                        .padding(2)
                    }
                    .overlay(alignment: .top) {
                        if notched { UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3).fill(.black).frame(width: 18, height: 9) }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .pixelBorder(selected ? Color.accentColor : hovering ? Color(nsColor: .tertiaryLabelColor) : SettingsPalette.groupBorder,
                                         width: selected ? 2.5 : 1)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(kind.name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            HStack(spacing: 2) {
                Text(kind.name)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .onTapGesture(perform: select)
                    .accessibilityHidden(true)
                Menu { menu } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .opacity(hovering || selected ? 1 : 0)
                    .help("Split or copy this screen’s bar")
                    .accessibilityLabel("\(kind.name) bar options")
            }
        }
        .frame(minWidth: size.width)
        .padding(3)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        let setup = WidgetSetup(store: store)
        let split = store.configuration?.screenLayouts[kind.rawValue] != nil || store.configuration?.screenLooks[kind.rawValue] != nil
        Toggle("Own layout and size for this screen", isOn: Binding(get: { split }, set: { own in
            change { own ? try setup.splitScreen(kind) : try setup.joinScreen(kind) }
        }))
        let others = ScreenKind.allCases.filter { $0 != kind && store.configurationStore.screenSetup?.kinds.contains($0) == true }
        if !others.isEmpty {
            Menu("Copy from") {
                ForEach(others, id: \.self) { other in
                    Button(other.name) { change { try setup.copyScreen(other, to: kind) } }
                }
            }
        }
    }

    private func change(_ action: () throws -> Void) {
        do { try action() }
        catch { store.customizationHistory.error = errorMessage(error) }
    }

    private func blocks(_ positions: [WidgetPosition]) -> some View {
        let displays = NSScreen.screens.map(BarDisplay.init)
        let widgets = (store.configuration?.onScreen(kind).widgets ?? []).filter {
            positions.contains($0.position) && $0.enabled && kind.shows($0.display, among: displays, activeID: store.appWatcher.activeDisplayID)
        }
        return ForEach(widgets) { widget in
            Capsule().fill(color(widget)).frame(width: widget.content.isClock ? 13 : 7, height: 4)
        }
    }

    private var barColor: AnyShapeStyle {
        (store.barPresentation.barStyle(on: kind).background ?? store.configuration?.onScreen(kind).bar.background)?.shapeStyle ?? AnyShapeStyle(Color.clear)
    }

    private func color(_ widget: WidgetConfiguration) -> Color {
        let look = store.configuration?.onScreen(kind)
        let style = resolveStyle([look?.defaults ?? WidgetStyle(), look?.roleStyle(widget.role) ?? WidgetStyle(), widget.barStyle])
        return (style.background?.firstColor ?? style.foreground)?.color ?? .secondary
    }
}

extension WidgetContent {
    var isClock: Bool {
        if case .clock = self { true } else { false }
    }
}
