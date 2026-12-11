import GwydionCore
import GwydionDesignSystem
import SwiftUI

struct SavedView: View {
    @Bindable var model: AppModel
    @State private var export: ExportDocument?
    @State private var exportName = "Gwydion Saved"

    var body: some View {
        NavigationStack {
            content
                .background(GwydionColor.canvas)
                .navigationTitle("Saved")
                .navigationDestination(for: Bookmark.self) { bookmark in
                    BookmarkDetailView(model: model, bookmark: bookmark)
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Export as JSON", systemImage: "curlybraces") {
                                if let data = try? model.exportBookmarksJSON() {
                                    exportName = "Gwydion Saved.json"
                                    export = ExportDocument(data: data, contentType: .json)
                                }
                            }
                            Button("Export as Markdown", systemImage: "doc.plaintext") {
                                exportName = "Gwydion Saved.md"
                                export = ExportDocument(data: Data(model.exportBookmarksMarkdown().utf8), contentType: .markdownText)
                            }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.up")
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
                "Nothing saved yet",
                message: "Save items from Today or the reader. Saved items keep their original link and your notes, and stay on this device.",
                systemImage: "bookmark"
            )
        } else {
            List {
                ForEach(model.bookmarks) { bookmark in
                    NavigationLink(value: bookmark) {
                        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                            Text(bookmark.title).font(.headline).foregroundStyle(GwydionColor.ink)
                            Text("\(bookmark.sourceTitle) · \(bookmark.savedAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.footnote)
                                .foregroundStyle(GwydionColor.muted)
                            if !bookmark.notes.isEmpty {
                                Text(bookmark.notes).font(.subheadline).lineLimit(2).foregroundStyle(GwydionColor.muted)
                            }
                            if bookmark.itemID == nil {
                                StatusLabel("Original item no longer cached; link kept", systemImage: "link")
                            }
                        }
                    }
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) {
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
                Button("Open original", systemImage: "safari") { openURL(draft.url) }
                    .frame(minHeight: GwydionSpacing.touchTarget)
            }
            Section("Notes") {
                TextEditor(text: $draft.notes).frame(minHeight: 120)
            }
            Section {
                TextField("Tags, separated by commas", text: $tagText)
            } header: {
                Text("Tags")
            }
            if let itemID = draft.itemID, model.itemsByID[itemID] != nil {
                Section {
                    NavigationLink("Read cached text") { ReaderView(model: model, itemID: itemID) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .readableColumn()
        .background(GwydionColor.canvas)
        .navigationTitle("Saved item")
        .onDisappear {
            draft.tags = tagText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let updated = draft
            Task { await model.updateBookmark(updated) }
        }
    }
}
