import CoreGraphics

/// Where the palette's search field and its four arms sit in its panel: the field in the middle, the north and south
/// arms above and below it, as wide as it, and the west and east arms beside it, each the same gap away from the field,
/// so no arm overlaps another however tall it grows. Every size comes from the panel's, which a small screen shrinks.
enum CruciformLayout {
    enum Arm: CaseIterable, Sendable {
        case north, south, west, east
    }

    static let panel = CGSize(width: 996, height: 540)
    static let hub = CGSize(width: 340, height: 48)
    static let hubRadius: CGFloat = 15
    /// The width at the end of the search field that holds its buttons, which don't move the panel.
    static let hubTrailing: CGFloat = 40
    /// The space between the search field and each arm.
    static let gap: CGFloat = 16
    /// The width of the north and south arms, the field's own.
    static let corridor: CGFloat = hub.width
    /// The widest the west and east arms grow.
    static let side: CGFloat = 290
    /// The narrowest the west and east arms shrink to on a small screen.
    static let minimumSide: CGFloat = 132
    /// The tallest the west and east arms grow: about five rows, which scroll for more.
    static let sideHeight: CGFloat = 232
    /// The tallest the south arm's tiles grow: about three rows, which scroll for more.
    static let southMaxHeight: CGFloat = 172
    /// The clear space kept around the arms for their shadows.
    static let margin: CGFloat = 20
    /// The width of the clipboard history's list, under the field in its own scope.
    static let clipboardWidth: CGFloat = 460
    /// How far the search field gives way to the arm in focus.
    static let yield: CGFloat = 6

    /// The clear space kept around the arms in a panel of `size`, less on a small screen.
    static func margin(in size: CGSize) -> CGFloat {
        size.width >= panel.width && size.height >= panel.height ? margin : 12
    }

    /// The height the north and south arms can grow to.
    static func reach(in size: CGSize) -> CGFloat {
        max(size.height / 2 - hub.height / 2 - gap - margin(in: size), 0)
    }

    /// The search field's width in a panel of `size`, narrowed on a small screen so the side arms keep `minimumSide`.
    static func hubWidth(in size: CGSize) -> CGFloat {
        let room = size.width - 2 * (minimumSide + gap + margin(in: size))
        return max(min(hub.width, room), min(180, max(size.width - 2 * margin(in: size), 0)))
    }

    static func corridorWidth(in size: CGSize) -> CGFloat {
        hubWidth(in: size)
    }

    static func sideWidth(in size: CGSize) -> CGFloat {
        let room = (size.width - hubWidth(in: size)) / 2 - gap - margin(in: size)
        return max(min(side, room), min(minimumSide, max(room, 0)))
    }

    static func sideHeight(in size: CGSize) -> CGFloat {
        max(min(sideHeight, size.height - 2 * margin(in: size)), 0)
    }

    static func clipboardWidth(in size: CGSize) -> CGFloat {
        min(clipboardWidth, max(size.width - 2 * margin(in: size), 0))
    }

    /// The search field's frame in a panel of `size`, which is the same flipped or not.
    static func hubFrame(in size: CGSize) -> CGRect {
        let width = hubWidth(in: size)
        return CGRect(x: (size.width - width) / 2, y: (size.height - hub.height) / 2, width: width, height: hub.height)
    }

    /// The space an arm can fill in a panel of `size`, with y growing downward: each sits `gap` from the field, the north
    /// and south arms growing away from it and the west and east arms centered beside it.
    static func slot(_ arm: Arm, in size: CGSize) -> CGRect {
        let hub = hubFrame(in: size), reach = reach(in: size), corridor = corridorWidth(in: size)
        let side = sideWidth(in: size), sideHeight = sideHeight(in: size)
        return switch arm {
        case .north: CGRect(x: hub.midX - corridor / 2, y: hub.minY - gap - reach, width: corridor, height: reach)
        case .south: CGRect(x: hub.midX - corridor / 2, y: hub.maxY + gap, width: corridor, height: reach)
        case .west: CGRect(x: hub.minX - gap - side, y: hub.midY - sideHeight / 2, width: side, height: sideHeight)
        case .east: CGRect(x: hub.maxX + gap, y: hub.midY - sideHeight / 2, width: side, height: sideHeight)
        }
    }

    /// Where the clipboard history's list sits in its own scope: under the field, wider than the south arm.
    static func clipboardSlot(in size: CGSize) -> CGRect {
        let hub = hubFrame(in: size), width = clipboardWidth(in: size)
        return CGRect(x: hub.midX - width / 2, y: hub.maxY + gap, width: width, height: reach(in: size))
    }

    /// How far the field gives way from the arm in focus, with y growing downward.
    static func yieldOffset(toward arm: Arm?) -> CGSize {
        switch arm {
        case nil: .zero
        case .north: CGSize(width: 0, height: yield)
        case .south: CGSize(width: 0, height: -yield)
        case .west: CGSize(width: yield, height: 0)
        case .east: CGSize(width: -yield, height: 0)
        }
    }
}

extension CommandPaletteStateMachine.Axis {
    /// The arm this focus is on, none in the search field.
    var arm: CruciformLayout.Arm? {
        switch self {
        case .center: nil
        case .north: .north
        case .south: .south
        case .west: .west
        case .east: .east
        }
    }
}
