import SwiftUI

extension Color {
    static let cargoAccent = Color("CargoAccent")
}

@main
struct CargoIOSApp: App {
    @State private var model = CargoClientModel()

    init() {
        // The artwork store reads through the shared URL cache. The default is too small for posters.
        URLCache.shared = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
    }

    var body: some Scene {
        WindowGroup {
            CargoRootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(.cargoAccent)
                .onOpenURL { url in
                    Task { await model.handle(url: url) }
                }
        }
    }
}
