import AppKit
import SwiftUI

/// Where something is written down: the field, then buttons for a timer, a reminder and a project, which fill in as the
/// sentence says them. It keeps its height while a sentence takes shape, so nothing moves under what's being typed.
struct LaterComposer<Field: View>: View {
    let draft: LaterStateMachine.Draft?
    let later: Later
    let appearance: WidgetAppearance
    let radius: Double
    let isFocused: Bool
    let keep: () -> Void
    @ViewBuilder let field: Field
    @Environment(\.fixedDate) private var fixedDate

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous), now = fixedDate ?? .now
        let parts = draft?.parts ?? [], found = draft?.found
        VStack(alignment: .leading, spacing: 9) {
            field
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    if let found {
                        LaterChip(appearance: appearance, tint: appearance.accent) {
                            Image(systemName: found.action.symbol)
                            Text(LaterTime.label(found, later.items.filter { found.ids.contains($0.id) }, now: now)).fontWeight(.medium)
                            LaterClearButton(fontSize: appearance.fontSize - 1.5, name: "this and keep the sentence", clear: later.keepWhole)
                        }
                        .help("× keeps the sentence instead.")
                    } else if parts.isEmpty {
                        if let requests = draft?.requests, !requests.isEmpty {
                            let name = requests.count == 1 ? "1 to-do" : "\(requests.count) to-dos"
                            Button(action: later.acceptRequests) {
                                LaterChip(appearance: appearance, isDashed: true) {
                                    Image(systemName: "sparkles")
                                    Text(name)
                                }
                            }
                            .buttonStyle(PressButtonStyle(depth: 0.06))
                            .help("Apple Intelligence found \(name) in this message. Tab or a click keeps those instead.")
                            .accessibilityLabel("Keep the \(name) it asks for instead")
                            .transition(.laterSwap)
                        }
                        LaterWhenChips(reading: draft?.reading ?? LaterReading(kind: .idea, title: ""), suggestion: draft?.suggestion, now: now,
                                       fontSize: appearance.fontSize - 1.5, appearance: appearance, pick: later.pick) {
                            later.choose(draft!.id, $0, as: $1)
                        }
                        LaterProjectButton(project: draft?.reading.project, later: later, fontSize: appearance.fontSize - 1.5, appearance: appearance,
                                           clears: true, prompt: draft?.reading.when == nil ? "Project" : nil) {
                            later.file(under: $0)
                        }
                    } else {
                        LaterChip(appearance: appearance, tint: appearance.accent) {
                            Image(systemName: "sparkles")
                            Text(parts.count == 1 ? "1 to-do" : "\(parts.count) things").fontWeight(.medium)
                            LaterClearButton(fontSize: appearance.fontSize - 1.5, name: "the split and keep it as one", clear: later.keepWhole)
                        }
                        .help("Apple Intelligence found these. × keeps the text as it is.")
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0).overlay(alignment: .trailing) {
                    Image(systemName: "sparkles")
                        .symbolEffect(.pulse, isActive: draft?.isWaiting == true)
                        .opacity(draft?.isWaiting == true ? 0.5 : 0)
                        .accessibilityHidden(true)
                }
                keepButton(count: parts.count).layoutPriority(2)
            }
            .font(appearance.font(size: appearance.fontSize - 1.5))
            .contentTransition(.identity)
            if let draft, draft.isPicking, draft.reading.when != nil {
                LaterTimePicker(draft.reading, hours: later.configuration.hours, now: now, appearance: appearance) {
                    later.choose(draft.id, $0, as: draft.reading.kind)
                } repeat: {
                    later.repeat($0)
                }
                .id(draft.reading.kind)
                .transition(.opacity)
            }
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                HStack(spacing: 8) {
                    Image(systemName: part.reading.kind.symbol).opacity(0.6).frame(width: 15)
                    Text(part.reading.title).fontWeight(.medium)
                    Spacer(minLength: 6)
                    Text([LaterTime.label(part.reading, now: now) ?? "Idea", part.reading.project].compactMap { $0 }.joined(separator: " · ")).opacity(0.55)
                }
                .font(appearance.font(size: appearance.fontSize - 1))
                .lineLimit(1)
                .opacity(draft?.isWaiting == true ? 0.5 : 1)
                .transition(.opacity)
            }
        }
        .padding(10)
        .background(appearance.foreground.opacity(0.065), in: shape)
        .overlay(shape.pixelBorder(isFocused ? appearance.accent.opacity(0.45) : appearance.foreground.opacity(0.11)))
        .clipShape(shape)
        .animation(.easeOut(duration: 0.12), value: isFocused)
    }

    private func keepButton(count: Int) -> some View {
        let name = draft?.found?.verb ?? (count > 0 ? "Keep \(count)" : draft?.reading.kind == .timer ? "Start" : "Keep")
        return Button(action: keep) {
            Text(name)
                .fontWeight(.semibold)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(appearance.accent.opacity(0.28), in: Capsule())
        }
        .buttonStyle(PressButtonStyle(depth: 0.08))
        .opacity(draft?.canKeep == true ? 1 : 0.35)
        .disabled(draft?.canKeep != true)
        .help("\(name) (Return)")
    }
}

