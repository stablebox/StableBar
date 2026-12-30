import AppKit
import SwiftUI

/// Runs the drop zone for all of StableBar: the bar passes it drags from other apps, it shows the overlay of targets
/// under the bar and the shelf, has `DropZoneStateMachine` decide, and runs the target dropped on. Callers can mask the
/// shelf with `maskShelf` during a screen share.
@MainActor @Observable
final class DropZone {
    static var shared = DropZone()
    /// What the bar takes from a drag: files, links, text and images.
    static let pasteboardTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .png, .tiff]

    private(set) var machine = DropZoneStateMachine()
    private(set) var configuration = DropZoneConfiguration()
    /// What the drag over the zone carries.
    private(set) var payload = DropPayload()
    /// The Shelf widget anchor the open shelf belongs to, if opened under a widget pill.
    private(set) var openShelfAnchorID: ObjectIdentifier?
    /// Whether closing the shelf on its current display tucks it into a visible bar-edge tab.
    private(set) var shelfOpenTucksToEdgeTab: Bool?
    /// Non-nil when watching the screenshot folder fails while `autoCatchScreenshots` is on.
    private(set) var screenshotWatcherError: String?
    /// Whether the shelf panel currently opens above a bottom bar.
    private(set) var shelfAtBottom = false
    @ObservationIgnored weak var store: BarStore?
    @ObservationIgnored private var overlay: DropZoneOverlayPanel?
    @ObservationIgnored private var shelf: DropShelfPanel?
    @ObservationIgnored private var edgeTabs: [CGDirectDisplayID: EdgeTab] = [:]
    @ObservationIgnored private let overlayMotion = PanelMotion()
    @ObservationIgnored private let shelfMotion = PanelMotion(reducedMotionFade: 0.12)
    @ObservationIgnored private let shelfPush = CardPush()
    @ObservationIgnored private var overlayAtBottom = false
    /// Where the edge tab that opened or received a drop lives, or where fingers pulled, so the shelf opens aligned beneath it.
    @ObservationIgnored private var edgeTabOrigin: (displayID: CGDirectDisplayID, x: CGFloat?)?
    /// Horizontal screen coordinate of the most recent drop overlay, so the shelf stays aligned with it.
    @ObservationIgnored private var lastDropX: CGFloat?
    @ObservationIgnored private weak var bar: NSWindow?
    /// The bar the finished drop landed on; a later drag may have moved `bar` to another display meanwhile.
    @ObservationIgnored private weak var droppedOnBar: NSWindow?
    /// Where the pointer let go of the finished drop; it may have moved on while the target ran.
    @ObservationIgnored private var droppedAtX: CGFloat?
    @ObservationIgnored private var shelfAnchors: [ObjectIdentifier: WeakView] = [:]
    /// Only set for an explicit click on a Shelf pill, so later CLI or palette opens don't reuse an earlier screen.
    @ObservationIgnored private weak var requestedShelfAnchor: NSView?
    @ObservationIgnored private weak var openShelfAnchor: NSView?
    /// Whether the shelf opens from the edge tab, at the tab, rather than under a Shelf pill.
    @ObservationIgnored private var opensAtEdgeTab = false
    @ObservationIgnored private var pendingBarsRefresh: Task<Void, Never>?
    @ObservationIgnored private var graceTimer: Task<Void, Never>?
    @ObservationIgnored private var outsideClicks: [Any] = []
    @ObservationIgnored private let sensor = DragSensor()
    @ObservationIgnored private let bulge = DropZoneBulge()
    @ObservationIgnored private var bulgePanel: DropZoneBulgePanel?
    /// The bar's edge the bulge hangs from, once it shows.
    @ObservationIgnored private var bulgeEdge: CGRect?
    /// The look the bulge is drawn in, which a script can change during a drag.
    @ObservationIgnored private var bulgeLook: DropZoneLook?
    /// The bar a drag from another app is nearing, or a trackpad pull is on.
    @ObservationIgnored private var approach: Approach?
    @ObservationIgnored private let screenshotWatcher = DropShelfScreenshotWatcher()
    @ObservationIgnored private var isShowingShelfSharePicker = false

    private struct WeakView {
        weak var view: NSView?
    }

    @MainActor
    private final class EdgeTab {
        let displayID: CGDirectDisplayID
        let state: DropShelfEdgeTabState
        var panel: DropShelfEdgeTabPanel
        let motion = PanelMotion(reducedMotionFade: 0.12)
        var atBottom = false
        var isShown = false

        init(displayID: CGDirectDisplayID, state: DropShelfEdgeTabState, panel: DropShelfEdgeTabPanel) {
            self.displayID = displayID
            self.state = state
            self.panel = panel
        }
    }

    private struct Approach {
        /// The bar's visible rect on screen.
        var edge: CGRect
        var upward: Bool
        var kind: ScreenKind
        var level: NSWindow.Level
        var behavior: NSWindow.CollectionBehavior
        /// The scheme macOS last gave the display's menu bar.
        var menuBar: ColorScheme?
        var x: CGFloat
        var distance: Double
    }

    init() {
        watchShelfStore()
        sensor.onReading = { [weak self] in self?.sensed($0) }
        bulge.onHidden = { [weak self] in
            self?.bulgePanel?.orderOut(nil)
            self?.bulgeEdge = nil
            self?.bulgeLook = nil
        }
        screenshotWatcher.onScreenshot = { [weak self] url in
            guard let self, !DropShelfStore.shared.isMasked else { return }
            DropShelfStore.shared.add([ShelfItem(.file(url), badge: "Screenshot")])
            FeedbackToast.shared.show("Screenshot added to Shelf", detail: url.lastPathComponent,
                                      symbol: "camera.viewfinder", tone: .positive, bar: self.shelfToastBar)
        }
        screenshotWatcher.onAccessChange = { [weak self] error in
            self?.screenshotWatcherError = error
        }
        screenshotWatcher.onAccessDenied = { [weak self] folder in
            guard let self else { return }
            self.screenshotWatcherError = self.screenshotWatcher.accessError
            FeedbackToast.shared.show("Couldn't watch screenshots",
                                      detail: "Allow StableBar to access \(folder.lastPathComponent) in Privacy & Security › Files and Folders.",
                                      symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 3.5, bar: self.shelfToastBar)
        }
    }

    func configure(_ configuration: DropZoneConfiguration) {
        self.configuration = configuration
        watchShelfStore()
        if NSApp != nil {
            // Hash the stable launch configuration path so switching screen-setup bars doesn't fork pinned storage.
            let folder = DropShelfStore.persistenceFolder(for: store?.configurationStore.sharedConfigurationURL)
            DropShelfStore.shared.configurePersistence(folder: folder, enabled: configuration.shelf.persistPinned)
        } else {
            DropShelfStore.shared.setPersistPinned(configuration.shelf.persistPinned)
        }
        let entries = currentShelfScreens()
        pruneDisconnectedEdgeTabs(keeping: Set(entries.map(\.info.id)))
        let effects = machine.handle(.configure(overlay: configuration.enabled))
            + machine.handle(.shelfWidgetChanged(suppressesEdgeTabs(in: entries.map(\.info))))
            + machine.handle(.shelfItemsChanged(!DropShelfStore.shared.items.isEmpty))
        perform(effects)
        if machine.edgeTabOut, !effects.contains(.showEdgeTab) { syncEdgeTabs(entries: entries) }
        refreshOpenShelfWidgetState()
        if configuration.enabled, NSApp != nil { sensor.start() } else { sensor.stop() }
        screenshotWatcher.setEnabled(configuration.shelf.autoCatchScreenshots && NSApp != nil)
        screenshotWatcherError = screenshotWatcher.accessError
    }

    /// Re-evaluates tucked edge tabs and open-shelf state after bar windows appear, hide, move, or change Spaces behavior.
    func barsUpdated() {
        let entries = currentShelfScreens()
        pruneDisconnectedEdgeTabs(keeping: Set(entries.map(\.info.id)))
        let effects = machine.handle(.shelfWidgetChanged(suppressesEdgeTabs(in: entries.map(\.info))))
        perform(effects)
        if machine.edgeTabOut, !effects.contains(.showEdgeTab) { syncEdgeTabs(entries: entries) }
        refreshOpenShelfWidgetState()
    }

    /// Coalesces anchor appear/disappear notifications to run after SwiftUI finishes its layout pass.
    private func scheduleBarsUpdated() {
        guard NSApp != nil, store != nil, pendingBarsRefresh == nil else { return }
        pendingBarsRefresh = Task { [weak self] in
            guard let self else { return }
            pendingBarsRefresh = nil
            barsUpdated()
        }
    }

    private func refreshOpenShelfWidgetState() {
        guard isShelfOpen else { return }
        if let anchor = openShelfAnchor, anchor.window?.isVisible != true {
            openShelfAnchor = nil
            if openShelfAnchorID != nil { openShelfAnchorID = nil }
        }
        let tucksToEdgeTab = screenShowsEdgeTab(openShelfAnchor?.window?.screen ?? shelf?.screen)
        if shelfOpenTucksToEdgeTab != tucksToEdgeTab { shelfOpenTucksToEdgeTab = tucksToEdgeTab }
    }

    /// Registers a Shelf pill's view so CLI (`--shelf --open`), palette, and clicks can open directly under that display's pill.
    func register(shelfAnchor: NSView) {
        shelfAnchors = shelfAnchors.filter { $0.value.view != nil }
        shelfAnchors[ObjectIdentifier(shelfAnchor)] = WeakView(view: shelfAnchor)
        scheduleBarsUpdated()
    }

    func unregister(shelfAnchor: NSView) {
        let id = ObjectIdentifier(shelfAnchor)
        shelfAnchors.removeValue(forKey: id)
        if requestedShelfAnchor === shelfAnchor { requestedShelfAnchor = nil }
        if openShelfAnchor === shelfAnchor { openShelfAnchor = nil }
        if openShelfAnchorID == id { openShelfAnchorID = nil }
        scheduleBarsUpdated()
    }

    func isShelfOpen(at anchor: NSView) -> Bool {
        openShelfAnchorID == ObjectIdentifier(anchor)
    }

    func registeredShelfAnchors() -> [NSView] {
        shelfAnchors = shelfAnchors.filter { $0.value.view != nil }
        return shelfAnchors.values.compactMap(\.view)
    }

    /// Hides the shelf and keeps drags from opening the overlay while `masked`, such as while the screen is shared.
    func maskShelf(_ masked: Bool) {
        if masked {
            opensAtEdgeTab = false
            edgeTabOrigin = nil
            requestedShelfAnchor = nil
        }
        DropShelfStore.shared.setMasked(masked)
        perform(machine.handle(.mask(masked)))
        CommandPalette.shared.reloadShelf()
    }

    func clearShelf() { DropShelfStore.shared.clear(includePinned: true) }

    /// Shows a scene's drag and tab without a panel: the scene draws the views. The machine handles the drag's events, and
    /// its effects, which would open panels and run targets, are dropped.
    func showSample(_ sample: SceneFile.DropZone, configuration: DropZoneConfiguration) {
        self.configuration = configuration
        openShelfAnchorID = nil
        shelfOpenTucksToEdgeTab = nil
        payload = switch sample.payload {
        case .files: DropPayload(files: [URL(filePath: "/Users/Shared/Quarterly report.pdf")])
        case .image: DropPayload(files: [URL(filePath: "/Users/Shared/Photo.png")])
        case .text: DropPayload(text: "Meet at the café at 6")
        case .link: DropPayload(links: [URL(string: "https://github.com/stablebar/stablebar")!])
        }
        _ = machine.handle(.configure(overlay: true))
        _ = machine.handle(.shelfItemsChanged(!DropShelfStore.shared.items.isEmpty))
        guard let id = sample.hover ?? sample.processing else { return }
        _ = machine.handle(.dragEntered)
        _ = machine.handle(.dragMoved(.target(id)))
        if sample.processing != nil { _ = machine.handle(.dropped(.target(id))) }
    }

    func toggleShelf(anchor: NSView?) {
        if let anchor { register(shelfAnchor: anchor) }
        if isShelfOpen, let anchor, openShelfAnchorID != ObjectIdentifier(anchor) {
            requestedShelfAnchor = anchor
            opensAtEdgeTab = false
            edgeTabOrigin = nil
            showShelf(drop: nil)
            return
        }
        requestedShelfAnchor = anchor
        opensAtEdgeTab = false
        edgeTabOrigin = nil
        perform(machine.handle(.toggleShelf))
    }

    func openShelfFromEdgeTab(on displayID: CGDirectDisplayID) {
        guard machine.mode == .idle else { return }
        let tabX = edgeTabs[displayID]?.panel.frame.midX
        edgeTabOrigin = (displayID, tabX)
        requestedShelfAnchor = nil
        opensAtEdgeTab = true
        perform(machine.handle(.openShelf))
    }

    /// Opens the shelf, unless it's open, under its widget or near the pointer. False when it can't, as while a drag or
    /// a drop is under way.
    @discardableResult
    func openShelf() -> Bool {
        if !isShelfOpen { toggleShelf(anchor: nil) }
        return isShelfOpen
    }

    /// Whether a 2-finger trackpad pull from the bar should target the Shelf.
    var canPullDownShelf: Bool {
        !DropShelfStore.shared.isMasked
            && (configuration.enabled || !DropShelfStore.shared.items.isEmpty || !registeredShelfAnchors().isEmpty)
    }

    /// Swells the bar under a 2-finger trackpad pull at `point` on screen.
    func showTrackpadPullBulge(progress: Double, at point: CGPoint) {
        guard let approach = approach(to: point) else { return }
        self.approach = approach
        send(.pulled(progress))
    }

    /// Retracts a trackpad pull bulge when the pull cancels or commits.
    func flattenTrackpadPullBulge() { send(.pullEnded) }

    /// Opens the shelf aligned with a 2-finger pull at screen coordinate `x` on `bar`.
    func openShelfFromPull(at x: CGFloat, on bar: BarPanel) {
        guard machine.mode == .idle, let displayID = bar.screen.flatMap(Self.displayID(of:)) else { return }
        edgeTabOrigin = (displayID, x)
        requestedShelfAnchor = nil
        opensAtEdgeTab = true
        perform(machine.handle(.openShelf))
    }

    func closeShelf() { perform(machine.handle(.closeShelf)) }

    /// Carries the open shelf toward the bar by a push's progress, or lets it spring back for nil.
    func pushShelf(_ progress: Double?) {
        guard let progress else { return shelfPush.letGo() }
        guard let shelf else { return }
        let frame = shelf.contentView!.bounds
        shelfPush.carry(.init(windows: [shelf], frame: frame, source: frame.midX, room: 6, barAtBottom: shelfAtBottom), to: progress)
    }

    var isShelfOpen: Bool { machine.mode == .shelfOpen }

    /// Shows the Tuck control in the shelf header when closing the shelf will rest it on this display's bar-edge tab.
    var showsTuckButton: Bool { (shelfOpenTucksToEdgeTab ?? !machine.hasShelfWidget) && !DropShelfStore.shared.items.isEmpty }

    private func watchShelfStore() {
        DropShelfStore.shared.onItemsChange = { [weak self] hasItems in
            self?.shelfItemsChanged(hasItems)
        }
        DropShelfStore.shared.onPersistenceError = { [weak self] message in
            guard let self else { return }
            FeedbackToast.shared.show("Problem with pinned items", detail: message,
                                      symbol: "exclamationmark.triangle.fill", tone: .warning,
                                      duration: 3.5, bar: self.shelfToastBar)
        }
    }

    private func shelfItemsChanged(_ hasItems: Bool) {
        let effects = machine.handle(.shelfItemsChanged(hasItems))
        perform(effects)
        if machine.edgeTabOut, !effects.contains(.showEdgeTab) { syncEdgeTabs() }
        if machine.mode == .shelfOpen { resizeShelfIfNeeded() }
        CommandPalette.shared.reloadShelf()
    }

    private func shelfAnchor(in window: NSWindow?) -> NSView? {
        guard let window else { return nil }
        return registeredShelfAnchors().first { $0.window === window && $0.window?.isVisible == true }
    }

    private func shelfAnchor(on screen: NSScreen?) -> NSView? {
        guard let screen else { return nil }
        return registeredShelfAnchors().first { $0.window?.isVisible == true && $0.window?.screen === screen }
    }

    private func anyVisibleShelfAnchor() -> NSView? {
        if let mainAnchor = shelfAnchor(on: NSScreen.main) { return mainAnchor }
        return registeredShelfAnchors().first { $0.window?.isVisible == true }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { Self.displayID(of: $0) == displayID }
    }

    private func visibleBarWindow(on screen: NSScreen) -> NSWindow? {
        guard let store, NSScreen.screens.contains(screen),
              let panel = store.barPanel(BarDisplay(screen: screen).id),
              panel.isVisible else { return nil }
        return panel
    }

    /// Whether the shelf is at hand: the drop zone is on, a Shelf widget is on the bar, or something waits on it.
    var offersShelf: Bool {
        configuration.enabled || !DropShelfStore.shared.items.isEmpty || !registeredShelfAnchors().isEmpty || hasShelfWidgetOnScreen(nil)
    }

    /// Whether the bar on `screen` shows a Shelf widget, judged as the bar judges it, with its display rules.
    private func hasShelfWidgetOnScreen(_ screen: NSScreen?) -> Bool {
        guard let store, let configuration = store.configuration else { return false }
        guard let screen, NSScreen.screens.contains(screen) else {
            return configuration.widgets.contains { $0.enabled && $0.content == .dropShelf }
        }
        let display = BarDisplay(screen: screen)
        return configuration.onScreen(ScreenKind(display)).widgets.contains {
            $0.enabled && $0.content == .dropShelf && store.barEditing.visibility(of: $0, on: display).reasons.isEmpty
        }
    }

    private func currentShelfScreens() -> [(info: DropShelfScreen, screen: NSScreen, bar: NSWindow?)] {
        guard NSApp != nil else { return [] }
        return NSScreen.screens.compactMap { screen in
            guard let id = Self.displayID(of: screen) else { return nil }
            let bar = visibleBarWindow(on: screen)
            return (DropShelfScreen(id: id, hasVisibleBar: bar != nil, hasShelfWidget: hasShelfWidgetOnScreen(screen)), screen, bar)
        }
    }

    private func suppressesEdgeTabs(in screens: [DropShelfScreen]? = nil) -> Bool {
        guard NSApp != nil, store?.configuration != nil else { return hasShelfWidgetOnScreen(nil) }
        return DropShelfEdgeTabLayout.displays(in: screens ?? currentShelfScreens().map(\.info)).isEmpty
    }

    private func screenShowsEdgeTab(_ screen: NSScreen?) -> Bool {
        guard let screen, let id = Self.displayID(of: screen) else { return !machine.hasShelfWidget }
        guard NSApp != nil, store?.configuration != nil else { return !hasShelfWidgetOnScreen(screen) }
        let info = DropShelfScreen(id: id, hasVisibleBar: visibleBarWindow(on: screen) != nil, hasShelfWidget: hasShelfWidgetOnScreen(screen))
        return !DropShelfEdgeTabLayout.displays(in: [info]).isEmpty
    }

    // MARK: Approach

    /// How far `pointer` is from a bar whose visible rect on screen is `barFrame`, toward the screen's middle, or nil
    /// beside the bar's ends.
    nonisolated static func approachDistance(pointer: CGPoint, barFrame: CGRect, atBottom: Bool) -> Double? {
        guard pointer.x >= barFrame.minX, pointer.x <= barFrame.maxX else { return nil }
        return atBottom ? pointer.y - barFrame.maxY : barFrame.minY - pointer.y
    }

    private func sensed(_ reading: DragSensor.Reading?) {
        guard let reading, reading.takeable, let approach = approach(to: reading.location) else {
            approach = nil
            return send(.dragWentAway)
        }
        self.approach = approach
        send(.dragApproached(distance: approach.distance))
    }

    /// Hands `event` to the machine, writing it back only when it changed: the sensor reports a still drag on every tick,
    /// and an in-place mutation would redraw the views that read the machine each time.
    func send(_ event: DropZoneStateMachine.Event) {
        var next = machine
        let effects = next.handle(event)
        if next != machine { machine = next }
        perform(effects)
    }

    /// The bar on the screen under `point`, if `point` is along it.
    private func approach(to point: CGPoint) -> Approach? {
        guard let store, let configuration = store.configuration,
              let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) else { return nil }
        let display = BarDisplay(screen: screen)
        guard let bar = store.barPanel(display.id), bar.isVisible else { return nil }
        // The bar's window can be taller than the bar it draws, by its margins.
        let visible = configuration.barGeometry(for: display).visibleRect(width: bar.frame.width)
        let edge = CGRect(x: bar.frame.minX + visible.minX, y: bar.frame.maxY - visible.maxY, width: visible.width, height: visible.height)
        let upward = edge.midY < screen.frame.midY
        guard let distance = Self.approachDistance(pointer: point, barFrame: edge, atBottom: upward) else { return nil }
        return Approach(edge: edge, upward: upward, kind: ScreenKind(display), level: bar.level, behavior: bar.collectionBehavior,
                        menuBar: MenuBarAppearance.shared.schemes[display.id], x: point.x, distance: distance)
    }

    private func showBulge(_ proximity: Double) {
        guard let approach, let store, let look = DropZoneLook.resolve(store: store, kind: approach.kind, menuBar: approach.menuBar) else { return }
        if !bulge.isShowing || bulgeEdge != approach.edge || bulgeLook != look {
            let panel = bulgePanel ?? DropZoneBulgePanel()
            bulgePanel = panel
            (bulgeEdge, bulgeLook) = (approach.edge, look)
            panel.show(bulge, look: look, edge: approach.edge, upward: approach.upward, level: approach.level, behavior: approach.behavior)
        }
        bulge.approach(proximity: proximity, x: DropZoneBulge.centre(for: approach.x, along: approach.edge))
    }

    // MARK: Drags

    /// Whether the bar should take this drag: one from another app that carries something the zone can use. StableBar's
    /// own drags, such as moving widgets or workspace windows, stay with their views.
    static func takes(_ info: any NSDraggingInfo) -> Bool {
        info.draggingSource == nil && !payload(from: info.draggingPasteboard).isEmpty
    }

    static func payload(from pasteboard: NSPasteboard) -> DropPayload {
        var payload = DropPayload()
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        payload.files = urls.filter(\.isFileURL)
        payload.links = urls.filter { !$0.isFileURL }
        if payload.files.isEmpty {
            payload.imageData = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
        }
        if urls.isEmpty, payload.imageData == nil, let text = pasteboard.string(forType: .string), !text.isEmpty {
            payload.text = text
        }
        return payload
    }

    /// The bar's part of a drag: it arms the zone and reports the docked app's icon or the shelf pill under the pointer.
    func barDragUpdated(_ info: any NSDraggingInfo, slot: DropSlot?, bar: NSWindow) -> NSDragOperation {
        let barChanged = self.bar !== bar
        self.bar = bar
        let previousCount = targets.count
        payload = Self.payload(from: info.draggingPasteboard)
        let accepted = slot.flatMap { accepts($0) ? $0 : nil }
        let effects = machine.handle(.dragMoved(accepted))
        perform(effects)
        if !effects.contains(.showOverlay),
           (barChanged && configuration.enabled && (machine.mode == .armed || machine.slot != nil))
               || (targets.count != previousCount && overlay?.isVisible == true) {
            showOverlay()
        }
        return canAcceptDrop && accepted != nil ? .copy : []
    }

    func overlayDragUpdated(_ info: any NSDraggingInfo, slot: DropSlot?) -> NSDragOperation {
        let previousCount = targets.count
        payload = Self.payload(from: info.draggingPasteboard)
        let accepted = slot.flatMap { accepts($0) ? $0 : nil }
        perform(machine.handle(.dragMoved(accepted)))
        if targets.count != previousCount, overlay?.isVisible == true { showOverlay() }
        return canAcceptDrop && accepted != nil ? .copy : []
    }

    func dragExited() { perform(machine.handle(.dragExited)) }
    func dragEnded() { perform(machine.handle(.dragEnded)) }

    func drop(_ info: any NSDraggingInfo, slot: DropSlot?) -> Bool {
        payload = Self.payload(from: info.draggingPasteboard)
        let accepted = slot.flatMap { accepts($0) ? $0 : nil }
        let effects = machine.handle(.dropped(accepted))
        perform(effects)
        return effects.contains { if case .run = $0 { true } else { false } }
    }

    func edgeTabDragUpdated(_ info: any NSDraggingInfo, on displayID: CGDirectDisplayID) -> NSDragOperation {
        guard !DropShelfStore.shared.isMasked, Self.takes(info) else {
            if edgeTabs[displayID]?.state.targeted == true { edgeTabs[displayID]?.state.targeted = false }
            return []
        }
        if edgeTabs[displayID]?.state.targeted == false { edgeTabs[displayID]?.state.targeted = true }
        return .copy
    }

    func edgeTabDragExited(on displayID: CGDirectDisplayID) {
        if edgeTabs[displayID]?.state.targeted == true { edgeTabs[displayID]?.state.targeted = false }
    }

    func dropOnEdgeTab(_ info: any NSDraggingInfo, on displayID: CGDirectDisplayID) -> Bool {
        if edgeTabs[displayID]?.state.targeted == true { edgeTabs[displayID]?.state.targeted = false }
        guard !DropShelfStore.shared.isMasked else { return false }
        let payload = Self.payload(from: info.draggingPasteboard)
        guard !payload.isEmpty else { return false }
        // The drag may have armed the zone on its way past the bar; disarm it so the shelf can open after the add.
        perform(machine.handle(.dragEnded))
        let tabX = edgeTabs[displayID]?.panel.frame.midX
        let targetScreen = screen(for: displayID) ?? edgeTabs[displayID]?.panel.screen
        let targetBar = targetScreen.flatMap { visibleBarWindow(on: $0) } ?? bar
        Task { [weak self] in
            do {
                try await DropShelfStore.shared.add(payload)
                guard let self else { return }
                if machine.mode != .masked, machine.mode != .shelfOpen {
                    opensAtEdgeTab = true
                    edgeTabOrigin = (displayID, tabX)
                    requestedShelfAnchor = nil
                }
                perform(machine.handle(.edgeTabDropAdded))
            } catch {
                NSSound.beep()
                let message = errorMessage(error)
                FileHandle.standardError.write(Data("Drop zone: \(message)\n".utf8))
                FeedbackToast.shared.show("Drop failed", detail: message, symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: targetBar)
            }
        }
        return true
    }

    private var canAcceptDrop: Bool {
        switch machine.mode {
        case .armed, .hoveringSlot: true
        case .idle, .processing, .shelfOpen, .masked: false
        }
    }

    func accepts(_ slot: DropSlot) -> Bool {
        switch slot {
        case .dockedApp: return !payload.files.isEmpty || !payload.links.isEmpty
        case let .target(id):
            if id == DropTarget.BuiltIn.shelf.rawValue, DropShelfStore.shared.isMasked { return false }
            return target(id).map(payload.accepts) ?? false
        }
    }

    /// The target with `id`; the shelf widget's pill takes drops for the shelf even when the overlay leaves it out.
    private func target(_ id: String) -> DropTarget? {
        configuration.targets.first { $0.id == id } ?? (id == DropTarget.BuiltIn.shelf.rawValue ? .builtIn(.shelf) : nil)
    }

    /// The targets the overlay shows: only those that accept the current drag, without the shelf while it's masked.
    var targets: [DropTarget] {
        let available = configuration.targets.filter { !(DropShelfStore.shared.isMasked && $0 == .builtIn(.shelf)) }
        guard !payload.isEmpty else { return available }
        return available.filter { payload.accepts($0) }
    }

    var processing: DropSlot? {
        if case let .processing(slot) = machine.mode { slot } else { nil }
    }

    // MARK: Effects

    private func perform(_ effects: [DropZoneStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .showOverlay: showOverlay()
            case .hideOverlay:
                if let overlay { overlayMotion.hide(overlay, travel: overlayAtBottom ? -8 : 8, duration: 0.16) }
            case .highlight: break
            case let .bulge(proximity): showBulge(proximity)
            case .flattenBulge: bulge.flatten()
            case let .startGraceTimer(seconds, timer):
                graceTimer?.cancel()
                graceTimer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled, let self else { return }
                    perform(machine.handle(.graceEnded(timer)))
                }
            case let .run(slot):
                let payload = payload
                let bar = bar
                let dropX = NSEvent.mouseLocation.x
                // The target that took the drop, even if a configuration loads before it runs.
                let target: DropTarget? = if case let .target(id) = slot { target(id) } else { nil }
                Task { [weak self] in
                    let opensShelf = await self?.run(slot, target: target, payload: payload, bar: bar) ?? false
                    guard let self else { return }
                    droppedOnBar = bar
                    droppedAtX = dropX
                    perform(machine.handle(opensShelf ? .shelfDropFinished : .processingFinished))
                }
            case .showShelf: showShelf(drop: nil)
            case let .showDroppedShelf(fromOverlay): showShelf(drop: (droppedOnBar, droppedAtX, fromOverlay))
            case .hideShelf: hideShelf()
            case .showEdgeTab: if machine.edgeTabOut { syncEdgeTabs() }
            case .hideEdgeTab: if !machine.edgeTabOut { hideEdgeTabs() }
            }
        }
    }

    /// Runs the dropped target; returns whether new items went onto the shelf so it should open right away.
    private func run(_ slot: DropSlot, target: DropTarget?, payload: DropPayload, bar: NSWindow?) async -> Bool {
        do {
            switch slot {
            case let .dockedApp(id):
                try await DockedApps.shared.openURLs(payload.files + payload.links, inDockedApp: id)
                let name = DockedApps.shared.listDockedApps().first { $0.id == id }?.name ?? "Docked App"
                FeedbackToast.shared.show("Opened in \(name)", symbol: "dock.rectangle", tone: .positive, bar: bar)
                return false
            case let .target(id):
                guard let target else { return false }
                switch target {
                case .builtIn(.shelf):
                    try await DropShelfStore.shared.add(payload)
                    perform(machine.handle(.shelfWidgetChanged(suppressesEdgeTabs())))
                    return true
                case .builtIn(.copy):
                    DropPipes.copy(payload)
                    let label = !payload.files.isEmpty ? "Copied path" : payload.imageData != nil ? "Copied image" : "Copied text"
                    FeedbackToast.shared.show(label, symbol: "doc.on.clipboard.fill", tone: .positive, bar: bar)
                    return false
                case .builtIn(.image):
                    let (outputs, failures) = try await DropPipes.convertImages(payload, settings: configuration.image,
                                                                                 folder: DropShelfStore.shared.folder)
                    if outputs.isEmpty, let failure = failures.first { throw failure }
                    let folder = DropShelfStore.shared.folder.standardizedFileURL
                    let owned = Set(outputs.filter { $0.deletingLastPathComponent().standardizedFileURL == folder }.map(\.standardizedFileURL))
                    DropShelfStore.shared.add(outputs.map { ShelfItem(.file($0)) }, owned: owned)
                    let format = configuration.image.format.displayName
                    let saved = "Saved \(outputs.count == 1 ? format : "\(outputs.count) \(format)s")"
                    if let failure = failures.first {
                        NSSound.beep()
                        FeedbackToast.shared.show("\(saved), \(failures.count) failed", detail: errorMessage(failure),
                                                  symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
                    }
                    perform(machine.handle(.shelfWidgetChanged(suppressesEdgeTabs())))
                    return !outputs.isEmpty
                case .builtIn(.share):
                    await share(payload, from: id)
                    return false
                case .builtIn(.airDrop):
                    if DropPipes.airDrop(payload) {
                        FeedbackToast.shared.show("Opened AirDrop", symbol: "dot.radiowaves.up.forward", tone: .positive, bar: bar)
                    } else {
                        NSSound.beep()
                        FeedbackToast.shared.show("AirDrop unavailable", symbol: "exclamationmark.triangle.fill", tone: .warning, bar: bar)
                    }
                    return false
                case .builtIn(.removeBackground):
                    let folder = DropShelfStore.shared.folder
                    let files = payload.imageFiles
                    let imageData = payload.imageData
                    let count = max(files.count, imageData != nil ? 1 : 0)
                    // Hand off to the shelf runner so the overlay morphs straight into the shelf with progress and Cancel.
                    DropShelfActionRunner.shared.runBatch(status: count == 1 ? "Removing background…" : "Removing \(count) backgrounds…", files: files) { files in
                        if files.isEmpty, let data = imageData {
                            return try await DropShelfActions.removeBackground(data: data, into: folder)
                        }
                        return try await DropShelfActionRunner.collectPerFile(
                            files,
                            toastTitle: { $0 == 1 ? "Removed background" : "Removed \($0) backgrounds" },
                            toastSymbol: "wand.and.stars"
                        ) { file in
                            try await DropShelfActions.removeBackground(file: file, into: folder)
                        }
                    }
                    perform(machine.handle(.shelfWidgetChanged(suppressesEdgeTabs())))
                    return true
                case .builtIn(.reducePDF):
                    let folder = DropShelfStore.shared.folder
                    let quality = configuration.shelf.pdfQuality
                    let files = payload.pdfFiles
                    DropShelfActionRunner.shared.runBatch(status: files.count == 1 ? "Reducing PDF size…" : "Reducing \(files.count) PDFs…", files: files) { files in
                        try await DropShelfActionRunner.collectPerFile(
                            files,
                            toastTitle: { $0 == 1 ? "Reduced PDF size" : "Reduced \($0) PDFs" },
                            keptTitle: { "\($0) PDF\($0 == 1 ? "" : "s") already compact" },
                            toastSymbol: "arrow.down.right.and.arrow.up.left"
                        ) { file in
                            try await DropShelfActions.reducePDFSize(file: file, quality: quality, into: folder)
                        }
                    }
                    perform(machine.handle(.shelfWidgetChanged(suppressesEdgeTabs())))
                    return true
                case .builtIn(.extractText):
                    let files = payload.ocrFiles
                    let imageData = payload.imageData
                    DropShelfActionRunner.shared.runBatch(status: "Extracting text…", files: files, copyTextResult: true) { files in
                        if files.isEmpty, let data = imageData {
                            return try await DropShelfActions.extractText(from: data)
                        }
                        let batch = try await DropShelfActionRunner.collectPerFile(
                            files,
                            toastTitle: { _ in "Extracted text" },
                            toastSymbol: "text.viewfinder"
                        ) { file in
                            try await DropShelfActions.extractText(from: file)
                        }
                        let texts = batch.items.compactMap(\.textValue)
                        if batch.items.count > 1, !texts.isEmpty {
                            let merged = ShelfItem(.text(texts.joined(separator: "\n\n")),
                                                   badge: "OCR", detail: "\(batch.items.count) files · copied")
                            return ShelfActionOutput(items: [merged], toastTitle: "Extracted text",
                                                     toastDetail: batch.toastDetail ?? "Copied to clipboard",
                                                     toastSymbol: "text.viewfinder")
                        }
                        return ShelfActionOutput(items: batch.items, toastTitle: "Extracted text",
                                                 toastDetail: batch.toastDetail ?? "Copied to clipboard",
                                                 toastSymbol: "text.viewfinder")
                    }
                    perform(machine.handle(.shelfWidgetChanged(suppressesEdgeTabs())))
                    return true
                case .builtIn(.compressVideo):
                    let folder = DropShelfStore.shared.folder
                    let preset = configuration.shelf.videoPreset
                    let files = payload.videoFiles
                    DropShelfActionRunner.shared.runBatch(status: files.count == 1 ? "Compressing video…" : "Compressing \(files.count) videos…", files: files) { files in
                        try await DropShelfActionRunner.collectPerFile(
                            files,
                            toastTitle: { $0 == 1 ? "Compressed video" : "Compressed \($0) videos" },
                            keptTitle: { "\($0) video\($0 == 1 ? "" : "s") already compact" },
                            toastSymbol: "film"
                        ) { file in
                            try await DropShelfActions.compressVideo(file: file, preset: preset, into: folder)
                        }
                    }
                    perform(machine.handle(.shelfWidgetChanged(suppressesEdgeTabs())))
                    return true
                case .builtIn(.zip):
                    let folder = DropShelfStore.shared.folder
                    let files = payload.files
                    DropShelfActionRunner.shared.runBatch(status: files.count == 1 ? "Zipping \(files[0].lastPathComponent)…" : "Zipping \(files.count) items…", files: files) { files in
                        try await DropShelfActions.zipFiles(files.resolved(), into: folder)
                    }
                    perform(machine.handle(.shelfWidgetChanged(suppressesEdgeTabs())))
                    return true
                case let .script(script):
                    try await DropPipes.run(script, payload: payload)
                    FeedbackToast.shared.show("Ran \(script.title)", symbol: script.symbol ?? "terminal.fill", tone: .positive, bar: bar)
                    return false
                }
            }
        } catch {
            NSSound.beep()
            let message = errorMessage(error)
            FileHandle.standardError.write(Data("Drop zone: \(message)\n".utf8))
            FeedbackToast.shared.show("Drop failed", detail: message, symbol: "exclamationmark.triangle.fill", tone: .warning, duration: 2.8, bar: bar)
            return false
        }
    }

    /// Opens the share menu over the slot and waits for a choice, so the overlay stays under it.
    private func share(_ payload: DropPayload, from id: String) async {
        guard let overlay, let view = overlay.contentView, let index = targets.firstIndex(where: { $0.id == id }) else { return }
        let picker = NSSharingServicePicker(items: DropPipes.shareItems(payload))
        let delegate = SharePickerDelegate()
        picker.delegate = delegate
        await withCheckedContinuation { continuation in
            delegate.chosen = { continuation.resume() }
            picker.show(relativeTo: DropZoneLayout.frame(ofSlot: index), of: view, preferredEdge: .minY)
        }
        _ = delegate
    }

    private func showOverlay() {
        guard NSApp != nil, !NSScreen.screens.isEmpty else { return }
        guard !targets.isEmpty else {
            if let overlay, overlay.isVisible {
                overlayMotion.hide(overlay, travel: overlayAtBottom ? -8 : 8, duration: 0.16)
            }
            return
        }
        let overlay = overlay ?? DropZoneOverlayPanel()
        self.overlay = overlay
        let mouse = NSEvent.mouseLocation
        guard let screen = bar?.screen ?? NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return }
        let size = DropZoneLayout.size(slots: targets.count)
        let barFrame = bar?.frame ?? CGRect(x: screen.frame.minX, y: screen.visibleFrame.maxY, width: screen.frame.width, height: 0)
        let atBottom = barFrame.midY < screen.frame.midY
        overlayAtBottom = atBottom
        let x = min(max(mouse.x - size.width / 2, screen.frame.minX + 8), screen.frame.maxX - size.width - 8)
        let y = atBottom ? barFrame.maxY + 6 : barFrame.minY - 6 - size.height
        overlay.level = (bar?.level).map { NSWindow.Level($0.rawValue + 1) } ?? .statusBar
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        lastDropX = frame.midX
        overlayMotion.show(overlay, frame: frame, travel: atBottom ? -10 : 10, duration: 0.2)
    }

    /// Opens the shelf under its widget, or, for a finished `drop`, where the drop landed: out of the overlay, or under
    /// the Shelf pill or pointer on the bar dropped on.
    private func showShelf(drop: (bar: NSWindow?, x: CGFloat?, fromOverlay: Bool)?) {
        guard NSApp != nil, !NSScreen.screens.isEmpty else { return }
        let morphFromOverlay = drop?.fromOverlay == true
        if morphFromOverlay, let overlay {
            lastDropX = overlay.frame.midX
            overlayMotion.hide(overlay, travel: 0, duration: 0.14)
        }
        if drop != nil {
            opensAtEdgeTab = false
            edgeTabOrigin = nil
            requestedShelfAnchor = nil
        }
        let shelf = shelf ?? DropShelfPanel()
        self.shelf = shelf
        let size = currentShelfSize()
        let mouse = NSEvent.mouseLocation
        let pointerScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
        let pointerEdgeTab = pointerScreen.flatMap(Self.displayID(of:)).flatMap { edgeTabs[$0] }
        let pointerHasVisibleBar = pointerScreen.map { visibleBarWindow(on: $0) != nil } ?? false
        let dropBar = drop.map { $0.bar?.isVisible == true ? $0.bar : nil } ?? (bar?.isVisible == true ? bar : nil)
        let requestedAnchor = requestedShelfAnchor?.window?.isVisible == true ? requestedShelfAnchor : nil
        let widgetAnchor: NSView? = switch drop {
        case nil:
            if opensAtEdgeTab {
                nil
            } else {
                requestedAnchor
                    ?? shelfAnchor(on: pointerScreen)
                    ?? (pointerHasVisibleBar ? nil : anyVisibleShelfAnchor())
            }
        case let drop?:
            drop.fromOverlay ? nil : shelfAnchor(in: dropBar)
        }
        let anchorWindow = widgetAnchor?.window
        let screen = anchorWindow?.screen
            ?? (drop == nil && opensAtEdgeTab ? edgeTabOrigin.flatMap { self.screen(for: $0.displayID) } : nil)
            ?? (drop != nil ? dropBar?.screen : nil)
            ?? pointerScreen
            ?? dropBar?.screen
            ?? NSScreen.main
        guard let screen else { return }
        let fallbackBar = visibleBarWindow(on: screen)
        let barWindow = anchorWindow ?? (dropBar?.screen === screen ? dropBar : nil) ?? fallbackBar
        let anchor = anchorWindow.flatMap { window in
            widgetAnchor.map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
        }
        let barFrame = barWindow?.frame
        let atBottom = (barFrame?.midY ?? anchor?.midY).map { $0 < screen.frame.midY } ?? false
        shelfAtBottom = atBottom
        let rawEdgeTabX: CGFloat? = if drop == nil {
            opensAtEdgeTab ? edgeTabOrigin?.x : (pointerEdgeTab?.panel.isVisible == true ? pointerEdgeTab?.panel.frame.midX : nil)
        } else {
            nil
        }
        let edgeTabX = DropShelfEdgeTabLayout.horizontalCoordinate(rawEdgeTabX, on: screen.frame)
        let dropX = DropShelfEdgeTabLayout.horizontalCoordinate(
            (drop == nil || morphFromOverlay) ? lastDropX : drop?.x,
            on: screen.frame
        )
        let mouseX = DropShelfEdgeTabLayout.horizontalCoordinate(mouse.x, on: screen.frame)
        let midX = anchor?.midX ?? edgeTabX ?? dropX ?? mouseX ?? screen.frame.midX
        let x = min(max(midX - size.width / 2, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
        let rawY: CGFloat = if atBottom {
            (anchor?.maxY ?? barFrame?.maxY ?? screen.visibleFrame.minY) + 6
        } else {
            (anchor?.minY ?? barFrame?.minY ?? screen.visibleFrame.maxY) - 6 - size.height
        }
        let y = min(max(rawY, screen.visibleFrame.minY + 8), screen.visibleFrame.maxY - size.height - 8)
        shelf.level = (barWindow?.level).map { NSWindow.Level($0.rawValue + 1) } ?? .statusBar
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        let travel: CGFloat = morphFromOverlay ? (atBottom ? -6 : 6) : (atBottom ? -10 : 10)
        // Keep the display's Shelf pill associated after an overlay drop so it highlights and closes on the first click.
        let associatedAnchor = widgetAnchor ?? shelfAnchor(in: barWindow) ?? shelfAnchor(on: screen)
        let nextAnchorID = associatedAnchor.map(ObjectIdentifier.init)
        if openShelfAnchorID != nextAnchorID { openShelfAnchorID = nextAnchorID }
        openShelfAnchor = associatedAnchor
        let tucksToEdgeTab = screenShowsEdgeTab(screen)
        if shelfOpenTucksToEdgeTab != tucksToEdgeTab { shelfOpenTucksToEdgeTab = tucksToEdgeTab }
        // A push that closed the shelf left it shrunk.
        shelf.contentView!.layer!.sublayerTransform = CATransform3DIdentity
        shelfMotion.show(shelf, frame: frame, travel: travel, duration: morphFromOverlay ? 0.22 : 0.2)
        // A click anywhere else closes the shelf, as a popup closes.
        outsideClicks.forEach(NSEvent.removeMonitor)
        outsideClicks = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
                let type = event.type
                MainActor.assumeIsolated {
                    guard let self, !self.isShowingShelfSharePicker else { return }
                    self.clickedOutside(type, at: NSEvent.mouseLocation)
                }
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let zone = self, !zone.isShowingShelfSharePicker else { return }
                    let inQuickLook = DropShelfQuickLookPanel.shared.window.map { $0 === event.window } ?? false
                    let inPopupMenu = (event.window?.level.rawValue ?? 0) >= NSWindow.Level.popUpMenu.rawValue
                    if event.window === zone.shelf
                        || zone.edgeTabs.values.contains(where: { $0.panel === event.window })
                        || inQuickLook || inPopupMenu {
                        return
                    }
                    // The bar hands a click beside a widget to it after this sees the click.
                    let location = (event.window as? BarPanel)?.tilePoint(for: event.locationInWindow) ?? event.locationInWindow
                    let inShelfAnchor = event.type == .leftMouseDown && zone.registeredShelfAnchors().contains { anchor in
                        anchor.window === event.window && anchor.bounds.contains(anchor.convert(location, from: nil))
                    }
                    if !inShelfAnchor { zone.closeShelf() }
                }
                return event
            },
        ].compactMap { $0 }
    }

    /// Bar window best suited for anchoring shelf action feedback toasts.
    var shelfToastBar: NSWindow? {
        if let screen = shelf?.screen, let panel = store?.barPanel(BarDisplay(screen: screen).id), panel.isVisible {
            return panel
        }
        return bar?.isVisible == true ? bar : nil
    }

    func setShelfAcceptsKeyboard(_ accepts: Bool) {
        shelf?.acceptsKeyboard = accepts
        guard let shelf, shelf.isVisible else { return }
        if accepts {
            shelf.makeKey()
        } else if shelf.isKeyWindow {
            // Re-order without key eligibility so keyboard focus returns immediately to the frontmost app.
            shelf.makeFirstResponder(nil)
            shelf.orderOut(nil)
            shelf.orderFront(nil)
        }
    }

    func toggleQuickLook(for url: URL) {
        guard let shelf, shelf.isVisible else { return }
        DropShelfQuickLookPanel.shared.toggle(url: url, beside: shelf.frame, level: shelf.level)
    }

    func openQuickLook(for url: URL) {
        guard let shelf, shelf.isVisible else { return }
        DropShelfQuickLookPanel.shared.show(url: url, beside: shelf.frame, level: shelf.level)
    }

    func closeQuickLook() {
        DropShelfQuickLookPanel.shared.hide()
    }

    func shareShelfItems(_ items: [ShelfItem]) {
        guard let shelf, let view = shelf.contentView else { return }
        let payload = DropShelfView.payload(for: items)
        let shareItems = DropPipes.shareItems(payload)
        guard !shareItems.isEmpty else { return }
        isShowingShelfSharePicker = true
        let picker = NSSharingServicePicker(items: shareItems)
        let delegate = SharePickerDelegate()
        picker.delegate = delegate
        let anchor = NSRect(x: view.bounds.midX - 20, y: 24, width: 40, height: 24)
        Task { @MainActor [weak self] in
            await withCheckedContinuation { continuation in
                delegate.chosen = { continuation.resume() }
                picker.show(relativeTo: anchor, of: view, preferredEdge: .minY)
            }
            _ = delegate
            self?.isShowingShelfSharePicker = false
        }
    }

    func refreshShelfPanelSize() {
        resizeShelfIfNeeded()
    }

    private func currentShelfSize() -> CGSize {
        let store = DropShelfStore.shared
        let runner = DropShelfActionRunner.shared
        let hasFooter = store.items.count >= 2 || !runner.selectedIDs.isEmpty || runner.batchStatus != nil
        return DropShelfPanel.size(itemCount: store.items.count,
                                   hasFooter: hasFooter,
                                   hasUndo: store.undoState != nil,
                                   hasPrompt: runner.prompt != nil)
    }

    private func resizeShelfIfNeeded() {
        guard let shelf, shelf.isVisible else { return }
        let targetSize = currentShelfSize()
        guard abs(shelf.frame.height - targetSize.height) > 0.5 || abs(shelf.frame.width - targetSize.width) > 0.5 else { return }
        var frame = shelf.frame
        // Keep the edge closest to the bar anchored while items are added or removed.
        if !shelfAtBottom {
            frame.origin.y = frame.maxY - targetSize.height
        }
        frame.size = targetSize
        if let screen = shelf.screen {
            frame.origin.y = min(max(frame.origin.y, screen.visibleFrame.minY + 8), screen.visibleFrame.maxY - targetSize.height - 8)
        }
        shelfMotion.move(shelf, to: frame.integral, duration: 0.18)
    }

    private func pruneDisconnectedEdgeTabs(keeping connectedIDs: Set<CGDirectDisplayID>) {
        for (id, tab) in edgeTabs where !connectedIDs.contains(id) {
            tab.state.targeted = false
            tab.isShown = false
            tab.panel.close()
            edgeTabs.removeValue(forKey: id)
        }
    }

    private func edgeTabCollectionBehavior(for barWindow: NSWindow?) -> NSWindow.CollectionBehavior {
        [.canJoinAllSpaces, .transient, .ignoresCycle,
         barWindow?.collectionBehavior.contains(.fullScreenAuxiliary) == true ? .fullScreenAuxiliary : .fullScreenNone]
    }

    private func syncEdgeTabs(entries: [(info: DropShelfScreen, screen: NSScreen, bar: NSWindow?)]? = nil) {
        guard NSApp != nil, !NSScreen.screens.isEmpty else { return }
        let entries = entries ?? currentShelfScreens()
        let connectedIDs = Set(entries.map(\.info.id))
        let wantedIDs = Set(DropShelfEdgeTabLayout.displays(in: entries.map(\.info)))
        pruneDisconnectedEdgeTabs(keeping: connectedIDs)
        for (id, tab) in edgeTabs where !wantedIDs.contains(id) {
            if tab.state.targeted { tab.state.targeted = false }
            if tab.isShown || tab.panel.isVisible {
                tab.isShown = false
                tab.motion.hide(tab.panel, travel: tab.atBottom ? -6 : 6, duration: 0.15)
            }
        }
        for entry in entries where wantedIDs.contains(entry.info.id) {
            let screen = entry.screen
            let barWindow = entry.bar
            let display = BarDisplay(screen: screen)
            let barSettings = store?.configuration?.bar(on: ScreenKind(display))
            let notch = barSettings?.belowMenuBar == true ? nil : (barSettings?.notch(on: display) ?? display.notch)
            let barIsFloating = barSettings.map { settings in
                settings.verticalMargin > 0 || settings.offset > 0 || settings.belowMenuBar
                    || !(settings.glass.enabled && settings.glass.bar) && !settings.background.hasVisibleFill
            } ?? false
            let style = DropShelfEdgeTabLayout.style(screenFrame: screen.frame, barFrame: barWindow?.frame,
                                                     notch: notch, barIsFloating: barIsFloating)
            let behavior = edgeTabCollectionBehavior(for: barWindow)
            let tab: EdgeTab
            if let existing = edgeTabs[entry.info.id] {
                if existing.panel.collectionBehavior != behavior {
                    existing.panel.close()
                    existing.isShown = false
                    existing.panel = DropShelfEdgeTabPanel(displayID: entry.info.id, state: existing.state, collectionBehavior: behavior)
                }
                tab = existing
            } else {
                let state = DropShelfEdgeTabState(style: style)
                let panel = DropShelfEdgeTabPanel(displayID: entry.info.id, state: state, collectionBehavior: behavior)
                tab = EdgeTab(displayID: entry.info.id, state: state, panel: panel)
                edgeTabs[entry.info.id] = tab
            }
            // Set the style before measuring so the label width matches what will be drawn.
            if tab.state.style != style { tab.state.style = style }
            let host = tab.panel.contentView?.subviews.first
            host?.layoutSubtreeIfNeeded()
            let measured = CGSize(width: host?.fittingSize.width ?? 96, height: DropShelfEdgeTabLayout.height)
            let placement = DropShelfEdgeTabLayout.place(
                size: measured, screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                barFrame: barWindow?.frame, notch: notch, notchHeight: display.notchHeight,
                barIsFloating: barIsFloating
            )
            if tab.state.topInset != placement.topInset { tab.state.topInset = placement.topInset }
            tab.atBottom = placement.atBottom
            tab.panel.hasShadow = placement.style != .underNotch
            tab.panel.level = (barWindow?.level).map { NSWindow.Level($0.rawValue + 1) } ?? .statusBar
            if tab.panel.isVisible {
                if !tab.isShown || tab.panel.frame != placement.frame {
                    tab.isShown = true
                    tab.motion.move(tab.panel, to: placement.frame, duration: 0.18)
                }
            } else {
                tab.isShown = true
                tab.motion.show(tab.panel, frame: placement.frame, travel: placement.atBottom ? -8 : 8, duration: 0.2)
            }
        }
    }

    private func hideEdgeTabs() {
        for tab in edgeTabs.values {
            if tab.state.targeted { tab.state.targeted = false }
            if tab.isShown || tab.panel.isVisible {
                tab.isShown = false
                tab.motion.hide(tab.panel, travel: tab.atBottom ? -6 : 6, duration: 0.15)
            }
        }
    }

    private func clickedOutside(_ type: NSEvent.EventType, at location: CGPoint) {
        switch type {
        case .leftMouseDown: perform(machine.handle(.pressedOutside(location)))
        case .leftMouseUp: perform(machine.handle(.releasedOutside(location)))
        default: closeShelf()
        }
    }

    private func hideShelf() {
        DropShelfQuickLookPanel.shared.hide()
        DropShelfActionRunner.shared.prompt = nil
        DropShelfActionRunner.shared.shownItem = nil
        shelf?.acceptsKeyboard = false
        outsideClicks.forEach(NSEvent.removeMonitor)
        outsideClicks = []
        if openShelfAnchorID != nil { openShelfAnchorID = nil }
        openShelfAnchor = nil
        requestedShelfAnchor = nil
        opensAtEdgeTab = false
        edgeTabOrigin = nil
        if shelfOpenTucksToEdgeTab != nil { shelfOpenTucksToEdgeTab = nil }
        shelfPush.drop()
        if let shelf { shelfMotion.hide(shelf, travel: shelfAtBottom ? -8 : 8, duration: 0.15) }
    }
}

