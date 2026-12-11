import AppKit
import SwiftUI

/// The command palette's physical card: search header, idle world clock, pinned hero answer with notation chips,
/// section-grouped list with floating glass selection sled, live in-place switches, magnetic row scrubbing, specular
/// rim lighting, wall-impact glow and a tactile mechanical keycap legend.
struct CommandPaletteView: View {
    let palette: CommandPalette
    var focusOnAppear = true
    /// Leaves room around the card for its lift, tilt and wall squash; a still drawn offscreen draws the card alone.
    var insetsForMotion = true
    /// Deterministic date for offscreen scene rendering; live palettes follow the system clock.
    var fixedClockDate: Date?
    /// Drawn from each app's large artwork, since some apps ship broken small images; the palette only draws 24pt icons.
    @State private var icons = WorkspaceAppIcons(retainArtwork: false, maxCachedImages: 128)
    @State private var openGeneration = 0
    @Environment(\.colorSchemeContrast) private var contrast

    /// Reduce Motion or `bar.motion` set to none.
    private var reducesMotion: Bool { palette.motion.feel.reduced }

    var body: some View {
        let motion = palette.motion
        let departing = motion.departing
        // Copies stay off the screen once it's shared, even on a panel already on its way out.
        let machine: CommandPaletteStateMachine = if let departing, let snapshot = departing.machine {
            if Autopilot.shared.screenSharing {
                departing.scope == .clipboard ? palette.machine : snapshot.hidingClipboard()
            } else {
                snapshot
            }
        } else {
            palette.machine
        }
        let visible = departing != nil || machine.mode == .open

        Group {
            if visible {
                let look = palette.look
                let isLoading = departing == nil && machine.isLoading
                let listLayout = PaletteCardLayout.listLayout(for: machine)
                let cardHeight = PaletteCardLayout.cardHeight(for: machine, layout: listLayout, isLoading: isLoading)
                let shape = RoundedRectangle(cornerRadius: look.cornerRadius, style: .continuous)
                let rowRadius = PaletteCardLayout.innerRadius(cardRadius: look.cornerRadius,
                                                              inset: PaletteCardLayout.listHorizontalPadding)

                PaletteCardMotionShell(
                    motion: motion,
                    look: look,
                    shape: shape,
                    cardHeight: cardHeight,
                    contrast: contrast,
                    reducesMotion: reducesMotion,
                    insetsForMotion: insetsForMotion
                ) {
                    PaletteCardContent(
                        palette: palette,
                        machine: machine,
                        isDeparting: departing != nil,
                        chosenID: departing?.chosenID,
                        isLoading: isLoading,
                        listLayout: listLayout,
                        cardHeight: cardHeight,
                        look: look,
                        rowRadius: rowRadius,
                        reducesMotion: reducesMotion,
                        fixedClockDate: fixedClockDate,
                        openGeneration: openGeneration,
                        focusOnAppear: focusOnAppear,
                        icons: icons
                    )
                }
                .onChange(of: palette.mode) { _, _ in palette.followTheme() }
            } else {
                Color.clear
                    .frame(width: insetsForMotion ? PaletteCardLayout.panelSize.width : PaletteCardLayout.width,
                           height: insetsForMotion ? PaletteCardLayout.panelSize.height : PaletteCardLayout.headerHeight + PaletteCardLayout.footerHeight)
            }
        }
        .onChange(of: palette.machine.mode) { _, mode in
            if mode == .open {
                openGeneration &+= 1
            }
        }
    }

    /// Subtle match emphasis without bold weight: matched characters stay full brightness while unmatched letters soften.
    static func highlighted(_ title: String, _ matches: [Int], font: Font, foreground: Color,
                            increasedContrast: Bool) -> AttributedString {
        var text = AttributedString(title)
        text.font = font
        guard !matches.isEmpty, !increasedContrast else { return text }
        text.foregroundColor = foreground.opacity(0.68)
        let sorted = matches.count > 1 ? matches.sorted() : matches
        let count = title.count
        var charOffset = 0
        var strIndex = title.startIndex
        var i = 0
        while i < sorted.count {
            let runStart = sorted[i]
            var runEnd = runStart
            while i + 1 < sorted.count && sorted[i + 1] <= runEnd + 1 {
                i += 1
                if sorted[i] > runEnd { runEnd = sorted[i] }
            }
            i += 1
            guard runStart >= 0, runStart < count else { continue }
            let clampedEnd = min(runEnd, count - 1)
            if runStart > charOffset {
                strIndex = title.index(strIndex, offsetBy: runStart - charOffset)
                charOffset = runStart
            }
            let endStrIndex = title.index(strIndex, offsetBy: clampedEnd - runStart + 1)
            if let attrStart = AttributedString.Index(strIndex, within: text),
               let attrEnd = AttributedString.Index(endStrIndex, within: text) {
                text[attrStart..<attrEnd].foregroundColor = foreground
            }
            strIndex = endStrIndex
            charOffset = clampedEnd + 1
        }
        return text
    }
}

