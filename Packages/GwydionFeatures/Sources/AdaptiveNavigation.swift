import GwydionDesignSystem
import SwiftUI

/// A list row that opens `value`: a pushed destination on compact widths, or the list selection
/// (which drives the detail column) in a regular-width split view, where value links have no
/// navigation destination. Selected rows switch to on-accent colours so they stay readable.
struct SelectableLink<Value: Hashable, Label: View>: View {
    let value: Value
    let isSplit: Bool
    var isSelected = false
    /// The label draws its own card (`ItemRow(style: .card)`): no row background, no disclosure chevron,
    /// and selection is shown by the card's accent edge instead of an accent fill.
    var isCard = false
    @ViewBuilder var label: Label

    var body: some View {
        if isCard {
            Group {
                if isSplit {
                    label.tag(value).environment(\.gwydionCardSelected, isSelected)
                } else {
                    // A real link (VoiceOver keeps its link trait) without the row chevron beside the card.
                    NavigationLink(value: value) { label }
                        .navigationLinkIndicatorVisibility(.hidden)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
        } else {
            Group {
                if isSplit {
                    label.tag(value).environment(\.gwydionOnAccent, isSelected)
                } else {
                    NavigationLink(value: value) { label }
                }
            }
            .listRowBackground(GlassRowBackground(isSelected: isSplit && isSelected))
        }
    }
}

extension EnvironmentValues {
    /// True when an item card is the split view's selection (drawn as an accent edge, colours unchanged).
    @Entry var gwydionCardSelected: Bool = false
}

/// Empty detail column for split views.
struct SplitDetailPlaceholder: View {
    let title: Text
    let message: Text
    let systemImage: String

    var body: some View {
        StateMessage(title, message: message, systemImage: systemImage)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .gwydionBackdrop()
    }
}
