import AppKit
import SwiftUI
import Testing
@testable import StableBar

@Test func aCommandPressBecomesADragOnlyOnceThePointerMoves() {
    var machine = CommandDragStateMachine()
    #expect(machine.handle(.pressed(widget: "clock", at: .zero)) == [])
    #expect(machine.handle(.moved(to: CGPoint(x: 3, y: 0))) == [])
    #expect(machine.handle(.moved(to: CGPoint(x: 4, y: 0))) == [.pickUp("clock")])
    #expect(machine.handle(.moved(to: CGPoint(x: 90, y: 0))) == [])
    #expect(machine.handle(.dragEnded) == [])
    #expect(machine.mode == .idle)
}

@Test func aCommandClickIsSentAgainForTheWidget() {
    var machine = CommandDragStateMachine()
    #expect(machine.handle(.pressed(widget: "clock", at: .zero)) == [])
    #expect(machine.handle(.released(over: "clock")) == [.click])
    // Sent again, the same press and release go to the widget instead of starting over.
    #expect(machine.handle(.pressed(widget: "clock", at: .zero)) == [.deliver])
    #expect(machine.handle(.released(over: nil)) == [.deliver])
    #expect(machine.handle(.pressed(widget: "clock", at: .zero)) == [])
}

@Test func aCommandClickIsDroppedWhenAnotherWidgetTookThePressedOnesPlace() {
    for now in ["mail", nil] {
        var machine = CommandDragStateMachine()
        #expect(machine.handle(.pressed(widget: "clock", at: .zero)) == [])
        #expect(machine.handle(.released(over: now)) == [])
        #expect(machine.mode == .idle)
    }
}

@Test func otherPressesGoOnToTheWidgets() {
    var machine = CommandDragStateMachine()
    #expect(machine.handle(.pressed(widget: nil, at: .zero)) == [.deliver])
    #expect(machine.handle(.moved(to: CGPoint(x: 50, y: 0))) == [.deliver])
    #expect(machine.handle(.released(over: nil)) == [.deliver])
}

/// A bar in a panel that's never on screen, with what AppKit and the event queue would get from it.
@MainActor private final class DraggedBar {
    let panel: BarPanel
    var posted: [NSEvent] = []
    var carried: NSDraggingItem?
    private let host: BarHostingView<BarView>