// MARK: - Isolated card motion shell & overlays

/// Applies the card's high-frequency 2D affine transforms, shadows and physical rim overlays so spring ticks during
/// arrival, drag, throw, recoil or hover-light tracking never re-evaluate the card's search header or row list.
private struct PaletteCardMotionShell<Content: View>: View {
    let motion: PaletteMotion
    let look: PaletteLook
    let shape: RoundedRectangle
    let cardHeight: CGFloat
    let contrast: ColorSchemeContrast
    let reducesMotion: Bool
    let insetsForMotion: Bool
    let content: Content

    init(motion: PaletteMotion, look: PaletteLook, shape: RoundedRectangle, cardHeight: CGFloat,
         contrast: ColorSchemeContrast, reducesMotion: Bool, insetsForMotion: Bool,
         @ViewBuilder content: () -> Content) {
        self.motion = motion
        self.look = look
        self.shape = shape
        self.cardHeight = cardHeight
        self.contrast = contrast
        self.reducesMotion = reducesMotion
        self.insetsForMotion = insetsForMotion
        self.content = content()
    }

    var body: some View {
        let pose = motion.cardTransform
        let lift = motion.lift.value
        let foreground = look.foreground
        let accent = look.accent

        content
            .frame(width: PaletteCardLayout.width, height: cardHeight)
            .foregroundStyle(foreground)
            .tint(accent)
            .modifier(GlassBackground(fill: look.style.background, glass: look.glass, surface: \.popups, shape: shape))
            .overlay { PaletteSpecularRimOverlay(motion: motion, shape: shape) }
            .overlay { PaletteWallImpactOverlay(motion: motion, shape: shape, accent: accent) }
            .overlay { PaletteCenterMagnetOverlay(motion: motion, accent: accent) }
            .overlay { PaletteBorderOverlay(motion: motion, look: look, shape: shape, contrast: contrast) }
            .overlay { PaletteRefusalOverlay(motion: motion, shape: shape) }
            .clipShape(shape)
            .shadow(color: .black.opacity(pose.shadowOpacity), radius: pose.shadowRadius, x: 0, y: pose.shadowY)
            .shadow(color: .black.opacity(0.12 - 0.05 * lift), radius: 4, x: 0, y: 1)
            // Keep transforms 2D affine so a material background's NSVisualEffectView never blanks while moving.
            .scaleEffect(x: pose.scaleX, y: pose.scaleY, anchor: pose.scaleAnchor)
            .rotationEffect(.degrees(pose.bankZ), anchor: .center)
            .offset(x: pose.offsetX, y: pose.offsetY)
            .opacity(pose.opacity)
            .animation(reducesMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.18), value: cardHeight)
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
                   height: insetsForMotion ? PaletteCardLayout.panelSize.height : cardHeight, alignment: .top)
    }
}

/// Observes only `motion.specularX` and `motion.lift` so continuous hover tracking redraws just the top rim sheen.
private struct PaletteSpecularRimOverlay: View {
    let motion: PaletteMotion
    let shape: RoundedRectangle

