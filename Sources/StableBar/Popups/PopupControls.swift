import SwiftUI

struct ControlEditingPreference: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct PopupSlider: View {
    let title: String
    let value: Double
    let minimum: Double
    let maximum: Double
    let step: Double
    let appearance: WidgetAppearance
    var continuous = false
    let onChange: (Double) -> Void

    var body: some View {
        PhysicalSteppedSlider(title: title, value: min(max(value, minimum), maximum), range: minimum...maximum, step: step,
                              appearance: appearance, continuous: continuous, onChange: onChange)
    }
}

struct PopupToggle: View {
    let title: String
    let value: Bool
    let appearance: WidgetAppearance
    let onChange: (Bool) -> Void

    var body: some View {
        PhysicalCheckbox(title: title, isOn: value, appearance: appearance, onChange: onChange)
    }
}

struct PopupInput: View {
    let title: String
    let placeholder: String?
    let autofocus: Bool
    let wraps: Bool
    let sendButton: Bool
    /// Whether the send button stops instead of sending.
    let busy: Bool
    let onSubmit: (String) -> Void
    let onStop: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.barPreview) private var preview

    var body: some View {
        if sendButton {
            // The block's style draws the field's shape, as an AI app's message field.
            HStack(alignment: .bottom, spacing: 8) {
                field.textFieldStyle(.plain).frame(minHeight: 28)
                let empty = !busy && text.isEmpty
                Button { busy ? onStop() : submit() } label: {
                    Image(systemName: busy ? "stop.fill" : "arrow.up")
                        .font(.system(size: busy ? 10 : 13, weight: .bold))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(.background)
                        .frame(width: 28, height: 28)
                        .background(.foreground.opacity(empty ? 0.3 : 1), in: Circle())
                }
                .buttonStyle(PressButtonStyle(depth: 0.08))
                .disabled(empty)
                .help(busy ? "Stop" : "Send")
                .accessibilityLabel(busy ? "Stop" : "Send")
            }
        } else {
            field.textFieldStyle(.roundedBorder)
        }
    }

    private var field: some View {
        TextField(title, text: $text, prompt: placeholder.map { Text($0) }, axis: wraps ? .vertical : .horizontal)
            .lineLimit(6)
            .accessibilityLabel(title)
            .focused($focused)
            .onAppear { focused = autofocus && !preview }
            .onSubmit(submit)
            // Return sends; Shift-Return starts a new line, as Option-Return already does in a field that wraps.
            .onKeyPress(.return, phases: .down) { press in
                guard wraps, press.modifiers.contains(.shift) else { return .ignored }
                NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                return .handled
            }
    }

    private func submit() {
        onSubmit(text)
        text = ""
    }
}

/// A pill naming the chosen group, option and level, or chips for the starred presets with the chosen one highlighted,
/// that opens a panel to change them: the groups, and the starred presets, on the left, and on the right the chosen
/// group's options and a bar of its levels. Choices show at once and run `onChange` with all three.
struct PopupChooser: View {
    let title: String
    let chosen: String
    let groups: [[String: String]]
    let options: [[String: String]]
    let levels: [[String: String]]
    /// Starred presets: rows with `group`, `option` and `level`, in the order of their ⌘1 to ⌘9 shortcuts; nil when
    /// options can't be starred.
    let stars: [[String: String]]?
    let onChange: (_ group: String, _ option: String, _ level: String) -> Void
    let onStar: (_ group: String, _ option: String, _ level: String, _ starred: Bool) -> Void
    @State private var group: String?
    @State private var chosenOptions: [String: String] = [:]
    @State private var chosenLevels: [String: String] = [:]
    @State private var starred: [[String: String]]?
    @State private var showsPanel = false
    @State private var showsStars = false
    @State private var panelClosed = Date.distantPast
    @Namespace private var highlight
    @State private var chipModel = PhysicalSegmentModel(selected: 0)
    @State private var chipFrames: [Int: CGRect] = [:]

