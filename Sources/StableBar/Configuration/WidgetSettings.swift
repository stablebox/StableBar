import Foundation

enum WidgetClickControl: Equatable {
    case hidden, choices, explanation(String), appleMenu(AppleMenuClick)
}

enum WidgetClickChoice: String, CaseIterable {
    case nothing, application, webPage, advanced

    var title: String {
        switch self {
        case .nothing: "Nothing"
        case .application: "Open an app…"
        case .webPage: "Open a web page…"
        case .advanced: "Custom action"
        }
    }

    static func explanation(for widget: WidgetConfiguration, output: ScriptOutput? = nil) -> String? {
        if widget.content == .workspaces { return "Clicking a workspace switches to it." }
        if case .appMenu = widget.content { return "Clicking a menu opens it." }
        if widget.content == .controlCenter { return "Clicking it opens Control Center." }
        if case .menuBarItems = widget.content { return "Clicking it lists the items in the macOS menu bar." }
        var actions: [String] = []
        if widget.onClick != nil || output?.onClick != nil { actions.append("runs a command") }
        if widget.popup != nil || widget.popupName != nil { actions.append("opens a popup") }
        if widget.menu != nil || output?.menu != nil { actions.append("opens a menu") }
        if !actions.isEmpty { return "This widget \(actions.joined(separator: " and ")). Change it with Edit as JSON in the More menu." }
        if widget.open == nil, widget.content == .provider(DataSourceType.inputSource.name) { return "Clicking it switches to the next input source." }
        if let open = widget.open, case .url(let url) = OpenTarget(open), !["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            return "This widget opens a link. Change it with Edit as JSON in the More menu."
        }
        if widget.content == .stableBar, widget.open == nil { return "Clicking it opens Settings." }
        return nil
    }

    static func control(for widget: WidgetConfiguration, output: ScriptOutput? = nil) -> WidgetClickControl {
        if widget.content == .spacer { return .hidden }
        if let explanation = explanation(for: widget, output: output) { return .explanation(explanation) }
        if case let .appleMenu(click) = widget.content {
            return widget.open == nil ? .appleMenu(click) : .explanation("This widget opens an app or a web page instead. Change it with Edit as JSON in the More menu.")
        }
        return .choices
    }

    static func current(for widget: WidgetConfiguration, output: ScriptOutput? = nil) -> Self {
        if control(for: widget, output: output) != .choices { return .advanced }
        guard let open = widget.open, let target = OpenTarget(open) else { return .nothing }
        switch target {
        case .application: return .application
        case .url: return .webPage
        }
    }

    func properties(for widget: WidgetConfiguration, value: String? = nil, output: ScriptOutput? = nil) throws -> [String: ConfigurationValue] {
        guard Self.control(for: widget, output: output) == .choices else {
            throw CommandFailure(message: "Change this widget’s click action with Edit as JSON in the More menu.")
        }
        switch self {
        case .nothing: return ["open": .null]
        case .application:
            guard let value, case .application = OpenTarget(value) else {
                throw CommandFailure(message: "Choose an application with a bundle identifier.")
            }
            return ["open": .string(value)]
        case .webPage:
            guard let value, let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host, !host.isEmpty else {
                throw CommandFailure(message: "Enter a web address beginning with https:// or http://.")
            }
            return ["open": .string(value)]
        case .advanced: throw CommandFailure(message: "Change this widget’s click action with Edit as JSON in the More menu.")
        }
    }
}

enum WidgetScreenChoice: String, CaseIterable {
    case all, active, main, builtIn, external, monitor, vertical, notched, unnotched, several, specific

    var title: String {
        switch self {
        case .all: "All screens"
        case .active: "The active screen"
        case .main: "The main screen"
        case .builtIn: "The built-in screen"
        case .external: "External screens"
        case .monitor: "Landscape monitors"
        case .vertical: "Vertical monitors"
        case .notched: "Screens with a notch"
        case .unnotched: "Screens without a notch"
        case .several: "Several kinds of screens"
        case .specific: "Specific screens"
        }
    }

