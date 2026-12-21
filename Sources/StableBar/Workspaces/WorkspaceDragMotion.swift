import CoreGraphics
import Foundation

/// How a dragged workspace icon moves, like an icon dragged out of the Dock: it lifts, stretches toward the pointer
/// until it tears free with a tick, then rides with the pointer while the cells it nears reach for it. Dropped on a
/// cell, it glides into the room that cell made and waits there until the window manager has moved its windows;
/// otherwise it glides back home. Points are in screen coordinates.
struct WorkspaceDragMotion: StateMachine, Equatable {
    struct Spring: Equatable, Sendable {
        let response: Double
        let damping: Double
    }

    /// The carried icon's size in points, as big as a docked app's while it's dragged.
    static let lifted = 34.0
    /// How much an app's icon of `size` grows as it lifts, to `lifted` points across unless it's bigger already.
    static func liftScale(for size: CGSize) -> Double { max(lifted / max(min(size.width, size.height), 1), 1) }
    /// How much a snapshot of the bar grows when lifted, before it blurs.
    static let snapshotLift = 1.15
    /// How far the pointer pulls before the icon tears free of its cell.
    static let tear = 16.0
    /// The most the icon stretches toward the pointer before it tears free.
    static let give = 9.0
    /// How far from a cell the pointer is when the cell starts to react.
    static let reach = 44.0
    /// The catch-up after tearing free.
    static let snap = Spring(response: 0.24, damping: 0.72)
    /// Setting down, into a cell or back home.
    static let glide = Spring(response: 0.38, damping: 0.8)
    /// A tile from a preview minimizing into its app's icon, or growing back, as the pointer goes.
    static let minimize = Spring(response: 0.3, damping: 0.86)
    /// How near a tile's still comes to a cell, with Reduce Motion, before it swaps for its app's icon.
    static let clearance = 12.0

    /// A workspace cell as the pointer passes it, and whether it takes the dragged windows.
    struct Cell: Equatable {
        let workspace: String
        let frame: CGRect
        let accepts: Bool
    }

    /// A gap a cell opens for the icon, `amount` of the way from closed (0) to open (1).
    struct Room: Equatable {
        let workspace: String
        let amount: Double
    }

    /// Where the icon rests on the bar and where the pointer took hold of it.
    struct Grip: Equatable {
        var home: CGRect
        let grab: CGPoint
    }

    enum Phase: Equatable {
        case idle
        /// Still held by its cell: the icon stretches toward the pointer.
        case held(Grip)
        case carried(Grip)
        /// Dropped on `workspace`. It lands once the icon has `settled` into its slot and the window manager has `moved`
        /// the windows, whichever comes last, so the bar's own icon never shows beside the one still gliding in.
        case landing(Grip, workspace: String, settled: Bool, moved: Bool)
        case returning(Grip)
    }

    enum Event: Equatable {
        /// `crisp` tells whether the icon stays sharp at any size, as an app's own icon does; a snapshot of the bar, such
        /// as a text glyph, only lifts a little. A tile from a preview `minimizes` into its app's icon over the bar.
        case began(home: CGRect, pointer: CGPoint, crisp: Bool, minimizes: Bool = false)
        case moved(pointer: CGPoint, cells: [Cell])
        case dropped(workspace: String, slot: CGRect)
        /// The drag ended without a drop, as on Escape or a release outside every cell. `home` is where the icon's slot
        /// is now, when it can still be found.
        case ended(home: CGRect?)
        /// The window manager answered the drop; `landed` tells whether the windows are in the cell they were dropped on.
        case moveFinished(landed: Bool, home: CGRect?)
        /// The glide the last `settle` started came to rest.
        case settled
    }

    enum Effect: Equatable {
        /// Shows the icon over its home slot and lifts it to `scale` times its size there.
        case lift(home: CGRect, scale: Double)
        /// A haptic tick, where the Mac gives one.
        case tick
        /// Puts the icon's center at `center` at once. A `lag` starts it that far back, then springs it to the center.
        case move(center: CGPoint, lag: CGVector?)
        /// Glides the icon into `frame` at its size on the bar.
        case settle(CGRect)
        /// Fades the icon out where it is; the bar's own icon shows in its place.
        case fadeOut
        /// Takes the icon away once the bar draws its own in the same place, as when it has settled there.
        case hide
    }

