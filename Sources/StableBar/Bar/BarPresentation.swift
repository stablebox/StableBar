import AppKit
import Observation

@MainActor @Observable
final class BarPresentation {
    private struct PreparedWidget {
        let widget: WidgetConfiguration
        let staticBase: WidgetStyle
        let staticUsesMode: Bool
        let hidesWhenEmpty: Bool
        let screenEntries: [(kind: ScreenKind, widget: WidgetConfiguration, staticBase: WidgetStyle, staticUsesMode: Bool)]
    }

    private struct PreparedConfiguration {
        let configNeedsModeConnection: Bool
        let hasWorkspaceWidgets: Bool
        let screenLookKinds: [ScreenKind]
        let widgets: [PreparedWidget]
        let widgetIndexByID: [String: Int]
        let scriptWidgetIDs: [ObjectIdentifier: [String]]
    }

    private weak var store: BarStore?
    private(set) var presentations: [String: WidgetPresentation] = [:]
    private(set) var barStyle = WidgetStyle()
    private(set) var screenBarStyles: [String: WidgetStyle] = [:]
    /// Changes when text has to be drawn again though no style changed.
    private(set) var textGeneration = 0
    /// Precomputed from `store.configuration` in `preparePresentations()`, which must be called whenever `configuration` changes.
    @ObservationIgnored private var prepared: PreparedConfiguration?
    @ObservationIgnored private var cachedOverrides = OrderedStyleOverrides(widgets: [], output: { _ in nil })
    @ObservationIgnored private var cachedScreenOverrides: [String: OrderedStyleOverrides] = [:]
    @ObservationIgnored private var widgetsWithGlobalOverrides: Set<String> = []
    @ObservationIgnored private var widgetsWithOutputMode: Set<String> = []
    @ObservationIgnored private var lastWorkspaceConfigure: (source: WorkspaceSource, workspaces: Bool, mode: Bool)?

    init(store: BarStore) {
        self.store = store
    }

    /// Draws the bar's text again, as a package's font was replaced by another with its name.
    func redrawText() { textGeneration += 1 }

    /// Keeps one presentation per configured widget and has every running script re-resolve
    /// styles when it updates. A script reports to the first store that prepares it, so a store
    /// that only shows the bar's scripts, like the setup preview, doesn't take them over.
    func preparePresentations() {
        guard let store else { return }
        presentations = Dictionary(uniqueKeysWithValues: (store.configuration?.widgets ?? []).map {
            ($0.id, presentations[$0.id] ?? WidgetPresentation())
        })
        prepared = store.configuration.map { buildPrepared($0, scripts: store.widgetScripts.scripts) }
        for script in store.widgetScripts.scripts.values where script.onUpdate == nil {
            script.onUpdate = { [weak self, weak script] in
                guard let script else { return }
                self?.scriptDidUpdate(script)
            }
        }
        updatePresentations()
    }

