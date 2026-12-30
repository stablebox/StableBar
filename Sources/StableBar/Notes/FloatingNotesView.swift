import SwiftUI

/// The floating notes card: the note's title and place in the list, the note itself, and the keys that work in it. It
/// wears the command palette's look.
struct FloatingNotesView: View {
    let notes: FloatingNotes
    let palette: CommandPalette
    /// Off for a still drawn offscreen, which would otherwise draw the caret.
    var focusOnAppear = true
    @FocusState private var focused: Bool
    @State private var noteStepper = SteppedScrollMachine(configuration: .init(axis: .horizontal, stepDistance: 44,
                                                                               ignoreMomentum: true,
                                                                               allowDiscreteVerticalFallback: false))
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let look = palette.look
        let machine = notes.machine
        let shape = RoundedRectangle(cornerRadius: look.cornerRadius, style: .continuous)
        let reduced = palette.motion.feel.reduced
        let scale: CGFloat = notes.presented || reduced ? 1 : 0.94
        VStack(spacing: 0) {
            HStack {
                Text(machine.note?.title ?? "")
                    .font(look.font(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(machine.selected + 1) of \(machine.notes.count)")
                    .font(look.font(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(look.foreground.opacity(0.5))
            }
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(WindowDragArea())
            .overlay { noteSwipeOverlay }
            Rectangle().fill(look.foreground.opacity(0.1)).frame(height: 1)
            TextEditor(text: Binding(get: { notes.machine.note?.text ?? "" }, set: { notes.edit($0) }))
                .font(look.font(size: 14))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
            Text("⌘N New   ⌘[ ⌘] Switch   ⇧⌘⌫ Delete   esc Hide")
                .font(look.font(size: 10.5))
                .foregroundStyle(look.foreground.opacity(0.45))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(WindowDragArea())
                .overlay { noteSwipeOverlay }
        }
        .foregroundStyle(look.foreground)
        .tint(look.accent)
        .modifier(GlassBackground(fill: look.style.background, glass: look.glass, surface: \.popups, shape: shape))
        .overlay {
            if let border = look.border {
                shape.pixelBorder(contrast == .increased ? look.foreground : border.color,
                                  width: contrast == .increased ? max(border.width, 1) : border.width)
            } else {
                shape.pixelBorder(look.foreground.opacity(contrast == .increased ? 0.45 : 0.14))
            }
        }
        .clipShape(shape)
        .opacity(notes.presented ? 1 - (reduced ? 0.2 * notes.edgePush : 0) : 0)
        .scaleEffect(x: scale - (reduced ? 0 : 0.02 * notes.edgePush), y: scale)
        .onAppear { focused = focusOnAppear }
        .onChange(of: notes.presented) { if notes.presented { focused = true } }
        // The editor's undo would otherwise apply the typing of the note shown before to this one.
        .onChange(of: machine.note?.id) { undoManager?.removeAllActions() }
    }

    private var noteSwipeOverlay: some View {
        TrackpadScrollCapture(
            accepts: { event in
                guard palette.store?.configuration?.trackpad.enabled == true else { return false }
                if !event.hasPreciseScrollingDeltas { return event.scrollingDeltaX != 0 }
                if noteStepper.mode != .idle { return true }
                return abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.2
            },
            onScroll: { event in
                noteStepper.configuration.stepDistance = 44 / palette.store!.configuration!.trackpad.sensitivity
                let effects = noteStepper.handle(.scroll(
                    deltaX: event.trackpadWorkspaceHorizontalDelta,
                    deltaY: event.trackpadPhysicalUpDelta,
                    precise: event.hasPreciseScrollingDeltas,
                    phase: event.trackpadScrollPhase,
                    momentum: event.trackpadMomentumPhase
                ))
                for effect in effects {
                    if case let .step(delta) = effect {
                        let before = notes.machine.selected
                        notes.step(delta)
                        if notes.machine.selected != before { Haptic.detent() }
                    }
                }
            }
        )
    }
}