    /// Swaps movement for fades: the icon follows the pointer without stretching, and fades instead of gliding.
    let reduceMotion: Bool
    private(set) var phase = Phase.idle
    /// How near the pointer is to each cell that takes the windows, from just inside `reach` (near 0) to over it (1).
    private(set) var nearness: [String: Double] = [:]
    /// Where the cells that take the windows were when the pointer last moved; several widgets can show one workspace.
    private var frames: [String: [CGRect]] = [:]
    /// A gap before the icon's slot stays open while the icon glides home, or the slot would slide away under it.
    private var kept: Room?
    /// How far a tile from a preview has minimized into its app's icon, from its still (0) to the icon (1): as far as the
    /// pointer has gone from where it took hold of the tile to the nearest cell, so the still never covers the cells.
    /// With Reduce Motion, it swaps from one to the other just before the still would reach a cell.
    private(set) var minimized = 0.0
    private var minimizes = false

    init(reduceMotion: Bool = false) {
        self.reduceMotion = reduceMotion
    }

    /// While the icon is off the bar, its own slot stays empty, holding its place.
    var hidesHome: Bool { phase != .idle }

    /// Still held by its cell, the icon can't be dropped anywhere.
    var acceptsDrops: Bool {
        if case .held = phase { false } else { true }
    }

