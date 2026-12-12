import GwydionConnectors
import GwydionCore
import GwydionDesignSystem
import SwiftUI

/// Switches the window's tab (set by `RootView`), for empty states that point somewhere else.
struct SelectTabAction {
    let action: (AppTab) -> Void
    func callAsFunction(_ tab: AppTab) { action(tab) }
}

extension EnvironmentValues {
    @Entry var selectAppTab: SelectTabAction?
}

/// Shown when the device is offline (network path unsatisfied), or the last refresh reached no source while the
/// network is up (`AppModel.refreshNotice`). Calm and specific: cached content stays readable, nothing was lost, and
/// Try again is the only action (no automatic retry loop). The offline notice clears itself when the path returns.
struct RefreshFailureNotice: View {
    let model: AppModel

    var body: some View {
        if let notice = model.refreshNotice {
            VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
                switch notice {
                case .offline:
                    StatusLabel(Text("You're offline", bundle: .module), systemImage: "wifi.slash", tone: .caution)
                    Text("Showing what is stored on this device. Nothing new was fetched.", bundle: .module)
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                case .couldNotRefresh:
                    StatusLabel(Text("Could not refresh", bundle: .module), systemImage: "exclamationmark.triangle", tone: .caution)
                    Text("No source could be refreshed. Showing what is stored on this device.", bundle: .module)
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                }
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label(LocalizedStringResource("Try again", bundle: .module), systemImage: "arrow.clockwise")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
                .gwydionSecondaryButton()
                .accessibilityIdentifier("refresh-try-again")
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// The top of Sources when some sources are unhealthy: how many, that their cached items stay, where the details
/// are, and Try again. Hidden while everything is healthy.
struct SourcesAttentionSummary: View {
    let model: AppModel

    var body: some View {
        let count = model.sourcesNeedingAttention.count
        VStack(alignment: .leading, spacing: GwydionSpacing.xs) {
            StatusLabel(
                Text("\(count) sources need attention", bundle: .module),
                systemImage: "exclamationmark.triangle",
                tone: .caution
            )
            Text("Their cached items stay available. Each source below says what went wrong.", bundle: .module)
                .font(.footnote)
                .foregroundStyle(GwydionColor.muted)
            Button {
                Task { await model.refresh() }
            } label: {
                if model.isRefreshing {
                    Label(LocalizedStringResource("Refreshing…", bundle: .module), systemImage: "arrow.triangle.2.circlepath")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                } else {
                    Label(LocalizedStringResource("Try again", bundle: .module), systemImage: "arrow.clockwise")
                        .frame(minHeight: GwydionSpacing.touchTarget)
                }
            }
            .gwydionSecondaryButton()
            .disabled(model.isRefreshing)
        }
        .padding(.vertical, GwydionSpacing.xxs)
        .accessibilityElement(children: .contain)
    }
}
