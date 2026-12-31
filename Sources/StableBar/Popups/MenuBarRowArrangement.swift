import AppKit
import Observation

/// The icons of the open Menu bar items row, in their order, and where each is while a ⌘-drag rearranges them.
@MainActor @Observable
final class MenuBarRowArrangement {
    /// An icon of the row and the springs that carry it.
    @MainActor @Observable
    final class Tile: Identifiable {
        let item: MenuBarItem
        let width: Double
        /// What the item's menu and tooltip hang from.
        let anchor = NSView()
        fileprivate(set) var isDragged = false
        fileprivate let x: Spring
        fileprivate let y: Spring
        fileprivate let lifted: Spring
        fileprivate let shown: Spring

        fileprivate init(_ item: MenuBarItem, width: Double, clock: SpringClock) {
            self.item = item
            self.width = width
            x = Spring(0, role: .lead, epsilon: 0.1, clock: clock)
            y = Spring(0, role: .lead, epsilon: 0.1, clock: clock)
            lifted = Spring(0, role: .press, epsilon: 0.01, clock: clock)
            shown = Spring(1, role: .lead, epsilon: 0.01, clock: clock, fades: true)
        }

        /// The icon's top left corner, from the row's.
        var origin: CGPoint { CGPoint(x: x.value, y: y.value) }
        var scale: Double { 1 + (BarEditDragSourceView.lift - 1) * lifted.value }
        var opacity: Double { shown.value }
    }

    private(set) var tiles: [Tile]
    /// The icon last picked up, which stays above the others while it glides into place.
    private(set) var front: Tile?
    /// Why the row didn't take the last order it was given.
    private(set) var warning: String?
    let columns: Int?
    @ObservationIgnored private let clock: SpringClock
    @ObservationIgnored private var drag = MenuBarRowDragStateMachine()
    @ObservationIgnored private var grip = Grip()

    /// Clicks an icon with ⌘ held.
    @ObservationIgnored var click: (Tile) -> Void = { _ in }
    /// Runs as an icon is picked up, to close what hangs from the row.
    @ObservationIgnored var pickedUp: (Tile) -> Void = { _ in }
    /// Saves the row with the item at the first index moved before the one at the second, and gives the places in the row
    /// its items now come from, and `warning`.
    @ObservationIgnored var save: ([MenuBarItem], Int, Int) -> (places: [Int], warning: String?) = { row, _, _ in (Array(row.indices), nil) }
    /// Makes room for lines as wide as given, and says how far right that moved the row, less than 0 when it went left.
    @ObservationIgnored var widen: (Double) -> Double = { _ in 0 }

    /// How the pointer holds the pressed icon.
    private struct Grip {
        var start = CGPoint.zero
        /// From the icon's corner to the pointer.
        var hold = CGSize.zero
        var speed: (x: PointerVelocity, y: PointerVelocity)?
        /// How far right the row moved under the pointer since the pointer's last event.
        var moved = 0.0
        /// Where the icon goes in each place of the row.
        var slots: [CGRect] = []
    }

    /// With `live` items, each is as wide as in the menu bar.
    init(_ items: [MenuBarItem], columns: Int?, live: Bool, clock: SpringClock = .shared) {
        self.columns = columns
        self.clock = clock
        tiles = items.map { Tile($0, width: live ? $0.width : MenuBarItemsRow.itemSize, clock: clock) }
        for (tile, slot) in zip(tiles, slots(of: tiles)) {
            tile.x.jump(slot.minX)
            tile.y.jump(slot.minY)
        }
    }

    var items: [MenuBarItem] { tiles.map(\.item) }

    var isDragging: Bool {
        if case .dragging = drag.mode { true } else { false }
    }

    /// How large the row is at rest.
    var size: CGSize {
        slots(of: tiles).reduce(CGRect.zero) { $0.union($1) }.size
    }

    private func slots(of tiles: [Tile]) -> [CGRect] {
        MenuBarItemsRow.slots(widths: tiles.map(\.width), columns: columns)
    }

    /// The icon that shows at `point`, the one on top first, or whose place is there while it glides toward it.
    func tile(at point: CGPoint) -> Int? {
        let shown = tiles.indices.filter { position in
            let tile = tiles[position], growth = (tile.scale - 1) / 2
            return CGRect(origin: tile.origin, size: CGSize(width: tile.width, height: MenuBarItemsRow.itemSize))
                .insetBy(dx: -tile.width * growth, dy: -MenuBarItemsRow.itemSize * growth).contains(point)
        }
        return shown.first { tiles[$0] === front } ?? shown.last ?? slots(of: tiles).firstIndex { $0.contains(point) }
    }

