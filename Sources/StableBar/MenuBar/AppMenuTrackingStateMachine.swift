import Foundation

/// Which row of an open app menu and its submenus is selected, and what the keyboard, the pointer and a drag do with it,
/// as in macOS's menus.
struct AppMenuTrackingStateMachine: StateMachine {
    struct Row: Equatable {
        let title: String
        var isEnabled = true
        var hasSubmenu = false
    }

    struct Menu: Equatable {
        var rows: [Row]
        var selected: Int?
        /// The row whose submenu is open.
        var opened: Int?
    }

    /// A row of the menu, 0, or of the submenu that many levels down.
    struct Place: Equatable {
        let menu: Int
        let row: Int
    }

    enum Mode: Equatable {
        case closed
        case open
        /// The button that opened the menu, or went down on the row `from`, is still down.
        case pressed(from: Place?, reachedRow: Bool)
    }

    enum Key: Equatable { case up, down, left, right, choose, cancel }

    enum Event: Equatable {
        case opened([Row], pressed: Bool)
        case openedSubmenu([Row], selectsFirst: Bool)
        /// Option was pressed or released, which swaps rows for their alternates.
        case changedRows([Row], menu: Int)
        case key(Key)
        case typed(String, at: TimeInterval)
        case entered(Place)
        case left(Place)
        /// The pointer rested on a row.
        case rested(Place)
        case clicked(Place)
        case pressed(Place)
        case dragged(Place?)
        /// The button came up, on a bar or popup or `outside` them.
        case released(outside: Bool)
        case closed
    }

    enum Effect: Equatable {
        /// Sends `rested` in a moment, unless another effect comes first.
        case waitForRest(Place)
        case cancelRest
        case openSubmenu(Place, selectsFirst: Bool)
        case closeSubmenus(of: Int)
        case choose(Place)
        case close
        /// Opens the menu beside this one on the bar.
        case step(Int)
        case scroll(to: Place)
    }

    /// Seconds after which typing starts another title.
    static let typingPause = 1.0

