import AppKit
import SwiftUI

/// The command palette's physical card: search header with typewriter pulse, floating glass selection sled with
/// magnetic row scrubbing, specular rim lighting, wall-impact glow and a tactile mechanical keycap legend.
struct CommandPaletteView: View {
    let palette: CommandPalette
    var focusOnAppear = true
    /// Leaves room around the card for its lift, tilt and wall squash; a still drawn offscreen draws the card alone.
    var insetsForMotion = true
    @FocusState private var focused: Bool
    /// Drawn from each app's large artwork, since some apps ship broken small images.
    @State private var icons = WorkspaceAppIcons()
    @State private var hoveredID: String?
    @State private var footerHovered = false
    @State private var scrub = PaletteScrub()
    @GestureState private var scrubbing = false
    /// Where the list's content starts in its scroll view, and how tall a span the scroll view shows.
    @State private var listContentTop: CGFloat = 0
    @State private var listViewportHeight: CGFloat = 0
    @Environment(\.colorSchemeContrast) private var contrast
    /// Reduce Motion or `bar.motion` set to none.
    private var reducesMotion: Bool { palette.motion.feel.reduced }
    private var look: PaletteLook { palette.look }
    private var accent: Color { look.accent }
    private var foreground: Color { look.foreground }
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let machine = palette.machine
        let motion = palette.motion
        let departing = motion.departing
        // Copies stay off the screen once it's shared, even on a panel already on its way out.
        let hidesCopies = departing?.scope == .clipboard && Autopilot.shared.screenSharing
        let results = hidesCopies ? [] : departing?.results ?? machine.results
        let selection = departing?.selection ?? machine.selection
        let scope = departing?.scope ?? machine.scope
        let query = departing?.query ?? machine.query
        let isLoading = departing == nil && machine.isLoading
        let pose = motion.cardPose
        let shape = RoundedRectangle(cornerRadius: look.cornerRadius, style: .continuous)