    private func buildPrepared(_ configuration: Configuration, scripts: [String: ScriptWidget]) -> PreparedConfiguration {
        let screens = ScreenKind.allCases.filter { configuration.screenLooks[$0.rawValue] != nil || configuration.screenLayouts[$0.rawValue] != nil }
        let screenLookKinds = ScreenKind.allCases.filter { configuration.screenLooks[$0.rawValue] != nil }
        let screenLooks = Dictionary(uniqueKeysWithValues: screens.map { ($0, configuration.look(on: $0)) })
        let screenWidgets = Dictionary(uniqueKeysWithValues: screens.map { kind in
            (kind, Dictionary(uniqueKeysWithValues: configuration.onScreen(kind).widgets.map { ($0.id, $0) }))
        })
        var preparedWidgets: [PreparedWidget] = []
        preparedWidgets.reserveCapacity(configuration.widgets.count)
        var widgetIndexByID: [String: Int] = [:]
        widgetIndexByID.reserveCapacity(configuration.widgets.count)
        for (index, widget) in configuration.widgets.enumerated() {
            let staticBase = resolveStyle([configuration.defaults, configuration.roleStyle(widget.role),
                                           configuration.groupStyle(of: widget), widget.barStyle])
            let staticUsesMode = staticBase.usesModeStates || configuration.usesSliderModeStates(widget)
                || widget.layout?.usesModeStates(roles: configuration.roles) == true
                || widget.hoverLayout?.usesModeStates(roles: configuration.roles) == true
                || widget.overlay?.usesModeStates(roles: configuration.roles) == true
            let hidesWhenEmpty = switch widget.content {
            case .script: true
            // The HUD takes no room until a strip for the app in front shows.
            case .contextualHUD: true
            case .agents: true
            case let .provider(name): configuration.providers[name]?.whenVisible != true
            default: false
            }
            var entries: [(kind: ScreenKind, widget: WidgetConfiguration, staticBase: WidgetStyle, staticUsesMode: Bool)] = []
            for kind in screens {
                guard let own = screenWidgets[kind]![widget.id] else { continue }
                let look = screenLooks[kind]!
                let screenBase = resolveStyle([look.defaults, look.roleStyle(own.role), look.groupStyle(of: own), own.barStyle])
                let screenStaticUsesMode = staticUsesMode || screenBase.usesModeStates || look.usesSliderModeStates(own)
                    || own.layout?.usesModeStates(roles: look.roles) == true
                    || own.hoverLayout?.usesModeStates(roles: look.roles) == true
                    || own.overlay?.usesModeStates(roles: look.roles) == true
                entries.append((kind, own, screenBase, screenStaticUsesMode))
            }
            widgetIndexByID[widget.id] = index
            preparedWidgets.append(PreparedWidget(widget: widget, staticBase: staticBase, staticUsesMode: staticUsesMode,
                                                  hidesWhenEmpty: hidesWhenEmpty, screenEntries: entries))
        }
        var scriptWidgetIDs: [ObjectIdentifier: [String]] = [:]
        for widget in configuration.widgets {
            if let script = scripts[widget.id] {
                scriptWidgetIDs[ObjectIdentifier(script), default: []].append(widget.id)
            }
        }
        return PreparedConfiguration(
            configNeedsModeConnection: configuration.needsModeConnection,
            hasWorkspaceWidgets: configuration.widgets.contains { $0.enabled && ($0.content == .workspaces || $0.display == .active) },
            screenLookKinds: screenLookKinds,
            widgets: preparedWidgets,
            widgetIndexByID: widgetIndexByID,
            scriptWidgetIDs: scriptWidgetIDs
        )
    }

    private func scriptDidUpdate(_ script: ScriptWidget) {
        guard let store, let configuration = store.configuration, let prepared else {
            updatePresentations()
            return
        }
        guard let widgetIDs = prepared.scriptWidgetIDs[ObjectIdentifier(script)], !widgetIDs.isEmpty else {
            updatePresentations()
            return
        }
        let output = script.output
        let hasGlobalOverrides = !(output.widgetStyles?.isEmpty ?? true) || output.barStyle != nil
        let hadGlobalOverrides = widgetIDs.contains { widgetsWithGlobalOverrides.contains($0) }
        if hasGlobalOverrides || hadGlobalOverrides {
            updatePresentations()
            return
        }
        let hasOutputMode = output.style?.usesModeStates == true || output.styles?.values.contains(where: \.usesModeStates) == true
        let hadOutputMode = widgetIDs.contains { widgetsWithOutputMode.contains($0) }
        if hasOutputMode != hadOutputMode {
            updatePresentations()
            return
        }
        let mode = modePresentation
        let reduceMotion = SpringClock.shared.reduceMotion
        let screenModes: [ScreenKind: ModePresentation] = prepared.widgets.isEmpty ? [:] : Dictionary(
            uniqueKeysWithValues: ScreenKind.allCases.compactMap { kind in
                configuration.screenLooks[kind.rawValue] != nil || configuration.screenLayouts[kind.rawValue] != nil
                    ? (kind, modePresentation(on: kind)) : nil
            }
        )
        for id in widgetIDs {
            guard let index = prepared.widgetIndexByID[id] else { continue }
            updateWidget(prepared.widgets[index], store: store, configuration: configuration,
                         overrides: cachedOverrides, screenOverrides: cachedScreenOverrides,
                         mode: mode, screenModes: screenModes, reduceMotion: reduceMotion)
        }
    }

