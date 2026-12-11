import GwydionDesignSystem
import SwiftUI

struct SettingsView: View {
    @Bindable var preferences: ReadingPreferences
    @Environment(\.dismiss) private var dismiss
    @State private var newKeyword = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $preferences.itemBudget, in: 0...500, step: 10) {
                        LabeledContent("Items per edition", value: preferences.itemBudget == 0 ? String(localized: "No limit") : "\(preferences.itemBudget)")
                    }
                    Stepper(value: $preferences.windowDays, in: 0...30) {
                        LabeledContent("Reading window", value: preferences.windowDays == 0 ? String(localized: "No limit") : String(localized: "\(preferences.windowDays) days"))
                    }
                } header: {
                    Text("Editions")
                } footer: {
                    Text("Applies to the next edition you start. Items left out are counted and stay available in All.")
                }
                Section {
                    Toggle("Serif article text", isOn: $preferences.useSerifBody)
                } header: {
                    Text("Reader")
                } footer: {
                    Text("Text size follows your system Dynamic Type setting.")
                }
                Section {
                    ForEach(preferences.mutedKeywords, id: \.self) { keyword in
                        Text(keyword)
                    }
                    .onDelete { preferences.mutedKeywords.remove(atOffsets: $0) }
                    HStack {
                        TextField("Add keyword", text: $newKeyword).onSubmit(addKeyword)
                        Button("Add", action: addKeyword).disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("Muted keywords")
                } footer: {
                    Text("Matching items move to Filtered with the reason shown. Nothing is deleted, and you can move any item back.")
                }
                Section("Privacy") {
                    Text("Everything stays on this device. Gwydion has no account, analytics or advertising, and only contacts the feed addresses you add.")
                        .font(.footnote)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func addKeyword() {
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !preferences.mutedKeywords.contains(trimmed) else { return }
        preferences.mutedKeywords.append(trimmed)
        newKeyword = ""
    }
}
