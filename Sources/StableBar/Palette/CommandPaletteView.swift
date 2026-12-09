import AppKit
import SwiftUI

/// The command palette as a cross of glass over the desktop, in the bar theme's popup style: the search field in the
/// middle, answers to the north, apps and windows to the south, what was copied to the west and commands to the east.
/// An arm with nothing to show shrinks to a pill; a click on the clear space between them closes the palette. The
/// clipboard history's own scope shows only its list, under the field. The whole cross arrives, leaves, lifts, banks and
/// pushes back on `PaletteMotion`'s springs.
struct CommandPaletteView: View {
    typealias Axis = CommandPaletteStateMachine.Axis

    let palette: CommandPalette
    var focusOnAppear = true
    /// Leaves room around the cross for its lift, tilt and wall squash; a still drawn offscreen draws the cross alone.
    var insetsForMotion = true
    @FocusState private var focused: Bool
    /// Drawn from each app's large artwork, since some apps ship broken small images.
    @State private var icons = WorkspaceAppIcons()
    /// The row under the pointer, by its arm and id, since the west arm can repeat a command of another arm.
    @State private var hovered: String?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private static let rowHeight: CGFloat = 36
    private static let tileHeight: CGFloat = 44
    private static let headerHeight: CGFloat = 28
    private static let contentInset: CGFloat = 12
    private static let rowInset: CGFloat = 6
    private static let tileInset: CGFloat = 7
    private static let clockInset: CGFloat = 8

