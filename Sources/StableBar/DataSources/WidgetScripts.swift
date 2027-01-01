import Foundation
import Observation

@MainActor @Observable
final class WidgetScripts {
    private weak var store: BarStore?
    var actionErrors: [String: String] = [:]
    var scripts: [String: ScriptWidget] = [:]
    var providers: [String: ScriptWidget] = [:]
    /// Scripts of widgets that are turned off, suspended with their last output, by widget ID. Turned
    /// on again unchanged, the widget shows that output at once while its script runs.
    private var parked: [String: (widget: WidgetConfiguration, script: ScriptWidget)] = [:]
    /// Outputs that providers of these types show instead of running, by type, such as setup's sample meeting.
    var setupOutputs: [String: ScriptOutput] = [:] {
        didSet {
            guard let store, let configuration = store.configuration else { return }
            let types = Set(oldValue.keys).union(setupOutputs.keys)
            for (name, script) in providers where types.contains(configuration.providers[name]!.type) {
                script.stop()
                providers.removeValue(forKey: name)
            }
            run(configuration)
            store.barPresentation.preparePresentations()
            updateSuspension()
        }
    }
    private var visibleWidgets: [Int: Set<String>] = [:]
    private(set) var pauses: Set<PauseReason> = []
    var popupWidgetID: String?
    /// Where this bar's commands keep state on this Mac, as `STABLEBAR_STATE_DIR`; none in tests and offscreen
    /// drawings, so they leave the Mac's folder alone.
    @ObservationIgnored var stateFolder: ScriptStateFolder?
    private(set) var inspectedWidgetID: String?
    private(set) var inspectorOpen = false
    private var eventObservers: [NSObjectProtocol] = []
    private var actions: [UUID: Task<Void, Never>] = [:]
    private var actionTails: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    /// The `latest` actions that wait for their turn, with the newest value to run them with.
    private var waitingValues: [UUID: (action: BlockAction, event: ScriptEvent)] = [:]

    init(store: BarStore) {
        self.store = store
    }

    func run(_ next: Configuration) {
        guard let store else { return }
        let previous = store.configuration?.widgets ?? []
        let environmentChanged = store.configuration?.environment != next.environment
        let runsSame = { (old: WidgetConfiguration?, new: WidgetConfiguration?) in
            old?.content == new?.content && old?.timeout == new?.timeout && old?.environment == new?.environment && !environmentChanged
        }
        for (id, kept) in parked where !runsSame(kept.widget, next.widgets.first { $0.id == id }) {
            kept.script.stop()
            parked.removeValue(forKey: id)
        }
        for (id, script) in scripts {
            let old = previous.first { $0.id == id }
            let new = next.widgets.first { $0.id == id && $0.enabled }
            if case .provider = old?.content {
                scripts.removeValue(forKey: id)
                continue
            }
            if !runsSame(old, new) {
                scripts.removeValue(forKey: id)
                if let old, let off = next.widgets.first(where: { $0.id == id && !$0.enabled }), runsSame(old, off) {
                    script.suspend()
                    parked[id] = (off, script)
                } else {
                    script.stop()
                }
            }
        }
        let usedProviders = next.activeProviders
        for (name, script) in providers {
            if !usedProviders.contains(name) || store.configuration?.providers[name] != next.providers[name]
                || store.configuration?.environment != next.environment {
                script.stop()
                providers.removeValue(forKey: name)
            }
        }
        for name in usedProviders where providers[name] == nil {
            let script = ScriptWidget()
            let provider = next.providers[name]!
            let package = describedPackage(provider.environment)
            let environment = barEnvironment(next.environment, name: name, describedPackage: package)
            if let events = store.registry[provider.type]?.events, !events.isEmpty {
                script.onOutputChange = { [weak self, weak script] previous, output in
                    for event in events {
                        if let variables = event.variables(from: previous, to: output) { self?.send(event, variables, from: script) }
                    }
                }
            }
            if let output = setupOutputs[provider.type] {
                try! script.accept(output)
            } else if provider.type == DataSourceType.merge.name {
                script.start(schedule: SourceSchedule(continuous: true)) { [weak self] in
                    MergeSource(inputs: provider.providers) { self?.providers[$0] }
                }
                script.mergedPoints = { [weak self] series in
                    guard let name = provider.providers.first(where: { series.hasPrefix("\($0).") }) else { return nil }
                    return self?.providers[name]?.points(String(series.dropFirst(name.count + 1)))
                }
            } else {
                script.setDetailedReads(wantsDetailedReads(for: name, in: next))
                script.leastInterval = package.map { leastInterval(of: provider.type, in: $0) }
                script.start(provider: provider, registry: store.registry, environment: environment)
            }
            providers[name] = script
        }
        for widget in next.widgets where widget.enabled {
            switch widget.content {
            case let .provider(name): scripts[widget.id] = providers[name]
            case .script where scripts[widget.id] == nil && parked[widget.id] != nil:
                // `updateSuspension` resumes it, unless scripts are paused.
                scripts[widget.id] = parked.removeValue(forKey: widget.id)!.script
            case let .script(command, interval) where scripts[widget.id] == nil:
                let script = ScriptWidget()
                script.leastInterval = describedPackage(widget.environment).map { leastInterval(of: "script", in: $0) }
                scripts[widget.id] = script
                script.start(command: command, interval: interval, timeout: widget.timeout,
                             environment: commandEnvironment(widget, configuration: next))
            default: break
            }
        }
    }

