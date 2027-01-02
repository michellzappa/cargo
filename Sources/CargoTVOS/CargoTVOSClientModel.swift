import CargoRemoteKit
import Foundation
import Observation
import Security
import TVServices
import UIKit

/// One observable slot per title key, so loading details for one tile invalidates only the views
/// that read that key instead of every tile on screen.
@MainActor
@Observable
private final class CargoTitleDetailCell {
    var value: CargoIMDbLiteTitle?
}

@MainActor
@Observable
final class CargoTVOSClientModel {
    var snapshot: CargoRemoteSnapshot?
    var pairingInput: String
    var residentAddress: String
    var residentName: String?
    var isConnecting = false
    /// True while a refresh runs. A Retry from the connection toast uses it.
    private(set) var isRefreshing = false
    /// The one connection toast. `CargoTVOSToastHost` feeds it `toastInput`.
    let connectionToasts = CargoConnectionToastController()
    /// The undo queue of a Trash. `CargoTVOSToastHost` shows its Undo toast.
    let undoQueue = CargoUndoQueue()
    /// A short notice in the same toast stack, for example a refresh that failed. It clears itself.
    private(set) var noticeToast: CargoToast?
    var connectionError: String?
    var playbackError: String?
    var playbackSession: CargoRemotePlaybackSession?
    var playbackStartPosition: Double?
    var playerController: CargoPlayerCore?
    var screenName: String
    /// Library item the Top Shelf asked to open. The Library tab consumes it.
    var pendingTitleID: String?
    var actionError: String?
    /// An extension title action the home view shows in a sheet (ADR 0004).
    var extensionActionRequest: CargoExtensionActionRequest?
    /// An opened pairing link waits here until the person clicks Pair.
    var pairingLinkConfirmation: CargoPairingLinkConfirmation?
    /// True while a token is saved. The TV then reconnects and never shows pairing.
    private(set) var hasSavedResident: Bool
    private(set) var lastRefreshAt: Date?
    /// Last revision of the resident's event feed. Nil means unknown: the next poll asks without `since`.
    private var eventRevision: UInt64?
    /// The run of the resident that `eventRevision` belongs to.
    private var eventEpoch: String?
    /// The title or episode whose playback start is in flight.
    private(set) var pendingPlaybackKey: String?
    /// Counts playback starts. Only the newest one may open the player.
    @ObservationIgnored private var playbackStartCount = 0
    /// My services from the resident, in the order mz set. The sidebar lists them first.
    private(set) var myServices: [CargoMyService] = []
    /// Declarative Discover and extension destinations for the Destinations sidebar and hub.
    private(set) var destinations: [CargoDestinationSummary] = []
    /// The resident's TMDB watch region, for example `GB`. Nil until the services load.
    private(set) var servicesRegion: String?
    /// Title details from the resident (backdrop, runtime, genres), by title key.
    /// Stored per-key in observable cells so one load does not invalidate every tile on screen.
    @ObservationIgnored private var titleDetailCells: [String: CargoTitleDetailCell] = [:]
    @ObservationIgnored private var titleDetailTasks: [String: Task<CargoIMDbLiteTitle?, Never>] = [:]
    let codePairing = CargoTVOSCodePairing()

    @ObservationIgnored private var isAppActive = true
    /// True when the last connect failed because the resident refused the token.
    @ObservationIgnored private var tokenRejected = false
    /// The screen role: command long-poll, state reports and command rules (CargoRemoteKit).
    @ObservationIgnored private var screen: CargoScreenChannel!
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    private var api: CargoRemoteAPIClient?
    private(set) var presence: CargoRemotePresence?
    private var pollTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var playbackConnections: [String: PlaybackConnection] = [:]
    private let clientID: UUID
    private let credentials = CargoTVOSCredentials()
    private let sharedCredentials = CargoSharedCredentialStore()
    private var pendingLink: CargoDeepLink?
    private let topShelfCache = CargoTopShelfCacheStore()
    private let savedSnapshot = CargoTVOSSavedSnapshot()
    /// True after the first connect of a launch from saved data failed. The sidebar
    /// then says Not connected instead of Connecting.
    private(set) var restoreFailed = false

    private struct PlaybackConnection {
        let api: CargoRemoteAPIClient
        let itemID: String
        let season: Int?
        let episode: Int?
        var sequence: UInt64 = 0
    }

    init() {
        let address = UserDefaults.standard.string(forKey: "residentAddress") ?? ""
        residentAddress = address
        pairingInput = address
        clientID = UserDefaults.standard.string(forKey: "clientID").flatMap(UUID.init) ?? UUID()
        UserDefaults.standard.set(clientID.uuidString, forKey: "clientID")
        screenName = Self.storedScreenName()
        residentName = UserDefaults.standard.string(forKey: "residentName")
        hasSavedResident = CargoSharedCredentialStore().read() != nil
            || (!address.isEmpty && CargoTVOSCredentials().readToken()?.isEmpty == false)
        screen = CargoScreenChannel(clientID: clientID, platform: "tvOS")
        screen.host = self
        // A paired TV opens Home at once from the last saved snapshot.
        if hasSavedResident { snapshot = savedSnapshot.read() }
        codePairing.onApproved = { [weak self] address, token in
            guard let self else { return nil }
            await self.connect(address: address, token: token)
            return self.isConnected ? nil : (self.connectionError ?? "Cargo could not connect.")
        }
    }

    private static func storedScreenName() -> String {
        let stored = UserDefaults.standard.string(forKey: "screenName")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? UIDevice.current.name : stored
    }

    var isConnected: Bool { api != nil && snapshot != nil }

    /// True while Home shows the saved snapshot of an earlier launch and the resident
    /// has not answered yet. Actions need the resident and stay off.
    var isShowingSavedData: Bool { api == nil && snapshot != nil }

    /// True during the first connect of a launch from saved data. Home shows the
    /// saved data in full colour, as Apple's own apps do; only the toast tells.
    var isWaitingForResident: Bool { isShowingSavedData && !restoreFailed }

    /// What the connection toast rule reads. The pairing and reconnect screens
    /// own the first connect: until a snapshot arrives, no toast shows.
    var toastInput: CargoConnectionToastRule.Input {
        let phase: CargoLinkPhase
        if isConnecting || (isRefreshing && connectionError != nil) {
            phase = .connecting
        } else {
            phase = connectionError == nil ? .connected : .down
        }
        return .init(
            phase: phase, residentName: residentName, hasSnapshot: snapshot != nil,
            isFirstConnect: snapshot == nil, isRestoring: isShowingSavedData
        )
    }

    /// The Library without the titles that wait in the Trash undo queue or pending Trash queue.
    private var visibleLibrary: [CargoRemoteLibraryItem] {
        (snapshot?.visibleLibrary ?? []).filter { !isTrashQueued($0.id) }
    }

    var libraryItems: [CargoRemoteLibraryItem] {
        let source = visibleLibrary
        if let titleOrder, titleOrder.source == source { return titleOrder.sorted }
        let sorted = source.sorted {
            let left = $0.title.localizedStandardCompare($1.title)
            return left == .orderedSame ? ($0.year ?? 0) > ($1.year ?? 0) : left == .orderedAscending
        }
        titleOrder = (source, sorted)
        return sorted
    }

