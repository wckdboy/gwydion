import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI
import UniformTypeIdentifiers

struct SourcesView: View {
    @Bindable var model: AppModel
    @State private var showingAdd = false
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var export: ExportDocument?
    @State private var importMessage: String?

    var body: some View {
        NavigationStack {
            list
                .background(GwydionColor.canvas)
                .navigationTitle("Sources")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Add feed URL", systemImage: "link.badge.plus") { showingAdd = true }
                            Button("Import OPML", systemImage: "square.and.arrow.down") { showingImporter = true }
                            Button("Export OPML", systemImage: "square.and.arrow.up") {
                                export = ExportDocument(data: Data(model.exportOPML().utf8), contentType: .opml)
                            }
                            .disabled(model.sources.allSatisfy { $0.provider == .demo })
                            Divider()
                            Button("Load demo feeds", systemImage: "sparkles.rectangle.stack") {
                                Task { await model.loadDemo() }
                            }
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                    }
                    ToolbarItem(placement: .secondaryAction) {
                        Button("Settings", systemImage: "gearshape") { showingSettings = true }
                    }
                }
                .refreshable { await model.refresh() }
                .sheet(isPresented: $showingAdd) { AddSourceView(model: model) }
                .sheet(isPresented: $showingSettings) { SettingsView(preferences: model.preferences) }
                .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.opml, .xml]) { result in
                    Task { await handleImport(result) }
                }
                .fileExporter(
                    isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                    document: export,
                    contentType: export?.contentType ?? .xml,
                    defaultFilename: "Gwydion Subscriptions.opml"
                ) { _ in export = nil }
                .alert("OPML import", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(importMessage ?? "")
                }
        }
    }

    @ViewBuilder
    private var list: some View {
        if model.sources.isEmpty {
            StateMessage(
                "No sources yet",
                message: "Paste a website or feed address, import an OPML file from another reader, or explore the demo feeds.",
                systemImage: "dot.radiowaves.up.forward"
            ) {
                Button("Add feed URL") { showingAdd = true }.buttonStyle(.borderedProminent)
                Button("Import OPML") { showingImporter = true }.buttonStyle(.bordered)
                Button("Load demo feeds") { Task { await model.loadDemo() } }.buttonStyle(.bordered)
            }
        } else {
            List {
                let groups = Dictionary(grouping: model.sources, by: \.groupName)
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    Section(group) {
                        ForEach(groups[group] ?? []) { source in
                            SourceRow(source: source)
                                .swipeActions {
                                    Button("Remove", systemImage: "trash", role: .destructive) {
                                        Task { await model.remove(source) }
                                    }
                                    Button(source.isPaused ? "Resume" : "Pause", systemImage: source.isPaused ? "play" : "pause") {
                                        Task { await model.setPaused(source, paused: !source.isPaused) }
                                    }
                                }
                                .contextMenu {
                                    Button(source.isPaused ? "Resume" : "Pause", systemImage: source.isPaused ? "play" : "pause") {
                                        Task { await model.setPaused(source, paused: !source.isPaused) }
                                    }
                                    Button("Remove", systemImage: "trash", role: .destructive) {
                                        Task { await model.remove(source) }
                                    }
                                }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .readableColumn()
        }
    }

    private func handleImport(_ result: Result<URL, Error>) async {
        switch result {
        case let .success(url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                importMessage = String(localized: "The file could not be read.")
                return
            }
            if let summary = await model.importOPML(data) {
                importMessage = String(
                    localized: "Imported \(summary.entries.count) feeds. \(summary.duplicateCount) duplicates and \(summary.rejectedCount) unsafe or invalid entries were skipped."
                )
            }
        case let .failure(error):
            importMessage = error.localizedDescription
        }
    }
}

struct SourceRow: View {
    let source: Source

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
            HStack(spacing: GwydionSpacing.xs) {
                SourceGlyph(title: source.title)
                Text(source.title).font(.body.weight(.medium)).foregroundStyle(GwydionColor.ink)
            }
            health
            if let last = source.lastFetchedAt {
                Text("Last fetched \(last.formatted(.relative(presentation: .named)))")
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.muted)
            }
            if let message = source.lastErrorMessage, source.health != .healthy {
                Text(message).font(.footnote).foregroundStyle(GwydionColor.muted)
            }
            Text(source.feedURL.absoluteString)
                .font(.caption.monospaced())
                .foregroundStyle(GwydionColor.muted)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("Capabilities: \(source.capabilities.labels.joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(GwydionColor.muted)
        }
        .padding(.vertical, GwydionSpacing.xxs)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var health: some View {
        if source.isPaused {
            StatusLabel("Paused", systemImage: "pause.circle")
        } else {
            switch source.health {
            case .healthy: StatusLabel("Healthy", systemImage: "checkmark.circle", tone: .positive)
            case .stale: StatusLabel("Stale", systemImage: "clock", tone: .caution)
            case .rateLimited: StatusLabel("Rate limited, will retry later", systemImage: "hourglass", tone: .caution)
            case .unauthorized: StatusLabel("Access denied", systemImage: "lock", tone: .critical)
            case .failed: StatusLabel("Refresh failed", systemImage: "exclamationmark.triangle", tone: .critical)
            }
        }
    }
}

struct AddSourceView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var group = "General"
    @State private var isWorking = false
    @State private var candidates: [DiscoveredFeed] = []
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Website or feed address", text: $address)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit(find)
                    TextField("Group", text: $group)
                } footer: {
                    Text("Gwydion looks for standard RSS, Atom or JSON Feed links on the page. Only secure (https) public addresses are allowed.")
                }
                if isWorking {
                    Section { ProgressView("Looking for feeds…") }
                }
                if let errorMessage {
                    Section {
                        StatusLabel(errorMessage, systemImage: "exclamationmark.triangle", tone: .critical)
                    }
                }
                if !candidates.isEmpty {
                    Section("Feeds found") {
                        ForEach(candidates, id: \.url) { feed in
                            Button {
                                Task {
                                    isWorking = true
                                    await model.subscribe(to: feed, group: group.isEmpty ? "General" : group)
                                    isWorking = false
                                    dismiss()
                                }
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(feed.title ?? feed.url.host ?? "Feed")
                                    Text("\(feed.provider.displayName) · \(feed.url.absoluteString)")
                                        .font(.caption)
                                        .foregroundStyle(GwydionColor.muted)
                                }
                                .frame(minHeight: GwydionSpacing.touchTarget)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add source")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Find", action: find).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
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
