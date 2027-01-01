import SwiftUI

struct WorkspaceView: View {
    let workspaceStore: WorkspaceStore
    let monitor: Int
    let appearance: WidgetAppearance
    var padding = EdgeInsets()
    var configuration: WorkspaceConfiguration?
    let animation: WidgetAnimation
    var agentColors = AgentStatusColors([:])
    var defaults = WidgetStyle()
    var modeAliases: [String: String] = [:]
    var widgetID = ""
    var allowsWindowDragging = true
    /// How the window previews look and open, on a bar; without it, they don't.
    var previewLook: WorkspacePreviewLook?
    var appNameTooltip: (Bool, String, NSView) -> Void = { _, _, _ in }
    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Namespace private var selection
    @State private var hoveredWorkspace: String?
    @State private var appIcons = WorkspaceAppIcons()
    @State private var magnifier = WorkspaceMagnifier()
    @State private var previews = WorkspacePreviews()
    /// Whether a drag shows the empty workspaces it can drop on. Set in an animation, so the widgets beside this one
    /// in its group slide aside as the cells come and go, not only the cells.
    @State private var showsDropTargets = false

    var body: some View {
        let workspaces = workspaceStore.workspaces(on: monitor,
            showEmpty: configuration?.showEmpty == true || showsDropTargets,
            hideApps: (configuration?.hideApps ?? []) + DockedApps.shared.bundleIDs, hideWorkspaces: configuration?.hideWorkspaces ?? [],
            order: configuration?.order ?? [])
        let indicator = configuration?.indicator ?? .background
        HStack(spacing: appearance.spacing) {
            ForEach(workspaces) { workspace in
                let mode = configuration?.usesModeStates == true
                    ? ModePresentation(mode: workspaceStore.mode, aliases: modeAliases) : ModePresentation()
                let styles = configuration?.cellStyle(WorkspaceState(workspace), mode: mode) ?? WorkspaceCellStyle()
                let hovered = hoveredWorkspace == workspace.name
                let style = styles.label(hovered: hovered)
                let show = style.show ?? .both
                let glyph = styles.glyph(hovered: hovered)
                let zoomedBelow = magnification.map { (glyph.height ?? 14) * ($0 - 1) } ?? 0
                let textColor = style.foreground?.color ?? (workspace.isFocused ? appearance.accentText : appearance.foreground)
                let showsApps = configuration?.showApps != false && (show == .both || show == .apps)
                let room = showsApps ? dropRoom(for: workspace, glyph: glyph, spacing: style.spacing ?? 4) : nil
                let left = showsApps ? leftWidth(in: workspace, spacing: style.spacing ?? 4) : 0
                let highlight = configuration?.focusedWindowStyle
                    .map { $0.resolved(for: StyleStates(workspace: WorkspaceState(workspace), mode: mode, hover: hovered)) }
                    .map { FocusedWindowHighlight(style: $0, color: textColor, magnifying: magnifying,
                                                  shape: cellShape($0, over: styles.resting)) }
                HStack(spacing: style.spacing ?? 4) {
                    if show == .both || show == .label {
                        Button { workspaceStore.select(workspace) } label: {
                            HStack(spacing: style.spacing ?? 4) {
                                Text(workspace.label)
                                if let layout = workspace.layout, let glyph = configuration?.layoutGlyphs?[layout] {
                                    Text(glyph)
                                }
                            }
                        }
                        .magnified(.label, by: magnifier, upTo: magnification)
                        .help("Switch to workspace \(workspace.label)")
                        .accessibilityLabel("Workspace \(workspace.label)\(workspace.isFocused ? ", focused" : workspace.isVisible ? ", visible" : "")")
                        .accessibilityValue(layoutValue(for: workspace))
                        .accessibilityAddTraits(workspace.isFocused ? .isSelected : [])
                    }
                    if showsApps {
                        if configuration?.windows == true {
                            ForEach(workspace.windows) { window in
                                windowButton(windows: [window], in: workspace, icon: iconStyle(glyph, window.isFocused ? highlight : nil), below: zoomedBelow, action: { workspaceStore.focus(window) }) {
                                    HStack(spacing: style.spacing ?? 4) {
                                        appIcon(window.app, named: window.title.isEmpty ? window.app.name : window.title, style: glyph,
                                                color: textColor, spacing: style.spacing ?? 4, highlight: window.isFocused ? highlight : nil)
                                        if window.stackIndex > 0 {
                                            Text(String(window.stackIndex)).magnified(.label, by: magnifier, upTo: magnification)
                                        }
                                        if let length = configuration?.titleLength, length > 0 {
                                            Text(String(window.title.prefix(length))).magnified(.label, by: magnifier, upTo: magnification)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .accessibilityLabel("\(window.app.name): \(window.title)\(window.stackIndex > 0 ? ", stack position \(window.stackIndex)" : "")\(window.isFocused ? ", focused" : "")")
                                .accessibilityAddTraits(window.isFocused ? .isSelected : [])
                                .modifier(LiveWorkspaceBadgeAccessibility(badges: workspaceStore.dockBadges, enabled: configuration?.badges != nil, bundleID: window.app.bundleID))
                            }
                        } else {
                            ForEach(workspace.apps) { app in
                                let windows = workspace.windows.filter { $0.app.bundleID == app.bundleID }
                                let focused = windows.contains(where: \.isFocused)
                                windowButton(windows: windows, in: workspace, icon: iconStyle(glyph, focused ? highlight : nil), below: zoomedBelow, action: { workspaceStore.select(workspace) }) {
                                    appIcon(app, named: app.name, style: glyph, color: textColor, spacing: style.spacing ?? 4, highlight: focused ? highlight : nil)
                                }
                                .padding(.leading, room?.place == .before(bundleID: app.bundleID) ? room?.width ?? 0 : 0)
                                // Over the padding, the slot sits in the gap; with no gap, it's the app's own icon.
                                .overlay(alignment: .leading) {
                                    if let room, room.place == .before(bundleID: app.bundleID) || room.place == .join(bundleID: app.bundleID) {
                                        WorkspaceDropSlot(session: workspaceStore.windowDrag, workspace: workspace.name)
                                            .frame(width: glyph.width ?? 14, height: glyph.height ?? 14)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .modifier(LiveWorkspaceBadgeAccessibility(badges: workspaceStore.dockBadges, enabled: configuration?.badges != nil, bundleID: app.bundleID))
                                .accessibilityLabel("\(app.name)\(focused ? ", focused" : "")")
                                .accessibilityAddTraits(focused ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(.trailing, (room?.place == .end ? room?.width ?? 0 : 0) + left)
                .overlay(alignment: .trailing) {
                    if room?.place == .end {
                        WorkspaceDropSlot(session: workspaceStore.windowDrag, workspace: workspace.name)
                            .frame(width: glyph.width ?? 14, height: glyph.height ?? 14)
                            .allowsHitTesting(false)
                    }
                }
                .animation(measuring ? nil : .interactiveSpring(response: 0.3, dampingFraction: 0.8), value: room?.width)
                .animation(reduceMotion || measuring ? nil : .interactiveSpring(response: 0.3, dampingFraction: 0.8),
                           value: left)
                .font(WidgetAppearance(style, defaults: defaults).font)
                .foregroundStyle(textColor)
                .padding(.leading, style.paddingLeading ?? style.paddingHorizontal ?? 7)
                .padding(.trailing, style.paddingTrailing ?? style.paddingHorizontal ?? 7)
                .frame(width: style.width.map { CGFloat($0) }, height: style.height.map { CGFloat($0) })
                .overlay(alignment: .topTrailing) {
                    AgentWorkspaceMarker(windows: workspace.windows.map(\.id), size: 6, colors: agentColors)
                        .offset(x: 3, y: -1)
                        .allowsHitTesting(false)
                }
                .background {
                    if indicator == .cells {
                        let shape = cellShape(styles.resting)
                        shape.fill(styles.resting.background?.shapeStyle ?? AnyShapeStyle(Color.clear))
                            .overlay {
                                if let border = styles.resting.borderColor { shape.pixelBorder(border.color, width: styles.resting.borderWidth ?? 1) }
                            }
                            .styledShadow(WidgetAppearance(styles.resting, defaults: WidgetStyle()))
                            .magnified(.background, by: magnifier, upTo: magnification)
                            .allowsHitTesting(false)
                    }
                }
                .padding(padding)
                .background {
                    Button { workspaceStore.select(workspace) } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .accessibilityLabel("Switch to workspace \(workspace.label)")
                }
                .buttonStyle(.plain)
                .modifier(WorkspaceWindowDrop(store: workspaceStore, workspace: workspace.name,
                                              iconSize: CGSize(width: glyph.width ?? 14, height: glyph.height ?? 14), enabled: canDragWindows))
                .overlay(alignment: .bottom) {
                    if indicator == .underline && workspace.isVisible && styles.underline.placement != .belowBar {
                        let id = WorkspaceUnderlineID(widget: widgetID, workspace: workspace, among: workspaces)
                        RoundedRectangle(cornerRadius: styles.underline.cornerRadius ?? 0)
                            .fill(styles.underline.background?.shapeStyle ?? AnyShapeStyle(appearance.accent))
                            .frame(width: styles.underline.width.map { CGFloat($0) }, height: styles.underline.height ?? 2)
                            .magnified(.background, by: magnifier, upTo: magnification)
                            .matchedGeometryEffect(id: id, in: selection)
                            .offset(x: styles.underline.offsetX ?? 0, y: (styles.underline.offsetY ?? 0) - padding.bottom)
                            // A matched view slides only as it appears, so a cell whose underline changes replaces it.
                            .id(id)
                    }
                }
                .background {
                    if indicator == .background && workspace.isFocused {
                        cellShape(styles.resting)
                            .fill(styles.resting.background?.shapeStyle ?? AnyShapeStyle(appearance.accent))
                            .magnified(.background, by: magnifier, upTo: magnification)
                            .matchedGeometryEffect(id: "focused-workspace", in: selection)
                    } else if indicator == .background && workspace.isVisible {
                        cellShape(styles.resting)
                            .pixelBorder(styles.resting.borderColor?.color ?? appearance.accent, width: styles.resting.borderWidth ?? 1)
                            .magnified(.background, by: magnifier, upTo: magnification)
                    }
                }
                .overlay {
                    if canDragWindows {
                        let nearness = workspaceStore.windowDrag.nearness[workspace.name] ?? 0
                        let targeted = workspaceStore.windowDrag.target == workspace.name
                        let shape = cellShape(styles.resting)
                        // Cells light up as the dragged icon nears them, before the pointer is on one.
                        ZStack {
                            shape.fill(appearance.accent.opacity(0.25 * nearness))
                            shape.pixelBorder(appearance.accent, width: 2).opacity(targeted ? 1 : 0)
                        }
                        .allowsHitTesting(false)
                        .animation(reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.25, dampingFraction: 0.85),
                                   value: nearness)
                        .animation(reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.25, dampingFraction: 0.85),
                                   value: targeted)
                    }
                }
                .anchorPreference(key: BarAnchorPreference.self, value: .bounds) { anchor in
                    guard !measuring, indicator == .underline, workspace.isVisible, styles.underline.placement == .belowBar else {
                        return BarAnchors()
                    }
                    let id = WorkspaceUnderlineID(widget: widgetID, workspace: workspace, among: workspaces)
                    return BarAnchors(underlines: [id: WorkspaceUnderlineAnchor(widget: widgetID, cell: anchor,
                        selection: workspace.name,
                        style: styles.underline, color: styles.underline.background?.firstColor.color ?? appearance.accent,
                        animation: animation)])
                }
                .onHover { hoveredWorkspace = $0 ? workspace.name : nil }
                .modifier(WorkspacePreviewHover(enabled: showsPreviews && !measuring, workspace: workspace, previews: previews) { inside, workspace, anchor in
                    previews.hover(inside && !workspace.windows.isEmpty, over: workspace, anchor: anchor, store: workspaceStore,
                                   look: previewLook!)
                })
                .animation(measuring ? nil : hoverAnimation(hovered, reduceMotion: reduceMotion), value: hovered)
            }
            if let error = workspaceStore.error {
                Image(systemName: "exclamationmark.triangle").padding(padding).help(error)
            }
        }
        .contentShape(Rectangle())
        .modifier(OptionalContinuousHover(enabled: !measuring && tracksPointer) { phase in
            if workspaceStore.windowDrag.active == nil { magnifier.track(phase) }
        })
        .onChange(of: workspaceStore.windowDrag.active != nil) { _, dragging in
            if dragging, tracksPointer { magnifier.track(.ended) }
        }
        .onChange(of: workspaceStore.source.supportsWindowMoves
                  && (workspaceStore.windowDrag.active != nil || workspaceStore.windowDrag.isSettling), initial: true) { _, shows in
            withAnimation(reduceMotion || measuring ? nil : animation.value) { showsDropTargets = shows }
        }
        .modifier(WorkspacePreviewFollow(enabled: showsPreviews && !measuring, previews: previews, drag: workspaceStore.windowDrag,
                                         workspaces: workspaces))
        .fixedSize(horizontal: true, vertical: false)
        .animation(reduceMotion || measuring ? nil : animation.value, value: workspaces)
    }

    private var magnification: CGFloat? { configuration?.magnification.map { CGFloat($0) } }

    private var magnifying: Bool { magnification != nil && magnifier.isActive }

    private var showsPreviews: Bool { configuration?.previews == true && previewLook != nil }

    /// The magnifier follows the pointer to zoom the icons, or to name the app under it unless a preview names it.
    private var tracksPointer: Bool { magnification != nil || !showsPreviews }

    private var canDragWindows: Bool {
        allowsWindowDragging && !measuring && workspaceStore.source.supportsWindowMoves
    }

    /// Where a cell opens a gap for a dragged icon as it nears, and how wide, until the icon's windows are in it.
    private func dropRoom(for workspace: Workspace, glyph: WidgetStyle, spacing: CGFloat) -> (place: WorkspaceDropPlace, width: CGFloat)? {
        guard canDragWindows, let room = workspaceStore.windowDrag.room, room.workspace == workspace.name,
              let lifted = workspaceStore.windowDrag.lifted,
              !workspace.windows.contains(where: { lifted.windows.contains($0.id) }) else { return nil }
        let place = WorkspaceDropPlace(lifted.app, in: workspace, byWindow: configuration?.windows == true)
        if case .join = place { return (place, 0) }
        return (place, room.amount * ((glyph.width ?? 14) + spacing))
    }

    /// The room a dropped icon's windows leave in the cell they moved from, kept until the icon has landed, so the
    /// cells after it don't slide under the icon while it glides into its slot.
    private func leftWidth(in workspace: Workspace, spacing: CGFloat) -> CGFloat {
        guard canDragWindows, let lifted = workspaceStore.windowDrag.lifted, !lifted.fromPreview, lifted.workspace == workspace.name,
              !workspace.windows.contains(where: { lifted.windows.contains($0.id) }) else { return 0 }
        return lifted.width + spacing
    }

    @ViewBuilder private func windowButton(windows: [WorkspaceWindow], in workspace: Workspace, icon: WidgetStyle, below: CGFloat,
                                           action: @escaping () -> Void,
                                           @ViewBuilder label: @escaping () -> some View) -> some View {
        if canDragWindows && !windows.isEmpty {
            let lifted = workspaceStore.windowDrag.lifted
            // The lift window carries the icon; its slot stays, holding its place until it comes back or lands, and the
            // icon of windows already moved shows only once the carried one has settled over it.
            let away = lifted?.fromPreview == false && windows.contains { lifted?.windows.contains($0.id) == true }
            let glyph = configuration?.appGlyphs.flatMap { glyphs in windows.first.flatMap { appGlyph(for: $0.app, in: glyphs) } }
            let pixels = glyph == nil && drawing(icon) == .pixel
                ? WorkspacePixelIconSpace(size: iconSize(icon), below: below) : nil
            WorkspaceWindowDragSource(store: workspaceStore, windows: windows, showsAppIcon: glyph == nil && pixels == nil, pixelIcon: pixels, action: action) {
                Button(action: action) { label().padding(.bottom, below).contentShape(Rectangle()) }.buttonStyle(.plain)
            }
            .opacity(away ? 0 : 1)
            .padding(.bottom, -below)
        } else {
            Button(action: action) { label().padding(.bottom, below).contentShape(Rectangle()) }
                .padding(.bottom, -below)
        }
    }

    private func layoutValue(for workspace: Workspace) -> String {
        guard let layout = workspace.layout, configuration?.layoutGlyphs?[layout] != nil else { return "" }
        return "\(layout) layout"
    }

    /// The outline of a cell in `style`, whose corners come from `base` when it sets none.
    private func cellShape(_ style: WidgetStyle, over base: WidgetStyle = WidgetStyle()) -> WorkspaceCellShape {
        WorkspaceCellShape(cornerRadius: style.cornerRadius ?? base.cornerRadius ?? max(appearance.cornerRadius - 4, 0), corners: configuration?.corners)
    }

    /// An app icon's style: the focused window's `highlight` over the cell's.
    private func iconStyle(_ style: WidgetStyle, _ highlight: FocusedWindowHighlight?) -> WidgetStyle {
        highlight.map { $0.style.inheriting(style) } ?? style
    }

    private func drawing(_ icon: WidgetStyle) -> AppIcons { icon.appIcons ?? appearance.appIcons }

    private func iconSize(_ icon: WidgetStyle) -> CGSize { CGSize(width: icon.width ?? 14, height: icon.height ?? 14) }

    /// An app's icon, named `name` in its tooltip: the app's name, or a window's title.
    @ViewBuilder private func appIcon(_ app: WorkspaceApp, named name: String, style: WidgetStyle, color: Color, spacing: CGFloat,
                                      highlight: FocusedWindowHighlight? = nil) -> some View {
        let zoom = magnification ?? 1
        let style = iconStyle(style, highlight)
        let drawing = drawing(style), size = iconSize(style)
        let icon = Group {
            if let glyphs = configuration?.appGlyphs, let text = appGlyph(for: app, in: glyphs) {
                Text(text)
                    .font(WidgetAppearance(style, defaults: WidgetStyle()).font)
                    .foregroundStyle(style.foreground?.color ?? appearance.foreground)
            } else if let image = drawing == .pixel
                        ? PixelIcons.source(for: app.bundleID)
                        : appIcons.image(for: app.bundleID, size: NSSize(width: size.width * zoom, height: size.height * zoom), scale: displayScale) {
                Image(nsImage: image)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .styledAppIcon(drawing, image: image, palette: style.appIconColors ?? appearance.appIconColors, color: style.foreground?.color ?? color)
            }
        }
        // Inside the icon, so magnification zooms and slides the highlight with it.
        .background { highlight }
        .overlay(alignment: .topTrailing) {
            if let badges = configuration?.badges {
                LiveWorkspaceBadgeOverlay(badges: workspaceStore.dockBadges, style: badges, bundleID: app.bundleID, iconHeight: style.height ?? 14)
            }
        }
        if let magnification {
            icon
                .modifier(WorkspaceMagnification(magnifier: magnifier, part: .icon, maximum: magnification))
                // The preview names each window's app, and both would take the one popup.
                .modifier(AppNameTooltip(name: name, magnifier: magnifier, spacing: spacing,
                                         hover: showsPreviews ? { _, _, _ in } : appNameTooltip))
        } else if showsPreviews {
            icon
        } else {
            icon.modifier(AppNameTooltip(name: name, magnifier: magnifier, spacing: spacing, hover: appNameTooltip))
        }
    }
}

/// The focused window's highlight, drawn outside the icon's frame so focus moving doesn't shift the icons.
private struct FocusedWindowHighlight: View {
    let style: WidgetStyle
    let color: Color
    /// Scaled with a magnified icon, so it hugs the icon then to stay small and below the bar's top edge.
    let magnifying: Bool
    let shape: WorkspaceCellShape

    var body: some View {
        let horizontal = style.paddingHorizontal ?? 3
        shape.fill(style.background?.shapeStyle ?? AnyShapeStyle(color.opacity(0.22)))
            .overlay {
                if let border = style.borderColor { shape.pixelBorder(border.color, width: style.borderWidth ?? 1) }
            }
            .padding(.horizontal, -(magnifying ? min(horizontal, 2) : horizontal))
            .padding(.vertical, magnifying ? 0 : -(style.paddingVertical ?? 2))
            .allowsHitTesting(false)
    }
}

func appGlyph(for app: WorkspaceApp, in glyphs: [String: String]) -> String? {
    if let glyph = glyphs[app.bundleID] ?? glyphs[app.name] { return glyph }
    return glyphs.filter { $0.key.hasSuffix("*") && appMatches(app, key: $0.key) }.max { $0.key.count < $1.key.count }?.value
}

/// Whether an `appGlyphs` or `hideApps` key names the app: its bundle ID, its name, or a name prefix followed by `*`.
func appMatches(_ app: WorkspaceApp, key: String) -> Bool {
    key == app.bundleID || key == app.name || key.hasSuffix("*") && app.name.hasPrefix(key.dropLast())
}

/// Attaches `.onContinuousHover` only when workspace magnification is enabled outside the measuring copy.
private struct OptionalContinuousHover: ViewModifier {
    let enabled: Bool
    let action: (HoverPhase) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        Group {
            if enabled {
                content.onContinuousHover(coordinateSpace: .global, perform: action)
            } else {
                content
            }
        }
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled { action(.ended) }
        }
    }
}

/// Tells the widget's previews when the pointer reaches, crosses or leaves a cell, with the view a preview opens under.
private struct WorkspacePreviewHover: ViewModifier {
    let enabled: Bool
    let workspace: Workspace
    let previews: WorkspacePreviews
    let hover: (Bool, Workspace, NSView) -> Void
    @State private var anchor = NSView()
    @State private var inside = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .background(MenuAnchor(view: anchor))
                // Each move, so the previews know which way the pointer heads as it reaches the next cell.
                .onContinuousHover { phase in
                    let now = phase != .ended
                    if now != inside {
                        inside = now
                        hover(now, workspace, anchor)
                    }
                    if now { previews.moved() }
                }
                // A cell that goes away under the pointer, such as a workspace whose last window closed, hears no exit.
                .onDisappear { hover(false, workspace, anchor) }
                // A cell shown empty previews only while it has windows, so gaining or losing them under the pointer counts.
                .onChange(of: workspace.windows.isEmpty) {
                    if inside { hover(true, workspace, anchor) }
                }
        } else {
            content
        }
    }
}

/// Keeps the widget's previews up with its workspaces and with window drags, and closes them when the widget leaves.
private struct WorkspacePreviewFollow: ViewModifier {
    let enabled: Bool
    let previews: WorkspacePreviews
    let drag: WorkspaceWindowDragSession
    let workspaces: [Workspace]

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .onChange(of: workspaces, initial: true) { _, workspaces in previews.update(workspaces) }
                .onChange(of: drag.active) { _, payload in
                    if let payload { previews.dragBegan(fromPreview: payload.fromPreview) }
                }
                .onChange(of: drag.active != nil || drag.lifted != nil) { _, dragging in
                    if !dragging { previews.dragSettled() }
                }
                .onDisappear { previews.removed() }
        } else {
            content
        }
    }
}

/// Leaf badge overlay that observes only `bundleID`'s badge cell so badge changes don't re-evaluate `WorkspaceView`.
private struct LiveWorkspaceBadgeOverlay: View {
    let badges: DockBadges
    let style: DockBadgeStyle
    let bundleID: String
    let iconHeight: CGFloat

    var body: some View {
        if let label = badges.label(for: bundleID) {
            DockBadge(style: style, label: label, iconHeight: iconHeight)
        }
    }
}

/// Leaf accessibility modifier that observes only `bundleID`'s badge cell without invalidating `WorkspaceView`.
private struct LiveWorkspaceBadgeAccessibility: ViewModifier {
    let badges: DockBadges
    let enabled: Bool
    let bundleID: String

    func body(content: Content) -> some View {
        let value = enabled ? (badges.label(for: bundleID).map { "Badge \($0)" } ?? "") : ""
        content.accessibilityValue(value)
    }
}