    init(_ selection: DisplaySelection) {
        switch selection {
        case .all: self = .all
        case .active: self = .active
        case .main: self = .main
        case .builtIn: self = .builtIn
        case .external: self = .external
        case .monitor: self = .monitor
        case .vertical: self = .vertical
        case .notched: self = .notched
        case .unnotched: self = .unnotched
        case .any: self = .several
        case .ids: self = .specific
        }
    }

    var properties: [String: ConfigurationValue]? {
        switch self {
        case .specific: nil
        case .several: ["display": .array(ScreenKind.allCases.map { .string($0.selection) })]
        default: ["display": .string(rawValue)]
        }
    }
}

struct WidgetClockFormat {
    let title: String
    let value: String

    static let common = [
        Self(title: "24-hour time", value: "HH:mm"),
        Self(title: "12-hour time", value: "h:mm a"),
        Self(title: "Time with seconds", value: "HH:mm:ss"),
        Self(title: "Day and time", value: "EEE HH:mm"),
        Self(title: "Date and time", value: "EEE d MMM  HH:mm"),
        Self(title: "Date", value: "EEE d MMM"),
        Self(title: "Short date", value: "d MMM"),
        Self(title: "Full date", value: "EEEE d MMMM"),
        Self(title: "Date + 12-hour time", value: "EEE d MMM  h:mm a"),
        Self(title: "Date + seconds", value: "EEE d MMM  HH:mm:ss")
    ]

    func sample(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = value
        return formatter.string(from: date)
    }
}

/// A `layout` that Settings offers by name for a clock or a calendar widget. `null` is the widget's default layout.
struct WidgetLayoutChoice: Equatable {
    let title: String
    let layout: ConfigurationValue

