import SwiftUI

/// The Store's large preview of a widget package, an included widget or a theme: the bar across a desktop at its real
/// size, with the shown widget's popup open under it or the widget close up. The bar and popup are the live ones, drawn
/// from sample data by a store of their own; nothing runs.
struct StoreStage: View {
    enum Content {
        /// A package's widgets, or an included one. `symbol` stands in for them when there are none, or when the bar hides
        /// the one shown.
        case widgets(PackagePreviewData, symbol: String)
        case theme(ThemePreview)
        case loading
        case unavailable(symbol: String)
    }

    let content: Content
    /// The user's own look, which widgets are shown in. A theme shows its own.
    let look: Configuration
    private let caption: StageCaption?

    static let height: CGFloat = 400
    /// The screen the stage's bar is drawn for.
    static let display = BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil)

    @State private var widgetIndex = 0
    @State private var stateIndex: Int
    @State private var chosenScheme: ColorScheme?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `state` is the index of the sample state shown first.
    init(content: Content, look: Configuration, state: Int = 0, caption: StageCaption? = nil) {
        self.content = content
        self.look = look
        self.caption = caption
        _stateIndex = State(initialValue: state)
    }

    var body: some View {
        let scheme = chosenScheme ?? colorScheme
        let samples = samples
        // The controls sit at the edge the bar isn't on.
        ZStack(alignment: barPosition == .bottom ? .top : .bottom) {
            scene(scheme, samples: samples)
                .allowsHitTesting(false)
                .id(widgetIndex)
                .transition(.opacity)
            HStack(spacing: 6) {
                if let caption {
                    caption
                } else if !samples.isEmpty, samples[min(widgetIndex, samples.count - 1)].showsDashes {
                    StageCaption(text: "Its values appear once it’s on your bar")
                }
                Spacer(minLength: 0)
                controls(scheme, samples: samples)
            }
            .padding(10)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background { StageBackdrop() }
        .storeSamples(scheme)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func scene(_ scheme: ColorScheme, samples: [WidgetSample]) -> some View {
        switch content {
        case let .widgets(data, symbol):
            let (sample, store) = Self.stage(samples.isEmpty ? nil : samples[min(widgetIndex, samples.count - 1)], symbol: symbol,
                                             data: data, look: look) { Self.bar(around: $0, scheme) }
            Group {
                if let popup = sample.popup, data.sample?.focus != .bar {
                    PopupScene(store: store, widget: sample.widget, popup: popup)
                        .accessibilityLabel("A preview of the widget on your bar, with its popup open")
                } else {
                    CloseUpScene(store: store, widget: sample.widget.id)
                        .accessibilityLabel(samples.isEmpty ? "The package's symbol on your bar" : "A preview of the widget on your bar")
                }
            }
            .environment(\.colorScheme, look.bar.appearance?.colorScheme ?? scheme)
            .environment(\.imageFolders, [data.directory, Bundle.main.resourceURL].compactMap { $0 })
        case let .theme(theme):
            ThemeScene(theme: theme, scheme: scheme)
                .accessibilityLabel("A preview of the theme's bar, with the System popup open")
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .unavailable(symbol):
            Image(systemName: symbol).font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }

    /// The bar with `sample`, or with `symbol` in its place when there is none or the bar shows nothing for it: a spacer, and the
    /// Contextual HUD until something happens on the Mac. `bar` gives the widgets around the one it's passed.
    static func stage(_ sample: WidgetSample?, symbol: String, data: PackagePreviewData, look: Configuration,
                      bar: (WidgetConfiguration) -> [WidgetConfiguration]) -> (WidgetSample, BarStore) {
        if let sample, sample.widget.content != .spacer {
            let store = store(showing: bar(sample.widget), outputs: sample.output.map { [sample.widget.id: $0] } ?? [:],
                              in: look, popups: data.popups, providers: data.providers)
            if !store.barEditing.visibility(of: sample.widget, on: display, sampleAppMenus: true).isHidden { return (sample, store) }
        }
        let sample = WidgetSample(symbol: symbol)
        return (sample, store(showing: bar(sample.widget), outputs: [:], in: look))
    }

    /// The package's widgets, in the chosen state of its sample.
    private var samples: [WidgetSample] {
        guard case let .widgets(data, symbol) = content else { return [] }
        let outputs = data.sample.map { $0.states[min(stateIndex, $0.states.count - 1)].outputs } ?? [:]
        return data.widgets.map { WidgetSample($0, symbol: symbol, popups: data.popups, providers: data.providers, outputs: outputs) }
    }

    @ViewBuilder private func controls(_ scheme: ColorScheme, samples: [WidgetSample]) -> some View {
        if case let .widgets(data, _) = content {
            let ids = samples.map(\.widget.id)
            if ids.count > 1 {
                StagePicker(titles: ids, label: "Widget", selection: Binding {
                    min(widgetIndex, ids.count - 1)
                } set: { index in
                    withAnimation(.easeInOut(duration: 0.25)) { widgetIndex = index }
                })
            }
            if let states = data.sample?.states, states.count > 1 {
                StagePicker(titles: states.map { $0.name! }, label: "Sample", selection: Binding {
                    min(stateIndex, states.count - 1)
                } set: { index in
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy) { stateIndex = index }
                })
            }
        }
        if showsAppearances {
            StagePicker(titles: ["Light", "Dark"], symbols: ["sun.max", "moon"], label: "Appearance", selection: Binding {
                scheme == .dark ? 1 : 0
            } set: { index in
                withAnimation(.easeInOut(duration: 0.25)) { chosenScheme = index == 1 ? .dark : .light }
            })
        }
    }

    private var barPosition: BarPosition {
        if case let .theme(theme) = content { theme.configuration(for: .dark).bar.position } else { look.bar.position }
    }

    /// Whether switching between light and dark changes the stage, which it doesn't for a look that keeps one.
    private var showsAppearances: Bool {
        switch content {
        case .theme: true
        case .widgets: look.bar.appearance == nil
        case .loading, .unavailable: false
        }
    }

    /// The bar's usual neighbours, dimmed around the shown widget, less on a light desktop, where they fade into it.
    private static func neighbours(_ scheme: ColorScheme) -> [WidgetConfiguration] {
        let style = #"{ "opacity": \#(scheme == .dark ? 0.4 : 0.55) }"#
        return try! JSONDecoder().decode([WidgetConfiguration].self, from: Data(#"""
            [
              { "id": "stage-apple", "type": "appleMenu", "position": "left", "style": \#(style) },
              { "id": "stage-workspaces", "type": "workspaces", "position": "left", "style": \#(style) },
              { "id": "stage-clock", "type": "clock", "position": "right", "format": "EEE d MMM  HH:mm", "style": \#(style) }
            ]
            """#.utf8))
    }

    /// `widget` in its place among the neighbours of another type: after those on the left, before the clock.
    private static func bar(around widget: WidgetConfiguration, _ scheme: ColorScheme) -> [WidgetConfiguration] {
        let others = neighbours(scheme).filter { $0.typeName != widget.typeName }
        return others.filter { $0.position == .left } + [widget] + others.filter { $0.position != .left }
    }

    /// The workspaces the stage's bar shows: three in use, the first focused.
    private static let workspaces = try! workspaceSnapshot(workspaces: Data(#"""
        [
          { "workspace": "1", "workspace-is-focused": true, "workspace-is-visible": true, "monitor-appkit-nsscreen-screens-id": 1 },
          { "workspace": "2", "workspace-is-focused": false, "workspace-is-visible": false, "monitor-appkit-nsscreen-screens-id": 1 },
          { "workspace": "3", "workspace-is-focused": false, "workspace-is-visible": false, "monitor-appkit-nsscreen-screens-id": 1 }
        ]
        """#.utf8), windows: Data(#"""
        [
          { "window-id": 1, "window-title": "Documents", "workspace": "1", "app-name": "Finder", "app-bundle-id": "com.apple.finder" },
          { "window-id": 2, "window-title": "StableBar", "workspace": "2", "app-name": "Safari", "app-bundle-id": "com.apple.Safari" },
          { "window-id": 3, "window-title": "zsh", "workspace": "3", "app-name": "Terminal", "app-bundle-id": "com.apple.Terminal" }
        ]
        """#.utf8))

    /// A bar that draws `widgets` in `look` as the live bar does, each from its output in `outputs`, with Finder in front,
    /// the stage's workspaces and the Store's coding agents. `popups` and `providers` are those the widgets' package defines;
    /// every provider of StableBar's own reads its sample. Nothing runs, and nothing reads this Mac.
    static func store(showing widgets: [WidgetConfiguration], outputs: [String: ScriptOutput], in look: Configuration,
                      popups: [String: PopupConfiguration] = [:], providers: [String: ProviderConfiguration] = [:]) -> BarStore {
        let store = BarStore()
        store.configuration = look.showing(widgets, popups: popups, providers: providers)
        for (id, output) in outputs {
            let script = ScriptWidget()
            script.output = output
            if output.value != nil { script.samples = DocsImages.cpuHistory }
            store.widgetScripts.scripts[id] = script
        }
        for (name, provider) in store.configuration!.providers where provider.type == name {
            guard let output = providerSample(type: name) else { continue }
            let script = ScriptWidget()
            script.output = output
            store.widgetScripts.providers[name] = script
        }
        store.appWatcher.activeApp = SampleApp(bundleIdentifier: "com.apple.finder")
        store.workspaceStore.workspaces = workspaces
        store.barEditing.agentSessionsSample = StoreSamples.agents
        store.barPresentation.preparePresentations()
        return store
    }
}

extension View {
    /// Draws the Store's previews from samples, in `scheme`: nothing reads this Mac.
    func storeSamples(_ scheme: ColorScheme) -> some View {
        environment(\.colorScheme, scheme)
            .environment(\.menuBarScheme, scheme)
            .environment(\.barPreview, true)
            .environment(\.sampleAppMenus, ["Finder", "File", "Edit", "View", "Go", "Window", "Help"])
            .environment(\.fixedDate, DocsImages.date)
            .environment(\.offline, true)
            .environment(\.agentSessionsSample, StoreSamples.agents)
            .environment(\.laterSample, StoreSamples.later)
            .environment(\.quickTogglesSample, StoreSamples.toggles)
            .environment(\.audioMixerSample, StoreSamples.mixer)
    }
}

/// A theme's bar across the stage in `scheme`, with the System popup open.
struct ThemeScene: View {
    let theme: ThemePreview
    let scheme: ColorScheme

    var body: some View {
        let look = theme.configuration(for: scheme == .dark ? .dark : .light)
        let system = ThemeSampleBar.sampleWidgets.first { $0.id == "system" }!
        let store = StoreStage.store(showing: ThemeSampleBar.sampleWidgets, outputs: ["system": providerSample(type: "system")!,
                                                                                       "battery": providerSample(type: "battery")!], in: look)
        PopupScene(store: store, widget: system, popup: widgetPopup(system, store: store)!)
            .environment(\.colorScheme, look.bar.appearance?.colorScheme ?? scheme)
    }
}

/// The bar across the stage at its real size, at the edge it's on, with `widget`'s popup open where the bar opens it. The whole
/// desktop scales down, as one, when the popup is taller than the stage.
private struct PopupScene: View {
    let store: BarStore
    let widget: WidgetConfiguration
    let popup: PopupConfiguration
    @State private var popupHeight: CGFloat = 0
    @State private var opened = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The room beyond the popup, where the stage's controls sit.
    private static let controls: CGFloat = 48

    var body: some View {
        let configuration = store.configuration!
        let look = configuration.look(on: ScreenKind(StoreStage.display))
        let popupWidth = popup.width(in: popup.baseStyle(widget: widget, defaults: look.popupDefaults.popupStyle(over: look.defaults)))
        let geometry = configuration.barGeometry(for: StoreStage.display)
        let distance = geometry.drawingBottom + popup.gap(below: configuration.bar)
        let upward = configuration.bar.position == .bottom
        GeometryReader { proxy in
            // It opens at least 8 points from either side.
            let scale = min(1, proxy.size.width / (popupWidth + 16), proxy.size.height / (distance + popupHeight + Self.controls))
            let width = proxy.size.width / scale
            BarView(store: store, display: StoreStage.display, preview: true)
                .frame(width: width, height: geometry.panelHeight)
                .overlayPreferenceValue(BarAnchorPreference.self) { anchors in
                    GeometryReader { bar in
                        let anchor = anchors.widgets[widget.id].map { bar[$0.bounds] } ?? .zero
                        let x = popup.x(width: popupWidth, under: anchor, on: CGRect(x: 0, y: 0, width: width, height: 0))
                        OpenedPopup(popup: popup, widget: widget, store: store)
                            .environment(\.screenKind, ScreenKind(StoreStage.display))
                            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                // The popup reports the height it's on its way to, so the desktop scales along.
                                withAnimation(opened ? reduceMotion ? .easeOut(duration: 0.15) : .snappy : nil) { popupHeight = height }
                            }
                            .scaleEffect(opened || reduceMotion ? 1 : 0.9, anchor: UnitPoint(x: (anchor.midX - x) / popupWidth, y: upward ? 1 : 0))
                            .opacity(opened ? 1 : 0)
                            .offset(x: x, y: upward ? geometry.panelHeight - distance - popupHeight : distance)
                    }
                }
                .scaleEffect(scale, anchor: upward ? .bottomLeading : .topLeading)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: upward ? .bottomLeading : .topLeading)
        }
        .accessibilityElement(children: .ignore)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.2)) { opened = true }
        }
    }
}

/// The bar across the stage at its real size, at the edge it's on, and beside it a loupe over `widget`: the same bar, twice as
/// large, cut to the widget's place on it, with the pill it sits in.
private struct CloseUpScene: View {
    let store: BarStore
    let widget: String
    @State private var frame = CGRect.zero

    var body: some View {
        let configuration = store.configuration!
        let geometry = configuration.barGeometry(for: StoreStage.display)
        let radius = configuration.bar.style.resolved(for: StyleStates()).cornerRadius ?? 0
        GeometryReader { proxy in
            let upward = configuration.bar.position == .bottom
            let strip = geometry.visibleRect(width: proxy.size.width)
            let tile = CGRect(x: frame.minX, y: upward ? geometry.panelHeight - strip.maxY : strip.minY, width: frame.width, height: strip.height)
            let bar = BarView(store: store, display: StoreStage.display, preview: true)
                .environment(\.pointedWidget, nil)
                .frame(height: geometry.panelHeight)
                .overlayPreferenceValue(BarAnchorPreference.self) { anchors in
                    GeometryReader { bar in
                        let shown = anchors.widgets[widget].flatMap { anchors.viewports[$0.unit] }.map { bar[$0] } ?? .zero
                        Color.clear.onChange(of: shown, initial: true) { frame = shown }
                    }
                }
            VStack(spacing: 0) {
                if !upward { bar }
                BarView(store: store, display: StoreStage.display, preview: true)
                    .frame(width: proxy.size.width, height: geometry.panelHeight)
                    .offset(x: -tile.minX, y: -tile.minY)
                    .frame(width: tile.width, height: tile.height, alignment: .topLeading)
                    .clipShape(RoundedRectangle(cornerRadius: max(8, radius)))
                    .scaleEffect(min(2, (proxy.size.width - 64) / tile.width))
                    .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(upward ? .top : .bottom, 36)
                if upward { bar }
            }
        }
        .accessibilityElement(children: .ignore)
    }
}

/// The desktop the stage's bar sits on: the Mac's wallpaper, softened so the bar and popup stand out.
struct StageBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SampleWallpaper().overlay(Color.black.opacity(colorScheme == .dark ? 0.3 : 0.1))
    }
}

/// A short note in the stage's corner on what it shows, or on what's being done to it.
struct StageCaption: View {
    let text: String
    var isWorking = false

    var body: some View {
        HStack(spacing: 6) {
            if isWorking { ProgressView().controlSize(.mini) }
            Text(text)
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().pixelBorder(SettingsPalette.groupBorder))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }
}

/// Choices in a small glass pill, the chosen one lit.
struct StagePicker: View {
    let titles: [String]
    var symbols: [String]?
    let label: String
    @Binding var selection: Int
    @Namespace private var lit

    var body: some View {
        HStack(spacing: 0) {
            ForEach(titles.indices, id: \.self) { index in
                Button { selection = index } label: {
                    Group {
                        if let symbols {
                            Label(titles[index], systemImage: symbols[index]).labelStyle(.iconOnly)
                        } else {
                            Text(titles[index]).lineLimit(1)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background {
                        if index == selection {
                            Capsule().fill(.primary.opacity(0.14)).matchedGeometryEffect(id: "lit", in: lit)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == selection ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().pixelBorder(SettingsPalette.groupBorder))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