    /// The package that what gets `environment` belongs to, when it was described in Settings.
    private func describedPackage(_ environment: [String: String]) -> URL? {
        environment["PACKAGE_DIR"].map { URL(filePath: $0) }.flatMap { isDescribedWidget($0) ? $0 : nil }
    }

    private func leastInterval(of type: String, in package: URL) -> Double {
        DescribedWidgets.leastInterval(of: type, hosts: (try? WidgetPackageStore(directory: package).manifest(at: package))?.hosts ?? [])
    }

    func observeEvents(of next: Configuration) {
        let needsWorkspaces = next.widgets.contains { $0.enabled && ($0.content == .workspaces || $0.display == .active) }
        let center = DistributedNotificationCenter.default()
        for observer in eventObservers { center.removeObserver(observer) }
        let events = Set(next.widgets.filter(\.enabled).flatMap(\.events) + next.activeProviders.flatMap { next.providers[$0]!.events }
                         + (needsWorkspaces && next.workspaceSource == .yabai ? [BuiltInEvent.yabai.rawValue] : []))
        eventObservers = events.map { event in
            center.addObserver(forName: Notification.Name(event), object: nil, queue: .main) { [weak self] notification in
                var environment = withoutShellVariables(notification.userInfo as? [String: String] ?? [:])
                if environment["INFO"] == nil, let info = notification.userInfo as? [String: Any] {
                    environment["INFO"] = notificationInfo(info)
                }
                MainActor.assumeIsolated { self?.refreshScripts(for: event, environment: environment) }
            }
        }
    }

    func setVisibleWidgets(ids: Set<String>, displayID: Int) {
        visibleWidgets[displayID] = ids
        updateSuspension()
    }

    func retainDisplays(_ ids: Set<Int>) {
        visibleWidgets = visibleWidgets.filter { ids.contains($0.key) }
        updateSuspension()
    }

    func setInspectedWidget(_ id: String?) {
        inspectedWidgetID = id
        updateSuspension()
    }

    func setInspectorOpen(_ open: Bool) {
        inspectorOpen = open
        if !open { inspectedWidgetID = nil }
        updateSuspension()
    }