        VStack(spacing: 0) {
            searchHeader(scope: scope, query: query, isLoading: isLoading, motion: motion)
            Divider().frame(height: 1).opacity(0.42)
            resultsList(results: results, selection: selection, scope: scope, query: query,
                        isLoading: isLoading, chosenID: departing?.chosenID, pose: pose, motion: motion)
            Divider().frame(height: 1).opacity(0.38)
            footer(results: results, selection: selection, scope: scope, motion: motion)
        }
        .frame(width: PaletteCardLayout.width, height: PaletteCardLayout.maxHeight)
        .foregroundStyle(foreground)
        .tint(accent)
        .modifier(GlassBackground(fill: look.style.background, glass: look.glass, surface: \.popups, shape: shape))
        .overlay { specularRim(shape: shape, specularX: pose.specularX, lift: motion.lift.value) }
        .overlay { wallImpactOverlay(shape: shape, edge: motion.impactEdge, glow: motion.impactGlow.value) }
        .overlay {
            if motion.snappedToCenter {
                centerMagnetNotch
                    .transition(.opacity)
            }
        }
        .overlay {
            if let border = look.border {
                shape.pixelBorder(contrast == .increased ? foreground : border.color,
                                  width: contrast == .increased ? max(border.width, 1) : border.width)
            } else {
                let borderOpacity = contrast == .increased ? 0.45 : (0.14 + 0.10 * motion.lift.value)
                shape.pixelBorder(foreground.opacity(borderOpacity))
            }
        }
        .overlay {
            if motion.refusalGlow.value > 0.005 {
                shape.pixelBorder(Color.red.opacity(0.55 * motion.refusalGlow.value), width: 1.5)
            }
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(pose.shadowOpacity), radius: pose.shadowRadius, x: 0, y: pose.shadowY)
        .shadow(color: .black.opacity(0.12 - 0.05 * motion.lift.value), radius: 4, x: 0, y: 1)
        // Keep transforms 2D affine so a material background's NSVisualEffectView never blanks while moving.
        .scaleEffect(x: pose.scaleX, y: pose.scaleY, anchor: pose.scaleAnchor)
        .rotationEffect(.degrees(pose.bankZ), anchor: .center)
        .offset(x: pose.offsetX, y: pose.offsetY)
        .opacity(pose.opacity)
        .onContinuousHover { phase in
            switch phase {
            case let .active(location):
                motion.hoverLight(normalizedX: Double(location.x / PaletteCardLayout.width))
            case .ended:
                motion.hoverLight(normalizedX: nil)
            }
        }
        .padding(.top, insetsForMotion ? PaletteCardLayout.topInset : 0)
        .padding(.horizontal, insetsForMotion ? PaletteCardLayout.horizontalInset : 0)
        .frame(width: insetsForMotion ? PaletteCardLayout.panelSize.width : PaletteCardLayout.width,
               height: insetsForMotion ? PaletteCardLayout.panelSize.height : PaletteCardLayout.maxHeight, alignment: .top)
        .onAppear { if focusOnAppear { focused = true } }
        .onChange(of: palette.mode) { _, _ in palette.followTheme() }
        .onChange(of: machine.mode) { _, mode in
            if mode == .open {
                focused = true
                hoveredID = nil
                _ = scrub.handle(.reset)
            }
        }
    }

    // MARK: Specular glass lighting & physical boundary cues

    private func specularRim(shape: RoundedRectangle, specularX: Double, lift: Double) -> some View {
        let sheen = 0.18 + 0.14 * lift
        let center = min(max(specularX, 0.1), 0.9)
        let left = max(0, center - 0.28)
        let right = min(1, center + 0.28)
        return shape.pixelBorder(
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.03), location: 0),
                    .init(color: .white.opacity(0.04), location: left),
                    .init(color: .white.opacity(sheen), location: center),
                    .init(color: .white.opacity(0.04), location: right),
                    .init(color: .white.opacity(0.02), location: 1),
                ],
                startPoint: .topLeading,
                endPoint: .topTrailing
            ),
            width: 1
        )
        .mask(alignment: .top) {
            LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 36)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func wallImpactOverlay(shape: RoundedRectangle, edge: PaletteImpactEdge?, glow: Double) -> some View {
        if let edge, glow > 0.005 {
            let (start, end): (UnitPoint, UnitPoint) = switch edge {
            case .leading: (.leading, .trailing)
            case .trailing: (.trailing, .leading)
            case .top: (.top, .bottom)
            case .bottom: (.bottom, .top)
            }
            shape
                .fill(LinearGradient(
                    stops: [
                        .init(color: accent.opacity(0.24 * glow), location: 0),
                        .init(color: Color.white.opacity(0.14 * glow), location: 0.04),
                        .init(color: .clear, location: 0.22),
                    ],
                    startPoint: start,
                    endPoint: end
                ))
                .allowsHitTesting(false)
        }
    }

    private var centerMagnetNotch: some View {
        VStack {
            Capsule()
                .fill(accent.opacity(0.75))
                .frame(width: 28, height: 2.5)
                .shadow(color: accent.opacity(0.55), radius: 4)
                .padding(.top, 1)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    // MARK: Search header

    private func searchHeader(scope: CommandPaletteStateMachine.Scope, query: String, isLoading: Bool,
                              motion: PaletteMotion) -> some View {
        let showClear = !query.isEmpty
        return HStack(spacing: 10) {
            Image(systemName: scope == .clipboard ? "doc.on.clipboard" : "magnifyingglass")
                .font(.system(size: 16.5, weight: .medium))
                .foregroundStyle(query.isEmpty && scope == .everything ? AnyShapeStyle(.secondary) : AnyShapeStyle(accent))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 20, height: 20)
            if scope == .clipboard {
                Text("Clipboard")
                    .font(look.font(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(accent.opacity(0.14)))
                    .overlay(Capsule().pixelBorder(accent.opacity(0.28)))
                    .transition(reducesMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
            }
            TextField(scope == .clipboard ? "Search what you copied" : "Search menus, apps, windows and actions",
                      text: Binding(get: { query }, set: { palette.setQuery($0) }))
                .textFieldStyle(.plain)
                .font(look.font(size: 18))
                .focused($focused)
            // Keep trailing control slots stable so typing the first character never shifts the text field.
            ZStack {
                Button {
                    palette.setQuery("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14.5))
                        .foregroundStyle(.tertiary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(PressButtonStyle(depth: 0.14))
                .hoverFill(foreground.opacity(0.08), in: Circle(), enabled: showClear)
                .help("Clear search")
                .opacity(showClear ? 1 : 0)
                .scaleEffect(showClear ? 1 : (reducesMotion ? 1 : 0.8))
                .allowsHitTesting(showClear)
                .animation(reducesMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.16), value: showClear)
            }
            .frame(width: 22, height: 22)
            if isLoading {
                ProgressView().controlSize(.small)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: PaletteCardLayout.headerHeight)
        .animation(reducesMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: isLoading)
        .animation(reducesMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2), value: scope)
    }

    // MARK: Results list with floating glass sled & magnetic scrubbing

    private func resultsList(results: [RankedPaletteCommand], selection: Int?, scope: CommandPaletteStateMachine.Scope,
                             query: String, isLoading: Bool, chosenID: String?,
                             pose: PaletteMotion.CardPose, motion: PaletteMotion) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    // Anchor above top padding so resetting scroll on query change keeps row 0's 6pt top inset intact.
                    Color.clear.frame(height: 0).id("paletteTop")
                    LazyVStack(spacing: PaletteCardLayout.rowSpacing) {
                        ForEach(Array(results.enumerated()), id: \.element.command.id) { index, result in
                            let selected = index == selection
                            let hovered = hoveredID == result.command.id
                            let isPressed = scrub.pressedRow == index && result.command.isEnabled
                            let isChosen = chosenID == result.command.id
                            let dimmedForCommit = chosenID != nil && !isChosen
                            row(result, selected: selected, hovered: hovered,
                                pressed: isPressed, chosen: isChosen, dimmedForCommit: dimmedForCommit, motion: motion)
                                .id(result.command.id)
                                .onHover { hovering in
                                    hoveredID = hovering ? result.command.id : (hoveredID == result.command.id ? nil : hoveredID)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { palette.choose(result.command.id) }
                        }
                    }
                    .padding(.horizontal, PaletteCardLayout.listHorizontalPadding)
                    .padding(.vertical, PaletteCardLayout.listVerticalPadding)
                    .background(alignment: .topLeading) {
                        selectionSled(motion: motion)
                    }
                    .coordinateSpace(name: "paletteList")
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("paletteViewport")).minY } action: { listContentTop = $0 }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("paletteList"))
                            .updating($scrubbing) { _, state, _ in state = true }
                            .onChanged { drag in
                                performScrub(.moved(drag.location, visible: visibleListSpan,
                                                    enabled: results.map(\.command.isEnabled)), results: results)
                            }
                            .onEnded { drag in
                                performScrub(.released(drag.location, visible: visibleListSpan, rowCount: results.count),
                                             results: results)
                            }
                    )
                    .onChange(of: scrubbing) { _, active in
                        guard !active else { return }
                        // A release has already ended the scrub; anything else that ends the gesture cancels it.
                        Task { @MainActor in performScrub(.cancelled, results: results) }
                    }
                }
            }
            .coordinateSpace(name: "paletteViewport")
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listViewportHeight = $0 }
            .onChange(of: palette.machine.query) { _, _ in
                scroll.scrollTo("paletteTop", anchor: .top)
            }
            .onChange(of: palette.machine.selection) { _, selection in
                guard let selection, palette.machine.results.indices.contains(selection) else { return }
                if selection == 0 {
                    scroll.scrollTo("paletteTop", anchor: .top)
                } else {
                    withAnimation(reducesMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16)) {
                        scroll.scrollTo(palette.machine.results[selection].command.id)
                    }
                }
            }
        }
        .overlay {
            if results.isEmpty && !isLoading {
                VStack(spacing: 6) {
                    Image(systemName: query.isEmpty ? (scope == .clipboard ? "doc.on.clipboard" : "command") : "magnifyingglass")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(palette.emptyMessage(scope: scope, query: query))
                        .font(look.font(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .transition(.opacity)
            }
        }
    }

    /// The span of the list's content space that its scroll view shows.
    private var visibleListSpan: ClosedRange<CGFloat> {
        -listContentTop...(-listContentTop + max(listViewportHeight, 0))
    }

    private func performScrub(_ event: PaletteScrub.Event, results: [RankedPaletteCommand]) {
        for effect in scrub.handle(event) {
            switch effect {
            case let .press(pressed): palette.motion.selection.setPressed(pressed)
            case let .select(row): palette.selectFromPointer(row)
            case let .choose(row): palette.choose(results[row].command.id)
            }
        }
    }

    /// The single floating selection sled that glides behind rows, stretches along its travel direction,
    /// compresses under pointer press and brightens briefly on command commit.
    private func selectionSled(motion: PaletteMotion) -> some View {
        let sel = motion.selection
        let commit = sel.commit.value
        let pillOpacity = min(1, max(0, sel.opacity.value))
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return shape
            .fill(accent.opacity(0.2 + 0.16 * commit))
            .overlay(shape.pixelBorder(accent.opacity(0.34 + 0.26 * commit)))
            .frame(height: sel.pillHeight)
            .scaleEffect(x: sel.pillScaleX, y: sel.pillScaleY, anchor: .center)
            .padding(.horizontal, PaletteCardLayout.listHorizontalPadding)
            .offset(y: sel.pillY)
            .opacity(pillOpacity)
            .allowsHitTesting(false)
    }

    // MARK: Row with tactile icon lift & press sink

    private func row(_ result: RankedPaletteCommand, selected: Bool, hovered: Bool,
                     pressed: Bool, chosen: Bool, dimmedForCommit: Bool, motion: PaletteMotion) -> some View {
        let command = result.command
        let feel = motion.feel
        let travel = feel.travel
        let detail = command.path.isEmpty ? command.subtitle : ([command.subtitle].compactMap { $0 } + command.path).joined(separator: " › ")

        let iconScale: Double = 1 + (selected ? 0.06 : hovered ? 0.025 : 0.0) * travel
        let pressLook = pressed
            ? PressSink.look(amount: motion.selection.rowPress.value, depth: 0.014, feel: feel)
            : (scale: 1.0, opacity: 1.0)
        let commitBoost = chosen ? (1 + 0.012 * motion.selection.commit.value * travel) : 1.0

        return HStack(spacing: 11) {
            ZStack {
                if let swatch = command.answer?.swatch {
                    Self.checkerboard
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue, opacity: swatch.alpha))
                    RoundedRectangle(cornerRadius: 6, style: .continuous).pixelBorder(foreground.opacity(0.2))
                } else if let id = command.clipboardImage, let image = ClipboardHistory.shared.thumbnail(id, size: 24 * displayScale) {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).pixelBorder(foreground.opacity(0.14)))
                } else if let bundle = command.appIcon, let icon = icons.image(for: bundle, size: NSSize(width: 24, height: 24), scale: displayScale) {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? accent.opacity(0.24) : foreground.opacity(0.065))
                    Image(systemName: command.symbol ?? command.kind.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(selected ? accent : .secondary)
                }
            }
            .frame(width: 24, height: 24)
            .scaleEffect(iconScale)
            .animation(reducesMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.14), value: selected)
            VStack(alignment: .leading, spacing: 1.5) {
                Group {
                    if command.answer != nil {
                        Text(command.title)
                            .font(look.font(size: 15, weight: .semibold))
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
                        .font(look.font(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let shortcut = command.shortcut, !shortcut.isEmpty {
                shortcutBadges(shortcut, selected: selected)
            } else if selected {
                Text(Self.kindLabel(command.kind))
                    .font(look.font(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(foreground.opacity(0.09)))
                    .overlay(Capsule().pixelBorder(foreground.opacity(0.08)))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: PaletteCardLayout.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(foreground.opacity(hovered && !selected ? 0.065 : 0))
                .animation(.easeOut(duration: HoverFillFade.duration(hovering: hovered && !selected)), value: hovered && !selected)
        }
        .scaleEffect(pressLook.scale * commitBoost)
        .opacity((command.isEnabled ? 1 : 0.42) * pressLook.opacity * (dimmedForCommit ? 0.55 : 1))
        .contentShape(Rectangle())
    }

    private func shortcutBadges(_ shortcut: String, selected: Bool) -> some View {
        let parts = MenuCommands.badges(shortcut)
        return HStack(spacing: 3) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, glyph in
                Group { if glyph == "🌐" { Image(systemName: "globe").imageScale(.small) } else { Text(glyph) } }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .frame(minWidth: 19, minHeight: 19)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(foreground.opacity(selected ? 0.11 : 0.075)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).pixelBorder(foreground.opacity(selected ? 0.16 : 0.1)))
                    .shadow(color: .black.opacity(0.14), radius: 0.5, x: 0, y: 1)
            }
        }
    }

    // MARK: Mechanical keycap footer & magnetic grab handle

    private func footer(results: [RankedPaletteCommand], selection: Int?,
                        scope: CommandPaletteStateMachine.Scope, motion: PaletteMotion) -> some View {
        let selectedCommand = selection.flatMap { results.indices.contains($0) ? results[$0].command : nil }
        let actionLabel = selectedCommand?.kind.action ?? (scope == .clipboard ? "Paste" : "Run")
        let travel = motion.feel.travel
        let gripActive = footerHovered || motion.isDragging
        let gripWidth: CGFloat = motion.snappedToCenter ? 48 : (gripActive ? 42 : 32)
        return HStack(spacing: 12) {
            keycapHint("↑↓", "Move", pressed: motion.keyNav.value, travel: travel)
            keycapHint("↵", actionLabel, pressed: motion.keyReturn.value, travel: travel)
            if selectedCommand?.answer != nil {
                keycapHint("⌘↵", "Paste", pressed: motion.keyReturn.value, travel: travel)
                    .transition(.opacity)
            }
            keycapHint("Esc", "Close", pressed: motion.keyEscape.value, travel: travel)
            Spacer()
            // An answer isn't one of the commands counted.
            let count = results.count { $0.command.answer == nil }
            if count > 0 {
                Text(scope == .clipboard ? "\(count) \(count == 1 ? "item" : "items")"
                     : "\(count) \(count == 1 ? "command" : "commands")")
                    .font(look.font(size: 11))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .padding(.horizontal, 14)
        .frame(height: PaletteCardLayout.footerHeight)
        .overlay {
            Capsule()
                .fill(motion.snappedToCenter
                      ? accent.opacity(0.85)
                      : foreground.opacity(gripActive ? 0.28 : 0.13))
                .frame(width: gripWidth, height: 3.5)
                .shadow(color: motion.snappedToCenter ? accent.opacity(0.45) : .clear, radius: 5)
                .animation(reducesMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.18), value: gripActive)
                .animation(reducesMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.18), value: motion.snappedToCenter)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { footerHovered = $0 }
        .animation(reducesMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16), value: selectedCommand?.answer != nil)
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

    private func keycapHint(_ key: String, _ label: String, pressed: Double, travel: Double) -> some View {
        let p = min(max(pressed, 0), 1)
        return HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(p > 0.1 ? .primary : .secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(foreground.opacity(0.08 + 0.12 * p)))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).pixelBorder(foreground.opacity(0.1 + 0.15 * p)))
                .shadow(color: .black.opacity(0.16 * (1 - p)), radius: 0.5, x: 0, y: 1 - p)
                .scaleEffect(1 - 0.10 * p * travel)
                .offset(y: 1.0 * p * travel)
            Text(label)
                .font(look.font(size: 11))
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
                part.font = look.font(size: 13.5, weight: .bold)
            } else {
                part.font = look.font(size: 13.5, weight: .regular)
            }
            text += part
        }
        return text
    }
}
