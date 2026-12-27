import SwiftUI

extension EnvironmentValues {
    /// The part a render draws as if the pointer were on it, by its name.
    @Entry var pointedPart: String?
}

/// Over a described widget's preview: each of its parts, to click and change by hand or in words.
struct DescribedWidgetParts: View {
    let blocks: [PointedBlock]
    let files: DescribedWidgetFiles
    let writer: WidgetWriter
    /// Shows an edit in the preview while its popover is open.
    let preview: (DescribedWidgetEdit) -> Void
    /// Keeps an edit once its popover closes, with what was asked for in words there.
    let finish: (DescribedWidgetEdit, String) -> Void
    /// The parts the pointer is on and whose popover is open.
    @State private var hovered: Int?
    @State private var pointed: Int?
    @State private var edit: DescribedWidgetEdit?
    @Environment(\.pointedPart) private var sample

    private var front: Int? { pointed ?? hovered ?? sample.flatMap { name in blocks.firstIndex { $0.name == name } } }

    var body: some View {
        GeometryReader { proxy in
            let lit = front.flatMap { blocks.indices.contains($0) ? blocks[$0].path : nil }
            ForEach(blocks.indices, id: \.self) { index in
                let block = blocks[index]
                // Reaching past the part, it answers as the pointer nears.
                let frame = proxy[block.bounds].insetBy(dx: -4, dy: -3)
                Button {
                    edit = DescribedWidgetEdit(block.path, name: block.name, in: files)
                    if edit != nil { pointed = index }
                } label: {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.accentColor.opacity(lit == block.path ? 0.15 : 0))
                        .overlay(RoundedRectangle(cornerRadius: 5).pixelBorder(Color.accentColor.opacity(lit == block.path ? 1 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = index } else if hovered == index { hovered = nil }
                }
                .popover(isPresented: Binding(get: { pointed == index }, set: { if !$0 { pointed = nil } }), arrowEdge: .leading) {
                    if let edit { DescribedWidgetPartEditor(edit: edit, writer: writer, preview: preview, finish: finish) }
                }
                .overlay(alignment: .top) {
                    if front == index { tag(block.name).offset(y: frame.minY < 24 ? frame.height + 2 : -20) }
                }
                .accessibilityLabel("Change \(block.name)")
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
            }
            .animation(.easeOut(duration: 0.12), value: lit)
        }
    }

    private func tag(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

/// Changes one part: color, bold and hiding at once, the rest in words.
private struct DescribedWidgetPartEditor: View {
    @State var edit: DescribedWidgetEdit
    let writer: WidgetWriter
    let preview: (DescribedWidgetEdit) -> Void
    let finish: (DescribedWidgetEdit, String) -> Void
    @State private var text = ""
    @State private var asks = false
    @Environment(\.dismiss) private var dismiss

    private var request: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(edit.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            HStack(spacing: 8) {
                if edit.takesColor {
                    ForEach(PartColor.allCases, id: \.self) { color in
                        let isChosen = edit.color == color
                        Button { change { $0.toggle(color) } } label: {
                            Circle().fill(color.swatch).frame(width: 18, height: 18)
                                .padding(3)
                                .overlay(Circle().pixelBorder(isChosen ? Color.primary : .clear, width: 1.5))
                        }
                        .buttonStyle(PressButtonStyle(depth: 0.08))
                        .help(color.rawValue.capitalized)
                        .accessibilityLabel(color.rawValue.capitalized)
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                    }
                }
                if edit.takesBold {
                    Toggle(isOn: Binding(get: { edit.isBold }, set: { _ in change { $0.toggleBold() } })) { Image(systemName: "bold") }
                        .toggleStyle(.button)
                        .help("Bold")
                        .accessibilityLabel("Bold")
                }
                if edit.canHide {
                    Button("Hide") {
                        change { $0.hide() }
                        dismiss()
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("Ask \(writer.name) to change it…", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .onSubmit(ask)
                Button(action: ask) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 18)) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(request.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                    .disabled(request.isEmpty)
                    .help("Send")
                    .accessibilityLabel("Send the change")
            }
        }
        .font(.system(size: 13))
        .padding(14)
        .frame(width: 280)
        .onDisappear { finish(edit, asks ? request : "") }
    }

    private func change(_ change: (inout DescribedWidgetEdit) -> Void) {
        change(&edit)
        preview(edit)
    }

    private func ask() {
        guard !request.isEmpty else { return }
        asks = true
        dismiss()
    }
}

private extension PartColor {
    var swatch: Color { try! value.decoded(HexColor.self).color }
}
