import AppKit
import ApplicationServices
import SwiftUI
import Testing
@testable import StableBar

private func item(_ title: String, app: String? = nil, identifier: String? = nil, width: Double = 28) -> MenuBarItem {
    let icon = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)!
    return MenuBarItem(entry: AppMenuEntry(title: title, element: AXUIElementCreateApplication(1), isEnabled: true, isChecked: false,
                                           hasSubmenu: false, icon: icon),
                       bundleID: "com.example.\(app ?? title)", appName: app ?? title, identifier: identifier, width: width)
}

private func reference(_ app: String, _ item: String? = nil) -> MenuBarItemReference {
    MenuBarItemReference(app: "com.example.\(app)", item: item)
}

private let a = item("a"), b = item("b"), c = item("c"), d = item("d")

// MARK: The order

@Test func rowFollowsItsOrderThenTheMenuBars() {
    let items = [a, b, c, d]
    #expect(items.arranged(by: []).map(\.key) == items.map(\.key))
    #expect(items.arranged(by: [reference("c"), reference("gone"), reference("a")]).map(\.entry.title) == ["c", "a", "b", "d"])
    #expect(items.places(by: [reference("c"), reference("a")]) == [2, 0, 1, 3])
}

@Test func movingAnItemNamesTheWholeRow() {
    let items = [a, b, c]
    #expect(menuBarRowOrder([], row: items, moving: 2, before: 0, among: items) == [reference("c"), reference("a"), reference("b")])
    #expect(menuBarRowOrder([], row: items, moving: 0, before: 3, among: items) == [reference("b"), reference("c"), reference("a")])
    #expect(menuBarRowOrder([], row: items, moving: 0, before: 2, among: items) == [reference("b"), reference("a"), reference("c")])
}

@Test func appsThatArentRunningKeepTheirPlaceInTheRow() {
    let order = [reference("a"), reference("gone"), reference("b"), reference("c")]
    let row = [a, b, c]
    #expect(menuBarRowOrder(order, row: row, moving: 0, before: 3, among: row)
        == [reference("gone"), reference("b"), reference("c"), reference("a")])
    #expect(menuBarRowOrder(order, row: row, moving: 2, before: 0, among: row)
        == [reference("c"), reference("a"), reference("gone"), reference("b")])
}

@Test func anEntryForAWholeAppGivesEachOfItsItemsAPlace() {
    let wifi = item("Wi-Fi", app: "center", identifier: "wifi"), sound = item("Sound", app: "center", identifier: "sound")
    let row = [wifi, sound, a]
    let next = menuBarRowOrder([reference("center"), reference("a")], row: row, moving: 0, before: 3, among: row)
    #expect(row.arranged(by: next).map(\.entry.title) == ["Sound", "a", "Wi-Fi"])
    #expect(next.contains(reference("center")), "The app's later items still have a place")
}

@Test func itemsAnAppGivesOneNameMoveTogether() {
    let first = item("stats"), second = item("stats")
    let row = [first, second, a]
    #expect(menuBarRowOrder([], row: row, moving: 0, before: 1, among: row) == [], "Nothing tells the two apart")
    let next = menuBarRowOrder([], row: row, moving: 1, before: 3, among: row)
    #expect(next == [reference("a"), reference("stats", "stats")])
    #expect(row.places(by: next) == [2, 0, 1])
}

@Test func anItemTitledLikeAnothersIdentifierKeepsItsOwnPlace() throws {
    let one = item("two", app: "x", identifier: "one"), two = item("second", app: "x", identifier: "two")
    let items = [one, two, c]
    func keys(_ order: [MenuBarItemReference]) -> [String] { items.arranged(by: order).map(\.key) }
    #expect(keys(menuBarRowOrder([], row: items, moving: 0, before: 3, among: items)) == [two.key, c.key, one.key])

    let moved = menuBarItemsProperties(shown: [], hidden: [], moving: .item(two), to: .row, before: 0, among: items)["rowOrder"]
    #expect(keys(try #require(moved).decoded([MenuBarItemReference].self)) == [two.key, one.key, c.key])
    #expect(keys([reference("x", "second"), reference("c")]) == [two.key, c.key, one.key], "A title still names an item")
}

