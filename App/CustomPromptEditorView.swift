import SwiftUI

/// Add / edit one custom prompt. Editing keeps the prompt's id, so past lab runs still reference
/// it by id+name and the active-prompt selection in Settings keeps working after an edit.
struct CustomPromptEditorView: View {
    @ObservedObject private var store = CustomPromptStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var instructions: String
    @State private var showDeleteConfirm = false
    let prompt: CustomPrompt?

    init(prompt: CustomPrompt?) {
        self.prompt = prompt
        _name = State(initialValue: prompt?.name ?? "")
        _instructions = State(initialValue: prompt?.instructions ?? "")
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.words)
            } header: {
                Text("Name")
            }
            Section {
                TextEditor(text: $instructions)
                    .frame(minHeight: 320)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.sentences)
            } header: {
                Text("Instructions")
            } footer: {
                Text("The full system prompt handed to Apple Intelligence, exactly as a built-in variant's instructions. Keep it self-contained: the model only sees this plus the transcript.")
            }
            Section {
                Button("Save") { save() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if prompt != nil {
                    Button("Delete prompt", role: .destructive) { showDeleteConfirm = true }
                }
            }
        }
        .navigationTitle(prompt == nil ? "New custom prompt" : "Edit prompt")
        .confirmationDialog("Delete this custom prompt?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let prompt { store.delete(prompt) }
                dismiss()
            }
        } message: {
            Text("Past lab runs keep their recorded outputs, but the prompt itself is gone; if it was the active cleanup prompt, Settings falls back to Detailed v2.")
        }
    }

    private func save() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prompt {
            store.update(prompt, name: name, instructions: instructions)
        } else {
            store.add(name: name, instructions: instructions)
        }
        dismiss()
    }
}
