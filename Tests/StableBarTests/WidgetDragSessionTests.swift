import AppKit
import SwiftUI
import XCTest
@testable import StableBar

final class WidgetDragSessionTests: XCTestCase {
    @MainActor func testPreviewSelectsOnMouseDownAndMovesGroupsWithoutActivatingTheLiveEditor() throws {
        let fixture = try ThemeGalleryFixture(#"{"groups":{"pair":{}},"widgets":[{"id":"a","type":"clock","position":"left","group":"pair","display":"builtIn"},{"id":"b","type":"clock","position":"left","group":"pair","display":"builtIn"},{"id":"c","type":"clock","position":"right","display":"monitor"}]}"#)
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let session = WidgetDragSession()
        let layout = BarStageLayout(look: try XCTUnwrap(store.configuration), notch: nil,
                                    frames: ["a": CGRect(x: 0, y: 30, width: 40, height: 28),
                                             "b": CGRect(x: 42, y: 30, width: 40, height: 28)],
                                    size: CGSize(width: 600, height: 112))
        let view = BarPreviewInteractionView(rootView: AnyView(Color.clear.frame(width: 600, height: 112)))
        view.session = session
        view.layout = layout
        view.frame = CGRect(origin: .zero, size: layout.size)
        var clicks: [BarStageClick] = []
        view.click = { clicks.append($0) }
        let widget = view.convert(CGPoint(x: 20, y: 40), to: nil)
        view.mouseDown(with: try mouse(.leftMouseDown, x: widget.x, y: widget.y))
        XCTAssertEqual(clicks, [.widget("a", extending: false)])
        XCTAssertEqual(view.dragWidgetID, "a")
        XCTAssertNil(view.dragGroupID)
        view.mouseUp(with: try mouse(.leftMouseUp, x: widget.x, y: widget.y))
        // The handle above the pill selects the group and drags all of it.
        let handle = view.convert(CGPoint(x: 20, y: 15), to: nil)
        view.mouseDown(with: try mouse(.leftMouseDown, x: handle.x, y: handle.y))
        XCTAssertEqual(clicks.last, .group("pair"))
        XCTAssertEqual(view.dragGroupID, "pair")
        view.mouseUp(with: try mouse(.leftMouseUp, x: handle.x, y: handle.y))
        XCTAssertFalse(store.barEditing.isActive)

        let payload = session.begin("a", group: "pair")
        let subject = try XCTUnwrap(GroupDragStateMachine.Subject(payload, widgets: try XCTUnwrap(store.configuration).widgets))
        XCTAssertEqual(subject, .group(id: "pair", position: .left))
        let target = layout.target(for: subject, at: CGPoint(x: 500, y: 106))
        XCTAssertEqual(target, .positionSlot(position: .right, before: nil))
        let drag = GroupDragController()
        drag.hovered(target, payload: payload, subject: { subject })
        let drop = try XCTUnwrap(drag.drop(payload))
        XCTAssertEqual(drop.action, .moveGroup(id: "pair", position: .right, before: nil))
        session.end(payload)
        let editor = ConfigurationEditor(store: store)
        editor.perform(drop.action, subject: drop.subject, on: .laptop)
        XCTAssertNil(editor.error)
        XCTAssertEqual(store.configuration?.widgets.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(store.configuration?.widgets.filter { $0.group == "pair" }.map(\.position), [.right, .right])
        XCTAssertEqual(store.configuration?.widgets.filter { $0.group == "pair" }.map(\.display), [.builtIn, .builtIn])
        XCTAssertFalse(store.barEditing.isActive)
        XCTAssertEqual(store.customizationHistory.undoSteps.count, 1)
        try store.customizationHistory.undo()
        XCTAssertEqual(store.configuration?.widgets.map(\.id), ["a", "b", "c"])
    }

    @MainActor func testPreviewTargetsVisibleGroupsAndEmptySectionsWithoutTargetingItsOwnGroup() throws {
        let fixture = try ThemeGalleryFixture(#"{"groups":{"pair":{}},"widgets":[{"id":"a","type":"clock","position":"left","group":"pair"},{"id":"b","type":"clock","position":"left","group":"pair"},{"id":"c","type":"clock","position":"left"},{"id":"hidden","type":"clock","position":"left","display":"monitor"},{"id":"d","type":"clock","position":"right"}]}"#)
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let layout = BarStageLayout(look: try XCTUnwrap(store.configuration), notch: nil,
                                    frames: ["a": CGRect(x: 0, y: 30, width: 40, height: 28),
                                             "b": CGRect(x: 44, y: 30, width: 40, height: 28),
                                             "c": CGRect(x: 100, y: 30, width: 40, height: 28),
                                             "d": CGRect(x: 560, y: 30, width: 40, height: 28)],
                                    size: CGSize(width: 600, height: 112))
        let d = GroupDragStateMachine.Subject.widget(id: "d", sourceGroup: nil, position: .right)
        // Over a pill, a widget joins it, before the member to the right of the pointer.
        XCTAssertEqual(layout.target(for: d, at: CGPoint(x: 30, y: 40)), .groupSlot(groupID: "pair", position: .left, before: "b"))
        // Over the middle of a widget outside any group, it would start a group with it.
        XCTAssertEqual(layout.target(for: d, at: CGPoint(x: 120, y: 40)), .widgetCenter(id: "c", standalone: true, group: nil))
        XCTAssertEqual(layout.target(for: d, at: CGPoint(x: 92, y: 40)), .positionSlot(position: .left, before: "c"))
        // A member dragged over its own pill reorders it rather than joining.
        let a = GroupDragStateMachine.Subject.widget(id: "a", sourceGroup: "pair", position: .left)
        XCTAssertEqual(layout.target(for: a, at: CGPoint(x: 70, y: 40)), .groupSlot(groupID: "pair", position: .left, before: nil))
        // The labels along the bottom take a drop into a position, even an empty one.
        XCTAssertEqual(layout.target(for: a, at: CGPoint(x: 300, y: 106)), .positionSlot(position: .center, before: nil))
        let notched = BarStageLayout(look: try XCTUnwrap(store.configuration), notch: 250...350, frames: layout.frames, size: layout.size)
        XCTAssertEqual(notched.target(for: a, at: CGPoint(x: 320, y: 106)), .positionSlot(position: .notchRight, before: nil))
        XCTAssertEqual(notched.target(for: a, at: CGPoint(x: 450, y: 106)), .positionSlot(position: .center, before: nil))
        // A pill dragged over itself doesn't merge with itself.
        let pair = GroupDragStateMachine.Subject.group(id: "pair", position: .left)
        XCTAssertEqual(layout.target(for: pair, at: CGPoint(x: 20, y: 40)), .positionSlot(position: .left, before: "c"))
        XCTAssertEqual(layout.target(for: pair, at: CGPoint(x: 700, y: 40)), .outside)
    }

    @MainActor func testSharedDragSourceAuthenticatesOneNativeGestureAndCreatesOneUndoStep() throws {
        let fixture = try ThemeGalleryFixture(#"{"groups":{"pair":{}},"widgets":[{"id":"a","type":"clock","position":"left","group":"pair"},{"id":"b","type":"clock","position":"left","group":"pair"},{"id":"c","type":"clock","position":"left"}]}"#)
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        let before = try Data(contentsOf: fixture.url)
        let session = WidgetDragSession()
        let view = CapturingWidgetDragSource(rootView: AnyView(Text("Clock")))
        view.session = session
        view.widgetID = "b"
        view.mouseDown(with: try mouse(.leftMouseDown, x: 0))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 3))
        XCTAssertNil(session.active)
        XCTAssertTrue(view.items.isEmpty)
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 4))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 10))
        XCTAssertEqual(view.items.count, 1)
        let item = try XCTUnwrap(view.items.first?.item as? NSPasteboardItem)
        let data = try XCTUnwrap(item.data(forType: WidgetDragSourceView.pasteboardType))
        let payload = try XCTUnwrap(session.payload(from: data, source: view.dragSession))
        XCTAssertEqual(payload.widgetID, "b")
        XCTAssertNil(session.payload(from: data, source: WidgetDragSession()))
        var moves = 0
        let setup = WidgetSetup(store: store)
        let move: (String) -> Void = { id in
            moves += 1
            do { try setup.move(id, to: .right) }
            catch { XCTFail("Drop failed: \(error)") }
        }
        XCTAssertTrue(session.drop(payload, move: move))
        XCTAssertFalse(session.drop(payload, move: move))
        XCTAssertEqual(moves, 1)
        XCTAssertEqual(store.configuration?.widgets.filter { $0.group == "pair" }.map(\.position), [.right, .right])
        XCTAssertEqual(store.customizationHistory.undoSteps.count, 1)
        // A late completion from this drag must leave a newer drag alone.
        let newer = session.begin("c")
        view.endWidgetDrag()
        XCTAssertEqual(session.active, newer)
        try store.customizationHistory.undo()
        XCTAssertEqual(try Data(contentsOf: fixture.url), before)
    }

    @MainActor func testSharedNativeDragCancellationClearsInsertionAndRejectsItsPayload() throws {
        let session = WidgetDragSession()
        let view = CapturingWidgetDragSource(rootView: AnyView(Text("Clock")))
        view.session = session
        view.widgetID = "a"
        view.mouseDown(with: try mouse(.leftMouseDown, x: 0))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 5))
        let payload = try XCTUnwrap(session.active)
        session.insertion = "right/"
        view.endWidgetDrag()
        XCTAssertNil(session.active)
        XCTAssertNil(session.insertion)
        XCTAssertNil(view.mouseDownPoint)
        XCTAssertEqual(view.completions, 1)
        XCTAssertFalse(session.drop(payload) { _ in XCTFail("A cancelled drag cannot move a widget") })
        view.endWidgetDrag()
        XCTAssertEqual(view.completions, 1)
    }

    @MainActor func testBothEditorsShareHostingAndKeepTheirCoordinateAndSelectionBehavior() throws {
        let fixture = try ThemeGalleryFixture()
        defer { fixture.close() }
        let store = try fixture.store()
        defer { store.stop() }
        store.barEditing.begin()
        let session = WidgetDragSession()
        let row = WidgetDragRowView(rootView: AnyView(Color.clear.frame(width: 80, height: 24)))
        row.session = session
        row.widgetID = "a"
        let bar = BarEditDragSourceView(rootView: AnyView(Color.clear.frame(width: 80, height: 24)))
        bar.editing = store.barEditing
        bar.widgetID = "a"
        let target = BarEditDropTargetView(rootView: AnyView(Color.clear.frame(width: 80, height: 24)))
        XCTAssertFalse(row.isFlipped)
        XCTAssertTrue(bar.isFlipped)
        XCTAssertTrue(target.isFlipped)
        XCTAssertTrue(row.dragSession === session)
        XCTAssertTrue(bar.dragSession === store.barEditing.dragSession)
        for view: WidgetHostingView in [row, bar, target] {
            XCTAssertEqual(view.fittingSize, NSSize(width: 80, height: 24))
            view.rootView = AnyView(Color.clear.frame(width: 140, height: 42))
            XCTAssertEqual(view.fittingSize, NSSize(width: 140, height: 42))
            view.frame = CGRect(x: 0, y: 0, width: 140, height: 42)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.subviews.first?.frame, view.bounds)
        }
        var rowSelections = 0
        var barSelections = 0
        row.select = { rowSelections += 1 }
        bar.select = { barSelections += 1 }
        let down = try mouse(.leftMouseDown, x: 10)
        let up = try mouse(.leftMouseUp, x: 10)
        row.mouseDown(with: down)
        bar.mouseDown(with: down)
        XCTAssertEqual(rowSelections, 1)
        XCTAssertEqual(barSelections, 0)
        row.mouseUp(with: up)
        bar.mouseUp(with: up)
        XCTAssertEqual(rowSelections, 1)
        XCTAssertEqual(barSelections, 1)
        XCTAssertTrue(bar.acceptsFirstMouse(for: down))
        store.barEditing.end()
        XCTAssertNil(bar.dragSession)
    }

    @MainActor func testDropWithinAndBetweenPositionsMovesOnceAndCreatesOneUndoStep() throws {
        for position in [WidgetPosition.left, .right, .notchLeft] {
            let fixture = try ThemeGalleryFixture(#"{"groups":{"pair":{}},"widgets":[{"id":"a","type":"clock","position":"left","group":"pair"},{"id":"b","type":"clock","position":"left","group":"pair"},{"id":"c","type":"clock","position":"left"}]}"#)
            defer { fixture.close() }
            let store = try fixture.store()
            defer { store.stop() }
            let before = try Data(contentsOf: fixture.url)
            let setup = WidgetSetup(store: store)
            let session = WidgetDragSession()
            let payload = session.begin("b")
            session.insertion = position.rawValue + "/"
            var moves = 0
            let move: (String) -> Void = { id in
                moves += 1
                do { try setup.move(id, to: position) }
                catch { XCTFail("Drop failed: \(error)") }
            }
            XCTAssertTrue(session.drop(payload, move: move))
            XCTAssertFalse(session.drop(payload, move: move))
            session.end(payload)
            XCTAssertEqual(moves, 1)
            XCTAssertNil(session.active)
            XCTAssertNil(session.insertion)
            XCTAssertEqual(store.configuration?.widgets.map(\.id), ["c", "a", "b"])
            XCTAssertEqual(store.configuration?.widgets.filter { $0.group == "pair" }.map(\.position), [position, position])
            XCTAssertEqual(store.customizationHistory.undoSteps.count, 1)
            try store.customizationHistory.undo()
            XCTAssertEqual(try Data(contentsOf: fixture.url), before)
        }
    }

    @MainActor func testOnlyPayloadFromTheLiveDragInThisListIsAccepted() throws {
        let session = WidgetDragSession()
        let other = WidgetDragSession()
        let payload = session.begin("a")
        let data = try JSONEncoder().encode(payload)
        XCTAssertEqual(session.payload(from: data, source: session), payload)
        XCTAssertNil(session.payload(from: data, source: nil))
        XCTAssertNil(session.payload(from: data, source: other))
        XCTAssertNil(session.payload(from: Data("a".utf8), source: session))
        let forged = WidgetDragSession.Payload(widgetID: "b", token: payload.token)
        XCTAssertNil(session.payload(from: try JSONEncoder().encode(forged), source: session))
        let unrelated = other.begin("a")
        XCTAssertFalse(session.accepts(unrelated))
        XCTAssertFalse(session.drop(unrelated) { _ in XCTFail("An unrelated drag must not move a widget") })
        XCTAssertEqual(session.active, payload)
    }

    @MainActor func testCancellationAndCompletionOutsideTheListClearStateAndRejectLaterDrops() throws {
        let session = WidgetDragSession()
        let cancelled = session.begin("a")
        session.insertion = "right/"
        session.end(cancelled)
        XCTAssertNil(session.active)
        XCTAssertNil(session.insertion)
        XCTAssertNil(session.payload(from: try JSONEncoder().encode(cancelled), source: session))
        XCTAssertFalse(session.drop(cancelled) { _ in XCTFail("A cancelled drag must not move a widget") })

        let current = session.begin("a")
        session.insertion = "left/"
        session.end(cancelled)
        XCTAssertEqual(session.active, current)
        XCTAssertEqual(session.insertion, "left/")
        XCTAssertFalse(session.drop(cancelled) { _ in XCTFail("An old drag must not consume a new drag") })
        session.end(current)
        XCTAssertNil(session.active)
        XCTAssertNil(session.insertion)
    }

    @MainActor private func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat = 10) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
}

@MainActor private final class CapturingWidgetDragSource: WidgetDragSourceView {
    var session: WidgetDragSession?
    var widgetID: String?
    var items: [NSDraggingItem] = []
    var completions = 0
    override var dragSession: WidgetDragSession? { session }
    override var dragWidgetID: String? { widgetID }
    override func beginWidgetDrag(with item: NSDraggingItem, event: NSEvent) { items.append(item) }
    override func didEndWidgetDrag() { completions += 1 }
}