private final class SharePickerDelegate: NSObject, NSSharingServicePickerDelegate {
    var chosen: (() -> Void)?

    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        chosen?()
        chosen = nil
    }
}

/// The overlay of drop targets under the bar. It takes drags but never the keyboard.
final class DropZoneOverlayPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(origin: .zero, size: DropZoneLayout.size(slots: 1)), styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        contentView = DropZoneOverlayView()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Allow the panel to reach the top edge of the screen so it fuses seamlessly with the notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Finds the slot under a drag by the overlay's layout and passes the drag to the drop zone.
final class DropZoneOverlayView: NSView {
    init() {
        super.init(frame: .zero)
        registerForDraggedTypes(DropZone.pasteboardTypes)
        let host = NSHostingView(rootView: DropZoneOverlayContent())
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        subviews.first?.frame = bounds
    }

    private func slot(_ info: any NSDraggingInfo) -> DropSlot? {
        let targets = DropZone.shared.targets
        return DropZoneLayout.slot(at: convert(info.draggingLocation, from: nil), slots: targets.count).map { .target(targets[$0].id) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard DropZone.takes(sender) else { return [] }
        return DropZone.shared.overlayDragUpdated(sender, slot: slot(sender))
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { DropZone.shared.dragExited() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { DropZone.shared.dragEnded() }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { DropZone.shared.drop(sender, slot: slot(sender)) }
}

struct DropZoneOverlayContent: View {
    private var zone: DropZone { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: DropZoneLayout.gap) {
            ForEach(zone.targets, id: \.id) { target in
                let slot = DropSlot.target(target.id)
                let active = zone.machine.slot == slot
                let busy = zone.processing == slot
                let look = Self.look(of: target, payload: zone.payload, image: zone.configuration.image)
                VStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small).frame(height: 24)
                    } else {
                        Image(systemName: look.symbol)
                            .font(.system(size: 21, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.accentColor : .primary)
                            .offset(y: active && !reduceMotion ? -2 : 0)
                            .frame(height: 24)
                    }
                    Text(look.title)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : .secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .frame(width: DropZoneLayout.slotSize.width, height: DropZoneLayout.slotSize.height)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(active ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .pixelBorder(active ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.06))
                )
                .scaleEffect(active && !reduceMotion ? 1.05 : 1)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: active)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: busy)
            }
        }
        .padding(DropZoneLayout.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).pixelBorder(Color.primary.opacity(0.14)))
    }

    static func look(of target: DropTarget, payload: DropPayload, image: DropImageSettings) -> (symbol: String, title: String) {
        switch target {
        case .builtIn(.shelf): ("tray.and.arrow.down", "Shelf")
        case .builtIn(.copy): ("doc.on.clipboard", payload.files.isEmpty ? "Copy Text" : "Copy Path")
        case .builtIn(.image): ("photo.badge.arrow.down", "Save \(image.format.displayName)")
        case .builtIn(.share): ("square.and.arrow.up", "Share…")
        case .builtIn(.airDrop): ("dot.radiowaves.up.forward", "AirDrop")
        case .builtIn(.removeBackground): ("wand.and.stars", "Remove BG")
        case .builtIn(.reducePDF): ("arrow.down.right.and.arrow.up.left", "Reduce PDF")
        case .builtIn(.extractText): ("text.viewfinder", "Read Text")
        case .builtIn(.compressVideo): ("film", "Compress")
        case .builtIn(.zip): ("doc.zipper", "Zip")
        case let .script(script): (script.symbol ?? "terminal", script.title)
        }
    }
}

