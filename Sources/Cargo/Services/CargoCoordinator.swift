
import CargoRemoteKit
import EasySubsKit
import Foundation
import os
import HouseKit

struct CargoBackgroundCycleSummary: Sendable {
    var discovered: [String] = []
    var watchlistAdded: [String] = []
    var deleted: [String] = []
    var deletedFolders: [String] = []
    var downloaded: [String] = []
    var organized: [String] = []
    var extracting: [String] = []
    var failures: [String] = []

    var hasMeaningfulChanges: Bool {
        !discovered.isEmpty || !watchlistAdded.isEmpty || !deleted.isEmpty || !deletedFolders.isEmpty
            || !downloaded.isEmpty || !organized.isEmpty || !extracting.isEmpty || !failures.isEmpty
    }
}

@MainActor
final class CargoCoordinator {
    /// The title state index for the current state. Rebuilt when the state stamp changes.
    var titleIndexCache: (stamp: CargoTitleIndexStamp, index: CargoTitleStateIndex)?

    let imdbLitePageCache = CargoIMDbLiteCache<CargoIMDbLiteProviderPageKey, CargoIMDbLiteSearchPage>(
        capacity: 64, lifetime: 300, fallbackLifetime: 86_400
    )
    /// The TV sections Premieres and On the air (#408): fresh for 12 hours. When TMDB fails after that, the
    /// last list stays for 7 days and the page says when it was fetched.
    let discoverSectionCache = CargoIMDbLiteCache<CargoIMDbLiteProviderPageKey, CargoIMDbLiteSearchPage>(
        capacity: 16, lifetime: 43_200, fallbackLifetime: 604_800
    )
    let discoverStreamerCache = CargoIMDbLiteCache<String, [CargoDiscoverStreamer]>(
        capacity: 4, lifetime: 86_400, fallbackLifetime: 604_800
    )
    /// Streaming offers per title and region. One TMDB call per title, kept 24 hours.
    let titleOffersCache = CargoIMDbLiteCache<String, TMDBWatchOffers>(
        capacity: 2_000, lifetime: 86_400, fallbackLifetime: 604_800
    )
    /// Chill charts mapped to TMDB hits, one list per chart.
    let discoverChartCache = CargoIMDbLiteCache<CargoDiscoverChart, [CargoDiscoverListEntry]>(
        capacity: 8, lifetime: 3_600, fallbackLifetime: 86_400
    )
    /// Extension catalogs (ADR 0004) matched to TMDB hits, one list per extension, catalog and kind.
    let extensionCatalogCache = CargoIMDbLiteCache<String, [CargoDiscoverListEntry]>(
        capacity: 16, lifetime: 600, fallbackLifetime: 86_400
    )
    /// TMDB movie collections cached for 12 hours.
    let discoverCollectionCache = CargoIMDbLiteCache<Int, [CargoDiscoverListEntry]>(
        capacity: 16, lifetime: 43_200, fallbackLifetime: 604_800
    )
    /// Personal Movie and TV recommendation sections cached per kind and watched-history stamp.
    let discoverRecommendationsCache = CargoIMDbLiteCache<String, CargoDiscoverRecommendationBundle>(
        capacity: 4, lifetime: 43_200, fallbackLifetime: 604_800
    )
    /// Cached full TMDB title details used to assemble personal recommendations.
    let discoverTitleDetailCache = CargoIMDbLiteCache<String, CargoIMDbLiteTitle>(
        capacity: 64, lifetime: 86_400, fallbackLifetime: 604_800
    )
    let imdbLiteGenreCache = CargoIMDbLiteCache<String, [CargoIMDbLiteGenre]>(
        capacity: 1, lifetime: 86_400, fallbackLifetime: 86_400
    )

    enum SettingsError: LocalizedError {
        case emptyDirectoryName
        case invalidIMDbWatchlistURL
        case remoteFileMissing
        case localCopyMissing
        case localCopySizeMismatch
        case remoteSizeUnknown
        case inboxFileMissing
        case ambiguousMedia
        case nothingToReplace
        case replaceBlocked
        case destinationAlreadyExists
        case unableToCreateDestination
        case unableToMoveFile
        case invalidTransferURL
        case libraryRootMissing
        case reservedDirectoryName

        var errorDescription: String? {
            switch self {
            case .invalidTransferURL:
                "Paste a magnet link or a torrent/HTTP URL."
            case .libraryRootMissing:
                "Choose a library folder in Settings first."
            case .emptyDirectoryName:
                "Library folder names cannot be empty."
            case .reservedDirectoryName:
                "Cargo keeps its cache in \(TheaterMediaEngine.libraryCacheFolderName). Choose another folder name."
            case .invalidIMDbWatchlistURL:
                "Enter a public IMDb Watchlist URL."
            case .remoteFileMissing:
                "Cargo no longer has this Put.io file in its current inventory."
            case .localCopyMissing:
                "Cargo could not verify the local copy because it is missing."
            case .localCopySizeMismatch:
                "Cargo did not delete the Put.io file because the local copy size does not match."
            case .remoteSizeUnknown:
                "Cargo did not delete the Put.io file because Put.io reported no size to verify against."
            case .inboxFileMissing:
                "The downloaded file is no longer in the Cargo inbox."
            case .ambiguousMedia:
                "Cargo could not tell whether this is a movie or a TV episode. Rename it with SxxEyy or the year, then organize it."
            case .nothingToReplace:
                "This file does not replace a movie in your Library."
            case .replaceBlocked:
                "Cargo did not replace the movie. A screen plays it, a Theater link holds it, or it waits in the Trash queue."
            case .destinationAlreadyExists:
                "A file already exists at the proposed library destination."
            case .unableToCreateDestination:
                "Cargo could not create the proposed library folder."
            case .unableToMoveFile:
                "Cargo could not move the file into the library."
            }
        }
    }

