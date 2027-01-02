import SwiftUI

/// The icons of the items in the macOS menu bar. Hold ⌘ and drag one to rearrange them.
struct MenuBarItemsRow: View {
    nonisolated static let itemSize: Double = 28
    static let padding: Double = 5

    let arrangement: MenuBarRowArrangement
    let mirror: MenuBarItemMirror?
    let appearance: WidgetAppearance
    let openAnchor: ObjectIdentifier?
    let open: (AXUIElement?, NSView) -> Void
    let hover: (String, NSView, Bool) -> Void
    let press: (AppMenuEntry) -> Void
    /// Right-clicks an item in the macOS menu bar, on an Option-right-click: a plain one opens the commands that place it.
    let rightClick: (AppMenuEntry) -> Void
    let place: (MenuBarItem, MenuBarItemPlacement) -> Void
    /// Saves a new order, as `MenuBarRowArrangement.save` does.
    let rearrange: ([MenuBarItem], Int, Int) -> (places: [Int], warning: String?)
    /// Makes the popup wide enough for lines of this width, as `MenuBarRowArrangement.widen` does.
    let widen: (Double) -> Double
    @Environment(\.popupNavigation) private var navigation

    /// Splits `items` into lines of at most `columns` items in order, or one line when `columns` is nil or `<= 0`.
    static func lines<T>(for items: [T], columns: Int?) -> [[T]] {
        guard !items.isEmpty else { return [] }
        guard let columns, columns > 0 else { return [items] }
        return stride(from: 0, to: items.count, by: columns).map { Array(items[$0..<min($0 + columns, items.count)]) }
    }

    /// Where items of `widths` go, in order, each line from the row's leading edge.
    static func slots(widths: [Double], columns: Int?) -> [CGRect] {
        lines(for: widths, columns: columns).enumerated().flatMap { line, widths in
            var x = 0.0
            return widths.map { width in
                defer { x += width }
                return CGRect(x: x, y: Double(line) * itemSize, width: width, height: itemSize)
            }
        }
    }