/// The Shelf widget's pill: a tray with how many items wait on the shelf, tucked away while masked.
struct DropShelfPillView: View {
    let appearance: WidgetAppearance
    let padding: EdgeInsets
    private var shelf: DropShelfStore { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !shelf.isMasked {
            HStack(spacing: 4) {
                Image(systemName: shelf.items.isEmpty ? "tray" : "tray.full")
                    .font(.system(size: appearance.iconSize))
                    .contentTransition(.symbolEffect(.replace))
                if !shelf.items.isEmpty {
                    Text("\(shelf.items.count)")
                        .font(appearance.font)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .foregroundStyle(appearance.foreground)
            .padding(padding)
            .animation(reduceMotion ? nil : .easeInOutCubic(duration: 0.22), value: shelf.items.count)
            .accessibilityLabel(shelf.items.isEmpty ? "Shelf" : "Shelf, \(shelf.items.count) items")
        }
    }
}

/// Per-display presentation state for one tucked bar-edge Shelf tab.
@MainActor @Observable
final class DropShelfEdgeTabState {
    var style: DropShelfEdgeTabPlacement.Style
    var topInset: CGFloat
    var targeted = false

    init(style: DropShelfEdgeTabPlacement.Style = .topAttached, topInset: CGFloat = 0) {
        self.style = style
        self.topInset = topInset
    }
}

/// Compact resting tab attached to a display's bar edge or notch when the shelf holds items without a Shelf widget there.
final class DropShelfEdgeTabPanel: NSPanel {
    init(displayID: CGDirectDisplayID, state: DropShelfEdgeTabState,
         collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 96, height: DropShelfEdgeTabLayout.height),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        self.collectionBehavior = collectionBehavior
        contentView = DropShelfEdgeTabView(displayID: displayID, state: state)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Allow the panel to reach the top edge of the screen so it fuses seamlessly with the notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class DropShelfEdgeTabView: NSView {
    private let displayID: CGDirectDisplayID

    init(displayID: CGDirectDisplayID, state: DropShelfEdgeTabState) {
        self.displayID = displayID
        super.init(frame: .zero)
        registerForDraggedTypes(DropZone.pasteboardTypes)
        let host = NSHostingView(rootView: DropShelfEdgeTabContent(state: state) {
            DropZone.shared.openShelfFromEdgeTab(on: displayID)
        })
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        subviews.first?.frame = bounds
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { DropZone.shared.edgeTabDragUpdated(sender, on: displayID) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { DropZone.shared.edgeTabDragExited(on: displayID) }
    override func draggingEnded(_ sender: any NSDraggingInfo) { DropZone.shared.edgeTabDragExited(on: displayID) }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { DropZone.shared.dropOnEdgeTab(sender, on: displayID) }
}

struct DropShelfEdgeTabContent: View {
    let state: DropShelfEdgeTabState
    var onOpen: () -> Void = {}
    private var shelf: DropShelfStore { .shared }
    private var zone: DropZone { .shared }
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = hovered || state.targeted
        let underNotch = state.style == .underNotch
        Button {
            onOpen()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: state.targeted ? "tray.and.arrow.down.fill" : "tray.full")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(state.targeted ? Color.accentColor : (underNotch ? Color.white.opacity(0.92) : Color.primary))
                    .contentTransition(.symbolEffect(.replace))
                Text("Shelf")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(underNotch ? Color.white.opacity(0.92) : Color.primary)
                Text("\(shelf.items.count)")
                    .font(.system(size: 10.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4.5)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Capsule().fill(Color.accentColor))
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 11)
            .frame(minWidth: DropShelfEdgeTabLayout.minWidth,
                   maxWidth: underNotch ? .infinity : DropShelfEdgeTabLayout.maxWidth,
                   minHeight: DropShelfEdgeTabLayout.height,
                   maxHeight: DropShelfEdgeTabLayout.height)
            .padding(.top, state.topInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background { background(underNotch: underNotch, active: active) }
            .overlay { border(underNotch: underNotch, active: active) }
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: active)
        }
        .buttonStyle(.plain)
        .help("Shelf (\(shelf.items.count) \(shelf.items.count == 1 ? "item" : "items"))")
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Open Shelf") { onOpen() }
            Button("Clear Shelf") { zone.clearShelf() }
        }
        .accessibilityLabel("Shelf, \(shelf.items.count) items")
    }

    @ViewBuilder
    private func background(underNotch: Bool, active: Bool) -> some View {
        switch state.style {
        case .underNotch:
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 11, bottomTrailingRadius: 11, topTrailingRadius: 0, style: .continuous)
                .fill(Color.black)
                .overlay(alignment: .bottom) {
                    if active {
                        UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 11, bottomTrailingRadius: 11, topTrailingRadius: 0, style: .continuous)
                            .fill(state.targeted ? Color.accentColor.opacity(0.2) : Color.white.opacity(0.08))
                            .frame(height: DropShelfEdgeTabLayout.height)
                    }
                }
        case .topAttached:
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 11, bottomTrailingRadius: 11, topTrailingRadius: 0, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 11, bottomTrailingRadius: 11, topTrailingRadius: 0, style: .continuous)
                        .fill(state.targeted ? Color.accentColor.opacity(0.16) : (active ? Color.primary.opacity(0.06) : .clear))
                )
        case .bottomAttached:
            UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 11, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 11, style: .continuous)
                        .fill(state.targeted ? Color.accentColor.opacity(0.16) : (active ? Color.primary.opacity(0.06) : .clear))
                )
        case .floating:
            Capsule()
                .fill(.regularMaterial)
                .overlay(Capsule().fill(state.targeted ? Color.accentColor.opacity(0.16) : (active ? Color.primary.opacity(0.06) : .clear)))
        }
    }

    @ViewBuilder
    private func border(underNotch: Bool, active: Bool) -> some View {
        let color = state.targeted ? Color.accentColor.opacity(0.8) : (active ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.16))
        switch state.style {
        case .underNotch:
            EmptyView()
        case .topAttached:
            UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 11, bottomTrailingRadius: 11, topTrailingRadius: 0, style: .continuous)
                .pixelBorder(color)
        case .bottomAttached:
            UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 11, style: .continuous)
                .pixelBorder(color)
        case .floating:
            Capsule().pixelBorder(color)
        }
    }
}

private extension BackgroundFill {
    var hasVisibleFill: Bool {
        switch self {
        case let .color(color): (color.light & 0xff) > 0 || (color.dark & 0xff) > 0
        case .gradient: true
        }
    }
}
