import GwydionDesignSystem
import GwydionWebSpaces
import SwiftUI

public enum AppTab: Hashable {
    case today, sources, saved, search
    /// Experimental web spaces (ADR-0006); only while Settings → Experimental → Web spaces is on.
    case spaces
}

/// Today / Sources / Saved / Search. Tab bar on iPhone; adapts to a sidebar on iPad and Mac.
public struct RootView: View {
    @Bindable var model: AppModel
    /// Routes from App Shortcuts and Spotlight (issue #54).
    let router: AppRouter
    @State private var tab: AppTab = .today
    /// An item for Today to open (set by the edition strip's Continue; Today clears it once shown).
    @State private var todayOpenRequest: String?
    /// Requests for the other tabs from a route; each tab clears its own once shown.
    @State private var savedOpenRequest: String?
    @State private var searchRequest: String?
    @State private var addSourceRequest: String?
    @State private var chrome = AppChrome()
    @State private var showingSettings = false
    /// Where a route asked to go while Settings was open: shown once Settings has finished closing, since a sheet
    /// presented during the dismissal would be dropped.
    @State private var destinationAfterSettings: AppDestination?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass

    public init(model: AppModel, router: AppRouter = AppRouter()) {
        self.model = model
        self.router = router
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
        .environment(\.gwydionMediaPlayback, MediaPlaybackContext(
            loadImages: model.preferences.loadImages,
            setting: model.preferences.videoPlayback,
            path: model.mediaNetwork.conditions,
            availability: model.providerAvailability
        ))
        .environment(\.gwydionMediaPreflight, model.mediaPreflight)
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
        .tracksModal(model.transientError != nil, in: chrome)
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
                SourcesView(model: model, addRequest: $addSourceRequest)
                    .modifier(TabPlacementProbe(chrome: chrome))
            }
            Tab(LocalizedStringResource("Saved", bundle: .module), systemImage: "bookmark", value: AppTab.saved) {
                SavedView(model: model, openRequest: $savedOpenRequest)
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
                SearchView(model: model, queryRequest: $searchRequest)
                    .modifier(TabPlacementProbe(chrome: chrome))
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onChange(of: model.preferences.webSpacesEnabled) { _, enabled in
            if !enabled, tab == .spaces { tab = .sources }
        }
        // A shortcut or Spotlight result, including one that arrived while the library was still opening.
        .onChange(of: router.pending, initial: true) { _, pending in
            guard pending != nil, let route = router.take() else { return }
            Task { show(AppRouteResolver.destination(for: route, in: await model.routeContext())) }
        }
        .environment(\.appChrome, chrome)
        // Settings is one sheet for the whole window: Sources' toolbar button and ⌘, (GwydionCommands) both open it.
        .environment(\.openGwydionSettings, OpenSettingsAction { openSettings() })
        .environment(\.selectAppTab, SelectTabAction { tab = $0 })
        // No commands while a sheet, importer, alert or Settings itself is up: ⌘, and ⌘1–⌘4 are withdrawn
        // (greyed out in the menu) instead of acting behind the modal.
        .focusedSceneValue(\.gwydionScene, chrome.isPresentingModal ? nil : GwydionSceneActions(
            openSettings: { openSettings() },
            selectTab: { tab = $0 }
        ))
        .sheet(isPresented: $showingSettings, onDismiss: showDestinationAfterSettings) { SettingsView(model: model) }
        .tracksModal(showingSettings, in: chrome)
        // Quiet haptics that confirm an action landed (the system setting can turn them off): a tick when an
        // entry is read, skipped or undone, a soft tap when an item is saved or unsaved, and one success when
        // the edition is finished. Nothing fires for new arrivals or to invite more reading.
        .sensoryFeedback(trigger: editionFeedback) { old, new in
            guard old.editionID != nil, old.editionID == new.editionID else { return nil }
            if new.isComplete, !old.isComplete { return .success }
            return old.handled != new.handled ? .selection : nil
        }
        .sensoryFeedback(trigger: model.bookmarks.count) { old, new in
            old == new ? nil : .impact(flexibility: .soft, intensity: 0.6)
        }
        .tabViewSidebarHeader {
            GwydionBrandHeader()
        }
        .tabViewSidebarBottomBar {
            // Listen's controls while an article is read (issue #54); the reader shows its own strip.
            if model.listening.isActive, chrome.openReaders == 0 {
                ListenStrip(listening: model.listening)
                    .padding(.horizontal, GwydionSpacing.s)
                    .padding(.bottom, GwydionSpacing.xs)
            }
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
            listening: sizeClass == .compact && chrome.openReaders == 0 && model.listening.isActive ? model.listening : nil,
            action: continueEdition
        ))
        #endif
    }

    private var editionFeedback: EditionFeedback {
        EditionFeedback(
            editionID: model.edition?.edition.id,
            handled: model.edition?.handledVisibleCount ?? 0,
            isComplete: model.edition?.edition.status == .completed
        )
    }

    /// Opens Settings unless another modal is up: SwiftUI cannot present a second sheet over it, and a `true`
    /// that is never shown would get stuck and pop Settings up later.
    private func openSettings() {
        guard !chrome.isPresentingModal, !showingSettings else { return }
        showingSettings = true
    }

    /// Shows where a route resolved to. Settings closes first, since a sheet cannot be presented over it; the
    /// destination is shown when it has gone (`showDestinationAfterSettings`).
    private func show(_ destination: AppDestination) {
        if showingSettings {
            destinationAfterSettings = destination
            showingSettings = false
            return
        }
        switch destination {
        case let .today(startsEdition, openItemID):
            tab = .today
            if startsEdition {
                Task { await model.startNewEdition() }
            } else if let openItemID {
                todayOpenRequest = openItemID
            }
        case let .saved(bookmarkID):
            tab = .saved
            savedOpenRequest = bookmarkID
        case let .search(query):
            tab = .search
            searchRequest = query
        case let .addSource(address):
            tab = .sources
            addSourceRequest = address
        }
    }

    private func showDestinationAfterSettings() {
        guard let destination = destinationAfterSettings else { return }
        destinationAfterSettings = nil
        show(destination)
    }

    /// Continue opens the next unread entry in Today.
    private func continueEdition(_ state: EditionChromeState) {
        tab = .today
        if case let .progress(_, _, nextItemID) = state { todayOpenRequest = nextItemID }
    }
}

/// What the edition haptics follow: the same edition's handled count and completion.
private struct EditionFeedback: Equatable {
    var editionID: String?
    var handled: Int
    var isComplete: Bool
}

#if os(iOS)
/// The edition strip in the tab bar's bottom accessory (iPhone). Shown only when there is something to do;
/// `isEnabled` needs iOS 26.1, so iOS 26.0 keeps the progress in Today's header only. While Listen reads an
/// article (issue #54), the accessory holds its play/pause and stop instead.
private struct EditionBottomAccessory: ViewModifier {
    let state: EditionChromeState?
    var listening: ListenController?
    let action: (EditionChromeState) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: state != nil || listening != nil) {
                if let listening {
                    ListenAccessory(listening: listening)
                } else if let state {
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