    func widgetStatus(for widget: WidgetConfiguration) -> WidgetStatus {
        guard let store else { return .working }
        if !widget.enabled { return .disabled }
        if let error = actionErrors[widget.id] { return .failed("Click action: \(error)") }
        let script = scripts[widget.id]
        if let error = script?.error { return .failed(error) }
        for input in store.configuration?.providerNames(readBy: widget).dropFirst() ?? [] {
            if let error = providers[input]?.error { return .failed("\(input): \(error)") }
        }
        if widget.content == .workspaces, let error = store.workspaceStore.error { return .failed(error) }
        if widget.permissions(source: store.configuration?.workspaceSource ?? .aerospace).contains(.accessibility), !store.appMenu.isTrusted {
            return .accessNeeded(.accessibility)
        }
        if let name = widget.providerName, let provider = store.configuration?.providers[name] {
            let sources = provider.type == DataSourceType.merge.name
                ? provider.providers.map { ("\($0).access", store.configuration!.providers[$0]!.type) } : [("access", provider.type)]
            for (field, type) in sources {
                if let permission = store.registry[type]?.permission, let access = script?.output.fields?[field], access != "granted" {
                    return .accessNeeded(permission)
                }
            }
        }
        if script?.diagnostics.suspended == true { return .paused }
        if let script {
            if script.diagnostics.lastUpdated == nil { return .starting }
            if let name = widget.providerName, let provider = store.configuration?.providers[name],
               store.registry[provider.type]?.continuous == true, script.diagnostics.running {
                return .connected
            }
            if script.diagnostics.running { return .updating }
        }
        return .working
    }

    func setPaused(_ paused: Bool, because reason: PauseReason) {
        if paused { pauses.insert(reason) } else { pauses.remove(reason) }
        updateSuspension()
    }

    func updateSuspension() {
        guard let store else { return }
        store.workspaceStore.dockBadges.isWatching = store.managesConnections && pauses.isEmpty && store.configuration?.showsDockBadges == true
        var visible = visibleWidgets.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        if let popupWidgetID { visible.insert(popupWidgetID) }
        visible.formUnion(store.popup.pins.ids)
        if inspectorOpen, let inspectedWidgetID { visible.insert(inspectedWidgetID) }
        var openPanelIDs = store.popup.pins.ids
        if let popupWidgetID { openPanelIDs.insert(popupWidgetID) }
        let readByOpenPanel = openPanelIDs.reduce(into: Set<String>()) { names, id in
            guard let widget = store.configuration?.widgets.first(where: { $0.id == id }) else { return }
            names.formUnion(store.configuration!.providerNames(readByPanelOf: widget))
        }
        for (name, provider) in providers {
            let definition = store.configuration?.providers[name]
            let sendsSubscribedEvents = store.registry[definition?.type ?? ""]?.events
                .contains { store.configuration?.subscribedEvents.contains($0.rawValue) == true } == true
            let hidden = !readByOpenPanel.contains(name) && (definition?.whenVisible == true && !sendsSubscribedEvents
                && !(store.configuration?.widgets.contains { store.configuration!.providerNames(readBy: $0).contains(name) && visible.contains($0.id) } ?? false)
                || store.configuration?.panelOnlyProviders.contains(name) == true)
            if let configuration = store.configuration {
                provider.setDetailedReads(wantsDetailedReads(for: name, in: configuration))
            }
            if !pauses.isEmpty || hidden { provider.suspend() } else { provider.resume() }
        }
        for widget in store.configuration?.widgets ?? [] {
            if case .script = widget.content {
                if !pauses.isEmpty { scripts[widget.id]?.suspend() } else { scripts[widget.id]?.resume() }
            }
        }
    }

    /// Whether any enabled bar widget (in the base configuration or a screen look), open popup, pinned popup or inspector reads `lists` from `name`.
    func wantsDetailedReads(for name: String, in configuration: Configuration) -> Bool {
        var openWidgets = store?.popup.pins.ids ?? []
        if let popupWidgetID { openWidgets.insert(popupWidgetID) }
        if inspectorOpen, let inspectedWidgetID { openWidgets.insert(inspectedWidgetID) }
        for id in openWidgets {
            guard let widget = configuration.widgets.first(where: { $0.id == id }) else { continue }
            if configuration.providerNames(readBy: widget).contains(name)
                || configuration.providerNames(readByPanelOf: widget).contains(name) {
                return true
            }
        }
        let looks = [configuration] + Array(configuration.screenLooks.values)
        for look in looks {
            for widget in look.widgets where widget.enabled && configuration.providerNames(readBy: widget).contains(name) {
                for block in [widget.layout, widget.hoverLayout, widget.overlay].compactMap({ $0 }) {
                    let needs = block.dataNeeds(liveLeaves: false)
                    if !needs.lists.isEmpty || needs.readsAll { return true }
                }
            }
        }
        return false
    }