    /// Reduce Motion or `bar.motion` set to none.
    private var reduceMotion: Bool { palette.motion.feel.reduced }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.32, dampingFraction: 0.82) }
    private var increased: Bool { contrast == .increased }
    /// `.tertiary`, raised to `.secondary` with Increase Contrast.
    private var faint: HierarchicalShapeStyle { increased ? .secondary : .tertiary }

    private var look: PaletteLook { palette.look }
    private var accent: Color { look.accent }
    private var foreground: Color { look.foreground }
    private var cardRadius: CGFloat { min(max(look.cornerRadius, 6), 16) }
    private var hubRadius: CGFloat { min(max(look.cornerRadius, 8), 16) }
    private var borderWidth: CGFloat { CGFloat(look.border?.width ?? 1) }

    /// Concentric radius for a nested highlight sitting `inset` points inside a card's edge.
    private func innerRadius(inset: CGFloat) -> CGFloat { max(cardRadius - inset, 4) }

    /// A hairline's color: stronger with Increase Contrast.
    private func edge(_ opacity: Double) -> Color { increased ? foreground.opacity(0.5) : foreground.opacity(opacity) }

    /// An edge at rest: the theme's border, its text color with Increase Contrast, else a faint hairline.
    private func restingBorder(_ fallbackOpacity: Double) -> Color {
        if increased { return look.resolved.border(increasedContrast: true) }
        return look.border?.color ?? foreground.opacity(fallbackOpacity)
    }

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
        let leaving = departing != nil
        let pose = motion.cardPose
        GeometryReader { proxy in
            let size = proxy.size
            let hub = CruciformLayout.hubFrame(in: size)
            let yield = yieldOffset(machine)
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { palette.close() }
                    .accessibilityHidden(true)
                connectors(machine, size: size, yield: yield)
                if machine.scope == .clipboard {
                    clipboardArm(machine, size: size)
                } else {
                    arms(machine, size: size)
                }
                searchHub(machine, width: hub.width, loading: !leaving && machine.isLoading, pose: pose)
                    .position(x: hub.midX + yield.width, y: hub.midY + yield.height)
            }
        }
        .foregroundStyle(foreground)
        .tint(accent)
        .animation(self.motion, value: machine.axis)
        .animation(self.motion, value: ArmShapes(machine))
        // Keep transforms 2D affine so a material background's NSVisualEffectView never blanks while moving.
        .scaleEffect(x: pose.scaleX, y: pose.scaleY, anchor: pose.scaleAnchor)
        .rotationEffect(.degrees(pose.bankZ), anchor: .center)
        .offset(x: pose.offsetX, y: pose.offsetY)
        .opacity(pose.opacity)
        .padding(.top, insetsForMotion ? PaletteCardLayout.topInset : 0)
        .padding(.bottom, insetsForMotion ? PaletteCardLayout.bottomInset : 0)
        .padding(.horizontal, insetsForMotion ? PaletteCardLayout.horizontalInset : 0)
        .frame(width: insetsForMotion ? nil : CruciformLayout.panel.width, height: insetsForMotion ? nil : CruciformLayout.panel.height)
        .onAppear { if focusOnAppear { focused = true } }
        .onChange(of: palette.mode) { _, _ in palette.followTheme() }
        .onChange(of: palette.machine.mode) { _, mode in
            if mode == .open {
                focused = true
                hovered = nil
            }
        }
    }

    @ViewBuilder private func arms(_ machine: CommandPaletteStateMachine, size: CGSize) -> some View {
        let north = CruciformLayout.slot(.north, in: size), south = CruciformLayout.slot(.south, in: size)
        let west = CruciformLayout.slot(.west, in: size), east = CruciformLayout.slot(.east, in: size)
        self.north(machine)
            .frame(width: north.width, height: north.height, alignment: .bottom)
            .position(x: north.midX, y: north.midY)
        self.south(machine, slot: south)
            .frame(width: south.width, height: south.height, alignment: .top)
            .position(x: south.midX, y: south.midY)
        self.west(machine, width: west.width, height: west.height)
            .frame(width: west.width, height: west.height, alignment: .trailing)
            .position(x: west.midX, y: west.midY)
        self.east(machine, slot: east)
            .frame(width: east.width, height: east.height, alignment: .leading)
            .position(x: east.midX, y: east.midY)
    }

    private func clipboardArm(_ machine: CommandPaletteStateMachine, size: CGSize) -> some View {
        let slot = CruciformLayout.clipboardSlot(in: size)
        return west(machine, width: slot.width, height: slot.height)
            .frame(width: slot.width, height: slot.height, alignment: .top)
            .position(x: slot.midX, y: slot.midY)
    }

    /// Which arms show a card rather than a pill, whose changes animate.
    private struct ArmShapes: Equatable {
        let north: Bool, south: Bool, west: Bool, east: Bool, sole: Axis?

        init(_ machine: CommandPaletteStateMachine) {
            north = machine.answer != nil || machine.showsClocks
            south = !machine.arms.south.isEmpty
            west = !machine.arms.west.isEmpty || machine.scope == .clipboard
            east = !machine.arms.east.isEmpty
            sole = machine.soleAvailableArm
        }
    }

    // MARK: The search field

    private func searchHub(_ machine: CommandPaletteStateMachine, width hubWidth: CGFloat, loading: Bool,
                           pose: PaletteMotion.CardPose) -> some View {
        let shape = RoundedRectangle(cornerRadius: hubRadius, style: .continuous)
        let change: Animation = reduceMotion ? .easeOut(duration: 0.12) : .easeInOutCubic(duration: 0.18)
        let border = machine.axis == machine.home ? accent.opacity(increased ? 0.9 : 0.45) : restingBorder(0.16)
        let width = max(borderWidth, increased ? 1.5 : 1)
        let refusal = palette.motion.refusalGlow.value
        return HStack(spacing: 9) {
            Image(systemName: machine.scope == .clipboard ? "doc.on.clipboard" : "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(machine.query.isEmpty && machine.scope == .everything ? AnyShapeStyle(.secondary) : AnyShapeStyle(accent))
                .frame(width: 18)
                .accessibilityHidden(true)
            TextField(machine.scope == .clipboard ? "Search what you copied" : "Search, calculate or convert",
                      text: Binding(get: { machine.query }, set: { palette.setQuery($0) }))
                .textFieldStyle(.plain)
                .font(look.font(size: 15))
                .focused($focused)
                .accessibilityHint(machine.scope == .clipboard ? "Up and down arrows choose a copy, Return pastes it"
                    : "Arrow keys move between the results around the field, Return runs the one highlighted")
            ZStack {
                if loading {
                    ProgressView().controlSize(.small).transition(.opacity)
                } else if !machine.query.isEmpty {
                    Button {
                        palette.setQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(faint)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .frame(width: 18)
        }
        .padding(.horizontal, 14)
        .frame(width: hubWidth, height: CruciformLayout.hub.height)
        .clipShape(shape)
        .modifier(GlassBackground(fill: look.style.background, glass: look.glass, surface: \.popups, shape: shape))
        .overlay(shape.pixelBorder(border, width: width))
        .overlay { if refusal > 0.005 { shape.pixelBorder(Color.red.opacity(0.55 * refusal), width: 1.5) } }
        .overlay { notches(machine, hubWidth: hubWidth) }
        .overlay(alignment: .top) {
            // The field's top lights up while a drag holds the cross on the screen's middle.
            if palette.motion.snappedToCenter {
                Capsule().fill(accent.opacity(0.75)).frame(width: 28, height: 2.5).shadow(color: accent.opacity(0.55), radius: 4)
                    .padding(.top, 1).transition(.opacity).allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(pose.shadowOpacity - 0.04), radius: pose.shadowRadius * 0.66, y: pose.shadowY * 0.6)
        .animation(change, value: machine.query.isEmpty)
        .animation(change, value: loading)
    }

    /// The four marks on the field's edges, lit toward the arm in focus and faint toward an empty one. The clipboard
    /// history's scope has only the one toward its list.
    private func notches(_ machine: CommandPaletteStateMachine, hubWidth: CGFloat) -> some View {
        let hubHeight = CruciformLayout.hub.height, clipboard = machine.scope == .clipboard
        return ZStack {
            if !clipboard {
                notch(machine, .north).frame(width: 14, height: 2.5).offset(y: -hubHeight / 2)
                notch(machine, .west).frame(width: 2.5, height: 14).offset(x: -hubWidth / 2)
                notch(machine, .east).frame(width: 2.5, height: 14).offset(x: hubWidth / 2)
            }
            notch(machine, clipboard ? .west : .south).frame(width: 14, height: 2.5).offset(y: hubHeight / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func notch(_ machine: CommandPaletteStateMachine, _ axis: Axis) -> some View {
        let lit = machine.axis == axis
        let armed = machine.axis == .center && machine.soleAvailableArm == axis
        return Capsule()
            .fill(lit ? accent : armed ? accent.opacity(0.6) : foreground.opacity(machine.available(axis) ? 0.32 : 0.1))
            .shadow(color: lit ? accent.opacity(0.8) : .clear, radius: 3)
    }

    /// How far the field gives way, away from the arm in focus.
    private func yieldOffset(_ machine: CommandPaletteStateMachine) -> CGSize {
        CruciformLayout.yieldOffset(toward: reduceMotion ? nil : CommandPalette.arm(machine.axis, scope: machine.scope))
    }

    /// The hairlines from the field to each arm, or to the clipboard history's list in its scope.
    private func connectors(_ machine: CommandPaletteStateMachine, size: CGSize, yield: CGSize) -> some View {
        let resting = CruciformLayout.hubFrame(in: size)
        let hub = resting.offsetBy(dx: yield.width, dy: yield.height)
        let gap = CruciformLayout.gap, center = CGPoint(x: size.width / 2, y: size.height / 2)
        let hair = 1 / max(displayScale, 1)
        let northEnd = resting.minY - gap, southEnd = resting.maxY + gap
        let westEnd = resting.minX - gap, eastEnd = resting.maxX + gap
        let clipboard = machine.scope == .clipboard
        return ZStack {
            if !clipboard {
                line(machine, .north).frame(width: hair, height: max(hub.minY - northEnd, 0)).position(x: center.x, y: (hub.minY + northEnd) / 2)
                line(machine, .west).frame(width: max(hub.minX - westEnd, 0), height: hair).position(x: (hub.minX + westEnd) / 2, y: center.y)
                line(machine, .east).frame(width: max(eastEnd - hub.maxX, 0), height: hair).position(x: (hub.maxX + eastEnd) / 2, y: center.y)
            }
            line(machine, clipboard ? .west : .south).frame(width: hair, height: max(southEnd - hub.maxY, 0))
                .position(x: center.x, y: (hub.maxY + southEnd) / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func line(_ machine: CommandPaletteStateMachine, _ axis: Axis) -> some View {
        Rectangle().fill(machine.axis == axis ? accent.opacity(0.7) : foreground.opacity(machine.available(axis) ? 0.22 : 0.1))
    }

    // MARK: Arms

    /// An arm's glass: lifted toward the field while in focus, washed out while another arm is, and edged in the accent
    /// while it's the only arm showing something, whose first result Return runs.
    private func card<Content: View>(_ machine: CommandPaletteStateMachine, _ axis: Axis, anchor: UnitPoint, tint: Color? = nil,
                                     @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
        let inFocus = machine.axis == axis
        let armed = machine.axis == .center && machine.soleAvailableArm == axis
        let dimmed = machine.axis != .center && machine.axis != axis && machine.axis != machine.home
        let border = tint.map { $0.opacity(increased ? 0.9 : 0.6) }
            ?? (inFocus ? accent.opacity(increased ? 0.9 : 0.5)
                : armed ? accent.opacity(increased ? 0.7 : 0.35)
                : restingBorder(0.14))
        let width = max(borderWidth, inFocus || armed || tint != nil || increased ? 1.5 : 1)
        let washColor: Color = colorScheme == .dark ? .black : .white
        return content()
            .modifier(GlassBackground(fill: look.style.background, glass: look.glass, surface: \.popups, shape: shape))
            // A wash rather than transparency, so the glass stays opaque with Reduce Transparency.
            .overlay { if dimmed { shape.fill(washColor.opacity(reduceTransparency ? 0.34 : 0.24)).allowsHitTesting(false) } }
            .saturation(dimmed ? 0.65 : 1)
            .overlay(shape.pixelBorder(border, width: width))
            .clipShape(shape)
            .shadow(color: .black.opacity(inFocus ? 0.26 : 0.17), radius: inFocus ? 18 : 12, y: inFocus ? 8 : 5)
            .scaleEffect(inFocus && !reduceMotion ? 1.025 : 1, anchor: anchor)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: anchor)))
    }

    /// An empty arm, shrunk to its name so the others have the attention.
    private func pill(_ machine: CommandPaletteStateMachine, symbol: String, title: String, name: String, anchor: UnitPoint) -> some View {
        let resting = machine.axis == .center || machine.axis == machine.home
        return HStack(spacing: 6) {
            Image(systemName: symbol).imageScale(.small)
            Text(title)
        }
        .font(look.font(size: 11, weight: .medium))
        .foregroundStyle(increased ? .secondary : resting ? .tertiary : .quaternary)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .clipShape(Capsule())
        .modifier(GlassBackground(fill: look.style.background, glass: look.glass, surface: \.popups, shape: Capsule()))
        .overlay(Capsule().pixelBorder(restingBorder(0.1), width: max(borderWidth, increased ? 1.5 : 1)))
        .shadow(color: .black.opacity(resting ? 0.12 : 0.07), radius: 8, y: 3)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9, anchor: anchor)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), empty")
    }

    private func header(_ title: String, key: String, count: Int? = nil, trailing: String? = nil) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(title.uppercased())
                .font(look.font(size: 9.5, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing)
                    .font(look.font(size: 9.5, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(faint)
            } else if let count {
                Text("\(count)")
                    .font(look.font(size: 10))
                    .foregroundStyle(faint)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .opacity : .numericText())
            }
        }
        .padding(.horizontal, Self.contentInset)
        .padding(.top, 9)
        .padding(.bottom, 5)
        .frame(height: Self.headerHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(.isHeader)
    }

    /// The mark beside the result Return runs.
    private func returnBadge(prominent: Bool) -> some View {
        Text("↵")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(prominent || increased ? accent : Color.secondary)
            .frame(minWidth: 18, minHeight: 16)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(accent.opacity(prominent ? 0.2 : 0.1)))
            .transition(.opacity)
            .accessibilityHidden(true)
    }

    // MARK: North: answers and the world clock

    @ViewBuilder private func north(_ machine: CommandPaletteStateMachine) -> some View {
        if let answer = machine.answer {
            let inFocus = machine.axis == .north || (machine.axis == .center && machine.selected?.answer != nil)
            card(machine, .north, anchor: .bottom, tint: .teal) {
                VStack(alignment: .leading, spacing: 0) {
                    header(PaletteAnnouncement.name(of: answer), key: "↑", trailing: inFocus ? "EXACT · ↵" : nil)
                    answerBody(answer, machine, inFocus: inFocus)
                        .padding(.horizontal, Self.contentInset)
                        .padding(.top, 2)
                        .padding(.bottom, 11)
                }
            }
        } else if machine.showsClocks {
            card(machine, .north, anchor: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    header("World clock", key: "↑", trailing: "LIVE")
                    WorldClock(active: machine.mode == .open, selected: machine.axis == .north ? machine.chip : nil,
                               accent: accent, cornerRadius: innerRadius(inset: Self.clockInset), increasedContrast: increased,
                               reduceMotion: reduceMotion) { palette.copyAnswer($0) }
                        .padding(.horizontal, Self.clockInset)
                        .padding(.bottom, Self.clockInset)
                }
            }
        } else {
            pill(machine, symbol: "function", title: "Compute", name: "Compute", anchor: .bottom)
        }
    }

    /// The copy pill's color: a deeper teal on a light background, where the bright one is hard to read.
    private var copyTint: Color {
        if increased { return .primary }
        return colorScheme == .light ? Color(red: 0, green: 0.42, blue: 0.45) : .teal
    }

    /// What the answer worked out from: the sum or the amount converted, else the query as typed.
    private static func input(of answer: PaletteAnswer, query: String) -> String {
        switch answer.kind {
        case .math, .unit: answer.detail
        case .base, .color: query.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func answerBody(_ answer: PaletteAnswer, _ machine: CommandPaletteStateMachine, inFocus: Bool) -> some View {
        let choices = answer.choices
        let chip = choices.indices.contains(machine.chip) ? machine.chip : 0
        let inputText = Self.input(of: answer, query: machine.query)
        return VStack(alignment: .leading, spacing: 8) {
            if let swatch = answer.swatch {
                HStack(spacing: 10) {
                    let shape = RoundedRectangle(cornerRadius: innerRadius(inset: 8), style: .continuous)
                    ZStack {
                        Self.checkerboard.clipShape(shape)
                        shape.fill(Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue, opacity: swatch.alpha))
                    }
                    .frame(width: 34, height: 34)
                    .overlay(shape.pixelBorder(edge(0.2)))
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        answerValue(choices[chip], size: 18)
                        Text(inputText)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 6)
                    copyButton(choices[chip], index: chip, prominent: inFocus)
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        answerValue(choices[chip], size: 24)
                        if !inputText.isEmpty {
                            let label = (answer.kind == .math || answer.kind == .unit) && inputText.hasSuffix("=")
                                ? "= " + inputText.dropLast().trimmingCharacters(in: .whitespaces)
                                : inputText
                            Text(label)
                                .font(look.font(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 6)
                    copyButton(choices[chip], index: chip, prominent: inFocus)
                }
            }
            if choices.count > 1 {
                HStack(spacing: 5) {
                    ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                        chipButton(choice, label: PaletteAnswer.label(of: choice, kind: answer.kind), index: index,
                                   selected: index == chip, inFocus: inFocus)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func answerValue(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(look.font(size: size, weight: .bold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .contentTransition(reduceMotion ? .opacity : .numericText())
    }

    private func chipButton(_ choice: String, label: String, index: Int, selected: Bool, inFocus: Bool) -> some View {
        Button {
            palette.copyAnswer(index)
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(selected ? foreground : Color.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Capsule().fill(selected ? accent.opacity(inFocus ? 0.28 : 0.14) : foreground.opacity(0.06)))
                .overlay { if selected && inFocus { Capsule().pixelBorder(accent.opacity(increased ? 1 : 0.5)) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Copy \(choice)")
        .accessibilityLabel("Copy \(choice)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func copyButton(_ choice: String, index: Int, prominent: Bool) -> some View {
        Button {
            palette.copyAnswer(index)
        } label: {
            HStack(spacing: 4) {
                Text("Copy")
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(prominent ? copyTint : Color.secondary)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill((prominent ? Color.teal : foreground).opacity(colorScheme == .light ? 0.14 : 0.12)))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        // The chips give way before the button does.
        .fixedSize()
        .layoutPriority(1)
        .help("Copy \(choice); ⌘Return pastes it")
        .accessibilityLabel("Copy \(choice)")
        .accessibilityHint("Command Return pastes it into the app in front")
        .transition(.opacity)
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

    // MARK: South: apps and windows

    @ViewBuilder private func south(_ machine: CommandPaletteStateMachine, slot: CGRect) -> some View {
        let arm = machine.arms.south
        if arm.isEmpty {
            pill(machine, symbol: "macwindow.on.rectangle", title: "Apps & Windows", name: "Apps & Windows", anchor: .top)
        } else {
            let columns = CommandPaletteStateMachine.southColumns
            let rows = (arm.count + columns - 1) / columns
            let room = max(slot.height - Self.headerHeight - Self.tileInset, 0)
            let height = min(CGFloat(rows) * (Self.tileHeight + 5) - 1, CruciformLayout.southMaxHeight - Self.tileInset, room)
            card(machine, .south, anchor: .top) {
                VStack(spacing: 0) {
                    header("Apps & Windows", key: "↓", count: arm.count)
                    list(machine, .south, height: height, bottomInset: Self.tileInset) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: 5) {
                            ForEach(items(arm, machine), id: \.id) { item in tile(machine.results[item.index], index: item.index, machine) }
                        }
                        .padding(.vertical, 2)
                        .padding(.horizontal, Self.tileInset)
                    }
                }
            }
        }
    }

    private func tile(_ result: RankedPaletteCommand, index: Int, _ machine: CommandPaletteStateMachine) -> some View {
        let command = result.command
        let state = state(of: index, on: .south, machine)
        let radius = innerRadius(inset: Self.tileInset)
        return HStack(spacing: 8) {
            icon(command, selected: state.prominent, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(command.title)
                    .font(look.font(size: 12))
                    .lineLimit(1)
                if let subtitle = command.subtitle {
                    Text(subtitle)
                        .font(look.font(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if state.returns { returnBadge(prominent: state.prominent) }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.tileHeight)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(background(state, resting: foreground.opacity(0.045))))
        .overlay { selectionBorder(state, radius: radius) }
        .opacity(command.isEnabled ? 1 : 0.55)
        .modifier(Pressable(palette: palette, command: command, key: "south:\(command.id)", hovered: $hovered, selected: state.prominent,
                            radius: radius, foreground: foreground, reduceMotion: reduceMotion))
    }

    // MARK: West: memory

    @ViewBuilder private func west(_ machine: CommandPaletteStateMachine, width: CGFloat, height available: CGFloat) -> some View {
        let arm = machine.arms.west
        let clipboard = machine.scope == .clipboard
        if arm.isEmpty, !clipboard {
            pill(machine, symbol: "clock.arrow.circlepath", title: "Memory", name: "Memory", anchor: .trailing)
        } else {
            let room = max(available - Self.headerHeight - Self.rowInset, 0)
            let height = arm.isEmpty ? min(120, room) : min(CGFloat(arm.count) * (Self.rowHeight + 1) + 3, room)
            card(machine, .west, anchor: clipboard ? .top : .trailing) {
                VStack(spacing: 0) {
                    header(clipboard ? "Clipboard" : "Memory", key: clipboard ? "↑↓" : "←", count: arm.isEmpty ? nil : arm.count)
                    if arm.isEmpty {
                        Text(palette.emptyMessage(scope: machine.scope, query: machine.query))
                            .font(look.font(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18)
                            .frame(height: height)
                            .padding(.bottom, Self.rowInset)
                    } else {
                        rows(machine, .west, arm, height: height)
                    }
                }
            }
        }
    }

    // MARK: East: commands

    @ViewBuilder private func east(_ machine: CommandPaletteStateMachine, slot: CGRect) -> some View {
        let arm = machine.arms.east
        if arm.isEmpty {
            pill(machine, symbol: "command", title: machine.query.isEmpty ? "Commands" : "No commands", name: "Commands", anchor: .leading)
        } else {
            let room = max(slot.height - Self.headerHeight - Self.rowInset, 0)
            let height = min(CGFloat(arm.count) * (Self.rowHeight + 1) + 3, room)
            card(machine, .east, anchor: .leading) {
                VStack(spacing: 0) {
                    header("Commands", key: "→", count: arm.count)
                    rows(machine, .east, arm, height: height)
                }
            }
        }
    }

    // MARK: Rows

    private struct Item: Identifiable {
        let index: Int
        let id: String
    }

    private func items(_ arm: [Int], _ machine: CommandPaletteStateMachine) -> [Item] {
        arm.map { Item(index: $0, id: machine.results[$0].command.id) }
    }

    /// A scrolling list that keeps the selected row in view while preserving concentric bottom clearance on the card.
    private func list<Content: View>(_ machine: CommandPaletteStateMachine, _ axis: Axis, height: CGFloat, bottomInset: CGFloat,
                                     @ViewBuilder content: () -> Content) -> some View {
        let content = content()
        return ScrollViewReader { scroll in
            ScrollView {
                content
            }
            .scrollIndicators(.automatic)
            .frame(height: height)
            .padding(.bottom, bottomInset)
            .onChange(of: machine.selection) { _, selection in
                guard let selection, machine.axis == axis || machine.axis == .center, machine.arms[axis].contains(selection),
                      machine.results.indices.contains(selection) else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16)) {
                    scroll.scrollTo(machine.results[selection].command.id)
                }
            }
        }
    }

    private func rows(_ machine: CommandPaletteStateMachine, _ axis: Axis, _ arm: [Int], height: CGFloat) -> some View {
        list(machine, axis, height: height, bottomInset: Self.rowInset) {
            LazyVStack(spacing: 1) {
                ForEach(items(arm, machine), id: \.id) { item in row(machine.results[item.index], index: item.index, on: axis, machine) }
            }
            .padding(.vertical, 2)
            .padding(.horizontal, Self.rowInset)
        }
    }

    private struct RowState {
        /// Selected on the arm in focus, or the first result of the only arm showing something.
        let prominent: Bool
        /// The best match, which Return runs from the search field.
        let pick: Bool
        /// Whether Return runs it.
        var returns: Bool { prominent || pick }
    }

    /// A result's highlight on `axis`: a command the west arm repeats is the pick only on its own arm, and none is while
    /// the answer is selected, which Return copies.
    private func state(of index: Int, on axis: Axis, _ machine: CommandPaletteStateMachine) -> RowState {
        guard index == machine.selection, machine.results.indices.contains(index) else { return RowState(prominent: false, pick: false) }
        if machine.axis == axis { return RowState(prominent: true, pick: false) }
        guard machine.axis == .center, CommandPaletteStateMachine.arm(of: machine.results[index].command) == axis else {
            return RowState(prominent: false, pick: false)
        }
        return RowState(prominent: machine.soleAvailableArm == axis, pick: true)
    }

    private func background(_ state: RowState, resting: Color = .clear) -> Color {
        state.prominent ? accent.opacity(0.22) : state.pick ? accent.opacity(0.12) : resting
    }

    @ViewBuilder private func selectionBorder(_ state: RowState, radius: CGFloat) -> some View {
        if state.prominent {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .pixelBorder(accent.opacity(increased ? 1 : 0.38), width: increased ? 1.5 : 1)
        }
    }

    private func row(_ result: RankedPaletteCommand, index: Int, on axis: Axis, _ machine: CommandPaletteStateMachine) -> some View {
        let command = result.command
        let state = state(of: index, on: axis, machine)
        let error = machine.errors[command.id]
        let detail = command.path.isEmpty ? command.subtitle : ([command.subtitle].compactMap { $0 } + command.path).joined(separator: " › ")
        let radius = innerRadius(inset: Self.rowInset)
        return HStack(spacing: 9) {
            icon(command, selected: state.prominent, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(command.title)
                    .font(look.font(size: 12.5))
                    .lineLimit(1)
                if let error {
                    Text(error)
                        .font(look.font(size: 10.5))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else if let detail {
                    Text(detail)
                        .font(look.font(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let on = command.isOn {
                PaletteSwitch(isOn: on, accent: accent, foreground: foreground) { palette.flip(command.id) }
                    .accessibilityHidden(true)
            } else {
                if let shortcut = command.shortcut, !shortcut.isEmpty {
                    shortcutBadges(shortcut)
                } else if command.id.hasPrefix("audio:replay") {
                    Image(systemName: "waveform")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: state.prominent && !reduceMotion)
                }
                if state.returns { returnBadge(prominent: state.prominent) }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(background(state)))
        .overlay { selectionBorder(state, radius: radius) }
        .opacity(command.isEnabled ? 1 : 0.55)
        .modifier(Pressable(palette: palette, command: command, key: "\(axis):\(command.id)", hovered: $hovered, selected: state.prominent,
                            radius: radius, foreground: foreground, reduceMotion: reduceMotion, error: error))
    }

    @ViewBuilder private func icon(_ command: PaletteCommand, selected: Bool, size: CGFloat) -> some View {
        ZStack {
            if let id = command.clipboardImage, let image = ClipboardHistory.shared.thumbnail(id, size: size * displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).pixelBorder(edge(0.14)))
            } else if let bundle = command.appIcon, let image = icons.image(for: bundle, size: NSSize(width: size, height: size), scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? accent.opacity(0.22) : foreground.opacity(0.06))
                Image(systemName: command.symbol ?? command.kind.symbol)
                    .font(.system(size: size * 0.52, weight: .medium))
                    .foregroundStyle(selected ? accent : .secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func shortcutBadges(_ shortcut: String) -> some View {
        let parts = MenuCommands.badges(shortcut)
        return HStack(spacing: 2) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, glyph in
                Group { if glyph == "🌐" { Image(systemName: "globe").imageScale(.small) } else { Text(glyph) } }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 16, minHeight: 16)
                    .padding(.horizontal, 2)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(foreground.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).pixelBorder(edge(0.1)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut)
    }
}

/// A row or tile's hover, press and click: it answers the pointer at once, and a click runs it, or flips its switch. A
/// disabled one shows no hover and takes no click.
private struct Pressable: ViewModifier {
    let palette: CommandPalette
    let command: PaletteCommand
    /// The arm and id, so a command the west arm repeats lights up only where the pointer is.
    let key: String
    @Binding var hovered: String?
    let selected: Bool
    let radius: CGFloat
    let foreground: Color
    let reduceMotion: Bool
    var error: String?

    func body(content: Content) -> some View {
        let hovering = hovered == key && command.isEnabled
        let isSwitch = command.isOn != nil
        content
            .background {
                if hovering && !selected {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).fill(foreground.opacity(0.065))
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                hovered = inside ? key : (hovered == key ? nil : hovered)
            }
            .onTapGesture { palette.choose(command.id) }
            .disabled(!command.isEnabled)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: selected)
            .animation(.easeOut(duration: HoverFillFade.duration(hovering: hovering)), value: hovering)
            .id(command.id)
            .help(error ?? help)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSwitch ? .isToggle : .isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(isSwitch ? "Flips without closing the palette" : "Closes the palette and runs")
            .accessibilityAction { palette.choose(command.id) }
            .modifier(SwitchValue(isOn: command.isOn))
    }

    /// The full title and where it comes from, which a narrow row may cut short.
    private var help: String {
        let detail = command.path.isEmpty ? command.subtitle : command.pathTitle
        return [command.title, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// A switch's state for VoiceOver, left off rows without one.
private struct SwitchValue: ViewModifier {
    let isOn: Bool?

    func body(content: Content) -> some View {
        if let isOn {
            content.accessibilityValue(isOn ? "On" : "Off")
        } else {
            content
        }
    }
}

/// A switch drawn in the palette's rows, which flips at once with a spring and stays where it's set. With Reduce Motion
/// its knob fades across instead of sliding.
private struct PaletteSwitch: View {
    let isOn: Bool
    let accent: Color
    let foreground: Color
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Capsule().fill(isOn ? accent : foreground.opacity(0.16))
            if reduceMotion {
                HStack(spacing: 0) {
                    knob.opacity(isOn ? 0 : 1)
                    Spacer(minLength: 0)
                    knob.opacity(isOn ? 1 : 0)
                }
            } else {
                knob.frame(maxWidth: .infinity, alignment: isOn ? .trailing : .leading)
            }
        }
        .frame(width: 30, height: 18)
        .overlay(Capsule().pixelBorder(foreground.opacity(0.12)))
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.26, dampingFraction: 0.7), value: isOn)
        .contentShape(Capsule())
        .onTapGesture(perform: action)
    }

    private var knob: some View {
        Circle()
            .fill(.white)
            .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
            .padding(2)
            .frame(width: 18, height: 18)
    }
}

/// The time here and in up to three other places, while nothing is typed; a click on a place, or Return on the one
/// selected, copies its time.
private struct WorldClock: View {
    /// Whether the palette is open; closed, the clock stops ticking.
    let active: Bool
    /// The place the arrows chose while the north arm has the focus.
    let selected: Int?
    let accent: Color
    let cornerRadius: CGFloat
    let increasedContrast: Bool
    let reduceMotion: Bool
    let copy: (Int) -> Void

    var body: some View {
        if active {
            TimelineView(.everyMinute) { context in clocks(context.date) }
        } else {
            clocks(.now)
        }
    }

    private func clocks(_ date: Date) -> some View {
        let places = CommandPalette.clockPlaces(at: date)
        return HStack(alignment: .top, spacing: 4) {
            ForEach(Array(places.enumerated()), id: \.element.name) { index, place in
                let time = PaletteWorldClock.time(place, at: date)
                Button {
                    copy(index)
                } label: {
                    cell(place, time: time, selected: index == selected)
                }
                .buttonStyle(.plain)
                .help("Copy \(time)")
                .accessibilityLabel("\(place.name), \(time)")
                .accessibilityHint("Copies the time")
                .accessibilityAddTraits(index == selected ? .isSelected : [])
            }
        }
    }

    private func cell(_ place: PaletteWorldClock.Place, time: String, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return VStack(alignment: .center, spacing: 1) {
            Text(time)
                .font(.system(size: place.prominent ? 17 : 13, weight: place.prominent ? .semibold : .medium, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(spacing: 3) {
                Text(place.name)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if selected {
                    Text("↵").font(.system(size: 9, weight: .semibold)).foregroundStyle(accent).accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .bottom)
        .background(shape.fill(selected ? accent.opacity(0.2) : .clear))
        .overlay { if selected { shape.pixelBorder(accent.opacity(increasedContrast ? 1 : 0.4), width: increasedContrast ? 1.5 : 1) } }
        .contentShape(shape)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.15), value: selected)
        .accessibilityElement(children: .combine)
    }
}