    let store: CargoStore
    let keychain = KeychainStore()
    /// The read-only token of the calendar feed. It is apart from the resident API token.
    lazy var calendarFeedTokens = CargoCalendarFeedTokens(keychain: keychain)
    let remoteClientSession = CargoRemoteClientSession()
    let undoQueue = CargoUndoQueue()
    /// Shows "<screen> did not respond" when a player command from this Mac expires.
    let playerCommandNotices = CargoPlayerCommandNotices()
    let listImportReviews = CargoListImportReviewCache()
    let listImportProgressStore = CargoListImportProgressStore()
    var subscriptionScheduleAttempts: [Int: Date] = [:]
    /// When the episode fetch last read the TMDB episode list of each followed series. Memory only.
    var episodeListReadAt: [UUID: Date] = [:]
    /// True while the episode fetch runs, so the cycle and Check now never send at the same time.
    var episodeFetchRunning = false
    /// When the daily subtitle retry last ran. Memory only.
    var lastSubtitleRetryAt: Date?
    /// Replaces the OpenSubtitles step of `attachSubtitle`. Only tests set it, so they read
    /// no password from the Keychain and call no network.
    var openSubtitlesFetch: (@MainActor (URL) async -> SubtitleService.Outcome)?
    var libraryTrashPlans: [UUID: CargoPreparedLibraryTrash] = [:]
    var libraryTrashTask: Task<Void, Never>?
    let remotePresenceRegistry = CargoRemotePresenceRegistry()
    let screenPairings = CargoScreenPairingStore()
    /// Set by the app delegate. The Mac reads screens from it on the resident.
    var playerRegistry: CargoRemotePlayerRegistry? {
        didSet {
            playerRegistry?.onPlayersChanged = { [weak self] in self?.nowPlayingWidgetWriter?.playersChanged() }
        }
    }
    /// Writes what plays to the Mac widget (#125). Set by the app delegate, so a test never writes to the
    /// App Group container.
    var nowPlayingWidgetWriter: CargoNowPlayingWidgetWriter?
    let subtitles = SubtitleService()
    /// The results of the last subtitle searches by file ID, to name a download. Memory only.
    var subtitleCandidates: [Int: CargoSubtitleCandidate] = [:]
    let appleTVPlayback: AppleTVPlaybackService
    /// tvOS screens the resident remembers, persisted in state.json.
    let knownScreens: CargoKnownScreens
    /// One token for each paired device. state.json holds only the token hashes.
    let pairedDevices: CargoPairedDevices
    private(set) lazy var screenWaker = CargoCompanionWaker(service: appleTVPlayback) { [weak self] kind, title, detail in
        self?.recordHistory(kind: kind, title: title, detail: detail)
    }
    let imdbWatchlistService = IMDbWatchlistService()
    var putIOClient: PutIOClient {
        didSet { putIOConnectionGeneration = UUID() }
    }
    private(set) var putIOConnectionGeneration = UUID()
    var chillClient: ChillClient
    var remoteFolderStack: [(id: Int, name: String)] = []
    var pendingOAuthState: String?
    /// Posted on the main queue, coalesced, whenever state or status text changes.
    static let didChange = Notification.Name("CargoCoordinator.didChange")
    /// A Bool in `didChange`: true when only playback positions moved.
    static let isPlaybackOnlyKey = "isPlaybackOnly"
    /// Title pages and seasons on disk. See `CargoCoordinator+TitlePreload.swift`.
    lazy var titleCache = CargoTitleCache()
    var titlePreloadTask: Task<Void, Never>?
    /// The film lists and their weekly fetch. See `CargoCoordinator+FilmLists.swift`.
    lazy var filmListService: CargoFilmListService = makeFilmListService()
    var filmListTask: Task<Void, Never>?
    var titlePreloadBudget = CargoTitlePreloadBudget()
    private var isPlaybackPositionChange = false
    private var hasPendingContentChange = false
    private var keptPosterIndex: (library: [LibraryItem], metadata: [String: TMDBMetadata], index: LibraryOrganizer.PosterIndex)?
    static let didRequestChillSearch = Notification.Name("CargoCoordinator.didRequestChillSearch")

    // Setters are module-internal so the CargoCoordinator+*.swift extensions
    // can mutate; UI code only reads these.
    var state: CargoState {
        didSet { scheduleChangeNotification() }
    }
    /// The last Watchlist service report. The Watchlist reads its statuses for the service filter and badges.
    var watchlistServiceReport: CargoWatchlistServiceReport? {
        didSet { scheduleChangeNotification() }
    }
    var putIOStatus = "Not connected yet" {
        didSet { scheduleChangeNotification() }
    }
    var chillStatus = "Not connected yet" {
        didSet { scheduleChangeNotification() }
    }
    /// True when a YouTube Data API key is in the Keychain. The key itself is never held here.
    var youtubeKeySet = false {
        didSet { scheduleChangeNotification() }
    }
    /// The YouTube search client. It holds the 24-hour cache and the quota block, so one instance serves every search.
    let youtubeClient = YouTubeClient(keyProvider: { KeychainStore().readYouTubeKey() })
    /// YouTube Discover: the feeds, the signals and the mix. It uses `youtubeClient` and its key.
    lazy var youtubeDiscover: YouTubeDiscoverService = makeYouTubeDiscover()
    /// The cargo.ext.v1 extensions of this resident. See `CargoCoordinator+Extensions.swift`.
    lazy var extensionRegistry: CargoExtensionRegistry = makeExtensionRegistry()
    /// The video IDs that wait for the YouTube downloader. It runs one job at a time.
    var youtubeQueue: [String] = []
    var youtubeWorker: Task<Void, Never>?
    /// Posts a notification (title, body) when a YouTube job needs the person, such as an old yt-dlp.
    var onYouTubeNotice: (@MainActor (String, String) -> Void)?
    var chillSearchQuery = ""
    /// Set by Find Better Release: the release window lists only releases that beat this file.
    var chillSearchBetter: CargoBetterRelease?
    var chillSearchResults: [ChillSearchResult] = [] {
        didSet { scheduleChangeNotification() }
    }
    var chillSearchStatus = "Search Chill for a release" {
        didSet { scheduleChangeNotification() }
    }
    var imdbWatchlistStatus = "Not synced yet" {
        didSet { scheduleChangeNotification() }
    }
    var watchlistLibraryAvailable: Bool? {
        didSet { if watchlistLibraryAvailable != oldValue { scheduleChangeNotification() } }
    }
    /// The library volume as of the last scan: free space, size per shelf, forecast. In memory only.
    var libraryDiskSummary: CargoLibraryDiskSummary? {
        didSet { if libraryDiskSummary != oldValue { scheduleChangeNotification() } }
    }
    /// True while the file health pass runs. One pass runs at a time.
    var fileHealthPassRunning = false
    /// The app sets this to post a macOS notification. It gets a title and a body.
    var onDiskWarning: (@MainActor (String, String) -> Void)?
    /// The app sets this to post the Leaving Soon notice. It gets a title and a body.
    var onLeavingSoonNotice: (@MainActor (String, String) -> Void)?
    /// The app sets this to post the new-season notice of followed series. It gets a title and a body.
    var onNewSeasonNotice: (@MainActor (String, String) -> Void)?
    /// The app sets this to post the digital release notice of a Watchlist movie. It gets a title and a body.
    var onDigitalReleaseNotice: (@MainActor (String, String) -> Void)?
    private var changeNotificationScheduled = false
    /// The last test of each keyed service (`CargoServiceSetup.id`): running, passed or failed. It lives
    /// in memory only and holds no key.
    var serviceChecks: [String: CargoServiceCheck] = [:] {
        didSet { scheduleChangeNotification() }
    }
    /// Counts the credential changes of each service, so a test of an old credential drops its result.
    var serviceCheckGenerations: [String: Int] = [:]
    var tmdbStatus: String? {
        didSet { scheduleChangeNotification() }
    }
    var discoverMetadata: [String: TMDBMetadata] = [:]
    let discoverRatingsCache = OMDBRatingsCache()
    let titleEnrichment = TitleEnrichmentService()
    var diskUsage: PutIODiskUsage? {
        didSet { scheduleChangeNotification() }
    }
    /// What is sitting in Put.io's trash, refreshed with the account.
    var trashSummary: PutIOTrashSummary? {
        didSet { scheduleChangeNotification() }
    }
    /// Cached public exposure status for Theater links (Custom URL, Tailscale Funnel, or local).
    var theaterExposureStatus: TheaterExposureStatus? {
        didSet { scheduleChangeNotification() }
    }
    var remoteFolderID = 0
    var remoteFolderName = "Put.io root"
    private var libraryRootResolutionAttempted = false
    private var resolvedLibraryRootURL: URL? {
        didSet {
            if drivesTheaterCache, resolvedLibraryRootURL != oldValue {
                pushTheaterCacheRoot(resolvedLibraryRootURL)
            }
        }
    }
    /// True only in the app's coordinator: the Theater cache follows its library root.
    /// Test coordinators leave the shared media engine alone.
    var drivesTheaterCache = false
    private(set) var libraryRootBookmarkNeedsRepair = false