    private var current: String { group ?? chosen }
    private var presets: [[String: String]] { starred ?? stars ?? [] }
    private func row(_ group: String) -> [String: String] { groups.first { $0["value"] == group } ?? [:] }
    private func options(of group: String) -> [[String: String]] { options.filter { $0["group"] == group } }
    private func levels(of group: String) -> [[String: String]] { levels.filter { $0["group"] == group } }
    private func option(of group: String) -> String { chosenOptions[group] ?? row(group)["option"] ?? options(of: group).first?["value"] ?? "" }
    private func level(of group: String) -> String { chosenLevels[group] ?? row(group)["level"] ?? levels(of: group).first?["value"] ?? "" }
    private func title(_ value: String, in rows: [[String: String]]) -> String { rows.first { $0["value"] == value }?["title"] ?? value }
    private func isChosen(_ preset: [String: String]) -> Bool {
        preset["group"] == current && preset["option"] == option(of: current) && preset["level"] == level(of: current)
    }

    private func choose(_ group: String) {
        self.group = group
        onChange(group, option(of: group), level(of: group))
    }

    private func choose(_ preset: [String: String]) {
        let group = preset["group"] ?? ""
        chosenOptions[group] = preset["option"]
        chosenLevels[group] = preset["level"]
        choose(group)
    }

    private func toggleStar(_ group: String, _ option: String) {
        var presets = presets
        if let index = presets.firstIndex(where: { $0["group"] == group && $0["option"] == option }) {
            let removed = presets.remove(at: index)
            starred = presets
            onStar(group, option, removed["level"] ?? "", false)
        } else {
            presets.append(["group": group, "option": option, "level": level(of: group)])
            starred = presets
            onStar(group, option, level(of: group), true)
        }
    }

    private func togglePanel() {
        // A click on the label while the panel shows closes the panel as the mouse goes down, before the click's action.
        guard showsPanel || Date.now.timeIntervalSince(panelClosed) > 0.3 else { return }
        showsPanel.toggle()
    }

