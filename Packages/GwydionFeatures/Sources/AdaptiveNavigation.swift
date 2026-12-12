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

/// Regular-width list and detail side by side: two navigation stacks in a row, not a `NavigationSplitView`.
///
/// A `NavigationSplitView` nested in the sidebar-adaptable `TabView` loses the floating tab bar's top inset once
/// the tab sidebar has been shown and hidden in iPad portrait: its columns' navigation bars slide up under the
/// tab bar (#38). Plain navigation stacks, like Sources, keep the inset. The tab view's own sidebar is the only
/// sidebar, so there is no second sidebar toggle beside the list either.
struct ListDetailLayout<Primary: View, Detail: View>: View {
    var minListWidth: CGFloat = 320
    var maxListWidth: CGFloat = 460
    @ViewBuilder var primary: Primary
    @ViewBuilder var detail: Detail
    @State private var width: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            NavigationStack { primary }
                .frame(width: listWidth)
            Rectangle()
                .fill(GwydionColor.line)
                .frame(width: 1)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            NavigationStack { detail }
                .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// About 40% of the window, within the list's limits, so the reader keeps a comfortable measure.
    private var listWidth: CGFloat {
        min(maxListWidth, max(minListWidth, (width * 0.4).rounded()))
    }
}