    var canGoBackRemoteFolder: Bool {
        !remoteFolderStack.isEmpty
    }

    init(
        store: CargoStore = CargoStore(),
        client: PutIOClient? = nil,
        chillClient: ChillClient? = nil,
        youtubeKeySet: Bool? = nil
    ) {
        self.store = store
        if let client {
            self.putIOClient = client
            self.putIOStatus = "Test client"
        } else if let token = keychain.readToken(), !token.isEmpty {
            self.putIOClient = PutIOAPIClient(token: token)
            self.putIOStatus = "Token saved · not tested"
        } else {
            self.putIOClient = UnconfiguredPutIOClient()
        }
        if let chillClient {
            self.chillClient = chillClient
            self.chillStatus = "Test client"
        } else if let token = keychain.readChillToken(), !token.isEmpty {
            self.chillClient = ChillAPIClient(token: token)
            self.chillStatus = "Token saved · not tested"
        } else {
            self.chillClient = UnconfiguredChillClient()
        }
        // A test passes the answer, so it reads no Keychain.
        if let youtubeKeySet {
            self.youtubeKeySet = youtubeKeySet
        } else {
            self.youtubeKeySet = keychain.readYouTubeKey()?.isEmpty == false
        }
        self.state = store.snapshot()
        self.knownScreens = CargoKnownScreens(screens: self.state.knownScreens)
        self.pairedDevices = CargoPairedDevices(state: self.state.pairedDevices)
        self.appleTVPlayback = AppleTVPlaybackService()
        self.remotePresenceRegistry.knownScreens = { [knownScreens = self.knownScreens] in
            knownScreens.sorted().map { CargoRemoteKnownScreen(id: $0.id, name: $0.name, lastSeenAt: $0.lastSeenAt) }
        }
        self.knownScreens.onChange = { [weak self] screens in
            guard let self else { return }
            self.state.knownScreens = screens
            self.persistQuietly()
            self.scheduleChangeNotification()
        }
        self.pairedDevices.onChange = { [weak self] devices in
            guard let self else { return }
            self.state.pairedDevices = devices
            self.persistQuietly()
        }
        self.appleTVPlayback.onChange = { [weak self] in
            self?.scheduleChangeNotification()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(remoteClientDidChange),
            name: CargoRemoteClientSession.didChange,
            object: remoteClientSession
        )
        if self.state.settings.stagingDirectoryName == ".cargo-incoming" {
            self.state.settings.stagingDirectoryName = "_Inbox"
            self.persistQuietly()
        }
        if !self.state.settings.libraryCleanup.enabled,
           !self.state.leavingNoticeIDs.isEmpty || self.state.lastLeavingNoticeAt != nil {
            self.state.leavingNoticeIDs = []
            self.state.lastLeavingNoticeAt = nil
            self.persistQuietly()
        }
        migrateLegacyLibraryRootErrors()
        requeueInterruptedJobs()
        failInterruptedYouTubeJobs()
    }

    private func migrateLegacyLibraryRootErrors() {
        guard let path = state.settings.libraryRootPath else { return }
        let legacyMessage = "Choose the SSD library root in Settings first."
        let oldReplacement = "Saved SSD access bookmark could not be resolved for \(path). Re-select the library root in Settings, then tap Retry."
        let replacement = "Saved SSD access bookmark could not be resolved for \(path). Cargo will use the saved path without prompting; re-select the library root only if that path is no longer available."
        var changed = false
        for index in state.localJobs.indices where state.localJobs[index].status == .failed
            && [legacyMessage, oldReplacement].contains(state.localJobs[index].errorMessage ?? "") {
            state.localJobs[index].errorMessage = replacement
            changed = true
        }
        if changed { persistQuietly() }
    }

    @objc private func remoteClientDidChange() {
        nowPlayingWidgetWriter?.playersChanged()
        scheduleChangeNotification()
    }

    /// A download in flight when the app quit is gone; the job record isn't.
    /// The cycle only picks up `queued`, so put them back — the `.part` file
    /// in `_Inbox` means they continue where they stopped.
    private func requeueInterruptedJobs() {
        var interrupted: [String] = []
        for index in state.localJobs.indices where [.downloading, .importing].contains(state.localJobs[index].status) {
            state.localJobs[index].status = .queued
            state.localJobs[index].progress = 0
            state.localJobs[index].errorMessage = nil
            state.localJobs[index].updatedAt = Date()
            interrupted.append(state.localJobs[index].name)
        }
        guard !interrupted.isEmpty else { return }
        persistQuietly()
        recordHistory(kind: .warning, title: "Resuming interrupted download\(interrupted.count == 1 ? "" : "s")", detail: interrupted.joined(separator: ", "))
    }

    func refresh() {
        state = store.snapshot()
        watchlistLibraryAvailable = nil
        libraryRootResolutionAttempted = false
        resolvedLibraryRootURL = nil
        libraryRootBookmarkNeedsRepair = false
        // Resolve again at once, so the Theater cache does not wait for the next caller.
        if drivesTheaterCache { _ = libraryRootURL() }
    }