extension AnyTransition {
    /// What a button says leaves before what it says next comes in, so the two are never read at once.
    static var laterSwap: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.07)), removal: .opacity.animation(.easeOut(duration: 0.07)))
    }
}

/// A timer or a reminder: the one that's set says when, and the other is a click away, unless a project needs its room.
struct LaterWhenChips: View {
    let reading: LaterReading
    /// When Apple Intelligence takes it to be for.
    var suggestion: LaterReading.When?
    let now: Date
    let fontSize: Double
    let appearance: WidgetAppearance
    let pick: (LaterReading.Kind) -> Void
    let choose: (LaterReading.When?, LaterReading.Kind?) -> Void

    var body: some View {
        let when = reading.when
        ForEach([LaterReading.Kind.timer, .reminder], id: \.self) { each in
            if each == reading.kind, let when {
                LaterTimeChip(when: when, repeats: reading.repeats, now: now, fontSize: fontSize, appearance: appearance, isPill: true,
                              label: LaterTime.label(reading, now: now)) { pick(each) } onChange: { choose($0, each) }
                    // A long project name is cut short before the time is.
                    .layoutPriority(1)
                    .transition(.laterSwap)
            } else if each == .reminder, when == nil, let suggestion, let label = LaterTime.label(suggestion, now: now) {
                Button { choose(suggestion, nil) } label: {
                    LaterChip(appearance: appearance, isDashed: true) {
                        Image(systemName: "sparkles")
                        Text(label)
                    }
                }
                .buttonStyle(PressButtonStyle(depth: 0.06))
                .help("Apple Intelligence suggests \(label). Tab or a click accepts it.")
                .accessibilityLabel("Suggested: \(label)")
                .transition(.laterSwap)
            } else if when == nil || reading.project == nil {
                Button { pick(each) } label: {
                    LaterChip(appearance: appearance) {
                        Image(systemName: each.symbol)
                        if when == nil { Text(each.name).transition(.laterSwap) }
                    }
                }
                .buttonStyle(PressButtonStyle(depth: 0.06))
                .help(each == .timer ? "Set a timer" : "Set a reminder")
                .accessibilityLabel(each == .timer ? "Set a timer" : "Set a reminder")
                .transition(.laterSwap)
            }
        }
    }
}

/// The capsule around a time, a project or what sets one.
struct LaterChip<Content: View>: View {
    let appearance: WidgetAppearance
    var tint: Color?
    var isDashed = false
    @ViewBuilder let content: Content
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 4) { content }
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(hovered || tint != nil ? 0.95 : 0.7)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(tint?.opacity(hovered ? 0.26 : 0.19) ?? appearance.foreground.opacity(isDashed ? 0 : hovered ? 0.13 : 0.075), in: Capsule())
            .overlay {
                if isDashed { Capsule().stroke(appearance.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])) }
            }
            // While its width changes, its words stay inside.
            .clipShape(Capsule())
            .contentShape(Capsule())
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.1), value: hovered)
    }
}

/// When something is due. It moves as it's dragged sideways or scrolled over, and a click opens the time picker.
struct LaterTimeChip: View {
    let when: LaterReading.When
    var repeats: LaterRepeat?
    let now: Date
    let fontSize: Double
    let appearance: WidgetAppearance
    /// Drawn as a chip with × as in the composer; in a row it's plain until the pointer is on it.
    var isPill = false
    /// What it says in place of `when`, such as a timer's time left.
    var label: String?
    let open: () -> Void
    let onChange: (LaterReading.When?) -> Void
    @State private var hovered = false
    /// How far the pointer was at the last step; nil while it isn't dragging.
    @State private var dragged: Double?
    @State private var scrolled = 0.0
    @State private var atEnd = false
    @State private var pushback = Spring(0, role: .snap, epsilon: 0.05)