    /// The cell that opens a gap for the icon, and how far.
    var room: Room? {
        if case .returning = phase { return kept }
        guard !reduceMotion, let nearest = nearness.max(by: { $0.value < $1.value }) else { return nil }
        return Room(workspace: nearest.key, amount: nearest.value)
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .began(home, pointer, crisp, minimizes):
            phase = .held(Grip(home: home, grab: pointer))
            nearness = [:]
            kept = nil
            self.minimizes = minimizes
            minimized = 0
            return [.lift(home: home, scale: crisp ? Self.liftScale(for: home.size) : Self.snapshotLift)]
        case let .moved(pointer, cells):
            return move(to: pointer, cells: cells)
        case let .dropped(workspace, slot):
            guard case let .carried(grip) = phase else { return [] }
            phase = .landing(grip, workspace: workspace, settled: reduceMotion, moved: false)
            nearness = [workspace: 1]
            if minimizes { minimized = 1 }
            return [reduceMotion ? .fadeOut : .settle(slot)]
        case let .ended(home):
            switch phase {
            case var .held(grip), var .carried(grip):
                if reduceMotion {
                    phase = .idle
                    nearness = [:]
                    return [.fadeOut]
                }
                grip.home = home ?? grip.home
                kept = room(before: grip.home)
                nearness = [:]
                minimized = 0
                phase = .returning(grip)
                return [.settle(grip.home)]
            case .idle, .landing, .returning:
                return []
            }
        case let .moveFinished(landed, home):
            guard case .landing(var grip, let workspace, let settled, false) = phase else { return [] }
            if landed && !settled {
                phase = .landing(grip, workspace: workspace, settled: false, moved: true)
                return []
            }
            if landed || reduceMotion {
                phase = .idle
                nearness = [:]
                return reduceMotion ? [] : [.hide]
            }
            grip.home = home ?? grip.home
            kept = room(before: grip.home)
            nearness = [:]
            minimized = 0
            phase = .returning(grip)
            return [.settle(grip.home)]
        case .settled:
            switch phase {
            case .returning:
                phase = .idle
                kept = nil
                return [.hide]
            case let .landing(grip, workspace, false, moved):
                guard moved else {
                    phase = .landing(grip, workspace: workspace, settled: true, moved: false)
                    return []
                }
                phase = .idle
                nearness = [:]
                return [.hide]
            default:
                return []
            }
        }
    }

    private mutating func move(to pointer: CGPoint, cells: [Cell]) -> [Effect] {
        switch phase {
        case let .held(grip):
            let pull = CGVector(dx: pointer.x - grip.grab.x, dy: pointer.y - grip.grab.y)
            let distance = hypot(pull.dx, pull.dy)
            guard distance >= Self.tear else {
                return [.move(center: grip.home.center + stretch(pull), lag: nil)]
            }
            phase = .carried(grip)
            nearness = near(pointer, cells)
            frames = Dictionary(grouping: cells.filter(\.accepts), by: \.workspace).mapValues { $0.map(\.frame) }
            if minimizes { minimized = minimizing(grip, to: pointer, cells) }
            let stretched = stretch(pull)
            return [.tick, .move(center: grip.home.center + pull,
                                 lag: reduceMotion ? nil : CGVector(dx: stretched.dx - pull.dx, dy: stretched.dy - pull.dy))]
        case let .carried(grip):
            nearness = near(pointer, cells)
            frames = Dictionary(grouping: cells.filter(\.accepts), by: \.workspace).mapValues { $0.map(\.frame) }
            if minimizes { minimized = minimizing(grip, to: pointer, cells) }
            return [.move(center: grip.home.center + CGVector(dx: pointer.x - grip.grab.x, dy: pointer.y - grip.grab.y),
                          lag: nil)]
        case .idle, .landing, .returning:
            return []
        }
    }

    /// The open gap, when one of its cells is before `home` on the same bar.
    private func room(before home: CGRect) -> Room? {
        guard let room, frames[room.workspace, default: []].contains(where: { frame in
            frame.maxX <= home.minX && frame.minY < home.maxY && home.minY < frame.maxY
        }) else { return nil }
        return room
    }

    /// Whether a move put `windows` in `workspace`: one of them is there and none is left in another workspace. A
    /// window found in no workspace has closed or left them all, and doesn't count against it.
    static func landed(_ windows: Set<Int>, on workspace: String, in workspaces: [Workspace]) -> Bool {
        var arrived = false
        for cell in workspaces {
            for window in cell.windows where windows.contains(window.id) {
                guard cell.name == workspace else { return false }
                arrived = true
            }
        }
        return arrived
    }

    /// How far a held icon follows a pull: fully at first, then less and less, never more than `give`.
    private func stretch(_ pull: CGVector) -> CGVector {
        let distance = hypot(pull.dx, pull.dy)
        guard !reduceMotion else { return pull }
        guard distance > 0, Self.give > 0 else { return .zero }
        let stretched = Self.give * (1 - exp(-distance / Self.give))
        return CGVector(dx: pull.dx / distance * stretched, dy: pull.dy / distance * stretched)
    }

    private func near(_ pointer: CGPoint, _ cells: [Cell]) -> [String: Double] {
        var nearness: [String: Double] = [:]
        for cell in cells where cell.accepts {
            let distance = distance(from: pointer, to: cell.frame)
            let near = distance == 0 ? 1 : Self.reach > 0 ? max(0, 1 - distance / Self.reach) : 0
            if near > 0 { nearness[cell.workspace] = max(nearness[cell.workspace] ?? 0, near) }
        }
        return nearness
    }

    private func minimizing(_ grip: Grip, to pointer: CGPoint, _ cells: [Cell]) -> Double {
        if reduceMotion {
            // The still, lifted about the point the pointer holds.
            let still = CGRect(x: pointer.x - (grip.grab.x - grip.home.minX) * Self.snapshotLift,
                               y: pointer.y - (grip.grab.y - grip.home.minY) * Self.snapshotLift,
                               width: grip.home.width * Self.snapshotLift, height: grip.home.height * Self.snapshotLift)
                .insetBy(dx: -Self.clearance, dy: -Self.clearance)
            return cells.contains { $0.frame.intersects(still) } ? 1 : 0
        }
        guard let start = cells.map({ distance(from: grip.grab, to: $0.frame) }).min(),
              let left = cells.map({ distance(from: pointer, to: $0.frame) }).min() else { return 0 }
        return min(max(1 - left / start, 0), 1)
    }

    private func distance(from point: CGPoint, to frame: CGRect) -> Double {
        hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }
}

/// Where a cell makes room for a dragged app's icon: the cell lists its apps by name, so the icon lands among them,
/// and on an app the cell already shows it joins that icon. Listed window by window, a cell adds windows at its end.
enum WorkspaceDropPlace: Equatable {
    case join(bundleID: String)
    case before(bundleID: String)
    case end

    init(_ app: WorkspaceApp, in workspace: Workspace, byWindow: Bool) {
        if byWindow {
            self = .end
        } else if workspace.apps.contains(where: { $0.bundleID == app.bundleID }) {
            self = .join(bundleID: app.bundleID)
        } else if let next = workspace.apps.first(where: { app.name.localizedStandardCompare($0.name) == .orderedAscending }) {
            self = .before(bundleID: next.bundleID)
        } else {
            self = .end
        }
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

private func + (point: CGPoint, vector: CGVector) -> CGPoint {
    CGPoint(x: point.x + vector.dx, y: point.y + vector.dy)
}
