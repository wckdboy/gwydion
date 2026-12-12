import GwydionDesignSystem
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @Bindable var preferences: ReadingPreferences
    @Environment(\.dismiss) private var dismiss
    @State private var newKeyword = ""
    @State private var imageCacheBytes: Int?
    @State private var imageCacheClearFailed = false

    init(model: AppModel) {
        self.model = model
        self.preferences = model.preferences
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Stepper(value: $preferences.itemBudget, in: 0...500, step: 10) {
                            LabeledContent {
                                preferences.itemBudget == 0 ? Text("No limit", bundle: .module) : Text(preferences.itemBudget, format: .number)
                            } label: {
                                Text("Items per edition", bundle: .module)
                            }
                        }
                        Stepper(value: $preferences.windowDays, in: 0...30) {
                            LabeledContent {
                                preferences.windowDays == 0
                                    ? Text("No limit", bundle: .module)
                                    : Text("\(preferences.windowDays) days", bundle: .module)
                            } label: {
                                Text("Reading window", bundle: .module)
                            }
                        }
                    } header: {
                        Text("Editions", bundle: .module)
                    } footer: {
                        Text("Applies to the next edition you start. Items left out are counted and stay available in All.", bundle: .module)
                    }
                    Section {
                        Picker(LocalizedStringResource("Appearance", bundle: .module), selection: $preferences.appearance) {
                            Text("Dark", bundle: .module).tag(AppearanceChoice.dark)
                            Text("Light", bundle: .module).tag(AppearanceChoice.light)
                            Text("System", bundle: .module).tag(AppearanceChoice.system)
                        }
                        Toggle(LocalizedStringResource("Serif article text", bundle: .module), isOn: $preferences.useSerifBody)
                    } header: {
                        Text("Reader", bundle: .module)
                    } footer: {
                        Text("Text size follows your system Dynamic Type setting.", bundle: .module)
                    }
                    Section {
                        ForEach(preferences.mutedKeywords, id: \.self) { keyword in
                            Text(verbatim: keyword)
                        }
                        .onDelete { preferences.mutedKeywords.remove(atOffsets: $0) }
                        HStack {
                            TextField(LocalizedStringResource("Add keyword", bundle: .module), text: $newKeyword).onSubmit(addKeyword)
                            Button(LocalizedStringResource("Add", bundle: .module), action: addKeyword)
                                .disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    } header: {
                        Text("Muted keywords", bundle: .module)
                    } footer: {
                        Text("Matching items move to Filtered with the reason shown. Nothing is deleted, and you can move any item back.", bundle: .module)
                    }
                    Section {
                        Toggle(LocalizedStringResource("Load images", bundle: .module), isOn: $preferences.loadImages)
                        Button(role: .destructive) {
                            Task {
                                imageCacheClearFailed = await !model.clearImageCache()
                                imageCacheBytes = await model.imageCacheBytes()
                            }
                        } label: {
                            LabeledContent {
                                if let imageCacheBytes {
                                    Text(Int64(imageCacheBytes), format: .byteCount(style: .file))
                                }
                            } label: {
                                Text("Clear image cache", bundle: .module)
                            }
                        }
                    } header: {
                        Text("Images", bundle: .module)
                    } footer: {
                        VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
                            if imageCacheClearFailed {
                                StatusLabel(
                                    Text("Some cached images could not be deleted. Try again.", bundle: .module),
                                    systemImage: "exclamationmark.triangle",
                                    tone: .caution
                                )
                            }
                            Text("Showing an image contacts the server that hosts it, which can see your IP address and when the image was loaded. Known tracking pixels and images declared as tiny are blocked, and Low Data Mode is respected. When off, no images are downloaded: lists show none, and an article offers to load its images one at a time.", bundle: .module)
                        }
                    }
                    Section(LocalizedStringResource("Privacy", bundle: .module)) {
                        Text("Everything stays on this device. Gwydion has no Gwydion account, analytics or advertising. It only contacts the feed addresses you add and the servers of Mastodon or Bluesky accounts you connect.", bundle: .module)
                            .font(.footnote)
                    }
                    Section {
                        LabeledContent {
                            Text(verbatim: Self.versionDescription)
                                .monospacedDigit()
                                .textSelection(.enabled)
                        } label: {
                            Text("Version", bundle: .module)
                        }
                    }
                }
                .glassRows()
            }
            .gwydionBackdrop()
            .task { imageCacheBytes = await model.imageCacheBytes() }
            .navigationTitle(Text("Settings", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringResource("Done", bundle: .module)) { dismiss() }
                }
            }
        }
    }

    /// "0.1.0 (20261212.1405)": marketing version and build number (the release's UTC time, docs/release.md).
    private static var versionDescription: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private func addKeyword() {
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !preferences.mutedKeywords.contains(trimmed) else { return }
        preferences.mutedKeywords.append(trimmed)
        newKeyword = ""
    }
}
