import CargoRemoteKit
import SwiftUI

struct CargoRootView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var toast: CargoToast?
    @State private var undoFeedback = 0

    var body: some View {
        Group {
            if model.isConnected || model.hasSavedResident {
                CargoDashboardView()
            } else {
                CargoConnectView()
            }
        }
        .animation(.default, value: model.isConnected)
        .task { await model.restoreConnection() }
        .onChange(of: scenePhase) { _, phase in
            model.setActive(phase == .active)
        }
        .onChange(of: model.lastError) { _, message in
            withAnimation {
                toast = model.hasSavedResident ? nil : message.map(CargoToast.init(message:))
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let toast {
                    CargoToastView(message: toast.message, symbol: "exclamationmark.triangle.fill", tint: .orange) {
                        EmptyView()
                    }
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(4))
                        guard !Task.isCancelled else { return }
                        withAnimation { self.toast = nil }
                    }
                }
                if let message = model.playerError {
                    CargoToastView(message: message, symbol: "tv", tint: .orange) { EmptyView() }
                }
                if let message = model.undoQueue.message {
                    CargoToastView(message: message, symbol: "clock", tint: .accentColor) {
                        Button(model.undoQueue.undoLabel) {
                            model.undoQueue.undoAll()
                            undoFeedback += 1
                        }
                            .font(.footnote.weight(.semibold))
                            .padding(.vertical, 6)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, model.isConnected || model.hasSavedResident ? 72 : 16)
        }
        .sensoryFeedback(.success, trigger: undoFeedback)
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

                if model.connectionState == .connecting, model.hasSavedToken {
                    Section {
                        HStack {
                            ProgressView()
                            Text("Reconnecting to the resident…")
                                .foregroundStyle(.secondary)
                        }
                    }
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
    case more
}

struct CargoDashboardView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var selectedTab: CargoCompactRootTab = .primary(.defaultDestination)
    @State private var morePath: [CargoNavigationDestination] = []
    @State private var discoverGenre: CargoIMDbLiteGenre?
    @State private var showRemote = false

    private var moreBadgeCount: Int {
        guard let snapshot = model.snapshot else { return 0 }
        let activeTransfers = snapshot.transfers.filter { $0.status != .completed }.count
        let reviewJobs = snapshot.syncJobs.filter { $0.status == .needsReview }.count
        return activeTransfers + reviewJobs
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
                ForEach(CargoNavigationDestination.compactPrimary) { destination in
                    primaryTabView(destination)
                        .tabItem { Label(destination.title, systemImage: destination.symbolName) }
                        .tag(CargoCompactRootTab.primary(destination))
                }

                NavigationStack(path: $morePath) {
                    CargoMoreHubView()
                        .navigationDestination(for: CargoNavigationDestination.self) { destination in
                            secondaryDestinationView(destination)
                        }
                }
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
                .badge(moreBadgeCount)
                .tag(CargoCompactRootTab.more)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let player = model.featuredPlayer {
                    CargoMiniPlayer(player: player) { showRemote = true }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(.default, value: model.featuredPlayer?.screenID)
        .sheet(isPresented: $showRemote) {
            if let id = model.featuredPlayer?.screenID {
                CargoRemoteSheet(initialScreenID: id)
                    .presentationDetents([.large])
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !model.isConnected {
                CargoResidentConnectionBanner()
            }
        }
        .onAppear { applyStartDestination(model.startTab) }
        .onChange(of: model.startTab) { _, tab in applyStartDestination(tab) }
        .onChange(of: model.requestedDiscoverGenre) { _, genre in
            guard let genre else { return }
            selectedTab = .primary(.discover)
            discoverGenre = genre
            model.requestedDiscoverGenre = nil
        }
        .onChange(of: model.requestedLibraryItem?.id) { _, id in
            if id != nil { selectedTab = .primary(.library) }
        }
    }

    private func applyStartDestination(_ destination: CargoNavigationDestination) {
        if destination.section == .primary {
            selectedTab = .primary(destination)
        } else {
            selectedTab = .more
            morePath = [destination]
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
        case .chill: CargoDiscoverView()
        case .subscriptions: CargoSubscriptionsView()
        case .transfers: CargoTransfersView()
        case .inbox: CargoInboxView()
        case .files: CargoFilesView()
        case .theater: CargoTheaterView()
        case .history: CargoHistoryView()
        case .settings: CargoSettingsView()
        case .discover, .watchlist, .library: EmptyView()
        }
    }
}

private struct CargoResidentConnectionBanner: View {
    @Environment(CargoClientModel.self) private var model

    private var isConnecting: Bool { model.connectionState == .connecting }

    var body: some View {
        HStack(spacing: 10) {
            if isConnecting {
                ProgressView()
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "network.slash")
                    .foregroundStyle(Color.cargoAccent)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(isConnecting ? "Connecting to Mac…" : "Mac disconnected")
                    .font(.subheadline.weight(.semibold))
                if model.snapshot != nil {
                    Text("Showing saved data")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if !isConnecting {
                Button("Retry") { Task { await model.retrySavedConnection() } }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }
}

private struct CargoMoreHubView: View {
    @Environment(CargoClientModel.self) private var model

    var body: some View {
        List {
            ForEach(CargoNavigationDestination.compactMoreSections, id: \.section) { group in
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
        .navigationTitle("More")
    }

    private func badgeCount(for destination: CargoNavigationDestination) -> Int? {
        guard let snapshot = model.snapshot else { return nil }
        switch destination {
        case .chill: return snapshot.chillSearch.results.count
        case .subscriptions: return snapshot.subscriptions.count
        case .transfers: return snapshot.transfers.count
        case .inbox: return snapshot.syncJobs.filter { $0.status != .completed }.count
        case .files: return snapshot.mediaFiles.count
        case .theater: return snapshot.theaterShares.filter { $0.status == .active }.count
        case .history: return snapshot.history.count
        case .settings, .discover, .watchlist, .library: return nil
        }
    }
}

private struct CargoToast: Identifiable {
    let id = UUID()
    let message: String
}

private struct CargoToastView<Action: View>: View {
    let message: String
    let symbol: String
    let tint: Color
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
            action
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .foregroundStyle(.primary)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
    }
}

struct CargoTransfersView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.transfers") private var sort: CargoListSort = .newest
    @State private var showingAddTransfer = false
    @State private var selectedTitle: CargoTitleDetail?
    @State private var confirmation: CargoRowConfirmation?

    var body: some View {
        List {
            if let snapshot = model.snapshot, snapshot.transfers.isEmpty {
                ContentUnavailableView("No transfers", systemImage: "arrow.down.circle", description: Text("Add a link or magnet from the resident.") )
            }
                ForEach(sort.ordered(model.snapshot?.transfers ?? [], date: { $0.updatedAt }, title: { name(for: $0) })) { transfer in
                    let libraryItem = model.libraryMatch(for: transfer)
                    transferRow(transfer, libraryItem: libraryItem)
                        .contextMenu { transferMenu(transfer, libraryItem: libraryItem) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            removeAction(transfer)
                            retryAction(transfer)
                        }
                }
            }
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
                CargoTitleDetailView(detail: detail) { action in
                    if case .playLibraryEpisode(let id, let season, let episode) = action {
                        Task { await model.execute(.playLibraryEpisode(id: id, season: season, episode: episode)) }
                    }
                }
            }
            .cargoConfirm($confirmation)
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
            metadataLine: transfer.statusLabel, action: nil, subscribeSeries: nil, episodes: episodes,
            imdbLiteKey: metadata.map { "tmdb:\($0.mediaType):\($0.tmdbID)" },
            libraryItemID: libraryItem?.id, releaseReference: reference
        )
    }

    @ViewBuilder private func transferMenu(_ transfer: CargoRemoteTransfer, libraryItem: CargoRemoteLibraryItem?) -> some View {
        Button("View Title", systemImage: "info.circle") {
            selectedTitle = titleCard(for: transfer, libraryItem: libraryItem)
        }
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
            confirmation = CargoRowConfirmation(
                title: "\(active ? "Cancel" : "Remove") “\(name(for: transfer))”?",
                detail: active ? "The download stops and is removed from Put.io." : "Files already in Put.io are kept.",
                button: active ? "Cancel Transfer" : "Remove"
            ) { model.executeWithUndo(.transfer(transfer.id), command: .cancelTransfer(id: transfer.id)) }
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
            subtitle: ByteCountFormatter.string(fromByteCount: transfer.sizeBytes, countStyle: .file),
            posterURL: transfer.posterURL ?? model.posterURL(for: transfer.name),
            badge: transfer.statusLabel,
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

private enum CargoLibraryFilter: String, CaseIterable, Identifiable {
    case all
    case movies
    case shows
    case incomplete
    case unmatched

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .incomplete: "Incomplete"
        case .unmatched: "Unmatched"
        }
    }
}

struct CargoLibraryView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.library") private var sort: CargoListSort = .newest
    @State private var filter: CargoLibraryFilter = .all
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var selectedDetail: CargoTitleDetail?
    @State private var openingPlayback: CargoPlaybackRequest?
    @State private var isVisible = false
    @State private var theaterSelection: CargoTheaterShareSelection?
    @State private var trashConfirmation: CargoRowConfirmation?

    private var pendingTrash: [CargoLibraryTrashRequest] { model.snapshot?.pendingLibraryTrash ?? [] }

    private var visibleItems: [CargoRemoteLibraryItem] {
        let items = (model.snapshot?.library ?? []).filter { item in
            switch filter {
            case .all: true
            case .movies: item.kind == .movie
            case .shows: item.kind == .show
            case .incomplete: isIncomplete(item)
            case .unmatched: item.metadata == nil
            }
        }
        return sort.ordered(items, date: { $0.addedAt }, title: { $0.title })
    }

    var body: some View {
        NavigationStack {
            libraryContent
            .refreshable { await model.refresh() }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Filter", selection: $filter) {
                            ForEach(CargoLibraryFilter.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                    }
                    .accessibilityLabel("Filter")
                    .accessibilityValue(filter.title)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !pendingTrash.isEmpty {
                        Menu {
                            ForEach(pendingTrash) { request in
                                Section(request.title) {
                                    Text(request.status.label)
                                    Button("Cancel Trash Request") {
                                        Task { await model.execute(.cancelLibraryTrash(id: request.id)) }
                                    }
                                    .disabled(!model.isConnected)
                                }
                            }
                        } label: {
                            Image(systemName: "trash.circle")
                        }
                        .accessibilityLabel("Pending Trash")
                    }
                    CargoSortMenu(selection: $sort)
                    CargoMediaViewModeMenu(selection: $viewMode)
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                isVisible = true
                revealRequestedItem()
            }
            .onDisappear { isVisible = false }
            .onChange(of: model.requestedLibraryItem?.id) { _, _ in
                if isVisible { revealRequestedItem() }
            }
            .sheet(item: $selectedDetail) { detail in
                CargoTitleDetailView(detail: detail) { action in
                    if case .playLibraryItem(let id) = action {
                        Task { await model.execute(.playLibraryItem(id: id)) }
                    } else if case .playLibraryEpisode(let id, let season, let episode) = action {
                        Task { await model.execute(.playLibraryEpisode(id: id, season: season, episode: episode)) }
                    } else if case .subscribeSeries(let imdbID, let tmdbID, let title, let year) = action {
                        Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                    }
                }
            }
            .sheet(item: $theaterSelection) { selection in CargoTheaterShareSheet(selection: selection) }
            .cargoConfirm($trashConfirmation)
            .cargoPlayback($openingPlayback)
        }
    }

    @ViewBuilder
    private var libraryContent: some View {
        if viewMode == .posters {
            ScrollView {
                if visibleItems.isEmpty {
                    libraryEmptyState
                } else {
                    CargoPosterGrid {
                        ForEach(visibleItems) { item in
                            Button {
                                selectedDetail = detail(for: item)
                            } label: {
                                CargoPosterCard(
                                    title: item.title,
                                    subtitle: detail(for: item),
                                    posterURL: item.metadata?.posterURL,
                                    badge: badge(for: item)
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu { libraryMenu(item) }
                        }
                    }
                }
            }
            .padding()
        } else {
            List {
                if visibleItems.isEmpty {
                    libraryEmptyState
                } else {
                    ForEach(visibleItems) { item in
                        Button {
                            selectedDetail = detail(for: item)
                        } label: {
                            CargoMediaLine(
                                title: item.title,
                                subtitle: detail(for: item),
                                posterURL: item.metadata?.posterURL,
                                badge: badge(for: item)
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu { libraryMenu(item) }
                    }
                }
            }
        }
    }

    private func revealRequestedItem() {
        guard let item = model.requestedLibraryItem else { return }
        selectedDetail = detail(for: item)
        model.requestedLibraryItem = nil
    }

    @ViewBuilder private func libraryMenu(_ item: CargoRemoteLibraryItem) -> some View {
        Button("View Details", systemImage: "info.circle") { selectedDetail = detail(for: item) }
        if item.kind == .movie {
            CargoPlayMenuItems(itemID: item.id, onLocal: { openingPlayback = $0 })
                .disabled(!model.isConnected || openingPlayback != nil)
        }
        if item.kind == .show {
            CargoSeriesSubscriptionMenuAction(action: model.seriesSubscribeAction(
               imdbID: item.metadata?.imdbID ?? (item.id.hasPrefix("tt") ? item.id : nil),
               tmdbID: item.metadata?.tmdbID,
               title: item.title,
               year: item.year
            ))
        }
        if model.snapshot?.theaterSharingEnabled == true {
            Button(item.kind == .movie ? "Share in Theater…" : "Share Series in Theater…", systemImage: "play.rectangle") {
                theaterSelection = CargoTheaterShareSelection(item: item, singleEpisode: false)
            }
            .disabled(!model.isConnected)
            if item.kind == .show, item.episodeCount > 0 {
                Button("Share Episode in Theater…", systemImage: "play.rectangle") {
                    theaterSelection = CargoTheaterShareSelection(item: item, singleEpisode: true)
                }
                .disabled(!model.isConnected)
            }
        }
        CargoCopyAction(title: "Copy Relative Path", value: item.relativePath)
        if let pending = pendingTrash.first(where: { $0.libraryItemID == item.id }) {
            Button("Cancel Trash Request", systemImage: "xmark.circle") {
                Task { await model.execute(.cancelLibraryTrash(id: pending.id)) }
            }
            .disabled(!model.isConnected)
        } else {
            Button("Move to Trash…", systemImage: "trash", role: .destructive) {
                Task {
                    guard let plan = await model.libraryTrashPlan(itemID: item.id) else { return }
                    trashConfirmation = CargoRowConfirmation(
                        title: "Move “\(plan.title)” to Trash?",
                        detail: plan.confirmationDetail,
                        button: plan.actionTitle
                    ) {
                        model.executeWithUndo(.libraryTrash(item.id), command: .confirmLibraryTrash(planID: plan.id))
                    }
                }
            }
            .disabled(!model.isConnected)
        }
    }

    private var libraryEmptyState: some View {
        ContentUnavailableView(
            "No library titles",
            systemImage: "film.stack",
            description: Text(filter == .all ? "The resident library is empty." : "No titles match this filter.")
        )
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private func detail(for item: CargoRemoteLibraryItem) -> String {
        var result = item.kind == .movie ? "Movie" : "TV Show"
        if let year = item.year { result += " · \(year)" }
        if item.kind == .show { result += " · \(item.episodeCount) episodes" }
        return result
    }

    private func badge(for item: CargoRemoteLibraryItem) -> String? {
        if let request = pendingTrash.first(where: { $0.libraryItemID == item.id }) { return request.status.label }
        if isIncomplete(item) { return "Incomplete" }
        if item.kind == .show, item.metadata?.episodeCounts.isEmpty == false { return "Complete" }
        return nil
    }

    private func isIncomplete(_ item: CargoRemoteLibraryItem) -> Bool {
        guard item.kind == .show, let episodeCounts = item.metadata?.episodeCounts, !episodeCounts.isEmpty else { return false }
        return episodeCounts.contains { season, expected in
            item.episodes[season, default: []].count < expected
        }
    }

    private func detail(for item: CargoRemoteLibraryItem) -> CargoTitleDetail {
        let metadata = item.metadata
        let metadataLine = [
            item.relativePath,
            item.kind == .show ? "\(item.seasonCount) seasons" : nil,
            ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file)
        ]
        .compactMap { $0 }
        .joined(separator: " · ")

        return CargoTitleDetail(
            id: "library-\(item.id)",
            title: item.title,
            subtitle: detail(for: item),
            posterURL: metadata?.posterURL,
            rating: metadata?.rating,
            ratingSource: metadata == nil ? nil : "TMDB",
            overview: metadata?.overview,
            metadataLine: metadataLine,
            action: nil,
            subscribeSeries: item.kind == .show && metadata?.mediaType == "tv"
                ? model.seriesSubscribeAction(
                    imdbID: metadata?.imdbID ?? (item.id.hasPrefix("tt") ? item.id : nil),
                    tmdbID: metadata?.tmdbID,
                    title: item.title,
                    year: item.year
                )
                : nil,
            episodes: item.kind == .show && metadata?.mediaType == "tv"
                ? item.episodes.keys.sorted().flatMap { season in
                    item.episodes[season, default: []].sorted().map { episode in
                        CargoTitleDetailEpisode(libraryItemID: item.id, season: season, episode: episode)
                    }
                }
                : [],
            imdbLiteKey: metadata.map { "tmdb:\($0.mediaType):\($0.tmdbID)" },
            libraryItemID: item.id
        )
    }
}

struct CargoFilesView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.files") private var sort: CargoListSort = .newest
    @State private var fileToDelete: CargoRemoteFile?

    private var files: [CargoRemoteFile] {
        let items = (model.snapshot?.files ?? []).filter { [.folder, .video, .archive].contains($0.type) }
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
                    ContentUnavailableView("No files", systemImage: "folder", description: Text("The resident has no files in this Put.io folder."))
                }
                ForEach(files) { file in
                    fileRow(file)
                }
            }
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
            .confirmationDialog(
                "Delete this Put.io file?",
                isPresented: Binding(
                    get: { fileToDelete != nil },
                    set: { if !$0 { fileToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let file = fileToDelete {
                        model.executeWithUndo(.putIOFile(file.id), command: .deleteRemoteFile(remoteFileID: file.id))
                    }
                    fileToDelete = nil
                }
            } message: {
                Text("This moves \(fileToDelete?.name ?? "the file") to Put.io's trash. Local library files are not affected.")
            }
    }

    @ViewBuilder
    private func fileRow(_ file: CargoRemoteFile) -> some View {
        switch file.type {
        case .folder:
            Button {
                Task { await model.execute(.openRemoteFolder(remoteFolderID: file.id)) }
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(file.name).font(.headline)
                        Text("Folder").font(.caption).foregroundStyle(.secondary)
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
            HStack {
                Label {
                    VStack(alignment: .leading) {
                        Text(file.name).font(.headline)
                        Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "archivebox.fill").foregroundStyle(.orange)
                }
                Spacer()
                Button("Extract") {
                    Task { await model.execute(.requestExtraction(remoteFileID: file.id)) }
                }
                .buttonStyle(.bordered)
                Button(role: .destructive) { fileToDelete = file } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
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
            actionTitle = job.status == .failed ? "Retry" : job.statusLabel
        } else {
            actionTitle = "Sync"
        }

        return HStack {
            CargoMediaLine(
                title: model.displayTitle(for: file.name),
                subtitle: ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file),
                posterURL: file.posterURL ?? model.posterURL(for: file.name),
                badge: job?.statusLabel,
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
            Button(role: .destructive) { fileToDelete = file } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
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

    @ViewBuilder private func fileCommonActions(_ file: CargoRemoteFile) -> some View {
        CargoCopyAction(title: "Copy Name", value: file.name)
        Button("Delete from Put.io…", systemImage: "trash", role: .destructive) { fileToDelete = file }
            .disabled(!model.isConnected)
    }
}

private struct CargoDiskStatusView: View {
    let disk: CargoRemoteDiskUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Put.io", systemImage: "externaldrive.fill")
                Spacer()
                Text("\(ByteCountFormatter.string(fromByteCount: disk.availableBytes, countStyle: .file)) free")
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: disk.fraction)
            Text("\(ByteCountFormatter.string(fromByteCount: disk.usedBytes, countStyle: .file)) used of \(ByteCountFormatter.string(fromByteCount: disk.totalBytes, countStyle: .file))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private enum CargoDiscoverCatalog: String, CaseIterable, Identifiable {
    case movies
    case series

    var id: String { rawValue }

    var title: String {
        switch self {
        case .movies: "Top Movies"
        case .series: "Top Series"
        }
    }
}

private extension Array where Element == String {
    func uniquedCaseInsensitive() -> [String] {
        reduce(into: [String]()) { result, value in
            guard !result.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) else { return }
            result.append(value)
        }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

struct CargoDiscoverView: View {
    private struct ReleaseSearch: Identifiable {
        let id = UUID()
        let query: String
    }

    @Environment(CargoClientModel.self) private var model
    @State private var query = ""
    @State private var releaseSearch: ReleaseSearch?
    @State private var releaseSearchResult: CargoRemoteSearchState?
    @State private var releaseSearchError: String?
    @State private var selectedCatalog: CargoDiscoverCatalog = .movies
    @State private var selectedFilter = ""
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var selectedDetail: CargoTitleDetail?
    @State private var confirmation: CargoRowConfirmation?

    private var showingSearchResults: Bool {
        releaseSearch != nil
    }

    private var catalogFilters: (lists: [String], genres: [String]) {
        guard let catalog = model.snapshot?.chillCatalog else { return ([], []) }

        switch selectedCatalog {
        case .movies:
            let lists = catalog.movies.compactMap(\.source).uniquedCaseInsensitive()
            let genres = catalog.movies.flatMap(\.genres).uniquedCaseInsensitive()
            return (lists, genres)
        case .series:
            let sources = catalog.series.compactMap(\.source)
            let lists = (sources.isEmpty ? catalog.series.flatMap(\.networks) : sources).uniquedCaseInsensitive()
            return (lists, [])
        }
    }

    private var activeFilter: String {
        (catalogFilters.lists + catalogFilters.genres).first {
            $0.caseInsensitiveCompare(selectedFilter) == .orderedSame
        } ?? ""
    }

    private var visibleMovies: [CargoRemoteMovie] {
        guard let movies = model.snapshot?.chillCatalog.movies else { return [] }
        return Array(movies.lazy.filter { movie in
            matchesFilter([movie.source].compactMap { $0 } + movie.genres)
        }.prefix(CargoDiscoverRanking.titleLimit))
    }

    private var visibleSeries: [CargoRemoteSeries] {
        guard let series = model.snapshot?.chillCatalog.series else { return [] }
        return Array(series.lazy.filter { show in
            matchesFilter([show.source].compactMap { $0 } + show.networks)
        }.prefix(CargoDiscoverRanking.titleLimit))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let releaseSearch {
                        searchResults(for: releaseSearch)
                    } else {
                        catalogControls
                        catalogContent
                    }
                }
                .padding()
            }
            .navigationTitle("Chill")
            .searchable(text: $query, prompt: "Search releases")
            .onSubmit(of: .search) {
                startReleaseSearch(query)
            }
            .task(id: releaseSearch?.id) {
                if let releaseSearch { await loadReleaseSearch(releaseSearch) }
            }
            .refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if showingSearchResults {
                        Button("Back to Catalog", systemImage: "chevron.left") {
                            releaseSearch = nil
                            query = ""
                        }
                    } else {
                        filterMenu
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !showingSearchResults {
                        CargoMediaViewModeMenu(selection: $viewMode)
                    }
                    Button {
                        Task { await model.execute(.refreshChillCatalog) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onChange(of: selectedCatalog) { _, _ in
                selectedFilter = ""
            }
            .sheet(item: $selectedDetail) { detail in
                CargoTitleDetailView(detail: detail) { action in
                    switch action {
                    case .sendMovie(let id):
                        Task { await model.execute(.sendChillMovie(id: id)) }
                    case .searchReleases(let query):
                        startReleaseSearch(query)
                    case .playLibraryItem(let id):
                        Task { await model.execute(.playLibraryItem(id: id)) }
                    case .playLibraryEpisode(let id, let season, let episode):
                        Task { await model.execute(.playLibraryEpisode(id: id, season: season, episode: episode)) }
                    case .subscribeSeries(let imdbID, let tmdbID, let title, let year):
                        Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                    }
                }
            }
            .cargoConfirm($confirmation)
    }

    @ViewBuilder
    private var catalogControls: some View {
        Picker("Catalog", selection: $selectedCatalog) {
            ForEach(CargoDiscoverCatalog.allCases) { catalog in
                Text(catalog.title).tag(catalog)
            }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var filterMenu: some View {
        Menu {
            Picker("Filter", selection: $selectedFilter) {
                Text("All").tag("")

                if !catalogFilters.lists.isEmpty {
                    Section("Lists") {
                        ForEach(catalogFilters.lists, id: \.self) { option in
                            Text(option).tag(option)
                        }
                    }
                }

                if !catalogFilters.genres.isEmpty {
                    Section("Genres") {
                        ForEach(catalogFilters.genres, id: \.self) { option in
                            Text(option).tag(option)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Filter")
        .accessibilityValue(activeFilter.isEmpty ? "All" : activeFilter)
        .menuOrder(.fixed)
    }

    @ViewBuilder
    private var catalogContent: some View {
        switch selectedCatalog {
        case .movies:
            if visibleMovies.isEmpty {
                ContentUnavailableView(
                    "No movies match this filter",
                    systemImage: "film",
                    description: Text("Try another list or genre.")
                )
                .frame(maxWidth: .infinity, minHeight: 260)
            } else {
                CargoDiscoverSection(title: "Top movies") {
                    if viewMode == .posters {
                        CargoPosterGrid {
                            ForEach(visibleMovies) { movie in
                                movieCard(movie)
                            }
                        }
                    } else {
                        ForEach(visibleMovies) { movie in
                            movieRow(movie)
                        }
                    }
                }
            }
        case .series:
            if visibleSeries.isEmpty {
                ContentUnavailableView(
                    "No series match this filter",
                    systemImage: "tv",
                    description: Text("Try another list.")
                )
                .frame(maxWidth: .infinity, minHeight: 260)
            } else {
                CargoDiscoverSection(title: "Top series") {
                    if viewMode == .posters {
                        CargoPosterGrid {
                            ForEach(visibleSeries) { series in
                                seriesCard(series)
                            }
                        }
                    } else {
                        ForEach(visibleSeries) { series in
                            seriesRow(series)
                        }
                    }
                }
            }
        }
    }

    private func movieRow(_ movie: CargoRemoteMovie) -> some View {
        Button {
            selectedDetail = detail(for: movie)
        } label: {
            CargoMediaLine(
                title: movie.displayTitle,
                subtitle: movieSubtitle(movie),
                posterURL: movie.posterURL
            )
        }
        .buttonStyle(.plain)
        .contextMenu { movieMenu(movie) }
    }

    private func movieCard(_ movie: CargoRemoteMovie) -> some View {
        Button {
            selectedDetail = detail(for: movie)
        } label: {
            CargoPosterCard(
                title: movie.displayTitle,
                subtitle: movieSubtitle(movie),
                posterURL: movie.posterURL
            )
        }
        .buttonStyle(.plain)
        .contextMenu { movieMenu(movie) }
    }

    private func seriesRow(_ series: CargoRemoteSeries) -> some View {
        Button {
            selectedDetail = detail(for: series)
        } label: {
            CargoMediaLine(
                title: series.title,
                subtitle: seriesSubtitle(series),
                posterURL: series.posterURL,
                badge: series.statusLabel.isEmpty ? nil : series.statusLabel
            )
        }
        .buttonStyle(.plain)
        .contextMenu { seriesMenu(series) }
    }

    private func seriesCard(_ series: CargoRemoteSeries) -> some View {
        Button {
            selectedDetail = detail(for: series)
        } label: {
            CargoPosterCard(
                title: series.title,
                subtitle: seriesSubtitle(series),
                posterURL: series.posterURL,
                badge: series.statusLabel.isEmpty ? nil : series.statusLabel
            )
        }
        .buttonStyle(.plain)
        .contextMenu { seriesMenu(series) }
    }

    @ViewBuilder
    private func searchResults(for request: ReleaseSearch) -> some View {
        if let error = releaseSearchError {
            ContentUnavailableView {
                Label("Couldn’t search Chill", systemImage: "magnifyingglass")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") { startReleaseSearch(request.query) }
            }
        } else if let search = releaseSearchResult, !search.results.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(search.status) for “\(request.query)”")
                    .font(.title3.weight(.semibold))
                ForEach(search.results) { result in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(result.title).font(.headline)
                        if let release = result.releaseInfo {
                            Text([release.resolution, release.quality, release.source].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Send to Put.io") {
                            confirmSend(.sendChillRelease(url: result.link, title: result.title), title: result.title)
                        }
                        .disabled(!canSend(result.link))
                    }
                    .padding(.vertical, 4)
                    .contextMenu { releaseMenu(result) }
                    Divider()
                }
            }
        } else if releaseSearchResult != nil {
            ContentUnavailableView("No releases found", systemImage: "magnifyingglass", description: Text(request.query))
        } else {
            ProgressView("Searching Chill for “\(request.query)”…")
                .frame(maxWidth: .infinity, minHeight: 160)
        }
    }

    @ViewBuilder private func movieMenu(_ movie: CargoRemoteMovie) -> some View {
        Button("View Details", systemImage: "info.circle") { selectedDetail = detail(for: movie) }
        Button("Search Releases", systemImage: "magnifyingglass") { search(movie.displayTitle, year: movie.year) }
            .disabled(!model.isConnected)
        Button("Send to Put.io", systemImage: "arrow.up.to.line") {
            confirmSend(.sendChillMovie(id: movie.id), title: movie.displayTitle)
        }
        .disabled(!canSend(movie.link))
        CargoCopyAction(title: "Copy Title", value: movie.displayTitle)
    }

    @ViewBuilder private func seriesMenu(_ series: CargoRemoteSeries) -> some View {
        Button("View Details", systemImage: "info.circle") { selectedDetail = detail(for: series) }
        CargoSeriesSubscriptionMenuAction(action: model.seriesSubscribeAction(
            imdbID: series.imdbID,
            tmdbID: series.tmdbID,
            title: series.title,
            year: series.year
        ))
        Button("Search Releases", systemImage: "magnifyingglass") { search(series.title, year: series.year) }
            .disabled(!model.isConnected)
        CargoCopyAction(title: "Copy Title", value: series.title)
    }

    @ViewBuilder private func releaseMenu(_ release: CargoRemoteSearchResult) -> some View {
        Button("View Details", systemImage: "info.circle") { selectedDetail = releaseDetails(release) }
        Button("Send to Put.io", systemImage: "arrow.up.to.line") {
            confirmSend(.sendChillRelease(url: release.link, title: release.title), title: release.title)
        }
        .disabled(!canSend(release.link))
        CargoCopyAction(title: "Copy Link", value: release.link)
    }

    private func search(_ title: String, year: Int) {
        startReleaseSearch(year > 0 ? "\(title) \(year)" : title)
    }

    private func startReleaseSearch(_ value: String) {
        let searchQuery = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !searchQuery.isEmpty else { return }
        query = searchQuery
        releaseSearchResult = nil
        releaseSearchError = nil
        releaseSearch = ReleaseSearch(query: searchQuery)
    }

    private func loadReleaseSearch(_ request: ReleaseSearch) async {
        do {
            let result = try await model.releaseSearch(query: request.query)
            guard !Task.isCancelled, releaseSearch?.id == request.id else { return }
            releaseSearchResult = result
        } catch {
            guard !Task.isCancelled, releaseSearch?.id == request.id else { return }
            releaseSearchError = error.localizedDescription
        }
    }

    private func canSend(_ link: String) -> Bool {
        model.isConnected && model.snapshot?.chill.connected == true && model.snapshot?.putIO.connected == true && !link.isEmpty
    }

    private func confirmSend(_ command: CargoRemoteCommand, title: String) {
        confirmation = CargoRowConfirmation(title: "Send “\(title)” to Put.io?",
            detail: "Cargo will use its normal Put.io and library workflow.", button: "Send", destructive: false) {
            Task { await model.execute(command) }
        }
    }

    private func matchesFilter(_ values: [String]) -> Bool {
        activeFilter.isEmpty || values.contains {
            $0.caseInsensitiveCompare(activeFilter) == .orderedSame
        }
    }

    private func movieSubtitle(_ movie: CargoRemoteMovie) -> String {
        [
            movie.year > 0 ? String(movie.year) : nil,
            movie.rating > 0 ? "\(movie.rating.formatted(.number.precision(.fractionLength(1)))) rating" : nil,
            movie.source
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private func seriesSubtitle(_ series: CargoRemoteSeries) -> String {
        [
            series.year > 0 ? String(series.year) : nil,
            series.seasonCount > 0 ? "\(series.seasonCount) season\(series.seasonCount == 1 ? "" : "s")" : nil,
            series.rating > 0 ? "\(series.rating.formatted(.number.precision(.fractionLength(1)))) rating" : nil
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private func detail(for movie: CargoRemoteMovie) -> CargoTitleDetail {
        let key = cargoIMDbLiteKey(forExternalURL: movie.externalURL, expectedMediaType: "movie")
        return CargoTitleDetail(
            id: "movie-\(movie.id)",
            title: movie.displayTitle,
            subtitle: "\(movie.year) · \(movie.rating.formatted(.number.precision(.fractionLength(1)))) rating",
            posterURL: movie.posterURL,
            rating: movie.rating,
            overview: movie.overview,
            metadataLine: movie.genres.joined(separator: " · "),
            action: .sendMovie(id: movie.id),
            subscribeSeries: nil,
            episodes: [],
            imdbLiteKey: key
        )
    }

    private func detail(for series: CargoRemoteSeries) -> CargoTitleDetail {
        let key = cargoIMDbLiteKey(forExternalURL: series.externalURL, expectedMediaType: "tv")
        return CargoTitleDetail(
            id: "series-\(series.id)",
            title: series.title,
            subtitle: "\(series.year) · \(series.seasonCount) seasons",
            posterURL: series.posterURL,
            rating: series.rating,
            overview: series.overview,
            metadataLine: [series.statusLabel, series.networks.joined(separator: " · ")]
                .filter { !$0.isEmpty }
                .joined(separator: " · "),
            action: .searchReleases(query: "\(series.title) \(series.year)"),
            subscribeSeries: model.seriesSubscribeAction(
                imdbID: series.imdbID,
                tmdbID: series.tmdbID,
                title: series.title,
                year: series.year
            ),
            episodes: [],
            imdbLiteKey: key
                ?? CargoIMDbLiteKey.normalized(series.imdbID)
                ?? series.tmdbID.map { "tmdb:tv:\($0)" }
        )
    }

}

private struct CargoDiscoverSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.weight(.semibold))
            LazyVStack(spacing: 0, content: content)
        }
    }
}

private enum CargoWatchlistFilter: String, CaseIterable, Identifiable {
    case all
    case wanted
    case onPutIO
    case inInbox
    case inLibrary

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .wanted: "Wanted"
        case .onPutIO: "On Put.io"
        case .inInbox: "In Inbox"
        case .inLibrary: "In Library"
        }
    }
}

struct CargoWatchlistView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.watchlist") private var sort: CargoListSort = .newest
    @State private var filter: CargoWatchlistFilter = .all
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var selectedItem: CargoRemoteWatchlistItem?
    @State private var showsReleases = false
    @State private var directReleaseItem: CargoRemoteWatchlistItem?
    @State private var selectedSavedBookmark: CargoIMDbLiteBookmark?
    @State private var directSavedRelease: CargoIMDbLiteBookmark?
    @State private var savedDetailReleaseQuery: String?

    private var savedBookmarks: [(bookmark: CargoIMDbLiteBookmark, badge: String)] {
        sort.ordered(model.snapshot?.imdbLiteBookmarks ?? [], date: { $0.savedAt }, title: { $0.title.title }).compactMap { bookmark in
            let inLibrary = bookmark.title.libraryItemID != nil
            let badge = inLibrary ? "In Library" : "In Watchlist"
            let matches: Bool
            switch filter {
            case .all: matches = true
            case .wanted: matches = !inLibrary
            case .onPutIO, .inInbox: matches = false
            case .inLibrary: matches = inLibrary
            }
            return matches ? (bookmark, badge) : nil
        }
    }

    private var visibleItems: [(item: CargoRemoteWatchlistItem, status: String)] {
        sort.ordered(model.snapshot?.watchlist ?? [], date: { $0.addedAt }, title: { $0.title }).compactMap { item in
            let status = status(for: item)
            let matches: Bool
            switch filter {
            case .all: matches = true
            case .wanted: matches = status == "Wanted"
            case .onPutIO: matches = ["Transferring", "Available", "Queued"].contains(status)
            case .inInbox: matches = status == "In Inbox"
            case .inLibrary: matches = status == "In Library"
            }
            return matches ? (item, status) : nil
        }
    }

    var body: some View {
        NavigationStack {
            watchlistContent
            .refreshable { await model.refresh() }
            .navigationTitle("My Watchlist")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Filter", selection: $filter) {
                            ForEach(CargoWatchlistFilter.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                    }
                    .accessibilityLabel("Filter")
                    .accessibilityValue(filter.title)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    CargoSortMenu(selection: $sort)
                    CargoMediaViewModeMenu(selection: $viewMode)
                    Button {
                        Task { await model.refreshWatchlist() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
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
                    case .sendMovie(let id):
                        Task { await model.execute(.sendChillMovie(id: id)) }
                    case .playLibraryItem(let id):
                        Task { await model.execute(.playLibraryItem(id: id)) }
                    case .playLibraryEpisode(let id, let season, let episode):
                        Task { await model.execute(.playLibraryEpisode(id: id, season: season, episode: episode)) }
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
                }
            }
        }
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
                                ForEach(savedBookmarks, id: \.bookmark.id) { entry in
                                    Button { selectedSavedBookmark = entry.bookmark } label: {
                                        CargoPosterCard(
                                            title: entry.bookmark.title.title,
                                            subtitle: subtitle(for: entry.bookmark.title),
                                            posterURL: entry.bookmark.title.posterURL,
                                            badge: entry.badge
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { savedBookmarkMenu(entry.bookmark) }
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
                                            badge: entry.status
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
                        ForEach(savedBookmarks, id: \.bookmark.id) { entry in
                            Button { selectedSavedBookmark = entry.bookmark } label: {
                                CargoMediaLine(
                                    title: entry.bookmark.title.title,
                                    subtitle: subtitle(for: entry.bookmark.title),
                                    posterURL: entry.bookmark.title.posterURL,
                                    badge: entry.badge
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu { savedBookmarkMenu(entry.bookmark) }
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
                                    badge: entry.status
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
        ContentUnavailableView(
            "No watchlist titles",
            systemImage: "star",
            description: Text(filter == .all ? "The imported IMDb watchlist is empty." : "No imported titles match this filter.")
        )
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private func subtitle(for item: CargoRemoteWatchlistItem) -> String {
        [item.year.map(String.init), item.titleType]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private func subtitle(for hit: CargoIMDbLiteSearchHit) -> String {
        [
            hit.year.map { String($0) },
            hit.mediaType == .movie ? "Movie" : "TV",
            hit.tmdbRating.map { "TMDB \($0.formatted(.number.precision(.fractionLength(1))))" }
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private func status(for item: CargoRemoteWatchlistItem) -> String {
        if let progress = item.progress { return progress.label }
        guard let snapshot = model.snapshot else { return "Wanted" }
        if snapshot.library.contains(where: { matches(item, title: $0.title, year: $0.year) }) {
            return "In Library"
        }
        let matchingJobs = snapshot.syncJobs.filter { normalized($0.name).contains(normalized(item.title)) }
        if matchingJobs.contains(where: { $0.status == .needsReview }) { return "In Inbox" }
        if matchingJobs.contains(where: { [.queued, .downloading, .importing].contains($0.status) }) { return "Queued" }
        if snapshot.mediaFiles.contains(where: { normalized($0.name).contains(normalized(item.title)) }) { return "Available" }
        return "Wanted"
    }

    private func matches(_ item: CargoRemoteWatchlistItem, title: String, year: Int?) -> Bool {
        normalized(title).contains(normalized(item.title)) && (item.year == nil || year == nil || item.year == year)
    }

    private func normalized(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .split(separator: " ")
            .joined(separator: " ")
    }

    private func detail(for item: CargoRemoteWatchlistItem, status: String) -> CargoTitleDetail {
        let canSearch = item.progress == nil || item.progress == .wanted || item.progress == .failed
        let type = item.titleType?.lowercased() ?? ""
        let isSeries = item.metadata?.mediaType == "tv" || type.contains("tv") || type.contains("series")
        return CargoTitleDetail(
            id: "watchlist-\(item.id)",
            title: item.title,
            subtitle: [item.year.map(String.init), item.titleType, model.isConnected ? status : "Last known: \(status)"]
                .compactMap { $0 }
                .joined(separator: " · "),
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
            metadataLine: hit.libraryItemID != nil ? "In Library" : "In Watchlist",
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
        item.year.map { "\(item.title) \($0)" } ?? item.title
    }

    private func releaseQuery(for hit: CargoIMDbLiteSearchHit) -> String {
        hit.year.map { "\(hit.title) \($0)" } ?? hit.title
    }

    @ViewBuilder private func savedBookmarkMenu(_ bookmark: CargoIMDbLiteBookmark) -> some View {
        Button("View Details", systemImage: "info.circle") { selectedSavedBookmark = bookmark }
        Button("Search Releases", systemImage: "magnifyingglass") { directSavedRelease = bookmark }
            .disabled(!model.isConnected)
        Button("Remove from Watchlist", systemImage: "bookmark.slash") {
            Task { await model.setIMDbLiteBookmark(bookmark.title, isSaved: false) }
        }
        .disabled(!model.isConnected)
        if let libraryItem = bookmark.title.libraryItemID.flatMap({ id in model.snapshot?.library.first { $0.id == id } }) {
            Button("Open in Library", systemImage: "film.stack") { model.requestedLibraryItem = libraryItem }
        }
    }

    @ViewBuilder private func watchlistMenu(_ item: CargoRemoteWatchlistItem) -> some View {
        Button("View Details", systemImage: "info.circle") { selectedItem = item }
        let type = item.titleType?.lowercased() ?? ""
        let isSeries = item.metadata?.mediaType == "tv" || type.contains("tv") || type.contains("series")
        if isSeries {
            CargoSeriesSubscriptionMenuAction(action: model.seriesSubscribeAction(
                imdbID: item.id, tmdbID: item.metadata?.tmdbID, title: item.title, year: item.year
            ))
        }
        Button("Search in Cargo", systemImage: "magnifyingglass") { directReleaseItem = item }
            .disabled(!model.isConnected)
        if let library = model.libraryMatch(for: releaseQuery(for: item)) {
            Button("Reveal in Library", systemImage: "film.stack") { model.requestedLibraryItem = library }
        }
        CargoCopyAction(title: "Copy Title", value: item.title)
    }
}

private struct CargoWatchlistReleaseView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var results: [CargoRemoteSearchResult]?
    @State private var error: String?
    @State private var submission: (releaseID: String, requestID: UUID)?
    @State private var isSubmitting = false
    @State private var selectedDetail: CargoTitleDetail?
    @State private var confirmation: CargoRowConfirmation?

    let item: CargoRemoteWatchlistItem
    let query: String

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.secondary) }
                if let results {
                    if results.isEmpty && error == nil {
                        ContentUnavailableView("No releases found", systemImage: "magnifyingglass")
                    }
                    ForEach(results) { release in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(release.title).font(.headline)
                            if let info = release.releaseInfo {
                                Text([info.resolution, info.quality, info.source].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Send to Put.io") { confirmSend(release) }
                                .buttonStyle(.bordered)
                                .disabled(!canSend(release))
                        }
                        .padding(.vertical, 4)
                        .contextMenu {
                            Button("View Details", systemImage: "info.circle") { selectedDetail = releaseDetails(release) }
                            Button("Send to Put.io", systemImage: "arrow.up.to.line") { confirmSend(release) }
                                .disabled(!canSend(release))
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
            }
            .interactiveDismissDisabled(isSubmitting)
            .refreshable { await search() }
            .task { await search() }
            .cargoConfirm($confirmation)
            .sheet(item: $selectedDetail) { detail in CargoTitleDetailView(detail: detail) { _ in } }
        }
    }

    private func canSend(_ release: CargoRemoteSearchResult) -> Bool {
        model.isConnected && !isSubmitting && !release.link.isEmpty
            && (submission == nil || submission?.releaseID == release.id)
    }

    private func confirmSend(_ release: CargoRemoteSearchResult) {
        confirmation = CargoRowConfirmation(title: "Send “\(release.title)” to Put.io?",
            detail: "Cargo will track this release under \(item.title).", button: "Send", destructive: false) {
            Task { await submit(release) }
        }
    }

    private func search() async {
        guard !isSubmitting else { return }
        do {
            let search = try await model.releaseSearch(query: query)
            results = search.results.filter { $0.imdbID == nil || $0.imdbID == "" || $0.imdbID == item.id }
            error = nil
        } catch {
            if results == nil { results = [] }
            self.error = error.localizedDescription
        }
    }

    private func submit(_ release: CargoRemoteSearchResult) async {
        guard !isSubmitting else { return }
        let requestID = submission?.requestID ?? UUID()
        submission = (release.id, requestID)
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await model.submitWatchlistRelease(release, imdbID: item.id, requestID: requestID)
            dismiss()
        } catch {
            self.error = error.localizedDescription
            await model.refresh()
        }
    }
}

struct CargoInboxView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.inbox") private var sort: CargoListSort = .newest

    var body: some View {
        List(sort.ordered(model.snapshot?.syncJobs ?? [], date: { $0.updatedAt }, title: { $0.displayName ?? $0.name })) { job in
                VStack(alignment: .leading, spacing: 4) {
                    CargoMediaLine(
                        title: job.displayName ?? model.displayTitle(for: job.name),
                        subtitle: nil,
                        posterURL: job.posterURL ?? model.posterURL(for: job.name),
                        badge: job.statusLabel,
                        progress: [.queued, .downloading, .importing].contains(job.status) ? job.progress : nil,
                        error: job.errorMessage
                    )
                    if job.status == .needsReview {
                        Button("Organize") {
                            Task { await model.execute(.organizeLocalJob(id: job.id)) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .contextMenu {
                    if job.status == .needsReview {
                        Button("Organize", systemImage: "folder") {
                            Task { await model.execute(.organizeLocalJob(id: job.id)) }
                        }
                        .disabled(!model.isConnected)
                    }
                    if let item = model.libraryMatch(for: job.name) {
                        Button("Reveal in Library", systemImage: "film.stack") { model.requestedLibraryItem = item }
                    }
                    CargoCopyAction(title: "Copy Name", value: job.displayName ?? model.displayTitle(for: job.name))
                }
            }
            .refreshable { await model.refresh() }
            .navigationTitle("Inbox")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { CargoSortMenu(selection: $sort) } }
    }
}

struct CargoSettingsView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var watchlistURL = ""

    var body: some View {
        Form {
                Section("Connection") {
                    Label(model.connectionState.label, systemImage: "network")
                    LabeledContent("Resident", value: model.residentAddress)
                    if let snapshot = model.snapshot {
                        LabeledContent("Updated", value: snapshot.lastUpdated.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                Section("My Watchlist") {
                    TextField("https://www.imdb.com/user/…/watchlist/", text: $watchlistURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Save and refresh") {
                        model.setWatchlistURL(watchlistURL)
                        Task { await model.updatePersonalWatchlist() }
                    }
                    Text("Leave blank to use the resident watchlist. A personal IMDb list applies only to this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let snapshot = model.snapshot, !snapshot.watchlistStatus.isEmpty {
                        Text(snapshot.watchlistStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("About") {
                    LabeledContent("Version", value: CargoAppInfo.version)
                    LabeledContent("Build", value: CargoAppInfo.build)
                    LabeledContent("Commit", value: CargoAppInfo.commit)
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
                    Text("Automatic uses the last screen you played on.")
                }
                Section("Startup") {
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
                }
                if let disk = model.snapshot?.disk {
                    Section("Put.io storage") {
                        CargoDiskStatusView(disk: disk)
                    }
                }
                Section {
                    Button("Refresh") { Task { await model.refresh() } }
                    Button("Disconnect", role: .destructive) { Task { await model.disconnect() } }
                }
                if let lastError = model.lastError {
                    Section("Last error") { Text(lastError).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Settings")
            .onAppear { watchlistURL = model.watchlistURL }
    }
}

struct CargoSubscriptionsView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.subscriptions") private var sort: CargoListSort = .newest
    @State private var confirmation: CargoRowConfirmation?
    @State private var refreshingSchedule = false
    @State private var selectedSeries: CargoTitleDetail?
    @State private var seriesReleaseQuery: String?

    var body: some View {
        List {
            let subscriptions = sort.ordered(model.snapshot?.subscriptions ?? [], date: { $0.createdAt }, title: { $0.title })
            let agenda = model.snapshot?.subscriptionSchedule ?? []
            let byID = Dictionary(uniqueKeysWithValues: subscriptions.map { ($0.id, $0) })
            let upcoming = agenda.filter { $0.isUpcoming && byID[$0.subscriptionID] != nil }
            let scheduledIDs = Set(upcoming.map(\.subscriptionID))
            if !upcoming.isEmpty {
                Section("Upcoming") {
                    ForEach(upcoming) { entry in
                        if let subscription = byID[entry.subscriptionID] {
                            managedSubscriptionRow(subscription, schedule: entry)
                        }
                    }
                }
            }
            let other = subscriptions.filter { !scheduledIDs.contains($0.id) }
            if !other.isEmpty {
                Section(upcoming.isEmpty ? "Following" : "Other Subscriptions") {
                    ForEach(other) { subscription in
                        managedSubscriptionRow(subscription, schedule: agenda.first { $0.subscriptionID == subscription.id })
                    }
                }
            }
            if model.snapshot != nil, subscriptions.isEmpty {
                ContentUnavailableView("No subscriptions", systemImage: "calendar",
                                       description: Text("Follow a show to see upcoming episodes here."))
            }
        }
            .refreshable { await refreshSchedule() }
            .task(id: model.isConnected) { await model.fillMissingSubscriptionSchedules() }
            .navigationTitle("Subscriptions")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    CargoSortMenu(selection: $sort)
                    Button {
                        Task { await refreshSchedule() }
                    } label: {
                        if refreshingSchedule { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(!model.isConnected || refreshingSchedule)
                    .accessibilityLabel("Refresh upcoming schedule")
                }
            }
            .cargoConfirm($confirmation)
            .sheet(item: $selectedSeries) { detail in
                CargoTitleDetailView(detail: detail, dismissesAfterSearch: false) { action in
                    switch action {
                    case .searchReleases(let query):
                        seriesReleaseQuery = query
                    case .playLibraryEpisode(let id, let season, let episode):
                        Task { await model.execute(.playLibraryEpisode(id: id, season: season, episode: episode)) }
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

    private func managedSubscriptionRow(_ subscription: CargoRemoteSubscription, schedule: CargoRemoteSubscriptionSchedule?) -> some View {
        subscriptionRow(subscription, schedule: schedule)
            .contextMenu { subscriptionMenu(subscription) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                unsubscribe(subscription)
                pauseOrResume(subscription)
            }
    }

    @ViewBuilder private func subscriptionRow(_ subscription: CargoRemoteSubscription, schedule: CargoRemoteSubscriptionSchedule?) -> some View {
        if case .series = subscription.kind {
            Button { openSeries(subscription) } label: {
                if let schedule {
                    CargoSubscriptionScheduleRow(entry: schedule, isConnected: model.isConnected)
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        CargoPosterImage(urlString: nil).frame(width: 54)
                        CargoSubscriptionRow(subscription: subscription)
                    }
                }
            }
            .buttonStyle(.plain)
        } else {
            CargoSubscriptionRow(subscription: subscription)
        }
    }

    private func openSeries(_ subscription: CargoRemoteSubscription) {
        guard case .series(let imdbID, let tmdbID, let title, let year) = subscription.kind else { return }
        let poster = model.snapshot?.subscriptionSchedule.first { $0.subscriptionID == subscription.id }?.posterURL
        openSeries(id: subscription.id, title: title, year: year, imdbID: imdbID, tmdbID: tmdbID, posterURL: poster)
    }

    private func openSeries(id: UUID, title: String, year: Int?, imdbID: String, tmdbID: Int, posterURL: String?) {
        let key = tmdbID > 0 ? "tmdb:tv:\(tmdbID)" : imdbID
        let query = year.map { "\(title) \($0)" } ?? title
        selectedSeries = CargoTitleDetail(
            id: id.uuidString, title: title,
            subtitle: [year.map(String.init), "TV"].compactMap { $0 }.joined(separator: " · "),
            posterURL: posterURL, rating: nil, overview: nil, metadataLine: nil,
            action: model.isConnected ? .searchReleases(query: query) : nil,
            subscribeSeries: nil, episodes: [], imdbLiteKey: key
        )
    }

    @ViewBuilder private func subscriptionMenu(_ subscription: CargoRemoteSubscription) -> some View {
        pauseOrResume(subscription)
        switch subscription.kind {
        case .series:
            Button("View Title", systemImage: "info.circle") { openSeries(subscription) }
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
        Button("Unsubscribe", systemImage: "minus.circle", role: .destructive) {
            confirmation = CargoRowConfirmation(title: "Unsubscribe from \(subscription.title)?",
                detail: "Cargo stops following it. Files you already have stay where they are.", button: "Unsubscribe") {
                Task { await model.execute(.removeSubscription(id: subscription.id)) }
            }
        }
        .disabled(!model.isConnected)
    }
}

private struct CargoSubscriptionScheduleRow: View {
    let entry: CargoRemoteSubscriptionSchedule
    let isConnected: Bool

    private var episodeLabel: String? {
        guard let season = entry.season, let episode = entry.episode else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }

    private var freshness: String {
        guard let updatedAt = entry.scheduleUpdatedAt else {
            return isConnected ? "No schedule cached" : "Offline · no cached schedule"
        }
        let relative = updatedAt.formatted(.relative(presentation: .named))
        let stale = Date().timeIntervalSince(updatedAt) > 6 * 60 * 60
        return "\(isConnected ? "Updated" : "Offline · cached") \(relative)\(stale ? " · stale" : "")"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CargoPosterImage(urlString: entry.posterURL)
                .frame(width: 54)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.title)
                        .font(.headline)
                    Spacer(minLength: 8)
                    if entry.paused {
                        Text("Paused")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let episodeLabel {
                    Text([episodeLabel, entry.episodeTitle].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline)
                } else if entry.showStatus?.localizedCaseInsensitiveContains("ended") == true {
                    Text("No upcoming episode · Ended")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No upcoming episode reported")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(entry.status.label)
                    Text("·")
                    Text(formattedAirDate(entry.airDate))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(freshness)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
    }

    private func formattedAirDate(_ value: String?) -> String {
        guard let value else { return "Air date not announced" }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: value) else { return value }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

private extension CargoRemoteSubscription {
    var title: String {
        switch kind {
        case .series(_, _, let title, let year): year.map { "\(title) (\($0))" } ?? title
        case .feed(_, let title, _, _): title
        }
    }
}

private struct CargoSubscriptionRow: View {
    let subscription: CargoRemoteSubscription

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(subscription.title)
                    .font(.headline)
                Spacer()
                Text(subscription.paused ? "Paused" : "Active")
                    .font(.caption)
                    .foregroundStyle(subscription.paused ? .secondary : .primary)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = subscription.lastError, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 3)
    }

    private var detail: String {
        let kind = if case .series = subscription.kind { "Series" } else { "Feed" }
        let checked = subscription.lastCheckedAt.map { "checked \($0.formatted(.relative(presentation: .named)))" } ?? "not checked yet"
        return "\(kind) · \(checked)"
    }
}

struct CargoHistoryView: View {
    @Environment(CargoClientModel.self) private var model
    @AppStorage("cargo.sort.history") private var sort: CargoListSort = .newest
    @State private var showingViews = true
    @State private var query = ""
    @State private var selectedTitle: CargoTitleDetail?
    @State private var confirmation: CargoRowConfirmation?

    private var views: [CargoViewingEvent] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let events = model.snapshot?.personalCatalog.viewingHistory ?? []
        return sort.ordered(events.filter {
            text.isEmpty || $0.title.title.localizedCaseInsensitiveContains(text)
                || $0.episode?.label.localizedCaseInsensitiveContains(text) == true
        }, date: { $0.watchedAt }, title: { $0.title.title })
    }

    var body: some View {
        List {
            Picker("History Type", selection: $showingViews) {
                Text("Viewing").tag(true)
                Text("Activity").tag(false)
            }
            .pickerStyle(.segmented)

            if showingViews {
                TextField("Find a watched title", text: $query)
                if views.isEmpty {
                    ContentUnavailableView("No viewing history", systemImage: "clock",
                                           description: Text("Mark a title or episode as watched to log it here."))
                }
                ForEach(views) { event in viewingRow(event) }
            } else {
                ForEach(sort.ordered(model.snapshot?.history ?? [], date: { $0.date }, title: { $0.title })) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.title).font(.headline)
                            Spacer()
                            Text(entry.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(entry.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    .padding(.vertical, 3)
                    .contextMenu { CargoCopyAction(title: "Copy Entry", value: "\(entry.title) · \(entry.detail)") }
                }
            }
        }
        .refreshable { await model.refresh() }
        .navigationTitle("History")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { CargoSortMenu(selection: $sort) } }
        .cargoConfirm($confirmation)
        .sheet(item: $selectedTitle) { title in
            CargoTitleDetailView(detail: title) { action in
                if case .playLibraryEpisode(let id, let season, let episode) = action {
                    Task { await model.execute(.playLibraryEpisode(id: id, season: season, episode: episode)) }
                }
            }
        }
    }

    private func viewingRow(_ event: CargoViewingEvent) -> some View {
        let available = model.snapshot?.libraryAvailable != false
            && model.snapshot?.library.contains { $0.contains(event.title, episode: event.episode) } == true
        let rating = model.snapshot?.personalCatalog.entry(for: event.title)?.rating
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
                Text(available ? "In Library" : "Unavailable")
                if let rating { Text("Your Rating · \(rating) / 5") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove Viewing Entry…", systemImage: "trash", role: .destructive) {
                confirmation = CargoRowConfirmation(
                    title: "Remove this viewing entry?",
                    detail: event.watchedAt.formatted(date: .abbreviated, time: .shortened),
                    button: "Remove"
                ) {
                    model.executeWithUndo(.viewingEntry(event.id), command: .editPersonalCatalog(.removeViewingEvent(id: event.id)))
                }
            }
            .disabled(!model.isConnected)
        }
    }
}
