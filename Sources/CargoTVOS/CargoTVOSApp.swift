import SwiftUI

@main
struct CargoTVOSApp: App {
    @State private var model = CargoTVOSClientModel()

    var body: some Scene {
        WindowGroup {
            CargoTVOSRootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(.cargoTVOSAccent)
                .onOpenURL { url in
                    Task { await model.connect(pairingURL: url) }
                }
        }
    }
}

extension Color {
    static let cargoTVOSAccent = Color(red: 245 / 255, green: 185 / 255, blue: 66 / 255)
}
