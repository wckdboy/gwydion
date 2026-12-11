import GwydionDesignSystem
import SwiftUI

public enum AppTab: Hashable {
    case today, sources, saved, search
}

/// Today / Sources / Saved / Search. Tab bar on iPhone; adapts to a sidebar on iPad and Mac.
public struct RootView: View {
    @Bindable var model: AppModel
    @State private var tab: AppTab = .today

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            switch model.phase {
            case .loading:
                ProgressView("Opening your library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(GwydionColor.canvas)
            case let .failed(message):
                StateMessage(
                    "Library unavailable",
                    message: "Gwydion could not open its local database. Nothing was deleted. \(message)",
                    systemImage: "externaldrive.badge.exclamationmark"
                )
            case .ready:
                tabs
            }
        }
        .tint(GwydionColor.accent)
        .task { await model.bootstrap() }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.transientError != nil },
                set: { if !$0 { model.transientError = nil } }
            ),
            presenting: model.transientError
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Today", systemImage: "newspaper", value: AppTab.today) {
                TodayView(model: model, selectTab: { tab = $0 })
            }
            Tab("Sources", systemImage: "dot.radiowaves.up.forward", value: AppTab.sources) {
                SourcesView(model: model)
            }
            Tab("Saved", systemImage: "bookmark", value: AppTab.saved) {
                SavedView(model: model)
            }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                SearchView(model: model)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}
