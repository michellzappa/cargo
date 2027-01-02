import CargoRemoteKit
import SwiftUI
import UniformTypeIdentifiers

struct CargoRootView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var undoFeedback = CargoHapticPulse()

    var body: some View {
        Group {
            if model.hasSavedResident, model.snapshot == nil, !model.isConnected, !model.userDisconnected {
                CargoResidentLaunchView()
            } else if model.isConnected || model.hasSavedResident {
                CargoDashboardView()
            } else {
                CargoConnectView()
            }
        }
        .animation(.default, value: model.isConnected)
        .task { await model.restoreConnection() }
        .onChange(of: scenePhase) { _, phase in
            model.setActive(phase == .active)
            if phase != .inactive { model.setInBackground(phase == .background) }
        }
        .onChange(of: model.toastInput, initial: true) { _, input in
            model.connectionToasts.update(input)
        }
        .overlay(alignment: .bottom) {
            CargoToastStackView(toasts: [
                model.connectionToasts.toast,
                model.undoQueue.toast,
                model.playerError.map { CargoToast.error(id: "player", message: $0, symbol: "tv") },
                model.commandNotices.toast
            ]) { toast in
                switch toast.kind {
                case .connection: Task { await model.retrySavedConnection() }
                case .undo:
                    model.undoQueue.undoAll()
                    undoFeedback.play(.on)
                case .error, .info: break
                }
            }
            .padding(.horizontal)
            // Keep toasts above the tab bar, and above the mini player when it shows.
            .padding(.bottom, model.isConnected || model.hasSavedResident ? (model.remoteBarVisible ? 128 : 72) : 16)
        }
        .cargoHaptics(undoFeedback)
        .modifier(CargoScreenPairingPresenter())
        .sheet(item: Binding(
            get: { model.requestedYouTubeVideoID.map(CargoYouTubeDeepLinkTarget.init) },
            set: { if $0 == nil { model.requestedYouTubeVideoID = nil } }
        )) { target in
            NavigationStack {
                CargoYouTubeVideoPage(videoID: target.id)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.requestedYouTubeVideoID = nil }
                        }
                    }
            }
            .environment(model)
        }
        .alert(
            "Cargo",
            isPresented: Binding(
                get: { model.actionError != nil },
                set: { if !$0 { model.actionError = nil } }
            )
        ) {
            Button("OK") { model.actionError = nil }
        } message: {
            Text(model.actionError ?? "The resident rejected the request.")
        }
    }
}

/// The video that a shared YouTube link opened.
private struct CargoYouTubeDeepLinkTarget: Identifiable, Equatable {
    let id: String
}

private struct CargoResidentLaunchView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var showConnectionSettings = false

    var body: some View {
        VStack(spacing: 16) {
            CargoBrandMark(side: 76)
                .accessibilityHidden(true)
            Text("Cargo").font(.largeTitle.bold())
            if case .failed = model.connectionState {
                Text(CargoErrorCopy.cantReach(nil)).foregroundStyle(.secondary)
                Button(CargoErrorCopy.retry) { Task { await model.retrySavedConnection() } }
                    .buttonStyle(.borderedProminent)
            } else {
                Text("Connecting to your Mac…").foregroundStyle(.secondary)
            }
            Button("Connection Settings") { showConnectionSettings = true }
                .font(.footnote)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showConnectionSettings) { CargoConnectView() }
    }
}

struct CargoConnectView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var address = ""
    @State private var token = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Pair with the Cargo resident Mac to control transfers and view its library. Put.io, Chill, metadata, and SSD settings stay on the resident.")
                        .foregroundStyle(.secondary)
                    Text("You can paste the complete cargo://pair link here; Cargo will extract the resident address and token.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Resident") {
                    TextField("Paste pairing link or server address", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if model.hasSavedToken {
                        Label("Resident token saved on this iPhone", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        SecureField("Resident token", text: $token)
                    }
                }

                Section {
                    Button {
                        Task { await model.connect(address: address, token: token) }
                    } label: {
                        HStack {
                            Spacer()
                            if case .connecting = model.connectionState { ProgressView() }
                            Text("Connect")
                            Spacer()
                        }
                    }
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.connectionState == .connecting)
                }

                Section {
                    Label(model.connectionState.label, systemImage: model.isConnected ? "checkmark.circle.fill" : "network")
                        .foregroundStyle(model.isConnected ? .green : .secondary)
                }

                if let lastError = model.lastError {
                    Section("Connection details") {
                        Text(lastError)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Cargo")
            .onAppear {
                address = model.residentAddress
            }
        }
    }
}

private enum CargoCompactRootTab: Hashable {
    case primary(CargoNavigationDestination)
    /// The separated iOS 26/27 search tab (#486): one search for Library, titles, people, companies and YouTube.
    case search
}

private struct CargoOpenSettingsHubKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var cargoOpenSettingsHub: @MainActor @Sendable () -> Void {
        get { self[CargoOpenSettingsHubKey.self] }
        set { self[CargoOpenSettingsHubKey.self] = newValue }
    }
}

struct CargoDashboardView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var selectedTab: CargoCompactRootTab = .primary(.defaultDestination)
    @State private var searchQuery = ""
    @State private var showSettingsHub = false
    @State private var morePath: [CargoNavigationDestination] = []
    @State private var discoverGenre: CargoIMDbLiteGenre?
    @State private var showRemote = false
    @State private var remoteInitialDestination: CargoNowPlayingDestination?

    var body: some View {
        TabView(selection: $selectedTab) {
            ForEach(CargoNavigationDestination.compactPrimary) { destination in
                Tab(destination.title, systemImage: destination.symbolName,
                    value: CargoCompactRootTab.primary(destination)) {
                    primaryTabView(destination)
                }
            }

            Tab(value: CargoCompactRootTab.search, role: .search) {
                NavigationStack {
                    CargoSearchView(query: $searchQuery)
                }
            }
        }
        .tabViewSearchActivation(.searchTabSelection)
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(\.cargoOpenSettingsHub) {
            morePath = []
            showSettingsHub = true
        }
        .sheet(isPresented: $showSettingsHub) {
            NavigationStack(path: $morePath) {
                CargoMoreHubView()
                    .navigationDestination(for: CargoNavigationDestination.self) { destination in
                        secondaryDestinationView(destination)
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showSettingsHub = false }
                        }
                    }
            }
        }
        .cargoPlayback(Binding(
            get: { model.requestedLocalPlayback },
            set: { model.requestedLocalPlayback = $0 }
        ))
        .modifier(CargoMiniPlayerAccessory(
            player: model.featuredPlayer,
            screen: model.frontTargetScreen,
            onOpen: {
                remoteInitialDestination = nil
                showRemote = true
            },
            onOpenTitle: { destination in
                remoteInitialDestination = destination
                showRemote = true
            }
        ))
        .animation(.default, value: model.featuredPlayer?.screenID)
        .animation(.default, value: model.frontTargetScreen?.screenID)
        .sheet(item: Binding(
            get: { model.extensionActionRequest },
            set: { model.extensionActionRequest = $0 }
        )) { request in
            CargoExtensionActionView(request: request, service: model.extensionActionService) {
                model.extensionActionRequest = nil
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: Binding(
            get: { model.fixMatchRequest },
            set: { model.fixMatchRequest = $0 }
        )) { request in
            CargoFixMatchView(request: request, service: model.fixMatchService) {
                model.fixMatchRequest = nil
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showRemote, onDismiss: { remoteInitialDestination = nil }) {
            if let id = model.featuredPlayer?.screenID ?? model.frontTargetScreen?.screenID {
                CargoRemoteSheet(initialScreenID: id, initialDestination: remoteInitialDestination)
                    .presentationDetents([.large])
            }
        }
        .onAppear { applyStartDestination(model.startTab) }
        .onChange(of: model.startTab) { _, tab in applyStartDestination(tab) }
        .onChange(of: model.requestedDiscoverGenre) { _, genre in
            guard let genre else { return }
            showRemote = false
            selectedTab = .primary(.discover)
            discoverGenre = genre
            model.requestedDiscoverGenre = nil
        }
        .onChange(of: model.requestedDiscoverSource) { _, source in
            if source != nil {
                showRemote = false
                selectedTab = .primary(.discover)
            }
        }
        .onChange(of: model.requestedLibraryItem?.id) { _, id in
            if id != nil {
                showRemote = false
                selectedTab = .primary(.library)
            }
        }
    }

    private func applyStartDestination(_ destination: CargoNavigationDestination) {
        if destination.section == .primary {
            selectedTab = .primary(destination)
        } else {
            morePath = [destination]
            showSettingsHub = true
        }
    }

    @ViewBuilder
    private func primaryTabView(_ destination: CargoNavigationDestination) -> some View {
        switch destination {
        case .discover: NavigationStack { CargoIMDbLiteBrowseView(requestedGenre: $discoverGenre) }
        case .watchlist: CargoWatchlistView()
        case .library: CargoLibraryView()
        default: EmptyView()
        }
    }

    @ViewBuilder
    private func secondaryDestinationView(_ destination: CargoNavigationDestination) -> some View {
        switch destination {
        case .subscriptions: CargoSubscriptionsView()
        case .transfers: CargoTransfersView()
        case .activity: CargoActivityView()
        case .inbox: CargoInboxView()
        case .files: CargoFilesView()
        case .theater: CargoTheaterView()
        case .history: CargoHistoryView()
        case .settings: CargoSettingsView()
        case .discover, .watchlist, .library: EmptyView()
        }
    }
}

/// Pins the mini player above the tab bar while a screen plays.
private struct CargoMiniPlayerAccessory: ViewModifier {
    let player: CargoRemotePlayerState?
    let screen: CargoRemotePlayerState?
    let onOpen: () -> Void
    var onOpenTitle: ((CargoNowPlayingDestination) -> Void)? = nil

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: player != nil || screen != nil) {
                CargoRemoteBar(player: player, screen: screen, onOpen: onOpen, onOpenTitle: onOpenTitle)
            }
        } else {
            // iOS 26.0 cannot hide the system accessory: it shows an empty bar.
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                if player != nil || screen != nil {
                    CargoRemoteBar(player: player, screen: screen, onOpen: onOpen, onOpenTitle: onOpenTitle)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }
}

/// The Activity page (ADR 0004): the jobs of the extensions. The More hub lists it only while
/// `snapshot.showsActivity`.
struct CargoActivityView: View {
    @Environment(CargoClientModel.self) private var model

    var body: some View {
        CargoExtensionActivityList(
            jobs: model.snapshot?.activityJobs ?? [], canAct: model.isConnected
        ) { job, action in
            Task { await model.performExternalJobAction(job, action) }
        }
        .refreshable { await model.refresh() }
        .navigationTitle(CargoNavigationDestination.activity.title)
    }
}

private struct CargoMoreHubView: View {
    @Environment(CargoClientModel.self) private var model

