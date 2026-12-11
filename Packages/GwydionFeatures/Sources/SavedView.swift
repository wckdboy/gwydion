import GwydionCore
import GwydionDesignSystem
import SwiftUI

struct SavedView: View {
    @Bindable var model: AppModel
    @State private var export: ExportDocument?
    @State private var exportName = ""

    /// Default export file name (without extension); localized, as the user sees it in Files.
    private var exportBaseName: String { String(localized: "Gwydion Saved", bundle: .module) }

    var body: some View {
        NavigationStack {
            content
                .background(GwydionColor.canvas)
                .navigationTitle(Text("Saved", bundle: .module))
                .navigationDestination(for: Bookmark.self) { bookmark in
                    BookmarkDetailView(model: model, bookmark: bookmark)
                }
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
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.bookmarks.isEmpty {
            StateMessage(
                Text("Nothing saved yet", bundle: .module),
                message: Text("Save items from Today or the reader. Saved items keep their original link and your notes, and stay on this device.", bundle: .module),
                systemImage: "bookmark"
            )
        } else {
            List {
                ForEach(model.bookmarks) { bookmark in
                    NavigationLink(value: bookmark) {
                        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                            Text(bookmark.title).font(.headline).foregroundStyle(GwydionColor.ink)
                            Text(verbatim: "\(bookmark.sourceTitle) · \(bookmark.savedAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.footnote)
                                .foregroundStyle(GwydionColor.muted)
                            if !bookmark.notes.isEmpty {
                                Text(bookmark.notes).font(.subheadline).lineLimit(2).foregroundStyle(GwydionColor.muted)
                            }
                            if bookmark.itemID == nil {
                                StatusLabel(Text("Original item no longer cached; link kept", bundle: .module), systemImage: "link")
                            }
                        }
                    }
                    .swipeActions {
                        Button(LocalizedStringResource("Remove", bundle: .module), systemImage: "trash", role: .destructive) {
                            Task { await model.removeBookmark(bookmark) }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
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
        .scrollContentBackground(.hidden)
        .readableColumn()
        .background(GwydionColor.canvas)
        .navigationTitle(Text("Saved item", bundle: .module))
        .onDisappear {
            draft.tags = tagText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let updated = draft
            Task { await model.updateBookmark(updated) }
        }
    }
}
