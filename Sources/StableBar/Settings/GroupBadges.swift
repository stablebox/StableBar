import SwiftUI

/// Where a group comes from, for the stage, widget list and inspector.
struct GroupOrigin: Equatable {
    let source: GroupProvenance.Source?

    init(_ source: GroupProvenance.Source?) { self.source = source }

    var tint: Color {
        switch source {
        case .user?, nil: Color.accentColor
        case let .theme(_, _, customized)?: customized ? SettingsPalette.profile : SettingsPalette.warning
        case .themeCatchAll?, .screenTheme?: SettingsPalette.warning
        case .profile?: SettingsPalette.profile
        }
    }

    var dashed: Bool { if case .themeCatchAll? = source { true } else { false } }

    var isTheme: Bool { source?.isTheme == true }

    /// The name of the theme that has the group, if one does.
    var themeName: String? {
        switch source {
        case let .theme(_, name, _)?, let .themeCatchAll(_, name, _)?, let .screenTheme(_, _, name)?: name
        default: nil
        }
    }

    var sidebarSymbol: String? {
        switch source {
        case .theme?, .screenTheme?: "paintpalette"
        default: symbol
        }
    }

    var label: String {
        switch source {
        case .user?, nil: "Yours"
        case let .theme(_, name, edited)?: edited ? "\(name) · Edited" : name
        case let .themeCatchAll(_, name, edited)?: edited ? "\(name) · Edited" : "\(name) · Catch-all"
        case let .screenTheme(screen, _, name)?: "\(screen.name) · \(name)"
        case .profile?: "Profile"
        }
    }

    var symbol: String? {
        switch source {
        case .theme?, .screenTheme?: "sparkle"
        case .themeCatchAll?: "tray.full"
        case .profile?: "person.crop.rectangle.stack"
        case .user?, nil: nil
        }
    }

    /// A sentence that says whose group it is.
    var explanation: String {
        switch source {
        case .user?, nil: "Your group, under every theme"
        case let .theme(_, name, customized)?: customized ? "\(name)’s group, changed by you" : "\(name) groups these automatically"
        case let .themeCatchAll(_, name, edited)?:
            edited ? "\(name)’s catch-all group, changed by you" : "\(name) puts every other widget here"
        case let .screenTheme(screen, _, name)?: "Only \(screen.phrase)’s theme, \(name), has this group"
        case let .profile(name, file)?: "The profile “\(name)” in \(URL(filePath: file).lastPathComponent) defines it"
        }
    }
}

/// A dot in a group's origin color, dashed for a theme's catch-all group.
struct GroupOriginDot: View {
    let origin: GroupOrigin
    var size: CGFloat = 7

    var body: some View {
        Group {
            if origin.dashed {
                Circle().pixelBorder(origin.tint, style: StrokeStyle(lineWidth: 1.5, dash: [1.5, 1.2]))
            } else {
                Circle().fill(origin.tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A group's look in miniature: its background, corners, border and the sheen of Liquid Glass.
struct MiniPillSwatch: View {
    let style: WidgetStyle
    var glass = GlassSettings()
    var width: CGFloat = 20
    var height: CGFloat = 13
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let radius = min(CGFloat(style.cornerRadius ?? 0) * height / 26, height / 2)
        let shape = RoundedRectangle(cornerRadius: radius)
        let visible = style.background?.isVisible(in: colorScheme) ?? false
        shape.fill(style.background?.shapeStyle ?? AnyShapeStyle(Color.clear))
            .overlay {
                if glass.enabled, glass.groups, visible {
                    shape.fill(LinearGradient(colors: [.white.opacity(0.45), .clear], startPoint: .top, endPoint: .center))
                }
            }
            .overlay {
                if let border = style.borderColor, (style.borderWidth ?? 0) > 0 {
                    shape.pixelBorder(border.color, width: 1)
                } else if !visible {
                    shape.pixelBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
                }
            }
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }
}

/// Lays its children out in rows, wrapping to the next row when one doesn't fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        let width = rows.map { row in row.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(row.count - 1, 0)) }.max() ?? 0
        let height = rows.map { $0.map(\.size.height).max() ?? 0 }.reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            let height = row.map(\.size.height).max() ?? 0
            var x = bounds.minX
            for item in row {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (height - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += height + lineSpacing
        }
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[(index: Int, size: CGSize)]] {
        var rows: [[(index: Int, size: CGSize)]] = [[]]
        var used: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if !rows[rows.count - 1].isEmpty, used + spacing + size.width > width {
                rows.append([])
                used = 0
            }
            used += (rows[rows.count - 1].isEmpty ? 0 : spacing) + size.width
            rows[rows.count - 1].append((index, size))
        }
        return rows
    }
}

extension WidgetGroupMember {
    /// The selector in words, as a rule chip shows it: “Type: Battery”, “ID: now-playing”, “All other widgets”.
    func title(names: [String: String] = [:]) -> String {
        if others { return "All other widgets" }
        var parts: [String] = []
        if let type { parts.append("Type: \(WidgetAddCatalog.title(ofType: type))") }
        if let role { parts.append("Role: \(friendly(role.rawValue))") }
        if let id { parts.append("ID: \(names[id] ?? id)") }
        return parts.joined(separator: " · ")
    }

    /// The selector as the bar stage's X-Ray tags it, such as `type: battery`.
    var code: String {
        if others { return "others" }
        return [type.map { "type: \($0)" }, role.map { "role: \($0.rawValue)" }, id.map { "id: \($0)" }].compactMap { $0 }.joined(separator: " ")
    }
}

extension GroupProvenance.Membership {
    /// How the widget is in its group, in a few words: `auto · type: battery`, `auto · catch-all`, `pinned`.
    var caption: String? {
        switch self {
        case .standalone: nil
        case .userGroup: nil
        case let .themeRule(_, rule): rule.map { "auto · \($0.code)" } ?? "auto"
        case .themeCatchAll: "auto · catch-all"
        case .themePinned: "pinned"
        case .brokenOut: "broken out"
        }
    }

    /// The X-Ray tag under the widget on the bar stage.
    func tag(joinedRule: WidgetGroupMember?) -> String? {
        switch self {
        case .standalone: nil
        case .userGroup: joinedRule?.code ?? "custom"
        case let .themeRule(_, rule): rule?.code ?? "rule"
        case .themeCatchAll: "others"
        case .themePinned: "+pinned"
        case .brokenOut: "broken out"
        }
    }

    /// Whether leaving the group means breaking out of a theme's rule rather than leaving a group you put it in.
    var breaksOut: Bool {
        switch self {
        case .themeRule, .themeCatchAll: true
        default: false
        }
    }
}