    /// The last title order. A view reads `libraryItems` many times in one pass, and the
    /// localized sort of the whole Library is slow on an Apple TV (#232).
    @ObservationIgnored private var titleOrder: (source: [CargoRemoteLibraryItem], sorted: [CargoRemoteLibraryItem])?
    @ObservationIgnored private var recentlyAddedOrder: (source: [CargoRemoteLibraryItem], sorted: [CargoRemoteLibraryItem])?
    @ObservationIgnored private var libraryIndex: (source: [CargoRemoteLibraryItem], byID: [String: CargoRemoteLibraryItem])?
    @ObservationIgnored private var continueWatchingCache: (generatedAt: Date?, hidden: Set<CargoUndoAction>, entries: [CargoContinueWatchingEntry])?
    @ObservationIgnored private var leavingSoonCache: (generatedAt: Date?, hidden: Set<CargoUndoAction>, items: [CargoRemoteLibraryItem])?
    @ObservationIgnored var watchlistCache: (
        bookmarks: [CargoIMDbLiteBookmark],
        watchlist: [CargoRemoteWatchlistItem],
        catalog: CargoPersonalCatalog,
        hits: [CargoIMDbLiteSearchHit]
    )?

    /// The shelves beside Movies and TV Shows. Empty on a resident that has none.
    var shelves: [CargoShelf] { snapshot?.shelves ?? [] }

    /// The downloaded YouTube videos for the Home row, newest first.
    func recentVideos(limit: Int = 20) -> [CargoRemoteLibraryItem] {
        // YouTube downloads only. Local videos (the Practice shelf) have no video ID and stay on their shelf.
        Array(recentlyAdded.lazy.filter { $0.kind == .video && $0.videoID != nil }.prefix(limit))
    }

    var recentlyAdded: [CargoRemoteLibraryItem] {
        let source = visibleLibrary
        if let recentlyAddedOrder, recentlyAddedOrder.source == source { return recentlyAddedOrder.sorted }
        let sorted = source.sorted { $0.addedAt > $1.addedAt }
        recentlyAddedOrder = (source, sorted)
        return sorted
    }

    /// Home hides completed titles, videos (they have their own row) and titles on a shelf with Show in
    /// All and Home off. Returns at most `limit` visible items. Filter before the limit, so a run of new
    /// videos cannot empty the row.
    func recentlyAddedForHome(kind: CargoRemoteLibraryKind? = nil, limit: Int = 20) -> [CargoRemoteLibraryItem] {
        guard limit > 0 else { return [] }
        let items = recentlyAdded.filter { item in
            guard item.kind != .video, showsInHome(item) else { return false }
            if let kind { return item.kind == kind }
            return true
        }
        guard let snapshot else { return Array(items.prefix(limit)) }
        return Array(items.lazy.filter {
            CargoTitleVisibility.showsWhenHidingWatched($0, snapshot: snapshot)
        }.prefix(limit))
    }

    /// False for a title on a shelf with Show in All and Home off, such as Practice.
    func showsInHome(_ item: CargoRemoteLibraryItem) -> Bool {
        CargoShelf.showsInHome(shelfID: item.shelfID, shelves: shelves)
    }

    /// The titles that leave the SSD in the next 7 days, the soonest first.
    var leavingSoon: [CargoRemoteLibraryItem] {
        let generatedAt = snapshot?.generatedAt
        let hidden = undoQueue.hidden
        if let cached = leavingSoonCache, cached.generatedAt == generatedAt, cached.hidden == hidden {
            return cached.items
        }
        let items: [CargoRemoteLibraryItem] = (snapshot?.libraryCleanup?.leavingSoon(at: Date()) ?? []).compactMap { title in
            guard !isTrashQueued(title.id) else { return nil }
            return libraryItem(id: title.id)
        }
        leavingSoonCache = (generatedAt, hidden, items)
        return items
    }

    /// "Leaves 12 Dec 2026" for a title in the window. Nil for any other title.
    func leavingBadge(_ item: CargoRemoteLibraryItem) -> CargoStatusLabel? {
        snapshot?.libraryCleanup?.badgeLabel(forLibraryItem: item.id)
    }

    /// The page line of a done title, and whether the page offers Keep.
    func cleanupLine(_ item: CargoRemoteLibraryItem) -> (text: String, canKeep: Bool)? {
        guard let report = snapshot?.libraryCleanup, let line = report.pageLine(forLibraryItem: item.id) else { return nil }
        return (line, report.canKeep(forLibraryItem: item.id))
    }

