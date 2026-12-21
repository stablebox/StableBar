import AppKit
import SwiftUI

/// How the preview moves: on springs, or with Reduce Motion by fading alone.
struct WorkspacePreviewMotion {
    let open: Animation
    let close: Animation
    let move: Animation
    /// How large the preview is as it starts growing out of its cell, and as it ends shrinking back in.
    let scale: CGFloat
    /// How far the tiles slide as the preview moves to the next cell.
    let slide: CGFloat

    static var current: WorkspacePreviewMotion {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = Animation.easeOut(duration: 0.15)
            return WorkspacePreviewMotion(open: fade, close: fade, move: fade, scale: 1, slide: 0)
        }
        return WorkspacePreviewMotion(open: .spring(response: 0.3, dampingFraction: 0.82), close: .spring(response: 0.22, dampingFraction: 1),
                                      move: .spring(response: 0.32, dampingFraction: 0.86), scale: 0.94, slide: 10)
    }
}

/// How a preview lays out its tiles: one height for all, each as wide as its window's shape makes it within limits, in
/// rows that wrap at the screen's width.
enum WorkspacePreviewLayout {
    static let tileHeight: CGFloat = 100
    static let widest = tileHeight * 2
    static let spacing: CGFloat = 10

    /// A tile's width for a window of `size`, or of a usual window's shape when its size isn't known yet: from a
    /// portrait window's 3:4 to a wide one's 2:1.
    static func width(of size: CGSize?) -> CGFloat {
        let size = size ?? CGSize(width: 16, height: 10)
        return min(max(tileHeight * size.width / size.height, tileHeight * 0.75), widest).rounded()
    }

    /// The widest the tiles' rows get on a screen `width` points wide, inside the card's margins.
    static func maxWidth(onScreen width: CGFloat) -> CGFloat {
        width - 48
    }

    /// The tiles, by index, in rows as wide as `maxWidth` allows; a tile wider than that still gets a row.
    static func rows(_ widths: [CGFloat], maxWidth: CGFloat) -> [[Int]] {
        var rows: [[Int]] = []
        var width: CGFloat = 0
        for (index, tile) in widths.enumerated() {
            if let row = rows.indices.last, width + spacing + tile <= maxWidth {
                rows[row].append(index)
                width += spacing + tile
            } else {
                rows.append([index])
                width = tile
            }
        }
        return rows
    }
}

/// The preview's window: the card under the cell it grew out of. The window is as wide as the screen, so the card moves
/// along the bar without the window moving; it lets clicks through where it draws nothing.
struct WorkspacePreviewStage: View {
    let preview: WorkspacePreview
    let look: WorkspacePreviewLook
    let store: WorkspaceStore
    /// The window's size.
    let width: CGFloat
    let height: CGFloat
    /// From the bar's edge to the card.
    let gap: CGFloat
    /// Hidden while the bar's flow surface draws the card's glass and grows it out of its cell.
    let backgrounds: PopupBackgrounds
    let motion: WorkspacePreviewMotion
    let owner: WorkspacePreviews

    var body: some View {
        let upward = look.position == .bottom
        WorkspacePreviewPlacement(anchor: preview.anchor, upward: upward, gap: gap, flows: backgrounds.hidden) {
            // The card stops short of the window's far edge by its shadow.
            WorkspacePreviewCard(preview: preview, style: look.style, glass: look.glass, accent: look.accent, store: store,
                                 maxWidth: WorkspacePreviewLayout.maxWidth(onScreen: width), maxHeight: height - gap - 24,
                                 slide: motion.slide, owner: owner, backgrounds: backgrounds)
                .onHover { owner.hoverCard($0) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { owner.cardMoved(to: $0) }
        }
        .scaleEffect(preview.presented || backgrounds.hidden ? 1 : motion.scale, anchor: UnitPoint(x: preview.anchor / width, y: upward ? 1 : 0))
        .opacity(preview.presented ? 1 : 0)
    }
}

/// Puts the card `gap` below the bar's edge, or above it at the bottom, centered on the cell at `anchor` as far as the
/// screen allows, or on the flow surface as its tongue can reach.
private struct WorkspacePreviewPlacement: Layout {
    let anchor: CGFloat
    let upward: Bool
    let gap: CGFloat
    let flows: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let card = subviews[0]
        let size = card.sizeThatFits(.unspecified)
        let x = flows ? bounds.minX + FlowMotion.fit(anchor - size.width / 2, width: size.width, along: bounds.width)
            : min(max(bounds.minX + anchor - size.width / 2, bounds.minX + 8), bounds.maxX - size.width - 8)
        card.place(at: CGPoint(x: x, y: upward ? bounds.maxY - gap - size.height : bounds.minY + gap), proposal: ProposedViewSize(size))
    }
}