    var isConnected: Bool {
        putIOStatus.hasPrefix("Connected as ")
    }

    var isChillConnected: Bool {
        chillStatus.hasPrefix("Connected as ")
    }

    var isRemoteClientMode: Bool {
        remoteClientSession.isConnected && remoteClientSession.snapshot != nil
    }

    var dashboardState: CargoState {
        guard let snapshot = remoteClientSession.snapshot else { return state }
        return snapshot.dashboardState(preserving: state)
    }

    var dashboardIsConnected: Bool {
        remoteClientSession.snapshot?.putIO.connected ?? isConnected
    }

    var dashboardPutIOStatus: String {
        remoteClientSession.snapshot?.putIO.status ?? putIOStatus
    }

    var dashboardDiskUsage: PutIODiskUsage? {
        if let disk = remoteClientSession.snapshot?.disk {
            return PutIODiskUsage(
                availableBytes: disk.availableBytes,
                usedBytes: disk.usedBytes,
                totalBytes: disk.totalBytes
            )
        }
        return diskUsage
    }

    var dashboardLibraryDisk: CargoLibraryDiskSummary? {
        if let snapshot = remoteClientSession.snapshot { return snapshot.libraryDisk }
        return libraryDiskSummary
    }

    var dashboardIsChillConnected: Bool {
        remoteClientSession.snapshot?.chill.connected ?? isChillConnected
    }

    var dashboardChillStatus: String {
        remoteClientSession.snapshot?.chill.status ?? chillStatus
    }

    // Search is per machine: a client runs it through the resident but keeps
    // the query and results to itself, so two screens never fight over one box.
    var dashboardChillSearchQuery: String { chillSearchQuery }
    var dashboardChillSearchResults: [ChillSearchResult] { chillSearchResults }
    var dashboardChillSearchStatus: String { chillSearchStatus }

    var dashboardWatchlistStatus: String {
        remoteClientSession.snapshot?.watchlistStatus ?? imdbWatchlistStatus
    }

    /// Executes a command on the resident when this installation is acting as
    /// a client. Provider credentials and local filesystem paths stay resident-side.
    func executeRemoteCommand(_ command: CargoRemoteCommand) async throws {
        guard isRemoteClientMode else { return }
        _ = try await remoteClientSession.execute(command)
    }

    func executeRemoteIfNeeded(_ command: CargoRemoteCommand) async throws -> Bool {
        guard isRemoteClientMode else { return false }
        _ = try await remoteClientSession.execute(command)
        return true
    }

    var remoteAPITokenExists: Bool {
        guard let token = keychain.readRemoteAPIToken() else { return false }
        return !token.isEmpty
    }

    func ensureRemoteAPIToken() throws -> String {
        try keychain.ensureRemoteAPIToken()
    }

    /// Replaces the shared token. Every client that still uses it must pair
    /// again. Devices with their own token keep working.
    func rotateRemoteAPIToken() throws {
        _ = try keychain.rotateRemoteAPIToken()
        pairedDevices.forgetSharedTokenUsers()
        scheduleChangeNotification()
    }

    /// A new device token for a pairing link or a copied token. The caller
    /// hands it out once. Cargo keeps only its hash.
    func issueDeviceToken(name: String, method: CargoPairingMethod) -> String {
        pairedDevices.issue(name: name, platform: nil, method: method).token
    }

    func persist() throws {
        state.lastUpdated = Date()
        try store.replace(with: state)
        if lastPersistError != nil {
            lastPersistError = nil
            recordHistory(kind: .info, title: "State saving recovered", detail: store.stateURL.path)
        }
    }

    /// The last error from a save that nothing was going to catch (SSD gone,
    /// disk full, permissions). Shown in the menu bar until a save succeeds.
    var lastPersistError: String? {
        didSet { if lastPersistError != oldValue { scheduleChangeNotification() } }
    }

    /// For the many fire-and-forget saves in the workflow: a failure is logged
    /// and surfaced once instead of vanishing behind `try?`.
    func persistQuietly() {
        do {
            try persist()
        } catch {
            let message = error.localizedDescription
            NSLog("Cargo could not save state: %@", message)
            if lastPersistError != message {
                lastPersistError = message
                recordHistory(kind: .warning, title: "Cargo could not save its state", detail: message, persisting: false)
            }
        }
    }

    /// Replaces the state after a playback position moved and nothing else changed, so the event feed sends
    /// a small update instead of a new snapshot.
    func applyPlaybackPosition(_ next: CargoState) {
        isPlaybackPositionChange = true
        defer { isPlaybackPositionChange = false }
        state = next
    }

    /// The title-to-poster index. It stays until the Library or its metadata changes.
    func posterIndex() -> LibraryOrganizer.PosterIndex {
        if let kept = keptPosterIndex, kept.library == state.libraryItems, kept.metadata == state.metadata { return kept.index }
        let index = LibraryOrganizer.PosterIndex(library: state.libraryItems, metadata: state.metadata)
        keptPosterIndex = (state.libraryItems, state.metadata, index)
        return index
    }