    /// The clock's date and time in the theme's `secondary` and `time` roles.
    static let dateAndTimeApart = Self(title: "Date and time apart", layout: decoded(#"""
        {
          "type": "row",
          "children": [{ "type": "field", "field": "date", "role": "secondary" }, { "type": "field", "field": "time", "role": "time" }]
        }
        """#))

    /// The next meeting with its start, a countdown in the warning color before it starts, a green dot and the minutes
    /// left while it runs, and a Join button for its link. Without Calendar access, the provider's text says so.
    static let countdownAndJoin = Self(title: "Countdown and Join", layout: decoded(#"""
        {
          "type": "row", "hideWhen": { "field": "phase", "equals": "none" }, "style": { "spacing": 6 },
          "children": [
            { "type": "symbol", "name": "calendar", "hideWhen": { "field": "phase", "equals": "live" } },
            {
              "type": "symbol", "name": "circle.fill", "showWhen": { "field": "phase", "equals": "live" },
              "style": { "iconSize": 7, "foreground": { "light": "#28a745", "dark": "#30d158" } }
            },
            { "type": "field", "field": "text", "hideWhen": { "field": "access", "equals": "granted" } },
            { "type": "field", "field": "title", "hideWhenEmpty": "title", "style": { "maxWidth": 170 } },
            { "type": "field", "field": "start", "role": "secondary", "showWhen": { "field": "phase", "equals": "later" } },
            {
              "type": "row", "showWhen": [{ "field": "phase", "equals": "soon" }, { "field": "phase", "equals": "now" }],
              "style": { "spacing": 3, "foreground": "@token.warning" },
              "children": [{ "type": "text", "text": "in" }, { "type": "field", "field": "minutes" }, { "type": "text", "text": "min" }]
            },
            {
              "type": "row", "showWhen": { "field": "phase", "equals": "live" }, "role": "secondary", "style": { "spacing": 3 },
              "children": [{ "type": "field", "field": "minutes" }, { "type": "text", "text": "min left" }]
            },
            {
              "type": "text", "text": "Join", "hideWhenEmpty": "joinCommand", "hideWhen": { "field": "phase", "equals": "later" },
              "onClickField": "joinCommand",
              "style": {
                "background": { "light": "#34c75938", "dark": "#30d15847" }, "cornerRadius": 8,
                "paddingHorizontal": 8, "paddingVertical": 2, "fontWeight": "semibold"
              }
            }
          ]
        }
        """#))

    /// Mirrored activity sparkline beside the stacked compact rates.
    static let networkSparklineAndStacked = Self(title: "Stacked with sparkline", layout: decoded(#"""
        {
          "type": "row",
          "children": [
            { "type": "graph", "height": 16, "source": "downloadActivity", "mirrorSource": "uploadActivity", "lineWidth": 1.2, "style": { "width": 34 } },
            { "type": "networkRates" }
          ]
        }
        """#))

    /// Mirrored activity sparkline without numbers on the bar.
    static let networkSparklineOnly = Self(title: "Sparkline only", layout: decoded(#"""
        {
          "type": "row",
          "children": [
            { "type": "graph", "height": 16, "source": "downloadActivity", "mirrorSource": "uploadActivity", "lineWidth": 1.2, "style": { "width": 42 } }
          ]
        }
        """#))

    /// Classic single-line network readout with its icon.
    static let networkInline = Self(title: "Inline", layout: decoded(#"""
        {
          "type": "row",
          "children": [
            { "type": "symbol", "source": "icon" },
            { "type": "field", "field": "text" }
          ]
        }
        """#))

    static let clock = [Self(title: "One text", layout: .null), dateAndTimeApart]
    static let calendar = [Self(title: "Title and countdown", layout: .null), countdownAndJoin]
    static let network = [Self(title: "Stacked", layout: .null), networkSparklineAndStacked, networkSparklineOnly, networkInline]

    /// The `layout` that shows this choice in place of `earlier`. Editing merges a new layout into the old one, so this
    /// clears what only `earlier` sets, such as a `transition`, which a row refuses. Its `style` stays.
    func layout(replacing earlier: ConfigurationValue?) -> ConfigurationValue {
        guard case let .object(properties) = layout, case let .object(old)? = earlier else { return layout }
        let cleared = old.keys.filter { $0 != "style" && properties[$0] == nil }.map { ($0, ConfigurationValue.null) }
        return .object(properties.merging(cleared) { $1 })
    }

    /// `layout` without the properties an edit cleared.
    static func withoutCleared(_ layout: ConfigurationValue) -> ConfigurationValue {
        guard case let .object(properties) = layout else { return layout }
        return .object(properties.filter { $0.value != .null })
    }

    /// The choice a loaded widget's `layout` shows, or nil for a custom one. Loading replaces token references, so each
    /// choice is compared with the same `tokens` in place. Plain row presets keep matching when a top-level `style` is
    /// present on the row.
    static func current(_ layout: ConfigurationValue?, in choices: [Self], tokens: [String: ConfigurationValue]) -> Self? {
        let candidate = withoutCleared(layout ?? .null)
        return choices.first { choice in
            guard let resolved = try? substituteConfigurationReferences(choice.layout, prefix: "@token.", values: tokens) else { return false }
            if resolved == candidate { return true }
            guard case let .object(choiceObj) = resolved, Set(choiceObj.keys) == ["type", "children"],
                  choiceObj["type"] == .string("row"),
                  case let .object(layoutObj) = candidate, layoutObj["type"] == .string("row"),
                  Set(layoutObj.keys).isSubset(of: ["type", "children", "style"]) else { return false }
            return layoutObj["children"] == choiceObj["children"]
        }
    }

    private static func decoded(_ json: String) -> ConfigurationValue {
        try! JSONDecoder().decode(ConfigurationValue.self, from: Data(json.utf8))
    }
}

/// How a battery, sound, system or disk widget shows its values. `sources` names them: `percent` for
/// battery, whose icon is its battery block, `volume` for sound, `cpu`, `memory` and `gpu`, in
/// the order shown, for system, and `disk` for disk.
enum WidgetMetricDisplay: String, CaseIterable {
    case standard, changes, icon, value, meter, labelValueMeter, ring, graph, halo, custom

    var title: String {
        switch self {
        case .standard: "Icon and value"
        case .changes: "Icon, value on change"
        case .icon: "Icon only"
        case .value: "Value only"
        case .meter: "Meter and value"
        case .labelValueMeter: "Label, value and meter"
        case .ring: "Ring and value"
        case .graph: "Graph and value"
        case .halo: "System halo"
        case .custom: "Custom layout"
        }
    }

    /// The choices for `source`, its default first: battery's shows only its battery, with the
    /// percentage in its tooltip, sound's shows the volume only after a change, so it adds that, and
    /// system's draws a graph (and adds the circular System halo combining Disk, CPU and Memory).
    /// Disk keeps no history to graph. The others keep icon and value as a layout of their own.
    static func choices(for source: String) -> [Self] {
        switch source {
        case "percent": [.icon] + allCases.filter { $0 != .changes && $0 != .icon && $0 != .halo }
        case "volume": [.changes] + allCases.filter { $0 != .changes && $0 != .halo }
        case "cpu", "memory", "gpu": [.graph] + allCases.filter { $0 != .changes && $0 != .graph }
        case "disk": allCases.filter { $0 != .changes && $0 != .graph && $0 != .halo }
        default: allCases.filter { $0 != .changes && $0 != .halo }
        }
    }

    /// The `layout` for the circular System halo, wrapped in a plain row so switching display choices
    /// replaces `children` cleanly without leaving properties behind.
    static func haloLayout(textured: Bool) -> ConfigurationValue {
        var block: [String: ConfigurationValue] = ["type": .string("systemHalo")]
        if textured { block["texture"] = .bool(true) }
        return .object(["type": .string("row"), "children": .array([.object(block)])])
    }

    /// Whether a System halo layout opts into the diagonal `///` hatch texture.
    static func haloTextured(_ layout: ConfigurationValue?) -> Bool {
        guard let block = haloBlock(in: layout) else { return false }
        return block["texture"] == .bool(true)
    }

    private static func haloBlock(in layout: ConfigurationValue?) -> [String: ConfigurationValue]? {
        guard case let .object(properties)? = layout, properties["type"] == .string("row"),
              case let .array(children)? = properties["children"], children.count == 1,
              case let .object(block) = children[0], block["type"] == .string("systemHalo") else { return nil }
        let allowedKeys: Set<String> = ["type", "texture"]
        guard Set(block.keys).isSubset(of: allowedKeys) else { return nil }
        if let texture = block["texture"], texture != .bool(true), texture != .bool(false) { return nil }
        return block
    }

    /// The `layout` that shows this choice, `null` for the default layout, or nil for a custom one.
    func layout(for sources: [String]) -> ConfigurationValue? {
        switch self {
        case .changes: return .null
        case .graph where sources == ["cpu"]: return .null
        case .icon where sources == ["percent"]: return .null
        case .standard where sources == ["disk"]: return .null
        case .halo: return Self.haloLayout(textured: false)
        case .custom: return nil
        case .labelValueMeter:
            // A plain row on top, like the other choices: editing merges a new layout into the old one, so a top-level
            // style here would stay behind on the next choice.
            let columns = sources.map(metricColumn)
            let content = columns.count == 1 ? columns[0]
                : .object(["type": .string("row"), "style": .object(["spacing": .number(14)]), "children": .array(columns)])
            return .object(["type": .string("row"), "children": .array([content])])
        default: return .object(["type": .string("row"), "children": .array(sources.flatMap(blocks))])
        }
    }

    private func blocks(for source: String) -> [ConfigurationValue] {
        var symbol: [String: ConfigurationValue] = switch source {
        case "memory": ["type": .string("symbol"), "name": .string("memorychip")]
        case "gpu": ["type": .string("symbol"), "name": .string("cube.transparent")]
        default: ["type": .string("symbol"), "source": .string("icon")]
        }
        let icon: ConfigurationValue = source == "percent" ? .object(["type": .string("battery")]) : .object(symbol)
        let text = Self.valueBlock(for: source)
        switch self {
        case .icon: return [icon]
        case .value: return [text]
        case .meter:
            return [.object(["type": .string("progress"), "source": .string(source), "height": .number(4),
                             "style": .object(["width": .number(40)])]), icon, text]
        case .graph:
            var graph: [String: ConfigurationValue] = ["type": .string("graph"), "height": .number(16), "style": .object(["width": .number(40)])]
            // A graph without a source draws the history of the provider's `value`, which is CPU for system.
            if source == "memory" || source == "gpu" { graph["source"] = .string(source) }
            return [.object(graph), icon, text]
        case .ring:
            // A ring holds a symbol: battery's battery block doesn't fit inside one.
            symbol["style"] = .object(["iconSize": .number(8.5)])
            return [.object(["type": .string("ring"), "source": .string(source), "lineWidth": .number(2), "role": .string("meter"),
                             "style": .object(["iconSize": .number(18)]), "children": .array([.object(symbol)])]), text]
        default: return [icon, text]
        }
    }

    private static func valueBlock(for source: String) -> ConfigurationValue {
        source == "memory" || source == "gpu"
            ? .object(["type": .string("row"), "style": .object(["spacing": .number(0)]), "children": .array([
                .object(["type": .string("field"), "field": .string(source)]), .object(["type": .string("text"), "text": .string("%")])
            ])])
            : .object(["type": .string("field"), "field": .string("text")])
    }

    /// A label and value over a meter. The widths are minimums: 100% fits 37 points in Built-in's and Fern's fonts, and a
    /// theme with a larger or bolder font, such as Catppuccin's 13 pt medium, widens the column instead of cutting it.
    private func metricColumn(for source: String) -> ConfigurationValue {
        let label = ["percent": "BAT", "volume": "VOL", "cpu": "CPU", "memory": "MEM", "gpu": "GPU", "disk": "DISK"][source] ?? source.uppercased()
        var value = Self.valueBlock(for: source)
        if case var .object(properties) = value {
            var style: [String: ConfigurationValue] = [:]
            if case let .object(existing)? = properties["style"] { style = existing }
            style["minWidth"] = .number(37)
            properties["style"] = .object(style)
            properties["alignment"] = .string("trailing")
            value = .object(properties)
        }
        return .object(["type": .string("column"), "style": .object(["spacing": .number(1), "minWidth": .number(73)]), "children": .array([
            .object(["type": .string("row"), "style": .object(["spacing": .number(0)]), "children": .array([
                .object(["type": .string("text"), "text": .string(label), "role": .string("key"), "alignment": .string("leading"),
                         "style": .object(["fontWeight": .string("medium"), "minWidth": .number(36)])]), value
            ])]),
            .object(["type": .string("column"), "style": .object(["paddingTop": .number(2)]), "children": .array([
                .object(["type": .string("progress"), "source": .string(source), "height": .number(4), "role": .string("meter")])
            ])])
        ])])
    }

    static func current(_ layout: ConfigurationValue?, sources: [String]) -> Self {
        if layout == nil || layout == .null { return choices(for: sources[0])[0] }
        if choices(for: sources[0]).contains(.halo), haloBlock(in: layout) != nil { return .halo }
        guard case let .object(properties) = layout, properties["type"] == .string("row") else { return .custom }
        return choices(for: sources[0]).first {
            guard case let .object(candidate)? = $0.layout(for: sources) else { return false }
            return candidate["children"] == properties["children"]
        } ?? .custom
    }
}

/// What a System monitor widget shows, in order.
enum WidgetSystemMetrics: CaseIterable {
    case cpu, memory, gpu, cpuAndMemory, memoryAndCPU, cpuAndGPU, cpuMemoryAndGPU

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .gpu: "GPU"
        case .cpuAndMemory: "CPU and memory"
        case .memoryAndCPU: "Memory and CPU"
        case .cpuAndGPU: "CPU and GPU"
        case .cpuMemoryAndGPU: "CPU, memory and GPU"
        }
    }

    var sources: [String] {
        switch self {
        case .cpu: ["cpu"]
        case .memory: ["memory"]
        case .gpu: ["gpu"]
        case .cpuAndMemory: ["cpu", "memory"]
        case .memoryAndCPU: ["memory", "cpu"]
        case .cpuAndGPU: ["cpu", "gpu"]
        case .cpuMemoryAndGPU: ["cpu", "memory", "gpu"]
        }
    }

    /// The metrics whose display choices include `layout`, CPU for a custom one.
    static func current(_ layout: ConfigurationValue?) -> Self {
        allCases.first { WidgetMetricDisplay.current(layout, sources: $0.sources) != .custom } ?? .cpu
    }
}
