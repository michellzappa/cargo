import SwiftUI

/// The tab bar of a connected TV: Home, Discover, Library, Search and Settings.
struct CargoTVOSHomeView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var tab = CargoTVOSTab.home

    private enum CargoTVOSTab: Hashable { case home, discover, library, search, settings }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: .home) {
                CargoTVOSShelvesView()
            }
            Tab("Discover", systemImage: "sparkles.tv.fill", value: .discover) {
                CargoTVOSDiscoverView()
            }
            Tab("Library", systemImage: "rectangle.stack.fill", value: .library) {
                CargoTVOSLibraryGridView()
            }
            Tab(value: .search, role: .search) {
                CargoTVOSSearchView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: .settings) {
                CargoTVOSSettingsView()
                    .cargoScreenBackground()
            }
        }
        .onChange(of: model.pendingTitleID) { _, id in
            if id != nil { tab = .home }
        }
        .overlay(alignment: .bottom) {
            if model.connectionError != nil {
                CargoTVOSConnectionBanner()
                    .padding(.bottom, 8)
            }
        }
        .task { await model.refresh() }
    }
}

/// Shows that the resident does not answer. The library stays usable from
/// the last snapshot.
struct CargoTVOSConnectionBanner: View {
    @Environment(CargoTVOSClientModel.self) private var model

    private var text: String {
        let name = model.residentName ?? "your Mac"
        guard let date = model.lastRefreshAt else { return "Cannot reach \(name)." }
        return "Cannot reach \(name). Library as of \(date.formatted(date: .omitted, time: .shortened))."
    }

    var body: some View {
        Label(text, systemImage: "wifi.exclamationmark")
            .font(.cargoMetadata)
            .padding(.horizontal, 32)
            .padding(.vertical, 16)
            .glassEffect(.regular, in: Capsule())
            .allowsHitTesting(false)
    }
}

/// A paired TV whose resident has not answered yet. It never shows the
/// pairing code: pairing is only for a TV without a saved token.
struct CargoTVOSReconnectView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var confirmForget = false

    private var name: String { model.residentName ?? "your Mac" }
    private var isTrying: Bool { model.isConnecting || model.connectionError == nil }

    var body: some View {
        VStack(spacing: 36) {
            CargoTVOSBrandMark(side: 140)
            if isTrying {
                ProgressView()
                Text("Connecting to \(name)…")
                    .font(.cargoSection)
            } else {
                Text("Cannot reach \(name)")
                    .font(.cargoSection)
                Text("Check that the Mac is awake and Cargo is open. This Apple TV tries again every 15 seconds.")
                    .font(.cargoBody)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 1000)
                if let error = model.connectionError {
                    Text(error)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 1000)
                }
                HStack(spacing: 32) {
                    Button("Try Again", systemImage: "arrow.clockwise") {
                        Task { await model.restoreConnection() }
                    }
                    .cargoPrimaryButtonStyle()
                    Button("Forget \(name)", systemImage: "trash") {
                        confirmForget = true
                    }
                    .cargoSecondaryButtonStyle()
                }
                .disabled(model.isConnecting)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cargoScreenBackground()
        .task {
            while !Task.isCancelled, !model.isConnected, model.hasSavedResident {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, !model.isConnecting else { continue }
                await model.restoreConnection()
            }
        }
        .confirmationDialog("Forget \(name)?", isPresented: $confirmForget) {
            Button("Forget", role: .destructive) {
                Task { await model.forgetResident() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cargo removes the saved token from this Apple TV. You will need to pair it again.")
        }
    }
}
