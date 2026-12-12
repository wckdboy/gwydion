import GwydionCore
import GwydionDesignSystem
import SwiftUI

struct SavedView: View {
    @Bindable var model: AppModel
    /// A saved item to open, from a Spotlight result or the "Open Saved" shortcut (issue #54); cleared once shown.
    var openRequest: Binding<String?> = .constant(nil)
    @State private var export: ExportDocument?
    @State private var exportName = ""
    @State private var selection: String?
    /// Compact width: the pushed saved item (regular width uses `selection` instead).
    @State private var path: [String] = []
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.selectAppTab) private var selectAppTab

    /// Default export file name (without extension); localized, as the user sees it in Files.
    private var exportBaseName: String { String(localized: "Gwydion Saved", bundle: .module) }

    var body: some View {
        layout.syncsOpenItem(sizeClass: sizeClass, selection: $selection, path: $path)
            .onChange(of: openRequest.wrappedValue, initial: true) { _, id in
                guard let id else { return }
                if sizeClass == .regular { selection = id } else { path = [id] }
                openRequest.wrappedValue = nil
            }
    }

    @ViewBuilder
    private var layout: some View {
        if sizeClass == .regular {
            ListDetailLayout {
                savedColumn
            } detail: {
                if let selection, let bookmark = model.bookmarks.first(where: { $0.id == selection }) {
                    BookmarkDetailView(model: model, bookmark: bookmark).id(bookmark.id)
                } else {
                    SplitDetailPlaceholder(
                        title: Text("Select a saved item", bundle: .module),
                        message: Text("Your notes and tags appear here. Everything stays on this device.", bundle: .module),
                        systemImage: "bookmark"
                    )
                }
            }
        } else {
            NavigationStack(path: $path) {
                savedColumn
                    .navigationDestination(for: String.self) { id in
                        if let bookmark = model.bookmarks.first(where: { $0.id == id }) {
                            BookmarkDetailView(model: model, bookmark: bookmark)
                        }
                    }
            }
        }
    }

    private var savedColumn: some View {
        content
            .gwydionBackdrop()
            .navigationTitle(Text("Saved", bundle: .module))
            .navigationSubtitle(Text(verbatim: model.bookmarks.isEmpty ? "" : String(localized: "\(model.bookmarks.count) saved items", bundle: .module)))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(LocalizedStringResource("Export as JSON", bundle: .module), systemImage: "curlybraces") {
                            if let data = try? model.exportBookmarksJSON() {
                                exportName = exportBaseName + ".json"
                                export = ExportDocument(data: data, contentType: .json)
                            }
                        }
                        Button(LocalizedStringResource("Export as Markdown", bundle: .module), systemImage: "doc.plaintext") {
                            exportName = exportBaseName + ".md"
                            export = ExportDocument(data: Data(model.exportBookmarksMarkdown().utf8), contentType: .markdownText)
                        }
                    } label: {
                        Label(LocalizedStringResource("Export", bundle: .module), systemImage: "square.and.arrow.up")
                    }
                    .disabled(model.bookmarks.isEmpty)
                }
            }
            .fileExporter(
                isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                document: export,
                contentType: export?.contentType ?? .json,
                defaultFilename: exportName
            ) { _ in export = nil }
            .tracksModal(export != nil)
    }

    @ViewBuilder
    private var content: some View {
        if model.bookmarks.isEmpty {
            StateMessage(
                Text("Nothing saved yet", bundle: .module),
                message: Text("Save items from Today or the reader. Saved items keep their original link and your notes, and stay on this device.", bundle: .module),
                systemImage: "bookmark"
            ) {
                if !model.sources.isEmpty, let selectAppTab {
                    Button(LocalizedStringResource("Go to Today", bundle: .module)) { selectAppTab(.today) }
                        .gwydionSecondaryButton()
                }
            }
        } else {
            List(selection: sizeClass == .regular ? $selection : nil) {
                ForEach(model.bookmarks) { bookmark in
                    SelectableLink(value: bookmark.id, isSplit: sizeClass == .regular, isSelected: selection == bookmark.id) {
                        SavedRow(bookmark: bookmark)
                    }
                    .swipeActions {
                        Button(LocalizedStringResource("Remove", bundle: .module), systemImage: "trash", role: .destructive) {
                            Task { await model.removeBookmark(bookmark) }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .glassScrollEdges()
            .cardRowSpacing()
            .readableColumn()
        }
    }
}

struct BookmarkDetailView: View {
    let model: AppModel
    @State private var draft: Bookmark
    @State private var tagText: String
    @Environment(\.openURL) private var openURL

    init(model: AppModel, bookmark: Bookmark) {
        self.model = model
        _draft = State(initialValue: bookmark)
        _tagText = State(initialValue: bookmark.tags.joined(separator: ", "))
    }

    var body: some View {
        Form {
            Group {
                Section {
                    Text(draft.title).font(.headline)
                    Text(draft.sourceTitle).foregroundStyle(GwydionColor.muted)
                    if !draft.excerpt.isEmpty { Text(draft.excerpt).font(.subheadline) }
                    Button(LocalizedStringResource("Open original", bundle: .module), systemImage: "safari") { openURL(draft.url) }
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                Section(LocalizedStringResource("Notes", bundle: .module)) {
                    TextEditor(text: $draft.notes).frame(minHeight: 120)
                }
                Section {
                    TextField(LocalizedStringResource("Tags, separated by commas", bundle: .module), text: $tagText)
                } header: {
                    Text("Tags", bundle: .module)
                }
                if let itemID = draft.itemID, model.itemsByID[itemID] != nil {
                    Section {
                        NavigationLink(LocalizedStringResource("Read cached text", bundle: .module)) { ReaderView(model: model, itemID: itemID) }
                    }
                }
            }
            .glassRows()
        }
        .scrollContentBackground(.hidden)
        .readableColumn()
        .gwydionBackdrop()
        .navigationTitle(Text("Saved item", bundle: .module))
        .onDisappear {
            draft.tags = tagText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let updated = draft
            Task { await model.updateBookmark(updated) }
        }
    }
}

/// One saved item; colours follow the on-accent flag when selected in a split view.
struct SavedRow: View {
    let bookmark: Bookmark
    @Environment(\.gwydionOnAccent) private var onAccent

    private var ink: Color { onAccent ? GwydionColor.canvas : GwydionColor.ink }
    private var muted: Color { onAccent ? GwydionColor.canvas.opacity(0.85) : GwydionColor.muted }

    var body: some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
            Text(verbatim: bookmark.title).font(.headline).foregroundStyle(ink)
            Text(verbatim: "\(bookmark.sourceTitle) · \(bookmark.savedAt.formatted(date: .abbreviated, time: .omitted))")
                .font(.footnote)
                .foregroundStyle(muted)
            if !bookmark.notes.isEmpty {
                Text(verbatim: bookmark.notes).font(.subheadline).lineLimit(2).foregroundStyle(muted)
            }
            if bookmark.itemID == nil {
                StatusLabel(Text("Original item no longer cached; link kept", bundle: .module), systemImage: "link")
            }
        }
    }
}