    var body: some View {
        List {
            ForEach(
                CargoNavigationDestination.compactMoreSections(showsActivity: model.snapshot?.showsActivity == true),
                id: \.section
            ) { group in
                Section(group.section.title) {
                    ForEach(group.items) { destination in
                        NavigationLink(value: destination) {
                            HStack(spacing: 12) {
                                Image(systemName: destination.symbolName)
                                    .foregroundStyle(Color.cargoAccent)
                                    .frame(width: 24)
                                Text(destination.title)
                                Spacer()
                                if let count = badgeCount(for: destination), count > 0 {
                                    Text("\(count)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }
                    }
                }
            }
        }
        .refreshable { await model.refresh() }
        .navigationTitle("Settings & Activity")
    }

    private func badgeCount(for destination: CargoNavigationDestination) -> Int? {
        guard let snapshot = model.snapshot else { return nil }
        switch destination {
        case .subscriptions: return snapshot.subscriptions.count
        case .transfers: return snapshot.transfers.count + (snapshot.downloadJobs?.filter(\.isInProgress).count ?? 0)
        case .activity: return snapshot.activeExternalJobCount
        case .inbox: return snapshot.syncJobs.filter { $0.status != .completed }.count
        case .files: return snapshot.mediaFiles.count
        case .theater: return snapshot.theaterShares.filter { $0.status == .active }.count
        case .history: return snapshot.history.count
        case .settings, .discover, .watchlist, .library: return nil
        }
    }
}

struct CargoTransfersView: View {
    @State private var openingPlayback: CargoPlaybackRequest?
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.transfers") private var sort: CargoListSort = .newest
    @State private var showingAddTransfer = false
    @State private var selectedTitle: CargoTitleDetail?

    private var transfers: [CargoRemoteTransfer] {
        (model.snapshot?.transfers ?? []).filter { !model.undoQueue.hides(.transfer($0.id)) }
    }

    /// The jobs of the download sources (YouTube), beside the Put.io transfers.
    private var downloadJobs: [CargoDownloadJob] { model.snapshot?.downloadJobs ?? [] }

    var body: some View {
        List {
            if model.snapshot != nil, transfers.isEmpty, downloadJobs.isEmpty {
                CargoEmptyStateView(.transfers)
            }
                ForEach(downloadJobs) { job in
                    downloadJobRow(job)
                }
                ForEach(sort.ordered(transfers, date: { $0.updatedAt }, title: { name(for: $0) })) { transfer in
                    let libraryItem = model.libraryMatch(for: transfer)
                    transferRow(transfer, libraryItem: libraryItem)
                        .contextMenu { transferMenu(transfer, libraryItem: libraryItem) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            removeAction(transfer)
                            retryAction(transfer)
                        }
                }
            }
            .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
            .refreshable { await model.refresh() }
            .navigationTitle("Transfers")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await model.refresh() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    CargoSortMenu(selection: $sort)
                    Button { showingAddTransfer = true } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingAddTransfer) {
                CargoAddTransferSheet { url in
                    Task { await model.execute(.addTransfer(url: url)) }
                }
            }
            .sheet(item: $selectedTitle) { detail in
                CargoTitleDetailView(detail: detail) { _ in }
            }
            .cargoPlayback($openingPlayback)
    }

    private func name(for transfer: CargoRemoteTransfer) -> String {
        transfer.displayName ?? model.displayTitle(for: transfer.name)
    }

    private func transferRow(_ transfer: CargoRemoteTransfer, libraryItem: CargoRemoteLibraryItem?) -> some View {
        Button {
            selectedTitle = titleCard(for: transfer, libraryItem: libraryItem)
        } label: {
            HStack(spacing: 12) {
                CargoTransferRow(transfer: transfer)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the title card")
    }

    private func titleCard(for transfer: CargoRemoteTransfer, libraryItem: CargoRemoteLibraryItem?) -> CargoTitleDetail {
        let reference = CargoTitleReference(releaseName: transfer.name, displayName: transfer.displayName)
        let metadata = libraryItem?.metadata
        let episodes: [CargoTitleDetailEpisode]
        if let item = libraryItem, item.kind == .show, metadata?.mediaType == "tv", model.isConnected {
            episodes = item.episodes.keys.sorted().flatMap { season in
                item.episodes[season, default: []].sorted().map {
                    CargoTitleDetailEpisode(libraryItemID: item.id, season: season, episode: $0)
                }
            }
        } else {
            episodes = []
        }
        return CargoTitleDetail(
            id: "transfer-\(transfer.id)", title: libraryItem?.title ?? reference.title,
            subtitle: reference.year.map(String.init) ?? "",
            posterURL: metadata?.posterURL ?? transfer.posterURL, rating: metadata?.rating,
            ratingSource: metadata == nil ? nil : "TMDB", overview: metadata?.overview,
            metadataLine: transfer.status.badge.text, action: nil, subscribeSeries: nil, episodes: episodes,
            imdbLiteKey: metadata.map { "tmdb:\($0.mediaType):\($0.tmdbID)" },
            libraryItemID: libraryItem?.id, releaseReference: reference
        )
    }

    @ViewBuilder private func transferMenu(_ transfer: CargoRemoteTransfer, libraryItem: CargoRemoteLibraryItem?) -> some View {
        Button(CargoTitleMenu.open.title, systemImage: CargoTitleMenu.open.symbolName) {
            selectedTitle = titleCard(for: transfer, libraryItem: libraryItem)
        }
        CargoPlayMenuItem(item: libraryItem, busy: openingPlayback != nil) { openingPlayback = $0 }
        retryAction(transfer)
        removeAction(transfer)
        if let libraryItem {
            Button("Open in Library", systemImage: "film.stack") { model.requestedLibraryItem = libraryItem }
        }
        CargoCopyAction(title: "Copy Name", value: name(for: transfer))
    }

    @ViewBuilder private func retryAction(_ transfer: CargoRemoteTransfer) -> some View {
        if transfer.status == .failed {
            Button("Retry", systemImage: "arrow.clockwise") {
                Task { await model.execute(.retryTransfer(id: transfer.id)) }
            }
            .disabled(!model.isConnected)
        }
    }

    private func removeAction(_ transfer: CargoRemoteTransfer) -> some View {
        let active = [.downloading, .waiting].contains(transfer.status)
        let title = active ? "Cancel Transfer" : "Remove Transfer"
        return Button(title, systemImage: active ? "xmark.circle" : "trash", role: .destructive) {
            model.executeWithUndo(.transfer(transfer.id), command: .cancelTransfer(id: transfer.id))
        }
        .disabled(!model.isConnected)
    }
}

private struct CargoTransferRow: View {
    @Environment(CargoClientModel.self) private var model
    let transfer: CargoRemoteTransfer

    var body: some View {
        CargoMediaLine(
            title: transfer.displayName ?? model.displayTitle(for: transfer.name),
            subtitle: CargoTransferLine.putio(
                progress: transfer.progress,
                sizeText: ByteCountFormatter.string(fromByteCount: transfer.sizeBytes, countStyle: .file),
                isActive: [.downloading, .waiting].contains(transfer.status)
            ),
            posterURL: transfer.posterURL ?? model.posterURL(for: transfer.name),
            badge: transfer.status.badge,
            progress: [.downloading, .waiting].contains(transfer.status) ? transfer.progress : nil
        )
    }
}

private struct CargoAddTransferSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    let onAdd: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Put.io link") {
                    TextField("Magnet or torrent/HTTP URL", text: $url, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Button("Add Transfer") {
                    onAdd(url.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .navigationTitle("Add Transfer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// The part of the Library the shelf bar shows: everything, a built-in folder or a shelf.
/// The raw value is stored, so Library opens on the last shelf.
private enum CargoLibraryScope: Hashable, Identifiable, RawRepresentable {
    case all, movies, shows
    /// A shelf, such as Documentaries, by its ID.
    case shelf(String)

    init?(rawValue: String) {
        switch rawValue {
        case "all": self = .all
        case "movies": self = .movies
        case "shows": self = .shows
        default:
            guard rawValue.hasPrefix("shelf:") else { return nil }
            self = .shelf(String(rawValue.dropFirst("shelf:".count)))
        }
    }

    var rawValue: String {
        switch self {
        case .all: "all"
        case .movies: "movies"
        case .shows: "shows"
        case .shelf(let id): "shelf:\(id)"
        }
    }

    var id: String { rawValue }

    func title(shelves: [CargoShelf]) -> String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .shelf(let id): shelves.first { $0.id == id }?.name ?? "Shelf"
        }
    }

    func symbol(shelves: [CargoShelf]) -> String {
        switch self {
        case .all: "square.grid.2x2"
        case .movies: CargoShelf.moviesSymbol
        case .shows: CargoShelf.tvSymbol
        case .shelf(let id): shelves.first { $0.id == id }?.displaySymbol ?? CargoShelf.genericSymbol
        }
    }
}

struct CargoLibraryView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.cargoOpenSettingsHub) private var openSettingsHub
    @AppStorage("cargo.sort.library") private var sort: CargoListSort = .newest
    @AppStorage("cargo.library.hideWatched") private var hideWatched = false
    @AppStorage("cargo.library.scope") private var scope: CargoLibraryScope = .all
    @AppStorage("cargo.library.videoSort") private var videoSort = CargoVideoShelfSort.newest.rawValue
    @State private var check: CargoLibraryCheck?
    @State private var filmList: CargoFilmList?
    /// The film list's own order. A sort choice turns it off, a new film list turns it on again.
    @State private var listOrder = true
    /// The folder open inside a shelf (#210), "" for the shelf root. It resets when the scope changes.
    @State private var folderPath = ""
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var selectedDetail: CargoTitleDetail?
    @State private var openingPlayback: CargoPlaybackRequest?
    @State private var isVisible = false
    @State private var theaterSelection: CargoTheaterShareSelection?
    /// One row of capsules plus its padding. It scales with Dynamic Type.
    @ScaledMetric(relativeTo: .subheadline) private var shelfBarHeight: CGFloat = 50

    private var pendingTrash: [CargoLibraryTrashRequest] { model.snapshot?.pendingLibraryTrash ?? [] }
    private var shelves: [CargoShelf] { model.snapshot?.shelves ?? [] }
    /// The shelf bar: All, the built-in folders, then every shelf in the resident's order.
    private var scopeChoices: [CargoLibraryScope] {
        [.all, .movies, .shows] + shelves.map { .shelf($0.id) }
    }

    /// True while the Library shows one level of a shelf's folders. A Show Only choice lists the whole shelf.
    private var browsesFolders: Bool {
        guard let shelf = selectedShelf, check == nil, filmList == nil else { return false }
        return CargoShelfFolders.browses(shelf)
    }

    /// The titles at the open folder level. Outside a shelf: every title in the scope.
    private var visibleItems: [CargoRemoteLibraryItem] {
        let items = scopedItems
        guard browsesFolders else { return items }
        return CargoShelfFolders.listing(items, at: folderPath) { $0.shelfFolders }.items
    }

    /// The subfolders of the open folder level. Empty outside a shelf.
    private var visibleFolders: [CargoShelfFolders.Folder] {
        guard browsesFolders else { return [] }
        return CargoShelfFolders.listing(scopedItems, at: folderPath) { $0.shelfFolders }.folders
    }

    private var scopedItems: [CargoRemoteLibraryItem] {
        guard let snapshot = model.snapshot else { return [] }
        let leaving = snapshot.libraryCleanup?.leavingSoon(at: Date()) ?? []
        let leavingIDs = Set(leaving.map(\.id))
        let betterIDs = Set(snapshot.qualityUpgradeIDs ?? [])
        // Hide Watched and the Show Only check are the shared Library filter (`CargoLibraryFilter`), as on the Mac.
        let filter = CargoLibraryFilter(
            hideWatched: hideWatched, check: check, list: filmList, listOrder: listOrder
        )
        let listRank = filmList.map { snapshot.filmListRankByItemID($0) } ?? [:]
        let listItemIDs = Set(listRank.keys)
        let items = snapshot.visibleLibrary.filter { item in
            guard !model.undoQueue.hides(.libraryTrash(item.id)) else { return false }
            let inScope = switch scope {
            // A shelf with Show in All and Home off (Practice) stays out of All.
            case .all: CargoShelf.showsInHome(shelfID: item.shelfID, shelves: snapshot.shelves)
            case .movies: item.kind == .movie && item.shelfID == nil
            case .shows: item.kind == .show && item.shelfID == nil
            case .shelf(let id): item.shelfID == id
            }
            guard inScope else { return false }
            return filter.includes(
                item, leavingSoonIDs: leavingIDs, health: snapshot.fileHealth, betterVersionIDs: betterIDs,
                listItemIDs: listItemIDs
            ) {
                CargoTitleVisibility.showsWhenHidingWatched(item, snapshot: snapshot)
            }
        }
        let sorted = if let shelfSort = selectedShelf?.sort {
            shelfSort.ordered(items, added: \.addedAt, title: \.title, year: { $0.year ?? $0.metadata?.year })
        } else {
            sort.ordered(items, date: { $0.addedAt }, title: { $0.title })
        }
        // Under Leaving Soon the title that leaves first comes first. A film list is in list order until a sort
        // is chosen.
        return filter.ordered(sorted, id: \.id, leavingSoon: leaving, listRank: listRank)
    }

    /// The sort picker's value. Nil while a film list is in its own order.
    private var sortChoice: Binding<CargoListSort?> {
        Binding(
            get: { filmList != nil && listOrder ? nil : sort },
            set: { next in
                if let next { sort = next }
                listOrder = next == nil
            }
        )
    }

    /// The shelf sort picker's value. Nil while a film list is in its own order; `.some(nil)` is Library Default.
    private func shelfSortChoice(_ shelf: CargoShelf) -> Binding<CargoShelfSort??> {
        Binding(
            get: { filmList != nil && listOrder ? nil : .some(shelf.sort) },
            set: { choice in
                listOrder = choice == nil
                guard let next = choice, next != shelf.sort else { return }
                var changed = shelf
                changed.sort = next
                Task { await model.execute(.saveShelf(changed)) }
            }
        )
    }

    private var offeredFilmLists: [CargoFilmList] { (model.snapshot?.filmLists ?? []).map(\.list) }

    /// The custom shelf on screen. Nil on All, Movies and TV Shows.
    private var selectedShelf: CargoShelf? {
        guard case .shelf(let id) = scope else { return nil }
        return shelves.first { $0.id == id }
    }

    /// A shelf has its own sort, a resident setting that every app uses (#118). On a shelf the sort menu
    /// changes it. Library Default goes back to this iPhone's sort.
    private func shelfSortMenu(_ shelf: CargoShelf) -> some View {
        Menu {
            Picker("Sort Shelf by", selection: Binding(
                get: { shelf.sort },
                set: { next in
                    var changed = shelf
                    changed.sort = next
                    Task { await model.execute(.saveShelf(changed)) }
                }
            )) {
                Text("Library Default").tag(CargoShelfSort?.none)
                ForEach(CargoShelfSort.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .disabled(!model.isConnected)
        .accessibilityLabel("Sort \(shelf.name) by")
        .accessibilityValue(shelf.sort?.label ?? "Library Default")
    }

    /// The folder level of a shelf: a row back to the parent folder, then one row per subfolder.
    /// Opening a folder only filters the list. It never moves a file.
    @ViewBuilder
    private var folderRows: some View {
        if browsesFolders, let shelf = selectedShelf {
            if !folderPath.isEmpty {
                let parent = CargoShelfFolders.parent(of: folderPath)
                let backName: String = parent.isEmpty ? shelf.name : String(parent.split(separator: "/").last ?? "")
                Button {
                    folderPath = parent
                } label: {
                    Label(backName, systemImage: "chevron.backward")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Back to \(backName)")
                if let trail = CargoShelfFolders.trail(folderPath) {
                    Text(trail).font(.headline)
                }
            }
            ForEach(visibleFolders) { folder in
                Button {
                    folderPath = folder.path
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                        Text(folder.name)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer()
                        Text(folder.titleCount == 1 ? "1 title" : "\(folder.titleCount) titles")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(folder.name), folder, \(folder.titleCount) titles")
            }
        }
    }

    /// The titles that leave in the next 7 days, the soonest first.
    private var leavingItems: [CargoRemoteLibraryItem] {
        let leaving = model.snapshot?.libraryCleanup?.leavingSoon(at: Date()) ?? []
        let library = model.snapshot?.visibleLibrary ?? []
        return leaving.compactMap { title in
            library.first { $0.id == title.id && !model.undoQueue.hides(.libraryTrash($0.id)) }
        }
    }

    /// On All with no filter, the unwatched films of each film list. The iPhone has no Home page, so these
    /// rows are here. A list with no such film has no row.
    @ViewBuilder
    private var unwatchedFilmSections: some View {
        if scope == .all, check == nil, filmList == nil {
            ForEach(offeredFilmLists) { list in
                let items = (model.snapshot?.unwatchedFilms(list) ?? [])
                    .filter { !model.undoQueue.hides(.libraryTrash($0.id)) }
                    .prefix(20)
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(list.unwatchedTitle)
                            .font(.headline)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(Array(items)) { item in
                                    Button {
                                        selectedDetail = detail(for: item)
                                    } label: {
                                        CargoPosterCard(
                                            title: item.title, subtitle: detail(for: item),
                                            posterURL: item.metadata?.posterURL, marks: []
                                        )
                                        .frame(width: 128)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { libraryMenu(item) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// The Leaving Soon section sits above the list on All, so a title that leaves is never hidden.
    @ViewBuilder
    private var leavingSection: some View {
        let items = leavingItems
        if scope == .all, check == nil, filmList == nil, !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Leaving Soon")
                    .font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items) { item in
                            Button {
                                selectedDetail = detail(for: item)
                            } label: {
                                CargoPosterCard(
                                    title: item.title, subtitle: detail(for: item), posterURL: item.metadata?.posterURL,
                                    badge: row(for: item, excluding: .noSubtitles).badge?.text, marks: []
                                )
                                .frame(width: 128)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { libraryMenu(item) }
                        }
                    }
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            libraryContent
            .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
            .refreshable { await model.refresh() }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        openSettingsHub()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings and Activity")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let nextMode: CargoMediaViewMode = viewMode == .posters ? .list : .posters
                    Button("Show \(nextMode.title)", systemImage: nextMode.symbolName) {
                        viewMode = nextMode
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityValue(viewMode.title)

                    let hasFilter = check != nil || hideWatched || filmList != nil
                    Menu {
                        if let shelf = selectedShelf {
                            Picker("Sort Shelf by", selection: shelfSortChoice(shelf)) {
                                if let filmList {
                                    Text(filmList.orderTitle).tag(CargoShelfSort??.none)
                                }
                                Text("Library Default").tag(CargoShelfSort??.some(nil))
                                ForEach(CargoShelfSort.allCases, id: \.self) {
                                    Text($0.label).tag(CargoShelfSort??.some($0))
                                }
                            }
                            .disabled(!model.isConnected)
                        } else {
                            Picker("Sort by", selection: sortChoice) {
                                if let filmList {
                                    Text(filmList.orderTitle).tag(CargoListSort?.none)
                                }
                                ForEach(CargoListSort.allCases) { option in
                                    Text(option.label).tag(Optional(option))
                                }
                            }
                        }

                        Section("Filter") {
                            Toggle(CargoLibraryFilter.hideWatchedTitle, isOn: $hideWatched)
                            Picker(CargoLibraryFilter.showOnlyTitle, selection: $check) {
                                Text(CargoLibraryFilter.everythingTitle).tag(CargoLibraryCheck?.none)
                                ForEach(CargoLibraryCheck.allCases) { option in
                                    Text(option.title).tag(Optional(option))
                                }
                            }
                            if !offeredFilmLists.isEmpty {
                                Picker(CargoLibraryFilter.filmListTitle, selection: $filmList) {
                                    Text(CargoLibraryFilter.everythingTitle).tag(CargoFilmList?.none)
                                    ForEach(offeredFilmLists) { option in
                                        Text(option.title).tag(Optional(option))
                                    }
                                }
                                .pickerStyle(.menu)
                            }
                        }

                        if !pendingTrash.isEmpty {
                            Section("Pending Trash") {
                                ForEach(pendingTrash) { request in
                                    Button("Cancel Trash: \(request.title)") {
                                        Task { await model.execute(.cancelLibraryTrash(id: request.id)) }
                                    }
                                    .disabled(!model.isConnected)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: hasFilter ? "ellipsis.circle.fill" : "ellipsis.circle")
                    }
                    .accessibilityLabel("Library Options")
                }
            }
            .onAppear {
                isVisible = true
                validateSelectedFilter()
                revealRequestedItem()
            }
            .onDisappear { isVisible = false }
            .onChange(of: model.requestedLibraryItem?.id) { _, _ in
                if isVisible { revealRequestedItem() }
            }
            .onChange(of: shelves.map(\.id)) { _, _ in
                validateSelectedFilter()
            }
            .onChange(of: scope) { _, _ in folderPath = "" }
            .onChange(of: filmList) { _, _ in listOrder = true }
            .sheet(item: $selectedDetail) { detail in
                CargoTitleDetailView(detail: detail) { action in
                    if case .subscribeSeries(let imdbID, let tmdbID, let title, let year) = action {
                        Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                    }
                }
            }
            .sheet(item: $theaterSelection) { selection in CargoTheaterShareSheet(selection: selection) }
            .cargoPlayback($openingPlayback)
        }
    }

    /// The shared first-load rule (#269). Before the first snapshot the Library shows poster
    /// placeholders, not the empty state. A failed first load shows the error.
    private var libraryPhase: CargoPosterLoadPhase {
        CargoPosterPlaceholders.phase(
            itemCount: model.snapshot?.visibleLibrary.count ?? 0,
            isLoading: model.connectionState == .connecting,
            hasLoaded: model.snapshot != nil,
            error: model.snapshot == nil ? model.lastError : nil
        )
    }

    /// Placeholders or the first-load error replace the Library until the first snapshot.
    private var showsLibraryLoadingState: Bool {
        switch libraryPhase {
        case .placeholders, .failed: true
        case .content, .empty: false
        }
    }

    @ViewBuilder
    private var libraryLoadingState: some View {
        if case .failed(let message) = libraryPhase {
            ContentUnavailableView(
                CargoErrorCopy.couldntLoad("the Library"),
                systemImage: "wifi.exclamationmark",
                description: Text(message)
            )
            .frame(maxWidth: .infinity, minHeight: 220)
        } else if viewMode == .posters {
            CargoPosterPlaceholderGrid()
        } else {
            ProgressView("Loading titles…")
                .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    @ViewBuilder
    private var libraryContent: some View {
        // Filter once per render. Each of these properties runs the full scope filter.
        let items = visibleItems
        let folders = visibleFolders
        if viewMode == .posters {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    shelfBar
                        .padding(.horizontal, -16)
                    leavingSection
                    unwatchedFilmSections
                    VStack(alignment: .leading, spacing: 12) { folderRows }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if showsLibraryLoadingState {
                        libraryLoadingState
                    } else if items.isEmpty {
                        if folders.isEmpty { libraryEmptyState }
                    } else {
                        // A video has a 16:9 thumbnail, not a poster. Videos list below the poster grid.
                        CargoPosterGrid {
                            ForEach(items.filter { $0.kind != .video }) { item in
                                Button {
                                    selectedDetail = detail(for: item)
                                } label: {
                                    CargoPosterCard(
                                        title: item.title,
                                        subtitle: detail(for: item),
                                        posterURL: item.metadata?.posterURL,
                                        badge: row(for: item, excluding: .noSubtitles).badge?.text,
                                        marks: model.titleMarks(for: item.personalTitle)
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu { libraryMenu(item) }
                            }
                        }
                        // Videos follow the one video shelf layout (cargo#346): a grid for a few, rows for many.
                        videoShelfPosters(items.filter { $0.kind == .video })
                    }
                }
                .padding()
            }
        } else {
            List {
                shelfBar
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                leavingSection
                    .listRowSeparator(.hidden)
                unwatchedFilmSections
                    .listRowSeparator(.hidden)
                folderRows
                if showsLibraryLoadingState {
                    libraryLoadingState
                } else if items.isEmpty {
                    if folders.isEmpty { libraryEmptyState }
                } else {
                    let titles = items.filter { $0.kind != .video }
                    if !titles.isEmpty {
                        HStack(spacing: 6) {
                            Text("Title")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("Lang")
                                .frame(width: 30, alignment: .center)
                            Text("IMDb")
                                .frame(width: 84, alignment: .leading)
                            Text("Bechdel")
                                .frame(width: 44, alignment: .center)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                    ForEach(titles) { item in
                        Button {
                            selectedDetail = detail(for: item)
                        } label: {
                            HStack(spacing: 6) {
                                CargoPosterImage(
                                    urlString: item.metadata?.posterURL,
                                    cornerRadius: 6,
                                    placeholderSize: 14,
                                    tmdbWidth: "w185",
                                    maxPixelSize: 160
                                )
                                    .frame(width: 30, height: 45)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if let year = item.year ?? item.metadata?.year {
                                        Text(String(year))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(item.metadata?.originalLanguage?.uppercased() ?? "-")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 30, alignment: .center)
                                HStack(spacing: 4) {
                                    let histogram = item.metadata?.enrichment?.histogram
                                    let heatmap = item.metadata?.enrichment?.episodeHeatmap
                                    let score = histogram?.rating ?? item.metadata?.rating
                                    if let score, score > 0 {
                                        Text(String(format: "%.1f", score))
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .frame(width: 24, alignment: .leading)
                                    } else {
                                        Text("-")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 24, alignment: .leading)
                                    }
                                    if item.kind == .show, let heatmap {
                                        CargoEpisodeMicroHeatmap(heatmap: heatmap, style: .standard)
                                    } else if item.kind != .show, let histogram {
                                        CargoHistogramBars(histogram: histogram, style: .standard)
                                    }
                                }
                                .frame(width: 84, alignment: .leading)
                                Group {
                                    if let bechdel = item.metadata?.enrichment?.assessments?.first(where: { $0.kind == .bechdel }) {
                                        Image(systemName: bechdel.outcome.symbol)
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(bechdel.outcome == .passes ? .green : .secondary)
                                    } else {
                                        Text("-")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 44, alignment: .center)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { libraryMenu(item) }
                        .swipeActions(edge: .trailing) { keepSwipe(item) }
                    }
                    // Videos after the titles, in the sections of the video shelf layout.
                    videoShelfList(items.filter { $0.kind == .video })
                }
            }
        }
    }

    private func videoShelfSections(
        _ videos: [CargoRemoteLibraryItem]
    ) -> (sections: [CargoVideoShelfSection<CargoRemoteLibraryItem>], describe: ((CargoRemoteLibraryItem) -> CargoVideoShelfVideo)?) {
        let describe = model.snapshot?.videoShelfDescriber()
        let sections = CargoVideoShelfLayout.sections(videos, sort: CargoVideoShelfSort(stored: videoSort)) {
            describe?($0) ?? CargoVideoShelfVideo(id: $0.id, title: $0.title, channel: $0.channel, addedAt: $0.addedAt)
        }
        return (sections, describe)
    }

    /// The header of a video section. A channel row has See All, which opens the Library channel page.
    @ViewBuilder
    private func videoSectionHeader(_ section: CargoVideoShelfSection<CargoRemoteLibraryItem>) -> some View {
        HStack {
            if let title = section.title { Text(title) }
            Spacer()
            if let channel = section.channel {
                NavigationLink {
                    CargoVideoChannelView(shelfID: section.items.first?.shelfID, channel: channel)
                } label: {
                    Text("See All").font(.subheadline)
                }
                .accessibilityLabel("See all \(CargoVideoShelfLayout.countText(section.totalCount)) of \(channel)")
            }
        }
    }

    /// Poster view: rows scroll sideways, the grids wrap. The sort bar sits above the grid.
    @ViewBuilder
    private func videoShelfPosters(_ videos: [CargoRemoteLibraryItem]) -> some View {
        let layout = videoShelfSections(videos)
        ForEach(layout.sections) { section in
            VStack(alignment: .leading, spacing: 10) {
                if section.title != nil {
                    videoSectionHeader(section).font(.headline)
                }
                if section.isRow {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(section.items) { item in
                                CargoVideoThumbCard(item: item, video: layout.describe?(item), openingPlayback: $openingPlayback)
                                    .frame(width: 200)
                            }
                        }
                    }
                } else {
                    CargoVideoSortBar(value: $videoSort)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(section.items) { item in
                            CargoVideoThumbCard(item: item, video: layout.describe?(item), openingPlayback: $openingPlayback)
                        }
                    }
                }
            }
            .padding(.top, 16)
        }
    }

    /// List view: one section per layout section. A row section shows its first videos and See All.
    @ViewBuilder
    private func videoShelfList(_ videos: [CargoRemoteLibraryItem]) -> some View {
        let layout = videoShelfSections(videos)
        ForEach(layout.sections) { section in
            Section {
                if section.showsSortBar {
                    CargoVideoSortBar(value: $videoSort).listRowSeparator(.hidden)
                }
                let shown = section.isRow ? Array(section.items.prefix(CargoVideoShelfLayout.compactRowLimit)) : section.items
                ForEach(shown) { item in
                    CargoVideoLibraryRow(
                        item: item, video: layout.describe?(item), badge: row(for: item).badge, openingPlayback: $openingPlayback
                    )
                    .swipeActions(edge: .trailing) { keepSwipe(item) }
                }
            } header: {
                if section.title != nil { videoSectionHeader(section) }
            }
        }
    }

    /// Keep Forever for a title in Leaving Soon.
    @ViewBuilder
    private func keepSwipe(_ item: CargoRemoteLibraryItem) -> some View {
        if model.snapshot?.libraryCleanup?.canKeep(forLibraryItem: item.id) == true, let title = item.personalTitle {
            Button("Keep Forever", systemImage: "pin") {
                Task { await model.setKeepForever(title, true) }
            }
            .tint(.orange)
            .disabled(!model.isConnected)
        }
    }

    private func revealRequestedItem() {
        guard let item = model.requestedLibraryItem else { return }
        selectedDetail = detail(for: item)
        model.requestedLibraryItem = nil
    }

    private func libraryMenuControls(_ item: CargoRemoteLibraryItem) -> [CargoTitleAction: AnyView] {
        let pending = pendingTrash.first(where: { $0.libraryItemID == item.id })
        var custom: [CargoTitleAction: AnyView] = [
            .play: AnyView(CargoPlayMenuItem(item: item, busy: openingPlayback != nil) { openingPlayback = $0 })
        ]
        if let pending {
            custom[.trash] = AnyView(Button("Cancel Trash Request", systemImage: "xmark.circle") {
                Task { await model.execute(.cancelLibraryTrash(id: pending.id)) }
            }
            .disabled(!model.isConnected))
        }
        return custom
    }

    @ViewBuilder private func libraryMenu(_ item: CargoRemoteLibraryItem) -> some View {
        if item.kind == .video {
            CargoVideoMenuView(
                item: item, busy: openingPlayback != nil,
                onLocal: { openingPlayback = $0 }, onTrash: { model.trashLibraryItemWithUndo(itemID: item.id) }
            )
            CargoCopyAction(title: "Copy Relative Path", value: item.relativePath)
        } else {
        CargoTitleMenuView(
            title: item.personalTitle,
            handlers: [
                .open: { selectedDetail = detail(for: item) },
                .trash: { model.trashLibraryItemWithUndo(itemID: item.id) }
            ],
            custom: libraryMenuControls(item),
            follow: item.kind == .show ? model.seriesSubscribeAction(
                imdbID: item.metadata?.imdbID ?? (item.id.hasPrefix("tt") ? item.id : nil),
                tmdbID: item.metadata?.tmdbID, title: item.title, year: item.year
            ) : nil,
            theaterItem: item,
            onShare: { theaterSelection = $0 }
        )
        // An unmatched title has no title state, so the menu above lists nothing for it. Fix Match still applies.
        if model.titleState(for: item.personalTitle) == nil, CargoFixMatch.applies(to: item) {
            let fix = CargoTitleMenu.fixMatch
            Button(fix.title, systemImage: fix.symbolName) { model.presentFixMatch(libraryItemID: item.id) }
                .disabled(!model.isConnected)
        }
        CargoCopyAction(title: "Copy Relative Path", value: item.relativePath)
        }
    }

    private var libraryEmptyState: some View {
        CargoEmptyStateView(.library, CargoEmptyContext(
            isFiltered: !(scope == .all && check == nil && !hideWatched && filmList == nil), isRemote: true,
            residentName: model.residentDisplayName
        ))
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    /// The one detail line of a Library row (`CargoLibraryRowPresentation`), as on the Mac.
    private func detail(for item: CargoRemoteLibraryItem) -> String {
        CargoLibraryRowPresentation.detail(item)
    }

    /// The shared Library row: the badge in one order and the notes (missing episodes, file health).
    private func row(for item: CargoRemoteLibraryItem, excluding kind: CargoHealthKind? = nil) -> CargoLibraryRowPresentation {
        CargoLibraryRowPresentation(
            item, pendingTrash: pendingTrash.first { $0.libraryItemID == item.id },
            cleanup: model.snapshot?.libraryCleanup, health: model.snapshot?.fileHealth, healthExcluding: kind
        )
    }

    /// A removed shelf falls back to All. Before the first snapshot the shelf list is unknown, so the stored scope stays.
    private func validateSelectedFilter() {
        guard model.snapshot != nil, case .shelf(let selectedID) = scope,
              !shelves.contains(where: { $0.id == selectedID }) else { return }
        scope = .all
    }

    /// The shelves are the first level of Library: one capsule per shelf, always shown, pinned under the title.
    /// A Show Only choice from the filter menu shows as a capsule at the end, with a tap to clear it.
    private var shelfBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(scopeChoices) { choice in
                    let selected = choice == scope
                    Button {
                        scope = choice
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: choice.symbol(shelves: shelves))
                                .imageScale(.small)
                            Text(choice.title(shelves: shelves))
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(selected ? Color.black : Color.primary)
                        .background(selected ? Color.cargoAccent : Color(.secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if let check {
                    Button {
                        self.check = nil
                    } label: {
                        HStack(spacing: 4) {
                            Text(check.title)
                            Image(systemName: "xmark").font(.caption2.weight(.bold))
                        }
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(.orange)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear \(check.title)")
                }
                if let filmList {
                    Button {
                        self.filmList = nil
                    } label: {
                        HStack(spacing: 4) {
                            Text(filmList.title)
                            Image(systemName: "xmark").font(.caption2.weight(.bold))
                        }
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(.orange)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear \(filmList.title)")
                }
            }
            .padding(.horizontal)
            .frame(height: shelfBarHeight)
        }
        // A horizontal ScrollView takes the height it is offered. In a safeAreaBar that made the glass
        // bar cover a third of the screen. One scaled height keeps it a single row of capsules.
        .frame(height: shelfBarHeight)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func detail(for item: CargoRemoteLibraryItem) -> CargoTitleDetail {
        model.titleDetail(for: item)
    }
}

struct CargoFilesView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.files") private var sort: CargoListSort = .newest

    private var files: [CargoRemoteFile] {
        let items = (model.snapshot?.files ?? []).filter {
            [.folder, .video, .archive].contains($0.type) && !model.undoQueue.hides(.putIOFile($0.id))
        }
        return sort.ordered(items, date: { $0.createdAt }, title: { $0.name })
    }

    var body: some View {
        List {
            if let disk = model.snapshot?.disk {
                Section("Put.io storage") {
                        CargoDiskStatusView(disk: disk)
                    }
                }
                if files.isEmpty {
                    CargoEmptyStateView(.putioFolder)
                }
                ForEach(files) { file in
                    fileRow(file)
                }
            }
            .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
            .refreshable { await model.refresh() }
            .navigationTitle(model.snapshot?.canGoBackRemoteFolder == true
                ? model.snapshot?.remoteFolderName ?? "Put.io Files"
                : "Put.io Files")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if model.snapshot?.canGoBackRemoteFolder == true {
                        Button {
                            Task { await model.execute(.goBackRemoteFolder) }
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    CargoSortMenu(selection: $sort)
                    Button { Task { await model.refresh() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
    }

    @ViewBuilder
    private func fileRow(_ file: CargoRemoteFile) -> some View {
        switch file.type {
        case .folder:
            let line = CargoPutIOFileRowPresentation(kind: .folder, sizeBytes: 0)
            Button {
                Task { await model.execute(.openRemoteFolder(remoteFolderID: file.id)) }
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(file.name).font(.headline)
                        Text(line.detail).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.yellow)
                }
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Open Folder", systemImage: "folder") {
                    Task { await model.execute(.openRemoteFolder(remoteFolderID: file.id)) }
                }
                .disabled(!model.isConnected)
                fileCommonActions(file)
            }
        case .video:
            mediaRow(file, icon: "film")
        case .archive:
            let line = CargoPutIOFileRowPresentation(kind: .archive, sizeBytes: file.sizeBytes)
            HStack {
                Label {
                    VStack(alignment: .leading) {
                        Text(file.name).font(.headline)
                        Text(line.detail).font(.caption).foregroundStyle(.secondary)
                        if let badge = line.badge {
                            Text(badge.text)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(badge.tone.color)
                        }
                    }
                } icon: {
                    Image(systemName: "archivebox.fill").foregroundStyle(.orange)
                }
                Spacer()
                Button("Extract") {
                    Task { await model.execute(.requestExtraction(remoteFileID: file.id)) }
                }
                .buttonStyle(.bordered)
            }
            .contextMenu {
                Button("Extract on Put.io", systemImage: "archivebox") {
                    Task { await model.execute(.requestExtraction(remoteFileID: file.id)) }
                }
                .disabled(!model.isConnected)
                fileCommonActions(file)
            }
        default:
            EmptyView()
        }
    }

    private func mediaRow(_ file: CargoRemoteFile, icon: String) -> some View {
        let job = model.snapshot?.syncJobs
            .filter { $0.remoteFileID == file.id }
            .max { $0.updatedAt < $1.updatedAt }
        let actionTitle: String
        if let job {
            actionTitle = job.status == .failed ? "Retry" : job.status.badge.text
        } else {
            actionTitle = "Sync"
        }

        let line = CargoPutIOFileRowPresentation(kind: .media, sizeBytes: file.sizeBytes, jobBadge: job?.status.badge)
        return HStack {
            CargoMediaLine(
                title: model.displayTitle(for: file.name),
                subtitle: line.detail,
                posterURL: file.posterURL ?? model.posterURL(for: file.name),
                badge: line.badge,
                progress: job?.status == .downloading ? job?.progress : nil,
                error: job?.errorMessage
            )
            Spacer()
            Button {
                Task { await model.execute(.enqueueLocalSync(remoteFileID: file.id)) }
            } label: {
                Text(actionTitle)
            }
            .disabled(job.map { $0.status != .failed } ?? false)
            .buttonStyle(.bordered)
        }
        .contextMenu {
            Button(actionTitle, systemImage: "arrow.down.circle") {
                Task { await model.execute(.enqueueLocalSync(remoteFileID: file.id)) }
            }
            .disabled(!model.isConnected || (job.map { $0.status != .failed } ?? false))
            if let item = model.libraryMatch(for: file.name) {
                Button("Reveal in Library", systemImage: "film.stack") { model.requestedLibraryItem = item }
            }
            fileCommonActions(file)
        }
    }

    private func delete(_ file: CargoRemoteFile) {
        model.executeWithUndo(.putIOFile(file.id), command: .deleteRemoteFile(remoteFileID: file.id))
    }

    @ViewBuilder private func fileCommonActions(_ file: CargoRemoteFile) -> some View {
        CargoCopyAction(title: "Copy Name", value: file.name)
        Button("Delete from Put.io", systemImage: "trash", role: .destructive) { delete(file) }
            .disabled(!model.isConnected)
    }
}

/// Free space of the resident's library volume, the forecast and the size per shelf.
private struct CargoLibraryDiskView: View {
    let disk: CargoLibraryDiskSummary

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(disk.freeLine, systemImage: "internaldrive.fill")
                Spacer()
            }
            ProgressView(value: disk.usedFraction)
            Text(disk.forecast.line)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ForEach(disk.shelves) { shelf in
            LabeledContent(shelf.name, value: bytes(shelf.bytes))
        }
    }
}

private struct CargoDiskStatusView: View {
    let disk: CargoRemoteDiskUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Put.io", systemImage: "externaldrive.fill")
                Spacer()
                Text(disk.freeShort)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: disk.fraction)
            Text(disk.usedLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

struct CargoWatchlistView: View {
    @State private var openingPlayback: CargoPlaybackRequest?
    @Environment(CargoClientModel.self) private var model
    @Environment(\.cargoOpenSettingsHub) private var openSettingsHub
    // The sorts and the tabs come from `CargoWatchlistSort` and `CargoWatchlistFilter`, as on the Mac.
    @AppStorage("cargo.watchlist.sort") private var sort: CargoWatchlistSort = .added
    @AppStorage("cargo.watchlist.filter") private var filter: CargoWatchlistFilter = .all
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var selectedItem: CargoRemoteWatchlistItem?
    @State private var showsReleases = false
    @State private var directReleaseItem: CargoRemoteWatchlistItem?
    @State private var selectedSavedBookmark: CargoIMDbLiteBookmark?
    @State private var directSavedRelease: CargoIMDbLiteBookmark?
    @State private var savedDetailReleaseQuery: String?
    @State private var segment = WatchlistSegment.toWatch
    @State private var showsListImport = false
    @State private var selectedWatched: CargoTitleDetail?
    @State private var watchedReleaseQuery: String?

    private enum WatchlistSegment: Hashable { case toWatch, watched, notInterested }

    /// The Watched and Not Interested lists have no pipeline, so Status sorts by title.
    private func ordered(_ entries: [CargoPersonalMediaEntry], date: (CargoPersonalMediaEntry) -> Date?) -> [CargoPersonalMediaEntry] {
        sort.ordered(entries, added: date, year: { $0.title.year }, title: { $0.title.title }, progress: { _ in .wanted })
    }

    private var notInterestedEntries: [CargoPersonalMediaEntry] {
        ordered(model.snapshot?.personalCatalog.notInterestedTitles ?? []) { $0.notInterestedAt ?? $0.updatedAt }
    }

    private var watchedEntries: [CargoPersonalMediaEntry] {
        ordered(model.snapshot?.personalCatalog.watchedTitles ?? []) { $0.updatedAt }
            .filter { !model.undoQueue.hides(.leaveWatched($0.title.listKey)) }
    }

    /// The progress of a title saved in Cargo, from its title state.
    private func savedProgress(_ bookmark: CargoIMDbLiteBookmark) -> CargoWatchlistProgress {
        CargoWatchlistProgress.saved(
            isInLibrary: bookmark.title.libraryItemID != nil,
            stage: model.titleState(for: bookmark.title.personalTitle)?.stage
        )
    }

    private var savedBookmarks: [CargoIMDbLiteBookmark] {
        sort.ordered(
            model.snapshot?.imdbLiteBookmarks ?? [], added: { $0.savedAt }, year: { $0.title.year },
            title: { $0.title.title }, progress: { savedProgress($0) }
        ).filter { bookmark in
            if model.isWatched(bookmark.title.personalTitle) { return false }
            if !model.isVisibleOnWatchlist(bookmark.title.personalTitle) { return false }
            if model.undoQueue.hides(.leaveToWatch(bookmark.title.personalTitle.listKey)) { return false }
            return filter.matches(savedProgress(bookmark), service: serviceStatus(of: bookmark))
        }
    }

    private func serviceStatus(of bookmark: CargoIMDbLiteBookmark) -> CargoWatchlistServiceStatus? {
        model.watchlistServiceReport?.statuses[bookmark.id]
    }

    private var visibleItems: [(item: CargoRemoteWatchlistItem, status: CargoWatchlistProgress)] {
        sort.ordered(
            model.snapshot?.watchlist ?? [], added: { $0.addedAt }, year: { $0.year }, title: { $0.title },
            progress: { status(for: $0) }
        ).compactMap { item in
            if model.isWatched(item.personalTitle) { return nil }
            if !model.isVisibleOnWatchlist(item.personalTitle) { return nil }
            if model.undoQueue.hides(.leaveToWatch(item.personalTitle.listKey)) { return nil }
            let status = status(for: item)
            return filter.matches(status, service: nil) ? (item, status) : nil
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch segment {
                case .toWatch: watchlistContent
                case .watched: watchedContent
                case .notInterested: notInterestedContent
                }
            }
            .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Show", selection: $segment) {
                    Text("To Watch").tag(WatchlistSegment.toWatch)
                    Text("Watched").tag(WatchlistSegment.watched)
                    Text("Not Interested").tag(WatchlistSegment.notInterested)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(.bar)
            }
            .sheet(item: $selectedWatched) { detail in
                CargoTitleDetailView(detail: detail, dismissesAfterSearch: false) { action in
                    switch action {
                    case .searchReleases(let query):
                        watchedReleaseQuery = query
                    case .subscribeSeries(let imdbID, let tmdbID, let title, let year):
                        Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                    }
                }
                .sheet(isPresented: Binding(
                    get: { watchedReleaseQuery != nil },
                    set: { if !$0 { watchedReleaseQuery = nil } }
                )) {
                    if let watchedReleaseQuery {
                        NavigationStack {
                            ScrollView {
                                CargoIMDbLiteChillSearchResultsView(query: watchedReleaseQuery, returnTitle: "Done") {
                                    self.watchedReleaseQuery = nil
                                }
                            }
                            .cargoReleaseSendFailureHost()
                        }
                    }
                }
            }
            .refreshable { await model.refresh() }
            .task { _ = try? await model.refreshWatchlistServices() }
            .navigationTitle("My Watchlist")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        openSettingsHub()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings and Activity")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let nextMode: CargoMediaViewMode = viewMode == .posters ? .list : .posters
                    Button("Show \(nextMode.title)", systemImage: nextMode.symbolName) {
                        viewMode = nextMode
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityValue(viewMode.title)

                    Menu {
                        Picker("Sort by", selection: $sort) {
                            ForEach(CargoWatchlistSort.allCases) { option in Text(option.title).tag(option) }
                        }
                        Picker("Filter", selection: $filter) {
                            ForEach(CargoWatchlistFilter.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        Section {
                            Button("Import from Link", systemImage: "link.badge.plus") {
                                showsListImport = true
                            }
                            .disabled(!model.isConnected)
                            Button("Sync Watchlist", systemImage: "arrow.clockwise") {
                                Task { await model.refreshWatchlist() }
                            }
                        }
                    } label: {
                        Image(systemName: filter == .all ? "ellipsis.circle" : "ellipsis.circle.fill")
                    }
                    .accessibilityLabel("Watchlist Options")
                }
            }
            .sheet(isPresented: $showsListImport) {
                CargoListImportView(service: model.listImportService) { showsListImport = false }
            }
            .sheet(item: $selectedItem) { selected in
                let item = model.snapshot?.watchlist.first { $0.id == selected.id } ?? selected
                CargoTitleDetailView(detail: detail(for: item, status: status(for: item)), dismissesAfterSearch: false) { action in
                    if case .searchReleases = action {
                        showsReleases = true
                    } else if case .subscribeSeries(let imdbID, let tmdbID, let title, let year) = action {
                        Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                    }
                }
                .sheet(isPresented: $showsReleases) {
                    CargoWatchlistReleaseView(item: item, query: releaseQuery(for: item))
                }
            }
            .cargoPlayback($openingPlayback)
            .sheet(item: $directReleaseItem) { item in
                CargoWatchlistReleaseView(item: item, query: releaseQuery(for: item))
            }
            .sheet(item: $selectedSavedBookmark) { selected in
                let bookmark = model.snapshot?.imdbLiteBookmarks.first { $0.id == selected.id } ?? selected
                CargoTitleDetailView(detail: detail(for: bookmark.title), dismissesAfterSearch: false) { action in
                    switch action {
                    case .searchReleases(let query):
                        savedDetailReleaseQuery = query
                    case .subscribeSeries(let imdbID, let tmdbID, let title, let year):
                        Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                    }
                }
                .sheet(isPresented: Binding(
                    get: { savedDetailReleaseQuery != nil },
                    set: { if !$0 { savedDetailReleaseQuery = nil } }
                )) {
                    if let savedDetailReleaseQuery {
                        NavigationStack {
                            ScrollView {
                                CargoIMDbLiteChillSearchResultsView(query: savedDetailReleaseQuery, returnTitle: "Done") {
                                    self.savedDetailReleaseQuery = nil
                                }
                            }
                            .cargoReleaseSendFailureHost()
                        }
                    }
                }
            }
            .sheet(item: $directSavedRelease) { bookmark in
                NavigationStack {
                    ScrollView {
                        CargoIMDbLiteChillSearchResultsView(query: releaseQuery(for: bookmark.title), returnTitle: "Done") {
                            directSavedRelease = nil
                        }
                    }
                    .cargoReleaseSendFailureHost()
                }
            }
        }
    }

    @ViewBuilder
    private var watchedContent: some View {
        titleListContent(
            watchedEntries, mark: .watched, empty: .watched, note: "Watched"
        )
    }

    @ViewBuilder
    private var notInterestedContent: some View {
        titleListContent(
            notInterestedEntries, mark: .notInterested, empty: .notInterested, note: "Not Interested"
        )
    }

    @ViewBuilder
    private func titleListContent(
        _ entries: [CargoPersonalMediaEntry], mark: CargoTitleMark, empty: CargoEmptyList, note: String
    ) -> some View {
        if entries.isEmpty {
            CargoEmptyStateView(empty)
        } else if viewMode == .posters {
            ScrollView {
                CargoPosterGrid {
                    ForEach(entries, id: \.title.key) { entry in
                        Button { selectedWatched = detail(forWatched: entry.title, note: note) } label: {
                            CargoPosterCard(
                                title: entry.title.title,
                                subtitle: entry.title.year.map(String.init),
                                posterURL: entry.title.posterURL,
                                marks: [mark]
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu { listMenu(entry, note: note) }
                    }
                }
                .padding()
            }
        } else {
            List(entries, id: \.title.key) { entry in
                Button { selectedWatched = detail(forWatched: entry.title, note: note) } label: {
                    CargoMediaLine(
                        title: entry.title.title,
                        subtitle: entry.title.year.map(String.init),
                        posterURL: entry.title.posterURL,
                        marks: [mark]
                    )
                }
                .buttonStyle(.plain)
                .contextMenu { listMenu(entry, note: note) }
            }
        }
    }

    @ViewBuilder
    private func listMenu(_ entry: CargoPersonalMediaEntry, note: String) -> some View {
        CargoTitleMenuView(
            title: entry.title,
            handlers: [
                .open: { selectedWatched = detail(forWatched: entry.title, note: note) },
                .get: { watchedReleaseQuery = entry.title.displayTitle }
            ]
        )
    }

    private func detail(forWatched title: CargoPersonalTitle, note: String = "Watched") -> CargoTitleDetail {
        CargoTitleDetail(
            id: "watched-\(title.key ?? title.title)",
            title: title.title,
            subtitle: CargoTitleLine.metadata(noun: title.mediaType.noun, year: title.year),
            posterURL: title.posterURL,
            rating: nil,
            ratingSource: nil,
            overview: nil,
            metadataLine: note,
            action: model.isConnected ? .searchReleases(query: title.displayTitle) : nil,
            subscribeSeries: title.mediaType == .tv
                ? model.seriesSubscribeAction(imdbID: title.imdbID, tmdbID: title.tmdbID, title: title.title, year: title.year)
                : nil,
            episodes: [],
            imdbLiteKey: title.key,
            bookmarkHit: title.watchlistHit
        )
    }

    @ViewBuilder
    private var watchlistContent: some View {
        if viewMode == .posters {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !savedBookmarks.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Saved Titles")
                                .font(.title3.weight(.semibold))
                            CargoPosterGrid {
                                ForEach(savedBookmarks) { bookmark in
                                    Button { selectedSavedBookmark = bookmark } label: {
                                        CargoPosterCard(
                                            title: bookmark.title.title,
                                            subtitle: subtitle(for: bookmark.title),
                                            posterURL: bookmark.title.posterURL,
                                            badge: savedProgress(bookmark).rowBadge?.text,
                                            marks: model.titleMarks(for: bookmark.title.personalTitle,
                                                                    inLibrary: bookmark.title.libraryItemID != nil)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { savedBookmarkMenu(bookmark) }
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Imported IMDb Watchlist")
                            .font(.title3.weight(.semibold))
                        if visibleItems.isEmpty {
                            watchlistEmptyState
                        } else {
                            CargoPosterGrid {
                                ForEach(visibleItems, id: \.item.id) { entry in
                                    Button {
                                        selectedItem = entry.item
                                    } label: {
                                        CargoPosterCard(
                                            title: entry.item.title,
                                            subtitle: subtitle(for: entry.item),
                                            posterURL: entry.item.metadata?.posterURL,
                                            badge: entry.status.rowBadge?.text,
                                            marks: model.titleMarks(for: entry.item.personalTitle,
                                                                    inLibrary: entry.status == .inLibrary)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { watchlistMenu(entry.item) }
                                }
                            }
                        }
                    }
                }
            }
            .padding()
        } else {
            List {
                if !savedBookmarks.isEmpty {
                    Section("Saved Titles") {
                        ForEach(savedBookmarks) { bookmark in
                            Button { selectedSavedBookmark = bookmark } label: {
                                CargoMediaLine(
                                    title: bookmark.title.title,
                                    subtitle: subtitle(for: bookmark.title),
                                    posterURL: bookmark.title.posterURL,
                                    badge: savedProgress(bookmark).rowBadge,
                                    marks: model.titleMarks(for: bookmark.title.personalTitle,
                                                                    inLibrary: bookmark.title.libraryItemID != nil)
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu { savedBookmarkMenu(bookmark) }
                        }
                    }
                }
                Section("Imported IMDb Watchlist") {
                    if visibleItems.isEmpty {
                        watchlistEmptyState
                    } else {
                        ForEach(visibleItems, id: \.item.id) { entry in
                            Button {
                                selectedItem = entry.item
                            } label: {
                                CargoMediaLine(
                                    title: entry.item.title,
                                    subtitle: subtitle(for: entry.item),
                                    posterURL: entry.item.metadata?.posterURL,
                                    badge: entry.status.rowBadge,
                                            marks: model.titleMarks(for: entry.item.personalTitle,
                                                                    inLibrary: entry.status == .inLibrary)
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu { watchlistMenu(entry.item) }
                        }
                    }
                }
            }
        }
    }

    private var watchlistEmptyState: some View {
        CargoEmptyStateView(.watchlist, CargoEmptyContext(isFiltered: filter != .all))
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private func subtitle(for item: CargoRemoteWatchlistItem) -> String {
        CargoWatchlistRowLine.imported(year: item.year, titleType: item.titleType, addedAt: item.addedAt, imdbID: item.id)
    }

    private func subtitle(for hit: CargoIMDbLiteSearchHit) -> String {
        CargoTitleLine.metadata(
            noun: hit.mediaType.noun, year: hit.year,
            extras: [CargoTitleLine.rating(hit.tmdbRating), model.watchlistServiceReport?.statuses[hit.id].map(\.badge)]
        )
    }

    /// The progress the resident serves for every imported row (`CargoRemoteWatchlistItem.progress`).
    private func status(for item: CargoRemoteWatchlistItem) -> CargoWatchlistProgress {
        item.progress ?? .wanted
    }

    private func detail(for item: CargoRemoteWatchlistItem, status progress: CargoWatchlistProgress) -> CargoTitleDetail {
        let status = progress.badge.text
        let canSearch = item.progress == nil || item.progress == .wanted || item.progress == .failed
        let type = item.titleType?.lowercased() ?? ""
        let isSeries = item.metadata?.mediaType == "tv" || type.contains("tv") || type.contains("series")
        return CargoTitleDetail(
            id: "watchlist-\(item.id)",
            title: item.title,
            subtitle: CargoWatchlistRowLine.imported(
                year: item.year, titleType: item.titleType, extras: [model.isConnected ? status : "Last known: \(status)"]
            ),
            posterURL: item.metadata?.posterURL,
            rating: item.metadata?.rating,
            ratingSource: item.metadata == nil ? nil : "TMDB",
            overview: item.metadata?.overview,
            metadataLine: item.metadata?.episodeCounts.isEmpty == false ? "TMDB metadata available" : nil,
            action: model.isConnected && canSearch ? .searchReleases(query: releaseQuery(for: item)) : nil,
            subscribeSeries: isSeries
                ? model.seriesSubscribeAction(imdbID: item.id, tmdbID: item.metadata?.tmdbID, title: item.title, year: item.year)
                : nil,
            episodes: [],
            imdbLiteKey: item.id
        )
    }

    private func detail(for hit: CargoIMDbLiteSearchHit) -> CargoTitleDetail {
        let query = releaseQuery(for: hit)
        return CargoTitleDetail(
            id: hit.id,
            title: hit.title,
            subtitle: subtitle(for: hit),
            posterURL: hit.posterURL,
            rating: hit.tmdbRating,
            ratingSource: hit.tmdbRating == nil ? nil : "TMDB",
            overview: hit.overview,
            metadataLine: hit.libraryItemID != nil ? CargoPipelineStep.inLibrary.label.text : CargoStatusLabel.onWatchlist.text,
            action: model.isConnected ? .searchReleases(query: query) : nil,
            subscribeSeries: hit.mediaType == .tv
                ? model.seriesSubscribeAction(imdbID: hit.imdbID, tmdbID: hit.tmdbID, title: hit.title, year: hit.year)
                : nil,
            episodes: [],
            imdbLiteKey: hit.id,
            bookmarkHit: hit
        )
    }

    private func releaseQuery(for item: CargoRemoteWatchlistItem) -> String {
        CargoReleaseRanking.query(title: item.title, year: item.year)
    }

    private func releaseQuery(for hit: CargoIMDbLiteSearchHit) -> String {
        CargoReleaseRanking.query(title: hit.title, year: hit.year)
    }

    @ViewBuilder private func savedBookmarkMenu(_ bookmark: CargoIMDbLiteBookmark) -> some View {
        let libraryItem = bookmark.title.libraryItemID.flatMap { id in model.snapshot?.library.first { $0.id == id } }
        CargoTitleMenuView(
            title: bookmark.title.personalTitle, hit: bookmark.title,
            handlers: [
                .open: { selectedSavedBookmark = bookmark },
                .get: { directSavedRelease = bookmark }
            ],
            custom: libraryItem.map { item in
                [.play: AnyView(CargoPlayMenuItem(item: item, busy: openingPlayback != nil) { openingPlayback = $0 })]
            } ?? [:]
        )
    }

    @ViewBuilder private func watchlistMenu(_ item: CargoRemoteWatchlistItem) -> some View {
        CargoTitleMenuView(
            title: item.personalTitle,
            handlers: [
                .open: { selectedItem = item },
                .get: { directReleaseItem = item }
            ],
            custom: model.libraryMatch(for: releaseQuery(for: item)).map { library in
                [.play: AnyView(CargoPlayMenuItem(item: library, busy: openingPlayback != nil) { openingPlayback = $0 })]
            } ?? [:],
            follow: item.personalTitle.mediaType == .tv ? model.seriesSubscribeAction(
                imdbID: item.id, tmdbID: item.metadata?.tmdbID, title: item.title, year: item.year
            ) : nil
        )
    }
}

private struct CargoWatchlistReleaseView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var results: [CargoRemoteSearchResult]?
    @State private var found = 0
    @State private var error: String?
    @State private var submission: (releaseID: String, requestID: UUID)?
    @State private var isSubmitting = false
    @State private var sentID: String?
    @State private var selectedDetail: CargoTitleDetail?
    @State private var releaseFilter = CargoReleaseFilter.all
    @State private var releaseSort = CargoReleaseSort.best

    let item: CargoRemoteWatchlistItem
    let query: String

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    ContentUnavailableView {
                        Label(CargoErrorCopy.chillSearchFailed, systemImage: "magnifyingglass")
                    } description: {
                        Text(error)
                    } actions: {
                        Button(CargoErrorCopy.retry) { Task { await search() } }
                    }
                }
                if let results {
                    if results.isEmpty && error == nil {
                        let empty = CargoEmptyState.releases(query: query, found: found, better: nil)
                        ContentUnavailableView(empty.title, systemImage: empty.symbol, description: Text(empty.detail ?? ""))
                    }
                    ForEach(CargoReleaseListMenu.shown(results, filter: releaseFilter, sort: releaseSort)) { release in
                        CargoReleaseRowView(release: release, state: sendState(release)) { send(release) }
                        .padding(.vertical, 4)
                        .contextMenu {
                            Button("View Details", systemImage: "info.circle") { selectedDetail = releaseDetails(release) }
                            Button(CargoTitleMenu.get.title, systemImage: CargoTitleMenu.get.symbolName) { send(release) }
                                .disabled(!sendState(release).canSend)
                            CargoCopyAction(title: "Copy Link", value: release.link)
                        }
                    }
                } else {
                    ProgressView("Searching Chill…")
                }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.disabled(isSubmitting)
                }
                if let results, !results.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        CargoReleaseListMenu(
                            available: CargoReleaseListMenu.filters(for: results), filter: $releaseFilter, sort: $releaseSort
                        )
                    }
                }
            }
            .interactiveDismissDisabled(isSubmitting)
            .refreshable { await search() }
            .task { await search() }
            .cargoReleaseSendFailureHost()
            .sheet(item: $selectedDetail) { detail in CargoTitleDetailView(detail: detail) { _ in } }
        }
    }

    /// Get, Getting…, Sent: the shared send state (`CargoReleaseSendState`). After a failed send only the
    /// same release can go again, with the same request ID.
    private func sendState(_ release: CargoRemoteSearchResult) -> CargoReleaseSendState {
        CargoReleaseSendState.state(
            releaseID: release.id, link: release.link,
            sendingID: isSubmitting ? submission?.releaseID : nil, sentID: sentID,
            canSend: model.isConnected && (submission == nil || submission?.releaseID == release.id)
        )
    }

    /// Get sends at once, with no dialog. The button shows Getting… and then Sent.
    private func send(_ release: CargoRemoteSearchResult) {
        guard sendState(release).canSend else { return }
        Task { await submit(release) }
    }

    private func search() async {
        guard !isSubmitting else { return }
        do {
            let search = try await model.releaseSearch(query: query)
            found = search.found
            results = search.releases.filter { $0.imdbID == nil || $0.imdbID == "" || $0.imdbID == item.id }
            error = nil
        } catch {
            if results == nil { results = [] }
            self.error = CargoErrorCopy.reason(error, residentName: model.residentDisplayName)
        }
    }

    private func submit(_ release: CargoRemoteSearchResult) async {
        guard !isSubmitting else { return }
        let requestID = submission?.requestID ?? UUID()
        submission = (release.id, requestID)
        isSubmitting = true
        model.showReleaseSendFailure(nil)
        defer { isSubmitting = false }
        do {
            try await model.submitWatchlistRelease(release, imdbID: item.id, requestID: requestID)
            sentID = release.id
            try? await Task.sleep(for: .milliseconds(600))
            dismiss()
        } catch {
            model.showReleaseSendFailure(error)
            await model.refresh()
        }
    }
}

struct CargoInboxView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.inbox") private var sort: CargoListSort = .newest

    private var jobs: [CargoRemoteSyncJob] {
        (model.snapshot?.syncJobs ?? []).filter { !model.undoQueue.hides(.inboxFile($0.id.uuidString)) }
    }

    /// Files in the Inbox that no job covers, such as a file an extension put there (ADR 0004).
    private var otherFiles: [CargoRemoteInboxItem] {
        (model.snapshot?.inboxItems ?? []).filter { $0.jobID == nil && !model.undoQueue.hides(.inboxFile($0.id)) }
    }

    var body: some View {
        List {
            ForEach(sort.ordered(jobs, date: { $0.updatedAt }, title: { $0.displayName ?? $0.name })) { job in
                // A remote client has no destination: the wire carries no path.
                let line = CargoInboxRowPresentation.job(
                    destination: nil, errorMessage: job.errorMessage, badge: job.status.badge
                )
                VStack(alignment: .leading, spacing: 4) {
                    CargoMediaLine(
                        title: job.displayName ?? model.displayTitle(for: job.name),
                        subtitle: nil,
                        details: line.lines,
                        posterURL: job.posterURL ?? model.posterURL(for: job.name),
                        badge: line.badge,
                        progress: [.queued, .downloading, .importing].contains(job.status) ? job.progress : nil,
                        error: line.error
                    )
                    if job.status == .needsReview {
                        if let replacement = replacement(for: job) {
                            Text(replacement.line).font(.caption).foregroundStyle(.secondary)
                            replaceButton(replacement.item, hidingKey: job.id.uuidString)
                        }
                        Button("Organize") {
                            Task { await model.execute(.organizeLocalJob(id: job.id)) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .contextMenu {
                    if job.status == .needsReview {
                        if let replacement = replacement(for: job) {
                            replaceButton(replacement.item, hidingKey: job.id.uuidString, isMenu: true)
                        }
                        Button("Organize", systemImage: "folder") {
                            Task { await model.execute(.organizeLocalJob(id: job.id)) }
                        }
                        .disabled(!model.isConnected)
                    }
                    if let item = model.libraryMatch(for: job.name) {
                        Button("Reveal in Library", systemImage: "film.stack") { model.requestedLibraryItem = item }
                    }
                    CargoCopyAction(title: "Copy Name", value: job.displayName ?? model.displayTitle(for: job.name))
                    if job.status == .needsReview {
                        Divider()
                        skipButton(job)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if job.status == .needsReview { skipButton(job) }
                }
            }
            if !otherFiles.isEmpty {
                Section("Other Files") {
                    ForEach(otherFiles) { item in
                        let line = CargoInboxRowPresentation.waiting(
                            destination: nil, canOrganize: item.canOrganize, reason: nil, isTracked: item.jobID != nil
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CargoNeutralizer.shown(item.title))
                            ForEach(line.lines, id: \.self) { text in
                                Text(text).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(line.badge.text)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(line.badge.tone.color)
                            Text(item.name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let replaces = item.replaces {
                                Text(replaces.line).font(.caption).foregroundStyle(.secondary)
                                replaceButton(item, hidingKey: item.id)
                            }
                            if item.canOrganize {
                                Button("Organize") {
                                    Task { await model.execute(.organizeInboxItem(id: item.id)) }
                                }
                                .buttonStyle(.bordered)
                                .disabled(!model.isConnected)
                            }
                        }
                        .contextMenu {
                            if item.replaces != nil {
                                replaceButton(item, hidingKey: item.id, isMenu: true)
                            }
                            if item.canOrganize {
                                Button("Organize", systemImage: "folder") {
                                    Task { await model.execute(.organizeInboxItem(id: item.id)) }
                                }
                                .disabled(!model.isConnected)
                            }
                            CargoCopyAction(title: "Copy Name", value: item.name)
                            Divider()
                            skipButton(item)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) { skipButton(item) }
                    }
                }
            }
        }
            .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
            .refreshable { await model.refresh() }
            .navigationTitle("Inbox")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { CargoSortMenu(selection: $sort) } }
    }

    /// The Inbox file of a waiting job, when it is a better release of a movie in the Library.
    private func replacement(for job: CargoRemoteSyncJob) -> (item: CargoRemoteInboxItem, line: String)? {
        guard let item = model.snapshot?.inboxItems?.first(where: { $0.jobID == job.id }),
              let replaces = item.replaces else { return nil }
        return (item, replaces.line)
    }

    /// Replace waits the undo delay, then the resident puts the old file in the macOS Trash and organizes
    /// this one in its place.
    @ViewBuilder
    private func replaceButton(_ item: CargoRemoteInboxItem, hidingKey: String, isMenu: Bool = false) -> some View {
        let action = {
            model.executeWithUndo(
                .inboxFile(hidingKey), command: .replaceInboxItem(id: item.id), message: "Replacing \(item.title)…"
            )
        }
        if isMenu {
            Button("Replace", systemImage: "arrow.triangle.2.circlepath", action: action)
                .disabled(!model.isConnected)
        } else {
            Button("Replace", action: action)
                .buttonStyle(.borderedProminent)
                .disabled(!model.isConnected)
        }
    }

    /// Skip for a file with no job: the resident resolves the ID to the file and moves it to the Trash.
    private func skipButton(_ item: CargoRemoteInboxItem) -> some View {
        Button("Skip", systemImage: "trash", role: .destructive) {
            model.executeWithUndo(.inboxFile(item.id), command: .skipInboxItem(id: item.id))
        }
        .disabled(!model.isConnected)
    }

    /// Skip moves the file to the Trash on the resident Mac, after the undo delay.
    private func skipButton(_ job: CargoRemoteSyncJob) -> some View {
        Button("Skip", systemImage: "trash", role: .destructive) {
            model.executeWithUndo(.inboxFile(job.id.uuidString), command: .skipInboxJob(id: job.id))
        }
        .disabled(!model.isConnected)
    }
}

struct CargoSettingsView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage(CargoPlaybackSubtitlePreference.storageKey) private var subtitlePreferenceValue = CargoPlaybackSubtitlePreference.system.storageValue
    @AppStorage(CargoSkipMode.introStorageKey) private var skipIntro = CargoSkipMode.button
    @AppStorage(CargoSkipMode.creditsStorageKey) private var skipCredits = CargoSkipMode.button
    @AppStorage(CargoNeutralizer.defaultsKey) private var neutralizer = false
    @State private var watchlistURL = ""

    var body: some View {
        Form {
            Section("Resident") {
                Label(model.connectionState.label, systemImage: "network")
                LabeledContent("Address", value: model.residentAddress)
                if let snapshot = model.snapshot {
                    LabeledContent("Updated", value: snapshot.lastUpdated.formatted(date: .abbreviated, time: .shortened))
                }
                NavigationLink {
                    CargoServicesView()
                } label: {
                    LabeledContent("My Services", value: "")
                }
                NavigationLink {
                    CargoDevicesView()
                } label: {
                    LabeledContent("Devices", value: model.deviceList.isEmpty ? "" : "\(model.deviceList.filter(\.isOnline).count) online")
                }
                NavigationLink("Connection Diagnostics") { CargoConnectionDiagnosticsView() }
                if model.isConnected {
                    Button("Refresh") { Task { await model.refresh() } }
                    Button("Disconnect", role: .destructive) { Task { await model.disconnectByUser() } }
                } else {
                    Button("Reconnect") { Task { await model.retrySavedConnection() } }
                        .disabled(model.connectionState == .connecting)
                }
                if let lastError = model.lastError {
                    Text(lastError).foregroundStyle(.secondary)
                }
            }
            Section {
                Button("Scan Screen Code", systemImage: "qrcode.viewfinder") {
                    model.showScreenScanner = true
                }
                .disabled(!model.isConnected)
            } header: {
                Text("Screens")
            } footer: {
                Text("An Apple TV that shows a QR code can join through this iPhone.")
            }
            Section("This Device") {
                Toggle("Hide Titles and Posters", isOn: $neutralizer)
                Picker(
                    "Start in",
                    selection: Binding(
                        get: { model.startTab },
                        set: { model.setStartTab($0) }
                    )
                ) {
                    ForEach(CargoNavigationDestination.compactAll) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                TextField("https://www.imdb.com/user/…/watchlist/", text: $watchlistURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("Save Watchlist and Refresh") {
                    model.setWatchlistURL(watchlistURL)
                    Task { await model.updatePersonalWatchlist() }
                }
                Text("Leave the watchlist blank to use the resident watchlist. A personal IMDb list applies only to this device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let snapshot = model.snapshot, !snapshot.watchlistStatus.isEmpty {
                    Text(snapshot.watchlistStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Picker(
                    "Default Screen",
                    selection: Binding(
                        get: { model.defaultScreenID },
                        set: { id in
                            model.setDefaultScreen(model.playTargets.first { $0.target == id.map(CargoPlayTarget.screen) })
                        }
                    )
                ) {
                    Text("Automatic").tag(UUID?.none)
                    ForEach(model.playTargets.filter { $0.target != .thisDevice }) { screen in
                        if case .screen(let id) = screen.target { Text(screen.name).tag(UUID?.some(id)) }
                    }
                }
            } header: {
                Text("Play")
            } footer: {
                Text("The Play menu lists this screen first, even while it sleeps. Automatic lists the last screen you played on first.")
            }
            Section {
                Picker("Subtitles", selection: $subtitlePreferenceValue) {
                    Text("System").tag(CargoPlaybackSubtitlePreference.system.storageValue)
                    Text("Off").tag(CargoPlaybackSubtitlePreference.off.storageValue)
                    if case .language(let code) = CargoPlaybackSubtitlePreference(storageValue: subtitlePreferenceValue) {
                        Text(Locale.current.localizedString(forLanguageCode: code) ?? code).tag(subtitlePreferenceValue)
                    }
                }
            } header: {
                Text("Subtitles")
            } footer: {
                Text("Applies to playback on this iPhone. Pick a language in the player to set one.")
            }
            if model.isYouTubeReady {
                Section {
                    NavigationLink("YouTube Discover Seeds") { CargoYouTubeSeedsView() }
                } footer: {
                    Text("Topics, channels and playlists that Cargo adds to the Discover mix.")
                }
            }
            Section {
                Picker("Skip Intro", selection: $skipIntro) {
                    ForEach(CargoSkipMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Skip Credits", selection: $skipCredits) {
                    ForEach(CargoSkipMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text("Button shows a button for the length of an intro, recap, preview or the credits. Auto skips it and shows a short notice. Applies to playback on this iPhone.")
            }
            if let libraryDisk = model.snapshot?.libraryDisk {
                Section("Library disk") {
                    CargoLibraryDiskView(disk: libraryDisk)
                }
            }
            if let disk = model.snapshot?.disk {
                Section("Put.io storage") {
                    CargoDiskStatusView(disk: disk)
                }
            }
            Section("About") {
                LabeledContent("Version", value: CargoAppInfo.version)
                LabeledContent("Build", value: CargoAppInfo.build)
                LabeledContent("Commit", value: CargoAppInfo.commit)
            }
        }
        .navigationTitle("Settings")
        .onAppear { watchlistURL = model.watchlistURL }
    }
}

/// Who is connected to the resident: Macs, iPhones and Apple TVs.
struct CargoDevicesView: View {
    @Environment(CargoClientModel.self) private var model

    var body: some View {
        List {
            let items = model.deviceList
            if items.isEmpty {
                CargoEmptyStateView(.devices, CargoEmptyContext(isRemote: true, residentName: model.residentDisplayName))
            }
            ForEach(items) { item in
                CargoDeviceRow(item: item)
            }
        }
        .refreshable { await model.refreshPresence() }
        .task {
            while !Task.isCancelled {
                await model.refreshPresence()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct CargoSubscriptionsView: View {
    @Environment(CargoClientModel.self) private var model
    // UserDefaults key, not rendered. Renaming it would reset the saved sort.
    @AppStorage("cargo.sort.subscriptions") private var sort: CargoListSort = .newest // cargo-lint:allow retired-term
    @AppStorage("cargo.following.filter") private var filter: CargoFollowingFilter = .all
    @State private var refreshingSchedule = false
    @State private var seasonTarget: CargoRemoteSubscription?
    @State private var seasonText = ""
    @State private var profileTarget: CargoRemoteSubscription?
    @State private var selectedSeries: CargoTitleDetail?
    @State private var seriesReleaseQuery: String?
    @State private var addingSeries = false

    var body: some View {
        List {
            let subscriptions = sort.ordered(model.snapshot?.subscriptions ?? [], date: { $0.createdAt }, title: { $0.displayTitle })
                .filter { !model.undoQueue.hides(.subscription($0.id)) }
            if filter == .calendar {
                // The days and rows come from `CargoFollowingCalendar`, as on the Mac.
                let days = CargoFollowingCalendar.days(
                    episodes: model.snapshot?.upcomingEpisodes, schedule: model.snapshot?.subscriptionSchedule ?? [],
                    subscriptions: subscriptions, isConnected: model.isConnected
                )
                let byID = Dictionary(subscriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                ForEach(days) { day in
                    Section(day.title) {
                        ForEach(day.rows) { row in
                            if let subscription = byID[row.entry.subscriptionID] {
                                calendarRow(row, subscription: subscription)
                            }
                        }
                    }
                }
                if model.snapshot != nil, days.isEmpty {
                    if subscriptions.isEmpty {
                        CargoEmptyStateView(.following)
                    } else {
                        CargoEmptyStateView(.followingCalendar)
                    }
                }
            } else {
                // The sections and the filter come from `CargoFollowingList`, as on the Mac.
                let sections = CargoFollowingList.sections(
                    subscriptions: subscriptions, schedule: model.snapshot?.subscriptionSchedule ?? [], filter: filter
                )
                ForEach(sections) { section in
                    Section(section.section.title) {
                        ForEach(section.rows) { row in
                            managedSubscriptionRow(row.subscription, schedule: row.schedule)
                        }
                    }
                }
                if model.snapshot != nil, sections.isEmpty {
                    CargoEmptyStateView(.following, CargoEmptyContext(isFiltered: !subscriptions.isEmpty))
                }
            }
        }
            .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
            .refreshable { await refreshSchedule() }
            .task(id: model.isConnected) { await model.fillMissingSubscriptionSchedules() }
            .navigationTitle("Following")
            .alert(
                "Get Season",
                isPresented: Binding(get: { seasonTarget != nil }, set: { if !$0 { seasonTarget = nil } }),
                presenting: seasonTarget
            ) { subscription in
                TextField("Season number", text: $seasonText)
                    .keyboardType(.numberPad)
                Button("Get Season") {
                    if let season = Int(seasonText.trimmingCharacters(in: .whitespaces)), season > 0 {
                        Task { await model.execute(.getSeason(subscriptionID: subscription.id, season: season)) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Cargo sends each aired episode of this season that it does not have. It picks one release per episode.")
            }
            .sheet(item: $profileTarget) { subscription in
                CargoSubscriptionProfileSheet(
                    subscription: subscription,
                    globalProfile: model.snapshot?.qualityProfile ?? CargoRemoteQualityProfile()
                ) { profile in
                    Task { await model.execute(.setSubscriptionQuality(id: subscription.id, profile: profile)) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Filter", selection: $filter) {
                            ForEach(CargoFollowingFilter.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: filter == .calendar ? "calendar" : filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .accessibilityLabel("Filter")
                    .accessibilityValue(filter.title)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    CargoSortMenu(selection: $sort)
                    Button {
                        addingSeries = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Series")
                    Button {
                        Task { await checkNow(nil) }
                    } label: {
                        if refreshingSchedule { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(!model.isConnected || refreshingSchedule)
                    .accessibilityLabel("Check now")
                }
            }
            .sheet(isPresented: $addingSeries) { CargoAddSeriesPickerView() }
            .sheet(item: $selectedSeries) { detail in
                CargoTitleDetailView(detail: detail, dismissesAfterSearch: false) { action in
                    switch action {
                    case .searchReleases(let query):
                        seriesReleaseQuery = query
                    default:
                        break
                    }
                }
                .sheet(isPresented: Binding(
                    get: { seriesReleaseQuery != nil },
                    set: { if !$0 { seriesReleaseQuery = nil } }
                )) {
                    if let seriesReleaseQuery {
                        NavigationStack {
                            ScrollView {
                                CargoIMDbLiteChillSearchResultsView(query: seriesReleaseQuery, returnTitle: "Done") {
                                    self.seriesReleaseQuery = nil
                                }
                            }
                            .cargoReleaseSendFailureHost()
                        }
                    }
                }
            }
    }

    private func refreshSchedule() async {
        guard model.isConnected, !refreshingSchedule else { return }
        refreshingSchedule = true
        defer { refreshingSchedule = false }
        await model.execute(.refreshSubscriptionSchedule())
    }

    /// Check Now: the resident reads the schedule and sends each aired episode that is due.
    /// A nil ID checks every followed series.
    private func checkNow(_ id: UUID?) async {
        guard model.isConnected, !refreshingSchedule else { return }
        refreshingSchedule = true
        defer { refreshingSchedule = false }
        await model.execute(.checkSubscriptions(id: id))
    }

    private func managedSubscriptionRow(_ subscription: CargoRemoteSubscription, schedule: CargoRemoteSubscriptionSchedule?) -> some View {
        subscriptionRow(subscription, schedule: schedule)
            .contextMenu { subscriptionMenu(subscription) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                unsubscribe(subscription)
                pauseOrResume(subscription)
            }
    }

    /// One episode of the calendar. It opens the series and has the same menu as the series row.
    private func calendarRow(_ row: CargoFollowingCalendarRow, subscription: CargoRemoteSubscription) -> some View {
        Button { openSeries(subscription) } label: {
            CargoFollowingCalendarEpisodeRow(row: row)
        }
        .buttonStyle(.plain)
        .contextMenu { subscriptionMenu(subscription) }
    }

    @ViewBuilder private func subscriptionRow(_ subscription: CargoRemoteSubscription, schedule: CargoRemoteSubscriptionSchedule?) -> some View {
        if case .series = subscription.kind {
            Button { openSeries(subscription) } label: {
                if let schedule {
                    CargoSubscriptionScheduleRow(entry: schedule, isConnected: model.isConnected)
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        CargoPosterImage(urlString: nil).frame(width: 54)
                        CargoSubscriptionRow(subscription: subscription, ledger: model.snapshot?.episodeLedger ?? [])
                    }
                }
            }
            .buttonStyle(.plain)
        } else {
            CargoSubscriptionRow(subscription: subscription, ledger: model.snapshot?.episodeLedger ?? [])
        }
    }

    private func openSeries(_ subscription: CargoRemoteSubscription) {
        guard case .series(let imdbID, let tmdbID, let title, let year) = subscription.kind else { return }
        let poster = model.snapshot?.subscriptionSchedule.first { $0.subscriptionID == subscription.id }?.posterURL
        openSeries(id: subscription.id, title: title, year: year, imdbID: imdbID, tmdbID: tmdbID, posterURL: poster)
    }

    private func openSeries(id: UUID, title: String, year: Int?, imdbID: String, tmdbID: Int, posterURL: String?) {
        let key = tmdbID > 0 ? "tmdb:tv:\(tmdbID)" : imdbID
        let query = CargoReleaseRanking.query(title: title, year: year)
        selectedSeries = CargoTitleDetail(
            id: id.uuidString, title: title,
            subtitle: CargoTitleLine.metadata(noun: CargoIMDbLiteMediaType.tv.noun, year: year),
            posterURL: posterURL, rating: nil, overview: nil, metadataLine: nil,
            action: model.isConnected ? .searchReleases(query: query) : nil,
            subscribeSeries: nil, episodes: [], imdbLiteKey: key
        )
    }

    @ViewBuilder private func subscriptionMenu(_ subscription: CargoRemoteSubscription) -> some View {
        pauseOrResume(subscription)
        switch subscription.kind {
        case .series:
            Button(CargoTitleMenu.open.title, systemImage: CargoTitleMenu.open.symbolName) { openSeries(subscription) }
            if !subscription.paused {
                Button("Check Now", systemImage: "arrow.clockwise") { Task { await checkNow(subscription.id) } }
                    .disabled(!model.isConnected || refreshingSchedule)
                Button("Get Season", systemImage: "square.stack") {
                    seasonText = ""
                    seasonTarget = subscription
                }
                .disabled(!model.isConnected)
            }
            Button("Edit Profile", systemImage: "slider.horizontal.3") { profileTarget = subscription }
                .disabled(!model.isConnected)
        case .feed(let url, _, _, _):
            CargoCopyAction(title: "Copy Feed URL", value: url)
        }
        unsubscribe(subscription)
    }

    private func pauseOrResume(_ subscription: CargoRemoteSubscription) -> some View {
        Button(subscription.paused ? "Resume" : "Pause", systemImage: subscription.paused ? "play" : "pause") {
            Task { await model.execute(.setSubscriptionPaused(id: subscription.id, paused: !subscription.paused)) }
        }
        .disabled(!model.isConnected)
    }

    private func unsubscribe(_ subscription: CargoRemoteSubscription) -> some View {
        Button("Unfollow", systemImage: "minus.circle", role: .destructive) {
            model.executeWithUndo(.subscription(subscription.id), command: .removeSubscription(id: subscription.id))
        }
        .disabled(!model.isConnected)
    }
}

private struct CargoSubscriptionProfileSheet: View {
    let subscription: CargoRemoteSubscription
    let globalProfile: CargoRemoteQualityProfile
    let save: (CargoRemoteQualityProfile?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var useDefault = true
    @State private var resolution = ""
    @State private var maxGB = ""
    @State private var codec = ""
    @State private var pool = ""

    private var parsed: CargoRemoteQualityProfile? {
        let trimmedResolution = resolution.trimmingCharacters(in: .whitespaces)
        guard !trimmedResolution.isEmpty,
              let gb = Double(maxGB.trimmingCharacters(in: .whitespaces)), gb >= 0, gb.isFinite,
              let poolSize = Int(pool.trimmingCharacters(in: .whitespaces)), poolSize >= 1 else { return nil }
        let trimmedCodec = codec.trimmingCharacters(in: .whitespaces)
        return CargoRemoteQualityProfile(
            preferredResolution: trimmedResolution,
            maxSizeBytes: Int64((gb * 1_000_000_000).rounded()),
            preferredCodec: trimmedCodec.isEmpty ? nil : trimmedCodec,
            topSeedersPoolSize: poolSize
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use the default profile", isOn: $useDefault)
                }
                if !useDefault {
                    Section("Profile") {
                        TextField("Resolution, for example 1080p", text: $resolution)
                            .textInputAutocapitalization(.never)
                        TextField("Size cap per episode in GB, 0 for none", text: $maxGB)
                            .keyboardType(.decimalPad)
                        TextField("Codec, for example x265 (optional)", text: $codec)
                            .textInputAutocapitalization(.never)
                        TextField("Seeder pool size", text: $pool)
                            .keyboardType(.numberPad)
                    }
                }
            }
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(useDefault ? nil : parsed)
                        dismiss()
                    }
                    .disabled(!useDefault && parsed == nil)
                }
            }
            .onAppear {
                let current = subscription.quality ?? globalProfile
                useDefault = subscription.quality == nil
                resolution = current.preferredResolution
                maxGB = String(format: "%g", Double(current.maxSizeBytes) / 1_000_000_000)
                codec = current.preferredCodec ?? ""
                pool = String(current.topSeedersPoolSize)
            }
        }
        .presentationDetents([.medium])
    }
}

/// A Following row with a schedule entry. The lines and the badge come from `CargoScheduleRowPresentation`.
private struct CargoSubscriptionScheduleRow: View {
    let entry: CargoRemoteSubscriptionSchedule
    let isConnected: Bool

    var body: some View {
        let row = CargoScheduleRowPresentation(entry, isConnected: isConnected)
        HStack(alignment: .top, spacing: 12) {
            CargoPosterImage(urlString: entry.posterURL)
                .frame(width: 54)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(CargoNeutralizer.shown(row.title))
                        .font(.headline)
                    Spacer(minLength: 8)
                    Text(row.badge.text)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(row.badge.tone.color)
                }
                Text(row.episodeLine)
                    .font(.subheadline)
                    .foregroundStyle(row.hasEpisode ? .primary : .secondary)
                Text(row.airDateLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(row.freshness.text)
                    .font(.caption2)
                    .foregroundStyle(row.freshness.isStale ? .orange : Color.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

/// One episode of the Following calendar. The day is the section, so the row shows no date.
private struct CargoFollowingCalendarEpisodeRow: View {
    let row: CargoFollowingCalendarRow

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            CargoPosterImage(urlString: row.entry.posterURL)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(CargoNeutralizer.shown(row.presentation.title))
                        .font(.headline)
                    Spacer(minLength: 8)
                    Text(row.presentation.badge.text)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(row.presentation.badge.tone.color)
                }
                Text(row.presentation.episodeLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// A Following row without a schedule entry. The lines and the badge come from `CargoSubscriptionRowPresentation`.
private struct CargoSubscriptionRow: View {
    let subscription: CargoRemoteSubscription
    let ledger: [CargoRemoteEpisodeLedgerEntry]

    var body: some View {
        let row = CargoSubscriptionRowPresentation(subscription, ledger: ledger)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(CargoNeutralizer.shown(row.title))
                    .font(.headline)
                Spacer()
                Text(row.badge.text)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(row.badge.tone.color)
            }
            Text(row.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(row.checked.text)
                .font(.caption2)
                .foregroundStyle(row.checked.isStale ? .orange : Color.secondary)
            if let error = row.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 3)
    }
}

/// Viewing is the plain log. Diary adds the Rewatch mark and the note. Year is the review (#405).
private enum CargoHistoryMode: String, CaseIterable, Identifiable {
    case viewing = "Viewing"
    case diary = "Diary"
    case year = "Year"
    case activity = "Activity"

    var id: Self { self }
}

private struct CargoDiaryRow: Identifiable {
    let entry: CargoDiaryEntry
    let event: CargoViewingEvent
    var id: UUID { entry.id }
}

struct CargoHistoryView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.history") private var sort: CargoListSort = .newest
    @State private var mode = CargoHistoryMode.viewing
    @State private var query = ""
    @State private var selectedTitle: CargoTitleDetail?
    @State private var datingEvent: CargoViewingEvent?
    /// The diary shows one year, or all of them when nil.
    @State private var diaryYear: Int?
    @State private var reviewYear = CargoViewingDiary.year(of: Date(), calendar: .current)
    @State private var review: CargoYearInReview?
    @State private var reviewFailure: String?
    @State private var noteTarget: CargoViewingEvent?
    @State private var noteText = ""
    @State private var showNote = false

    private var catalog: CargoPersonalCatalog { model.snapshot?.personalCatalog ?? CargoPersonalCatalog() }
    private var years: [Int] { CargoDiaryPresentation.years(in: catalog) }

    private var views: [CargoViewingEvent] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let events = model.snapshot?.personalCatalog.viewingHistory ?? []
        return sort.ordered(events.filter {
            !model.undoQueue.hides(.viewingEntry($0.id))
                && (text.isEmpty || $0.title.title.localizedCaseInsensitiveContains(text)
                    || $0.episode?.label.localizedCaseInsensitiveContains(text) == true)
        }, date: { $0.watchedAt }, title: { $0.title.title })
    }

    /// The diary rules give the rows newest first. The search and the undo queue only hide rows.
    private var diaryRows: [CargoDiaryRow] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let events = Dictionary(catalog.viewingHistory.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return CargoViewingDiary.entries(catalog, year: diaryYear).compactMap { entry in
            guard let event = events[entry.id], !model.undoQueue.hides(.viewingEntry(entry.id)) else { return nil }
            guard text.isEmpty || entry.title.localizedCaseInsensitiveContains(text)
                    || entry.note?.localizedCaseInsensitiveContains(text) == true
                    || event.episode?.label.localizedCaseInsensitiveContains(text) == true else { return nil }
            return CargoDiaryRow(entry: entry, event: event)
        }
    }

    var body: some View {
        List {
            Picker("History Type", selection: $mode) {
                ForEach(CargoHistoryMode.allCases) { kind in Text(kind.rawValue).tag(kind) }
            }
            .pickerStyle(.segmented)

            switch mode {
            case .viewing:
                if views.isEmpty {
                    CargoEmptyStateView(.history)
                }
                ForEach(views) { event in viewingRow(event) }
            case .diary:
                diarySection
            case .year:
                yearSection
            case .activity:
                ForEach(sort.ordered(model.snapshot?.history ?? [], date: { $0.date }, title: { $0.title })) { entry in
                    let line = CargoHistoryRowPresentation(
                        title: entry.title, detail: entry.detail, date: entry.date, kind: entry.kind
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(CargoNeutralizer.shown(entry.title)).font(.headline)
                            .foregroundStyle(line.titleTone?.color ?? .primary)
                        Text("\(Text(line.date, style: .relative))\(line.detail.isEmpty ? "" : CargoTitleLine.separator + line.detail)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        if let badge = line.badge {
                            Text(badge.text)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(badge.tone.color)
                        }
                    }
                    .padding(.vertical, 3)
                    .contextMenu { CargoCopyAction(title: "Copy Entry", value: line.copyText) }
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
        .modifier(CargoHistorySearch(isActive: mode == .viewing || mode == .diary, query: $query))
        .refreshable { await model.refresh() }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if mode == .viewing || mode == .activity {
                    CargoSortMenu(selection: $sort)
                } else if mode == .diary || mode == .year {
                    exportMenu
                }
            }
        }
        .sheet(item: $selectedTitle) { title in
            CargoTitleDetailView(detail: title) { _ in }
        }
        .sheet(item: $datingEvent) { event in
            CargoViewingDateSheet(event: event)
        }
        .alert("Note", isPresented: $showNote) {
            TextField("Your note", text: $noteText)
            Button("Save") {
                guard let event = noteTarget else { return }
                let note = CargoViewingDiary.normalizedNote(noteText)
                Task { await model.execute(.editPersonalCatalog(.setViewingNote(title: event.title, note: note))) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("One short line. It shows on every watch of \(noteTarget?.title.displayTitle ?? "this title").")
        }
        .task(id: reviewKey) { await loadReview() }
    }

    // MARK: Diary and Year in Review (#405)

    @ViewBuilder
    private var diarySection: some View {
        Picker("Year", selection: $diaryYear) {
            Text("All Time").tag(Int?.none)
            ForEach(years, id: \.self) { year in Text(String(year)).tag(Int?.some(year)) }
        }
        .pickerStyle(.menu)
        let rows = diaryRows
        if rows.isEmpty {
            CargoEmptyStateView(.diary)
        }
        ForEach(rows) { row in diaryRow(row.entry, row.event) }
    }

    private func diaryRow(_ entry: CargoDiaryEntry, _ event: CargoViewingEvent) -> some View {
        Button {
            selectedTitle = CargoTitleDetail(
                id: event.id.uuidString, title: event.title.title, subtitle: event.title.year.map(String.init) ?? "",
                posterURL: nil, rating: nil, overview: nil, metadataLine: nil, action: nil, subscribeSeries: nil,
                episodes: [], imdbLiteKey: event.title.key
            )
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.year.map { "\(entry.title) (\($0))" } ?? entry.title).font(.headline)
                ForEach(CargoDiaryPresentation.detailLines(entry), id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
                if let note = entry.note {
                    Text(note).font(.subheadline)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(entry.note == nil ? "Add Note…" : "Edit Note…", systemImage: "square.and.pencil") {
                noteTarget = event
                noteText = entry.note ?? ""
                showNote = true
            }
            .disabled(!model.isConnected || event.title.validated() == nil)
            Button("Change Date…", systemImage: "calendar") { datingEvent = event }
                .disabled(!model.isConnected)
            Button("Remove Viewing Entry", systemImage: "trash", role: .destructive) {
                model.executeWithUndo(.viewingEntry(event.id), command: .editPersonalCatalog(.removeViewingEvent(id: event.id)))
            }
            .disabled(!model.isConnected)
        }
    }

    /// The Year page loads again when the year changes or the person opens it.
    private var reviewKey: String { "\(mode == .year)-\(reviewYear)" }

    private func loadReview() async {
        guard mode == .year else { return }
        let year = reviewYear
        review = nil
        reviewFailure = nil
        do {
            let result = try await model.yearInReview(year: year)
            guard !Task.isCancelled, year == reviewYear else { return }
            review = result
        } catch {
            guard !Task.isCancelled, year == reviewYear else { return }
            reviewFailure = error.localizedDescription
        }
    }

    @ViewBuilder
    private var yearSection: some View {
        Picker("Year", selection: $reviewYear) {
            ForEach(years, id: \.self) { year in Text(String(year)).tag(year) }
        }
        .pickerStyle(.menu)
        if let reviewFailure {
            CargoEmptyStateView(.yearReview, CargoEmptyContext(failure: reviewFailure))
        } else if let review {
            if review.watches == 0 {
                CargoEmptyStateView(.yearReview, CargoEmptyContext(year: review.year))
            } else {
                Section(String(review.year)) {
                    ForEach(CargoDiaryPresentation.lines(review), id: \.title) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(line.title).font(.caption).foregroundStyle(.secondary)
                            Text(line.value).font(.headline)
                            if let detail = line.detail {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                Section("Watches per month") {
                    ForEach(review.byMonth, id: \.month) { month in
                        LabeledContent(CargoDiaryPresentation.monthName(month.month), value: String(month.watches))
                    }
                }
                if !review.topTitles.isEmpty {
                    Section("Most watched") {
                        ForEach(Array(review.topTitles.enumerated()), id: \.offset) { _, title in
                            Text(CargoDiaryPresentation.topTitleLine(title))
                        }
                    }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    /// Both files come from the diary on the phone. The share sheet saves them to Files or sends them on.
    private var exportMenu: some View {
        let year = mode == .year ? reviewYear : diaryYear
        return Menu {
            ForEach([CargoDiaryExportFormat.letterboxd, .json], id: \.self) { format in
                ShareLink(
                    item: CargoDiaryFile(catalog: catalog, format: format, year: year),
                    preview: SharePreview(CargoDiaryPresentation.exportLabel(format))
                ) {
                    Text("Save \(CargoDiaryPresentation.exportLabel(format))")
                }
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .accessibilityLabel("Export")
    }

    private func viewingRow(_ event: CargoViewingEvent) -> some View {
        let available = event.isAvailable(in: model.snapshot?.library ?? [], libraryAvailable: model.snapshot?.libraryAvailable)
        return Button {
            selectedTitle = CargoTitleDetail(
                id: event.id.uuidString, title: event.title.title, subtitle: event.title.year.map(String.init) ?? "",
                posterURL: nil, rating: nil, overview: nil, metadataLine: nil, action: nil, subscribeSeries: nil,
                episodes: [], imdbLiteKey: event.title.key
            )
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title.displayTitle).font(.headline)
                if let episode = event.episode { Text(episode.label) }
                Text(event.watchedAt, format: .dateTime.year().month().day().hour().minute())
                Text(event.source == .manual ? "Logged manually" : "Playback")
                Text(available ? CargoPipelineStep.inLibrary.label.text : CargoStatusLabel.unavailable.text)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Change Date…", systemImage: "calendar") { datingEvent = event }
                .disabled(!model.isConnected)
            Button("Remove Viewing Entry", systemImage: "trash", role: .destructive) {
                model.executeWithUndo(.viewingEntry(event.id), command: .editPersonalCatalog(.removeViewingEvent(id: event.id)))
            }
            .disabled(!model.isConnected)
        }
    }
}

/// A diary export for the share sheet. The file is built when the person picks it, not on every redraw.
private struct CargoDiaryFile: Transferable {
    let catalog: CargoPersonalCatalog
    let format: CargoDiaryExportFormat
    let year: Int?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            let file = try CargoViewingDiary.export(item.catalog, format: item.format, year: item.year)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(file.filename)
            try Data(file.content.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Corrects the date of one viewing entry. The other entries of the title stay.
private struct CargoViewingDateSheet: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let event: CargoViewingEvent
    @State private var date: Date

    init(event: CargoViewingEvent) {
        self.event = event
        _date = State(initialValue: event.watchedAt)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(event.title.displayTitle)
                    if let episode = event.episode { Text(episode.label).foregroundStyle(.secondary) }
                }
                DatePicker("Watched", selection: $date, in: CargoViewingEvent.earliestDate...Date())
            }
            .navigationTitle("Change Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let id = event.id
                        let watchedAt = date
                        Task { await model.execute(.editPersonalCatalog(.setViewingEventDate(id: id, watchedAt: watchedAt))) }
                        dismiss()
                    }
                    .disabled(!model.isConnected)
                }
            }
        }
    }
}

/// The search field belongs to the viewing history only, not to Activity.
private struct CargoHistorySearch: ViewModifier {
    let isActive: Bool
    @Binding var query: String

    func body(content: Content) -> some View {
        if isActive {
            content.searchable(
                text: $query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Find a watched title"
            )
        } else {
            content
        }
    }
}


extension CargoTransfersView {
    /// A YouTube job. Once its video is in the Library, the row opens the video page and has Play.
    @ViewBuilder
    fileprivate func downloadJobRow(_ job: CargoDownloadJob) -> some View {
        let item = job.youtubeVideoID.flatMap { model.libraryVideo(videoID: $0) }
        let line = CargoMediaLine(
            title: job.title, subtitle: job.transferLine,
            posterURL: item?.videoThumbnailURL?.absoluteString
                ?? job.youtubeVideoID.map { CargoYouTubeLink.thumbnailURL(videoID: $0) },
            badge: job.badge,
            progress: job.state == .running ? job.progress : nil, isVideo: job.youtubeVideoID != nil
        )
        if let item, let videoID = job.youtubeVideoID {
            HStack(alignment: .center, spacing: 8) {
                NavigationLink {
                    CargoYouTubeVideoPage(videoID: videoID)
                } label: {
                    line
                }
                .buttonStyle(.plain)
                CargoPlayButton(
                    itemID: item.id, style: .row, busy: openingPlayback != nil,
                    menuItem: model.snapshot.flatMap {
                        CargoTitleMenu.videoSections(for: $0.videoMenuState(for: item), supported: [.play]).first?.items.first
                    }
                ) { openingPlayback = $0 }
            }
        } else {
            line
        }
    }
}
