import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// What the app chrome (tab badge, bottom accessory, sidebar strip) shows for the edition. Derived from the
/// frozen snapshot only: the chrome never counts items outside the edition, and shows nothing once it is done.
enum EditionChromeState: Equatable {
    /// An active edition with unhandled items; `nextItemID` is the first unread entry in edition order.
    case progress(handled: Int, total: Int, nextItemID: String)
}

extension AppModel {
    /// Unhandled entries left in the active edition (the Today badge). 0 when there is no edition, it is
    /// complete, or it is empty, so the badge disappears instead of nagging.
    var editionRemaining: Int {
        guard let edition, edition.edition.status == .active else { return 0 }
        return edition.visibleEntries.count - edition.handledVisibleCount
    }

    /// `nil` when there is nothing to offer: still loading, no sources yet (onboarding has its own actions),
    /// no active edition, or the edition is complete or empty. Starting an edition is always the user's own move
    /// on Today, never a prompt in the chrome (GWYDION.md §4: no automatic next feed).
    var editionChromeState: EditionChromeState? {
        guard phase == .ready, !sources.isEmpty, let edition,
              edition.edition.status == .active,
              let next = edition.visibleEntries.first(where: { $0.completionState == .unread }) else { return nil }
        return .progress(handled: edition.handledVisibleCount, total: edition.visibleEntries.count, nextItemID: next.itemID)
    }
}

/// What the chrome needs to know from inside the tabs. Readers on screen: on iPhone the reader hides the tab
/// bar for its own bottom bar, so the edition strip (the tab bar's accessory) hides with it; a count, because a
/// new reader can appear before the old one disappears. Sidebar: whether the tabs show as the iPad sidebar,
/// where counts sit beside the rows instead of as badges on a tab bar.
@MainActor
@Observable
final class AppChrome {
    private(set) var openReaders = 0
    var showsSidebar = false
    /// Sheets, file importers/exporters and alerts on screen. While any is up the window's commands (⌘, and
    /// ⌘1–⌘4) are withdrawn, so a shortcut cannot switch tabs or stack Settings behind what the user is doing.
    private(set) var presentedModals = 0
    func readerOpened() { openReaders += 1 }
    func readerClosed() { openReaders = max(0, openReaders - 1) }
    func modalPresented() { presentedModals += 1 }
    func modalDismissed() { presentedModals = max(0, presentedModals - 1) }
    var isPresentingModal: Bool { presentedModals > 0 }
}

extension EnvironmentValues {
    @Entry var appChrome: AppChrome?
}

/// Counts one modal presentation in `AppChrome` while `isPresented` is true. Attach it next to the `.sheet`,
/// `.fileImporter`, `.fileExporter` or `.alert` it describes, with the same condition.
private struct ModalPresenceTracker: ViewModifier {
    let isPresented: Bool
    let explicitChrome: AppChrome?
    @Environment(\.appChrome) private var environmentChrome
    /// Whether this presentation is currently counted, so appear/disappear and changes never count it twice.
    @State private var counted = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, presented in sync(presented) }
            .onAppear { sync(isPresented) }
            .onDisappear { sync(false) }
    }

    private func sync(_ presented: Bool) {
        guard let chrome = explicitChrome ?? environmentChrome, presented != counted else { return }
        counted = presented
        if presented { chrome.modalPresented() } else { chrome.modalDismissed() }
    }
}

extension View {
    /// Tells the window's chrome that a modal is on screen while `isPresented` is true (see `AppChrome`).
    func tracksModal(_ isPresented: Bool, in chrome: AppChrome? = nil) -> some View {
        modifier(ModalPresenceTracker(isPresented: isPresented, explicitChrome: chrome))
    }
}

/// Reports the tab view's current placement (sidebar or bar) from inside a tab to `AppChrome`.
struct TabPlacementProbe: ViewModifier {
    let chrome: AppChrome
    @Environment(\.tabBarPlacement) private var placement

    func body(content: Content) -> some View {
        content.onChange(of: placement, initial: true) { _, placement in
            chrome.showsSidebar = placement == .sidebar
        }
    }
}

/// The edition strip: "Today's edition · 3 of 12" with a thin progress line and Continue, or Begin today's
/// One button with one VoiceOver label; finite and calm (no streaks, no prompts to keep going).
struct EditionAccessory: View {
    let state: EditionChromeState
    /// False in the iPad sidebar, where the strip may grow with Dynamic Type.
    var inBar = true
    let action: () -> Void
    #if os(iOS)
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    private var compact: Bool { placement == .inline }
    #else
    private let compact = false
    #endif

    var body: some View {
        Button(action: action) {
            switch state {
            case let .progress(handled, total, _):
                EditionStripLabel(
                    title: Text("Today's edition", bundle: .module),
                    detail: Text("\(handled) of \(total)", bundle: .module),
                    progress: (handled, total),
                    actionTitle: Text("Continue", bundle: .module),
                    systemImage: "book.pages",
                    compact: compact,
                    capsTextSize: inBar
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
        .accessibilityIdentifier("edition-accessory")
    }

    private var accessibilityLabel: Text {
        switch state {
        case let .progress(handled, total, _):
            Text("Continue today's edition, \(handled) of \(total) handled", bundle: .module)
        }
    }

    private var accessibilityHint: Text {
        switch state {
        case .progress: Text("Opens the next unread item.", bundle: .module)
        }
    }
}