    private func resolveDynamicStyle(staticBase: WidgetStyle, override: WidgetStyle?, own: ScriptOutput?) -> WidgetStyle {
        var base = staticBase
        if let override { base = override.inheriting(base) }
        if let style = own?.style { base = style.inheriting(base) }
        if let color = own?.color { base = WidgetStyle(foreground: color).inheriting(base) }
        return base
    }

    private func updateWidget(_ entry: PreparedWidget, store: BarStore, configuration: Configuration,
                              overrides: OrderedStyleOverrides, screenOverrides: [String: OrderedStyleOverrides],
                              mode: ModePresentation, screenModes: [ScreenKind: ModePresentation], reduceMotion: Bool) {
        let widget = entry.widget
        let script = store.widgetScripts.scripts[widget.id]
        let ownOutput = script?.output
        let base = resolveDynamicStyle(staticBase: entry.staticBase, override: overrides.widgets[widget.id], own: ownOutput)
        let outputUsesMode = ownOutput?.style?.usesModeStates == true
            || ownOutput?.styles?.values.contains(where: \.usesModeStates) == true
        let usesMode = entry.staticUsesMode || outputUsesMode || overrides.widgets[widget.id]?.usesModeStates == true
        let animation = ownOutput?.animation ?? widget.animation ?? configuration.bar.animation
        let states = widgetDataStates(ownOutput, widget: widget, providers: configuration.providers)
        // `hidden` below reads the temporary fields, so they go in first.
        // A widget turned off has no script; its output number stays, so the parked script's last
        // `temporary`, shown already, doesn't show again when the widget comes back.
        if let script {
            presentations[widget.id]?.show(script.output.temporary, output: script.outputNumber,
                                           animation: reduceMotion ? nil : animation) { [weak self, weak script] in
                guard let script else { return }
                self?.scriptDidUpdate(script)
            }
        }
        var screenStyles: [String: ResolvedWidgetStyle] = [:]
        if !entry.screenEntries.isEmpty {
            screenStyles.reserveCapacity(entry.screenEntries.count)
            for screen in entry.screenEntries {
                let screenOverride = (screenOverrides[screen.kind.rawValue] ?? overrides).widgets[widget.id]
                let screenBase = resolveDynamicStyle(staticBase: screen.staticBase, override: screenOverride, own: ownOutput)
                let screenStates = widgetDataStates(ownOutput, widget: screen.widget, providers: configuration.providers)
                let screenUsesMode = usesMode || screen.staticUsesMode || screenOverride?.usesModeStates == true
                screenStyles[screen.kind.rawValue] = ResolvedWidgetStyle(base: screenBase, state: screenStates.widget, parts: screenStates.parts,
                                                                         mode: screenUsesMode ? (screenModes[screen.kind] ?? modePresentation(on: screen.kind)) : ModePresentation())
            }
        }
        presentations[widget.id]?.update(style: ResolvedWidgetStyle(base: base, state: states.widget, parts: states.parts,
                                                                    mode: usesMode ? mode : ModePresentation()),
                                         screenStyles: screenStyles,
                                         hidden: (ownOutput?.hidden == true || entry.hidesWhenEmpty && !store.barEditing.hasContent(widget))
                                             && script?.error == nil || Autopilot.shared.hides(widget.id),
                                         display: ownOutput?.display,
                                         visibility: visibilityAnimation(widget.transition ?? configuration.bar.motion.transition, animation: animation,
                                                                         reduceMotion: reduceMotion))
    }