    func press(at point: CGPoint) {
        cancel()
        guard let position = tile(at: point) else { return }
        let tile = tiles[position]
        // An icon still gliding stops and is held where it is, not where it's going.
        tile.x.jump(tile.x.value)
        tile.y.jump(tile.y.value)
        grip = Grip(start: point, hold: CGSize(width: point.x - tile.x.value, height: point.y - tile.y.value),
                    speed: (PointerVelocity(clock: clock), PointerVelocity(clock: clock)),
                    slots: tiles.indices.map { slots(of: moving(position, to: $0))[$0] })
        send(.pressed(position))
    }

    func drag(to point: CGPoint) {
        guard let tile = heldTile else { return }
        grip.speed?.x.push(point.x)
        grip.speed?.y.push(point.y)
        let origin = CGPoint(x: point.x - grip.hold.width, y: point.y - grip.hold.height)
        // The place nearest to the icon, so its neighbors make room once it's halfway to theirs.
        let distances = grip.slots.map { hypot($0.minX - origin.x, $0.minY - origin.y) }
        let nearest = distances.indices.min { distances[$0] < distances[$1] }!
        grip.moved = 0
        send(.moved(distance: hypot(point.x - grip.start.x, point.y - grip.start.y), slot: nearest))
        guard tile.isDragged else { return }
        // Making room can widen the popup, which moves the row to stay on screen, and `point` is from before that.
        let moved = grip.moved
        if moved != 0 { grip.speed?.x.reset(point.x - moved) }
        tile.x.jump(Self.held(origin.x - moved, within: grip.slots.map { Double($0.minX) }.max() ?? 0))
        tile.y.jump(Self.held(origin.y, within: grip.slots.map { Double($0.minY) }.max() ?? 0))
    }

    func release() { send(.released) }

    func cancel() {
        guard heldTile != nil else { return }
        send(.cancelled)
        settle(tiles)
    }

    /// Moves the icon at `position` before the one at `index`, as its commands do.
    func move(_ position: Int, before index: Int) {
        cancel()
        front = tiles[position]
        rearrange(position, before: index)
    }

    private var heldTile: Tile? {
        switch drag.mode {
        case .idle: nil
        case let .pressed(position), let .dragging(position, _): tiles[position]
        }
    }

    /// Past the row's edge the icon gives less and less, up to the space around the row.
    private static func held(_ value: Double, within limit: Double) -> Double {
        let inside = min(max(value, 0), limit)
        return inside + rubberBand(value - inside, limit: MenuBarItemsRow.padding)
    }

    private func send(_ event: MenuBarRowDragStateMachine.Event) {
        for effect in drag.handle(event) {
            switch effect {
            case let .click(position):
                // The press stopped an icon that was still gliding.
                settle(tiles)
                click(tiles[position])
            case let .lift(position):
                front = tiles[position]
                tiles[position].isDragged = true
                tiles[position].lifted.to(1)
                pickedUp(tiles[position])
            case let .makeRoom(position, slot):
                Haptic.detent(clock)
                settle(moving(position, to: slot), except: tiles[position])
            case let .drop(position, slot):
                letGo(position)
                rearrange(position, before: slot < position ? slot : slot + 1)
            case let .putBack(position):
                letGo(position)
                settle(tiles)
            }
        }
    }

    private func letGo(_ position: Int) {
        tiles[position].isDragged = false
        tiles[position].lifted.to(0)
        tiles[position].x.kick(grip.speed?.x.value ?? 0)
        tiles[position].y.kick(grip.speed?.y.value ?? 0)
    }

    private func rearrange(_ position: Int, before index: Int) {
        let saved = save(items, position, index)
        if warning != saved.warning { warning = saved.warning }
        tiles = saved.places.map { tiles[$0] }
        settle(tiles)
    }

    private func moving(_ position: Int, to slot: Int) -> [Tile] {
        var next = tiles
        next.insert(next.remove(at: position), at: slot)
        return next
    }

    /// Sends each icon to its place among `tiles`. With motion reduced it's there at once, and fades in to say it moved.
    private func settle(_ tiles: [Tile], except held: Tile? = nil) {
        let slots = slots(of: tiles)
        grip.moved += widen(slots.map { Double($0.maxX) }.max() ?? 0)
        for (tile, slot) in zip(tiles, slots) where tile !== held && (tile.x.target != slot.minX || tile.y.target != slot.minY) {
            if clock.feel.reduced {
                tile.shown.jump(0.3)
                tile.shown.to(1)
            }
            tile.x.to(slot.minX)
            tile.y.to(slot.minY)
        }
    }
}
