import SwiftUI

/// A group's name, saved on Return or when the field loses focus. A blank name goes back to `placeholder`.
struct GroupNameField: View {
    let placeholder: String
    let name: String
    @Binding var focusRequested: Bool
    /// Drawn as the title of the group's page, without a field's border.
    var inline = false
    let save: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        field
            .labelsHidden()
            .focused($focused)
            .onSubmit(commit)
            .onAppear { text = name }
            // A draft the user hasn't touched follows a rename made elsewhere, so leaving the field can't undo it.
            .onChange(of: name) { oldName, newName in
                if !focused || text == oldName { text = newName }
            }
            .onChange(of: focused) { if !focused { commit() } }
            .onChange(of: focusRequested, initial: true) {
                guard focusRequested else { return }
                focusRequested = false
                focused = true
            }
    }

    @ViewBuilder private var field: some View {
        if inline {
            TextField("Name", text: $text, prompt: Text(""))
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .semibold))
                // The ID made readable is the group's title until it has a name, so it doesn't look like a hint.
                .overlay(alignment: .leading) {
                    if text.isEmpty && !focused {
                        Text(placeholder).font(.system(size: 15, weight: .semibold)).lineLimit(1).allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: 260, alignment: .leading)
                .help("Rename the group. The name shows in Settings only.")
        } else {
            TextField("Name", text: $text, prompt: Text(placeholder)).frame(width: 220)
        }
    }

    private func commit() {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) != name else { return }
        save(text)
    }
}

