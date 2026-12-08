import AppKit
import SwiftUI

/// The command palette's search field, ranked results and keyboard legend.
struct CommandPaletteView: View {
    let palette: CommandPalette
    var focusOnAppear = true
    @FocusState private var focused: Bool
    /// Drawn from each app's large artwork, since some apps ship broken small images.
    @State private var icons = WorkspaceAppIcons()
    @State private var hoveredID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let machine = palette.machine
        VStack(spacing: 0) {
            searchHeader(machine)
            Divider().opacity(0.45)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(machine.results.enumerated()), id: \.element.command.id) { index, result in
                            row(result, selected: index == machine.selection, hovered: hoveredID == result.command.id)
                                .id(result.command.id)
                                .onHover { hovering in
                                    hoveredID = hovering ? result.command.id : (hoveredID == result.command.id ? nil : hoveredID)
                                }
                                .onTapGesture { palette.choose(result.command.id) }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .onChange(of: machine.selection) { _, selection in
                    if let selection, machine.results.indices.contains(selection) {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16)) {
                            scroll.scrollTo(machine.results[selection].command.id)
                        }
                    }
                }
            }
            .overlay {
                if machine.results.isEmpty && !machine.isLoading {
                    VStack(spacing: 6) {
                        Image(systemName: machine.query.isEmpty ? machine.scope == .clipboard ? "doc.on.clipboard" : "command" : "magnifyingglass")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text(palette.emptyMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                    .transition(.opacity)
                }
            }
            Divider().opacity(0.4)
            footer(machine)
        }
        .frame(width: CommandPalettePanel.size.width, height: CommandPalettePanel.size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).pixelBorder(Color.primary.opacity(0.14)))
        .onAppear { if focusOnAppear { focused = true } }
        .onChange(of: machine.mode) { _, mode in
            if mode == .open {
                focused = true
                hoveredID = nil
            }
        }
    }

    private func searchHeader(_ machine: CommandPaletteStateMachine) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(machine.scope == .clipboard ? "Search what you copied" : "Search menus, apps, windows and actions", text: Binding(get: { machine.query }, set: { palette.setQuery($0) }))
                .textFieldStyle(.plain)
                .font(.system(size: 18))
                .focused($focused)
            if !machine.query.isEmpty {
                Button {
                    palette.setQuery("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
            if machine.isLoading {
                ProgressView().controlSize(.small)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOutCubic(duration: 0.18), value: machine.query.isEmpty)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOutCubic(duration: 0.18), value: machine.isLoading)
    }

    private func row(_ result: RankedPaletteCommand, selected: Bool, hovered: Bool) -> some View {
        let command = result.command
        let detail = command.path.isEmpty ? command.subtitle : ([command.subtitle].compactMap { $0 } + command.path).joined(separator: " › ")
        return HStack(spacing: 11) {
            ZStack {
                if let swatch = command.answer?.swatch {
                    Self.checkerboard
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue, opacity: swatch.alpha))
                    RoundedRectangle(cornerRadius: 6, style: .continuous).pixelBorder(Color.primary.opacity(0.2))
                } else if let id = command.clipboardImage, let image = ClipboardHistory.shared.thumbnail(id, size: 24 * displayScale) {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).pixelBorder(Color.primary.opacity(0.14)))
                } else if let bundle = command.appIcon, let icon = icons.image(for: bundle, size: NSSize(width: 24, height: 24), scale: displayScale) {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
                    Image(systemName: command.symbol ?? command.kind.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1.5) {
                Group {
                    if command.answer != nil {
                        Text(command.title)
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .truncationMode(.middle)
                    } else {
                        Text(highlighted(command.title, result.titleMatches))
                    }
                }
                .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let shortcut = command.shortcut, !shortcut.isEmpty {
                shortcutBadges(shortcut)
            } else if selected {
                Text(Self.kindLabel(command.kind))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(rowBackground(selected: selected, hovered: hovered))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .pixelBorder(Color.accentColor.opacity(0.32))
            }
        }
        .opacity(command.isEnabled ? 1 : 0.42)
        .contentShape(Rectangle())
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: selected)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.14), value: hovered)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func rowBackground(selected: Bool, hovered: Bool) -> some View {
        let color: Color = selected ? Color.accentColor.opacity(0.2) : hovered ? Color.primary.opacity(0.065) : .clear
        return RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color)
    }

    private func shortcutBadges(_ shortcut: String) -> some View {
        let parts = MenuCommands.badges(shortcut)
        return HStack(spacing: 3) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, glyph in
                Group { if glyph == "🌐" { Image(systemName: "globe").imageScale(.small) } else { Text(glyph) } }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 19, minHeight: 19)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).pixelBorder(Color.primary.opacity(0.1)))
            }
        }
    }

    private func footer(_ machine: CommandPaletteStateMachine) -> some View {
        HStack(spacing: 12) {
            hint("↑↓", "Move")
            hint("↵", machine.selected?.kind.action ?? "Run")
            if machine.selected?.answer != nil {
                hint("⌘↵", "Paste")
                    .transition(.opacity)
            }
            hint("Esc", "Close")
            Spacer()
            // An answer isn't one of the commands counted.
            let count = machine.results.count { $0.command.answer == nil }
            if count > 0 {
                Text(machine.scope == .clipboard ? "\(count) \(count == 1 ? "item" : "items")"
                     : "\(count) \(count == 1 ? "command" : "commands")")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16), value: machine.selected?.answer != nil)
    }

    /// Shows through a color that isn't opaque.
    private static let checkerboard = Canvas { context, size in
        let side: CGFloat = 4
        for row in 0..<Int((size.height / side).rounded(.up)) {
            for column in 0..<Int((size.width / side).rounded(.up)) where (row + column).isMultiple(of: 2) {
                context.fill(Path(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side)),
                             with: .color(.gray.opacity(0.35)))
            }
        }
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }

    private static func kindLabel(_ kind: PaletteCommand.Kind) -> String {
        switch kind {
        case .menu: "Menu"
        case .menuBarItem: "Menu bar"
        case .window: "Window"
        case .app: "App"
        case .dockedApp: "Docked"
        case .toggle: "Toggle"
        case .audio: "Sound"
        case .popup: "Popup"
        case .reflex: "Autopilot"
        case .stableBar: "StableBar"
        case .clipboard: "Paste"
        case .answer: "Copy"
        }
    }

    private func highlighted(_ title: String, _ matches: [Int]) -> AttributedString {
        var text = AttributedString()
        let matched = Set(matches)
        for (index, character) in title.enumerated() {
            var part = AttributedString(String(character))
            if matched.contains(index) {
                part.font = .system(size: 13.5, weight: .bold)
            } else {
                part.font = .system(size: 13.5, weight: .regular)
            }
            text += part
        }
        return text
    }
}
