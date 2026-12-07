import AppKit
@preconcurrency import ApplicationServices

/// A menu item of an app, found by walking its menus through Accessibility.
struct MenuCommand: @unchecked Sendable {
    /// The menus above it, from the menu bar down, such as File and Export.
    let path: [String]
    let title: String
    let shortcut: String?
    let isEnabled: Bool
    let element: AXUIElement
}

/// Reads every item of an app's menus, for the command palette and the HUD's menu buttons. Apps answer Accessibility
/// slowly, so the walk runs off the main actor, a few menus deep and up to a limit.
enum MenuCommands {
    static let maximumDepth = 4
    static let maximumItems = 2_500

    private static let attributes = [
        kAXTitleAttribute, kAXEnabledAttribute, kAXChildrenAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdVirtualKeyAttribute,
        kAXMenuItemCmdGlyphAttribute, kAXMenuItemCmdModifiersAttribute,
    ]

    /// The app's menu items, without the Apple menu, or none without Accessibility access.
    static func read(pid: pid_t) async -> [MenuCommand] {
        guard AXIsProcessTrusted() else { return [] }
        return (try? await BlockingWork.run { walk(pid: pid) }) ?? []
    }

    private static func walk(pid: pid_t) -> [MenuCommand] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let bar = attribute(kAXMenuBarAttribute, of: app), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        var found: [MenuCommand] = []
        for (index, item) in children(of: bar as! AXUIElement).dropFirst().enumerated() {
            guard let title = attribute(kAXTitleAttribute, of: item) as? String, !title.isEmpty,
                  let menu = submenu(among: children(of: item)) else { continue }
            // The app menu's Services lists other apps' services, not the app's own commands.
            walk(menu, path: [title], depth: 1, skipping: index == 0 ? servicesMenu : [], into: &found)
            if found.count >= maximumItems { break }
        }
        return found
    }

    private static let servicesMenu = servicesTitles()

    /// The title of the app menu's Services submenu in each of `languages` and in English, as AppKit names it for
    /// every app.
    static func servicesTitles(_ languages: [String] = Locale.preferredLanguages) -> Set<String> {
        // AppKit keeps each language's titles in one table, keyed by localization.
        let table = Bundle(for: NSApplication.self).url(forResource: "Services", withExtension: "loctable")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: [String: Any]] } ?? [:]
        return Set(["Services"] + languages.compactMap { language in
            Bundle.preferredLocalizations(from: Array(table.keys), forPreferences: [language]).first
                .flatMap { table[$0]?["Services"] as? String }
        })
    }

    private static func walk(_ menu: AXUIElement, path: [String], depth: Int, skipping skipped: Set<String> = [],
                             into found: inout [MenuCommand]) {
        for child in children(of: menu) {
            guard found.count < maximumItems else { return }
            AXUIElementSetMessagingTimeout(child, 0.1)
            let values = copyAttributes(attributes, of: child)
            guard values.count == attributes.count, let title = values[0] as? String, !title.isEmpty else { continue }
            if let submenu = submenu(among: values[2] as? [AXUIElement] ?? []) {
                if depth < maximumDepth, !skipped.contains(title) { walk(submenu, path: path + [title], depth: depth + 1, into: &found) }
                continue
            }
            let shortcut = MenuShortcut(character: values[3] as? String, virtualKey: values[4] as? Int, glyph: values[5] as? Int,
                                        modifiers: values[6] as? Int ?? 0)
            found.append(MenuCommand(path: path, title: title, shortcut: shortcut.map(text), isEnabled: values[1] as? Bool == true,
                                     element: child))
        }
    }

    /// The shortcut as one line of text, such as ⇧⌘E, with fn as 🌐 as macOS menus show it.
    static func text(_ shortcut: MenuShortcut) -> String {
        (shortcut.function ? "🌐" : "") + shortcut.modifiers + shortcut.key
    }

    /// The badges the palette draws for a shortcut's text: one for each modifier, then one for the key, which can be a
    /// word such as F5 or Space.
    static func badges(_ text: String) -> [String] {
        let modifiers = text.prefix { "🌐⌃⌥⇧⌘".contains($0) }
        let key = text.dropFirst(modifiers.count)
        return modifiers.map(String.init) + (key.isEmpty ? [] : [String(key)])
    }

    /// The item at `path`, such as File › Export…, ignoring case and whether an ellipsis is one character or three.
    static func find(_ path: [String], in commands: [MenuCommand]) -> MenuCommand? {
        let wanted = path.map(normalized)
        return commands.first { ($0.path + [$0.title]).map(normalized) == wanted }
            ?? commands.first { wanted.count == 1 && normalized($0.title) == wanted[0] }
    }

    static func normalized(_ title: String) -> String {
        title.replacingOccurrences(of: "…", with: "...").trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func press(_ element: AXUIElement) {
        Task { _ = try? await BlockingWork.run { AXUIElementPerformAction(element, kAXPressAction as CFString) } }
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(kAXChildrenAttribute, of: element) as? [AXUIElement] ?? []
    }

    private static func submenu(among children: [AXUIElement]) -> AXUIElement? {
        children.first { attribute(kAXRoleAttribute, of: $0) as? String == kAXMenuRole }
    }
}