    func scheduleChangeNotification() {
        if !isPlaybackPositionChange { hasPendingContentChange = true }
        guard !changeNotificationScheduled else { return }
        changeNotificationScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            changeNotificationScheduled = false
            let isPlaybackOnly = !hasPendingContentChange
            hasPendingContentChange = false
            NotificationCenter.default.post(
                name: Self.didChange, object: self, userInfo: [Self.isPlaybackOnlyKey: isPlaybackOnly]
            )
        }
    }

    private func storePutIOAccessToken(_ token: String) throws {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw PutIOAPIClient.ClientError.missingToken
        }

        try keychain.saveToken(trimmedToken)
        putIOClient = PutIOAPIClient(token: trimmedToken)
        putIOStatus = "Token saved · testing…"
    }

    /// A pasted Put.io OAuth token (`cargoctl settings secret set putio-token`).
    func savePutIOToken(_ token: String) throws {
        try storePutIOAccessToken(token)
    }

    func beginPutIOAuthorization() throws -> URL {
        let oauthState = UUID().uuidString
        let url = try PutIOOAuth.authorizationURL(state: oauthState)
        pendingOAuthState = oauthState
        try store.replace(with: state)
        putIOStatus = "Waiting for Put.io authorization…"
        return url
    }

    func finishPutIOAuthorization(from callbackURL: URL) async throws {
        guard let pendingOAuthState else {
            throw PutIOOAuth.OAuthError.invalidCallback
        }
        let callback = try PutIOOAuth.parseCallback(callbackURL, expectedState: pendingOAuthState)
        self.pendingOAuthState = nil
        try storePutIOAccessToken(callback.accessToken)
        await refreshFromPutIO()
    }

    func removePutIOToken() throws {
        try keychain.deleteToken()
        putIOClient = UnconfiguredPutIOClient()
        putIOStatus = "Not connected yet"
    }

    func saveLibraryRoot(_ url: URL) throws {
        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        state.settings.libraryRootBookmark = bookmark
        state.settings.libraryRootPath = url.path
        watchlistLibraryAvailable = nil
        libraryRootResolutionAttempted = true
        resolvedLibraryRootURL = url
        libraryRootBookmarkNeedsRepair = false
        try persist()
    }

    func saveDirectorySettings(staging: String, movies: String, tvShows: String) throws {
        let values = [staging, movies, tvShows].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard values.allSatisfy({ !$0.isEmpty }) else {
            throw SettingsError.emptyDirectoryName
        }
        guard !values.contains(where: { $0.lowercased() == TheaterMediaEngine.libraryCacheFolderName }) else {
            throw SettingsError.reservedDirectoryName
        }

        var next = state.settings
        next.stagingDirectoryName = values[0]
        next.moviesDirectoryName = values[1]
        next.tvShowsDirectoryName = values[2]
        try Self.validateShelves(next.shelves, settings: next)

        state.settings.stagingDirectoryName = values[0]
        state.settings.moviesDirectoryName = values[1]
        state.settings.tvShowsDirectoryName = values[2]
        watchlistLibraryAvailable = nil
        try persist()
    }

    func saveWorkflowSettings(
        automaticSync: Bool,
        automaticOrganization: Bool,
        notifications: Bool,
        launchAtLogin: Bool,
        automaticRemoteCleanup: Bool,
        automaticInboxCleanup: Bool
    ) throws {
        try LaunchAtLogin.setEnabled(launchAtLogin)
        state.settings.automaticSyncEnabled = automaticSync
        state.settings.automaticOrganizationEnabled = automaticOrganization
        state.settings.notificationsEnabled = notifications
        state.settings.launchAtLoginEnabled = launchAtLogin
        state.settings.automaticRemoteCleanupEnabled = automaticRemoteCleanup
        state.settings.automaticInboxCleanupEnabled = automaticInboxCleanup
        try persist()
    }

    func updateSettings(_ mutate: (inout CargoSettings) throws -> Void) throws {
        var settings = state.settings
        try mutate(&settings)
        if settings.launchAtLoginEnabled != state.settings.launchAtLoginEnabled {
            try LaunchAtLogin.setEnabled(settings.launchAtLoginEnabled)
        }
        let openSubtitlesChanged = settings.openSubtitlesAPIKey != state.settings.openSubtitlesAPIKey
            || settings.openSubtitlesUsername != state.settings.openSubtitlesUsername
        state.settings = settings
        if openSubtitlesChanged { forgetServiceCheck(CargoServiceSetup.openSubtitles.id) }
        state.settings.libraryCleanup.syncActiveSince(now: Date())
        if !state.settings.libraryCleanup.enabled {
            state.leavingNoticeIDs = []
            state.lastLeavingNoticeAt = nil
        }
        try persist()
    }

    func clearLibraryRoot() throws {
        state.settings.libraryRootBookmark = nil
        state.settings.libraryRootPath = nil
        watchlistLibraryAvailable = false
        libraryRootResolutionAttempted = true
        resolvedLibraryRootURL = nil
        libraryRootBookmarkNeedsRepair = false
        try persist()
    }

    func libraryRootURL() -> URL? {
        if libraryRootResolutionAttempted {
            return resolvedLibraryRootURL
        }
        libraryRootResolutionAttempted = true

        let savedPath = state.settings.libraryRootPath

        if let bookmark = state.settings.libraryRootBookmark {
            var isStale = false
            guard let resolvedURL = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                // Cargo is deliberately not sandboxed. If macOS cannot
                // resolve an old scoped bookmark (for example after a volume
                // or signing change), the persisted path is still usable and
                // lets the app recover without opening a permission dialog.
                guard let savedPath else { return nil }
                let fallbackURL = URL(fileURLWithPath: savedPath, isDirectory: true)
                guard FileManager.default.fileExists(atPath: fallbackURL.path) else { return nil }
                libraryRootBookmarkNeedsRepair = true
                resolvedLibraryRootURL = fallbackURL
                return fallbackURL
            }

            if isStale,
               let refreshedBookmark = try? resolvedURL.bookmarkData(
                   options: [.withSecurityScope],
                   includingResourceValuesForKeys: nil,
                   relativeTo: nil
               ) {
                state.settings.libraryRootBookmark = refreshedBookmark
                state.settings.libraryRootPath = resolvedURL.path
                persistQuietly()
            }

            resolvedLibraryRootURL = resolvedURL
            libraryRootBookmarkNeedsRepair = false
            return resolvedURL
        }

        guard let path = savedPath else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        libraryRootBookmarkNeedsRepair = false
        resolvedLibraryRootURL = url
        return url
    }

    /// Walks the inbox on the calling thread. UI code reads `inboxListing`
    /// instead: a volume that blocks `open()` must not freeze the main thread.
    func inboxFileURLs() -> [URL] {
        guard let rootURL = libraryRootURL() else { return [] }
        return Self.scanInbox(root: rootURL, stagingDirectoryName: state.settings.stagingDirectoryName)
    }

    /// Re-lists the inbox off the main actor and publishes it to `inboxListing`.
    /// A scan that never returns blocks only later refreshes, never the UI.
    func refreshInboxListing() {
        guard !inboxScanRunning, let rootURL = libraryRootURL() else { return }
        inboxScanRunning = true
        let stagingDirectoryName = state.settings.stagingDirectoryName
        Task { [weak self] in
            let urls = await Task.detached(priority: .utility) {
                Self.scanInbox(root: rootURL, stagingDirectoryName: stagingDirectoryName)
            }.value
            guard let self else { return }
            inboxScanRunning = false
            if urls != inboxListing { inboxListing = urls }
        }
    }

    nonisolated static func scanInbox(root rootURL: URL, stagingDirectoryName: String) -> [URL] {
        let isAccessingScopedResource = rootURL.startAccessingSecurityScopedResource()
        defer {
            if isAccessingScopedResource {
                rootURL.stopAccessingSecurityScopedResource()
            }
        }

        let inboxURL = rootURL.appendingPathComponent(stagingDirectoryName, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: inboxURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return enumerator.compactMap { item in
            guard let url = item as? URL,
                  url.lastPathComponent != ".DS_Store",
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true,
                  LibraryOrganizer.isMediaFile(named: url.lastPathComponent) else {
                return nil
            }
            return url
        }
        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private var cyclesSinceInventoryWalk = 0
    private var rootListing: [RemoteFile] = []
    private var pendingRemoteJunk: [RemoteFile] = []
    /// The last inventory walk, unfiltered, for the transfer checks.
    var inventoryIndex = RemoteInventoryIndex()
    /// When each transfer first looked stuck. Resets when Cargo restarts.
    var transferStallSince: [Int: Date] = [:]
    /// The last inbox listing, for the dashboard. See `refreshInboxListing()`.
    private(set) var inboxListing: [URL] = [] {
        didSet { scheduleChangeNotification() }
    }
    private var inboxScanRunning = false
    /// True while `scanInboxNow()` organizes files. See `CargoCoordinator+Inbox.swift`.
    var manualInboxScanRunning = false
    private static let inventoryWalkEvery = 10

    /// Pulls account, transfers and the activity feed. The recursive inventory
    /// walk is the expensive part, so it runs only when something could have
    /// changed: a transfer completed since last time (from the event feed or
    /// the transfer list), an extraction in flight, the first run, an explicit
    /// `force` (the Refresh button) — and every tenth cycle regardless.
    private static let cycleLogger = Logger(subsystem: "app.cargo.Cargo", category: "cycle")

    func refreshFromPutIO(force: Bool = true) async {
        do {
            let account = try await putIOClient.fetchAccount()
            let transfers = try await putIOClient.fetchTransfers()
            let remoteFiles = try await putIOClient.fetchFiles(parentID: 0, types: nil)
            rootListing = remoteFiles
            let previouslyDone = Set(state.transfers.filter { [.completed, .seeding].contains($0.status) }.map(\.id))
            let newlyDone = transfers.contains { [.completed, .seeding].contains($0.status) && !previouslyDone.contains($0.id) }
            state.transfers = transfers
            if remoteFolderID == 0 {
                state.remoteFiles = Self.managedRemoteFiles(remoteFiles)
            } else if force {
                let folder = remoteFolderID
                let contents = try await putIOClient.fetchFiles(parentID: folder, types: nil)
                if remoteFolderID == folder { state.remoteFiles = Self.managedRemoteFiles(contents) }
            }

            let newEvents = try await processPutIOEvents()
            let somethingLanded = newlyDone || newEvents.contains { $0.kind == .transferCompleted }
            cyclesSinceInventoryWalk += 1
            let overdue = cyclesSinceInventoryWalk >= Self.inventoryWalkEvery
            if force || somethingLanded || overdue || !state.remoteMediaBaselineEstablished || !state.requestedExtractionFileIDs.isEmpty {
                cyclesSinceInventoryWalk = 0
                let inventory = try await fetchRemoteInventory()
                state.remoteMediaFiles = inventory.mediaFiles
                state.remoteFolders = inventory.folders
                state.remoteArchiveFiles = inventory.archives
                Self.cycleLogger.info("inventory walk: \(inventory.mediaFiles.count, privacy: .public) media, \(inventory.folders.count, privacy: .public) folders, \(inventory.archives.count, privacy: .public) archives")
            }
            reconcileWatchlistAcquisitions()
            assessTransfers()
            try persist()
            diskUsage = account.disk
            trashSummary = try? await putIOClient.fetchTrash()
            putIOStatus = "Connected as \(account.username)"
        } catch {
            if putIOClient is UnconfiguredPutIOClient {
                putIOStatus = "Not connected yet"
            } else {
                putIOStatus = "Put.io error · \(error.localizedDescription)"
                Self.cycleLogger.error("refresh failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Reads Put.io's activity feed since the last event we handled and mirrors
    /// it into History, so "what happened on Put.io" is answerable from Cargo.
    private func processPutIOEvents() async throws -> [PutIOEvent] {
        let events = try await putIOClient.fetchEvents()
        let newest = events.map(\.id).max()
        guard let lastSeen = state.lastPutIOEventID else {
            // First run: take the feed as the baseline, don't replay history.
            state.lastPutIOEventID = newest
            return []
        }
        let fresh = events.filter { $0.id > lastSeen }.sorted { $0.id < $1.id }
        for event in fresh {
            switch event.kind {
            case .transferCompleted:
                recordHistory(kind: .info, title: "Put.io finished a transfer", detail: event.name)
            case .transferError:
                recordHistory(kind: .warning, title: "Put.io transfer failed", detail: event.name)
            case .other:
                break
            }
        }
        if let newest { state.lastPutIOEventID = max(lastSeen, newest) }
        return fresh
    }

    /// Asks Put.io to unpack archives it has not been asked about yet, and
    /// clears archives whose extraction finished (their videos are now files).
    private func reconcileArchives(summary: inout CargoBackgroundCycleSummary) async {
        guard state.settings.automaticExtractEnabled else { return }
        let pending = state.remoteArchiveFiles.filter { !state.requestedExtractionFileIDs.contains($0.id) }
        if !pending.isEmpty {
            do {
                try await putIOClient.extractFiles(ids: pending.map(\.id))
                state.requestedExtractionFileIDs.append(contentsOf: pending.map(\.id))
                summary.extracting = pending.map(\.displayPath)
                recordHistory(
                    kind: .info,
                    title: "Asked Put.io to extract",
                    detail: pending.map(\.displayPath).joined(separator: ", ")
                )
            } catch {
                recordHistory(kind: .warning, title: "Put.io extraction request failed", detail: error.localizedDescription)
            }
        }
        guard !state.requestedExtractionFileIDs.isEmpty, let extractions = try? await putIOClient.fetchExtractions() else { return }
        for archive in state.remoteArchiveFiles where state.requestedExtractionFileIDs.contains(archive.id) {
            guard let extraction = extractions.last(where: { $0.name == archive.name }) else { continue }
            switch extraction.status {
            case .completed:
                state.requestedExtractionFileIDs.removeAll { $0 == archive.id }
                if state.settings.automaticRemoteCleanupEnabled {
                    do {
                        try await putIOClient.deleteFile(fileID: archive.id, skipTrash: false)
                        state.remoteArchiveFiles.removeAll { $0.id == archive.id }
                        recordHistory(kind: .success, title: "Extracted and removed archive", detail: archive.displayPath)
                    } catch {
                        recordHistory(kind: .warning, title: "Could not remove extracted archive", detail: "\(archive.displayPath): \(error.localizedDescription)")
                    }
                } else {
                    recordHistory(kind: .success, title: "Put.io extracted", detail: archive.displayPath)
                }
            case .error:
                state.requestedExtractionFileIDs.removeAll { $0 == archive.id }
                let detail = "\(archive.displayPath): \(extraction.message ?? "Put.io could not unpack it")"
                summary.failures.append(detail)
                recordHistory(kind: .failure, title: "Extraction failed", detail: detail)
            case .inProgress, .unknown:
                break
            }
        }
        persistQuietly()
    }

    /// Sends extras and leftover release folders to Put.io's trash, so a wrong
    /// call stays recoverable.
    private func removeRemoteJunk() async {
        guard state.settings.automaticRemoteCleanupEnabled else { return }
        let junk = pendingRemoteJunk
        pendingRemoteJunk = []
        for file in junk {
            do {
                try await putIOClient.deleteFile(fileID: file.id, skipTrash: false)
                state.remoteFolders.removeAll { $0.id == file.id }
                recordHistory(kind: .info, title: "Moved junk to Put.io trash", detail: file.displayPath)
            } catch {
                recordHistory(kind: .warning, title: "Could not remove Put.io junk", detail: "\(file.displayPath): \(error.localizedDescription)")
            }
        }
        persistQuietly()
    }

    func requestExtraction(remoteFileID: Int) async throws {
        if try await executeRemoteIfNeeded(.requestExtraction(remoteFileID: remoteFileID)) { return }
        guard let archive = state.remoteArchiveFiles.first(where: { $0.id == remoteFileID }) else {
            throw SettingsError.remoteFileMissing
        }
        try await putIOClient.extractFiles(ids: [archive.id])
        if !state.requestedExtractionFileIDs.contains(archive.id) {
            state.requestedExtractionFileIDs.append(archive.id)
        }
        try persist()
        recordHistory(kind: .info, title: "Asked Put.io to extract", detail: "\(archive.displayPath) · manual")
    }

    // MARK: - Clearing

    func clearHistory() {
        if isRemoteClientMode {
            Task { try? await remoteClientSession.execute(.clearHistory) }
            return
        }
        state.history.removeAll()
        state.lastUpdated = Date()
        persistQuietly()
    }

    /// Routine entries older than 30 days go; warnings and failures stay 90.
    private func pruneHistory() {
        let now = Date()
        state.history.removeAll { entry in
            let age = now.timeIntervalSince(entry.date)
            switch entry.kind {
            case .info, .success: return age > 30 * 86_400
            case .warning, .failure: return age > 90 * 86_400
            }
        }
    }

    func clearFailedJobs() {
        if isRemoteClientMode {
            Task { try? await remoteClientSession.execute(.clearFailedJobs) }
            return
        }
        state.localJobs.removeAll { $0.status == .failed }
        persistQuietly()
    }

    /// "Deleted" markers only matter while the inventory could still show the
    /// file; once Put.io no longer lists it, forget it.
    private func pruneDeletedMarkers() {
        let live = Set(state.remoteMediaFiles.map(\.id)).union(state.remoteFiles.map(\.id)).union(state.remoteArchiveFiles.map(\.id))
        state.deletedRemoteFileIDs.removeAll { !live.contains($0) }
        let liveFolders = Set(state.remoteFolders.map(\.id))
        state.deletedRemoteFolderIDs.removeAll { !liveFolders.contains($0) }
    }

    func emptyPutIOTrash() async throws {
        try await putIOClient.emptyTrash()
        trashSummary = PutIOTrashSummary(count: 0, bytes: 0)
        recordHistory(kind: .success, title: "Emptied Put.io trash", detail: "manual")
    }

    func runBackgroundCycle() async -> CargoBackgroundCycleSummary {
        if isRemoteClientMode {
            var summary = CargoBackgroundCycleSummary()
            do {
                _ = try await remoteClientSession.execute(.refresh)
            } catch {
                summary.failures = [error.localizedDescription]
            }
            return summary
        }
        var summary = CargoBackgroundCycleSummary()
        await refreshFromPutIO(force: false)
        await reconcileArchives(summary: &summary)
        await removeRemoteJunk()
        await removeLeftoverRemoteCopies()
        pruneHistory()
        pruneDeletedMarkers()
        cleanupEndedTheaterCaches()
        recheckPendingLibraryTrash()
        summary.watchlistAdded = await refreshIMDbWatchlist(force: false)
        await scanLibrary()
        await enrichMetadata()
        await checkYouTubeFollows()
        await checkFollowedListSourcesIfNeeded()
        startFilmListRefresh()
        await checkWatchlistReleasesIfNeeded()
        await fetchFollowedEpisodes()
        noticeNewSeasons()

        let previousRemoteMediaFileIDs = Set(state.seenRemoteMediaFileIDs)
        let isFirstObservation = !state.remoteMediaBaselineEstablished
        let newlyDiscoveredMedia = isFirstObservation
            ? []
            : state.remoteMediaFiles.filter { !previousRemoteMediaFileIDs.contains($0.id) }
        state.seenRemoteMediaFileIDs = state.remoteMediaFiles.map(\.id).sorted()
        state.remoteMediaBaselineEstablished = true
        persistQuietly()

        if !newlyDiscoveredMedia.isEmpty {
            Self.cycleLogger.info("discovered: \(newlyDiscoveredMedia.map(\.name).joined(separator: ", "), privacy: .public)")
            summary.discovered = newlyDiscoveredMedia.map(\.displayPath)
            let detail = newlyDiscoveredMedia.map(\.displayPath).joined(separator: ", ")
            recordHistory(
                kind: .info,
                title: "New Put.io media found",
                detail: "\(newlyDiscoveredMedia.count) item\(newlyDiscoveredMedia.count == 1 ? "" : "s"): \(detail)"
            )
        }

        if state.settings.automaticSyncEnabled {
            let (wanted, duplicates) = splitDuplicateReleases(newlyDiscoveredMedia)
            await removeDuplicateReleases(duplicates)
            for mediaFile in wanted {
                enqueueLocalSync(remoteFile: mediaFile)
            }
        }

        var waitingSeries = Set<String>()
        var publishedSeries = Set<String>()
        for jobID in queuedLocalSyncIDs() {
            guard let jobBeforeDownload = state.localJobs.first(where: { $0.id == jobID }) else { continue }
            let series = Self.episodeSeries(for: jobBeforeDownload.name)?.title
            if let series, waitingSeries.contains(series) { continue }
            if jobBeforeDownload.status == .downloading {
                if let series { waitingSeries.insert(series) }
                continue
            }
            guard jobBeforeDownload.status == .queued else { continue }
            let deletedFileIDsBefore = Set(state.deletedRemoteFileIDs)
            let deletedFolderIDsBefore = Set(state.deletedRemoteFolderIDs)
            await processLocalSync(remoteFileID: jobBeforeDownload.remoteFileID)

            if !deletedFileIDsBefore.contains(jobBeforeDownload.remoteFileID),
               state.deletedRemoteFileIDs.contains(jobBeforeDownload.remoteFileID) {
                summary.deleted.append(jobBeforeDownload.name)
            }
            let newlyDeletedFolderIDs = state.deletedRemoteFolderIDs.filter {
                !deletedFolderIDsBefore.contains($0)
            }
            summary.deletedFolders.append(contentsOf: newlyDeletedFolderIDs.compactMap { folderID in
                state.remoteFolders.first(where: { $0.id == folderID })?.displayPath
            })

            guard let jobAfterDownload = state.localJobs.first(where: { $0.id == jobID }) else { continue }
            switch jobAfterDownload.status {
            case .needsReview where state.settings.automaticOrganizationEnabled:
                do {
                    _ = try await organizeLocalJobRouted(jobID: jobID)
                    summary.downloaded.append(jobAfterDownload.name)
                    summary.organized.append(jobAfterDownload.name)
                    // Publish each show's first new episode before downloading
                    // the rest of the batch.
                    if let series, publishedSeries.insert(series).inserted {
                        await scanLibrary()
                    }
                } catch {
                    let detail = "\(jobAfterDownload.name): \(error.localizedDescription)"
                    summary.failures.append(detail)
                    recordHistory(kind: .failure, title: "Automatic organization failed", detail: detail)
                }
            case .needsReview:
                summary.downloaded.append(jobAfterDownload.name)
            case .failed:
                let detail = "\(jobAfterDownload.name): \(jobAfterDownload.errorMessage ?? "Download failed.")"
                summary.failures.append(detail)
            case .queued:
                // A partial copy resumes next cycle. Keep its place in the
                // season without holding up other titles.
                if let series { waitingSeries.insert(series) }
            default:
                break
            }
        }

        await scanLibrary()
        markDownloadedEpisodes()
        refreshInboxListing()
        await retryMissingSubtitles()
        if state.settings.automaticTransferCleanEnabled,
           state.transfers.contains(where: { [.completed, .seeding].contains($0.status) }) {
            do {
                try await putIOClient.cleanFinishedTransfers()
                state.transfers.removeAll { $0.status == .completed || $0.status == .seeding }
                try persist()
            } catch {
                recordHistory(kind: .warning, title: "Could not clear finished transfers", detail: error.localizedDescription)
            }
        }
        return summary
    }

    private func fetchRemoteInventory() async throws -> (mediaFiles: [RemoteFile], folders: [RemoteFile], archives: [RemoteFile]) {
        var mediaFilesByID = [Int: RemoteFile]()
        var foldersByID = [Int: RemoteFile]()
        var archivesByID = [Int: RemoteFile]()
        var folderQueue: [(id: Int, path: String)] = []

        for file in Self.managedRemoteFiles(rootListing) {
            if file.isFolder {
                var folder = file
                folder.path = file.name
                foldersByID[file.id] = folder
                folderQueue.append((id: file.id, path: file.name))
            } else if file.isMediaFile {
                var mediaFile = file
                mediaFile.path = file.name
                mediaFilesByID[file.id] = mediaFile
            } else if file.isArchive {
                var archive = file
                archive.path = file.name
                archivesByID[file.id] = archive
            }
        }

        var visitedFolderIDs = Set<Int>()
        var childrenByFolder: [Int: [RemoteFile]] = [0: rootListing]

        while let folder = folderQueue.popLast() {
            guard visitedFolderIDs.insert(folder.id).inserted else { continue }
            // Unfiltered: RemoteJunk needs a folder's full listing to know that
            // it holds only leftovers.
            let files = try await putIOClient.fetchFiles(parentID: folder.id, types: nil)
            childrenByFolder[folder.id] = files
            for file in files {
                if file.isFolder {
                    var folderFile = file
                    folderFile.path = Self.joinRemotePath(folder.path, file.name)
                    foldersByID[file.id] = folderFile
                    folderQueue.append(
                        (id: file.id, path: Self.joinRemotePath(folder.path, file.name))
                    )
                } else if file.isMediaFile {
                    var mediaFile = file
                    mediaFile.path = Self.joinRemotePath(folder.path, file.name)
                    mediaFilesByID[file.id] = mediaFile
                } else if file.isArchive {
                    var archive = file
                    archive.path = Self.joinRemotePath(folder.path, file.name)
                    archivesByID[file.id] = archive
                }
            }
        }

        let junk = RemoteJunk.classify(
            folders: foldersByID,
            children: childrenByFolder,
            mediaFiles: Array(mediaFilesByID.values)
        )
        pendingRemoteJunk = junk.removable
        junk.extraVideoIDs.forEach { mediaFilesByID[$0] = nil }
        inventoryIndex = RemoteInventoryIndex(children: childrenByFolder, extraVideoIDs: junk.extraVideoIDs)

        func sorted(_ files: Dictionary<Int, RemoteFile>.Values) -> [RemoteFile] {
            files.sorted { $0.displayPath.localizedStandardCompare($1.displayPath) == .orderedAscending }
        }
        return (sorted(mediaFilesByID.values), sorted(foldersByID.values), sorted(archivesByID.values))
    }

    static func joinRemotePath(_ parent: String, _ child: String) -> String {
        parent.isEmpty ? child : "\(parent)/\(child)"
    }

    static let watchlistTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    func updateLocalJob(
        at index: Int,
        status: LocalSyncStatus,
        progress: Double,
        destination: String?,
        errorMessage: String?
    ) {
        guard state.localJobs.indices.contains(index) else { return }
        state.localJobs[index].status = status
        state.localJobs[index].progress = progress
        state.localJobs[index].destination = destination
        state.localJobs[index].errorMessage = errorMessage
        state.localJobs[index].updatedAt = Date()
        persistQuietly()
    }

    static func safeFilename(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "untitled-download" : cleaned
    }

    func recordHistory(kind: CargoHistoryKind, title: String, detail: String, persisting: Bool = true) {
        state.history.insert(
            CargoHistoryEntry(
                id: UUID(),
                date: Date(),
                kind: kind,
                title: title,
                detail: detail
            ),
            at: 0
        )
        state.history = Array(state.history.prefix(200))
        state.lastUpdated = Date()
        if persisting { persistQuietly() }
    }

    static func managedRemoteFiles(_ files: [RemoteFile]) -> [RemoteFile] {
        files.filter { $0.isFolder || $0.isMediaFile || $0.isArchive }
    }

    /// Re-imports any due followed list sources (cargo#114) during the background cycle.
    func checkFollowedListSourcesIfNeeded(now: Date = Date()) async {
        guard state.followedListSources.contains(where: { $0.isDue(now: now) }) else { return }
        _ = try? await CargoRemoteController(coordinator: self).checkFollowedListSources(
            CargoFollowedListCheckRequest(id: nil, force: false)
        )
    }
}