    private func commandEnvironment(_ widget: WidgetConfiguration, configuration: Configuration) -> [String: String] {
        guard store != nil else { return [:] }
        return barEnvironment(configuration.environment.merging(widget.environment) { _, widget in widget }, name: widget.id,
                              describedPackage: describedPackage(widget.environment))
    }

    /// `environment` with the `barVariables` set for the widget or provider `name`, of `describedPackage` if it's in one.
    private func barEnvironment(_ environment: [String: String], name: String, describedPackage: URL?) -> [String: String] {
        guard let store else { return environment }
        var environment = environment
        environment["NAME"] = name
        environment["CONFIG_DIR"] = store.configurationStore.configurationURL.deletingLastPathComponent().path
        environment["STABLEBAR"] = Bundle.main.executablePath
        environment["STABLEBAR_CONFIG"] = store.configurationStore.sharedConfigurationURL.path
        let state = if let describedPackage { stateFolder?.folder(ofDescribed: describedPackage.deletingLastPathComponent().lastPathComponent) } else { stateFolder }
        environment["STABLEBAR_STATE_DIR"] = state?.url.path
        return environment
    }

    /// Sends one of StableBar's own events to the widgets and providers that subscribe to it.
    /// `sender`, the provider whose change sent the event, isn't refreshed: it has the change already,
    /// and a refresh would restart it.
    func send(_ event: BuiltInEvent, _ variables: [String: String] = [:], from sender: ScriptWidget? = nil) {
        refreshScripts(for: event.rawValue, environment: variables, skipping: sender)
    }

    func refreshScripts(for event: String, environment: [String: String] = [:], skipping sender: ScriptWidget? = nil) {
        guard let store else { return }
        if event == BuiltInEvent.yabai.rawValue { store.workspaceStore.trigger() }
        var refreshed = Set<ObjectIdentifier>()
        if let sender { refreshed.insert(ObjectIdentifier(sender)) }
        for widget in store.configuration?.widgets ?? [] where widget.enabled {
            let providerEvents: [String]
            if case let .provider(name) = widget.content { providerEvents = store.configuration!.providers[name]!.events }
            else { providerEvents = [] }
            let subscribed = (widget.events + providerEvents).contains(event)
            if subscribed, let script = scripts[widget.id], refreshed.insert(ObjectIdentifier(script)).inserted {
                script.refresh(ScriptEvent(sender: event, environment: environment, canWait: true))
            }
            for input in store.configuration!.providerNames(readBy: widget).dropFirst()
            where subscribed || store.configuration!.providers[input]!.events.contains(event) {
                if let script = providers[input], refreshed.insert(ObjectIdentifier(script)).inserted {
                    script.refresh(ScriptEvent(sender: event, environment: environment, canWait: true))
                }
            }
        }
    }

    /// Refreshes `widget` and, for a merge, the providers it combines, which hold its data. For `afterOutput`, see
    /// `ScriptWidget.refresh`. `exceptAudio` leaves out the audio providers: their listeners report a volume that a moving
    /// slider sets, and restarting them for each value would wait on coreaudiod on the main thread.
    func refresh(_ widget: WidgetConfiguration, event: ScriptEvent, afterOutput: Bool = false, exceptAudio: Bool = false) {
        guard let store else { return }
        let configuration = store.configuration!
        func refreshes(_ provider: String) -> Bool {
            !exceptAudio || ![DataSourceType.audio.name, DataSourceType.microphone.name].contains(configuration.providers[provider]!.type)
        }
        if widget.providerName.map(refreshes) ?? true { scripts[widget.id]?.refresh(event, afterOutput: afterOutput) }
        for input in configuration.providerNames(readBy: widget).dropFirst() where refreshes(input) {
            providers[input]?.refresh(event, afterOutput: afterOutput)
        }
    }

    @discardableResult
    func runAction(_ command: String, widget: WidgetConfiguration,
                   event: ScriptEvent = ScriptEvent(sender: "mouse.clicked")) -> Task<Void, Never> {
        runAction(.command(command), widget: widget, event: event)
    }

