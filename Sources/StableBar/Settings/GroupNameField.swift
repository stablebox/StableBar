import SwiftUI

/// A group's name, saved on Return or when the field loses focus. A blank name goes back to `placeholder`.
struct GroupNameField: View {
    let placeholder: String
    let name: String
    @Binding var focusRequested: Bool
    let save: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text, prompt: Text(placeholder))
            .labelsHidden()
            .frame(width: 220)
            .focused($focused)
            .onSubmit(commit)
            .onAppear { text = name }
            .onChange(of: name) { if !focused { text = name } }
            .onChange(of: focused) { if !focused { commit() } }
            .onChange(of: focusRequested, initial: true) {
                guard focusRequested else { return }
                focusRequested = false
                focused = true
            }
    }

    private func commit() {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) != name else { return }
        save(text)
    }
}
