extension [MenuBarItem] {
    /// These items in the order `references` names them, then those it doesn't name, in the order they're in here.
    func arranged(by references: [MenuBarItemReference]) -> [MenuBarItem] {
        places(by: references).map { self[$0] }
    }

    /// Where `arranged(by:)` takes each item from.
    func places(by references: [MenuBarItemReference]) -> [Int] {
        let ranks = map { references.place(of: $0) ?? references.count }
        return indices.sorted { (ranks[$0], $0) < (ranks[$1], $1) }
    }
}

private extension [MenuBarItemReference] {
    /// The entry that places `item`: one with its identifier, then one with its title, which can be another item's
    /// identifier, or else one for all of its app's items.
    func place(of item: MenuBarItem) -> Int? {
        firstIndex { $0.item != nil && $0.item == item.identifier && $0.matches(item) }
            ?? firstIndex { $0.item != nil && $0.matches(item) } ?? firstIndex { $0.matches(item) }
    }
}

extension MenuBarItemReference {
    /// Names `item`, by its app alone when that app has no other among `items`.
    init(_ item: MenuBarItem, among items: [MenuBarItem]) {
        let several = items.filter { $0.bundleID == item.bundleID && $0.appName == item.appName }.count > 1
        self.init(app: item.bundleID ?? item.appName, item: several ? item.identifier ?? item.entry.title : nil)
    }
}

/// `order` once the item at `position` in `row` goes before the one at `index`, or last when `index` is the row's end.
/// `row` lists its items as `order` has them. Entries for items that aren't in it, such as those of apps that aren't
/// running, keep their place, so an app that launches again finds its own.
func menuBarRowOrder(_ order: [MenuBarItemReference], row: [MenuBarItem], moving position: Int, before index: Int,
                     among items: [MenuBarItem]) -> [MenuBarItemReference] {
    var next: [MenuBarItemReference] = []
    func add(_ references: [MenuBarItemReference]) {
        for reference in references where !next.contains(reference) { next.append(reference) }
    }
    for (index, entry) in order.enumerated() {
        let placed = row.filter { order.place(of: $0) == index }
        // An entry for all of an app's items gives each a place of its own, and stays for those the app adds later.
        if placed.count > 1 { add(placed.map { MenuBarItemReference($0, among: items) }) }
        add([entry])
    }
    add(row.filter { order.place(of: $0) == nil }.map { MenuBarItemReference($0, among: items) })
    guard let from = next.place(of: row[position]) else { return order }
    let to = index < row.count ? next.place(of: row[index]) ?? next.count : next.count
    // Items an app gives the same name share an entry, so they only move together.
    guard to != from else { return order }
    let entry = next.remove(at: from)
    next.insert(entry, at: to > from ? to - 1 : to)
    return next
}

extension [String: ConfigurationValue] {
    /// This configuration without the order of the row of the widget with `id`, to tell whether anything else changed.
    func withoutRowOrder(ofWidget id: String) -> Self {
        var rest = self
        // A release puts its own version here with whatever it saves.
        rest["$schema"] = nil
        if case let .array(widgets) = rest["widgets"] {
            rest["widgets"] = .array(widgets.map { widget in
                guard case var .object(properties) = widget, properties["id"] == .string(id) else { return widget }
                properties["rowOrder"] = nil
                return .object(properties)
            })
        }
        return rest
    }
}
