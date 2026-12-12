import GwydionConnectors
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
    /// The robots.txt service whose confirmation is showing (kept after dismissal so the title does not blank out).
    @State private var confirmingRobots: SourcePlatform?
    @State private var showsRobotsConfirmation = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
                            stepperLabel(Text("Items per edition", bundle: .module)) {
                                preferences.itemBudget == 0 ? Text("No limit", bundle: .module) : Text(preferences.itemBudget, format: .number)
                            }
                        }
                        Stepper(value: $preferences.windowDays, in: 0...30) {
                            stepperLabel(Text("Reading window", bundle: .module)) {
                                preferences.windowDays == 0
                                    ? Text("No limit", bundle: .module)
                                    : Text("\(preferences.windowDays) days", bundle: .module)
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
                        Picker(LocalizedStringResource("Play video", bundle: .module), selection: $preferences.videoPlayback) {
                            Text("On Wi-Fi", bundle: .module).tag(VideoPlaybackSetting.wifiOnly)
                            Text("On Wi-Fi and cellular", bundle: .module).tag(VideoPlaybackSetting.always)
                            Text("Ask each time", bundle: .module).tag(VideoPlaybackSetting.off)
                        }
                        .accessibilityIdentifier("settings-video")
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
                        Text("Images and video", bundle: .module)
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
                            Text("Video and audio never play by themselves. They stream from their host only after you tap play, are not saved on this device, and send no cookies. On cellular or in Low Data Mode, or when Load images is off, a tap first says why it waited and offers to play anyway.", bundle: .module)
                        }
                    }
                    Section {
                        Toggle(isOn: Binding(get: { preferences.backgroundRefreshEnabled }, set: { model.setBackgroundRefresh($0) })) {
                            Label(LocalizedStringResource("Refresh in the background", bundle: .module), systemImage: "arrow.triangle.2.circlepath")
                        }
                        .accessibilityIdentifier("settings-background-refresh")
                    } header: {
                        Text("Background refresh", bundle: .module)
                    } footer: {
                        Text("When iOS allows it, Gwydion checks your sources for new items now and then while it is closed, at most once an hour. Not in Low Power Mode or Low Data Mode. It never changes the edition you are reading and sends no notifications: new items wait for your next edition.", bundle: .module)
                    }
                    Section {
                        Toggle(isOn: Binding(get: { preferences.savedItemsInSpotlight }, set: { model.setSavedItemsInSpotlight($0) })) {
                            Label(LocalizedStringResource("Show saved items in Spotlight", bundle: .module), systemImage: "magnifyingglass")
                        }
                        .accessibilityIdentifier("settings-spotlight")
                    } header: {
                        Text("Spotlight", bundle: .module)
                    } footer: {
                        Text("Find saved items from Search on your device by their title, source and the start of your note. The index is kept on your device and managed by iOS (Siri and system search may use it). Turning it off removes your saved items from the index.", bundle: .module)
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
                        ForEach(SourcePlatform.robotsOptIn, id: \.self) { platform in
                            Toggle(isOn: robotsBinding(platform)) {
                                Label { Text(verbatim: platform.displayName) } icon: { Image(systemName: platform.symbolName) }
                            }
                            .accessibilityIdentifier("settings-robots-\(platform.rawValue)")
                        }
                    } header: {
                        Text("Services that ask not to be fetched", bundle: .module)
                    } footer: {
                        Text("Off by default. These services publish feeds, but their robots.txt files ask automated programs not to fetch them. When one is on, you can add it, and Gwydion fetches only the feeds you add. When off, its sources are kept but not refreshed.", bundle: .module)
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
                        Text("Listen reads articles aloud with your device’s own voices; no text leaves the device.", bundle: .module)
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
                Text("Turn on \(confirmingRobots?.displayName ?? "")?", bundle: .module),
                isPresented: $showsRobotsConfirmation,
                presenting: confirmingRobots
            ) { platform in
                Button(LocalizedStringResource("Turn On", bundle: .module)) { preferences.robotsOptIns.insert(platform) }
                Button(LocalizedStringResource("Cancel", bundle: .module), role: .cancel) {}
            } message: { platform in
                Text("\(platform.displayName) asks automated programs not to fetch its feed addresses, in its robots.txt file. Gwydion fetches only the feeds you add, like any feed reader, and does not crawl the site. Decide whether you are comfortable with that. Fetching a feed shows the service your IP address.", bundle: .module)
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

    /// A stepper's title and value side by side, or stacked at accessibility text sizes, where the stepper leaves
    /// too little width for both and the title would break mid-word.
    @ViewBuilder
    private func stepperLabel(_ title: Text, @ViewBuilder value: () -> Text) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                title
                value().foregroundStyle(GwydionColor.muted)
            }
            .accessibilityElement(children: .combine)
        } else {
            LabeledContent { value() } label: { title }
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

    /// Turning a robots.txt service on asks first (issue #36: the user decides); turning it off is immediate.
    private func robotsBinding(_ platform: SourcePlatform) -> Binding<Bool> {
        Binding(
            get: { preferences.robotsOptIns.contains(platform) },
            set: { isOn in
                if isOn {
                    confirmingRobots = platform
                    showsRobotsConfirmation = true
                } else {
                    preferences.robotsOptIns.remove(platform)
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