    @discardableResult
    func runAction(_ action: BlockAction, widget: WidgetConfiguration,
                   event: ScriptEvent = ScriptEvent(sender: "mouse.clicked")) -> Task<Void, Never> {
        guard let store, store.barEditing.allowsWidgetActions else { return Task {} }
        if let tail = actionTails[widget.id], waitingValues[tail.id]?.action == action {
            waitingValues[tail.id]!.event = event
            return tail.task
        }
        let id = UUID()
        if action.isLatest { waitingValues[id] = (action, event) }
        let script = scripts[widget.id]
        let environment = commandEnvironment(widget, configuration: store.configuration!)
        let previous = actionTails[widget.id]?.task
        let task = Task {
            await previous?.value
            let event = waitingValues.removeValue(forKey: id)?.event ?? event
            defer {
                actions.removeValue(forKey: id)
                if actionTails[widget.id]?.id == id { actionTails.removeValue(forKey: widget.id) }
            }
            do {
                try Task.checkCancellation()
                try await perform(action, event: event, timeout: widget.timeout, environment: environment)
                // The audio providers' listeners follow the default device, and restarting them would wait on coreaudiod on the
                // main thread.
                let followsItself = if case .selectAudioDevice = action { true } else { false }
                if !followsItself, let script, scripts[widget.id] === script {
                    let setsVolume = if case .latest(.set) = action { true } else { false }
                    refresh(widget, event: ScriptEvent(sender: "action", environment: event.environment), afterOutput: action.isLatest,
                            exceptAudio: setsVolume)
                }
                if actionErrors[widget.id] != nil { actionErrors[widget.id] = nil }
            } catch {
                if Task.isCancelled { return }
                actionErrors[widget.id] = error.localizedDescription
            }
        }
        actions[id] = task
        actionTails[widget.id] = (id, task)
        return task
    }

    private func perform(_ action: BlockAction, event: ScriptEvent, timeout: Double, environment: [String: String]) async throws {
        switch action {
        case let .command(command):
            _ = try await runCommand("/bin/zsh", arguments: ["-c", command],
                                     timeout: timeout, environment: event.commandEnvironment(environment))
        case let .set(setting):
            let value = event.environment["VALUE"]!
            try await BlockingWork.run { try setting.set(value) }
        case let .nowPlaying(command):
            try await NowPlaying.send(command)
        case let .selectAudioDevice(id, input):
            // coreaudiod answers once it has moved every app's sound, which takes tens of milliseconds.
            try await BlockingWork.run { try AudioMonitor.setDefaultDevice(id, input: input) }
        case let .latest(action):
            try await perform(action, event: event, timeout: timeout, environment: environment)
        }
    }

    func move(_ source: MenuBarItemSource, to placement: MenuBarItemPlacement, before index: Int?, in widget: WidgetConfiguration) {
        guard let store, case let .menuBarItems(_, _, _, _, hidden, _, _) = widget.content else { return }
        let properties = menuBarItemsProperties(shown: widget.shownMenuBarItems, hidden: hidden, rowOrder: widget.menuBarRowOrder, moving: source,
                                                to: placement, before: index, among: store.appMenu.menuBarItems)
        do {
            try store.customizationHistory.change(ConfigurationEdit(action: .set, id: widget.id, properties: properties))
            if actionErrors[widget.id] != nil { actionErrors[widget.id] = nil }
        } catch {
            actionErrors[widget.id] = errorMessage(error)
        }
    }

    /// The order in effect for the row of the widget with `id`, on `kind` of screen.
    func rowOrder(of id: String, on kind: ScreenKind) -> [MenuBarItemReference]? {
        store?.configuration?.onScreen(kind).widgets.first { $0.id == id }?.menuBarRowOrder
    }

