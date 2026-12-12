import AppIntents
import CoreSpotlight
import GwydionFeatures
import SwiftUI

@main
struct GwydionApp: App {
    @State private var model: AppModel?
    /// Opens the library once, for the window and for background refreshes alike.
    @State private var loader: ModelLoader
    /// Routes from App Shortcuts (issue #54) and Spotlight results to the window.
    @State private var router: AppRouter
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let router = AppRouter()
        _router = State(initialValue: router)
        _loader = State(initialValue: ModelLoader(uiTesting: ProcessInfo.processInfo.arguments.contains("--uitesting")))
        // App Intents reach the router through @Dependency (GwydionIntents.swift).
        AppDependencyManager.shared.add(dependency: router)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let model {
                    RootView(model: model, router: router)
                } else {
                    ProgressView()
                        .task { model = await loader.model() }
                }
            }
            // A tapped Spotlight result for a saved item (issue #54); handled here so a cold launch catches it too.
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                router.open(.spotlightResult(identifier: activity.userInfo?[CSSearchableItemActivityIdentifier] as? String))
            }
        }
        .commands { GwydionCommands() }
        .onChange(of: scenePhase) { _, phase in
            // Ask iOS for the next background refresh whenever the app leaves the screen (only while the setting is on).
            guard phase == .background, let model else { return }
            model.scheduleNextBackgroundRefresh()
        }
        // A background refresh (issue #54): fetch only, never a new edition, no notification.
        .backgroundTask(.appRefresh(BackgroundRefreshScheduler.taskIdentifier)) {
            await loader.backgroundRefresh()
        }
    }
}

/// Opens the library exactly once, whether the window or a background refresh asks first.
@MainActor
final class ModelLoader {
    private let uiTesting: Bool
    private var loading: Task<AppModel, Never>?

    init(uiTesting: Bool) {
        self.uiTesting = uiTesting
    }

    func model() async -> AppModel {
        if let loading { return await loading.value }
        let uiTesting = uiTesting
        let task = Task { await AppModel.live(inMemory: uiTesting) }
        loading = task
        return await task.value
    }

    /// One `BGAppRefreshTask` run: asks for the next one first (so a run iOS cuts short still leaves one
    /// scheduled), then refreshes if `BackgroundRefreshPolicy` allows.
    func backgroundRefresh() async {
        let model = await model()
        model.scheduleNextBackgroundRefresh()
        let path = await NetworkPathSnapshot.current()
        await model.performBackgroundRefresh(path: path)
    }
}
