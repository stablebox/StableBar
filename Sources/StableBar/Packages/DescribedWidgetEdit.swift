import Foundation

/// The colors a part of a described widget can get with a click, each readable in light and in dark.
enum PartColor: String, CaseIterable {
    case red, orange, green, blue

    var hex: (light: String, dark: String) {
        switch self {
        case .red: ("#D9382E", "#FF6B57")
        case .orange: ("#B25E00", "#FF9F0A")
        case .green: ("#1F7A34", "#30D158")
        case .blue: ("#0A66D6", "#4DA3FF")
        }
    }

    var value: ConfigurationValue { .object(["light": .string(hex.light), "dark": .string(hex.dark)]) }
}

/// Changes to one block of a described widget that need no assistant: its color, bold, or leaving it out.
struct DescribedWidgetEdit: Equatable {
    let name: String
    private let files: DescribedWidgetFiles
    private let root: ConfigurationValue
    private let steps: [Step]
    let original: [String: ConfigurationValue]
    private(set) var block: [String: ConfigurationValue]
    private(set) var isHidden = false

    fileprivate enum Step: Equatable { case key(String), item(Int) }

    /// Nil when `config.json` doesn't have the block itself, such as when it comes from a template.
    init?(_ path: BlockPath, name: String, in files: DescribedWidgetFiles) {
        guard let root = try? JSONDecoder().decode(ConfigurationValue.self, from: Data(files.config.utf8)),
              case let .object(widget)? = root[[.key("widgets"), .item(0)]] else { return nil }
        var steps: [Step] = [.key("widgets"), .item(0)]
        switch path.root {
        case .tile: break
        case .layout: steps.append(.key("layout"))
        case .popup:
            if widget["popup"] == nil, case let .string(popup)? = widget["popupName"] {
                steps = [.key("popups"), .key(popup), .key("layout")]
            } else {
                steps += [.key("popup"), .key("layout")]
            }
        }
        for index in path.steps {
            guard case let .object(parent)? = root[steps[...]] else { return nil }
            // A list has one row, which draws each of its entries.
            steps += parent["children"] == nil ? [.key("row")] : [.key("children"), .item(index)]
        }
        guard case let .object(block)? = root[steps[...]] else { return nil }
        self.name = name
        self.files = files
        self.root = root
        self.steps = steps
        original = block
        self.block = block
    }

    private var type: String { if case let .string(type)? = original["type"] { type } else { "" } }

    private var colorKey: String? {
        // The widget itself, or a block.
        if steps.count == 2 { return "foreground" }
        return switch type {
        case "text", "field", "symbol", "button": "foreground"
        case "graph", "progress", "ring": "accent"
        default: nil
        }
    }

    var takesColor: Bool { colorKey != nil }
    var takesBold: Bool { steps.count == 2 || ["text", "field", "button"].contains(type) }
    var canHide: Bool { if case .item? = steps.last { steps.count > 2 } else { false } }

    var color: PartColor? { PartColor.allCases.first { $0.value == Self.style(of: block)[colorKey ?? ""] } }
    var isBold: Bool { Self.isBold(block) }

    /// Gives the block `color`, or when it has that already, its first color again.
    mutating func toggle(_ color: PartColor) {
        let first = Self.style(of: original)[colorKey!]
        set(colorKey!, to: self.color != color ? color.value : first == color.value ? nil : first)
    }

    mutating func toggleBold() {
        let wasBold = Self.isBold(original)
        set("fontWeight", to: isBold == wasBold ? .string(wasBold ? "regular" : "bold") : Self.style(of: original)["fontWeight"])
    }

    mutating func hide() { isHidden = true }

    private mutating func set(_ property: String, to value: ConfigurationValue?) {
        var style = Self.style(of: block)
        style[property] = value
        block["style"] = style.isEmpty && original["style"] == nil ? nil : .object(style)
    }

    private static func style(of block: [String: ConfigurationValue]) -> [String: ConfigurationValue] {
        if case let .object(style)? = block["style"] { style } else { [:] }
    }

    private static func isBold(_ block: [String: ConfigurationValue]) -> Bool {
        if case let .string(weight)? = style(of: block)["fontWeight"] { ["semibold", "bold"].contains(weight) } else { false }
    }

    /// What changed, for the widget's history; empty when nothing did.
    var summary: String {
        if isHidden { return "Hidden" }
        var changes: [String] = []
        if let colorKey, Self.style(of: block)[colorKey] != Self.style(of: original)[colorKey] { changes.append(color?.rawValue ?? "no color") }
        if isBold != Self.isBold(original) { changes.append(isBold ? "bold" : "not bold") }
        let text = changes.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    func edited() throws -> DescribedWidgetFiles {
        guard case let .object(document) = root.setting(isHidden ? nil : .object(block), at: steps[...]) else { return files }
        return DescribedWidgetFiles(package: files.package, config: String(decoding: try configurationData(document), as: UTF8.self),
                                    sample: files.sample, script: files.script)
    }
}

private extension ConfigurationValue {
    subscript(steps: ArraySlice<DescribedWidgetEdit.Step>) -> ConfigurationValue? {
        guard let step = steps.first else { return self }
        return switch (self, step) {
        case let (.object(object), .key(key)): object[key]?[steps.dropFirst()]
        case let (.array(array), .item(index)): array.indices.contains(index) ? array[index][steps.dropFirst()] : nil
        default: nil
        }
    }

    /// The value with `value` at `steps`, or without what's there when it's nil.
    func setting(_ value: ConfigurationValue?, at steps: ArraySlice<DescribedWidgetEdit.Step>) -> ConfigurationValue? {
        guard let step = steps.first else { return value }
        switch (self, step) {
        case (.object(var object), let .key(key)):
            object[key] = object[key]?.setting(value, at: steps.dropFirst())
            return .object(object)
        case (.array(var array), let .item(index)):
            if let item = array[index].setting(value, at: steps.dropFirst()) { array[index] = item } else { array.remove(at: index) }
            return .array(array)
        default: return self
        }
    }
}