@Test func settingsPlacesItemsInTheRow() {
    let items = [a, b, c, d]
    let shown: [MenuBarItemsEntry] = [.item(reference("b")), .symbol]
    func value(_ references: [MenuBarItemReference]) -> ConfigurationValue { .array(references.map(\.configurationValue)) }
    #expect(menuBarItemsProperties(shown: shown, hidden: [], moving: .item(d), to: .row, before: 0, among: items)
        == ["rowOrder": value([reference("d"), reference("a"), reference("c")])])
    #expect(menuBarItemsProperties(shown: shown, hidden: [], moving: .shown(0), to: .row, before: 1, among: items)
        == ["shown": .array([.string("symbol")]), "rowOrder": value([reference("a"), reference("b"), reference("c"), reference("d")])])
    #expect(menuBarItemsProperties(shown: shown, hidden: [], rowOrder: [reference("c")], moving: .shown(0), to: .row, before: nil, among: items)
        == ["shown": .array([.string("symbol")])], "Without a place, it takes the one the order gives it")
    #expect(menuBarItemsProperties(shown: shown, hidden: [], moving: .item(a), to: .row, before: nil, among: items).isEmpty)
}

@Test @MainActor func rowOrderIsReadCarriedAndReset() throws {
    let fixture = try ThemeGalleryFixture(#"""
    {"widgets":[{"id":"items","type":"menuBarItems","position":"right","rowOrder":[{"app":"com.example.c"},{"app":"com.example.a","item":"x"}]}]}
    """#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let widget = try #require(store.configuration?.widgets.first)
    #expect(widget.menuBarRowOrder == [reference("c"), reference("a", "x")])
    #expect(BarLink.carried(["id": .string("items"), "type": .string("menuBarItems"), "rowOrder": .array([])])?["rowOrder"] == .array([]))
    let editor = ConfigurationEditor(store: store)
    editor.reset(widget)
    #expect(editor.error == nil)
    #expect(store.configuration?.widgets.first?.menuBarRowOrder == [])
}

// MARK: The drag

@Test func aPressThatStaysPutClicks() {
    var drag = MenuBarRowDragStateMachine()
    #expect(drag.handle(.moved(distance: 50, slot: 1)) == [])
    #expect(drag.handle(.released) == [])
    #expect(drag.handle(.pressed(2)) == [])
    #expect(drag.handle(.moved(distance: 2, slot: 2)) == [])
    #expect(drag.handle(.released) == [.click(2)])
    #expect(drag.mode == .idle)
}

@Test func aDragMakesRoomOncePerSlotAndDrops() {
    var drag = MenuBarRowDragStateMachine()
    _ = drag.handle(.pressed(0))
    #expect(drag.handle(.moved(distance: 4, slot: 0)) == [.lift(0)])
    #expect(drag.handle(.moved(distance: 20, slot: 1)) == [.makeRoom(0, slot: 1)])
    #expect(drag.handle(.moved(distance: 22, slot: 1)) == [])
    #expect(drag.handle(.released) == [.drop(0, slot: 1)])
    _ = drag.handle(.pressed(0))
    #expect(drag.handle(.moved(distance: 40, slot: 2)) == [.lift(0), .makeRoom(0, slot: 2)])
    #expect(drag.handle(.moved(distance: 1, slot: 0)) == [.makeRoom(0, slot: 0)])
    #expect(drag.handle(.released) == [.putBack(0)])
}

@Test func aCancelledDragPutsTheIconBack() {
    var drag = MenuBarRowDragStateMachine()
    _ = drag.handle(.pressed(1))
    #expect(drag.handle(.cancelled) == [], "Nothing moved yet")
    _ = drag.handle(.pressed(1))
    _ = drag.handle(.moved(distance: 40, slot: 3))
    #expect(drag.handle(.cancelled) == [.putBack(1)])
    #expect(drag.handle(.released) == [], "The button comes up after Escape")
    _ = drag.handle(.pressed(1))
    _ = drag.handle(.moved(distance: 40, slot: 3))
    #expect(drag.handle(.pressed(0)) == [.putBack(1)])
    #expect(drag.mode == .pressed(0))
}

@MainActor private func row(_ items: [MenuBarItem], columns: Int? = nil, live: Bool = false) -> (MenuBarRowArrangement, SpringClock) {
    let clock = SpringClock(manual: true)
    let row = MenuBarRowArrangement(items, columns: columns, live: live, clock: clock)
    row.save = { row, position, index in
        (row.places(by: menuBarRowOrder([], row: row, moving: position, before: index, among: row)), nil)
    }
    return (row, clock)
}

@MainActor private func origins(_ row: MenuBarRowArrangement) -> [String: CGPoint] {
    Dictionary(uniqueKeysWithValues: row.tiles.map { ($0.item.entry.title, $0.origin) })
}

@Test @MainActor func neighborsMakeRoomBeforeTheIconArrives() {
    let (row, clock) = row([a, b, c, d])
    row.press(at: CGPoint(x: 14, y: 14))
    row.drag(to: CGPoint(x: 26, y: 14))
    #expect(row.isDragging)
    #expect(origins(row)["a"] == CGPoint(x: 12, y: 0), "The icon follows the pointer at once")
    clock.advance(1)
    #expect(origins(row)["b"]?.x == 28, "Less than halfway there")
    row.drag(to: CGPoint(x: 30, y: 14))
    clock.advance(1)
    #expect(origins(row) == ["a": CGPoint(x: 16, y: 0), "b": .zero, "c": CGPoint(x: 56, y: 0), "d": CGPoint(x: 84, y: 0)])
    #expect(clock.played == [.alignment])
    #expect(abs((row.tiles.first { $0.isDragged }?.scale ?? 0) - BarEditDragSourceView.lift) < 0.001)

    row.release()
    #expect(row.items.map(\.entry.title) == ["b", "a", "c", "d"])
    #expect(origins(row)["a"]?.x == 16, "It glides from where it was let go")
    clock.advance(2)
    #expect(origins(row)["a"] == CGPoint(x: 28, y: 0))
    #expect(row.tiles.allSatisfy { $0.scale == 1 && !$0.isDragged })
}

@Test @MainActor func anIconDraggedAcrossLinesTakesItsPlaceThere() {
    let (row, clock) = row([a, b, c, d], columns: 2)
    row.press(at: CGPoint(x: 14, y: 14))
    row.drag(to: CGPoint(x: 16, y: 40))
    clock.advance(1)
    #expect(origins(row) == ["a": CGPoint(x: 2, y: 26), "b": .zero, "c": CGPoint(x: 28, y: 0), "d": CGPoint(x: 28, y: 28)])
    row.release()
    #expect(row.items.map(\.entry.title) == ["b", "c", "a", "d"])
}

@Test @MainActor func escapePutsTheIconBackAndSavesNothing() {
    let (row, clock) = row([a, b, c])
    var saved = false
    row.save = { row, _, _ in saved = true; return (Array(row.indices), nil) }
    row.press(at: CGPoint(x: 14, y: 14))
    row.drag(to: CGPoint(x: 70, y: 14))
    row.cancel()
    row.drag(to: CGPoint(x: 90, y: 14))
    row.release()
    clock.advance(2)
    #expect(!saved)
    #expect(origins(row) == ["a": .zero, "b": CGPoint(x: 28, y: 0), "c": CGPoint(x: 56, y: 0)])
}

@Test @MainActor func theRowsEdgesPushBack() throws {
    let (row, _) = row([a, b, c])
    row.press(at: CGPoint(x: 14, y: 14))
    row.drag(to: CGPoint(x: -400, y: 300))
    let origin = try #require(origins(row)["a"])
    #expect(origin.x < 0 && origin.x > -MenuBarItemsRow.padding)
    #expect(origin.y > 0 && origin.y < MenuBarItemsRow.padding)
}

@Test @MainActor func anIconCaughtMidGlideStaysUnderThePointer() throws {
    let (row, clock) = row([a, b, c, d])
    row.move(0, before: 4)
    clock.advance(0.05)
    let gliding = try #require(origins(row)["a"])
    #expect(gliding.x > 0 && gliding.x < 84)
    // Over the icon where it shows now, which is on top of the ones it passes and not yet at its place.
    let pointer = CGPoint(x: gliding.x + 5, y: 14)
    row.press(at: pointer)
    clock.advance(0.05)
    #expect(origins(row)["a"] == gliding, "It holds still under the pointer")
    row.drag(to: CGPoint(x: pointer.x + 10, y: 14))
    #expect(row.tiles.first { $0.isDragged }?.item.entry.title == "a")
    #expect(abs((origins(row)["a"]?.x ?? 0) - (gliding.x + 10)) < 0.001)
}

@Test(arguments: [true, false]) @MainActor func anIconCaughtMidGlideGoesOnWhenItIsntDragged(clicked: Bool) throws {
    let (row, clock) = row([a, b, c, d])
    row.move(0, before: 4)
    clock.advance(0.05)
    let gliding = try #require(origins(row)["a"])
    row.press(at: CGPoint(x: gliding.x + 5, y: 14))
    clock.advance(0.05)
    if clicked { row.release() } else { row.cancel() }
    clock.advance(2)
    #expect(origins(row)["a"] == CGPoint(x: 84, y: 0))
}

@Test @MainActor func aPopupThatMovesAsItWidensLeavesTheIconUnderThePointer() throws {
    let (row, clock) = row([item("a", width: 30), item("b", width: 60), item("c", width: 40), item("d", width: 34)], columns: 2, live: true)
    // At the screen's edge, the popup moves left by what it grows.
    var width = 90.0
    row.widen = { next in
        defer { width = max(width, next) }
        return min(0, width - next)
    }
    row.press(at: CGPoint(x: 10, y: 14))
    row.drag(to: CGPoint(x: 40, y: 30))
    #expect(width == 100)
    #expect(try #require(origins(row)["a"]) == CGPoint(x: 40, y: 16), "30 points right of its place, in a row that is 10 further left")
    clock.advance(0.01)
    // The next event already counts from where the row is now.
    row.drag(to: CGPoint(x: 51, y: 30))
    #expect(try #require(origins(row)["a"]) == CGPoint(x: 41, y: 16))
}

@Test @MainActor func aLiftedIconTakesAPressOnItsWholeImage() {
    let (row, clock) = row([a, b, c])
    row.press(at: CGPoint(x: 14, y: 14))
    row.drag(to: CGPoint(x: 42, y: 14))
    clock.advance(1)
    // The lifted icon reaches past its place, over the one after it.
    let edge = CGPoint(x: 56.3, y: 14)
    #expect(row.tile(at: edge) == 0)
    row.release()
    clock.advance(2)
    #expect(row.tile(at: edge) == 2)
}

@Test @MainActor func reducedMotionFadesTheIconsThatMoved() {
    let (row, clock) = row([a, b, c])
    clock.reduceMotion = true
    row.press(at: CGPoint(x: 14, y: 14))
    row.drag(to: CGPoint(x: 42, y: 14))
    #expect(origins(row)["b"] == .zero)
    let opacity = Dictionary(uniqueKeysWithValues: row.tiles.map { ($0.item.entry.title, $0.opacity) })
    #expect(opacity["b"]! < 1 && opacity["a"] == 1 && opacity["c"] == 1)
    clock.advance(2)
    #expect(row.tiles.allSatisfy { $0.opacity == 1 })
}

@Test @MainActor func aLineThatGrowsWidensTheRow() {
    let (row, _) = row([item("a", width: 30), item("b", width: 60), item("c", width: 40), item("d", width: 34)], columns: 2, live: true)
    var widths: [Double] = []
    row.widen = { widths.append($0); return 0 }
    row.move(0, before: 3)
    #expect(widths == [100])
    #expect(row.size == CGSize(width: 100, height: 56))
}

@Test @MainActor func commandDragsAreTheRowsAndOtherClicksAreNot() throws {
    func press(_ modifiers: NSEvent.ModifierFlags, _ type: NSEvent.EventType = .leftMouseDown) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    #expect(MenuBarRowDragView.takes(try press(.command)))
    #expect(MenuBarRowDragView.takes(try press([.command, .option])))
    #expect(!MenuBarRowDragView.takes(try press([])))
    #expect(!MenuBarRowDragView.takes(try press([.command, .control])))
    #expect(!MenuBarRowDragView.takes(try press(.command, .rightMouseDown)))
}

// MARK: The popup

@MainActor private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
}

/// A bar with a Menu bar items widget whose row lists `a`, `b` and `c`, and that row's popup.
@MainActor private final class RowPopup {
    let fixture: ThemeGalleryFixture
    let store: BarStore
    let bar: OffscreenBar
    /// The shared clock's motion depends on the bars of the tests running alongside.
    let clock = SpringClock(manual: true)
    weak var arrangement: MenuBarRowArrangement?
    private(set) var presented: PopupPanel?

    init(_ configuration: String = #"{"bar":{"motion":"none"},"widgets":[{"id":"items","type":"menuBarItems","position":"right"}]}"#,
         files: [String: String] = [:], release: String? = nil) throws {
        let fixture = try ThemeGalleryFixture(configuration)
        for (name, text) in files { try fixture.write(text, to: fixture.directory.appending(path: name)) }
        var present: (PopupPanel) -> Void = { _ in }
        let store = BarStore(configurationURL: fixture.url, popup: WidgetPopup(present: { panel, _ in present(panel) }),
                             themesDirectory: fixture.themes, release: release)
        store.configurationStore.reloadConfiguration()
        bar = OffscreenBar(configuration: try #require(store.configuration), display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil),
                           width: 600, sharedStore: store)
        store.appMenu.showSampleMenuBarItems([a, b, c])
        self.fixture = fixture
        self.store = store
        present = { [weak self] in self?.presented = $0 }
    }

    var order: [MenuBarItemReference]? { store.configuration?.widgets.first?.menuBarRowOrder }

    func savedOrder() throws -> ConfigurationValue? {
        guard case let .array(widgets) = try fixture.document()["widgets"], case let .object(widget) = widgets.first else { return nil }
        return widget["rowOrder"]
    }

    func open() async throws -> MenuBarRowDragView {
        await bar.settle()
        let widget = try #require(store.configuration?.widgets.first)
        let anchor = try #require(bar.anchors("items").first)
        let row = MenuBarRowArrangement(store.appMenu.menuBarItems.arranged(by: widget.menuBarRowOrder), columns: nil, live: false, clock: clock)
        arrangement = row
        let popup = PopupConfiguration(style: WidgetStyle(), layout: PopupBlock(content: .menuBarItems(row, mirror: nil)))
        store.popup.toggle(popup, widget: widget, defaults: WidgetStyle(), store: store, anchor: anchor)
        let content = try #require(presented?.contentView)
        try await awaitCondition {
            content.layoutSubtreeIfNeeded()
            return find(MenuBarRowDragView.self, in: content)?.bounds.isEmpty == false
        }
        await bar.settle()
        return try #require(find(MenuBarRowDragView.self, in: content))
    }

    func drag(_ view: MenuBarRowDragView, from start: Double, to end: Double) throws {
        func send(_ type: NSEvent.EventType, _ x: Double) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: x, y: 14), to: nil), modifierFlags: .command,
                                            timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0,
                                            clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try send(.leftMouseDown, start))
        view.mouseDragged(with: try send(.leftMouseDragged, end))
        view.mouseUp(with: try send(.leftMouseUp, end))
    }

    func forgetPanel() { presented = nil }

    func close() {
        presented = nil
        bar.close()
        store.stop()
        fixture.close()
    }
}

@Test @MainActor func aDragInThePopupSavesTheOrderAndLeavesItOpen() async throws {
    let row = try RowPopup()
    defer { row.close() }
    let order = [reference("c"), reference("b"), reference("a")]
    // A function of its own, so nothing here keeps the row once the popup closes.
    func dragTwice() async throws {
        let view = try await row.open()
        try row.drag(view, from: 14, to: 70)
        #expect(row.order == [reference("b"), reference("c"), reference("a")])
        #expect(row.store.popup.isOpen)
        row.clock.advance(2)
        // The second drag starts from the first one's order, though the popup opened before either.
        try row.drag(view, from: 14, to: 42)
        #expect(row.order == order)
        #expect(row.arrangement?.items.map(\.entry.title) == ["c", "b", "a"])
    }
    try await dragTwice()
    try row.store.customizationHistory.flush()
    #expect(try row.savedOrder() == .array(order.map(\.configurationValue)))
    #expect(row.store.popup.isOpen, "Writing the file changes nothing the popup shows")
    #expect(!row.store.popup.staysOpen)

    try row.store.customizationHistory.change(ConfigurationEdit(action: .set, id: "items", properties: ["columns": .number(2)]))
    #expect(!row.store.popup.isOpen, "Any other change closes it")
    row.forgetPanel()
    try await awaitCondition { row.arrangement == nil }
}

@Test @MainActor func aReleaseThatStampsTheFileLeavesThePopupOpen() async throws {
    let row = try RowPopup(release: "0.10.0")
    defer { row.close() }
    try row.drag(try await row.open(), from: 14, to: 70)
    try row.store.customizationHistory.flush()
    #expect(try row.fixture.document()["$schema"] != nil)
    #expect(row.store.popup.isOpen)
}

@Test @MainActor func aWidgetFromAnotherFileKeepsItsRowOpenToo() async throws {
    let row = try RowPopup(#"{"bar":{"motion":"none"},"includes":["items.json"]}"#,
                           files: ["items.json": #"{"widgets":[{"id":"items","type":"menuBarItems","position":"right"}]}"#])
    defer { row.close() }
    try row.drag(try await row.open(), from: 14, to: 70)
    #expect(row.order == [reference("b"), reference("c"), reference("a")])
    #expect(row.store.popup.isOpen)
}

@Test(arguments: [#""columns":2"#, #""environment":{"rowOrder":"1"}"#])
@MainActor func aDropThatBringsInAnotherChangeClosesThePopup(change: String) async throws {
    let row = try RowPopup()
    defer { row.close() }
    let view = try await row.open()
    // The bar hasn't read this yet when the drop saves over it.
    try row.fixture.write(#"{"bar":{"motion":"none"},"widgets":[{"id":"items","type":"menuBarItems","position":"right",\#(change)}]}"#, to: row.fixture.url)
    try row.drag(view, from: 14, to: 70)
    #expect(row.order == [reference("b"), reference("c"), reference("a")])
    #expect(!row.store.popup.isOpen, "The row it shows is no longer the one in the configuration")
}

@Test(arguments: [
    (#""widgetOverrides":{"items":{"rowOrder":[{"app":"com.example.c"}]}}"#, "Another setting in config.json sets this row’s order."),
    (#""profiles":[{"name":"Desk","configuration":{"widgetOverrides":{"items":{"rowOrder":[{"app":"com.example.c"}]}}},"when":{}}]"#,
     "The profile “Desk” in config.json sets this row’s order."),
])
@MainActor func aRowWhoseOrderIsSetElsewhereKeepsItAndSaysSo(layer: String, warning: String) async throws {
    let row = try RowPopup(#"{"bar":{"motion":"none"},"widgets":[{"id":"items","type":"menuBarItems","position":"right"}],\#(layer)}"#)
    defer { row.close() }
    let view = try await row.open()
    let panel = try #require(row.presented)
    let height = panel.frame.height
    try row.drag(view, from: 14, to: 70)
    #expect(row.arrangement?.items.map(\.entry.title) == ["c", "a", "b"], "The row shows the order it opens with")
    #expect(row.arrangement?.warning == "\(warning) Change it there.")
    #expect(row.store.widgetScripts.actionErrors.isEmpty, "The warning goes with the popup")
    let widget = try #require(row.store.configuration?.widgets.first)
    #expect(ConfigurationEditor(store: row.store).rowOrderWarning(for: widget) == "\(warning) Change it there.", "Settings says so too")
    // The popup grows to show the warning under the row.
    try await awaitCondition {
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel.frame.height > height
    }
}

@Test @MainActor func settingsSaysWhenAScreensOwnThemeBringsInAnotherOrder() throws {
    let row = try RowPopup(#"""
    {"screens":{"monitor":{"theme":{"id":"nord"}}},
     "widgets":[{"id":"items","type":"menuBarItems","position":"right","rowOrder":[{"app":"com.example.b"}]}],
     "profiles":[{"name":"Nord","when":{"theme":"nord"},
                  "configuration":{"widgetOverrides":{"items":{"rowOrder":[{"app":"com.example.c"}]}}}}]}
    """#)
    defer { row.close() }
    let editor = ConfigurationEditor(store: row.store), configuration = try #require(row.store.configuration)
    let monitor = try #require(configuration.onScreen(.monitor).widgets.first)
    #expect(monitor.menuBarRowOrder == [reference("c")])
    #expect(editor.rowOrderWarning(for: monitor) == "Another setting, such as a profile, sets this row’s order here. Change it there.")
    #expect(editor.rowOrderWarning(for: try #require(configuration.onScreen(.laptop).widgets.first)) == nil)
}

@Test @MainActor func aDropThatCantBeSavedSaysSoAndLeavesTheRowAsItWas() async throws {
    let row = try RowPopup()
    defer { row.close() }
    let view = try await row.open()
    let path = row.fixture.url.path
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
    try row.drag(view, from: 14, to: 70)
    #expect(row.store.widgetScripts.actionErrors["items"] == "The configuration file is read-only. Allow writing to it and try again.")
    #expect(row.arrangement?.items.map(\.entry.title) == ["a", "b", "c"])
    #expect(row.order == [])
    #expect(row.store.popup.isOpen)
}

@Test @MainActor func anItemPutInTheRowJoinsTheOrderThere() throws {
    let row = try RowPopup(#"""
    {"widgets":[{"id":"items","type":"menuBarItems","position":"right","hidden":[{"app":"com.example.a"}],
                 "rowOrder":[{"app":"com.example.c"},{"app":"com.example.b"}]}]}
    """#)
    defer { row.close() }
    let widget = try #require(row.store.configuration?.widgets.first)
    #expect(ConfigurationEditor(store: row.store).rowOrderWarning(for: widget) == nil)
    row.store.widgetScripts.move(.hidden(0), to: .row, before: 1, in: widget)
    #expect(row.order == [reference("c"), reference("a"), reference("b")])
}

@Test @MainActor func anAppThatQuitsWhileItsRowIsOpenKeepsAPlaceForEachItem() async throws {
    let wifi = item("Wi-Fi", app: "center", identifier: "wifi"), sound = item("Sound", app: "center", identifier: "sound")
    let row = try RowPopup()
    defer { row.close() }
    row.store.appMenu.showSampleMenuBarItems([wifi, sound, a])
    let view = try await row.open()
    row.store.appMenu.showSampleMenuBarItems([a])
    try row.drag(view, from: 70, to: 42)
    #expect(row.arrangement?.items.map(\.entry.title) == ["Wi-Fi", "a", "Sound"])
    #expect([wifi, sound, a].arranged(by: row.order ?? []).map(\.entry.title) == ["Wi-Fi", "a", "Sound"], "Also once it launches again")
}