    var body: some View {
        Group {
            if presets.isEmpty {
                Button(action: togglePanel) {
                    HStack(spacing: 6) {
                        if let icon = row(current)["icon"] { Image(systemName: icon).contentTransition(.symbolEffect(.replace)) }
                        (Text(row(current)["title"] ?? current).fontWeight(.semibold)
                            + Text("  ·  \(title(option(of: current), in: options(of: current)))"
                                   + (levels(of: current).isEmpty ? "" : "  ·  \(title(level(of: current), in: levels(of: current)))"))
                            .foregroundStyle(.secondary))
                            .lineLimit(1)
                            .contentTransition(.interpolate)
                        chevron
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressButtonStyle())
                .modifier(FocusRing { FocusRingShape(shape: Capsule()).padding(.horizontal, -3) })
            } else {
                HStack(spacing: 2) {
                    ChipRow(spacing: 2) {
                        ForEach(Array(presets.enumerated()), id: \.offset) { index, preset in
                            chip(preset["group"] ?? "", option: preset["option"] ?? "", level: preset["level"] ?? "", index: index, active: isChosen(preset)) {
                                if isChosen(preset) {
                                    togglePanel()
                                } else {
                                    Haptic.detent()
                                    choose(preset)
                                }
                            }
                            .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command) : nil)
                        }
                    }
                    .clipped()
                    if !presets.contains(where: isChosen) {
                        chip(current, option: option(of: current), level: level(of: current), index: presets.count, active: true, action: togglePanel)
                    }
                    Button(action: togglePanel) { chevron.padding(6).contentShape(Rectangle()) }
                        .buttonStyle(PressButtonStyle(depth: 0.08))
                        .modifier(FocusRing { FocusRingShape(shape: Capsule(), outset: 0) })
                }
                .coordinateSpace(.named(Self.chipSpace))
                .background(alignment: .topLeading) { chipHighlight }
                .onChange(of: activeChip, initial: true) { _, index in chipModel.select(index, haptic: false) }
                .onChange(of: chipCount) { chipFrames = chipFrames.filter { $0.key < chipCount } }
            }
        }
        .accessibilityLabel(title)
        .animation(.snappy(duration: 0.3), value: [current, option(of: current), level(of: current)])
        .animation(.snappy(duration: 0.25), value: showsPanel)
        // The label's width changes with the choice; the panel stays put under a fixed stretch of it.
        .overlay(alignment: .leading) {
            Color.clear.frame(width: 200).allowsHitTesting(false).popover(isPresented: $showsPanel, arrowEdge: .bottom) { panel }
        }
        .onChange(of: showsPanel) { if !showsPanel { panelClosed = .now } }
        .onChange(of: chosen) { group = nil }
        .onChange(of: groups) {
            chosenOptions = [:]
            chosenLevels = [:]
        }
        .onChange(of: stars) { starred = nil }
    }

    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .bold))
            .rotationEffect(.degrees(showsPanel ? 180 : 0))
    }

    private static let chipSpace = "chips"

    /// The chip showing the chosen preset, or the one added after them for a choice that isn't starred.
    private var activeChip: Int { presets.firstIndex(where: isChosen) ?? presets.count }
    private var chipCount: Int { presets.count + (presets.contains(where: isChosen) ? 0 : 1) }

    /// The highlight behind the chosen chip, stretching to it as a segmented control's pill does; chips that don't
    /// fit wait past the edge, and the clip hides the pill with them.
    private var chipHighlight: some View {
        GeometryReader { _ in
            if let rect = chipModel.pill {
                Capsule().fill(.quaternary).frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private func measured(_ index: Int, _ frame: CGRect) {
        chipFrames[index] = frame
        guard chipFrames.count >= chipCount, (0..<chipCount).allSatisfy({ chipFrames[$0] != nil }) else { return }
        chipModel.measured(SegmentGeometry(frames: (0..<chipCount).compactMap { chipFrames[$0] }), selecting: activeChip)
    }

    private func chip(_ group: String, option: String, level: String, index: Int, active: Bool, action: @escaping () -> Void) -> some View {
        ChooserChip(active: active, space: Self.chipSpace, onFrame: { measured(index, $0) }, action: action) {
            HStack(spacing: 5) {
                Text(title(option, in: options(of: group))).fontWeight(active ? .semibold : .regular)
                if !levels(of: group).isEmpty { Text(title(level, in: levels(of: group))).foregroundStyle(.secondary) }
            }
        }
    }

    private var panel: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                if !presets.isEmpty {
                    ChooserRow(selected: showsStars, highlight: highlight) {
                        HStack(spacing: 9) {
                            Image(systemName: "star").frame(width: 18)
                            Text("Starred")
                            Spacer(minLength: 0)
                        }
                    } choose: {
                        showsStars = true
                    }
                }
                ForEach(Array(groups.enumerated()), id: \.offset) { _, row in
                    let value = row["value"] ?? ""
                    ChooserRow(selected: !showsStars && value == current, highlight: highlight) {
                        HStack(spacing: 9) {
                            if let icon = row["icon"] { Image(systemName: icon).frame(width: 18) }
                            Text(row["title"] ?? value)
                            Spacer(minLength: 0)
                        }
                    } choose: {
                        showsStars = false
                        choose(value)
                    }
                }
            }
            .hoverLens(.quinary, cornerRadius: 8)
            .padding(8)
            .frame(width: 168, alignment: .topLeading)
            Divider()
            Group {
                if showsStars { starredPresets } else { details(current) }
            }
            .id(showsStars ? "" : current)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 14)), removal: .opacity))
            .frame(width: 300, alignment: .topLeading)
        }
        // A fixed size keeps the panel still as groups with more or fewer options take turns in it.
        .frame(height: 420, alignment: .top)
        .animation(.snappy(duration: 0.32), value: current)
        .animation(.snappy(duration: 0.32), value: showsStars)
        .onAppear { showsStars = false }
    }

    private var starredPresets: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(presets.enumerated()), id: \.offset) { index, preset in
                    let group = preset["group"] ?? "", option = preset["option"] ?? "", level = preset["level"] ?? ""
                    ChooserRow(selected: false, highlight: highlight) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text([title(option, in: options(of: group)), title(level, in: levels(of: group))].joined(separator: " · "))
                                Text(row(group)["title"] ?? group).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if index < 9 { Text("⌘\(index + 1)").font(.caption).foregroundStyle(.tertiary) }
                            starButton(group, option)
                            checkmark(isChosen(preset))
                        }
                    } choose: {
                        choose(preset)
                    }
                }
            }
            .hoverLens(.quinary, cornerRadius: 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func details(_ group: String) -> some View {
        let row = row(group)
        let levels = levels(of: group)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let icon = row["icon"] {
                    Image(systemName: icon)
                        .font(.system(size: 15))
                        .frame(width: 32, height: 32)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(row["title"] ?? group).font(.headline)
                    if let detail = row["detail"] { Text(detail).font(.callout).foregroundStyle(.secondary) }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(options(of: group).enumerated()), id: \.offset) { _, option in
                        let value = option["value"] ?? ""
                        ChooserRow(selected: false, highlight: highlight) {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option["title"] ?? value)
                                    if let detail = option["detail"] { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                                }
                                Spacer(minLength: 0)
                                if stars != nil { starButton(group, value) }
                                checkmark(value == self.option(of: group))
                            }
                        } choose: {
                            chosenOptions[group] = value
                            choose(group)
                        }
                    }
                }
                .hoverLens(.quinary, cornerRadius: 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            if !levels.isEmpty {
                let level = self.level(of: group)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(row["levelsTitle"] ?? "Level").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(title(level, in: levels)).font(.caption.weight(.semibold)).foregroundStyle(.tint).contentTransition(.interpolate)
                    }
                    LevelBar(title: row["levelsTitle"] ?? "Level", levels: levels, chosen: level) {
                        chosenLevels[group] = $0
                        choose(group)
                    }
                }
                .animation(.snappy(duration: 0.25), value: level)
            }
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func starButton(_ group: String, _ option: String) -> some View {
        let starred = presets.contains { $0["group"] == group && $0["option"] == option }
        return Button { toggleStar(group, option) } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .foregroundStyle(starred ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(depth: 0.08))
        .help(starred ? "Unstar" : "Star with its \((row(group)["levelsTitle"] ?? "level").lowercased())")
    }

    private func checkmark(_ chosen: Bool) -> some View {
        DrawnCheckmark(selected: chosen, style: .tint, size: 15, lineWidth: 2)
    }
}

