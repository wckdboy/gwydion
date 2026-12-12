import GwydionDesignSystem
import SwiftUI

public enum AppTab: Hashable {
    case today, sources, saved, search
}

/// Today / Sources / Saved / Search. Tab bar on iPhone; adapts to a sidebar on iPad and Mac.
public struct RootView: View {
    @Bindable var model: AppModel
    @State private var tab: AppTab = .today
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            switch model.phase {
            case .loading:
                ProgressView(LocalizedStringResource("Opening your library…", bundle: .module))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .gwydionBackdrop()
            case let .failed(message):
                StateMessage(
                    Text("Library unavailable", bundle: .module),
                    message: Text("Gwydion could not open its local database. Nothing was deleted. \(message)", bundle: .module),
                    systemImage: "externaldrive.badge.exclamationmark"
                )
            case .ready:
                tabs
            }
        }
        .tint(GwydionColor.accent)
        .preferredColorScheme(model.preferences.appearance.colorScheme)
        .environment(\.gwydionImages, model.images)
        .environment(\.gwydionImagePolicy, model.imagePolicy)
        .task { await model.bootstrap() }
        .overlay(alignment: .top) {
            if let notice = model.transientNotice {
                NoticeBanner(text: notice)
                    .padding(.top, GwydionSpacing.xs)
                    .padding(.horizontal, GwydionSpacing.m)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .onTapGesture { model.transientNotice = nil }
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: model.transientNotice)
        .task(id: model.transientNotice) {
            guard let notice = model.transientNotice else { return }
            AccessibilityNotification.Announcement(notice).post()
            try? await Task.sleep(for: .seconds(4))
            if model.transientNotice == notice { model.transientNotice = nil }
        }
        .alert(
            Text("Something went wrong", bundle: .module),
            isPresented: Binding(
                get: { model.transientError != nil },
                set: { if !$0 { model.transientError = nil } }
            ),
            presenting: model.transientError
        ) { _ in
            Button(LocalizedStringResource("OK", bundle: .module), role: .cancel) {}
        } message: { message in
            Text(verbatim: message)
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab(LocalizedStringResource("Today", bundle: .module), systemImage: "newspaper", value: AppTab.today) {
                TodayView(model: model, selectTab: { tab = $0 })
            }
            Tab(LocalizedStringResource("Sources", bundle: .module), systemImage: "dot.radiowaves.up.forward", value: AppTab.sources) {
                SourcesView(model: model)
            }
            Tab(LocalizedStringResource("Saved", bundle: .module), systemImage: "bookmark", value: AppTab.saved) {
                SavedView(model: model)
            }
            Tab(LocalizedStringResource("Search", bundle: .module), systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                SearchView(model: model)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}

/// A brief confirmation floating over the screen (Liquid Glass control layer); tap to dismiss.
private struct NoticeBanner: View {
    let text: String

    var body: some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: "checkmark.circle") }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(GwydionColor.ink)
            .padding(.horizontal, GwydionSpacing.m)
            .padding(.vertical, GwydionSpacing.s)
            .frame(maxWidth: GwydionSpacing.readableWidth)
            .glassEffect(.regular, in: .capsule)
            .accessibilityIdentifier("transient-notice")
    }
}