    var body: some View {
        let sheen = 0.18 + 0.14 * motion.lift.value
        let center = min(max(motion.specularX, 0.1), 0.9)
        let left = max(0, center - 0.28)
        let right = min(1, center + 0.28)
        shape.pixelBorder(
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
}

private struct PaletteWallImpactOverlay: View {
    let motion: PaletteMotion
    let shape: RoundedRectangle
    let accent: Color

    var body: some View {
        let glow = motion.impactGlow.value
        if let edge = motion.impactEdge, glow > 0.005 {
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
}

private struct PaletteCenterMagnetOverlay: View {
    let motion: PaletteMotion
    let accent: Color

    var body: some View {
        if motion.snappedToCenter {
            VStack {
                Capsule()
                    .fill(accent.opacity(0.75))
                    .frame(width: 28, height: 2.5)
                    .shadow(color: accent.opacity(0.55), radius: 4)
                    .padding(.top, 1)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}

private struct PaletteBorderOverlay: View {
    let motion: PaletteMotion
    let look: PaletteLook
    let shape: RoundedRectangle
    let contrast: ColorSchemeContrast

    var body: some View {
        let foreground = look.foreground
        if let border = look.border {
            shape.pixelBorder(contrast == .increased ? foreground : border.color,
                              width: contrast == .increased ? max(border.width, 1) : border.width)
                .allowsHitTesting(false)
        } else {
            let borderOpacity = contrast == .increased ? 0.45 : (0.14 + 0.10 * motion.lift.value)
            shape.pixelBorder(foreground.opacity(borderOpacity))
                .allowsHitTesting(false)
        }
    }
}

private struct PaletteRefusalOverlay: View {
    let motion: PaletteMotion
    let shape: RoundedRectangle

    var body: some View {
        let glow = motion.refusalGlow.value
        if glow > 0.005 {
            shape.pixelBorder(Color.red.opacity(0.55 * glow), width: 1.5)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Card content (observes no springs directly)

private struct PaletteCardContent: View {
    let palette: CommandPalette
    let machine: CommandPaletteStateMachine
    let isDeparting: Bool
    let chosenID: String?
    let isLoading: Bool
    let listLayout: PaletteCardLayout.ListLayout
    let cardHeight: CGFloat
    let look: PaletteLook
    let rowRadius: CGFloat
    let reducesMotion: Bool
    let fixedClockDate: Date?
    let openGeneration: Int
    let focusOnAppear: Bool
    let icons: WorkspaceAppIcons

    var body: some View {
        VStack(spacing: 0) {
            PaletteSearchHeader(
                scope: machine.scope,
                query: machine.query,
                isLoading: isLoading,
                look: look,
                reducesMotion: reducesMotion,
                focusOnAppear: focusOnAppear,
                openGeneration: openGeneration,
                onQueryChange: { palette.setQuery($0) }
            )
            Divider().frame(height: 1).opacity(0.42)
            if machine.showsClocks {
                PaletteWorldClockStrip(
                    active: !isDeparting && machine.mode == .open,
                    fixedClockDate: fixedClockDate,
                    look: look,
                    onCopyClock: { palette.copyClock($0) }
                )
                Divider().frame(height: 1).opacity(0.32)
            }
            if let answer = machine.answer {
                PaletteHeroAnswerView(
                    answer: answer,
                    chip: machine.chip,
                    selected: machine.selection == 0,
                    chosen: chosenID == PaletteAnswer.commandID,
                    look: look,
                    rowRadius: rowRadius,
                    motion: palette.motion,
                    onCopyAnswer: { palette.copyAnswer($0) }
                )
                if !listLayout.frames.isEmpty {
                    Divider().frame(height: 1).opacity(0.32)
                }
            }
            if !listLayout.frames.isEmpty || machine.answer == nil {
                PaletteResultsListView(
                    palette: palette,
                    machine: machine,
                    layout: listLayout,
                    isLoading: isLoading,
                    chosenID: chosenID,
                    look: look,
                    rowRadius: rowRadius,
                    reducesMotion: reducesMotion,
                    openGeneration: openGeneration,
                    icons: icons
                )
            }
            Divider().frame(height: 1).opacity(0.38)
            PaletteFooterView(
                selectedCommand: machine.selected,
                scope: machine.scope,
                resultCount: machine.results.count,
                commandCount: machine.results.count { $0.command.answer == nil },
                canCycleChips: machine.canCycleChips,
                look: look,
                reducesMotion: reducesMotion,
                motion: palette.motion
            )
        }
    }
}

// MARK: - Search header

private struct PaletteSearchHeader: View {
    let scope: CommandPaletteStateMachine.Scope
    let query: String
    let isLoading: Bool
    let look: PaletteLook
    let reducesMotion: Bool
    let focusOnAppear: Bool
    let openGeneration: Int
    let onQueryChange: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let accent = look.accent
        let foreground = look.foreground
        let showClear = !query.isEmpty

        HStack(spacing: 10) {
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
                      text: Binding(get: { query }, set: { onQueryChange($0) }))
                .textFieldStyle(.plain)
                .font(look.font(size: 18))
                .focused($focused)
                .onAppear { if focusOnAppear { focused = true } }
                .onChange(of: openGeneration) { _, _ in
                    if focusOnAppear { focused = true }
                }
            // Keep trailing control slots stable so typing the first character never shifts the text field.
            ZStack {
                Button {
                    onQueryChange("")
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
}

// MARK: - Idle world clock strip

private struct PaletteWorldClockStrip: View {
    let active: Bool
    let fixedClockDate: Date?
    let look: PaletteLook
    let onCopyClock: (Int) -> Void

    var body: some View {
        if let fixedClockDate {
            worldClockRow(at: fixedClockDate)
        } else if active {
            TimelineView(.everyMinute) { context in
                worldClockRow(at: context.date)
            }
        } else {
            worldClockRow(at: .now)
        }
    }

    private func worldClockRow(at date: Date) -> some View {
        let places = CommandPalette.clockPlaces(at: date)
        let foreground = look.foreground
        return HStack(spacing: 6) {
            Image(systemName: "globe")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.tertiary)
                .padding(.trailing, 2)
                .accessibilityHidden(true)
            ForEach(Array(places.enumerated()), id: \.offset) { index, place in
                let time = PaletteWorldClock.time(place, at: date)
                Button {
                    onCopyClock(index)
                } label: {
                    HStack(spacing: 5) {
                        Text(time)
                            .font(look.font(size: 12.5, weight: place.prominent ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(place.prominent ? .primary : .secondary)
                        Text(place.name)
                            .font(look.font(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(PressButtonStyle(depth: 0.08))
                .hoverFill(foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityLabel("Copy \(place.name) time, \(time)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: PaletteCardLayout.clockHeight)
    }
}

// MARK: - Pinned hero answer card

private struct PaletteHeroAnswerView: View {
    let answer: PaletteAnswer
    let chip: Int
    let selected: Bool
    let chosen: Bool
    let look: PaletteLook
    let rowRadius: CGFloat
    let motion: PaletteMotion
    let onCopyAnswer: (Int) -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let choices = answer.choices
        let activeChip = min(chip, max(choices.count - 1, 0))
        let chosenAnswer = answer.choosing(activeChip)
        let hasChips = choices.count > 1
        let height = PaletteCardLayout.answerHeight(for: answer)
        let cardShape = RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
        let accent = look.accent
        let foreground = look.foreground
        let commitBoost = chosen ? (1 + 0.012 * motion.selection.commit.value * motion.feel.travel) : 1.0

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                answerBadge(answer, accent: accent, foreground: foreground)
                if hasChips {
                    VStack(alignment: .leading, spacing: 2) {
                        answerValue(chosenAnswer.value, size: 21)
                        Text(PaletteAnnouncement.name(of: answer))
                            .font(look.font(size: 11))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    let expression = answer.detail.trimmingCharacters(in: Self.expressionTrimSet)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        answerValue(chosenAnswer.value, size: 24)
                        Text("= \(expression)")
                            .font(look.font(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    onCopyAnswer(activeChip)
                } label: {
                    let pillShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                    HStack(spacing: 4) {
                        Text("Copy")
                        Text("↵").foregroundStyle(selected ? AnyShapeStyle(accent) : AnyShapeStyle(.tertiary))
                    }
                    .font(look.font(size: 11, weight: .medium))
                    .foregroundStyle(selected ? accent : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(pillShape.fill(selected ? accent.opacity(0.16) : foreground.opacity(0.07)))
                    .overlay(pillShape.pixelBorder(selected ? accent.opacity(0.32) : foreground.opacity(0.1)))
                }
                .buttonStyle(PressButtonStyle(depth: 0.1))
                .accessibilityLabel("Copy \(chosenAnswer.value)")
            }
            if hasChips {
                HStack(spacing: 6) {
                    ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                        notationChip(choice, kind: answer.kind, index: index, active: index == activeChip,
                                     accent: accent, foreground: foreground)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: height - 12, maxHeight: height - 12, alignment: .leading)
        .background(cardShape.fill(selected ? accent.opacity(0.14) : foreground.opacity(0.04)))
        .overlay(cardShape.pixelBorder(selected ? accent.opacity(contrast == .increased ? 0.75 : 0.36) : foreground.opacity(0.08)))
        .contentShape(cardShape)
        .onTapGesture { onCopyAnswer(activeChip) }
        .scaleEffect(commitBoost)
        .padding(.horizontal, PaletteCardLayout.listHorizontalPadding)
        .padding(.vertical, 6)
        .frame(height: height)
    }

    private func notationChip(_ choice: String, kind: PaletteAnswer.Kind, index: Int, active: Bool,
                              accent: Color, foreground: Color) -> some View {
        let label = PaletteAnswer.label(of: choice, kind: kind)
        let display = Self.chipDisplay(choice, kind: kind)
        let chipShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button {
            onCopyAnswer(index)
        } label: {
            HStack(spacing: 5) {
                Text(label)
                    .font(look.font(size: 9.5, weight: .semibold))
                    .foregroundStyle(active ? AnyShapeStyle(accent) : AnyShapeStyle(.tertiary))
                Text(display)
                    .font(look.font(size: 11, weight: active ? .medium : .regular))
                    .monospacedDigit()
                    .foregroundStyle(active ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(chipShape.fill(active ? accent.opacity(0.16) : foreground.opacity(0.06)))
            .overlay(chipShape.pixelBorder(active ? accent.opacity(0.45) : foreground.opacity(0.09)))
        }
        .buttonStyle(PressButtonStyle(depth: 0.08))
        .accessibilityLabel("Copy \(label) \(choice)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func answerValue(_ value: String, size: CGFloat) -> some View {
        Text(value)
            .font(look.font(size: size, weight: .semibold))
            .monospacedDigit()
            .contentTransition(.numericText())
            .lineLimit(1)
            .truncationMode(.middle)
    }

    @ViewBuilder
    private func answerBadge(_ answer: PaletteAnswer, accent: Color, foreground: Color) -> some View {
        if let swatch = answer.swatch {
            ZStack {
                Self.checkerboard
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue, opacity: swatch.alpha))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .pixelBorder(foreground.opacity(0.24))
            }
            .frame(width: 30, height: 30)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(accent.opacity(0.18))
                Image(systemName: answer.kind.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: 30, height: 30)
        }
    }

    private static let expressionTrimSet = CharacterSet(charactersIn: " =")

    /// Trims redundant outer `rgb(...)` / `hsl(...)` / `oklch(...)` wrapper when the chip already displays the label.
    private static func chipDisplay(_ choice: String, kind: PaletteAnswer.Kind) -> String {
        guard kind == .color, let open = choice.firstIndex(of: "("), choice.hasSuffix(")") else { return choice }
        return String(choice[choice.index(after: open)..<choice.index(before: choice.endIndex)])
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
}

// MARK: - Section-grouped results list, floating sled & magnetic scrubbing

/// Non-observable scroll metrics box so `.onGeometryChange` during scrolling never invalidates SwiftUI's view tree.
@MainActor
private final class PaletteScrollMetrics {
    var contentTop: CGFloat = 0
    var viewportHeight: CGFloat = 0

    var visibleSpan: ClosedRange<CGFloat> {
        -contentTop...(-contentTop + max(viewportHeight, 0))
    }
}

private struct PaletteResultsListView: View {
    let palette: CommandPalette
    let machine: CommandPaletteStateMachine
    let layout: PaletteCardLayout.ListLayout
    let isLoading: Bool
    let chosenID: String?
    let look: PaletteLook
    let rowRadius: CGFloat
    let reducesMotion: Bool
    let openGeneration: Int
    let icons: WorkspaceAppIcons

    @State private var scrub = PaletteScrub()
    @GestureState private var scrubbing = false
    @State private var scrollMetrics = PaletteScrollMetrics()
    @Environment(\.colorSchemeContrast) private var contrast

    private enum ListElement: Identifiable {
        case topPadding
        case bottomPadding
        case sectionGap(Int)
        case sectionHeader(CommandPaletteStateMachine.Section, Int, Int)
        case rowGap(Int)
        case row(Int)

        var id: String {
            switch self {
            case .topPadding: "pad:top"
            case .bottomPadding: "pad:bottom"
            case let .sectionGap(section): "sgap:\(section)"
            case let .sectionHeader(_, _, section): "shdr:\(section)"
            case let .rowGap(index): "rgap:\(index)"
            case let .row(index): "row:\(index)"
            }
        }
    }

    private func listElements() -> [ListElement] {
        let start = machine.listStartIndex
        let count = max(machine.results.count - start, 0)
        guard count > 0 else { return [] }
        var elements: [ListElement] = []
        elements.reserveCapacity(count * 2 + machine.sections.count * 2 + 2)
        elements.append(.topPadding)
        if machine.sections.isEmpty {
            for offset in 0..<count {
                if offset > 0 { elements.append(.rowGap(start + offset)) }
                elements.append(.row(start + offset))
            }
        } else {
            for (sectionOffset, group) in machine.sections.enumerated() {
                if sectionOffset > 0 { elements.append(.sectionGap(sectionOffset)) }
                elements.append(.sectionHeader(group.section, group.count, sectionOffset))
                for (rowOffset, index) in group.range.enumerated() {
                    if rowOffset > 0 { elements.append(.rowGap(index)) }
                    elements.append(.row(index))
                }
            }
        }
        elements.append(.bottomPadding)
        return elements
    }

    var body: some View {
        let start = machine.listStartIndex
        let listCount = max(machine.results.count - start, 0)
        let elements = listElements()
        let motion = palette.motion
        let pressedID = motion.selection.pressedRowID

        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    // Anchor above top padding so resetting scroll on query change keeps top inset intact.
                    Color.clear.frame(height: 0).id("paletteTop")
                    LazyVStack(spacing: 0) {
                        ForEach(elements) { element in
                            switch element {
                            case .topPadding, .bottomPadding:
                                Color.clear.frame(height: PaletteCardLayout.listVerticalPadding)
                            case .sectionGap:
                                Color.clear.frame(height: PaletteCardLayout.sectionGap)
                            case .rowGap:
                                Color.clear.frame(height: PaletteCardLayout.rowSpacing)
                            case let .sectionHeader(section, count, _):
                                sectionHeader(section, count: count)
                            case let .row(index):
                                let result = machine.results[index]
                                let selected = index == machine.selection
                                let isPressed = pressedID == result.command.id && result.command.isEnabled
                                let isChosen = chosenID == result.command.id
                                let dimmedForCommit = chosenID != nil && !isChosen
                                PaletteRowView(
                                    result: result,
                                    selected: selected,
                                    pressed: isPressed,
                                    chosen: isChosen,
                                    dimmedForCommit: dimmedForCommit,
                                    error: machine.errors[result.command.id],
                                    look: look,
                                    rowRadius: rowRadius,
                                    reducesMotion: reducesMotion,
                                    hoverResetToken: openGeneration,
                                    motion: motion,
                                    icons: icons,
                                    onChoose: { palette.choose(result.command.id) }
                                )
                                .equatable()
                                .padding(.horizontal, PaletteCardLayout.listHorizontalPadding)
                                .id(result.command.id)
                            }
                        }
                    }
                    .background(alignment: .topLeading) {
                        PaletteSelectionSledView(
                            selection: motion.selection,
                            accent: look.accent,
                            rowRadius: rowRadius,
                            contrast: contrast
                        )
                    }
                    .coordinateSpace(name: "paletteList")
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("paletteViewport")).minY } action: {
                        scrollMetrics.contentTop = $0
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("paletteList"))
                            .updating($scrubbing) { _, state, _ in state = true }
                            .onChanged { drag in
                                let enabled = machine.results.dropFirst(start).map(\.command.isEnabled)
                                performScrub(.moved(drag.location, visible: scrollMetrics.visibleSpan,
                                                    enabled: enabled, frames: layout.frames),
                                             listStart: start)
                            }
                            .onEnded { drag in
                                performScrub(.released(drag.location, visible: scrollMetrics.visibleSpan,
                                                       rowCount: listCount, frames: layout.frames),
                                             listStart: start)
                            }
                    )
                    .onChange(of: scrubbing) { _, active in
                        guard !active else { return }
                        // A release has already ended the scrub; anything else that ends the gesture cancels it.
                        Task { @MainActor in performScrub(.cancelled, listStart: start) }
                    }
                }
            }
            .coordinateSpace(name: "paletteViewport")
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                scrollMetrics.viewportHeight = $0
            }
            .onChange(of: openGeneration) { _, _ in
                _ = scrub.handle(.reset)
            }
            .onChange(of: machine.query) { _, _ in
                scroll.scrollTo("paletteTop", anchor: .top)
            }
            .onChange(of: machine.selection) { _, selection in
                guard let selection, machine.results.indices.contains(selection) else { return }
                if selection <= machine.listStartIndex {
                    scroll.scrollTo("paletteTop", anchor: .top)
                } else {
                    withAnimation(reducesMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16)) {
                        scroll.scrollTo(machine.results[selection].command.id)
                    }
                }
            }
        }
        .overlay {
            if listCount == 0 && !isLoading {
                VStack(spacing: 6) {
                    Image(systemName: machine.query.isEmpty ? (machine.scope == .clipboard ? "doc.on.clipboard" : "command") : "magnifyingglass")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(palette.emptyMessage(scope: machine.scope, query: machine.query))
                        .font(look.font(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .transition(.opacity)
            }
        }
    }

    private func sectionHeader(_ section: CommandPaletteStateMachine.Section, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(section.title.uppercased())
                .font(look.font(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(contrast == .increased ? .secondary : .tertiary)
            Spacer(minLength: 0)
            Text("\(count)")
                .font(look.font(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(contrast == .increased ? .secondary : .quaternary)
        }
        .padding(.horizontal, 16)
        .frame(height: PaletteCardLayout.sectionHeaderHeight)
        .accessibilityHidden(true)
    }

    private func performScrub(_ event: PaletteScrub.Event, listStart: Int) {
        let effects = scrub.handle(event)
        for effect in effects {
            switch effect {
            case let .press(pressed):
                let rowID: String? = if pressed, let offset = scrub.pressedRow, machine.results.indices.contains(listStart + offset) {
                    machine.results[listStart + offset].command.id
                } else {
                    nil
                }
                palette.motion.selection.setPressed(pressed, rowID: rowID)
            case let .select(offset): palette.selectFromPointer(listStart + offset)
            case let .choose(offset):
                let index = listStart + offset
                guard machine.results.indices.contains(index) else { continue }
                palette.choose(machine.results[index].command.id)
            }
        }
    }
}

/// The single floating selection sled that glides behind rows, stretches along its travel direction,
/// compresses under pointer press and brightens briefly on command commit.
private struct PaletteSelectionSledView: View {
    let selection: PaletteSelectionMotion
    let accent: Color
    let rowRadius: CGFloat
    let contrast: ColorSchemeContrast

    var body: some View {
        let commit = selection.commit.value
        let pillOpacity = min(1, max(0, selection.opacity.value))
        let shape = RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
        shape
            .fill(accent.opacity(0.2 + 0.16 * commit))
            .overlay(shape.pixelBorder(accent.opacity(contrast == .increased ? 0.72 : (0.34 + 0.26 * commit))))
            .frame(height: selection.pillHeight)
            .scaleEffect(x: selection.pillScaleX, y: selection.pillScaleY, anchor: .center)
            .padding(.horizontal, PaletteCardLayout.listHorizontalPadding)
            .offset(y: selection.pillY)
            .opacity(pillOpacity)
            .allowsHitTesting(false)
    }
}

// MARK: - Row with tactile icon lift, press sink & live switch

private struct PaletteRowView: View, Equatable {
    let result: RankedPaletteCommand
    let selected: Bool
    let pressed: Bool
    let chosen: Bool
    let dimmedForCommit: Bool
    let error: String?
    let look: PaletteLook
    let rowRadius: CGFloat
    let reducesMotion: Bool
    let hoverResetToken: Int
    let motion: PaletteMotion
    let icons: WorkspaceAppIcons
    let onChoose: () -> Void

    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.result == rhs.result
            && lhs.selected == rhs.selected
            && lhs.pressed == rhs.pressed
            && lhs.chosen == rhs.chosen
            && lhs.dimmedForCommit == rhs.dimmedForCommit
            && lhs.error == rhs.error
            && lhs.look == rhs.look
            && lhs.rowRadius == rhs.rowRadius
            && lhs.reducesMotion == rhs.reducesMotion
            && lhs.hoverResetToken == rhs.hoverResetToken
    }

    var body: some View {
        let command = result.command
        let accent = look.accent
        let foreground = look.foreground
        let feel = motion.feel
        let travel = feel.travel
        let detail = command.path.isEmpty ? command.subtitle : ([command.subtitle].compactMap { $0 } + command.path).joined(separator: " › ")

        let iconScale: Double = 1 + (selected ? 0.06 : hovered ? 0.025 : 0.0) * travel
        let pressLook = pressed
            ? PressSink.look(amount: motion.selection.rowPress.value, depth: 0.014, feel: feel)
            : (scale: 1.0, opacity: 1.0)
        let commitBoost = chosen ? (1 + 0.012 * motion.selection.commit.value * travel) : 1.0

        HStack(spacing: 11) {
            ZStack {
                if let id = command.clipboardImage, let image = ClipboardHistory.shared.thumbnail(id, size: 24 * displayScale) {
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
                Text(CommandPaletteView.highlighted(command.title, result.titleMatches,
                                                    font: look.font(size: 13.5, weight: .regular),
                                                    foreground: foreground,
                                                    increasedContrast: contrast == .increased))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let error {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9.5))
                        Text(error)
                            .font(look.font(size: 11))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.orange)
                } else if let detail {
                    Text(detail)
                        .font(look.font(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if let on = command.isOn {
                liveSwitch(on: on, accent: accent, foreground: foreground)
            } else if let shortcut = command.shortcut, !shortcut.isEmpty {
                shortcutBadges(shortcut, selected: selected, foreground: foreground)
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
            RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
                .fill(foreground.opacity(hovered && !selected ? 0.065 : 0))
                .animation(.easeOut(duration: HoverFillFade.duration(hovering: hovered && !selected)), value: hovered && !selected)
        }
        .scaleEffect(pressLook.scale * commitBoost)
        .opacity((command.isEnabled ? 1 : 0.42) * pressLook.opacity * (dimmedForCommit ? 0.55 : 1))
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering != hovered { hovered = hovering }
        }
        .onChange(of: hoverResetToken) { _, _ in
            if hovered { hovered = false }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(command.isOn != nil ? [.isToggle] : (selected ? [.isButton, .isSelected] : .isButton))
        .accessibilityValue(command.isOn.map { $0 ? "On" : "Off" } ?? "")
        .accessibilityAction { onChoose() }
    }

    private func liveSwitch(on: Bool, accent: Color, foreground: Color) -> some View {
        let track = Capsule()
        return ZStack(alignment: on ? .trailing : .leading) {
            track
                .fill(on ? accent : foreground.opacity(0.16))
                .overlay(track.pixelBorder(on ? accent.opacity(0.45) : foreground.opacity(0.14)))
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.24), radius: 1.5, y: 0.5)
                .padding(2)
        }
        .frame(width: 34, height: 19)
        .animation(reducesMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.18), value: on)
        .accessibilityHidden(true)
    }

    private func shortcutBadges(_ shortcut: String, selected: Bool, foreground: Color) -> some View {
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
}

// MARK: - Mechanical keycap footer & magnetic grab handle

private struct PaletteFooterView: View {
    let selectedCommand: PaletteCommand?
    let scope: CommandPaletteStateMachine.Scope
    let resultCount: Int
    let commandCount: Int
    let canCycleChips: Bool
    let look: PaletteLook
    let reducesMotion: Bool
    let motion: PaletteMotion

    @State private var footerHovered = false

    var body: some View {
        let actionLabel = selectedCommand?.action ?? (scope == .clipboard ? "Paste" : "Run")
        let travel = motion.feel.travel
        let showsMove = resultCount > 1

        HStack(spacing: 10) {
            if showsMove {
                PaletteKeycapHintView(key: "↑↓", label: "Move", spring: motion.keyNav, travel: travel, look: look)
            }
            PaletteKeycapHintView(key: "↵", label: actionLabel, spring: motion.keyReturn, travel: travel, look: look)
            if selectedCommand?.answer != nil {
                PaletteKeycapHintView(key: "⌘↵", label: "Paste", spring: motion.keyReturn, travel: travel, look: look)
                    .transition(.opacity)
            }
            if canCycleChips {
                PaletteKeycapHintView(key: "Tab", label: "Format", spring: motion.keyNav, travel: travel, look: look)
                    .transition(.opacity)
            }
            PaletteKeycapHintView(key: "Esc", label: "Close", spring: motion.keyEscape, travel: travel, look: look)
            Spacer()
            if commandCount > 0 {
                Text(scope == .clipboard ? "\(commandCount) \(commandCount == 1 ? "item" : "items")"
                     : "\(commandCount) \(commandCount == 1 ? "command" : "commands")")
                    .font(look.font(size: 11))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .padding(.horizontal, 14)
        .frame(height: PaletteCardLayout.footerHeight)
        .overlay {
            PaletteFooterGripView(
                motion: motion,
                accent: look.accent,
                foreground: look.foreground,
                reducesMotion: reducesMotion,
                footerHovered: footerHovered,
                showsMove: showsMove,
                canCycleChips: canCycleChips
            )
        }
        .contentShape(Rectangle())
        .onHover { footerHovered = $0 }
        .animation(reducesMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16), value: selectedCommand?.answer != nil)
        .animation(reducesMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16), value: canCycleChips)
    }
}

private struct PaletteFooterGripView: View {
    let motion: PaletteMotion
    let accent: Color
    let foreground: Color
    let reducesMotion: Bool
    let footerHovered: Bool
    let showsMove: Bool
    let canCycleChips: Bool

    var body: some View {
        let gripActive = footerHovered || motion.isDragging
        let snapped = motion.snappedToCenter
        let gripWidth: CGFloat = snapped ? 48 : (gripActive ? 42 : 32)
        let showsGrip = gripActive || snapped || !(showsMove && canCycleChips)
        if showsGrip {
            Capsule()
                .fill(snapped
                      ? accent.opacity(0.85)
                      : foreground.opacity(gripActive ? 0.28 : 0.13))
                .frame(width: gripWidth, height: 3.5)
                .shadow(color: snapped ? accent.opacity(0.45) : .clear, radius: 5)
                .animation(reducesMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.18), value: gripActive)
                .animation(reducesMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.18), value: snapped)
                .allowsHitTesting(false)
        }
    }
}

private struct PaletteKeycapHintView: View {
    let key: String
    let label: String
    let spring: Spring
    let travel: Double
    let look: PaletteLook

    var body: some View {
        let p = min(max(spring.value, 0), 1)
        let foreground = look.foreground
        HStack(spacing: 4) {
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
}
