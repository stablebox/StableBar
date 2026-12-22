import Foundation

/// What the Store shows: its wall, one of the wall's items in front of it, or an item's page.
struct StoreSelection: StateMachine {
    /// An item of the wall, and the package it shows, if any.
    struct Row: Equatable {
        let id: String
        var package: String?
    }

    enum Mode: Equatable {
        case wall
        /// An item came forward from its place, at real size over the dimmed wall.
        case forward(Row)
        /// The item in front is on its way back to its place.
        case returning(Row)
        /// An item's page, or that of a package the Store doesn't list, such as a folder opened for review.
        case page(Row?)
    }

    enum Event {
        /// The items the wall shows, in order.
        case listed([Row])
        /// An arrow key moved to the item.
        case highlighted(Row)
        /// A click or Return opened the item.
        case opened(Row)
        /// ← or → moved by this many items.
        case moved(Int)
        /// Escape or a click beside the item sent it back.
        case closed
        /// The item reached its place on the wall.
        case settled
        /// Details, a link or a widget's inspector opened the page.
        case openedPage(Row?)
        /// The page's breadcrumb, or a tab chosen elsewhere, leads to the wall.
        case returned
    }

    enum Effect: Equatable {
        /// Scrolls the wall until the item's place is in sight.
        case reveal(Row)
        /// Starts the page from its first tab, without the last one's errors.
        case showPage
    }

    private(set) var mode = Mode.wall
    private(set) var rows: [Row] = []
    /// The item the arrow keys move from: the last one highlighted or opened.
    private(set) var highlighted: Row?
    /// Whether the last step went on to a later item, which comes in from the right.
    private(set) var movedForward = true

    /// The item in front of the wall, or on its way back to it.
    var front: Row? {
        switch mode {
        case let .forward(row), let .returning(row): row
        case .wall, .page: nil
        }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .listed(rows):
            // The Store can load after an installed package came forward, and list it under its source.
            let added = rows.filter { !self.rows.contains($0) }
            func listed(_ row: Row) -> Row? {
                rows.first { $0 == row } ?? added.first { $0.package != nil && $0.package == row.package }
            }
            self.rows = rows
            if let row = highlighted { highlighted = listed(row) }
            if let front {
                if let row = listed(front) {
                    if case .forward = mode { mode = .forward(row) } else { mode = .returning(row) }
                } else {
                    mode = .wall
                }
            }
        case let .highlighted(row):
            highlighted = row
            return [.reveal(row)]
        case let .opened(row):
            mode = .forward(row)
            highlighted = row
        case let .moved(offset):
            guard case let .forward(row) = mode, let index = rows.firstIndex(of: row), rows.indices.contains(index + offset) else { break }
            mode = .forward(rows[index + offset])
            highlighted = rows[index + offset]
            movedForward = offset > 0
            return [.reveal(rows[index + offset])]
        case .closed:
            if case let .forward(row) = mode { mode = .returning(row) }
        case .settled:
            if case .returning = mode { mode = .wall }
        case let .openedPage(row):
            mode = .page(row)
            return [.showPage]
        case .returned:
            mode = .wall
        }
        return []
    }
}
