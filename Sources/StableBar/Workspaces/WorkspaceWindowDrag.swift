import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class WorkspaceWindowDragSession {
    struct Payload: Equatable {
        let token = UUID()
        let source: WorkspaceSource
        let workspace: String
        let windows: [WorkspaceWindow]
        /// Taken from a workspace's window preview rather than the bar.
        let fromPreview: Bool
    }

    static let typeIdentifier = "com.stablebar.workspace-window-move"
    private(set) var active: Payload?
    var target: String?
    /// The windows whose icon or preview tile is in the lift window, the workspace it left a gap in, and the gap's
    /// width. A tile leaves the bar's icons in place.
    private(set) var lifted: (workspace: String, app: WorkspaceApp, windows: Set<Int>, width: CGFloat, fromPreview: Bool)?
    /// How near the pointer is to each cell that takes the dragged windows, from 0 to 1.
    private(set) var nearness: [String: Double] = [:]
    /// The cell that opens a gap for the icon, and how far, from 0 to 1.
    private(set) var room: (workspace: String, amount: Double)?
    /// From a drop until the window manager has moved its windows, or the icon is back home.
    var isSettling: Bool { lifted != nil && active == nil }
    @ObservationIgnored private var motion = WorkspaceDragMotion()
    @ObservationIgnored private var lift: WorkspaceDragLift?
    @ObservationIgnored private weak var home: WorkspaceWindowDragSourceView?
    @ObservationIgnored private let cells = NSHashTable<WorkspaceWindowDropTargetView>.weakObjects()
    @ObservationIgnored private let slots = NSHashTable<WorkspaceDropSlotView>.weakObjects()
    /// Counts drops, so a move that finishes after the next drop began leaves that one alone.
    @ObservationIgnored private var drops = 0

    func begin(source: WorkspaceSource, windows: [WorkspaceWindow], fromPreview: Bool = false) -> Payload? {
        guard source.supportsWindowMoves, let workspace = windows.first?.app.workspace,
              windows.allSatisfy({ $0.app.workspace == workspace }) else { return nil }
        let payload = Payload(source: source, workspace: workspace, windows: windows, fromPreview: fromPreview)
        active = payload
        target = nil
        return payload
    }

    func end(_ payload: Payload) {
        guard active == payload else { return }
        active = nil
        target = nil
    }

    /// Whether a drop can land: an icon still held by its cell can't.
    var acceptsDrops: Bool { motion.acceptsDrops }

    func register(_ cell: WorkspaceWindowDropTargetView) { cells.add(cell) }

    func register(slot: WorkspaceDropSlotView) { slots.add(slot) }

    /// Lifts the icon of `source`, which the pointer took hold of at `grab`, both in screen coordinates. A `crisp` image
    /// stays sharp at any size. A tile from a preview minimizes into its app's `icon` over the bar.
    func pickUp(_ source: WorkspaceWindowDragSourceView, image: NSImage, crisp: Bool, icon: NSImage?, home: CGRect,
                grab: CGPoint, level: NSWindow.Level) {
        guard let payload = active else { return }
        self.home = source
        motion = WorkspaceDragMotion(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let lift = lift ?? WorkspaceDragLift()
        self.lift = lift
        // As big as its icon would be if lifted from the tile's own cell: the nearest of its workspace's cells, which the
        // preview opened under.
        let cell = cells.allObjects.filter { $0.workspace == payload.workspace }
            .compactMap { cell in cell.screenFrame.map { (cell, hypot($0.midX - grab.x, $0.midY - grab.y)) } }
            .min { $0.1 < $1.1 }?.0
        if let icon, let size = cell?.iconSize {
            let scale = WorkspaceDragMotion.liftScale(for: size)
            lift.icon = (icon, CGSize(width: size.width * scale, height: size.height * scale), grab)
        } else {
            lift.icon = nil
        }
        lift.fillsSlot = crisp || lift.icon != nil
        perform(motion.handle(.began(home: home, pointer: grab, crisp: crisp, minimizes: lift.icon != nil)), image: image,
                level: level)
        // The bar hides its own icon a turn later, once the lift window has drawn the icon over it.
        let windows = Set(payload.windows.map(\.id))
        guard let app = payload.windows.first?.app else { return }
        let width = source.bounds.width
        DispatchQueue.main.async { [weak self] in
            guard let self, self.motion.hidesHome, self.active == payload else { return }
            self.lifted = (payload.workspace, app, windows, width, payload.fromPreview)
        }
    }

    func moved(to pointer: CGPoint) {
        let payload = active
        let cells = cells.allObjects.compactMap { cell -> WorkspaceDragMotion.Cell? in
            guard let frame = cell.screenFrame else { return nil }
            return WorkspaceDragMotion.Cell(workspace: cell.workspace, frame: frame, accepts: payload.map(cell.accepts) ?? false)
        }
        perform(motion.handle(.moved(pointer: pointer, cells: cells)))
    }

    /// The drop on `workspace`, whose cell draws its icons at `iconSize`, started `move`; `landed` tells, once it's done,
    /// whether the windows are there.
    func dropped(on workspace: String, cell: CGRect, iconSize: CGSize, move: Task<Void, Never>,
                 landed: @escaping @MainActor () -> Bool) {
        // Two widgets can show the same workspace; the slot is the one in the cell that took the drop. A cell that shows
        // no slot takes the icon in its middle.
        let slot = slots.allObjects.filter { $0.workspace == workspace }.compactMap(Self.screenFrame)
            .first { cell.intersects($0) }
            ?? CGRect(x: cell.midX - iconSize.width / 2, y: cell.midY - iconSize.height / 2, width: iconSize.width, height: iconSize.height)
        perform(motion.handle(.dropped(workspace: workspace, slot: slot)))
        guard case .landing = motion.phase else { return }
        drops += 1
        let drop = drops
        Task { [weak self] in
            await move.value
            guard let self, self.drops == drop, case .landing = self.motion.phase else { return }
            self.perform(self.motion.handle(.moveFinished(landed: landed(), home: self.homeFrame)))
        }
    }

    /// The dragging session ended; a drop has already been handled by then.
    func sessionEnded() {
        perform(motion.handle(.ended(home: homeFrame)))
    }

    private var homeFrame: CGRect? { home?.iconScreenFrame }

    static func screenFrame(of view: NSView) -> CGRect? {
        guard let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    private func perform(_ effects: [WorkspaceDragMotion.Effect], image: NSImage? = nil, level: NSWindow.Level = .statusBar) {
        for effect in effects {
            switch effect {
            case let .lift(home, scale):
                if let image { lift?.lift(image, home: home, scale: scale, level: level, spring: WorkspaceDragMotion.snap, reduceMotion: motion.reduceMotion) }
            case .tick:
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            case let .move(center, lag):
                lift?.move(to: center, lag: lag, spring: WorkspaceDragMotion.snap)
                lift?.minimize(motion.minimized, spring: WorkspaceDragMotion.minimize)
            case let .settle(frame):
                lift?.settle(in: frame, minimized: motion.minimized, spring: WorkspaceDragMotion.glide) { [weak self] in
                    guard let self else { return }
                    self.perform(self.motion.handle(.settled))
                }
            case .fadeOut:
                lift?.fadeOut()
            case .hide:
                lift?.hide()
            }
        }
        publish()
    }

    /// Copies what the bar draws from the motion, only when it changed, since the pointer moves it many times a second.
    private func publish() {
        if !motion.hidesHome, lifted != nil {
            if motion.reduceMotion { withAnimation(.easeOut(duration: 0.15)) { lifted = nil } } else { lifted = nil }
        }
        // Steps of 2 % are finer than the eye can tell apart and spare the bar most redraws.
        let nearness = motion.nearness.mapValues { ($0 * 50).rounded() / 50 }
        if nearness != self.nearness { self.nearness = nearness }
        let room = motion.room.map { (workspace: $0.workspace, amount: ($0.amount * 50).rounded() / 50) }
        if room?.workspace != self.room?.workspace || room?.amount != self.room?.amount { self.room = room }
    }
}

/// The space a cell gives a pixel icon at its leading end, and the room it leaves below for a magnified one.
struct WorkspacePixelIconSpace {
    let size: CGSize
    let below: CGFloat
}

/// Keep the button's keyboard and accessibility actions, while AppKit distinguishes
/// a click from a drag and reports cancellation, Escape and drops outside the bar.
struct WorkspaceWindowDragSource<Content: View>: NSViewRepresentable {
    let store: WorkspaceStore
    let windows: [WorkspaceWindow]
    /// Whether the cell draws the app's own icon, which a drag lifts sharp and large, rather than a text glyph or pixel art.
    var showsAppIcon = true
    /// Where the cell draws a pixel icon, which a drag lifts as it's drawn.
    var pixelIcon: WorkspacePixelIconSpace?
    /// A tile of a workspace's window preview, which a drag lifts whole.
    var inPreview = false
    /// The content's size, when the caller knows it, as for a preview's tile. The nested hosting view then doesn't
    /// measure it: it rounds to the screen's pixels where it sits, and in a centered row that's scaled or moving, the
    /// size it measures moves it and the move changes the size, until AppKit throws.
    var size: CGSize?
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> WorkspaceWindowDragSourceView {
        WorkspaceWindowDragSourceView(rootView: AnyView(content()), sizingOptions: size == nil ? .standardBounds : [])
    }

    func updateNSView(_ view: WorkspaceWindowDragSourceView, context: Context) {
        view.rootView = AnyView(content().environment(\.self, context.nestedEnvironment))
        view.store = store
        view.windows = windows
        view.showsAppIcon = showsAppIcon
        view.pixelIcon = pixelIcon
        view.inPreview = inPreview
        view.action = action
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WorkspaceWindowDragSourceView, context: Context) -> CGSize? {
        size ?? nsView.fittingSize
    }
}

class WorkspaceWindowDragSourceView: WidgetHostingView, NSDraggingSource {
    static let pasteboardType = NSPasteboard.PasteboardType(WorkspaceWindowDragSession.typeIdentifier)
    weak var store: WorkspaceStore?
    var windows: [WorkspaceWindow] = []
    var showsAppIcon = true
    var pixelIcon: WorkspacePixelIconSpace?
    var inPreview = false
    var action: () -> Void = {}
    private var mouseDownPoint: NSPoint?
    private var drag: (session: WorkspaceWindowDragSession, payload: WorkspaceWindowDragSession.Payload)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let event = NSApp?.currentEvent, ![NSEvent.EventType.leftMouseDown, .leftMouseUp, .leftMouseDragged].contains(event.type) {
            return hit
        }
        return self
    }

    override func mouseDown(with event: NSEvent) { mouseDownPoint = event.locationInWindow }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseUp(with event: NSEvent) {
        let clicked = mouseDownPoint != nil && bounds.contains(convert(event.locationInWindow, from: nil))
        mouseDownPoint = nil
        if clicked { action() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let store,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4 else { return }
        mouseDownPoint = nil
        guard let payload = store.windowDrag.begin(source: store.source, windows: windows, fromPreview: inPreview) else { return }
        drag = (store.windowDrag, payload)
        let item = NSPasteboardItem()
        item.setString(payload.token.uuidString, forType: Self.pasteboardType)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        // The lift window draws the icon, so AppKit's own image stays blank.
        draggingItem.setDraggingFrame(bounds, contents: NSImage(size: bounds.size))
        if let window, let home = iconScreenFrame {
            let appIcon = showsAppIcon ? windows.first.flatMap { WorkspaceAppIcons.loadIcon(for: $0.app.bundleID) } : nil
            // A tile is carried as its still, which minimizes into the app's icon over the bar.
            store.windowDrag.pickUp(self, image: inPreview ? snapshot(of: iconBounds) : appIcon ?? snapshot(of: iconBounds),
                                    crisp: !inPreview && appIcon != nil, icon: inPreview ? appIcon : nil, home: home,
                                    grab: window.convertPoint(toScreen: start), level: window.level)
            store.windowDrag.moved(to: window.convertPoint(toScreen: event.locationInWindow))
        }
        beginWindowDrag(with: draggingItem, event: event)
    }

    /// The icon's square: the whole view for an app's icon, the leading end of a window's icon and title, and the middle
    /// of the space a pixel icon gets there. A preview's tile is all icon.
    private var iconBounds: NSRect {
        if inPreview { return bounds }
        var side = min(bounds.width, bounds.height), left: CGFloat = 0, top: CGFloat = 0
        if let pixelIcon {
            side = min(pixelIcon.size.width, pixelIcon.size.height)
            left = (pixelIcon.size.width - side) / 2
            top = (bounds.height - pixelIcon.below - side) / 2
        }
        return NSRect(x: left, y: isFlipped ? top : bounds.height - top - side, width: side, height: side)
    }

    var iconScreenFrame: CGRect? {
        window.map { $0.convertToScreen(convert(iconBounds, to: nil)) }
    }

    private func snapshot(of rect: NSRect) -> NSImage {
        let image = NSImage(size: rect.size)
        if let bitmap = bitmapImageRepForCachingDisplay(in: rect) {
            cacheDisplay(in: rect, to: bitmap)
            image.addRepresentation(bitmap)
        }
        return image
    }

    func beginWindowDrag(with item: NSDraggingItem, event: NSEvent) {
        let session = beginDraggingSession(with: [item], event: event, source: self)
        // The lift window takes the icon home, or into the cell it's dropped on.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        drag?.session.moved(to: NSEvent.mouseLocation)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let session = drag?.session
        endWindowDrag()
        session?.sessionEnded()
    }

    func endWindowDrag() {
        if let drag { drag.session.end(drag.payload) }
        drag = nil
        mouseDownPoint = nil
    }
}

struct WorkspaceWindowDrop: ViewModifier {
    let store: WorkspaceStore
    let workspace: String
    /// The size the cell draws its apps' icons at.
    let iconSize: CGSize
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled && store.source.supportsWindowMoves {
            WorkspaceWindowDropTarget(store: store, workspace: workspace, iconSize: iconSize) { content }
        } else {
            content
        }
    }

}

/// The source and destination share AppKit's pasteboard and synchronous drop lifecycle.
private struct WorkspaceWindowDropTarget<Content: View>: NSViewRepresentable {
    let store: WorkspaceStore
    let workspace: String
    let iconSize: CGSize
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> WorkspaceWindowDropTargetView {
        WorkspaceWindowDropTargetView(rootView: AnyView(content()))
    }

    func updateNSView(_ view: WorkspaceWindowDropTargetView, context: Context) {
        view.rootView = AnyView(content().environment(\.self, context.nestedEnvironment))
        view.store = store
        view.workspace = workspace
        view.iconSize = iconSize
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WorkspaceWindowDropTargetView, context: Context) -> CGSize? {
        nsView.fittingSize
    }
}

/// A workspace cell. It isn't registered for drags itself: the bar window receives them and
/// forwards them to the cell under the pointer.
final class WorkspaceWindowDropTargetView: WidgetHostingView {
    weak var store: WorkspaceStore? { didSet { store?.windowDrag.register(self) } }
    var workspace = ""
    var iconSize = CGSize.zero

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    var screenFrame: CGRect? { WorkspaceWindowDragSession.screenFrame(of: self) }

    func accepts(_ payload: WorkspaceWindowDragSession.Payload) -> Bool { store?.canMoveWindows(payload, to: workspace) == true }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard acceptedPayload(sender) != nil, store?.windowDrag.acceptsDrops != false else {
            clearTarget()
            return []
        }
        store?.windowDrag.target = workspace
        return .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { clearTarget() }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        acceptedPayload(sender) != nil && store?.windowDrag.acceptsDrops != false
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let payload = acceptedPayload(sender), let store, store.windowDrag.acceptsDrops,
              let move = store.moveWindows(payload, to: workspace) else { return false }
        let workspace = workspace
        let windows = Set(payload.windows.map(\.id))
        store.windowDrag.dropped(on: workspace, cell: screenFrame ?? .zero, iconSize: iconSize, move: move) { [weak store] in
            WorkspaceDragMotion.landed(windows, on: workspace, in: store?.workspaces ?? [])
        }
        return true
    }

    private func acceptedPayload(_ sender: any NSDraggingInfo) -> WorkspaceWindowDragSession.Payload? {
        guard let store, let source = sender.draggingSource as? WorkspaceWindowDragSourceView,
              source.store === store, sender.draggingSourceOperationMask.contains(.move),
              let payload = store.windowDrag.active,
              sender.draggingPasteboard.string(forType: WorkspaceWindowDragSourceView.pasteboardType) == payload.token.uuidString,
              store.canMoveWindows(payload, to: workspace) else { return nil }
        return payload
    }

    private func clearTarget() {
        if store?.windowDrag.target == workspace { store?.windowDrag.target = nil }
    }
}

