import SwiftUI

/// What the menu-bar commands can do in the focused window: open Settings and switch tabs. Published by
/// `RootView` with `focusedSceneValue`, so a command acts on the window in front, never on every window.
struct GwydionSceneActions {
    var openSettings: () -> Void
    var selectTab: (AppTab) -> Void
}

extension FocusedValues {
    @Entry var gwydionScene: GwydionSceneActions?
}

/// Opens Settings from anywhere in a window (Sources' toolbar button, ⌘,).
struct OpenSettingsAction {
    let action: () -> Void
    func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var openGwydionSettings: OpenSettingsAction?
}

/// App-level keyboard commands (iPad hardware keyboard and the iPadOS menu bar; Mac later; iPhone keeps ⌘, on
/// Sources' Settings button, see `phoneKeyboardShortcut`):
/// - ⌘, Settings, from any tab (replaces the system's app-settings item).
/// - ⌘1–⌘4 Today, Sources, Saved, Search, in the View menu.
/// Both are withdrawn while a sheet, importer, alert or Settings is up (`RootView` publishes no actions then).
///
/// Screen shortcuts stay where their screens are: ⌘R refresh (Today), ⌘S save, ⌘↩ mark read, ⌘→ skip and
/// ← → paging (reader). None of them uses ⌘, or ⌘ with a digit.
public struct GwydionCommands: Commands {
    @FocusedValue(\.gwydionScene) private var scene

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            // "Settings…" as one translatable string (a key spelled "Settings…" would collide with "Settings" in
            // the catalog's generated symbols, so the key is descriptive and the English value carries the text).
            Button(LocalizedStringResource("Settings menu command", bundle: .module)) { scene?.openSettings() }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(scene == nil)
        }
        CommandGroup(before: .sidebar) {
            tabButton(LocalizedStringResource("Today", bundle: .module), tab: .today, key: "1")
            tabButton(LocalizedStringResource("Sources", bundle: .module), tab: .sources, key: "2")
            tabButton(LocalizedStringResource("Saved", bundle: .module), tab: .saved, key: "3")
            tabButton(LocalizedStringResource("Search", bundle: .module), tab: .search, key: "4")
            Divider()
        }
    }

    private func tabButton(_ title: LocalizedStringResource, tab: AppTab, key: KeyEquivalent) -> some View {
        Button(title) { scene?.selectTab(tab) }
            .keyboardShortcut(key, modifiers: .command)
            .disabled(scene == nil)
    }
}

extension View {
    /// A keyboard shortcut for iPhone only. iPhone has no menu bar, so `GwydionCommands` never reaches it; on iPad
    /// and Mac the app command owns the shortcut, and a second registration here would make it ambiguous.
    @ViewBuilder
    func phoneKeyboardShortcut(_ key: KeyEquivalent, modifiers: EventModifiers = .command) -> some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            keyboardShortcut(key, modifiers: modifiers)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
