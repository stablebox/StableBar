import AppKit
import SwiftUI

/// The field Later is typed in: it highlights the words it understood and shows what could follow after the cursor. An
/// `NSTextView`, since SwiftUI's field can draw neither, with undo, dictation and input methods as anywhere else.
struct LaterField: NSViewRepresentable {
    let draft: LaterStateMachine.Draft?
    let placeholder: String
    let fontName: String
    let fontSize: Double
    let foreground: Color
    let accent: Color
    /// Focuses the field each time it changes.
    let focus: Int
    /// Whether ⌘Z in the empty field brings back what was last done.
    let canUndoDone: Bool
    let onChange: (String) -> Void
    let onSubmit: () -> Void
    /// Tab, when there's no text to complete.
    let onTab: () -> Void
    /// Option-click on highlighted words, which makes them plain text.
    let onDismiss: (LaterSpan.Role) -> Void
    /// ⌥↑ and ⌥↓, which move the time.
    let onNudge: (Int, LaterTimeStep.Size) -> Void
    /// ↑ and ↓ in the empty field or a search, and Space in the empty field, which act on the list. It keeps the keyboard, since SwiftUI focuses a list only
    /// with macOS's keyboard navigation on.
    let onMove: (Int) -> Void
    let onSpace: () -> Void
    let onUndoDone: () -> Void
    let onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(field: self) }

    func makeNSView(context: Context) -> LaterFieldScrollView {
        let view = LaterFieldScrollView()
        view.textView.delegate = context.coordinator
        update(view.textView, context: context)
        return view
    }

    func updateNSView(_ view: LaterFieldScrollView, context: Context) {
        let focuses = focus != context.coordinator.field.focus
        context.coordinator.field = self
        update(view.textView, context: context)
        if focuses { view.focus() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LaterFieldScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        return CGSize(width: width, height: nsView.height(forWidth: width))
    }

    private func update(_ view: LaterFieldTextView, context: Context) {
        let text = draft?.text ?? ""
        let font = WidgetFont.installed(name: fontName, size: fontSize, weight: "regular") ?? .systemFont(ofSize: fontSize)
        let color = NSColor(cgColor: foreground.resolve(in: context.environment).cgColor)!
        view.field = self
        // Setting either again would take the underline off what an input method is composing.
        if view.font != font { view.font = font }
        if view.textColor != color { view.textColor = color }
        view.insertionPointColor = NSColor(cgColor: accent.resolve(in: context.environment).cgColor)!
        // Replacing the text while an input method composes in it would end the composition.
        if view.string != text, !view.hasMarkedText() {
            view.string = text
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            if text.isEmpty { view.undoManager?.removeAllActions() }
        }
        view.spans = draft?.highlights.map { ($0.role, NSRange($0.range, in: text)) } ?? []
        view.needsDisplay = true
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var field: LaterField

        init(field: LaterField) { self.field = field }

        func textDidChange(_ notification: Notification) {
            field.onChange((notification.object as! LaterFieldTextView).string)
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard textView.string.isEmpty, replacementString == " " else { return true }
            field.onSpace()
            return false
        }

        // The completion shows only while the cursor is at the end.
        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as! LaterFieldTextView).needsDisplay = true
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let view = textView as! LaterFieldTextView
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    view.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    field.onSubmit()
                }
            case #selector(NSResponder.insertTab(_:)):
                if !view.acceptCompletion() { field.onTab() }
            case #selector(NSResponder.moveRight(_:)):
                return view.acceptCompletion()
            case #selector(NSResponder.moveDown(_:)) where view.string.isEmpty || field.draft?.found != nil:
                field.onMove(1)
            case #selector(NSResponder.moveUp(_:)) where view.string.isEmpty || field.draft?.found != nil:
                field.onMove(-1)
            default:
                return false
            }
            return true
        }
    }
}

/// The field as an offscreen drawing or a preview shows it, where an `NSView` isn't drawn.
struct LaterFieldPicture: View {
    let draft: LaterStateMachine.Draft?
    let placeholder: String
    let fontName: String
    let fontSize: Double
    let foreground: Color
    let accent: Color