    init(_ store: BarStore, display: BarDisplay, width: CGFloat = 1000) {
        panel = BarPanel(contentRect: CGRect(x: 0, y: 0, width: width, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.displayID = display.id
        panel.barEditing = store.barEditing
        host = BarHostingView(rootView: BarView(store: store, display: display, nativeDecorations: true))
        host.sizingOptions = []
        panel.contentView = host
        store.barEditing.commandDrag.post = { [weak self] in self?.posted.insert($0, at: 0) }
        store.barEditing.commandDrag.beginSession = { [weak self] _, item, _, _ in self?.carried = item }
    }

    /// Gives the bar's display another number, as when a display before it is disconnected.
    func renumber(_ store: BarStore, to display: BarDisplay) {
        panel.displayID = display.id
        host.rootView = BarView(store: store, display: display, nativeDecorations: true)
    }

    func frame(_ id: String) -> CGRect {
        host.layoutSubtreeIfNeeded()
        return panel.tileFrame(of: [id])
    }

    /// Where `id` comes to rest once the widgets stop sliding.
    func restingFrame(_ id: String) async throws -> CGRect {
        var last = frame(id), still = 0
        for _ in 0..<200 where still < 5 {
            try await Task.sleep(for: .milliseconds(20))
            let next = frame(id)
            still = next == last ? still + 1 : 0
            last = next
        }
        return last
    }

    func send(_ type: NSEvent.EventType, at point: CGPoint, _ modifiers: NSEvent.ModifierFlags = .command) {
        panel.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0, windowNumber: panel.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }

    func pickUp(_ id: String) {
        let frame = frame(id)
        send(.leftMouseDown, at: CGPoint(x: frame.midX, y: frame.midY))
        send(.leftMouseDragged, at: CGPoint(x: frame.midX + 6, y: frame.midY))
    }
}

@MainActor private final class MoveDraggingInfo: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .move
    var draggingLocation: NSPoint
    var draggedImageLocation: NSPoint = .zero
    nonisolated var draggedImage: NSImage? { nil }
    let draggingPasteboard = NSPasteboard(name: .init(UUID().uuidString))
    let draggingSource: Any?
    var draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(_ source: BarCommandDrag, at x: CGFloat) { draggingSource = source; draggingLocation = NSPoint(x: x, y: 20) }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
}

private let threeWidgets = #"""
{"widgets":[{"id":"a","type":"text","text":"A","position":"right","style":{"width":40,"height":20}},
{"id":"b","type":"text","text":"B","position":"right","style":{"width":60,"height":20}},
{"id":"c","type":"text","text":"C","position":"right","style":{"width":80,"height":20}}]}
"""#
private let display = BarDisplay(id: 4_000_001, isBuiltIn: false, isMain: true, notch: nil)

@Test @MainActor func aWidgetDraggedWithCommandMovesAndIsSavedInOneUndoStep() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let before = try Data(contentsOf: fixture.url)
    let editing = store.barEditing, drag = editing.commandDrag
    let bar = DraggedBar(store, display: display)
    defer { bar.panel.close() }
    try await awaitCondition { bar.frame("a").width == 40 && bar.frame("a").maxX < bar.frame("b").minX }
    let home = bar.frame("a")

    bar.pickUp("a")
    let item = try #require(bar.carried)
    #expect(abs(item.draggingFrame.midX - home.midX) < 1, "It's picked up from where it sits")
    #expect(item.draggingFrame.width > 40)
    #expect(!editing.isActive)
    #expect(editing.isLifted("a", on: display.id) && !editing.isLifted("b", on: display.id))
    try await awaitCondition { _ = bar.frame("a"); return drag.layouts[display.id] != nil }

    // Room opens for the empty positions, and the zones stay where they are until the drag ends.
    let lifted = try await bar.restingFrame("a")
    // Past the middle of the last widget, the others make room at the end.
    let end = MoveDraggingInfo(drag, at: bar.frame("c").maxX - 5)
    #expect(bar.panel.draggingUpdated(end) == .move)
    try await awaitCondition { bar.frame("a").minX > bar.frame("c").maxX }
    #expect(store.configuration?.widgets.map(\.id) == ["a", "b", "c"], "Nothing is saved before the drop")

    // Off the bar, it leaves the others where they were.
    bar.panel.draggingExited(end)
    try await awaitCondition { bar.frame("a") == lifted }

    #expect(bar.panel.draggingUpdated(end) == .move)
    try await awaitCondition { bar.frame("a").minX > bar.frame("c").maxX }
    let landed = try await bar.restingFrame("a")
    #expect(bar.panel.prepareForDragOperation(end) && end.animatesToDestination)
    #expect(bar.panel.performDragOperation(end))
    #expect(editing.isLifted("a", on: display.id), "Its image is still gliding into the gap")
    drag.ended()
    #expect(!editing.isLifted("a", on: display.id))
    await editing.editTask?.value
    #expect(store.configuration?.widgets.map(\.id) == ["b", "c", "a"])
    #expect(try await bar.restingFrame("a") == landed)
    #expect(editing.insertion == nil)
    try await awaitCondition { _ = bar.frame("a"); return drag.layouts.isEmpty }
    #expect(store.customizationHistory.undoSteps.count == 1)
    try store.customizationHistory.undo()
    #expect(try Data(contentsOf: fixture.url) == before)
}

@Test @MainActor func aCommandDragCancelledPutsTheWidgetBack() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let before = try Data(contentsOf: fixture.url)
    let editing = store.barEditing, drag = editing.commandDrag
    let bar = DraggedBar(store, display: display)
    defer { bar.panel.close() }
    try await awaitCondition { bar.frame("a").width == 40 && bar.frame("a").maxX < bar.frame("b").minX }
    let home = bar.frame("a")
    bar.pickUp("a")
    try await awaitCondition { _ = bar.frame("a"); return drag.layouts[display.id] != nil }
    #expect(bar.panel.draggingUpdated(MoveDraggingInfo(drag, at: bar.frame("c").maxX - 5)) == .move)
    drag.ended()
    try await awaitCondition { bar.frame("a") == home }
    #expect(editing.dragSession.active == nil && editing.insertion == nil && editing.editTask == nil)
    #expect(try Data(contentsOf: fixture.url) == before)
    // The next press starts over.
    bar.carried = nil
    bar.pickUp("b")
    #expect(bar.carried != nil)
    drag.ended()
}

@Test @MainActor func onlyAPressWithCommandAloneIsKeptFromTheWidgetAndAClickIsSentAgain() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let bar = DraggedBar(store, display: display)
    defer { bar.panel.close() }
    try await awaitCondition { bar.frame("b").width == 60 }
    let center = CGPoint(x: bar.frame("b").midX, y: bar.frame("b").midY)
    for modifiers in [[], .shift, [.command, .shift], [.command, .option]] as [NSEvent.ModifierFlags] {
        bar.send(.leftMouseDown, at: center, modifiers)
        bar.send(.leftMouseDragged, at: CGPoint(x: center.x + 20, y: center.y), modifiers)
        bar.send(.leftMouseUp, at: CGPoint(x: center.x + 20, y: center.y), modifiers)
    }
    // Between two widgets, there's nothing to move.
    bar.send(.leftMouseDown, at: CGPoint(x: 300, y: 20))
    bar.send(.leftMouseUp, at: CGPoint(x: 300, y: 20))
    #expect(bar.carried == nil && bar.posted.isEmpty)

    bar.send(.leftMouseDown, at: center)
    #expect(bar.posted.isEmpty)
    bar.send(.leftMouseUp, at: center)
    #expect(bar.posted.map(\.type) == [.leftMouseDown, .leftMouseUp])
    let again = bar.posted
    bar.posted = []
    again.forEach(bar.panel.sendEvent)
    #expect(bar.posted.isEmpty && bar.carried == nil)
}

/// "a" is squeezed on the crowded bar, so its hidden end lies under "b".
@Test @MainActor func aPressOnAWidgetIsntTakenForTheHiddenEndOfASqueezedOne() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(#"""
    {"widgets":[{"id":"a","type":"text","text":"A","position":"left","overflow":"never","style":{"width":400,"height":20}},
                {"id":"b","type":"text","text":"B","position":"left","overflow":"never","style":{"width":60,"height":20}}]}
    """#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let bar = DraggedBar(store, display: display, width: 240)
    defer { bar.panel.close() }
    try await awaitCondition { (1..<400).contains(bar.frame("a").width) && bar.frame("b").width > 0 && bar.frame("a").maxX <= bar.frame("b").minX }
    let a = bar.frame("a"), b = bar.frame("b")
    #expect(bar.panel.widgetID(at: CGPoint(x: b.midX, y: b.midY)) == "b")
    #expect(bar.panel.widgetID(at: CGPoint(x: a.midX, y: a.midY)) == "a")
    bar.pickUp("b")
    #expect(store.barEditing.isLifted("b", on: display.id) && !store.barEditing.isLifted("a", on: display.id))
    store.barEditing.commandDrag.ended()
}

@Test @MainActor func widgetsStayPutWhileEditingOrSettingUp() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editing = store.barEditing
    #expect(editing.canPickUp("a") && !editing.canPickUp(AppUpdate.widgetID))
    editing.setupIsOpen = true
    #expect(!editing.canPickUp("a") && editing.pickUp("a", on: display.id) == nil)
    editing.setupIsOpen = false
    // Setup opening mid-drag takes the drop away: its choices aren't saved yet.
    let payload = try #require(editing.pickUp("a", on: display.id))
    editing.setupIsOpen = true
    #expect(!editing.drop(payload, at: BarEditInsertion(displayID: display.id, position: .left, before: nil, index: 0, x: 0)))
    editing.putDown(payload)
    editing.setupIsOpen = false
    editing.begin()
    #expect(!editing.canPickUp("a"))
}

@Test @MainActor func otherDisplaysKeepShowingAMovedWidgetAndTakeItOnlyWhereItShows() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(#"""
    {"widgets":[{"id":"a","type":"text","text":"A","position":"right","display":"main","style":{"width":40,"height":20}},
    {"id":"b","type":"text","text":"B","position":"right","style":{"width":60,"height":20}}]}
    """#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editing = store.barEditing, drag = editing.commandDrag
    let other = BarDisplay(id: 4_000_002, isBuiltIn: false, isMain: false, notch: nil)
    let second = DraggedBar(store, display: other), first = DraggedBar(store, display: display)
    defer { [first, second].forEach { $0.panel.close() } }
    try await awaitCondition { first.frame("a").width == 40 && second.frame("b").width == 60 }
    #expect(second.frame("a").isNull)
    first.pickUp("a")
    try await awaitCondition { _ = (first.frame("a"), second.frame("b")); return drag.layouts[display.id] != nil }
    #expect(drag.layouts[other.id] == nil, "A bar that doesn't show it has no zones")
    #expect(second.panel.draggingUpdated(MoveDraggingInfo(drag, at: 500)) == [])
    #expect(editing.insertion == nil)
    drag.ended()

    first.carried = nil
    first.pickUp("b")
    try await awaitCondition { _ = (first.frame("a"), second.frame("b")); return drag.layouts.count == 2 }
    #expect(!editing.isLifted("b", on: other.id))
    #expect(second.panel.draggingUpdated(MoveDraggingInfo(drag, at: 10)) == .move)
    #expect(editing.isLifted("b", on: other.id) && editing.isLifted("b", on: display.id))
    try await awaitCondition { second.frame("b").minX < 100 }
    #expect(first.frame("b").minX > 800, "The bar it came from keeps its gap")
    #expect(second.panel.performDragOperation(MoveDraggingInfo(drag, at: 10)))
    drag.ended()
    await editing.editTask?.value
    #expect(store.configuration?.widgets.first { $0.id == "b" }?.position == .left)
    try await awaitCondition { first.frame("b").minX < 100 }
}

@Test @MainActor func aMoveThatCantBeSavedSaysWhyAndPutsTheWidgetBack() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    try store.configurationStore.setSessionEdits([.init(action: .add, properties: [
        "id": .string("live"), "type": .string("text"), "text": .string("Live"), "position": .string("left")
    ])])
    let editing = store.barEditing
    var failures: [String] = []
    editing.showMoveFailure = { failures.append($0) }
    let order = store.configuration?.widgets.map(\.id)
    let payload = try #require(editing.pickUp("live", on: display.id))
    #expect(editing.drop(payload, at: BarEditInsertion(displayID: display.id, position: .right, before: nil, index: 3, x: 0)))
    editing.putDown(payload)
    await editing.editTask?.value
    #expect(failures.count == 1 && failures.first?.isEmpty == false)
    #expect(store.configuration?.widgets.map(\.id) == order)
    #expect(editing.arranged(store.configuration!.widgets, on: display.id).map(\.id) == order)
    #expect(editing.insertion == nil && !editing.isLifting)
}

@Test @MainActor func aDropIsNotSavedToAnotherScreenSetupsBar() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editing = store.barEditing, before = try Data(contentsOf: fixture.url)
    var failures: [String] = []
    editing.showMoveFailure = { failures.append($0) }
    let payload = try #require(editing.pickUp("a", on: display.id))
    #expect(editing.drop(payload, at: BarEditInsertion(displayID: display.id, position: .left, before: nil, index: 0, x: 0)))
    // The screens change while the widget glides into its gap, to a setup with a bar of its own.
    let setup = ScreenSetup([display]), own = store.configurationStore.ownBarURL(for: setup)
    try before.write(to: own)
    store.configurationStore.prepareScreenSetup(setup)
    #expect(store.configurationStore.configurationURL == own)
    editing.putDown(payload)
    await editing.editTask?.value
    #expect(failures.count == 1)
    #expect(try Data(contentsOf: own) == before && Data(contentsOf: fixture.url) == before)
    #expect(editing.insertion == nil && !editing.isLifting)
}

/// "a" and "b" are a pill of which the second display shows only "b", and "hidden" and "d" one of which it shows only "d".
@Test @MainActor func aPillMovesWhereOnlySomeOfItShows() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(#"""
    {"groups":{"pair":{"style":{}},"other":{"style":{}}},
     "widgets":[{"id":"a","type":"text","text":"A","position":"right","group":"pair","display":"main","style":{"width":40,"height":20}},
                {"id":"b","type":"text","text":"B","position":"right","group":"pair","style":{"width":60,"height":20}},
                {"id":"hidden","type":"text","text":"H","position":"left","group":"other","display":"main","style":{"width":40,"height":20}},
                {"id":"c","type":"text","text":"C","position":"left","style":{"width":80,"height":20}},
                {"id":"d","type":"text","text":"D","position":"left","group":"other","style":{"width":80,"height":20}}]}
    """#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editing = store.barEditing
    let other = BarDisplay(id: 4_000_002, isBuiltIn: false, isMain: false, notch: nil)
    let shown = editing.widgets(on: other)
    #expect(shown.map(\.id) == ["b", "c", "d"])
    let payload = try #require(editing.pickUp("a", on: display.id))
    let target = BarEditInsertion(displayID: other.id, position: .left, before: "hidden", index: 1, x: 0)
    editing.insertion = target
    let arranged = editing.arranged(shown, on: other.id)
    #expect(arranged.first { $0.id == "b" }?.position == .left)
    #expect(editing.drop(payload, at: target))
    editing.putDown(payload)
    await editing.editTask?.value
    #expect(store.configuration?.widgets.map(\.id) == ["a", "b", "hidden", "c", "d"])
    #expect(store.configuration?.widgets.prefix(2).map(\.position) == [.left, .left])
    #expect(arranged.map(\.id) == editing.widgets(on: other).map(\.id), "It's previewed as it's saved")
}

@Test @MainActor func groupedWidgetsAreCarriedAsTheirWholePill() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(#"""
    {"groups":{"pair":{"style":{"paddingHorizontal":10,"paddingLeading":30}}},
     "widgets":[{"id":"a","type":"text","text":"A","position":"left","group":"pair","style":{"width":40,"height":20}},
                {"id":"b","type":"text","text":"B","position":"left","group":"pair","style":{"width":60,"height":20}},
                {"id":"c","type":"text","text":"C","position":"left","style":{"width":80,"height":20}}]}
    """#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editing = store.barEditing
    let bar = DraggedBar(store, display: display)
    defer { bar.panel.close() }
    try await awaitCondition { bar.frame("b").width == 60 && bar.frame("b").minX > bar.frame("a").maxX }
    let tiles = bar.panel.tileFrame(of: ["a", "b"])
    bar.pickUp("b")
    let carried = try #require(bar.carried)
    #expect(abs(carried.draggingFrame.width - ((tiles.width + 40) * BarEditDragSourceView.lift + 16)) < 1)
    #expect(abs(carried.draggingFrame.midX - (tiles.midX - 10)) < 1)
    #expect(editing.isLifted("a", on: display.id) && editing.isLifted("b", on: display.id) && !editing.isLifted("c", on: display.id))
    editing.commandDrag.ended()
}

@Test @MainActor func aWidgetCanGoToAnEmptyPosition() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let editing = store.barEditing, drag = editing.commandDrag
    let bar = DraggedBar(store, display: display)
    defer { bar.panel.close() }
    for position in [WidgetPosition.left, .notchLeft, .center, .notchRight] {
        try await awaitCondition { bar.frame("a").width == 40 && drag.layouts.isEmpty }
        bar.pickUp("a")
        try await awaitCondition { _ = bar.frame("a"); return drag.layouts[display.id]?.spans[position] != nil }
        let zone = try #require(drag.layouts[display.id]?.spans[position])
        let over = MoveDraggingInfo(drag, at: (zone.lowerBound + zone.upperBound) / 2)
        #expect(bar.panel.draggingUpdated(over) == .move)
        #expect(editing.insertion?.position == position)
        #expect(bar.panel.performDragOperation(over))
        drag.ended()
        await editing.editTask?.value
        #expect(store.configuration?.widgets.first { $0.id == "a" }?.position == position)
    }
}

/// A display's new bar can be in place before the one it replaces goes.
@Test @MainActor func onlyTheBarThatSetALayoutClearsIt() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let drag = store.barEditing.commandDrag
    let bar = DraggedBar(store, display: display)
    defer { bar.panel.close() }
    try await awaitCondition { bar.frame("a").width == 40 }
    bar.pickUp("a")
    try await awaitCondition { _ = bar.frame("a"); return drag.layouts[display.id] != nil }
    let layout = try #require(drag.layouts[display.id]), new = UUID()
    drag.setLayout(nil, on: display.id, from: UUID())
    #expect(drag.layouts[display.id] == layout)
    drag.setLayout(layout, on: display.id, from: new)
    bar.panel.contentView = NSView()
    try await Task.sleep(for: .milliseconds(100))
    #expect(drag.layouts[display.id] == layout, "The bar that went had been replaced")
    drag.setLayout(nil, on: display.id, from: new)
    #expect(drag.layouts.isEmpty)
    drag.ended()
}

@Test @MainActor func aBarThatGoesDuringADragTakesNoMoreMoves() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let drag = store.barEditing.commandDrag
    let bar = DraggedBar(store, display: display)
    defer { bar.panel.close() }
    try await awaitCondition { bar.frame("a").width == 40 }
    bar.pickUp("a")
    try await awaitCondition { _ = bar.frame("a"); return drag.layouts[display.id] != nil }
    bar.panel.contentView = NSView()
    try await awaitCondition { drag.layouts.isEmpty }
    drag.ended()
}

@Test @MainActor func aBarStillTakesMovesOnceItsDisplaysNumberChanges() async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(threeWidgets)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let drag = store.barEditing.commandDrag
    let bar = DraggedBar(store, display: display)
    defer { bar.panel.close() }
    try await awaitCondition { bar.frame("a").width == 40 }
    bar.pickUp("a")
    try await awaitCondition { _ = bar.frame("a"); return drag.layouts[display.id] != nil }
    #expect(bar.panel.draggingUpdated(MoveDraggingInfo(drag, at: 500)) == .move)
    #expect(store.barEditing.insertion?.displayID == display.id)
    let renumbered = BarDisplay(id: display.id - 1, isBuiltIn: false, isMain: true, notch: nil)
    bar.renumber(store, to: renumbered)
    #expect(store.barEditing.isLifted("a", on: renumbered.id) && !store.barEditing.isLifted("a", on: display.id))
    #expect(store.barEditing.insertion == nil, "It names a display by its old number")
    try await awaitCondition { _ = bar.frame("a"); return Set(drag.layouts.keys) == [renumbered.id] }
    #expect(bar.panel.draggingUpdated(MoveDraggingInfo(drag, at: 500)) == .move)
    #expect(store.barEditing.insertion?.displayID == renumbered.id)
    let other = DraggedBar(store, display: display)
    defer { other.panel.close() }
    other.panel.displayID = renumbered.id
    #expect(!store.barEditing.isLifted("a", on: renumbered.id), "The number is another bar's now")
    drag.ended()
}