    /// Moves the item at `position` in the open `row` of the widget with `id` before the one at `index`, and gives the
    /// places in `row` its items now come from, with what to tell when that isn't the order just made. The row stays open,
    /// to take the next drag.
    func rearrange(_ row: [MenuBarItem], moving position: Int, before index: Int, inWidget id: String,
                   on kind: ScreenKind) -> (places: [Int], warning: String?) {
        guard let store, let order = rowOrder(of: id, on: kind) else { return (Array(row.indices), nil) }
        // An app that quit since the row opened still has its items in it.
        let items = row + store.appMenu.menuBarItems.filter { item in !row.contains { $0.key == item.key } }
        let next = menuBarRowOrder(order, row: row, moving: position, before: index, among: items)
        func rest() -> [[String: ConfigurationValue]] {
            ([store.effectiveDocument] + ScreenKind.allCases.compactMap { store.screenDocuments[$0.rawValue] })
                .map { $0.withoutRowOrder(ofWidget: id) }
        }
        let before = rest()
        do {
            // As a list, the edit is written at once, so the row can say when the file can't be saved.
            try store.popup.stayingOpen {
                try store.customizationHistory.change([ConfigurationEdit(action: .set, id: id,
                                                                         properties: ["rowOrder": .array(next.map(\.configurationValue))])])
            }
            if actionErrors[id] != nil { actionErrors[id] = nil }
        } catch {
            actionErrors[id] = errorMessage(error)
            return (Array(row.indices), nil)
        }
        // Saving also brings in what changed in the file since the bar last read it, which the popup doesn't show.
        if rest() != before { store.popup.close() }
        // A profile or an override can set the order over the one just saved.
        let saved = rowOrder(of: id, on: kind) ?? next
        return (row.places(by: saved), saved == next ? nil : orderSetElsewhere(saved, for: id))
    }

    /// What to tell when `order` is in effect for the row of the widget with `id` instead of the one saved for it.
    func orderSetElsewhere(_ order: [MenuBarItemReference], for id: String) -> String {
        // The origins are the shared bar's: a screen's own theme can bring in a profile they don't name.
        guard let store, let origin = store.origins["widgets.\(id).rowOrder"],
              store.configuration?.widgets.first(where: { $0.id == id })?.menuBarRowOrder == order
        else { return "Another setting, such as a profile, sets this row’s order here. Change it there." }
        let file = URL(filePath: origin.file).lastPathComponent
        let source = origin.profile.map { "The profile “\($0)” in \(file)" } ?? "Another setting in \(file)"
        return "\(source) sets this row’s order. Change it there."
    }

    /// Selects the keyboard input source with `id`, or without one, the next, for a click on `widget`.
    func selectInputSource(_ id: String?, widget: WidgetConfiguration) {
        do {
            try InputSourceMonitor.select(id)
            if actionErrors[widget.id] != nil { actionErrors[widget.id] = nil }
        } catch {
            actionErrors[widget.id] = errorMessage(error)
        }
    }

    /// Makes the audio device with `id` the default output, or with `input` the default input, for a click on `widget`.
    func selectAudioDevice(_ id: String, input: Bool, widget: WidgetConfiguration) {
        runAction(.selectAudioDevice(id, input: input), widget: widget)
    }

    func stop() {
        for script in scripts.values { script.stop() }
        for kept in parked.values { kept.script.stop() }
        parked.removeAll()
        for provider in providers.values { provider.stop() }
        providers.removeAll()
        scripts.removeAll()
        for action in actions.values { action.cancel() }
        actions.removeAll()
        actionTails.removeAll()
        waitingValues.removeAll()
        for observer in eventObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        eventObservers.removeAll()
    }
}

func withoutShellVariables(_ environment: [String: String]) -> [String: String] {
    let shell = shellEnvironment.withLock { $0 }
    return environment.filter { shell[$0.key] == nil }
}

/// A distributed notification's payload as JSON. `JSONSerialization` raises an exception on values
/// JSON can't hold, so dates become ISO 8601 strings and the rest, such as data, is left out.
func notificationInfo(_ payload: [String: Any]) -> String? {
    func jsonValue(_ value: Any) -> Any? {
        switch value {
        case let date as Date: date.formatted(.iso8601)
        case let array as [Any]: array.compactMap(jsonValue)
        case let dictionary as [String: Any]: dictionary.compactMapValues(jsonValue)
        default: JSONSerialization.isValidJSONObject([value]) ? value : nil
        }
    }
    guard let data = try? JSONSerialization.data(withJSONObject: payload.compactMapValues(jsonValue), options: [.sortedKeys]) else {
        return nil
    }
    return String(decoding: data, as: UTF8.self)
}