/// Chips side by side, as many as fit whole. The rest wait past the trailing edge, where clipping hides them and their
/// keyboard shortcuts still work.
private struct ChipRow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let shown = shownCount(sizes, width: proposal.width ?? .infinity)
        let width = sizes.prefix(shown).reduce(0) { $0 + $1.width } + spacing * CGFloat(max(shown - 1, 0))
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let shown = shownCount(sizes, width: bounds.width)
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: index < shown ? x : bounds.maxX + 1000, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            x += sizes[index].width + spacing
        }
    }

    private func shownCount(_ sizes: [CGSize], width: CGFloat) -> Int {
        var used = -spacing
        return sizes.prefix { size in
            used += spacing + size.width
            return used <= width + 0.5
        }.count
    }
}

/// A starred preset in the chooser's label. The chooser draws the highlight behind the chosen one; `onFrame` reports
/// where the chip sits in the coordinate space `space`.
private struct ChooserChip<Label: View>: View {
    let active: Bool
    let space: String
    let onFrame: (CGRect) -> Void
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            label
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .hoverFill(.quinary, in: Capsule(), enabled: !active)
                .contentShape(Capsule())
        }
        .buttonStyle(PressButtonStyle())
        .modifier(FocusRing { FocusRingShape(shape: Capsule(), outset: 0) })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { onFrame($0) }
    }
}

/// A row in the chooser's panel that highlights on hover, and when `selected`, with a highlight that slides between rows.
private struct ChooserRow<Label: View>: View {
    let selected: Bool
    let highlight: Namespace.ID
    @ViewBuilder let label: Label
    let choose: () -> Void

    var body: some View {
        label
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary).matchedGeometryEffect(id: "selection", in: highlight)
                }
            }
            .hoverLensRow(fallbackFill: .quinary, fallbackShape: RoundedRectangle(cornerRadius: 8, style: .continuous), enabled: !selected)
            .contentShape(Rectangle())
            .pressableRow(action: choose)
    }
}

