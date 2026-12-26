import CargoRemoteKit
import SwiftUI

/// The navigation of a connected TV: a sidebar with Home, Discover, Watchlist and Search on top,
/// the Streaming section (My services, all services, TV networks), the Library section
/// (Movies, TV Shows, custom shelves) and Settings last.
struct CargoTVOSHomeView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    /// The selection is optional because `TabSection` needs an optional selection.
    @State private var tab: CargoTVOSTab?
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false

    /// The Start On setting ("home" or "library") picks the tab of a launch.
    init() {
        let startOn = UserDefaults.standard.string(forKey: CargoTVOSStartOn.storageKey)
        _tab = State(initialValue: startOn == CargoTVOSStartOn.library ? .movies : .home)
        CargoTVOSPageFocus.hideSidebarAtLaunch()
    }

    private enum CargoTVOSTab: Hashable {
        case home, discover, watchlist, search, activity, destination(String), service(Int), services, networks, movies, shows, shelf(String), settings
    }

    private var sidebarDestinations: [CargoDestinationSummary] {
        model.destinations.filter { !$0.isBuiltIn || $0.isPinned || $0.id == "video" }
    }

    /// Settings in a section of its own, so it comes last: tvOS draws a tab outside every section
    /// above all the sections.
    @TabContentBuilder<CargoTVOSTab?>
    private var settingsSection: some TabContent<CargoTVOSTab?> {
        TabSection {
            Tab("Settings", systemImage: "gearshape.fill", value: CargoTVOSTab.settings) {
                CargoTVOSSettingsView()
                    .cargoScreenBackground()
            }
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: .home) {
                CargoTVOSShelvesView(
                    onSeeAllWatchlist: { tab = .watchlist },
                    onSeeAllMovies: { tab = .movies },
                    onSeeAllShows: { tab = .shows }
                )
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
            // Jobs shows only while an extension has jobs (ADR 0004, zero-extension rule).
            if model.snapshot?.showsActivity == true {
                Tab(
                    CargoNavigationDestination.activity.title, systemImage: CargoNavigationDestination.activity.symbolName,
                    value: CargoTVOSTab.activity
                ) {
                    CargoTVOSActivityView()
                }
            }
            if !sidebarDestinations.isEmpty {
                TabSection("Destinations") {
                    ForEach(sidebarDestinations) { destination in
                        Tab(destination.name, systemImage: destination.symbol, value: CargoTVOSTab.destination(destination.id)) {
                            CargoTVOSDestinationTabView(summary: destination)
                        }
                    }
                }
            }
            TabSection("Streaming") {
                ForEach(model.myServices) { service in
                    Tab(service.name, systemImage: "play.tv.fill", value: CargoTVOSTab.service(service.providerID)) {
                        CargoTVOSServiceView(service: service)
                    }
                }
                Tab("Services", systemImage: "square.grid.2x2.fill", value: CargoTVOSTab.services) {
                    CargoTVOSServicesView()
                }
                Tab("Networks", systemImage: "antenna.radiowaves.left.and.right", value: CargoTVOSTab.networks) {
                    CargoTVOSNetworksView()
                }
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
            settingsSection
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(CargoTVOSSidebarHeader())
        // Cargo opens on the page, never on the sidebar: at launch, and on a return to the app
        // that was left with the sidebar open (Back goes through the sidebar).
        .task { await CargoTVOSPageFocus.take() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { wasInBackground = true }
            guard phase == .active, wasInBackground else { return }
            wasInBackground = false
            Task { await CargoTVOSPageFocus.take() }
        }
        .onChange(of: model.pendingTitleID) { _, id in
            if id != nil { tab = .home }
        }
        .onChange(of: model.snapshot?.showsActivity) { _, shows in
            if shows != true, tab == .activity { tab = .home }
        }
        .onChange(of: model.snapshot?.extensions) { _, _ in
            Task { await model.loadDestinations() }
        }
        .onChange(of: model.snapshot?.savedDiscoverViews) { _, _ in
            Task { await model.loadDestinations() }
        }
        .onChange(of: sidebarDestinations) { _, destinations in
            if case .destination(let activeID) = tab,
               !destinations.contains(where: { $0.id == activeID }) {
                tab = .home
            }
        }
        .sheet(item: Binding(
            get: { model.extensionActionRequest },
            set: { model.extensionActionRequest = $0 }
        )) { request in
            CargoExtensionActionView(request: request, service: model.extensionActionService) {
                model.extensionActionRequest = nil
            }
        }
        .overlay(alignment: .bottom) {
            CargoTVOSToastHost()
                .padding(.bottom, 8)
        }
        .task(id: model.isConnected) {
            guard model.isConnected else { return }
            async let refresh: Void = { _ = await model.refresh() }()
            async let services: Void = model.loadServices()
            async let destinations: Void = model.loadDestinations()
            _ = await (refresh, services, destinations)
        }
    }
}

/// The Jobs tab (ADR 0004): the jobs of the extensions. A long press on a job offers its actions.
private struct CargoTVOSActivityView: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        NavigationStack {
            CargoExtensionActivityList(
                jobs: model.snapshot?.activityJobs ?? [], canAct: model.isConnected
            ) { job, action in
                Task { await model.performExternalJobAction(job, action) }
            }
            .navigationTitle(CargoNavigationDestination.activity.title)
        }
        .cargoScreenBackground()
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
                    Text(model.isConnected && model.connectionError == nil ? "Connected" : model.isWaitingForResident ? "Connecting" : "Not connected")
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
/// The full screen player has no host: a control outage does not cover the video (#202).
/// The toasts sit in their own focus section, so they never take the initial focus.
struct CargoTVOSToastHost: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        CargoToastStackView(
            toasts: [
                model.connectionToasts.toast,
                model.undoQueue.toast,
                model.noticeToast
            ],
            style: .tv,
            showsActions: true
        ) { toast in
            switch toast.kind {
            case .connection: Task { await model.retryConnection() }
            case .undo: model.undoQueue.undoAll()
            case .error, .info: break
            }
        }
        .focusSection()
        .onChange(of: model.toastInput, initial: true) { _, input in
            model.connectionToasts.update(input)
        }
    }
}