    func setKeepForever(_ title: CargoPersonalTitle, _ keep: Bool) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.execute(.editPersonalCatalog(.setKeepForever(title: title, keep: keep)))
        } catch {
            actionError = error.localizedDescription
        }
    }

    // MARK: Library Trash (the undo queue of Mac and iPhone)

    /// True while a Trash waits in the undo queue or runs. Lists hide the title at once.
    func isTrashQueued(_ itemID: String) -> Bool {
        undoQueue.hides(.libraryTrash(itemID))
    }

    /// The resident's Trash request for a title that waits, for example for a Theater link.
    func pendingTrash(for item: CargoRemoteLibraryItem) -> CargoLibraryTrashRequest? {
        snapshot?.pendingLibraryTrash.first { $0.libraryItemID == item.id }
    }

    /// Hides the title, shows Undo for 6 seconds, then asks the resident for a Trash plan
    /// and confirms it. A series moves with all its seasons. A failure shows in the action alert.
    /// Returns false when the title did not enter the undo queue.
    @discardableResult
    func trashWithUndo(_ item: CargoRemoteLibraryItem) -> Bool {
        guard let api, isConnected else {
            actionError = "Connect to Cargo and try again."
            return false
        }
        let message = CargoLibraryTrashPlan.pendingMessage(title: item.title, isSeries: item.kind == .show)
        undoQueue.enqueue(.libraryTrash(item.id), message: message) { [weak self] in
            guard let self else { return }
            guard self.api === api, self.isConnected else {
                self.actionError = "Cargo did not move \(item.title) to Trash because the connection changed."
                return
            }
            do {
                let prepared = try await api.execute(.prepareLibraryTrash(id: item.id))
                guard let plan = prepared.libraryTrashPlan else {
                    self.actionError = "The resident did not return a Trash plan for \(item.title)."
                    return
                }
                self.snapshot = try await api.execute(.confirmLibraryTrash(planID: plan.id))
            } catch {
                self.actionError = "Cargo could not move \(item.title) to Trash. \(error.localizedDescription)"
            }
        }
        return true
    }

    func cancelTrash(_ request: CargoLibraryTrashRequest) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.execute(.cancelLibraryTrash(id: request.id))
        } catch {
            actionError = error.localizedDescription
        }
    }

    var continueWatching: [CargoContinueWatchingEntry] {
        let generatedAt = snapshot?.generatedAt
        let hidden = undoQueue.hidden
        if let cached = continueWatchingCache, cached.generatedAt == generatedAt, cached.hidden == hidden {
            return cached.entries
        }
        let entries = (snapshot?.continueWatching ?? []).filter { !isTrashQueued($0.libraryItem.id) }
        continueWatchingCache = (generatedAt, hidden, entries)
        return entries
    }

    // MARK: Episodes and next up (the rule lives in CargoRemoteKit)

    func libraryEpisodes(of item: CargoRemoteLibraryItem) -> [CargoEpisodeKey] {
        snapshot?.libraryEpisodes(of: item) ?? []
    }

    func isWatched(_ item: CargoRemoteLibraryItem, episode: CargoEpisodeKey? = nil) -> Bool {
        snapshot?.isWatched(item, episode: episode) == true
    }

    func nextUp(for item: CargoRemoteLibraryItem) -> CargoNextUp {
        snapshot?.nextUp(for: item) ?? .init(episode: nil, progress: nil, date: nil)
    }

    /// The episode after the one that plays now, when it is on the SSD.
    func nextEpisode(after controller: CargoPlayerCore) -> CargoEpisodeKey? {
        controller.itemID.flatMap { itemID in snapshot?.nextLibraryEpisode(itemID: itemID, season: controller.session.season, episode: controller.session.episode) }
    }

    func libraryItem(id: String) -> CargoRemoteLibraryItem? {
        guard let library = snapshot?.library else { return nil }
        if let libraryIndex, libraryIndex.source == library { return libraryIndex.byID[id] }
        let byID = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        libraryIndex = (library, byID)
        return byID[id]
    }

    // MARK: Title details and title state

    private func detailCell(forKey key: String) -> CargoTitleDetailCell {
        if let cell = titleDetailCells[key] { return cell }
        let cell = CargoTitleDetailCell()
        titleDetailCells[key] = cell
        return cell
    }

    func details(for item: CargoRemoteLibraryItem) -> CargoIMDbLiteTitle? {
        item.personalTitle?.key.flatMap { detailCell(forKey: $0).value }
    }

    /// Loads backdrop, runtime and genres once per title from the resident's
    /// title endpoint, the one the iPhone title page uses.
    func loadDetails(for item: CargoRemoteLibraryItem) async {
        guard let key = item.personalTitle?.key else { return }
        await loadDetails(key: key, expectedTMDBID: item.metadata?.tmdbID)
    }

    func details(forHit hit: CargoIMDbLiteSearchHit) -> CargoIMDbLiteTitle? {
        detailCell(forKey: hit.id).value
    }

    /// Backdrop, runtime and genres of a Discover or Upcoming title, once per title.
    func loadDetails(forHit hit: CargoIMDbLiteSearchHit) async {
        await loadDetails(key: hit.id, expectedTMDBID: hit.tmdbID)
    }

    private func loadDetails(key: String, expectedTMDBID: Int?) async {
        if detailCell(forKey: key).value != nil { return }
        if let running = titleDetailTasks[key] {
            _ = await running.value
            return
        }
        guard let api, isConnected else { return }
        let task = Task<CargoIMDbLiteTitle?, Never> {
            try? await api.imdbLiteTitle(key: key)
        }
        titleDetailTasks[key] = task
        let result = await task.value
        titleDetailTasks[key] = nil
        guard let result, result.tmdbID == expectedTMDBID else { return }
        detailCell(forKey: key).value = result
        if let backdropURL = CargoTVOSTheme.imageURL(result.backdropURL, width: "w780") {
            Task.detached(priority: .utility) {
                _ = await CargoArtworkStore.shared.image(for: backdropURL)
            }
        }
    }

    /// The shared state of a title: the same value the Mac and iPhone read.
    func titleState(for item: CargoRemoteLibraryItem) -> CargoTitleState? {
        snapshot?.titleState(for: item.personalTitle)
    }

    func isOnWatchlist(_ item: CargoRemoteLibraryItem) -> Bool {
        titleState(for: item)?.onWatchlist == true
    }

    func isNotInterested(_ item: CargoRemoteLibraryItem) -> Bool {
        titleState(for: item)?.isNotInterested == true
    }

    func setNotInterested(_ title: CargoPersonalTitle, _ notInterested: Bool) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.execute(.editPersonalCatalog(.setNotInterested(
                title: title, notInterested: notInterested, requestID: UUID()
            )))
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Logs one more watch of a watched title. Its watched date stays.
    func recordRewatch(_ title: CargoPersonalTitle) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.execute(.editPersonalCatalog(.recordRewatch(
                title: title, episode: nil, requestID: UUID()
            )))
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Dismisses the imported IMDb row of a title. The IMDb list and the Library do not change.
    func setDismissed(_ title: CargoPersonalTitle) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.execute(.editPersonalCatalog(.setDismissed(title: title, dismissed: true)))
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Discover hides what the shared visibility rule hides. The state is live, so a title leaves at once.
    func isVisibleInDiscover(_ hit: CargoIMDbLiteSearchHit, showWatched: Bool) -> Bool {
        // A film list shows every film, watched ones too.
        if hit.rankLabel != nil { return true }
        guard let state = snapshot?.titleState(for: hit.personalTitle) else { return true }
        return CargoTitleVisibility.isVisible(state, in: .discover, showWatched: showWatched)
    }

    /// The state a Get page reads: the served state plus the transfer stage, so the page keeps one
    /// button from Get to Play.
    func pageState(for hit: CargoIMDbLiteSearchHit) -> CargoTitleState? {
        guard let snapshot, let ref = hit.personalTitle.ref else { return nil }
        return snapshot.pageState(for: ref, title: hit.title, year: hit.year, libraryItemID: hit.libraryItemID)
    }

    func setWatched(_ item: CargoRemoteLibraryItem, episode: CargoEpisodeKey? = nil, watched: Bool) async {
        guard let api, isConnected, let title = item.personalTitle else { return }
        do {
            snapshot = try await api.execute(.editPersonalCatalog(.setWatched(
                title: title, episode: episode?.personalEpisode, watched: watched, requestID: UUID()
            )))
        } catch {
            actionError = error.localizedDescription
        }
    }

    func setOnWatchlist(_ hit: CargoIMDbLiteSearchHit, saved: Bool) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.setIMDbLiteBookmark(
                CargoIMDbLiteBookmarkRequest(key: hit.id, title: saved ? hit : nil, isSaved: saved)
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    func setWatched(_ title: CargoPersonalTitle, watched: Bool) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.execute(.editPersonalCatalog(.setWatched(
                title: title, episode: nil, watched: watched, requestID: UUID()
            )))
        } catch {
            actionError = error.localizedDescription
        }
    }

    func setOnWatchlist(_ item: CargoRemoteLibraryItem, saved: Bool) async {
        guard let api, isConnected, let hit = item.personalTitle?.watchlistHit else { return }
        do {
            snapshot = try await api.setIMDbLiteBookmark(
                CargoIMDbLiteBookmarkRequest(key: hit.id, title: saved ? hit : nil, isSaved: saved)
            )
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Follows or unfollows a series on the resident.
    func toggleFollow(_ title: CargoPersonalTitle) async {
        guard let api, isConnected, let ref = title.ref, title.mediaType == .tv else { return }
        do {
            if let existing = snapshot?.subscriptions.series(matching: ref) {
                snapshot = try await api.execute(.removeSubscription(id: existing.id))
            } else {
                snapshot = try await api.execute(.addSeriesSubscription(
                    imdbID: title.imdbID,
                    tmdbID: title.tmdbID,
                    title: title.title,
                    year: title.year,
                    backfill: .newOnly
                ))
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    // MARK: Connection

    /// Connects with the saved token. Pairing (Bonjour browsing and a pairing request) starts only
    /// when this restore fails for good: no usable saved credentials, or the resident refuses the
    /// token. A resident that does not answer is not a failure: the reconnect screen tries again.
    func restoreConnection() async {
        guard api == nil, hasSavedResident else { return }
        migrateCredentialsToSharedGroup()
        let stored = sharedCredentials.read()
        let address = stored?.address ?? residentAddress
        guard !address.isEmpty, let token = stored?.token ?? credentials.readToken(), !token.isEmpty else {
            hasSavedResident = false
            dropSavedSnapshot()
            return
        }
        await connect(address: address, token: token)
        guard !isConnected else { return }
        restoreFailed = true
        if tokenRejected {
            connectionError = "\(residentName ?? "The resident") no longer accepts this Apple TV. Pair it again."
            hasSavedResident = false
            dropSavedSnapshot()
        }
    }

    /// The Retry of the connection toast: a new connect while Home shows saved data, else a refresh.
    func retryConnection() async {
        if api == nil {
            await restoreConnection()
        } else {
            await refresh()
        }
    }

    /// Without a resident, saved data has no use: the TV shows pairing.
    private func dropSavedSnapshot() {
        savedSnapshot.clear()
        if api == nil { snapshot = nil }
    }

    func connectFromPairingInput() async {
        let value = pairingInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = CargoPairingLink(parsing: value) {
            await connect(address: link.serverURL, token: link.token)
        } else {
            await connect(address: value, token: sharedCredentials.read()?.token ?? credentials.readToken() ?? "")
        }
    }

    /// An opened pairing link never changes the resident without a click
    /// (cargo#381). The question names the link's host and the current resident.
    private func askToPair(_ link: CargoPairingLink) {
        guard let confirmation = CargoPairingLinkConfirmation(
            link: link,
            device: "Apple TV",
            currentAddress: hasSavedResident ? residentAddress : nil,
            currentName: hasSavedResident ? residentName : nil
        ) else {
            connectionError = "This pairing link has no valid Mac address."
            return
        }
        pairingLinkConfirmation = confirmation
    }

    func confirmPairingLink(_ confirmation: CargoPairingLinkConfirmation) async {
        pairingLinkConfirmation = nil
        await connect(address: confirmation.link.serverURL, token: confirmation.link.token)
    }

    private func connect(address: String, token: String) async {
        guard !isConnecting else { return }
        isConnecting = true
        connectionError = nil
        tokenRejected = false
        defer { isConnecting = false }

        guard let baseURL = Self.baseURL(from: address) else {
            connectionError = "Enter a valid Cargo pairing link or resident address."
            return
        }
        guard !token.isEmpty else {
            connectionError = "Enter the Cargo pairing link from your resident Mac."
            return
        }

        let remote = CargoRemoteAPIClient(baseURL: baseURL, token: token, clientID: clientID)
        CargoResidentAddress.baseURL = baseURL
        var registeredPresence = false
        do {
            let health = try await remote.health()
            guard health.apiVersion == "v1" else {
                connectionError = "This resident uses an unsupported Cargo API version."
                return
            }
            let remotePresence = try await remote.registerPresence(
                CargoRemotePresenceRegistration(id: clientID, name: screenName, platform: "tvOS")
            )
            registeredPresence = true
            let remoteSnapshot = try await remote.snapshot()
            try saveCredentials(address: baseURL.absoluteString, token: token)

            api = remote
            eventRevision = nil
            presence = remotePresence
            snapshot = remoteSnapshot
            residentAddress = baseURL.absoluteString
            residentName = remotePresence.residentName
            pairingInput = residentAddress
            hasSavedResident = true
            lastRefreshAt = Date()
            UserDefaults.standard.set(residentAddress, forKey: "residentAddress")
            UserDefaults.standard.set(remotePresence.residentName, forKey: "residentName")
            startPolling()
            startScreen()
            persistSnapshot()
            consumePendingLink()
        } catch {
            if registeredPresence { _ = try? await remote.unregisterPresence(clientID: clientID) }
            connectionError = error.localizedDescription
            tokenRejected = Self.isTokenRejected(error)
        }
    }

    /// The resident answered 401: it no longer knows the token, for example after a revoke.
    private static func isTokenRejected(_ error: Error) -> Bool {
        if case CargoRemoteAPIClient.ClientError.api(let apiError) = error {
            return apiError.code == "unauthorized"
        }
        return false
    }

    func forgetResident() async {
        pollTask?.cancel()
        pollTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        screen.disconnect()
        playbackSession = nil
        playerController = nil
        if let api, presence != nil {
            _ = try? await api.unregisterPresence(clientID: clientID)
        }
        api = nil
        eventRevision = nil
        presence = nil
        snapshot = nil
        residentName = nil
        residentAddress = ""
        pairingInput = ""
        hasSavedResident = false
        lastRefreshAt = nil
        titleDetailTasks.values.forEach { $0.cancel() }
        titleDetailTasks.removeAll()
        titleDetailCells.values.forEach { $0.value = nil }
        titleDetailCells.removeAll()
        connectionError = nil
        UserDefaults.standard.removeObject(forKey: "residentAddress")
        UserDefaults.standard.removeObject(forKey: "residentName")
        credentials.deleteToken()
        sharedCredentials.delete()
        topShelfCache.clear()
        savedSnapshot.clear()
        restoreFailed = false
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    /// Reads the snapshot again. The lists keep their items and focus: only the data changes.
    /// Returns the error message when the refresh fails, nil when it succeeds.
    @discardableResult
    func refresh() async -> String? {
        guard let api else { return "Cargo is not connected." }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            async let presenceRequest = api.presence()
            async let snapshotRequest = api.snapshot()
            let (newPresence, newSnapshot) = try await (presenceRequest, snapshotRequest)
            presence = newPresence
            residentName = newPresence.residentName
            if snapshot != newSnapshot { snapshot = newSnapshot }
            eventRevision = nil
            lastRefreshAt = Date()
            connectionError = nil
            persistSnapshot()
            return nil
        } catch {
            // One failed request is not an outage. Report down only after the
            // resident fails its health checks. Keep the old snapshot.
            let outage = await api.confirmOutage(after: error)
            guard self.api === api, !Task.isCancelled else { return error.localizedDescription }
            connectionError = outage ? error.localizedDescription : nil
            return error.localizedDescription
        }
    }

    /// The Refresh button of a list. A second press while a refresh runs does nothing. A failure
    /// shows in the toast stack. While the connection toast already reports the outage, no second toast shows.
    func refreshFromUser() async {
        guard !isRefreshing else { return }
        guard let message = await refresh() else { return }
        guard connectionError == nil else { return }
        showNotice(.error(id: "refresh", message: "Cargo could not refresh. \(message)"))
    }

    /// Shows a notice in the toast stack and clears it after its time.
    func showNotice(_ toast: CargoToast) {
        noticeTask?.cancel()
        noticeToast = toast
        guard case .after(let seconds) = toast.dismissal else { return }
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.noticeToast?.id == toast.id else { return }
            self.noticeToast = nil
        }
    }

    /// Re-reads who is connected. The Devices list calls it while it is visible.
    func refreshPresence() async {
        guard let api, let fresh = try? await api.presence(), self.api === api else { return }
        presence = fresh
    }

    /// The Devices list: the resident, connected devices and known screens.
    var deviceList: [CargoDeviceListItem] {
        guard let presence else { return [] }
        return CargoDeviceListItem.build(
            presence: presence,
            players: snapshot?.players ?? [],
            thisDeviceID: clientID,
            thisDeviceTag: "This Apple TV"
        )
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        guard let api, isConnected else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        let result = try await api.imdbLiteSeason(tmdbID: tmdbID, season: season)
        guard result.tmdbID == tmdbID, result.seasonNumber == season else {
            throw CargoRemoteAPIClient.ClientError.malformedResponse
        }
        return result
    }

    func playbackPosition(itemID: String, season: Int? = nil, episode: Int? = nil) -> Double? {
        guard let position = snapshot?.playbackProgress.first(where: {
            $0.libraryItemID == itemID && $0.season == season && $0.episode == episode
        })?.positionSeconds,
              position > 0, position <= 86_400 else { return nil }
        return position
    }

    static func playbackKey(itemID: String, episode: CargoEpisodeKey?) -> String {
        episode.map { "\(itemID):\($0.label)" } ?? itemID
    }

    /// The other screen that plays the title now, for its title page.
    func playingScreen(for state: CargoTitleState) -> CargoRemotePlayerState? {
        guard isConnected else { return nil }
        return CargoScreenList.playingScreen(for: state, among: snapshot?.players ?? [], excluding: clientID)
    }

    /// True while Play on the poster of this title starts.
    func isStarting(_ item: CargoRemoteLibraryItem) -> Bool {
        guard let pendingPlaybackKey else { return false }
        return pendingPlaybackKey == Self.playbackKey(itemID: item.id, episode: nextUp(for: item).episode)
    }

    /// Plays from a click on the TV. A second click on the same title while it
    /// starts does nothing. A click on another title replaces the first start.
    /// `startAt: 0` starts over.
    func play(_ item: CargoRemoteLibraryItem, episode: CargoEpisodeKey? = nil, startAt: Double? = nil) async {
        let key = Self.playbackKey(itemID: item.id, episode: episode)
        guard pendingPlaybackKey != key else { return }
        await startPlayback(
            itemID: item.id, season: episode?.season, episode: episode?.episode, startAt: startAt, pendingKey: key
        )
    }

    /// The newest start wins: an older one that the resident answers late never opens the player.
    func startPlayback(
        itemID: String,
        season: Int? = nil,
        episode: Int? = nil,
        startAt: Double? = nil,
        issuedBy: String? = nil,
        pendingKey: String? = nil
    ) async {
        playbackStartCount += 1
        let start = playbackStartCount
        pendingPlaybackKey = pendingKey
        defer { if start == playbackStartCount { pendingPlaybackKey = nil } }
        guard let api, isConnected else {
            playbackError = "Cargo cannot reach \(residentName ?? "your Mac"). Check that the Mac is awake and Cargo is open."
            return
        }
        do {
            let session = try await api.createPlaybackSession(
                itemID: itemID, season: season, episode: episode, capabilities: .thisDevice,
                audioTrack: CargoSessionAudio.rememberedTrack(
                    for: CargoSubtitleChoiceMemory.key(itemID: itemID, season: season, episode: episode)
                )
            )
            guard self.api === api, isConnected, start == playbackStartCount else {
                try? await api.revokePlaybackSession(id: session.id)
                return
            }
            playbackConnections[session.id] = PlaybackConnection(api: api, itemID: itemID, season: season, episode: episode)
            let position = startAt ?? playbackPosition(itemID: itemID, season: season, episode: episode)
            playbackStartPosition = (position ?? 0) > 0 ? position : nil
            let controller = CargoPlayerCore(session: session, itemID: itemID, platform: "tvOS")
            controller.onFailure = { report in
                Task { try? await api.reportPlaybackError(report) }
            }
            controller.onHealth = { report in
                Task { try? await api.reportPlaybackHealth(report) }
            }
            if let issuedBy, !issuedBy.isEmpty { controller.showBanner("Playing from \(issuedBy)") }
            // A timed sleep timer outlives one episode. "End of episode" does not.
            if let carried = playerController?.sleepTimer, !carried.atEndOfItem { controller.sleepTimer = carried }
            playerController = controller
            playbackSession = session
            playbackError = nil
            screen.report(force: true)
        } catch {
            guard start == playbackStartCount else { return }
            playbackError = error.localizedDescription
            screen.reportError(error.localizedDescription)
            screen.report(force: true, pending: (itemID, season, episode))
        }
    }

    @discardableResult
    func savePlaybackPosition(
        _ session: CargoRemotePlaybackSession,
        position: Double,
        completed: Bool
    ) async -> Bool {
        guard var connection = playbackConnections[session.id] else { return false }
        connection.sequence += 1
        playbackConnections[session.id] = connection
        let update = CargoRemotePlaybackProgressUpdate(
            playbackSessionID: session.id,
            sequence: connection.sequence,
            positionSeconds: position,
            completed: completed
        )
        guard let result = try? await connection.api.updatePlaybackProgress(update) else { return false }
        residentAnswered(connection.api)
        guard result.accepted else { return false }
        if playbackConnections[session.id]?.sequence == connection.sequence, api === connection.api,
           var current = snapshot {
            current.playbackProgress.removeAll {
                $0.libraryItemID == connection.itemID && $0.season == connection.season && $0.episode == connection.episode
            }
            if let progress = result.progress { current.playbackProgress.append(progress) }
            snapshot = current
        }
        return true
    }

    /// Replaces a lost playback session (#195). The resident forgot it, most
    /// often after a restart. The new session plays the same item from
    /// `position`. The player stays on screen: the cover keys on the session,
    /// so only the player view inside it changes. Returns false when the
    /// resident refuses a new session. The old player then shows its failure.
    /// The subtitle search of the open player (cargo#481), on the resident of the session.
    func subtitleSearchService(for controller: CargoPlayerCore) -> CargoSubtitleSearchService {
        let sessionID = controller.session.id
        let target = CargoSubtitleTarget(playbackSessionID: sessionID)
        return CargoSubtitleSearchService(
            search: { [weak self] language in
                guard let api = self?.playbackConnections[sessionID]?.api ?? self?.api else {
                    throw CargoRemoteAPIClient.ClientError.invalidResponse
                }
                return try await api.searchSubtitles(target, language: language)
            },
            get: { [weak self] fileID, language in
                guard let api = self?.playbackConnections[sessionID]?.api ?? self?.api else {
                    throw CargoRemoteAPIClient.ClientError.invalidResponse
                }
                return try await api.getSubtitle(target, fileID: fileID, language: language)
            }
        )
    }

    /// A new session at `position` for a subtitle the resident just saved (cargo#481) or
    /// another audio track. A running HLS stream cannot change its tracks. This is not a recovery.
    func reloadPlayback(from old: CargoPlayerCore, at position: Double, message: String) async -> Bool {
        await recoverPlayback(from: old, at: position, reloadMessage: message)
    }

    func recoverPlayback(from old: CargoPlayerCore, at position: Double, reloadMessage: String? = nil) async -> Bool {
        guard let api, let connection = playbackConnections[old.session.id],
              playerController === old else { return false }
        guard let session = try? await api.createPlaybackSession(
            itemID: connection.itemID, season: connection.season, episode: connection.episode,
            capabilities: .thisDevice, audioTrack: CargoSessionAudio.rememberedTrack(for: old.choiceKey)
        ), self.api === api, playerController === old else { return false }
        playbackConnections.removeValue(forKey: old.session.id)
        playbackConnections[session.id] = PlaybackConnection(
            api: api, itemID: connection.itemID, season: connection.season, episode: connection.episode
        )
        let controller = CargoPlayerCore(session: session, itemID: old.itemID ?? connection.itemID, platform: "tvOS")
        controller.onFailure = old.onFailure
        controller.onHealth = old.onHealth
        controller.sleepTimer = old.sleepTimer
        controller.recoveries = old.recoveries + (reloadMessage == nil ? 1 : 0)
        controller.isReconnecting = true
        controller.reloadMessage = reloadMessage
        // A new live session has its own window. It starts at the live edge.
        playbackStartPosition = position > 0 && !session.isLiveStream ? position : nil
        playerController = controller
        playbackSession = session
        screen.report(force: true)
        // The resident lost the old session. A revoke is harmless if it kept it.
        Task { try? await api.revokePlaybackSession(id: old.session.id) }
        return true
    }

    func closePlayback(_ session: CargoRemotePlaybackSession) async {
        guard let connection = playbackConnections.removeValue(forKey: session.id) else { return }
        if playbackSession?.id == session.id {
            playbackSession = nil
            playbackStartPosition = nil
        }
        if playerController?.session.id == session.id {
            playerController = nil
            screen.report(force: true)
        }
        try? await connection.api.revokePlaybackSession(id: session.id)
        TVTopShelfContentProvider.topShelfContentDidChange()
        // The resident marked the title watched or moved the position. Read it now.
        await refresh()
    }

    func stopPlayback() {
        playbackSession = nil
        playbackStartPosition = nil
        playerController = nil
        screen.report(force: true)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    func stopPlayback(sessionID: String) {
        guard playbackSession?.id == sessionID else { return }
        stopPlayback()
    }

    // MARK: Screen name

    func setScreenName(_ value: String) async {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? UIDevice.current.name : trimmed
        guard name != screenName else { return }
        screenName = name
        UserDefaults.standard.set(name, forKey: "screenName")
        guard let api else { return }
        if let updated = try? await api.registerPresence(
            CargoRemotePresenceRegistration(id: clientID, name: name, platform: "tvOS")
        ) {
            presence = updated
        }
        screen.report(force: true)
    }

    // MARK: Screen role

    func setAppActive(_ active: Bool) {
        let returning = active && !isAppActive
        isAppActive = active
        if active {
            startScreen()
            // Back in front: read the titles again, so changes from another device show without Settings.
            if returning, isConnected { Task { await refresh() } }
        } else {
            // Tell the resident at once: phones stop treating this screen as the target.
            screen.report(force: true)
            screen.stop()
        }
    }

    private func startScreen() {
        screen.stop()
        guard isAppActive, let api, isConnected else { return }
        screen.start(api: api)
    }

    /// Plays the next episode from the player's own Next button.
    func playNextEpisode() async {
        await screen.playNextEpisode()
    }

    /// The resident answers 404 `presence_peer_not_found` after a restart. It
    /// answered, so this is not an outage.
    private static func isPeerMissing(_ error: Error) -> Bool {
        CargoScreenChannel.isPeerMissing(error)
    }

    /// Any answer from the resident proves the link. A warning from an earlier
    /// failed poll goes away at once, not at the next 30 s poll.
    fileprivate func residentAnswered(_ api: CargoRemoteAPIClient) {
        guard self.api === api, connectionError != nil else { return }
        connectionError = nil
    }

    /// Registers this screen again with the same ID. Returns true on success.
    fileprivate func reregisterPresence(_ api: CargoRemoteAPIClient) async -> Bool {
        guard self.api === api else { return false }
        guard let fresh = try? await api.registerPresence(
            CargoRemotePresenceRegistration(id: clientID, name: screenName, platform: "tvOS")
        ) else { return false }
        guard self.api === api else { return false }
        presence = fresh
        eventRevision = nil
        screen.report(force: true)
        return true
    }

    /// Two loops. The heartbeat keeps the presence lease alive every 30 s. The events loop long-polls
    /// the resident (`wait`), so a change shows at once. An older resident ignores `wait`: the loop
    /// then pauses the old 30 s between calls (`CargoEventLongPoll.pause`).
    private func startPolling() {
        pollTask?.cancel()
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self, let api = self.api else { return }
                do {
                    do {
                        self.presence = try await api.heartbeatPresence(clientID: self.clientID)
                    } catch where Self.isPeerMissing(error) {
                        // The resident restarted and lost its peer registry.
                        _ = await self.reregisterPresence(api)
                    }
                } catch {
                    await self.noteFailure(error, api: api)
                }
            }
        }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let api = self.api else { return }
                let started = Date()
                var changed: Bool?
                do {
                    let event = try await api.events(
                        since: self.eventRevision, wait: CargoEventLongPoll.waitSeconds,
                        epoch: self.snapshot == nil ? nil : self.eventEpoch
                    )
                    guard !Task.isCancelled, self.api === api else { return }
                    self.eventRevision = event.revision
                    self.eventEpoch = event.epoch
                    if event.changed {
                        if let eventSnapshot = event.snapshot {
                            self.snapshot = eventSnapshot
                        } else if let live = event.live, let current = self.snapshot {
                            self.snapshot = current.applying(live)
                        } else {
                            let updated = try await api.snapshot()
                            guard !Task.isCancelled, self.api === api else { return }
                            self.snapshot = updated
                        }
                    }
                    changed = event.changed
                    self.lastRefreshAt = Date()
                    self.connectionError = nil
                    // The saved copy needs positions, not the live state of a player.
                    let isPlayerReport = event.live.map { $0.playbackProgress == nil } ?? false
                    if event.changed, !isPlayerReport { self.persistSnapshot() }
                } catch {
                    await self.noteFailure(error, api: api)
                }
                let pause = CargoEventLongPoll.pause(
                    afterAnswerIn: Date().timeIntervalSince(started), changed: changed, fallback: 30
                )
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        }
    }

    /// Playback proves the link only if health checks agree: a slow snapshot is not an outage.
    private func noteFailure(_ error: Error, api: CargoRemoteAPIClient) async {
        let outage = await api.confirmOutage(after: error)
        guard !Task.isCancelled, self.api === api else { return }
        connectionError = outage ? error.localizedDescription : nil
    }

    // MARK: Discover, search and Get

    private func connectedAPI() throws -> CargoRemoteAPIClient {
        guard let api, isConnected else { throw CargoTVOSDiscoverError.offline(residentName ?? "your Mac") }
        return api
    }

    func discover(_ query: CargoDiscoverQuery) async throws -> CargoIMDbLiteSearchPage {
        try await connectedAPI().discover(query)
    }

    var savedDiscoverViews: [CargoSavedDiscoverView] {
        snapshot?.savedDiscoverViews ?? []
    }

    var customTVNetworks: [CargoTVNetwork] {
        snapshot?.customTVNetworks ?? []
    }

    func discoverRecommendations(
        kind: CargoDiscoverKind, showWatched: Bool = false
    ) async throws -> CargoDiscoverRecommendationsResponse {
        try await connectedAPI().discoverRecommendations(kind: kind, showWatched: showWatched)
    }

    // MARK: Extensions (ADR 0004)

    /// The transport of the shared extension action sheet: the resident's extension routes.
    var extensionActionService: CargoExtensionActionService {
        CargoExtensionActionService(
            options: { [weak self] extensionID, actionID, title in
                guard let self else { throw CancellationError() }
                return try await self.connectedAPI().extensionActionOptions(
                    extensionID: extensionID, actionID: actionID, title: title
                )
            },
            run: { [weak self] extensionID, actionID, request in
                guard let self else { throw CancellationError() }
                let response = try await self.connectedAPI().runExtensionAction(
                    extensionID: extensionID, actionID: actionID, request: request
                )
                _ = await self.refresh()
                return response
            }
        )
    }

    /// Opens the extension action sheet for a title.
    func presentExtensionAction(_ action: CargoTitleExtensionAction, title: CargoPersonalTitle) {
        guard isConnected, let ref = title.ref else { return }
        extensionActionRequest = CargoExtensionActionRequest(
            action: action, ref: ref, titleName: title.title, year: title.year
        )
    }

    /// Retry, Cancel or Remove on one extension job, then a fresh snapshot.
    func performExternalJobAction(_ job: CargoRemoteExternalJob, _ action: CargoExtensionJobAction) async {
        do {
            _ = try await connectedAPI().performExtensionJobAction(
                extensionID: job.extensionID, jobID: job.jobID, action: action
            )
            _ = await refresh()
        } catch {
            actionError = error.localizedDescription
        }
    }

    func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer] {
        try await connectedAPI().discoverStreamers(kind: kind)
    }

    /// Loads My services and the region. A failure keeps the last list, so the sidebar does not jump.
    func loadServices() async {
        guard let config = try? await connectedAPI().servicesConfig() else { return }
        myServices = config.services
        servicesRegion = config.region
    }

    func loadDestinations() async {
        guard let list = try? await connectedAPI().discoverDestinations().destinations else { return }
        destinations = list
    }

    func discoverDestinations() async throws -> [CargoDestinationSummary] {
        try await connectedAPI().discoverDestinations().destinations
    }

    func discoverDestination(_ request: CargoDestinationPageRequest) async throws -> CargoDestinationPage {
        try await connectedAPI().discoverDestination(request)
    }

    func extensionVideoChannel(
        extensionID: String, sourceID: String, channelID: String, cursor: String? = nil
    ) async throws -> CargoExtensionVideoChannelResponse {
        try await connectedAPI().extensionVideoChannel(
            extensionID: extensionID,
            sourceID: sourceID,
            request: CargoExtensionVideoChannelRequest(channelID: channelID, cursor: cursor)
        )
    }

    /// The IMDb trivia of a title, read by the resident. A failed read has no items and a reason.
    func titleTrivia(imdbID: String) async throws -> CargoTitleTrivia {
        try await connectedAPI().titleTrivia(imdbID: imdbID)
    }

    func availability(key: String) async throws -> CargoTitleAvailability {
        try await connectedAPI().availability(key: key)
    }

    /// The media file names of one Library title. Only file names travel, never a path.
    func libraryFiles(libraryItemID: String) async throws -> CargoLibraryFiles {
        try await connectedAPI().libraryFiles(libraryItemID: libraryItemID)
    }

    func discoverGenres() async throws -> [CargoIMDbLiteGenre] {
        try await connectedAPI().imdbLiteGenres()
    }

    func searchTitles(_ text: String) async throws -> [CargoIMDbLiteSearchHit] {
        try await connectedAPI().searchIMDbLite(query: text).results
    }

    /// The resident has the YouTube key and tools. The Search scope, Get and Play now show only then.
    var isYouTubeReady: Bool { snapshot?.isYouTubeReady == true }
    /// True when YouTube or at least one extension video source is available.
    var hasVideoDiscover: Bool { snapshot?.hasVideoDiscover == true }

    func searchYouTube(_ text: String) async throws -> [CargoYouTubeResultRow] {
        CargoYouTubeResultRow.rows(from: try await connectedAPI().searchYouTube(query: text).hits)
    }

    /// The details of one video. `videos.list` only, cached on the resident for 24 hours.
    func youtubeVideo(videoID: String) async throws -> CargoYouTubeVideoDetail {
        try await connectedAPI().youtubeVideo(videoID: videoID)
    }

    /// A channel and one page of its uploads. No `search.list`.
    func youtubeChannel(_ channel: String, pageToken: String? = nil) async throws -> CargoYouTubeChannelPage {
        try await connectedAPI().youtubeChannel(channel, pageToken: pageToken)
    }

    /// The Discover rows. Home reads the For You row and the YouTube scope of Search reads all of them.
    var youtubeDiscoverState: CargoYouTubeDiscoverState?
    var youtubeDiscoverError: String?
    private(set) var isLoadingDiscover = false

    /// The state without the videos and channels that wait in the undo queue.
    var visibleDiscoverState: CargoYouTubeDiscoverState? {
        guard var state = youtubeDiscoverState else { return nil }
        for action in undoQueue.hidden {
            switch action {
            case .discoverVideo(let id): state = state.hiding(videoID: id)
            case .discoverChannel(let id): state = state.hiding(channelID: id)
            default: break
            }
        }
        return state
    }

    func loadYouTubeDiscover(refresh: Bool) async {
        guard hasVideoDiscover, !isLoadingDiscover else { return }
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }
        do {
            youtubeDiscoverState = try await connectedAPI().youtubeDiscover(refresh: refresh)
            youtubeDiscoverError = nil
        } catch {
            youtubeDiscoverError = error.localizedDescription
        }
    }

    /// Not Interested and Fewer from This Channel hide the item at once and send after the undo delay.
    /// More Like This sends at once.
    func discoverFeedback(videoID: String, channelID: String?, action: CargoYouTubeFeedbackAction) {
        guard let api, isConnected else {
            actionError = "Connect to Cargo and try again."
            return
        }
        let hide: CargoUndoAction
        switch action {
        case .notInterested: hide = .discoverVideo(videoID)
        case .fewerFromChannel: hide = channelID.map { .discoverChannel($0) } ?? .discoverVideo(videoID)
        case .moreLikeThis:
            Task {
                do { try await api.youtubeFeedback(videoID: videoID, action: action) } catch { actionError = error.localizedDescription }
            }
            return
        }
        undoQueue.enqueue(hide) { [weak self] in
            do { try await api.youtubeFeedback(videoID: videoID, action: action) } catch { self?.actionError = error.localizedDescription }
        }
    }

    /// Adds a seed to Discover: a topic, a channel ID or a playlist link. Returns false when the resident refused it.
    /// An error shows in the same alert as every other command.
    @discardableResult
    func addDiscoverSeed(_ text: String) async -> Bool {
        do {
            _ = try await connectedAPI().youtubeSeeds(CargoYouTubeSeedRequest(action: .add, text: text))
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    /// The Library item of a downloaded video.
    func libraryVideo(videoID: String) -> CargoRemoteLibraryItem? {
        snapshot?.library.first { $0.kind == .video && $0.videoID == videoID }
    }

    /// Starts a YouTube download. An error shows in the same alert as every other command.
    func getYouTube(videoID: String) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.execute(.youtubeGet(videoID: videoID))
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Follows or unfollows a YouTube channel on the resident.
    func setYouTubeFollow(channelID: String, follow: Bool) async {
        guard let api, isConnected else { return }
        do {
            snapshot = try await api.execute(follow ? .youtubeFollow(channel: channelID) : .youtubeUnfollow(channelID: channelID))
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Play now: the play ID goes where a Library item ID goes. A second click on it while it starts does nothing.
    func playYouTube(_ row: CargoYouTubeResultRow) async {
        guard pendingPlaybackKey != row.playID else { return }
        await startPlayback(itemID: row.playID, startAt: 0, pendingKey: row.playID)
    }

    /// Plays a title trailer through the resident, like Play now (#265). The play ID comes from
    /// `CargoTrailerPlay`. A second press on it while it starts does nothing.
    func playTrailer(playID: String) async {
        guard pendingPlaybackKey != playID else { return }
        await startPlayback(itemID: playID, startAt: 0, pendingKey: playID)
    }

    /// The trailer play ID of a title, or nil when it has no YouTube trailer or the resident cannot stream YouTube.
    func trailerPlayID(_ title: CargoIMDbLiteTitle?) -> String? {
        CargoTrailerPlay.playID(forTrailer: title?.trailerURL, youTubeReady: isYouTubeReady)
    }

    /// The IMDb movie connections of a title, read by the resident. A failed read has no groups and a reason.
    func titleConnections(imdbID: String) async throws -> CargoTitleConnections {
        try await connectedAPI().titleConnections(imdbID: imdbID)
    }

    func titleDetail(key: String) async throws -> CargoIMDbLiteTitle {
        try await connectedAPI().imdbLiteTitle(key: key)
    }

    func releaseSearch(query: String) async throws -> CargoRemoteSearchState {
        try await connectedAPI().search(query: query)
    }

    /// Only Watchlist items support acquisition tracking and retries with the same request ID.
    func sendRelease(_ release: CargoRemoteSearchResult, imdbID: String?, requestID: UUID) async throws {
        let api = try connectedAPI()
        if let imdbID, !imdbID.isEmpty, snapshot?.watchlist.contains(where: { $0.id == imdbID }) == true {
            snapshot = try await api.execute(.sendWatchlistRelease(
                imdbID: imdbID, url: release.link, title: release.title, requestID: requestID
            ))
        } else {
            snapshot = try await api.execute(.sendChillRelease(url: release.link, title: release.title))
        }
    }

    func stage(for hit: CargoIMDbLiteSearchHit) -> CargoTitleStage {
        snapshot?.stage(
            title: hit.title, year: hit.year, imdbID: hit.imdbID, mediaType: hit.mediaType,
            libraryItemID: hit.libraryItemID
        ) ?? .none
    }

    /// Polls the snapshot every 5 seconds while a title moves, so the stage stays current.
    func followStage(of hit: CargoIMDbLiteSearchHit) async {
        while !Task.isCancelled, stage(for: hit).isInProgress {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let api else { return }
            if let fresh = try? await api.snapshot() { snapshot = fresh }
        }
    }

    // MARK: Deep links and Top Shelf

    /// Routes a `cargo://` URL: pairing links ask first, Top Shelf links open or play a title.
    func handle(url: URL) async {
        if let link = CargoDeepLink(parsing: url) {
            pendingLink = link
            consumePendingLink()
        } else if let link = CargoPairingLink(parsing: url) {
            askToPair(link)
        }
    }

    private func consumePendingLink() {
        guard let link = pendingLink, isConnected else { return }
        pendingLink = nil
        switch link {
        case let .title(id):
            guard snapshot?.library.contains(where: { $0.id == id }) == true else { return }
            pendingTitleID = id
        case let .play(id, season, episode):
            guard let item = snapshot?.library.first(where: { $0.id == id }) else {
                playbackError = "This title is no longer in your Library."
                return
            }
            // A show in Recently Added names no episode. Play what its title page would.
            if item.kind == .show, season == nil {
                Task { await playNextUp(item) }
            } else {
                Task { await startPlayback(itemID: id, season: season, episode: episode) }
            }
        }
    }

    /// Writes the Top Shelf poster cache from the snapshot. Asks tvOS to reload
    /// the Top Shelf only when the posters change. The extension reads the
    /// cache and makes no network call.
    /// Saves a fresh snapshot for the Top Shelf and for the next launch.
    private func persistSnapshot() {
        guard let snapshot, api != nil else { return }
        Task.detached(priority: .utility) { [topShelfCache, savedSnapshot] in
            if topShelfCache.write(CargoTopShelfCache(snapshot: snapshot)) {
                await MainActor.run {
                    TVTopShelfContentProvider.topShelfContentDidChange()
                }
            }
            savedSnapshot.write(snapshot)
        }
    }

    // MARK: Credentials

    private func saveCredentials(address: String, token: String) throws {
        let shared = CargoSharedCredentials(address: address, clientID: clientID, token: token)
        if sharedCredentials.save(shared) {
            credentials.deleteToken()
        } else {
            // No shared group (unsigned build): keep the private item so the app still reconnects.
            try credentials.saveToken(token)
        }
    }

    /// Copies a token from the old private item to the shared group. Keeps the old item as a fallback.
    private func migrateCredentialsToSharedGroup() {
        guard sharedCredentials.read() == nil, !residentAddress.isEmpty,
              let token = credentials.readToken(), !token.isEmpty else { return }
        sharedCredentials.save(CargoSharedCredentials(address: residentAddress, clientID: clientID, token: token))
    }

    private static func baseURL(from value: String) -> URL? {
        guard var components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              components.host != nil else { return nil }
        components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard components.path.isEmpty else { return nil }
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

private struct CargoTVOSCredentials {
    private let service = "app.cargo.CargoTVOS"
    private let account = "resident-token"

    func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveToken(_ token: String) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item.merge(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CredentialsError.saveFailed }
        } else if status != errSecSuccess {
            throw CredentialsError.saveFailed
        }
    }

    func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private enum CredentialsError: LocalizedError {
        case saveFailed
        var errorDescription: String? { "Cargo could not save the resident token securely." }
    }
}

// MARK: - Screen host

extension CargoTVOSClientModel: CargoScreenHost {
    var screenPlayer: (any CargoScreenPlayer)? { playerController }
    var screenIsInFront: Bool { isAppActive }

    func screenPlay(itemID: String, season: Int?, episode: Int?, startAt: Double?, issuedBy: String) async {
        await startPlayback(itemID: itemID, season: season, episode: episode, startAt: startAt, issuedBy: issuedBy)
    }

    func screenStop() {
        stopPlayback()
    }

    func screenResidentAnswered(_ api: CargoRemoteAPIClient) {
        residentAnswered(api)
    }

    func screenReregister(_ api: CargoRemoteAPIClient) async -> Bool {
        await reregisterPresence(api)
    }

    /// When a timed sleep timer runs out, the screen pauses and closes the
    /// player, so the Apple TV follows its own sleep setting. The player view
    /// saves the position when it closes.
    func screenTick() {
        guard let controller = playerController, let timer = controller.sleepTimer, timer.isDue(at: Date()) else { return }
        controller.sleepTimer = nil
        controller.pause()
        stopPlayback()
    }
}
