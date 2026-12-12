import GwydionDesignSystem
import GwydionWebSpaces
import SwiftUI

public enum AppTab: Hashable {
    case today, sources, saved, search
    /// Experimental web spaces (ADR-0005); only while Settings → Experimental → Web spaces is on.
    case spaces
}

/// Today / Sources / Saved / Search. Tab bar on iPhone; adapts to a sidebar on iPad and Mac.
public struct RootView: View {
    @Bindable var model: AppModel
    @State private var tab: AppTab = .today
    /// An item for Today to open (set by the edition strip's Continue; Today clears it once shown).
    @State private var todayOpenRequest: String?
    @State private var chrome = AppChrome()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass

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
                TodayView(model: model, selectTab: { tab = $0 }, openRequest: $todayOpenRequest)
                    .modifier(TabPlacementProbe(chrome: chrome))
            }
            // In the iPad sidebar, the unhandled count sits beside Today. No badge on the iPhone tab bar: a red count
            // reads as a notification, and the edition strip right above it already shows progress (GWYDION.md §4).
            .badge(chrome.showsSidebar ? model.editionRemaining : 0)
            Tab(LocalizedStringResource("Sources", bundle: .module), systemImage: "dot.radiowaves.up.forward", value: AppTab.sources) {
                SourcesView(model: model)
                    .modifier(TabPlacementProbe(chrome: chrome))
            }
            Tab(LocalizedStringResource("Saved", bundle: .module), systemImage: "bookmark", value: AppTab.saved) {
                SavedView(model: model)
                    .modifier(TabPlacementProbe(chrome: chrome))
            }
            // A count beside Saved in the iPad sidebar; not a badge on a tab bar, where it would read as
            // something waiting to be handled.
            .badge(chrome.showsSidebar ? model.bookmarks.count : 0)
            if model.preferences.webSpacesEnabled {
                Tab(LocalizedStringResource("Spaces", bundle: .module), systemImage: "globe", value: AppTab.spaces) {
                    WebSpacesView(library: model.webSpaces)
                        .modifier(TabPlacementProbe(chrome: chrome))
                }
            }
            Tab(LocalizedStringResource("Search", bundle: .module), systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                SearchView(model: model)
                    .modifier(TabPlacementProbe(chrome: chrome))
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onChange(of: model.preferences.webSpacesEnabled) { _, enabled in
            if !enabled, tab == .spaces { tab = .sources }
        }
        .environment(\.appChrome, chrome)
        .tabViewSidebarHeader {
            GwydionBrandHeader()
        }
        .tabViewSidebarBottomBar {
            if let state = model.editionChromeState {
                EditionAccessory(state: state, inBar: false) { continueEdition(state) }
                    .padding(.vertical, GwydionSpacing.xxs)
                    .glassCard(padding: 0)
                    .padding(.horizontal, GwydionSpacing.s)
                    .padding(.bottom, GwydionSpacing.xs)
            }
        }
        #if os(iOS)
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(EditionBottomAccessory(
            state: sizeClass == .compact && chrome.openReaders == 0 ? model.editionChromeState : nil,
            action: continueEdition
        ))
        #endif
    }

    /// Continue opens the next unread entry in Today.
    private func continueEdition(_ state: EditionChromeState) {
        tab = .today
        if case let .progress(_, _, nextItemID) = state { todayOpenRequest = nextItemID }
    }
}

#if os(iOS)
/// The edition strip in the tab bar's bottom accessory (iPhone). Shown only when there is something to do;
/// `isEnabled` needs iOS 26.1, so iOS 26.0 keeps the progress in Today's header only.
private struct EditionBottomAccessory: ViewModifier {
    let state: EditionChromeState?
    let action: (EditionChromeState) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: state != nil) {
                if let state {
                    EditionAccessory(state: state) { action(state) }
                }
            }
        } else {
            content
        }
    }
}
#endif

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