    var body: some View {
        let isEmpty = draft?.text.isEmpty != false
        Text(isEmpty ? AttributedString(placeholder) : text(draft!))
            .font(WidgetFont.font(name: fontName, size: fontSize, weight: "regular"))
            .foregroundStyle(foreground.opacity(isEmpty ? 0.4 : 1))
            .lineLimit(6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func text(_ draft: LaterStateMachine.Draft) -> AttributedString {
        var text = AttributedString(draft.text)
        for span in draft.highlights {
            let range = AttributedString.Index(span.range.lowerBound, within: text)!..<AttributedString.Index(span.range.upperBound, within: text)!
            text[range].backgroundColor = span.role == .when ? accent.opacity(0.24) : foreground.opacity(0.11)
        }
        var completion = AttributedString(draft.completion ?? "")
        completion.foregroundColor = foreground.opacity(0.34)
        return text + completion
    }
}

/// Grows with its text, up to six lines, then scrolls.
final class LaterFieldScrollView: NSScrollView {
    let textView = LaterFieldTextView()

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer!.lineFragmentPadding = 2
        textView.setAccessibilityLabel("Something for later")
        documentView = textView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The popup becomes key only once it's shown.
        Task { focus() }
    }

    func focus() {
        guard let window, window.canBecomeKey else { return }
        window.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let layout = textView.layoutManager!, container = textView.textContainer!, laidOut = container.containerSize
        // SwiftUI also asks about widths it won't use.
        defer { container.containerSize = laidOut }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let line = layout.defaultLineHeight(for: textView.font!), used = max(layout.usedRect(for: container).height, line)
        hasVerticalScroller = used > line * 6
        return ceil(min(used, line * 6)) + 2
    }
}

final class LaterFieldTextView: NSTextView {
    var field: LaterField!
    var spans: [(role: LaterSpan.Role, range: NSRange)] = []

    /// What could follow the text, while the cursor is at its end.
    private var completion: String? {
        let end = NSRange(location: (string as NSString).length, length: 0)
        return hasMarkedText() || selectedRange() != end ? nil : field.draft?.completion
    }

    func acceptCompletion() -> Bool {
        guard let completion else { return false }
        insertText(completion + " ", replacementRange: selectedRange())
        Haptic.detent()
        return true
    }

    override func becomeFirstResponder() -> Bool {
        field.onFocusChange(true)
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        field.onFocusChange(false)
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        let up = event.specialKey == .upArrow
        guard event.modifierFlags.contains(.option), up || event.specialKey == .downArrow, !hasMarkedText() else { return super.keyDown(with: event) }
        field.onNudge(up ? 1 : -1, event.modifierFlags.contains(.shift) ? .shift : .normal)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard field.canUndoDone, string.isEmpty, window?.firstResponder === self, undoManager?.canUndo != true,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "z" else {
            return super.performKeyEquivalent(with: event)
        }
        field.onUndoDone()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard event.modifierFlags.contains(.option), let span = spans.first(where: { $0.range.location <= index && index <= NSMaxRange($0.range) }) else {
            return super.mouseDown(with: event)
        }
        Haptic.pop()
        field.onDismiss(span.role)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        // The spans are those of the text before an input method's composition.
        guard !hasMarkedText() else { return }
        let origin = textContainerOrigin
        for span in spans {
            (span.role == .when ? insertionPointColor.withAlphaComponent(0.24) : textColor!.withAlphaComponent(0.11)).setFill()
            layoutManager!.enumerateEnclosingRects(forGlyphRange: layoutManager!.glyphRange(forCharacterRange: span.range, actualCharacterRange: nil),
                                                   withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer!) { line, _ in
                NSBezierPath(roundedRect: line.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: 0.5), xRadius: 4, yRadius: 4).fill()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let end: NSPoint, hint: String, opacity: Double
        if string.isEmpty, !hasMarkedText() {
            (end, hint, opacity) = (NSPoint(x: textContainer!.lineFragmentPadding, y: 0), field.placeholder, 0.38)
        } else if let completion {
            let last = layoutManager!.numberOfGlyphs - 1
            end = NSPoint(x: layoutManager!.boundingRect(forGlyphRange: NSRange(location: last, length: 1), in: textContainer!).maxX,
                          y: layoutManager!.lineFragmentRect(forGlyphAt: last, effectiveRange: nil).minY)
            (hint, opacity) = (completion, 0.32)
        } else {
            return
        }
        let origin = NSPoint(x: textContainerOrigin.x + end.x, y: textContainerOrigin.y + end.y)
        (hint as NSString).draw(with: NSRect(origin: origin, size: NSSize(width: bounds.width - origin.x, height: bounds.height - origin.y)),
                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: font!, .foregroundColor: textColor!.withAlphaComponent(opacity)])
    }
}

extension LaterTimeStep.Size {
    init(_ modifiers: NSEvent.ModifierFlags) {
        self = modifiers.contains(.option) ? .option : modifiers.contains(.shift) ? .shift : .normal
    }
}
