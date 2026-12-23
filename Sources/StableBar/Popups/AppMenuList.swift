import SwiftUI

struct AppMenuList: View {
    let menu: OpenAppMenu
    let appearance: WidgetAppearance
    let openSubmenu: (AXUIElement?, NSView) -> OpenAppMenu?
    let press: (AppMenuEntry) -> Void
    @State private var keyWidth: CGFloat = 0
    @State private var flagsMonitors: [Any] = []

    var body: some View {
        let rows = menu.rows
        let checks = rows.contains(where: \.isChecked)
        let iconColumns = iconColumns(rows)
        let iconWidth = rows.compactMap(\.icon).map(\.size.width).max() ?? 0
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, entry in
                if entry.title.isEmpty {
                    Rectangle().fill(appearance.foreground.opacity(0.12)).frame(height: 1).padding(.vertical, 4)
                } else {
                    AppMenuRow(entry: entry, checks: checks, iconColumn: iconColumns.contains(index), iconWidth: iconWidth, keyWidth: keyWidth,
                               appearance: appearance, highlighted: menu.selected == index || menu.opened == index) { inside in
                        menu.send(inside ? .entered(menu.place(index)) : .left(menu.place(index)))
                    } click: {
                        menu.send(.clicked(menu.place(index)))
                    } shown: { row in
                        menu.rowViews[index] = row
                    }
                }
            }
        }
        .onPreferenceChange(MenuKeyWidth.self) { keyWidth = $0 }
        .onAppear {
            menu.openSubmenu = openSubmenu
            menu.press = press
            menu.optionHeld = NSEvent.modifierFlags.contains(.option)
            // A menu that leaves the keyboard with the app in front gets no modifier events, as that app does. The global
            // monitor hears those, with the Accessibility access that app menus need anyway.
            flagsMonitors = [
                NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                    menu.optionHeld = event.modifierFlags.contains(.option)
                    return event
                },
                NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
                    menu.optionHeld = event.modifierFlags.contains(.option)
                },
            ].compactMap { $0 }
        }
        .onDisappear {
            flagsMonitors.forEach(NSEvent.removeMonitor)
            flagsMonitors = []
        }
    }

    /// The entries whose titles line up after an icon column. As in macOS 27 menus, a section, the entries between two
    /// separators, gets the column when more than half of its entries have an icon; otherwise titles without one start
    /// where icons do.
    private func iconColumns(_ rows: [AppMenuEntry]) -> Set<Int> {
        var indices = Set<Int>()
        for section in rows.split(whereSeparator: { $0.title.isEmpty }) where section.filter({ $0.icon != nil }).count * 2 > section.count {
            indices.formUnion(section.indices)
        }
        return indices
    }

    /// The narrowest and the widest a menu gets, without its popup's padding.
    private static let widths: ClosedRange<CGFloat> = 250...590

    /// The width that shows every entry whole in `font`, with the columns `AppMenuRow` lays out around the titles.
    static func width(of entries: [AppMenuEntry], font: NSFont) -> CGFloat {
        func text(_ string: String) -> CGFloat { (string as NSString).size(withAttributes: [.font: font]).width }
        let symbol = font.pointSize * 1.3
        let checks: CGFloat = entries.contains(where: \.isChecked) ? 19 : 0
        let icons = entries.compactMap(\.icon).map { $0.size.width + 2.5 }.max() ?? 0
        let keys = entries.compactMap(\.shortcut).map { $0.keySymbol == nil ? text($0.key) : symbol }.max() ?? 0
        let widest = entries.map { entry -> CGFloat in
            if let shortcut = entry.shortcut { return text(entry.title) + (shortcut.function ? symbol : 0) + text(shortcut.modifiers) + keys + 4 }
            return text(entry.title) + (entry.hasSubmenu ? max(keys, 8) + 4 : 0)
        }.max() ?? 0
        return min(max((16 + checks + icons + widest + 14).rounded(.up), widths.lowerBound), widths.upperBound)
    }
}

/// The width of a menu's widest shortcut key, which sets the width of the column the keys line up in.
private struct MenuKeyWidth: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct AppMenuRow: View {
    let entry: AppMenuEntry
    let checks: Bool
    let iconColumn: Bool
    let iconWidth: CGFloat
    let keyWidth: CGFloat
    let appearance: WidgetAppearance
    let highlighted: Bool
    let hover: (Bool) -> Void
    let click: () -> Void
    let shown: (NSView) -> Void
    @FocusState private var focused: Bool
    @State private var anchor = NSView()

    var body: some View {
        Group {
            // Tab skips a disabled entry. `focusable(true)` would give an enabled one a second stop.
            if entry.isEnabled { button } else { button.focusable(false) }
        }
        .focused($focused)
        .opacity(entry.isEnabled ? 1 : 0.4)
        .onHover(perform: hover)
        .onAppear { shown(anchor) }
    }

    private var button: some View {
        Button(action: click) {
            HStack(spacing: 4) {
                if checks {
                    Image(systemName: entry.isMixed ? "minus" : "checkmark").font(.system(size: 10, weight: .semibold)).frame(width: 15, alignment: .leading)
                        .opacity(entry.isChecked ? 1 : 0)
                }
                // As in macOS 27 menus: icons centered in a slot as wide as the menu's widest, which starts 2.5 points
                // before titles without an icon and ends 5 points before titles with one.
                if entry.icon != nil || iconColumn {
                    ZStack { if let icon = entry.icon { Image(nsImage: icon) } }
                        .frame(width: iconWidth)
                        .padding(.leading, -2.5)
                        .padding(.trailing, 1)
                }
                Text(entry.title).lineLimit(1)
                Spacer(minLength: 8)
                if let shortcut = entry.shortcut {
                    MenuShortcutLabel(shortcut: shortcut, keyWidth: keyWidth)
                        .foregroundStyle(appearance.foreground.opacity(0.5))
                        .fixedSize()
                        .layoutPriority(1)
                }
                if entry.hasSubmenu { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).frame(minWidth: keyWidth) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(highlighted && entry.isEnabled ? appearance.hoverBackground : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: max(appearance.cornerRadius - 4, 0)))
            .overlay { if focused { FocusRingShape(shape: RoundedRectangle(cornerRadius: max(appearance.cornerRadius - 4, 0)), outset: 0) } }
            .background(MenuAnchor(view: anchor))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A shortcut as macOS menus show it: 🌐 for fn and the modifiers, then the key centered in a column as wide as the
/// menu's widest key, so the modifiers end at the same place on every row. Submenu chevrons center in the same column.
private struct MenuShortcutLabel: View {
    let shortcut: MenuShortcut
    let keyWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            if shortcut.function { Image(systemName: "globe").imageScale(.small) }
            Text(shortcut.modifiers)
            key
                .background(GeometryReader { Color.clear.preference(key: MenuKeyWidth.self, value: $0.size.width) })
                .frame(minWidth: keyWidth)
        }
    }

    @ViewBuilder private var key: some View {
        if let symbol = shortcut.keySymbol { Image(systemName: symbol) } else { Text(shortcut.key) }
    }
}
