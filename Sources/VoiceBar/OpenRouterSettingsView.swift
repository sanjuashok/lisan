import SwiftUI

struct OpenRouterSettingsView: View {
    @Binding var smartCleanup: Bool
    @Binding var earlyCloudCleanup: Bool
    @AppStorage(OpenRouterPreferences.enabledKey) private var enabled = false
    @AppStorage(OpenRouterPreferences.instructionsKey) private var instructions = OpenRouterPreferences.defaultInstructions
    @State private var pendingKey = ""
    @State private var hasKey = false
    @State private var changingKey = false
    @State private var keyFeedback: String?
    @FocusState private var field: Field?
    private enum Field { case key, instructions }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Use OpenRouter to edit transcripts", isOn: $enabled)
                .disabled((!hasKey && !enabled) || changingKey)
            Text("When enabled, OpenRouter and its model provider receive each transcript and your instructions. Audio stays on this Mac. Requests use GPT-4.1 Mini and your OpenRouter credits.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !enabled {
                Picker("On-device cleanup", selection: $smartCleanup) {
                    Text("Basic · fastest").tag(false)
                    Text("Apple Intelligence when available").tag(true)
                }
            }
            HStack {
                SecureField(hasKey ? "Replace saved API key" : "OpenRouter API key", text: $pendingKey)
                    .focused($field, equals: .key)
                    .modifier(MaterialField(focused: field == .key))
                    .onSubmit { if !pendingKey.isEmpty && !changingKey { updateKey(remove: false) } }
                Button("Save key") { updateKey(remove: false) }
                    .buttonStyle(MaterialButtonStyle(filled: true))
                    .disabled(changingKey || pendingKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if hasKey {
                    Button("Remove key") { updateKey(remove: true) }.disabled(changingKey)
                }
            }
            if let keyFeedback {
                Text(keyFeedback).font(.caption).foregroundStyle(.secondary)
            } else if hasKey {
                Text("API key saved in Keychain.").font(.caption).foregroundStyle(.secondary)
            }
            Text("Editing instructions").fontWeight(.medium)
            TextField("How should OpenRouter edit your dictation?", text: $instructions, axis: .vertical)
                .lineLimit(2...7)
                .focused($field, equals: .instructions)
                .modifier(MaterialField(focused: field == .instructions))
            if enabled {
                Toggle("Try an OpenRouter edit during a pause", isOn: $earlyCloudCleanup)
                Text("Can send unfinished speech before release, even if you cancel. A changed transcript can cost one extra request.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            do { hasKey = try await OpenRouterKeychain.shared.hasKey() }
            catch { keyFeedback = error.localizedDescription }
        }
        .onDisappear { pendingKey = "" }
    }

    private func updateKey(remove: Bool) {
        changingKey = true
        let key = pendingKey
        Task { @MainActor in
            defer { changingKey = false }
            do {
                if remove {
                    try await OpenRouterKeychain.shared.remove()
                    enabled = false
                } else {
                    try await OpenRouterKeychain.shared.save(key)
                }
                hasKey = !remove
                pendingKey = ""
                keyFeedback = remove ? "API key removed. Cleanup runs on this Mac." : "API key saved in Keychain."
            } catch {
                keyFeedback = error.localizedDescription
            }
        }
    }
}
