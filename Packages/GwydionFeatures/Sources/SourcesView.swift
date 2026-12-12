import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// Group name stored when the user does not choose one (also the OPML and storage default). It is
/// data, so it is stored in English and only translated for display.
let defaultGroupName = "General"

private func displayGroupName(_ group: String) -> Text {
    group == defaultGroupName ? Text("General", bundle: .module) : Text(verbatim: group)
}

struct SourcesView: View {
    @Bindable var model: AppModel
    /// An address for Add Source, from the "Add a source" shortcut (issue #54): opens the sheet prefilled. The
    /// user still finds and confirms the feed; nothing is subscribed silently.
    var addRequest: Binding<String?> = .constant(nil)
    @State private var showingAdd = false
    @State private var addPrefill = AddressRequest(address: "")
    @State private var connecting: ConnectAccountView.Provider?
    @State private var showingImporter = false
    @Environment(\.openGwydionSettings) private var openSettings
    @State private var export: ExportDocument?
    @State private var importMessage: String?

    var body: some View {
        NavigationStack {
            list
                .gwydionBackdrop()
                .navigationTitle(Text("Sources", bundle: .module))
                .navigationSubtitle(Text(verbatim: subtitle))
                .toolbar {
                    // Settings and Add share one glass capsule.
                    ToolbarItemGroup(placement: .primaryAction) {
                        // ⌘, is an app-level command (GwydionCommands) on iPad, so it works from every tab there.
                        Button(LocalizedStringResource("Settings", bundle: .module), systemImage: "gearshape") { openSettings?() }
                            .phoneKeyboardShortcut(",")
                        Menu {
                            Button(LocalizedStringResource("Add source", bundle: .module), systemImage: "link.badge.plus") { showingAdd = true }
                                .accessibilityIdentifier("add-source")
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
                }
                .refreshable { await model.refresh() }
                .sheet(isPresented: $showingAdd, onDismiss: { addPrefill = AddressRequest(address: "") }) {
                    AddSourceView(model: model, initialAddress: addPrefill.address, request: addPrefill)
                }
                .onChange(of: addRequest.wrappedValue, initial: true) { _, address in
                    guard let address else { return }
                    addRequest.wrappedValue = nil
                    // Already open: the sheet takes the new address instead of the request being dropped.
                    addPrefill = AddressRequest(address: address)
                    showingAdd = true
                }
                .tracksModal(showingAdd)
                .sheet(item: $connecting) { provider in ConnectAccountView(model: model, provider: provider) }
                .tracksModal(connecting != nil)
                .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.opml, .xml]) { result in
                    Task { await handleImport(result) }
                }
                .tracksModal(showingImporter)
                .fileExporter(
                    isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                    document: export,
                    contentType: export?.contentType ?? .xml,
                    defaultFilename: String(localized: "Gwydion Subscriptions", bundle: .module) + ".opml"
                ) { _ in export = nil }
                .tracksModal(export != nil)
                .alert(
                    Text("OPML import", bundle: .module),
                    isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })
                ) {
                    Button(LocalizedStringResource("OK", bundle: .module), role: .cancel) {}
                } message: {
                    Text(verbatim: importMessage ?? "")
                }
                .tracksModal(importMessage != nil)
        }
    }

    /// "6 sources · Updated 5 minutes ago" (or "Refreshing…"). Nothing before the first source.
    private var subtitle: String {
        guard !model.sources.isEmpty else { return "" }
        var parts = [String(localized: "\(model.sources.count) sources", bundle: .module)]
        if model.isRefreshing {
            parts.append(String(localized: "Refreshing…", bundle: .module))
        } else if let last = model.lastSuccessfulRefresh {
            parts.append(String(localized: "Updated \(last.formatted(.relative(presentation: .named)))", bundle: .module))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var list: some View {
        if model.sources.isEmpty {
            StateMessage(
                Text("No sources yet", bundle: .module),
                message: Text("Paste a website or feed address, import an OPML file from another reader, or explore the demo feeds.", bundle: .module),
                systemImage: "dot.radiowaves.up.forward"
            ) {
                Button(LocalizedStringResource("Add source", bundle: .module)) { showingAdd = true }.gwydionPrimaryButton()
                Button(LocalizedStringResource("Import OPML", bundle: .module)) { showingImporter = true }.gwydionSecondaryButton()
                Button(LocalizedStringResource("Load demo feeds", bundle: .module)) { Task { await model.loadDemo() } }.gwydionSecondaryButton()
            }
        } else {
            List {
                // Refresh trouble first: offline or every source failing, otherwise the unhealthy sources.
                if model.refreshNotice != nil {
                    Section { RefreshFailureNotice(model: model) }
                        .glassRows()
                } else if !model.sourcesNeedingAttention.isEmpty {
                    Section { SourcesAttentionSummary(model: model) }
                        .glassRows()
                }
                let groups = Dictionary(grouping: model.sources, by: \.groupName)
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    Section {
                        ForEach(groups[group] ?? []) { source in
                            SourceRow(source: source, availability: model.providerAvailability, reconnect: { connecting = $0 })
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
            .glassScrollEdges()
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
                var message = String(
                    localized: "Imported \(summary.imported) feeds. \(summary.duplicates) duplicates and \(summary.rejected) unsafe or invalid entries were skipped.",
                    bundle: .module
                )
                if summary.unavailable > 0 {
                    message += " " + String(
                        localized: "\(summary.unavailable) entries from services Gwydion does not offer yet, such as YouTube or Reddit, were skipped.",
                        bundle: .module
                    )
                }
                importMessage = message
            }
        case let .failure(error):
            importMessage = error.localizedDescription
        }
    }
}

struct SourceRow: View {
    let source: Source
    /// Which platforms are offered now; a YouTube source pauses while YouTube is switched off.
    let availability: ProviderAvailability
    var reconnect: (ConnectAccountView.Provider) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
            HStack(spacing: GwydionSpacing.xs) {
                SourceGlyph(title: source.title)
                Text(verbatim: source.title).font(.body.weight(.medium)).foregroundStyle(GwydionColor.ink)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: GwydionSpacing.s) {
                    PlatformBadge(source: source)
                    health
                }
                VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                    PlatformBadge(source: source)
                    health
                }
            }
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
        if !availability.isAvailable(source.platform) {
            // Kept with its cached items, but no longer refreshed: say why instead of showing "Healthy".
            StatusLabel(
                Text(verbatim: availability.unavailableReason(source.platform)),
                systemImage: "pause.circle",
                tone: .caution
            )
        } else {
            refreshHealth
        }
    }

    @ViewBuilder
    private var refreshHealth: some View {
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

