import SwiftUI

/// Opens the view marked with `hoverExpansionControls()` beside the other one, its label. A side that draws nothing has
/// no subview here, as when a widget's blocks are all hidden, so the layout finds the sides by their mark, not their place.
struct HoverExpansionLayout: Layout {
    var expansion: CGFloat
    let spacing: CGFloat
    let controlsBefore: Bool

    var animatableData: CGFloat {
        get { expansion }
        set { expansion = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (controls, label) = sides(of: subviews)
        let controlsSize = controls?.sizeThatFits(.unspecified) ?? .zero
        let labelSize = label?.sizeThatFits(.unspecified) ?? .zero
        let gap = controls == nil || label == nil ? 0 : spacing
        return CGSize(width: labelSize.width + (controlsSize.width + gap) * expansion,
                      height: max(controlsSize.height, labelSize.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (controls, label) = sides(of: subviews)
        let controlsSize = controls?.sizeThatFits(.unspecified) ?? .zero
        let labelSize = label?.sizeThatFits(.unspecified) ?? .zero
        let offset = label == nil ? 0 : labelSize.width + spacing
        let x = controlsBefore ? bounds.maxX : bounds.minX
        let anchor: UnitPoint = controlsBefore ? .trailing : .leading
        label?.place(at: CGPoint(x: x, y: bounds.midY), anchor: anchor, proposal: ProposedViewSize(labelSize))
        controls?.place(at: CGPoint(x: controlsBefore ? x - offset : x + offset, y: bounds.midY), anchor: anchor,
                        proposal: ProposedViewSize(controlsSize))
    }

    private func sides(of subviews: Subviews) -> (controls: LayoutSubview?, label: LayoutSubview?) {
        (subviews.first { $0[HoverExpansionControls.self] }, subviews.first { !$0[HoverExpansionControls.self] })
    }
}

private struct HoverExpansionControls: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    /// Marks the side a `HoverExpansionLayout` opens.
    func hoverExpansionControls() -> some View { layoutValue(key: HoverExpansionControls.self, value: true) }
}
