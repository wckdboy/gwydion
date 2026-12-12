import GwydionFeatures
import SwiftUI

@main
struct GwydionApp: App {
    @State private var model: AppModel?

    var body: some Scene {
        WindowGroup {
            if let model {
                RootView(model: model)
            } else {
                ProgressView()
                    .task {
                        let uiTesting = ProcessInfo.processInfo.arguments.contains("--uitesting")
                        model = await AppModel.live(inMemory: uiTesting)
                    }
            }
        }
        .commands { GwydionCommands() }
    }
}
