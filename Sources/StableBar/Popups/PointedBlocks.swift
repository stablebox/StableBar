import SwiftUI

/// Where a block of a previewed widget is in its configuration.
struct BlockPath: Hashable, Sendable {
    enum Root: Sendable {
        /// The widget on the bar as a whole, when it has no layout of its own.
        case tile
        case layout, popup
    }

    let root: Root
    /// The place among its parent's blocks at each level, down from the root.
    var steps: [Int] = []
}

/// A block of a preview, for something drawn over it, such as what a click on it opens.
struct PointedBlock {
    let path: BlockPath
    let name: String
    let bounds: Anchor<CGRect>
}

struct PointedBlocks: PreferenceKey {
    static let defaultValue: [PointedBlock] = []
    static func reduce(value: inout [PointedBlock], nextValue: () -> [PointedBlock]) { value += nextValue() }
}

extension EnvironmentValues {
    /// The widget whose blocks a preview reports as `PointedBlocks`.
    @Entry var pointedWidget: String?
}

/// Reports the block's place in a preview; on the bar, `path` is nil and it does nothing.
struct ReportsPointedBlock: ViewModifier {
    let block: PopupBlock
    let path: BlockPath?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let path, let name = path.root == .tile ? "On the bar" : block.partName {
            content.anchorPreference(key: PointedBlocks.self, value: .bounds) { [PointedBlock(path: path, name: name, bounds: $0)] }
        } else {
            content
        }
    }
}

private extension PopupBlock {
    /// What a person calls the block; nil for one that only holds others.
    var partName: String? {
        switch content {
        case let .text(text): text
        case let .field(name): name == "icon" ? "Icon" : fieldTitle(name)
        case let .button(title, _), let .slider(title, _, _, _, _, _, _), let .filledSlider(title, _, _, _, _, _, _, _),
             let .toggle(title, _, _), let .segmented(title, _, _, _): title
        case .symbol: "Icon"
        case .image: "Image"
        case .graph: "Graph"
        case .progress: "Progress bar"
        case .ring: "Ring"
        case .divider: "Line"
        case .battery: "Battery"
        case .systemHalo: "System halo"
        case .networkRates: "Network rates"
        default: nil
        }
    }
}

/// `leavesIn` or `leaves_in` as “Leaves in”.
func fieldTitle(_ name: String) -> String {
    let words = name.replacing(/([a-z0-9])([A-Z])/) { "\($0.1) \($0.2.lowercased())" }.replacing(/[_-]+/, with: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
}
