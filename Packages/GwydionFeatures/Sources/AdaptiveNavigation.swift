import GwydionDesignSystem
import SwiftUI

/// A list row that opens `value`: a pushed destination on compact widths, or the list selection
/// (which drives the detail column) in a regular-width split view, where value links have no
/// navigation destination. Selected rows switch to on-accent colours so they stay readable.
struct SelectableLink<Value: Hashable, Label: View>: View {
    let value: Value
    let isSplit: Bool
    var isSelected = false
    @ViewBuilder var label: Label

    var body: some View {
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