/// A paired TV whose resident has not answered yet and that has no saved data
/// for Home. It never shows the pairing code: pairing is only for a TV without a
/// saved token. The words show only when the connect takes longer than 2 seconds.
struct CargoTVOSReconnectView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var confirmForget = false
    @State private var showsConnectingText = false

    private var name: String { model.residentName ?? "your Mac" }
    private var isTrying: Bool { model.isConnecting || model.connectionError == nil }

    var body: some View {
        VStack(spacing: 36) {
            CargoTVOSGlowingMark(isBreathing: isTrying)
            if isTrying {
                Text("Connecting to \(name)…")
                    .font(.cargoSection)
                    .foregroundStyle(.secondary)
                    .opacity(showsConnectingText ? 1 : 0)
                    .animation(.easeIn(duration: 0.8), value: showsConnectingText)
            } else {
                Text(CargoErrorCopy.cantReach(name))
                    .font(.cargoSection)
                Text("\(CargoErrorCopy.wakeHint) This Apple TV tries again every 15 seconds.")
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
                    Button(CargoErrorCopy.retry, systemImage: "arrow.clockwise") {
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
            try? await Task.sleep(for: .seconds(2))
            showsConnectingText = true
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

/// The play mark on a soft gold glow. While the TV connects, the glow breathes
/// in place of a spinner. With Reduce Motion it stays still.
private struct CargoTVOSGlowingMark: View {
    let isBreathing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CargoBrandMark(side: 140)
            .background {
                if isBreathing && !reduceMotion {
                    glow.phaseAnimator([false, true]) { content, isUp in
                        content
                            .scaleEffect(isUp ? 1.08 : 0.9)
                            .opacity(isUp ? 1 : 0.45)
                    } animation: { _ in
                        .easeInOut(duration: 1.6)
                    }
                } else {
                    glow.opacity(0.6)
                }
            }
    }

    private var glow: some View {
        Circle()
            .fill(RadialGradient(
                colors: [CargoTVOSTheme.accent.opacity(0.38), CargoTVOSTheme.accent.opacity(0.12), .clear],
                center: .center, startRadius: 0, endRadius: 240
            ))
            .frame(width: 480, height: 480)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