/// A preview's card: its workspace's windows as tiles, in the widget's tooltip style.
struct WorkspacePreviewCard: View {
    let preview: WorkspacePreview
    let style: WidgetStyle
    let glass: GlassSettings
    let accent: Color
    let store: WorkspaceStore
    let maxWidth: CGFloat
    /// The tallest the card gets; past it, its tiles scroll.
    var maxHeight = CGFloat.infinity
    var slide: CGFloat = 0
    /// What runs the tiles' clicks, absent where nothing can be clicked, as in a scene.
    var owner: WorkspacePreviews?
    var backgrounds = PopupBackgrounds()
    @State private var appIcons = WorkspaceAppIcons()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let appearance = WidgetAppearance(style, defaults: WidgetStyle())
        // The padding scrolls with the tiles, so the scroll view clips at the card's edge rather than a hovered tile's rise.
        ScrollView {
            WorkspacePreviewSwitchLayout(shown: preview.workspace.name) {
                WorkspacePreviewFlow(maxWidth: maxWidth) {
                    ForEach(preview.workspace.windows) { window in
                        WorkspacePreviewTile(window: window, preview: preview, accent: accent, store: store, appIcons: appIcons, owner: owner)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                    }
                }
                .layoutValue(key: PreviewedWorkspace.self, value: preview.workspace.name)
                .id(preview.workspace.name)
                .transition(WorkspacePreviewSwitch(preview: preview, slide: slide))
            }
            .padding(appearance.paddingHorizontal)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: maxHeight)
        .font(appearance.font)
        .foregroundStyle(appearance.foreground)
        .modifier(PopupBackground(style: style, glass: glass, backgrounds: backgrounds))
        .background {
            // The window has no shadow of its own: it's as wide as the screen.
            if !backgrounds.hidden {
                PopupShadowView(cornerRadius: appearance.cornerRadius, color: .black.opacity(0.3), radius: 10, x: 0, y: 4, inset: 30)
                    .padding(-30)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct PreviewedWorkspace: LayoutValueKey {
    static let defaultValue = ""
}

/// Sizes the card to the workspace it shows, while the tiles of the one it leaves fade out over it.
private struct WorkspacePreviewSwitchLayout: Layout {
    let shown: String

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first { $0[PreviewedWorkspace.self] == shown }?.sizeThatFits(.unspecified) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
        }
    }
}

/// How one workspace's tiles give way to the next as the preview moves, in step with the spring that moves the card: the
/// leaving tiles fade out early and the arriving ones late, each sliding the way the pointer went.
private struct WorkspacePreviewSwitch: Transition {
    let preview: WorkspacePreview
    let slide: CGFloat

    func body(content: Content, phase: TransitionPhase) -> some View {
        // Read as the switch starts, so tiles that arrived from one side leave toward the other.
        let offset = switch phase {
        case .willAppear: preview.direction * slide
        case .identity: 0.0
        case .didDisappear: -preview.direction * slide
        }
        content.modifier(WorkspacePreviewSwitchStep(shown: phase.isIdentity ? 1 : 0, offset: offset))
    }
}

private struct WorkspacePreviewSwitchStep: ViewModifier, Animatable {
    var shown: Double
    var offset: CGFloat

    nonisolated var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(shown, offset) }
        set { (shown, offset) = (newValue.first, newValue.second) }
    }

    func body(content: Content) -> some View {
        content.opacity(shown * shown * shown).offset(x: offset)
    }
}

/// Places tiles in the rows `WorkspacePreviewLayout.rows` gives, each row centered.
private struct WorkspacePreviewFlow: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = WorkspacePreviewLayout.rows(sizes.map(\.width), maxWidth: maxWidth)
        return CGSize(width: rows.map { width(of: $0, sizes) }.max() ?? 0,
                      height: rows.map { height(of: $0, sizes) }.reduce(0, +) + WorkspacePreviewLayout.spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        for row in WorkspacePreviewLayout.rows(sizes.map(\.width), maxWidth: maxWidth) {
            var x = bounds.midX - width(of: row, sizes) / 2
            for index in row {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sizes[index]))
                x += sizes[index].width + WorkspacePreviewLayout.spacing
            }
            y += height(of: row, sizes) + WorkspacePreviewLayout.spacing
        }
    }

    private func width(of row: [Int], _ sizes: [CGSize]) -> CGFloat {
        row.map { sizes[$0].width }.reduce(0, +) + WorkspacePreviewLayout.spacing * CGFloat(row.count - 1)
    }

    private func height(of row: [Int], _ sizes: [CGSize]) -> CGFloat {
        row.map { sizes[$0].height }.max()!
    }
}