    /// Resolves every widget's style and presence and the bar's style from the configuration and the
    /// current outputs. Only changed values are assigned, so views of unaffected widgets stay valid.
    func updatePresentations() {
        guard let store, let configuration = store.configuration else { return }
        let prepared = self.prepared ?? buildPrepared(configuration, scripts: store.widgetScripts.scripts)
        self.prepared = prepared
        let output = { (id: String) in store.widgetScripts.scripts[id]?.output }
        let overrides = OrderedStyleOverrides(widgets: configuration.widgets, output: output)
        cachedOverrides = overrides
        widgetsWithGlobalOverrides.removeAll(keepingCapacity: true)
        widgetsWithOutputMode.removeAll(keepingCapacity: true)
        for widget in configuration.widgets {
            guard let value = store.widgetScripts.scripts[widget.id]?.output else { continue }
            if !(value.widgetStyles?.isEmpty ?? true) || value.barStyle != nil {
                widgetsWithGlobalOverrides.insert(widget.id)
            }
            if value.style?.usesModeStates == true || value.styles?.values.contains(where: \.usesModeStates) == true {
                widgetsWithOutputMode.insert(widget.id)
            }
        }
        let outputNeedsMode = overrides.bar.usesModeStates || overrides.widgets.values.contains(where: \.usesModeStates)
            || !widgetsWithOutputMode.isEmpty
        if store.managesConnections {
            let nextConfigure = (source: configuration.workspaceSource,
                                 workspaces: prepared.hasWorkspaceWidgets,
                                 mode: prepared.configNeedsModeConnection || outputNeedsMode)
            if lastWorkspaceConfigure.map({ $0 != nextConfigure }) ?? true {
                lastWorkspaceConfigure = nextConfigure
                store.workspaceStore.configure(source: nextConfigure.source,
                                               workspaces: nextConfigure.workspaces,
                                               mode: nextConfigure.mode)
            }
        }
        let mode = modePresentation
        let reduceMotion = SpringClock.shared.reduceMotion
        let screenOverrides = configuration.screenLooks.mapValues { OrderedStyleOverrides(widgets: $0.widgets, output: output) }
        cachedScreenOverrides = screenOverrides
        let screenModes = Dictionary(uniqueKeysWithValues: ScreenKind.allCases.compactMap { kind in
            configuration.screenLooks[kind.rawValue] != nil || configuration.screenLayouts[kind.rawValue] != nil
                ? (kind, modePresentation(on: kind)) : nil
        })
        for entry in prepared.widgets {
            updateWidget(entry, store: store, configuration: configuration,
                         overrides: overrides, screenOverrides: screenOverrides,
                         mode: mode, screenModes: screenModes, reduceMotion: reduceMotion)
        }
        let bar = resolveStyle(barStyleLayers(configuration.bar.style, overrides: overrides), states: StyleStates(mode: mode))
        if barStyle != bar { barStyle = bar }
        let screenBars = Dictionary(uniqueKeysWithValues: prepared.screenLookKinds.map { kind in
            (kind.rawValue, resolveStyle(barStyleLayers(configuration.bar(on: kind).style, overrides: overrides),
                                         states: StyleStates(mode: screenModes[kind] ?? modePresentation(on: kind))))
        })
        if screenBarStyles != screenBars { screenBarStyles = screenBars }
    }

    func barStyle(on kind: ScreenKind) -> WidgetStyle {
        screenBarStyles[kind.rawValue] ?? barStyle
    }

    var modePresentation: ModePresentation {
        guard let store else { return ModePresentation() }
        return ModePresentation(mode: store.configuration?.workspaceSource == .aerospace ? store.workspaceStore.mode : nil,
                                aliases: store.configuration?.modeAliases ?? [:])
    }

    func modePresentation(on kind: ScreenKind) -> ModePresentation {
        guard let store else { return ModePresentation() }
        return ModePresentation(mode: store.configuration?.workspaceSource == .aerospace ? store.workspaceStore.mode : nil,
                                aliases: store.configuration?.look(on: kind).modeAliases ?? [:])
    }
}
