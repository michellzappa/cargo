import SwiftUI

extension Color {
    static let cargoAccent = Color(cgColor: CargoBrand.yellow)
}

@main
struct CargoIOSApp: App {
    @State private var model = CargoClientModel()

    var body: some Scene {
        WindowGroup {
            CargoRootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(.cargoAccent)
                .onOpenURL { url in
                    Task { await model.connect(pairingURL: url) }
                }
        }
    }
}
