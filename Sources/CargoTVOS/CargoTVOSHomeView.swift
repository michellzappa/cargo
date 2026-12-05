import CargoRemoteKit
import SwiftUI

/// The navigation of a connected TV: a sidebar with Home, Discover, Watchlist and Search on top,
/// the Library section (Movies, TV Shows, custom shelves) and Settings last.
struct CargoTVOSHomeView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    /// The selection is optional because `TabSection` needs an optional selection.
    @State private var tab: CargoTVOSTab?

    /// The Start On setting ("home" or "library") picks the tab of a launch.
    init() {
        let startOn = UserDefaults.standard.string(forKey: CargoTVOSStartOn.storageKey)
        _tab = State(initialValue: startOn == CargoTVOSStartOn.library ? .movies : .home)
    }

    private enum CargoTVOSTab: Hashable {
        case home, discover, watchlist, search, movies, shows, shelf(String), settings
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: .home) {
                CargoTVOSShelvesView()
            }
            Tab("Discover", systemImage: "sparkles.tv.fill", value: .discover) {
                CargoTVOSDiscoverView()
            }
            Tab("Watchlist", systemImage: "bookmark.fill", value: .watchlist) {
                CargoTVOSWatchlistView()
            }
            Tab(value: .search, role: .search) {
                CargoTVOSSearchView()
            }
            TabSection("Library") {
                Tab("Movies", systemImage: "film.fill", value: CargoTVOSTab.movies) {
                    CargoTVOSLibraryGridView(scope: .movies)
                }
                Tab("TV Shows", systemImage: "tv.fill", value: CargoTVOSTab.shows) {
                    CargoTVOSLibraryGridView(scope: .shows)
                }
                ForEach(model.shelves) { shelf in
                    Tab(shelf.name, systemImage: shelf.displaySymbol, value: CargoTVOSTab.shelf(shelf.id)) {
                        CargoTVOSLibraryGridView(scope: .shelf(shelf.id))
                    }
                }
            }
            Tab("Settings", systemImage: "gearshape.fill", value: .settings) {
                CargoTVOSSettingsView()
                    .cargoScreenBackground()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // Back at the root of another tab returns to Home before it leaves Cargo.
        .environment(\.cargoBackToHome, tab == .home || tab == nil ? nil : { tab = .home })
        .modifier(CargoTVOSSidebarHeader())
        .onChange(of: model.pendingTitleID) { _, id in
            if id != nil { tab = .home }
        }
        .overlay(alignment: .bottom) {
            CargoTVOSToastHost(compact: false)
                .padding(.bottom, 8)
        }
        .task { await model.refresh() }
    }
}

/// The values of the Start On setting.
enum CargoTVOSStartOn {
    static let storageKey = "startOn"
    static let home = "home"
    static let library = "library"
}

/// The sidebar header: the resident name and the connection state. It needs tvOS 27.
private struct CargoTVOSSidebarHeader: ViewModifier {
    @Environment(CargoTVOSClientModel.self) private var model

    func body(content: Content) -> some View {
        if #available(tvOS 27, *) {
            content.tabViewSidebarHeader {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.residentName ?? "Cargo")
                        .font(.cargoCardTitle)
                    Text(model.isConnected ? "Connected" : "Not connected")
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            content
        }
    }
}

/// The toast host of a connected TV: the connection toast, the Undo toast of a Trash and short notices.
/// Compact mode shows only the connection toast, small and without a button. The full
/// screen player uses it.
/// The toasts sit in their own focus section, so they never take the initial focus.
struct CargoTVOSToastHost: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let compact: Bool

    var body: some View {
        CargoToastStackView(
            toasts: [
                model.connectionToasts.toast,
                compact ? nil : model.undoQueue.toast,
                compact ? nil : model.noticeToast,
                // The player has no focus for a button. A rewind into the segment plays it.
                compact ? model.playerController?.skipPlayback.toast.map(\.withoutAction) : nil
            ],
            style: .tv,
            showsActions: !compact
        ) { toast in
            switch toast.kind {
            case .connection: Task { await model.refresh() }
            case .undo: model.undoQueue.undoAll()
            case .error, .info: break
            }
        }
        .focusSection()
        .scaleEffect(compact ? 0.8 : 1, anchor: .bottom)
        .onChange(of: model.toastInput, initial: true) { _, input in
            model.connectionToasts.update(input)
        }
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
            CargoBrandMark(side: 140)
            if isTrying {
                Text("Connecting to \(name)…")
                    .font(.cargoSection)
                    .foregroundStyle(.secondary)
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