    /// Popup width in points for items of `itemWidths` wrapped at `columns`, including horizontal padding on both sides.
    static func popupWidth(itemWidths: [Double], columns: Int?) -> Double {
        (slots(widths: itemWidths, columns: columns).map(\.maxX).max() ?? 0) + padding * 2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.padding) {
            row
            if let warning = arrangement.warning {
                Text(warning).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Self.padding)
            }
        }
        // As wide as the popup, which clips to its content: a line can grow past the others while an icon is dragged.
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: connect)
    }

    private var row: some View {
        let size = arrangement.size
        return ZStack(alignment: .topLeading) {
            ForEach(Array(arrangement.tiles.enumerated()), id: \.element.id) { position, tile in
                let item = tile.item
                let entry = item.entry
                MenuBarItemButton(tile: tile, live: mirror?.images[item.key], appearance: appearance, openAnchor: openAnchor) {
                    click(tile)
                } hover: { inside in
                    guard !arrangement.isDragging else { return }
                    if inside, openAnchor != nil, openAnchor != ObjectIdentifier(tile.anchor) {
                        if item.opensOnHover, !entry.hasSubmenu { press(entry.clicked(in: tile.anchor)) } else { open(entry.hasSubmenu ? entry.element : nil, tile.anchor) }
                    }
                    hover(entry.title, tile.anchor, inside)
                }
                .overlay { RightClickCapture(modifiers: .option) { rightClick(entry.clicked(in: tile.anchor)) } }
                .contextMenu {
                    MenuBarItemCommands(source: .item(item), position: position, count: arrangement.tiles.count, isSymbol: false) { placement, index in
                        if placement == .row, let index { arrangement.move(position, before: index) } else { place(item, placement) }
                    }
                }
                .modifier(MenuBarRowTilePlace(tile: tile))
                .zIndex(arrangement.front === tile ? 1 : 0)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .overlay { MenuBarRowDragCapture(arrangement: arrangement) }
    }

    private func click(_ tile: MenuBarRowArrangement.Tile) { Self.click(tile, open: open, press: press) }

    private static func click(_ tile: MenuBarRowArrangement.Tile, open: (AXUIElement?, NSView) -> Void, press: (AppMenuEntry) -> Void) {
        let entry = tile.item.entry
        if entry.hasSubmenu { open(entry.element, tile.anchor) } else { press(entry.clicked(in: tile.anchor)) }
    }

    /// Gives the arrangement what its drags call. None of it may hold this view or the popup's: both hold the arrangement.
    private func connect() {
        arrangement.click = { [open, press] in Self.click($0, open: open, press: press) }
        arrangement.pickedUp = { [open] in open(nil, $0.anchor) }
        arrangement.save = rearrange
        arrangement.widen = widen
        // Escape puts a dragged icon back, and closes the popup only without one.
        navigation?.cancel = { [weak arrangement] in
            guard let arrangement, arrangement.isDragging else { return false }
            arrangement.cancel()
            return true
        }
    }
}

/// Puts an icon where its springs have it, so only the icons that move redraw.
private struct MenuBarRowTilePlace: ViewModifier {
    let tile: MenuBarRowArrangement.Tile

    func body(content: Content) -> some View {
        content.scaleEffect(tile.scale).opacity(tile.opacity).offset(x: tile.origin.x, y: tile.origin.y)
    }
}

private struct MenuBarItemButton: View {
    let tile: MenuBarRowArrangement.Tile
    let live: MenuBarItemImage?
    let appearance: WidgetAppearance
    let openAnchor: ObjectIdentifier?
    let click: () -> Void
    let hover: (Bool) -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        let entry = tile.item.entry
        let highlighted = hovered || tile.isDragged || openAnchor == ObjectIdentifier(tile.anchor)
        Button(action: click) {
            Group {
                if let live {
                    Image(nsImage: live.image).foregroundStyle(appearance.foreground)
                } else {
                    Image(nsImage: entry.icon!).resizable().scaledToFit().frame(width: 18, height: 18)
                        .styledAppIcon(entry.icon!.isTemplate ? .color : appearance.appIcons, image: entry.icon!, palette: appearance.appIconColors,
                                   color: appearance.foreground)
                }
            }
            .frame(width: tile.width, height: MenuBarItemsRow.itemSize)
            .background(highlighted ? appearance.hoverBackground : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: max(appearance.cornerRadius - 4, 0)))
            .overlay { if focused { FocusRingShape(shape: RoundedRectangle(cornerRadius: max(appearance.cornerRadius - 4, 0)), outset: 0) } }
            .background(MenuAnchor(view: tile.anchor))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .accessibilityLabel(entry.title)
        .onHover { inside in
            hovered = inside
            hover(inside)
        }
    }
}

/// Takes ⌘-presses on the row's icons. A SwiftUI drag misses the click that gives a popup opened on hover the keyboard.
private struct MenuBarRowDragCapture: NSViewRepresentable {
    let arrangement: MenuBarRowArrangement

    func makeNSView(context: Context) -> MenuBarRowDragView { MenuBarRowDragView(arrangement: arrangement) }
    func updateNSView(_ nsView: MenuBarRowDragView, context: Context) {}
}

final class MenuBarRowDragView: NSView {
    private let arrangement: MenuBarRowArrangement

    init(arrangement: MenuBarRowArrangement) {
        self.arrangement = arrangement
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("MenuBarRowDragView is created programmatically.") }

    /// Whether `event` starts a drag, or a click with ⌘ held. A Control-click opens the item's commands.
    static func takes(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDown && event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.control)
    }

    // Only a ⌘-press on an icon stops here; every other event goes on to the SwiftUI views beneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp?.currentEvent, Self.takes(event), super.hitTest(point) != nil,
              arrangement.tile(at: convert(point, from: superview)) != nil else { return nil }
        return self
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) { arrangement.press(at: point(event)) }
    override func mouseDragged(with event: NSEvent) { arrangement.drag(to: point(event)) }
    override func mouseUp(with event: NSEvent) { arrangement.release() }
}
