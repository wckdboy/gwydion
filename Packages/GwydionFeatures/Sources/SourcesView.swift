import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// Group name stored when the user does not choose one (also the OPML and storage default). It is
/// data, so it is stored in English and only translated for display.
private let defaultGroupName = "General"

private func displayGroupName(_ group: String) -> Text {
    group == defaultGroupName ? Text("General", bundle: .module) : Text(verbatim: group)
}

struct SourcesView: View {
    @Bindable var model: AppModel
    @State private var showingAdd = false
    @State private var connecting: ConnectAccountView.Provider?
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var export: ExportDocument?
    @State private var importMessage: String?

    var body: some View {
        NavigationStack {
            list
                .gwydionBackdrop()
                .navigationTitle(Text("Sources", bundle: .module))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button(LocalizedStringResource("Add feed URL", bundle: .module), systemImage: "link.badge.plus") { showingAdd = true }
                            Button(LocalizedStringResource("Import OPML", bundle: .module), systemImage: "square.and.arrow.down") { showingImporter = true }
                            Divider()
                            Button(LocalizedStringResource("Connect Mastodon account", bundle: .module), systemImage: "person.crop.circle.badge.plus") { connecting = .mastodon }
                            Button(LocalizedStringResource("Connect Bluesky account", bundle: .module), systemImage: "person.crop.circle.badge.plus") { connecting = .bluesky }
                            Divider()
                            Button(LocalizedStringResource("Export OPML", bundle: .module), systemImage: "square.and.arrow.up") {
                                export = ExportDocument(data: Data(model.exportOPML().utf8), contentType: .opml)
                            }
                            .disabled(model.sources.allSatisfy { $0.provider == .demo })
                            Divider()
                            Button(LocalizedStringResource("Load demo feeds", bundle: .module), systemImage: "sparkles.rectangle.stack") {
                                Task { await model.loadDemo() }
                            }
                        } label: {
                            Label(LocalizedStringResource("Add", bundle: .module), systemImage: "plus")
                        }
                    }
                    ToolbarItem(placement: .secondaryAction) {
                        Button(LocalizedStringResource("Settings", bundle: .module), systemImage: "gearshape") { showingSettings = true }
                    }
                }
                .refreshable { await model.refresh() }
                .sheet(isPresented: $showingAdd) { AddSourceView(model: model) }
                .sheet(item: $connecting) { provider in ConnectAccountView(model: model, provider: provider) }
                .sheet(isPresented: $showingSettings) { SettingsView(preferences: model.preferences) }
                .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.opml, .xml]) { result in
                    Task { await handleImport(result) }
                }
                .fileExporter(
                    isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                    document: export,
                    contentType: export?.contentType ?? .xml,
                    defaultFilename: String(localized: "Gwydion Subscriptions", bundle: .module) + ".opml"
                ) { _ in export = nil }
                .alert(
                    Text("OPML import", bundle: .module),
                    isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })
                ) {
                    Button(LocalizedStringResource("OK", bundle: .module), role: .cancel) {}
                } message: {
                    Text(verbatim: importMessage ?? "")
                }
        }
    }

    @ViewBuilder
    private var list: some View {
        if model.sources.isEmpty {
            StateMessage(
                Text("No sources yet", bundle: .module),
                message: Text("Paste a website or feed address, import an OPML file from another reader, or explore the demo feeds.", bundle: .module),
                systemImage: "dot.radiowaves.up.forward"
            ) {
                Button(LocalizedStringResource("Add feed URL", bundle: .module)) { showingAdd = true }.gwydionPrimaryButton()
                Button(LocalizedStringResource("Import OPML", bundle: .module)) { showingImporter = true }.gwydionSecondaryButton()
                Button(LocalizedStringResource("Load demo feeds", bundle: .module)) { Task { await model.loadDemo() } }.gwydionSecondaryButton()
            }
        } else {
            List {
                let groups = Dictionary(grouping: model.sources, by: \.groupName)
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    Section {
                        ForEach(groups[group] ?? []) { source in
                            SourceRow(source: source, reconnect: { connecting = $0 })
                                .swipeActions {
                                    Button(LocalizedStringResource("Remove", bundle: .module), systemImage: "trash", role: .destructive) {
                                        Task { await model.remove(source) }
                                    }
                                    pauseButton(source)
                                }
                                .contextMenu {
                                    pauseButton(source)
                                    Button(LocalizedStringResource("Remove", bundle: .module), systemImage: "trash", role: .destructive) {
                                        Task { await model.remove(source) }
                                    }
                                }
                        }
                    } header: {
                        displayGroupName(group)
                    }
                    .glassRows()
                }
            }
            .scrollContentBackground(.hidden)
            .readableColumn()
        }
    }

    private func pauseButton(_ source: Source) -> some View {
        Button(
            source.isPaused ? LocalizedStringResource("Resume", bundle: .module) : LocalizedStringResource("Pause", bundle: .module),
            systemImage: source.isPaused ? "play" : "pause"
        ) {
            Task { await model.setPaused(source, paused: !source.isPaused) }
        }
    }

    private func handleImport(_ result: Result<URL, Error>) async {
        switch result {
        case let .success(url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                importMessage = String(localized: "The file could not be read.", bundle: .module)
                return
            }
            if let summary = await model.importOPML(data) {
                importMessage = String(
                    localized: "Imported \(summary.entries.count) feeds. \(summary.duplicateCount) duplicates and \(summary.rejectedCount) unsafe or invalid entries were skipped.",
                    bundle: .module
                )
            }
        case let .failure(error):
            importMessage = error.localizedDescription
        }
    }
}