    private(set) var mode = Mode.closed
    private(set) var menus: [Menu] = []
    /// The menu the arrow keys move in.
    private var active = 0
    private var pointer: Place?
    private var typed: (text: String, at: TimeInterval) = ("", -.infinity)

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .opened(rows, pressed):
            self = AppMenuTrackingStateMachine()
            menus = [Menu(rows: rows)]
            mode = pressed ? .pressed(from: nil, reachedRow: false) : .open
            return []
        case let .openedSubmenu(rows, selectsFirst):
            menus.append(Menu(rows: rows))
            if selectsFirst {
                active = menus.count - 1
                menus[active].selected = rows.firstIndex(where: \.isSelectable)
            }
            return []
        case let .changedRows(rows, menu):
            let parent = menus[menu].opened
            let replaced = parent.map { menus[menu].rows[$0] != rows[$0] } ?? false
            menus[menu].rows = rows
            guard replaced else { return [] }
            removeSubmenus(of: menu)
            return [.cancelRest, .closeSubmenus(of: menu)]
        case let .key(key): return handle(key)
        case let .typed(text, now): return find(text, at: now)
        case let .entered(place): return point(at: place)
        case let .left(place): return pointer == place ? point(at: nil) : []
        case let .rested(place): return place == pointer ? rest(on: place) : []
        case let .clicked(place): return choose(place, selectsFirst: false)
        case let .pressed(place):
            mode = .pressed(from: place, reachedRow: true)
            return []
        case let .dragged(place):
            guard case let .pressed(from, reachedRow) = mode else { return [] }
            mode = .pressed(from: from, reachedRow: reachedRow || place != nil)
            return place == pointer ? [] : point(at: place)
        case let .released(outside):
            guard case let .pressed(from, reachedRow) = mode else { return [] }
            mode = .open
            // The row takes a click of its own.
            if let from, pointer == from { return [] }
            if let pointer, menus[pointer.menu].rows[pointer.row].isSelectable { return choose(pointer, selectsFirst: false) }
            return reachedRow || outside ? [.close] : []
        case .closed:
            self = AppMenuTrackingStateMachine()
            return [.cancelRest]
        }
    }

    private mutating func handle(_ key: Key) -> [Effect] {
        let selected = menus[active].selected
        switch key {
        case .up:
            return select(menus[active].rows[..<(selected ?? menus[active].rows.count)].lastIndex(where: \.isSelectable))
        case .down:
            return select(menus[active].rows[((selected ?? -1) + 1)...].firstIndex(where: \.isSelectable))
        case .left:
            guard active > 0 else { return [.cancelRest, .step(-1)] }
            active -= 1
            menus[active].selected = menus[active].opened
            removeSubmenus(of: active)
            return [.cancelRest, .closeSubmenus(of: active)]
        case .right:
            guard let selected, menus[active].rows[selected].hasSubmenu else { return [.cancelRest, .step(1)] }
            return choose(Place(menu: active, row: selected), selectsFirst: true)
        case .choose:
            guard let selected else { return [.close] }
            return choose(Place(menu: active, row: selected), selectsFirst: true)
        case .cancel:
            return [.close]
        }
    }

    /// Selects `row` of the active menu for the keyboard, or keeps the selection at the menu's end.
    private mutating func select(_ row: Int?) -> [Effect] {
        guard let row else { return [.cancelRest] }
        var effects: [Effect] = [.cancelRest]
        if menus.count > active + 1 { effects.append(.closeSubmenus(of: active)) }
        removeSubmenus(of: active)
        menus[active].selected = row
        return effects + [.scroll(to: Place(menu: active, row: row))]
    }

    private mutating func find(_ text: String, at now: TimeInterval) -> [Effect] {
        typed = (now - typed.at > Self.typingPause ? text : typed.text + text, now)
        let match = menus[active].rows.firstIndex {
            $0.isSelectable && $0.title.range(of: typed.text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
        return match == nil ? [] : select(match)
    }

    private mutating func point(at place: Place?) -> [Effect] {
        pointer = place
        for menu in menus.indices { menus[menu].selected = menu < (place?.menu ?? menus.count) ? menus[menu].opened : nil }
        guard let place else { return [.cancelRest] }
        active = place.menu
        if menus[place.menu].rows[place.row].isEnabled { menus[place.menu].selected = place.row }
        return [.waitForRest(place)]
    }

    private mutating func rest(on place: Place) -> [Effect] {
        guard menus[place.menu].opened != place.row else { return [] }
        if menus[place.menu].rows[place.row].opensSubmenu { return open(place, selectsFirst: false) }
        guard menus.count > place.menu + 1 else { return [] }
        removeSubmenus(of: place.menu)
        return [.closeSubmenus(of: place.menu)]
    }

    private mutating func choose(_ place: Place, selectsFirst: Bool) -> [Effect] {
        let row = menus[place.menu].rows[place.row]
        guard row.isEnabled else { return [] }
        return row.hasSubmenu ? open(place, selectsFirst: selectsFirst) : [.cancelRest, .choose(place)]
    }

    private mutating func open(_ place: Place, selectsFirst: Bool) -> [Effect] {
        if menus[place.menu].opened == place.row {
            guard selectsFirst else { return [.cancelRest] }
            active = place.menu + 1
            menus[active].selected = menus[active].rows.firstIndex(where: \.isSelectable)
            return [.cancelRest]
        }
        removeSubmenus(of: place.menu)
        menus[place.menu].opened = place.row
        return [.cancelRest, .openSubmenu(place, selectsFirst: selectsFirst)]
    }

    /// Forgets the submenus of `menu`, with a pointer or a selection in one of them.
    private mutating func removeSubmenus(of menu: Int) {
        menus.removeSubrange((menu + 1)...)
        menus[menu].opened = nil
        active = min(active, menu)
        if let place = pointer, place.menu > menu { pointer = nil }
    }
}

extension AppMenuTrackingStateMachine.Row {
    /// A separator has no title.
    var isSelectable: Bool { isEnabled && !title.isEmpty }
    var opensSubmenu: Bool { isEnabled && hasSubmenu }
}