    var body: some View {
        let label = label ?? LaterTime.label(when, now: now)!
        Group {
            if isPill {
                LaterChip(appearance: appearance, tint: appearance.accent) {
                    if repeats != nil { Image(systemName: "repeat") } else if case .after = when { Image(systemName: "timer") } else { Image(systemName: "bell") }
                    Text(label).monospacedDigit().fontWeight(.medium)
                    LaterClearButton(fontSize: fontSize, name: "time") { onChange(nil) }
                }
            } else {
                HStack(spacing: 4) {
                    if repeats != nil { Image(systemName: "repeat").font(.system(size: fontSize - 2.5, weight: .medium)) }
                    Text(label).monospacedDigit().lineLimit(1)
                }
                .fixedSize()
                .opacity(hovered || dragged != nil ? 0.95 : 0.62)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(appearance.foreground.opacity(hovered || dragged != nil ? 0.1 : 0), in: Capsule())
                .contentShape(Capsule())
                .animation(.easeOut(duration: 0.1), value: hovered)
            }
        }
        .font(appearance.font(size: fontSize))
        .offset(x: pushback.value)
        .onHover { hovered = $0 }
        .modifier(LaterScroll(isHovered: hovered, onScroll: scroll))
        .onTapGesture(perform: open)
        .gesture(DragGesture(minimumDistance: 4).onChanged(drag).onEnded { _ in
            dragged = nil
            atEnd = false
            pushback.to(0)
        })
        .help("Click for the time picker, or drag or scroll to change it")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Due \(label)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1, .normal) }
        .accessibilityActions { if isPill { Button("Remove time") { onChange(nil) } } }
    }

    private func drag(_ value: DragGesture.Value) {
        let distance = value.translation.width - (dragged ?? 0), steps = Int(distance / 14)
        dragged = (dragged ?? 0) + Double(steps) * 14
        if steps != 0 { step(steps, LaterTimeStep.Size(NSEvent.modifierFlags)) }
        if atEnd { pushback.jump(rubberBand(distance, limit: 5)) } else { pushback.to(0) }
    }

    private func scroll(_ event: NSEvent) {
        // The time stays where the fingers left it.
        guard event.momentumPhase == [] else { return }
        if event.phase == .began { scrolled = 0 }
        // With Shift, macOS scrolls sideways.
        scrolled += abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : -event.scrollingDeltaX
        let step = event.hasPreciseScrollingDeltas ? 18.0 : 1, steps = Int(scrolled / step)
        guard steps != 0 else { return }
        scrolled -= Double(steps) * step
        self.step(steps, LaterTimeStep.Size(event.modifierFlags))
    }

    private func step(_ steps: Int, _ size: LaterTimeStep.Size) {
        let result = LaterTimeStep.nudge(when, by: steps, size: size, now: now)!
        // The end is felt once, on reaching it.
        if result.hitsEnd, !atEnd { Haptic.thunk() }
        atEnd = result.hitsEnd
        guard result.when != when else { return }
        onChange(result.when)
        if !atEnd { Haptic.detent() }
    }
}

struct LaterClearButton: View {
    let fontSize: Double
    let name: String
    let clear: () -> Void
    @State private var hovered = false

    var body: some View {
        Button {
            Haptic.pop()
            clear()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: fontSize - 3.5, weight: .bold))
                .opacity(hovered ? 0.95 : 0.5)
                .frame(width: 13, height: 13)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle(depth: 0.12))
        .onHover { hovered = $0 }
        .accessibilityLabel("Remove \(name)")
    }
}

/// The project something is filed under, or a # to file it. A click offers the known ones and a new one.
struct LaterProjectButton: View {
    let project: String?
    let later: Later
    let fontSize: Double
    let appearance: WidgetAppearance
    /// Whether × takes the project away, as in the composer.
    var clears = false
    /// What it says beside the # without a project.
    var prompt: String?
    let onChange: (String?) -> Void
    @State private var choosing = false

    var body: some View {
        LaterChip(appearance: appearance) {
            Button { choosing.toggle() } label: {
                HStack(spacing: 3) {
                    if project == nil || clears { Image(systemName: "number") }
                    // A name that's too long for its row ends in an ellipsis.
                    if let name = project ?? prompt { Text(name.count > 14 ? "\(name.prefix(13))…" : name).transition(.laterSwap) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle(depth: 0.08))
            if clears, project != nil {
                LaterClearButton(fontSize: fontSize, name: "project") { onChange(nil) }
            }
        }
        .font(appearance.font(size: fontSize))
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            LaterProjectList(project: project, later: later) {
                choosing = false
                onChange($0)
            }
        }
        .help(project == nil ? "File under a project" : "Change the project")
        .accessibilityLabel(project.map { "Project \($0)" } ?? "File under a project")
    }
}

private struct LaterProjectList: View {
    let project: String?
    let later: Later
    let choose: (String?) -> Void
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(later.knownProjects, id: \.self) { name in
                LaterListRow(title: name, symbol: name == project ? "checkmark" : "folder",
                             forget: later.projects.contains(name) ? { later.forget(project: name) } : nil) { choose(name) }
            }
            TextField("New project", text: $newName)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .padding(4)
                .onSubmit {
                    // A # reads one word.
                    let name = newName.split(whereSeparator: \.isWhitespace).joined(separator: "-")
                    if !name.isEmpty { choose(name) }
                }
            if project != nil {
                Divider().padding(.vertical, 3)
                LaterListRow(title: "No project", symbol: "xmark") { choose(nil) }
            }
        }
        .padding(6)
        .frame(width: 180)
    }
}

private struct LaterListRow: View {
    let title: String
    let symbol: String
    /// Takes the row off the list, with a × under the pointer.
    var forget: (() -> Void)?
    let choose: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: choose) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).frame(width: 14)
                    Text(title).font(.system(size: 12)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let forget, hovered {
                LaterClearButton(fontSize: 12, name: title, clear: forget).help("Forget this project")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(hovered ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { hovered = $0 }
    }
}