struct SourceRow: View {
    let source: Source
    var reconnect: (ConnectAccountView.Provider) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
            HStack(spacing: GwydionSpacing.xs) {
                SourceGlyph(title: source.title)
                Text(verbatim: source.title).font(.body.weight(.medium)).foregroundStyle(GwydionColor.ink)
            }
            health
            if let last = source.lastFetchedAt {
                Text("Last fetched \(last.formatted(.relative(presentation: .named)))", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.muted)
            }
            if let message = source.lastErrorMessage, source.health != .healthy {
                Text(verbatim: message).font(.footnote).foregroundStyle(GwydionColor.muted)
            }
            Text(verbatim: source.feedURL.absoluteString)
                .font(.caption.monospaced())
                .foregroundStyle(GwydionColor.muted)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("Capabilities: \(source.capabilities.localizedLabels.joined(separator: ", "))", bundle: .module)
                .font(.caption)
                .foregroundStyle(GwydionColor.muted)
        }
        .padding(.vertical, GwydionSpacing.xxs)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var health: some View {
        if source.isPaused {
            StatusLabel(Text("Paused", bundle: .module), systemImage: "pause.circle")
        } else {
            switch source.health {
            case .healthy: StatusLabel(Text("Healthy", bundle: .module), systemImage: "checkmark.circle", tone: .positive)
            case .stale: StatusLabel(Text("Stale", bundle: .module), systemImage: "clock", tone: .caution)
            case .rateLimited: StatusLabel(Text("Rate limited, will retry later", bundle: .module), systemImage: "hourglass", tone: .caution)
            case .unauthorized:
                if source.provider.requiresAccount {
                    VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                        StatusLabel(Text("Sign-in expired", bundle: .module), systemImage: "lock", tone: .critical)
                        Button(LocalizedStringResource("Sign in again", bundle: .module)) {
                            reconnect(source.provider == .mastodon ? .mastodon : .bluesky)
                        }
                        .font(.footnote)
                        .frame(minHeight: GwydionSpacing.touchTarget)
                    }
                } else {
                    StatusLabel(Text("Access denied", bundle: .module), systemImage: "lock", tone: .critical)
                }
            case .failed: StatusLabel(Text("Refresh failed", bundle: .module), systemImage: "exclamationmark.triangle", tone: .critical)
            }
        }
    }
}

extension ConnectorCapabilities {
    /// Display names for the declared capabilities, in the same order as `labels` (GwydionCore keeps
    /// the English identifiers; translation belongs to the UI layer).
    var localizedLabels: [String] {
        let names: [(ConnectorCapabilities, String)] = [
            (.readTimeline, String(localized: "Read Timeline", bundle: .module)),
            (.readPublicItem, String(localized: "Read Item", bundle: .module)),
            (.media, String(localized: "Media", bundle: .module)),
            (.search, String(localized: "Search", bundle: .module)),
            (.pagination, String(localized: "Pagination", bundle: .module)),
            (.auth, String(localized: "Auth", bundle: .module)),
            (.deletionReconciliation, String(localized: "Deletion Sync", bundle: .module)),
            (.write, String(localized: "Write", bundle: .module)),
            (.embed, String(localized: "Embed", bundle: .module)),
        ]
        return names.filter { contains($0.0) }.map(\.1)
    }
}

extension SourceProvider {
    /// Format names (RSS, Atom, JSON Feed) are proper names; only the demo label is translated.
    var localizedDisplayName: String {
        self == .demo ? String(localized: "Demo Feed", bundle: .module) : displayName
    }
}

struct AddSourceView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var group = String(localized: "General", bundle: .module)
    @State private var isWorking = false
    @State private var candidates: [DiscoveredFeed] = []
    @State private var errorMessage: String?

    /// Maps an empty field or the translated default back to the stored default group.
    private var storedGroupName: String {
        let trimmed = group.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed == String(localized: "General", bundle: .module) ? defaultGroupName : group
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        TextField(LocalizedStringResource("Website or feed address", bundle: .module), text: $address)
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                            .onSubmit(find)
                        TextField(LocalizedStringResource("Group", bundle: .module), text: $group)
                    } footer: {
                        Text("Gwydion looks for standard RSS, Atom or JSON Feed links on the page. Only secure (https) public addresses are allowed.", bundle: .module)
                    }
                    if isWorking {
                        Section { ProgressView(LocalizedStringResource("Looking for feeds…", bundle: .module)) }
                    }
                    if let errorMessage {
                        Section {
                            StatusLabel(Text(verbatim: errorMessage), systemImage: "exclamationmark.triangle", tone: .critical)
                        }
                    }
                    if !candidates.isEmpty {
                        Section(LocalizedStringResource("Feeds found", bundle: .module)) {
                            ForEach(candidates, id: \.url) { feed in
                                Button {
                                    Task {
                                        isWorking = true
                                        await model.subscribe(to: feed, group: storedGroupName)
                                        isWorking = false
                                        dismiss()
                                    }
                                } label: {
                                    VStack(alignment: .leading) {
                                        if let title = feed.title ?? feed.url.host {
                                            Text(verbatim: title)
                                        } else {
                                            Text("Feed", bundle: .module)
                                        }
                                        Text(verbatim: "\(feed.provider.localizedDisplayName) · \(feed.url.absoluteString)")
                                            .font(.caption)
                                            .foregroundStyle(GwydionColor.muted)
                                    }
                                    .frame(minHeight: GwydionSpacing.touchTarget)
                                }
                            }
                        }
                    }
                }
                .glassRows()
            }
            .gwydionBackdrop()
            .navigationTitle(Text("Add source", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedStringResource("Cancel", bundle: .module)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringResource("Find", bundle: .module), action: find)
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
                }
            }
        }
    }

    private func find() {
        Task {
            isWorking = true
            errorMessage = nil
            candidates = []
            do {
                candidates = try await model.discoverFeeds(from: address)
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }
}
