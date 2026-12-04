import Foundation
import SwiftUI

@main
struct CargoTVOSApp: App {
    @State private var model = CargoTVOSClientModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // AsyncImage reads through the shared URL cache. A larger cache keeps
        // posters and backdrops when a row scrolls back into view.
        URLCache.shared = URLCache(memoryCapacity: 96 << 20, diskCapacity: 512 << 20)
    }

    var body: some Scene {
        WindowGroup {
            CargoTVOSRootView()
                .environment(model)
                .preferredColorScheme(.dark)
                // tvOS 27 no longer tints buttons with the asset catalog accent.
                .tint(CargoTVOSTheme.accent)
                .cargoScreenBackground()
                .onChange(of: scenePhase, initial: true) { _, phase in
                    model.setAppActive(phase == .active)
                }
                .onOpenURL { url in
                    Task { await model.handle(url: url) }
                }
        }
    }
}
