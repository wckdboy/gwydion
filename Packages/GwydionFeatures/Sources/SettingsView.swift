import GwydionCore
import GwydionDesignSystem
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @Bindable var preferences: ReadingPreferences
    @Environment(\.dismiss) private var dismiss
    @State private var imageCacheBytes: Int?
    @State private var imageCacheClearFailed = false
    @State private var confirmingYouTube = false
    @State private var confirmingWebSpaces = false
    @State private var confirmingRemoveAllSpaces = false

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
                        NavigationLink {
                            FiltersView(model: model)
                        } label: {
                            LabeledContent {
                                Text("\(activeFilterCount) on", bundle: .module)
                            } label: {
                                Label(LocalizedStringResource("Filters", bundle: .module), systemImage: "line.3.horizontal.decrease.circle")
                            }
                        }
                        .accessibilityIdentifier("settings-filters")
                    } footer: {
                        Text("Label, collapse or move posts to Filtered by keyword, source, author, language and more. Nothing is deleted.", bundle: .module)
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
                    Section {
                        Toggle(isOn: youTubeBinding) {
                            Label(LocalizedStringResource("YouTube channels", bundle: .module), systemImage: "play.rectangle")
                        }
                        .accessibilityIdentifier("settings-youtube")
                    } header: {
                        Text("YouTube", bundle: .module)
                    } footer: {
                        Text("Off by default. When on, you can add YouTube channels, and Gwydion fetches each channel’s public feed that Google documents. When off, YouTube sources you added are kept but not refreshed.", bundle: .module)
                    }
                    Section {
                        Toggle(isOn: webSpacesBinding) {
                            Label(LocalizedStringResource("Web spaces", bundle: .module), systemImage: "globe")
                        }
                        .accessibilityIdentifier("settings-web-spaces")
                        // Also when no space is listed but stores remain (saved spaces unreadable, a failed deletion).
                        if model.webSpaces.hasStoredData {
                            Button(LocalizedStringResource("Remove All Spaces", bundle: .module), role: .destructive) {
                                confirmingRemoveAllSpaces = true
                            }
                            .accessibilityIdentifier("settings-remove-all-spaces")
                        }
                    } header: {
                        Text("Experimental", bundle: .module)
                    } footer: {
                        Text("Opens websites such as X or Instagram in a Spaces tab, each in its own isolated browser with its own sign-in. Not yet verified on physical devices. Turning it off hides the tab and keeps your spaces until you remove them.", bundle: .module)
                    }
                    Section(LocalizedStringResource("Privacy", bundle: .module)) {
                        Text("Everything stays on this device. Gwydion has no Gwydion account, analytics or advertising. It only contacts the feed addresses you add and the servers of Mastodon or Bluesky accounts you connect.", bundle: .module)
                            .font(.footnote)
                        if preferences.webSpacesEnabled {
                            Text("With web spaces on, each space you open also contacts its website directly, under that website’s own cookies, tracking and privacy policy.", bundle: .module)
                                .font(.footnote)
                        }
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
            .task { await model.webSpaces.refreshStoreInventory() }
            .alert(
                Text("Turn on YouTube channels?", bundle: .module),
                isPresented: $confirmingYouTube
            ) {
                Button(LocalizedStringResource("Turn On", bundle: .module)) { preferences.allowYouTube = true }
                Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text("Google documents a public feed for every YouTube channel, and Gwydion reads only the feeds of channels you add, like any feed reader. YouTube’s Terms of Service limit automated access to the service, and its robots.txt asks programs not to fetch one of its feed addresses (Gwydion uses the other, documented one). Decide whether you are comfortable with that. Fetching a feed tells YouTube your IP address.", bundle: .module)
            }
            .alert(
                Text("Turn on web spaces?", bundle: .module),
                isPresented: $confirmingWebSpaces
            ) {
                Button(LocalizedStringResource("Turn On", bundle: .module)) { preferences.webSpacesEnabled = true }
                Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text("A space is the real website, with its own sign-in. Each space is stored separately on this device. The website’s own tracking and cookies apply inside it. Gwydion never reads its pages or mixes them into your editions. This feature is experimental.", bundle: .module)
            }
            .confirmationDialog(
                Text("Remove every space?", bundle: .module),
                isPresented: $confirmingRemoveAllSpaces,
                titleVisibility: .visible
            ) {
                Button(LocalizedStringResource("Remove All Spaces", bundle: .module), role: .destructive) {
                    Task { await model.webSpaces.removeAll() }
                }
                Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text("Deletes every space and its sign-in, cookies and site data from this device.", bundle: .module)
            }
            .navigationTitle(Text("Settings", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringResource("Done", bundle: .module)) { dismiss() }
                }
            }
        }
    }

    /// Turning YouTube on asks first (the terms question is the user's to decide); turning it off is immediate.
    private var youTubeBinding: Binding<Bool> {
        Binding(
            get: { preferences.allowYouTube },
            set: { isOn in
                if isOn {
                    confirmingYouTube = true
                } else {
                    preferences.allowYouTube = false
                }
            }
        )
    }

    /// Turning web spaces on explains them first; turning them off only hides the tab (spaces and data are kept).
    private var webSpacesBinding: Binding<Bool> {
        Binding(
            get: { preferences.webSpacesEnabled },
            set: { isOn in
                if isOn {
                    confirmingWebSpaces = true
                } else {
                    preferences.webSpacesEnabled = false
                }
            }
        )
    }

    /// "0.1.0 (20261212.1405)": marketing version and build number (the release's UTC time, docs/release.md).
    private static var versionDescription: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private var activeFilterCount: Int {
        preferences.filterRules.rules.filter { rule in
            guard rule.isEnabled, rule.action != FilterAction.none else { return false }
            // An empty language allow-list matches nothing, so it does not count as an active filter.
            if case let .languages(allowed, _) = rule.condition, allowed.isEmpty { return false }
            return true
        }.count
    }
}