/// A window's tile: its capture, or its app's icon until the capture arrives or when there is none, over its app and
/// title. Hovered, it lifts, shows the whole title and, for a window manager that can, buttons that close or minimize it.
private struct WorkspacePreviewTile: View {
    let window: WorkspaceWindow
    let preview: WorkspacePreview
    let accent: Color
    let store: WorkspaceStore
    let appIcons: WorkspaceAppIcons
    let owner: WorkspacePreviews?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hovered = preview.hovered == window.id
        let width = WorkspacePreviewLayout.width(of: preview.sizes[window.id])
        let shape = RoundedRectangle(cornerRadius: 6)
        VStack(spacing: 6) {
            picture(width: width, shape: shape)
                .overlay {
                    if window.isFocused { shape.pixelBorder(accent, width: 2).allowsHitTesting(false) }
                }
                .overlay(alignment: .bottom) {
                    if hovered && !window.title.isEmpty {
                        Text(window.title)
                            .font(.caption)
                            .lineLimit(3)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity)
                            .background(.regularMaterial)
                            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6))
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if hovered && store.source.closesWindows {
                        HStack(spacing: 5) {
                            windowButton("xmark", color: Color(nsColor: .systemRed), label: "Close") { owner?.close(window) }
                            windowButton("minus", color: Color(nsColor: .systemYellow), label: "Minimize") { owner?.minimize(window) }
                        }
                        .padding(4)
                        .background(.regularMaterial, in: Capsule())
                        .padding(4)
                        .transition(.opacity)
                    }
                }
                .offset(y: hovered && !reduceMotion ? -3 : 0)
                .shadow(color: .black.opacity(hovered ? 0.3 : 0), radius: hovered ? 6 : 0, y: hovered ? 4 : 0)
            HStack(spacing: 4) {
                icon(size: 14)
                Text(window.title.isEmpty ? window.app.name : window.title).lineLimit(1)
            }
            .frame(width: width)
            // The band over the hovered tile shows the whole title.
            .opacity(hovered && !window.title.isEmpty ? 0 : 1)
            .contentShape(Rectangle())
            .onTapGesture { owner?.click(window) }
            .accessibilityHidden(true)
        }
        // The lift window carries the tile while it's dragged; its place stays until it lands or comes back.
        .opacity(store.windowDrag.lifted?.windows.contains(window.id) == true ? 0 : 1)
        .onHover { inside in
            if inside { preview.hovered = window.id } else if preview.hovered == window.id { preview.hovered = nil }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovered)
    }

    @ViewBuilder private func picture(width: CGFloat, shape: RoundedRectangle) -> some View {
        let button = Button { owner?.click(window) } label: {
            ZStack {
                shape.fill(.foreground.opacity(0.08)).overlay { icon(size: 40) }
                if let thumbnail = preview.thumbnails[window.id] {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                }
            }
            .frame(width: width, height: WorkspacePreviewLayout.tileHeight)
            .clipShape(shape)
            .animation(.easeOut(duration: 0.2), value: preview.thumbnails[window.id] != nil)
        }
        .buttonStyle(.plain)
        .help(window.title)
        .accessibilityLabel(window.title.isEmpty ? window.app.name : "\(window.title), \(window.app.name)")
        .accessibilityAddTraits(window.isFocused ? .isSelected : [])
        .accessibilityActions {
            if store.source.closesWindows {
                Button("Close") { owner?.close(window) }
                Button("Minimize") { owner?.minimize(window) }
            }
        }
        if store.source.supportsWindowMoves {
            WorkspaceWindowDragSource(store: store, windows: [window], inPreview: true,
                                      size: CGSize(width: width, height: WorkspacePreviewLayout.tileHeight),
                                      action: { owner?.click(window) }) {
                button
            }
        } else {
            button
        }
    }

    private func windowButton(_ symbol: String, color: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 13, height: 13)
                .overlay { Image(systemName: symbol).font(.system(size: 7, weight: .bold)).foregroundStyle(.black.opacity(0.6)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(window.title.isEmpty ? window.app.name : window.title)")
    }

    @ViewBuilder private func icon(size: CGFloat) -> some View {
        if let image = appIcons.image(for: window.app.bundleID, size: NSSize(width: size, height: size), scale: displayScale) {
            Image(nsImage: image)
        }
    }
}