/// Marks where a cell opens room for a dragged icon, so a drop glides the icon there.
struct WorkspaceDropSlot: NSViewRepresentable {
    let session: WorkspaceWindowDragSession
    let workspace: String

    func makeNSView(context: Context) -> WorkspaceDropSlotView { WorkspaceDropSlotView() }

    func updateNSView(_ view: WorkspaceDropSlotView, context: Context) {
        view.workspace = workspace
        session.register(slot: view)
    }
}

final class WorkspaceDropSlotView: NSView {
    var workspace = ""
}

/// AppKit looks for a drop destination by walking view frames, but SwiftUI can host a cell in a
/// container whose frame doesn't contain it, so a registered cell may never be reached. The bar
/// window takes the drag instead and finds the cell under the pointer by hit-testing, as clicks do.
extension BarPanel: NSDraggingDestination {
    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let drag = sender.draggingSource as? BarCommandDrag { return drag.updated(sender, over: self) }
        // Files, links and text from other apps go to the drop zone; StableBar's own drags stay with their views.
        if DropZone.takes(sender) { return DropZone.shared.barDragUpdated(sender, slot: dropSlot(at: sender.draggingLocation), bar: self) }
        let target = dropTarget(at: sender.draggingLocation)
        if target !== workspaceDropTarget { workspaceDropTarget?.draggingExited(sender) }
        workspaceDropTarget = target
        return target?.draggingUpdated(sender) ?? []
    }

    func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if let drag = sender?.draggingSource as? BarCommandDrag { return drag.exited(self) }
        workspaceDropTarget?.draggingExited(sender)
        workspaceDropTarget = nil
        DropZone.shared.dragExited()
    }

    func draggingEnded(_ sender: any NSDraggingInfo) {
        DropZone.shared.dragEnded()
    }

    func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let drag = sender.draggingSource as? BarCommandDrag { return drag.prepareDrop(sender, on: self) }
        if DropZone.takes(sender) { return dropSlot(at: sender.draggingLocation) != nil }
        return dropTarget(at: sender.draggingLocation)?.prepareForDragOperation(sender) ?? false
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let drag = sender.draggingSource as? BarCommandDrag { return drag.performDrop(sender, on: self) }
        if DropZone.takes(sender) { return DropZone.shared.drop(sender, slot: dropSlot(at: sender.draggingLocation)) }
        workspaceDropTarget = nil
        return dropTarget(at: sender.draggingLocation)?.performDragOperation(sender) ?? false
    }

    /// The docked app's icon or shelf pill under a drag: views carry their ID, as the command line finds them by.
    private func dropSlot(at location: NSPoint) -> DropSlot? {
        guard let contentView, let widgets = DropZone.shared.store?.configuration?.widgets else { return nil }
        let slots: [String: DropSlot] = Dictionary(widgets.flatMap { widget -> [(String, DropSlot)] in
            // A docked app's icon carries its entry ID.
            if let apps = widget.dockedApps {
                return apps.map { DockedApps.entryID(station: widget.id, app: $0.app) }.map { ($0, .dockedApp($0)) }
            }
            return widget.content == .dropShelf ? [(widget.id, .target(DropTarget.BuiltIn.shelf.rawValue))] : []
        }) { first, _ in first }
        guard !slots.isEmpty else { return nil }
        func find(in view: NSView) -> DropSlot? {
            if let id = view.identifier?.rawValue, let slot = slots[id], view.convert(view.bounds, to: nil).contains(location) { return slot }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(in: contentView)
    }

    private func dropTarget(at location: NSPoint) -> WorkspaceWindowDropTargetView? {
        guard let contentView, let frame = contentView.superview,
              let hit = contentView.hitTest(frame.convert(location, from: nil)) else { return nil }
        return sequence(first: hit, next: \.superview).lazy.compactMap { $0 as? WorkspaceWindowDropTargetView }.first
    }
}