/// Where a level bar's fill ends: after level `index` of `count` in a bar `width` wide.
struct LevelBarFill: Equatable {
    var index: Int
    var count: Int
    var width: Double

    var end: Double { width / Double(max(count, 1)) * Double(index + 1) }

    /// Whether the edge springs here from `old`, for another level; for other levels or another width it jumps.
    func springs(from old: LevelBarFill) -> Bool { old != self && old.count == count && old.width == width }
}

/// Levels side by side in a bar that fills up to the chosen one, its edge springing to each level. Click or drag along
/// it to choose; the pointer previews the level under it.
private struct LevelBar: View {
    let title: String
    let levels: [[String: String]]
    let chosen: String
    let choose: (String) -> Void
    @State private var dragged: Int?
    @State private var hovered: Int?
    @State private var edge = Spring(0, role: .lead, epsilon: 0.05)

    var body: some View {
        let index = dragged ?? levels.firstIndex { $0["value"] == chosen } ?? 0
        GeometryReader { proxy in
            let geometry = SegmentGeometry(frames: levels.indices.map { frame($0, width: proxy.size.width) })
            let segment = proxy.size.width / CGFloat(levels.count)
            let position = { (x: CGFloat) in geometry.index(at: min(max(x, 0), proxy.size.width - 0.5)) ?? 0 }
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.quaternary)
                if let hovered, hovered > index {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.tint.opacity(0.22)).frame(width: segment * CGFloat(hovered + 1))
                }
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.tint).frame(width: max(edge.value, 0))
                ForEach(1..<levels.count, id: \.self) { tick in
                    Capsule()
                        .fill(Double(tick) * segment <= edge.value + 0.5 ? Color.white.opacity(0.45) : Color.primary.opacity(0.18))
                        .frame(width: 2, height: 8)
                        .offset(x: segment * CGFloat(tick) - 1)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { dragged = position($0.location.x) }
                .onEnded {
                    choose(levels[position($0.location.x)]["value"] ?? "")
                    dragged = nil
                })
            .onContinuousHover { phase in
                if case let .active(point) = phase { hovered = position(point.x) } else { hovered = nil }
            }
            .onChange(of: LevelBarFill(index: index, count: levels.count, width: proxy.size.width), initial: true) { old, new in
                if new.springs(from: old) {
                    edge.role = new.index > old.index ? .lead : .trail
                    edge.to(new.end)
                } else {
                    edge.jump(new.end)
                }
            }
        }
        .frame(height: 22)
        .animation(.easeOut(duration: 0.15), value: hovered)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(levels[index]["title"] ?? "")
        .accessibilityAdjustableAction { direction in
            let next = direction == .increment ? min(index + 1, levels.count - 1) : max(index - 1, 0)
            choose(levels[next]["value"] ?? "")
        }
    }

    private func frame(_ index: Int, width: Double) -> CGRect {
        let segment = width / Double(levels.count)
        return CGRect(x: segment * Double(index), y: 0, width: segment, height: 22)
    }
}

struct PopupSegmented: View {
    let title: String
    let value: String
    let options: [PopupControlOption]
    let appearance: WidgetAppearance
    let onChange: (String) -> Void

    var body: some View {
        PhysicalSegmented(title: title, options: options, selection: value, appearance: appearance, onChange: onChange)
    }
}

struct PopupMenuRow: View {
    let item: WidgetMenuItem
    let appearance: WidgetAppearance
    let runAction: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let command = item.onClick {
                Button { runAction(command) } label: { label }
                    .buttonStyle(PressButtonStyle(depth: 0.02))
                    .focused($focused)
            } else {
                label
            }
        }
        .hoverLensRow(fallbackFill: appearance.hoverBackground, fallbackShape: RoundedRectangle(cornerRadius: appearance.cornerRadius), enabled: item.onClick != nil)
        .overlay { if focused { FocusRingShape(shape: RoundedRectangle(cornerRadius: appearance.cornerRadius), outset: 0) } }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title)
                .font(item.onClick == nil ? appearance.font.weight(.semibold) : appearance.font)
            if let detail = item.detail {
                Text(detail).foregroundStyle(appearance.foreground.opacity(0.7))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .contentShape(Rectangle())
    }
}
