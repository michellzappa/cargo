import CargoRemoteKit
import AppKit

/// Native macOS Discover page backed by the same IMDb Lite TMDB endpoints as iPhone.
@MainActor
final class IMDbLiteDiscoverPageViewController: PageViewController, NSSearchFieldDelegate {
    private enum ViewMode: Int {
        case list, posters
    }

    private var scope = CargoDiscoverScope.titles
    private let lookup = CargoDiscoverLookup()
    private let browser = CargoDiscoverBrowser()
    private var viewMode: ViewMode = .posters

    private var titleResults: [CargoIMDbLiteSearchHit] = []

    /// The shared visibility rule on the loaded list. A text search shows everything. The state is live,
    /// so a title that leaves Discover goes at once and returns after Undo.
    private var visibleTitleResults: [CargoIMDbLiteSearchHit] {
        let results = titleResults.filter { !browser.hidesWatched(coordinator.titleState(for: $0.personalTitle)) }
        guard browser.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return results }
        return results.filter { coordinator.isVisibleInDiscover($0, showWatched: browser.showWatched) }
    }
    private var nextTitlePage: Int?
    private var paginationCheckPending = false
    private var hasRequestedTitles = false
    private var cachedAt: Date?
    private struct SourceMenuSignature: Equatable {
        let groups: [CargoDiscoverSourceGroup]
        let savedViews: [CargoSavedDiscoverView]
        let networkCountries: [CargoTVNetworks.Country]
        let kind: CargoDiscoverKind
        let source: CargoDiscoverQuerySource
    }

    private var submittedQuery: String { browser.searchText }
    private var menuSignature: SourceMenuSignature?
    private var chipSignature: [CargoDiscoverChip] = []
    private var genreTask: Task<Void, Never>?
    private var servicesTask: Task<Void, Never>?
    private var destinationsTask: Task<Void, Never>?
    private var streamerTasks: [CargoDiscoverKind: Task<Void, Never>] = [:]
    private var availableDestinations: [CargoDestinationSummary] = []

    private var selectedPerson: CargoIMDbLitePerson?
    private var selectedPersonName: String?
    private var personMediaType: CargoIMDbLiteMediaType = .all
    private var personRoleFilter: CargoPersonCreditRoleFilter = .all

    private var isLoading = false
    private var loadError: String?
    private var activeTask: Task<Void, Never>?

    private var posterGridController: PosterGridViewController?
    private var personTableController: PersonFilmographyTableController?

    /// The YouTube rows for an empty search. They load when the scope opens. Refresh reads the feeds again.
    private var discoverState: CargoYouTubeDiscoverState?
    private var discoverError: String?
    private var discoverLoading = false
    private var showsDiscoverRows: Bool { scope == .youtube && lookup.query.isEmpty && selectedPerson == nil }

    private lazy var scopePicker: NSPopUpButton = {
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        picker.addItems(withTitles: CargoDiscoverScope.searchScopes.map(\.label))
        picker.target = self
        picker.action = #selector(changeScope(_:))
        picker.setAccessibilityLabel("Search scope")
        return picker
    }()

    private lazy var kindSegment: NSSegmentedControl = {
        let control = modernFilterSegments(labels: CargoDiscoverPill.available(youtubeReady: false).map(\.title), action: #selector(kindChanged(_:)))
        control.selectedSegment = CargoDiscoverKind.allCases.firstIndex(of: browser.kind) ?? 0
        return control
    }()

    private lazy var sourcePopup: NSPopUpButton = {
        let popup = modernFilterPopup(width: 190, symbolName: "square.stack")
        popup.setAccessibilityLabel("Source")
        return popup
    }()

    private lazy var chipsStack: NSStackView = {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.setContentHuggingPriority(.required, for: .horizontal)
        return stack
    }()

    private lazy var filterButton = barButton("Filters", action: #selector(showFilters(_:)))
    private lazy var destinationsButton = barButton("Destinations", action: #selector(showDestinationsMenu(_:)))
    private let freshnessLabel = Theme.label(style: .caption, color: .secondaryLabelColor)
    private let paginationLabel = Theme.label("Loading more titles…", style: .caption, color: .secondaryLabelColor)
    private lazy var retryTitlesButton = barButton("Retry Titles", action: #selector(retryTitles))

    private lazy var resetFilterButton: NSButton = {
        let button = barButton("Back to People", action: #selector(backToPeople))
        button.controlSize = .regular
        button.isHidden = true
        return button
    }()

    private lazy var browsePersonButton: NSButton = {
        let button = barButton("Browse Titles", action: #selector(browsePerson))
        button.controlSize = .regular
        button.isHidden = true
        return button
    }()

    private lazy var searchField: NSSearchField = {
        let field = NSSearchField()
        field.placeholderString = CargoDiscoverScope.titles.prompt
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = true
        field.controlSize = .large
        field.font = .systemFont(ofSize: 13)
        field.delegate = self
        field.target = self
        field.action = #selector(submitSearch(_:))
        field.widthAnchor.constraint(equalToConstant: 200).isActive = true
        return field
    }()

    private lazy var personMediaSegment = modernFilterSegments(
        labels: CargoIMDbLiteMediaType.allCases.map(\.title),
        action: #selector(personMediaChanged(_:))
    )
    private lazy var personRoleSegment = modernFilterSegments(
        labels: CargoPersonCreditRoleFilter.allCases.map(\.title),
        action: #selector(personRoleChanged(_:))
    )
    private lazy var viewModeSegment: NSSegmentedControl = viewModeToggle(selected: viewMode.rawValue, action: #selector(viewModeChanged(_:)))

    deinit {
        activeTask?.cancel()
        genreTask?.cancel()
        servicesTask?.cancel()
        destinationsTask?.cancel()
        streamerTasks.values.forEach { $0.cancel() }
    }

    override func contentKeyViews() -> [NSView] {
        guard !showsTitleCard, let posterGridController else { return super.contentKeyViews() }
        return [list.keyView, posterGridController.keyView]
    }

    override func focusSearch() -> Bool {
        guard !showsTitleCard, !searchField.isHidden else { return false }
        view.window?.makeFirstResponder(searchField)
        return true
    }

    override func headerAccessories() -> [NSView]? {
        [
            destinationsButton, kindSegment, scopePicker, searchField, sourcePopup, filterButton,
            personMediaSegment, personRoleSegment, viewModeSegment, resetFilterButton,
            browsePersonButton, chipsStack, freshnessLabel, paginationLabel, retryTitlesButton
        ]
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let grid = PosterGridViewController()
        posterGridController = grid
        grid.onScroll = { [weak self] in self?.schedulePaginationCheck() }
        list.onScroll = { [weak self] in self?.schedulePaginationCheck() }
        addChild(grid)
        grid.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(grid.view)
        NSLayoutConstraint.activate([
            grid.view.leadingAnchor.constraint(equalTo: list.view.leadingAnchor),
            grid.view.trailingAnchor.constraint(equalTo: list.view.trailingAnchor),
            grid.view.topAnchor.constraint(equalTo: list.view.topAnchor),
            grid.view.bottomAnchor.constraint(equalTo: list.view.bottomAnchor)
        ])

        let personTable = PersonFilmographyTableController()
        personTableController = personTable
        personTable.onOpen = { [weak self] hit in self?.showDetail(for: hit) }
        personTable.menuProvider = { [weak self] hit in self?.titleMenuActions(for: hit) ?? [] }
        addChild(personTable)
        personTable.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(personTable.view)
        NSLayoutConstraint.activate([
            personTable.view.leadingAnchor.constraint(equalTo: list.view.leadingAnchor),
            personTable.view.trailingAnchor.constraint(equalTo: list.view.trailingAnchor),
            personTable.view.topAnchor.constraint(equalTo: list.view.topAnchor),
            personTable.view.bottomAnchor.constraint(equalTo: list.view.bottomAnchor)
        ])

        lookup.onChange = { [weak self] in self?.reload() }
        reload()
        loadInitialTitlesIfAvailable()
        loadGenres()
        loadServices()
        loadDestinations()
        loadStreamers(for: browser.kind)
    }

    override var subtitle: String {
        if let person = selectedPerson {
            let visibleCount = filteredCredits(for: person).count
            if visibleCount != person.credits.count {
                return "\(person.name) · \(visibleCount) of \(person.credits.count) credits"
            }
            return "\(person.name) · \(person.credits.count) credits"
        }
        if let selectedPersonName, isLoading {
            return "Loading \(selectedPersonName)…"
        }
        if showsDiscoverRows { return discoverState?.note ?? "Picked for you from YouTube" }
        if scope != .titles {
            return lookup.query.isEmpty ? scope.emptyPrompt : "\(scope.label) matching “\(lookup.query)”"
        }
        if isLoading { return "Loading titles…" }
        if case .filmList(let list) = browser.source, browser.searchText.isEmpty,
           let progress = coordinator.filmListProgress(list) {
            return "\(browser.heading) · \(progress.line)"
        }
        return "\(browser.heading) · \(visibleTitleResults.count) titles"
    }

    override var emptyState: EmptyState {
        if showsDiscoverRows {
            if let discoverError {
                return EmptyState(symbol: "exclamationmark.triangle", title: CargoErrorCopy.couldntLoad("Discover"), detail: discoverError)
            }
            if discoverLoading {
                return EmptyState(symbol: scope.symbol, title: "Loading…", detail: "Building your YouTube mix.")
            }
            return EmptyState(symbol: scope.symbol, title: scope.emptyPrompt, detail: discoverState?.note)
        }
        if let loadError = loadError ?? lookup.error {
            return EmptyState(symbol: "exclamationmark.triangle", title: CargoErrorCopy.couldntLoad("Discover"), detail: loadError)
        }
        if isLoading || lookup.isLoading {
            return EmptyState(
                symbol: "sparkles", title: "Loading…",
                detail: scope == .youtube ? "Searching YouTube." : "Fetching results from TMDB."
            )
        }
        if !coordinator.hasTMDBKey && !coordinator.isRemoteClientMode && scope != .youtube {
            return EmptyState(
                symbol: "sparkles",
                title: "Add a TMDB API key",
                detail: "Configure your TMDB key in Settings → Library to browse trending movies, studios, and people."
            )
        }
        if let person = selectedPerson {
            return EmptyState(.credits, CargoEmptyContext(isFiltered: !person.credits.isEmpty, query: person.name))
        }
        if scope != .titles {
            return EmptyState(
                symbol: scope.symbol,
                title: lookup.query.isEmpty ? scope.emptyPrompt : CargoEmptyState.make(.search, CargoEmptyContext(query: lookup.query)).title
            )
        }
        return EmptyState(
            symbol: "sparkles",
            title: CargoEmptyState.make(.discover).title,
            detail: browser.emptyDetail
        )
    }

    override func listActions() -> [RowAction] {
        if scope == .youtube, !lookup.query.isEmpty, coordinator.dashboardHasVideoDiscover {
            let query = lookup.query
            return [
                RowAction(title: "Add This Search to Discover") { [weak self] in
                    self?.run {
                        _ = try await self?.coordinator.loadYouTubeSeeds(CargoYouTubeSeedRequest(action: .add, text: query))
                    }
                }
            ]
        }
        if showsDiscoverRows, coordinator.dashboardHasVideoDiscover {
            return [RowAction(title: "Refresh Discover") { [weak self] in self?.loadDiscoverRows(refresh: true) }]
        }
        guard scope == .titles else { return [] }
        return [
            RowAction(title: "Refresh Titles") { [weak self] in
                self?.loadTitles(page: 1, append: false)
            }
        ]
    }

    override func reload() {
        syncDashboardState()
        guard let posterGridController, let personTableController else {
            super.reload()
            return
        }
        let sections = self.sections()
        let showingGrid = shouldShowPosterGrid
        list.emptyState = emptyState
        posterGridController.emptyState = emptyState
        personTableController.emptyState = emptyState
        // The first load of a title list shows poster placeholders (#269). YouTube results are 16:9, not posters.
        let posterRows = sections.reduce(0) { $0 + $1.rows.count }
        let phase = CargoPosterPlaceholders.phase(
            itemCount: posterRows, isLoading: isLoading, hasLoaded: true, error: loadError
        )
        posterGridController.placeholderCount = scope == .titles && !showsDiscoverRows && selectedPerson == nil
            ? (phase.isPlaceholder ? CargoPosterPlaceholders.gridCount : 0) : 0
        if shouldShowPersonTable, let person = selectedPerson {
            personTableController.apply(personTableEntries(for: person))
        } else if showingGrid, scope == .youtube {
            // YouTube keeps its Discover rows as titled sections of 16:9 cards.
            posterGridController.apply(sections: sections)
        } else if showingGrid {
            posterGridController.apply(sections.flatMap(\.rows))
        } else {
            list.apply(sections)
        }
        refreshAccessories()
        updatePresentation()
    }

    /// The pills (Movies, TV, YouTube) and the search scope list (Titles, People, Companies). The YouTube
    /// pill shows only while the resident has the key and the tools. When it goes, the page falls back to Titles.
    private func refreshScopePicker() {
        let youtubeReady = coordinator.dashboardYouTubeReady
        let hasVideoDiscover = coordinator.dashboardHasVideoDiscover
        let hasVideoSources = hasVideoDiscover && !youtubeReady
        let pills = CargoDiscoverPill.available(youtubeReady: youtubeReady, hasVideoSources: hasVideoSources)
        if kindSegment.segmentCount != pills.count {
            kindSegment.segmentCount = pills.count
            for (index, pill) in pills.enumerated() {
                kindSegment.setLabel(
                    CargoDiscoverPill.label(for: pill, youtubeReady: youtubeReady, hasVideoSources: hasVideoSources),
                    forSegment: index
                )
            }
            kindSegment.invalidateIntrinsicContentSize()
        }
        kindSegment.selectedSegment = pills.firstIndex(of: CargoDiscoverPill.selected(scope: scope, kind: browser.kind)) ?? 0
        if let index = CargoDiscoverScope.searchScopes.firstIndex(of: scope) {
            scopePicker.selectItem(at: index)
        } else if scope != .youtube || !hasVideoDiscover {
            scope = .titles
            lookup.clear()
            scopePicker.selectItem(at: 0)
            searchField.stringValue = browser.searchText
            DispatchQueue.main.async { [weak self] in self?.reload() }
        }
    }

    override func refreshAccessories() {
        refreshScopePicker()
        let isTitlesMode = scope == .titles
        let hasPerson = selectedPerson != nil
        let inPersonDetail = hasPerson || selectedPersonName != nil
        destinationsButton.isHidden = availableDestinations.isEmpty && coordinator.dashboardDestinations.isEmpty
        kindSegment.isHidden = !isTitlesMode && scope != .youtube
        scopePicker.isHidden = scope == .youtube
        sourcePopup.isHidden = !isTitlesMode
        refreshSourceMenu()
        refreshChips()
        filterButton.isHidden = !isTitlesMode
        let activeFilters = browser.chips.filter { $0.kind != .source }.count
        filterButton.title = activeFilters == 0 ? "Filters" : "Filters (\(activeFilters))"
        personMediaSegment.isHidden = !hasPerson
        personMediaSegment.selectedSegment = CargoIMDbLiteMediaType.allCases.firstIndex(of: personMediaType) ?? 0
        personRoleSegment.isHidden = !hasPerson
        personRoleSegment.selectedSegment = CargoPersonCreditRoleFilter.allCases.firstIndex(of: personRoleFilter) ?? 0
        browsePersonButton.isHidden = !hasPerson
        freshnessLabel.stringValue = cachedAt.map(CargoDiscoverBrowser.cacheLabel(fetchedAt:)) ?? ""
        freshnessLabel.isHidden = !isTitlesMode || cachedAt == nil
        viewModeSegment.isHidden = !isTitlesMode && scope != .youtube && !inPersonDetail
        resetFilterButton.isHidden = !inPersonDetail
        paginationLabel.isHidden = !isTitlesMode || !isLoading || titleResults.isEmpty
        let error = isTitlesMode ? loadError : lookup.error
        retryTitlesButton.title = isTitlesMode ? "Retry Titles" : "Retry Search"
        retryTitlesButton.isHidden = error == nil
        retryTitlesButton.toolTip = error
        searchField.placeholderString = scope.prompt
        searchField.setAccessibilityLabel("Search " + scope.label)
        refreshHeaderLayout()
    }

    override func sections() -> [ListSection] {
        if let person = selectedPerson {
            let rows = filteredCredits(for: person).map { credit -> ListRow in
                let role = CargoPersonCreditRow.roleText(for: credit, filter: personRoleFilter)
                return titleRow(for: credit.title, extraDetail: role.isEmpty ? nil : role)
            }
            return [ListSection(title: "\(person.name) · Filmography", rows: rows)]
        }

        if showsDiscoverRows {
            let state = visibleDiscoverState
            return (state?.rows ?? []).map { row in
                ListSection(title: row.title, rows: row.items.compactMap { item in
                    item.row.map { youtubeRow(for: $0, channelID: item.channelID) }
                })
            }
        }

        if scope != .titles {
            let entries: [CargoDiscoverMatch] = scope == .companies && lookup.query.isEmpty
                ? [.company(CargoDiscoverLookupPage.featuredCompany)] : lookup.matches
            return [ListSection(rows: entries.map { match in
                switch match {
                case .person(let person):
                    let open = RowAction(title: "Open Filmography") { [weak self] in
                        self?.loadPerson(id: person.id, name: person.name)
                    }
                    return ListRow(
                        id: match.id, title: person.name, details: [person.knownForDepartment ?? "Person"],
                        thumbnail: person.profileURL.flatMap(URL.init(string:)), primaryAction: open, menuActions: [open]
                    )
                case .company(let company):
                    let open = RowAction(title: "Browse Titles") { [weak self] in self?.browse(company: company) }
                    return ListRow(
                        id: match.id, title: company.name, details: [company.originCountry].compactMap { $0 },
                        thumbnail: company.logoURL.flatMap(URL.init(string:)), primaryAction: open, menuActions: [open]
                    )
                case .video(let row):
                    return youtubeRow(for: row)
                }
            })]
        }

        let rows = visibleTitleResults.map { titleRow(for: $0) }
        return [ListSection(title: browser.heading, rows: rows)]
    }

    private var shouldShowPersonTable: Bool {
        selectedPerson != nil && viewMode == .list
    }

    private var shouldShowPosterGrid: Bool {
        if scope != .titles && scope != .youtube && selectedPerson == nil { return false }
        return viewMode == .posters
    }

    override func titleCardVisibilityChanged() {
        super.titleCardVisibilityChanged()
        updatePresentation()
    }

    private func updatePresentation() {
        guard let posterGridController, let personTableController else { return }
        let showingPersonTable = !showsTitleCard && shouldShowPersonTable
        let showingGrid = !showsTitleCard && !showingPersonTable && shouldShowPosterGrid
        list.view.isHidden = showsTitleCard || showingGrid || showingPersonTable
        posterGridController.view.isHidden = !showingGrid
        personTableController.view.isHidden = !showingPersonTable
        schedulePaginationCheck()
    }

    /// One YouTube or extension video result: thumbnail, channel, length and age, with Play now and optional Get.
    /// `CargoYouTubeResultRow` in CargoRemoteKit owns the text.
    private func youtubeRow(for row: CargoYouTubeResultRow, channelID: String? = nil) -> ListRow {
        let state: CargoYouTubeGetState = row.isExtensionVideo
            ? .available
            : coordinator.youtubeGetState(videoID: row.videoID)
        let get: RowAction? = row.isExtensionVideo ? nil : RowAction(title: CargoTitleMenu.get.title, isEnabled: state.canGet) { [weak self] in
            self?.run { try await self?.coordinator.getYouTube(videoID: row.videoID, title: row.title) }
        }
        let playNow = coordinator.playNowRowAction(row)
        let open: RowAction? = row.isExtensionVideo
            ? nil
            : RowAction(title: CargoTitleMenu.open.title) { [weak self] in self?.openYouTubePage(.video(row.videoID)) }
        let primaryAction: RowAction? = row.isExtensionVideo
            ? RowAction(title: CargoTitleMenu.playNow.title) { [weak self] in self?.coordinator.playYouTubeOnThisMac(row) }
            : open
        var details = [row.detailLine].filter { !$0.isEmpty }
        var badge: StatusBadge?
        var progress: Double?
        switch state {
        case .available:
            if row.isLive { badge = .live }
        case .inProgress(let job):
            details.append(job.statusLine)
            badge = state.badge
            progress = job.state == .running ? job.progress : nil
        case .inLibrary:
            badge = state.badge
        }
        return ListRow(
            id: "video-\(row.id)", title: row.title, details: details, badge: badge, progress: progress,
            thumbnail: row.thumbnailURL, isWideThumbnail: true, primaryAction: primaryAction,
            menuActions: (row.isLive || row.isExtensionVideo ? [open, playNow] : [open, playNow, get]).compactMap { $0 }
                + (channelID == nil ? [] : feedbackActions(for: row, channelID: channelID))
        )
    }

    /// The Discover state without the videos and channels that wait in the undo queue.
    private var visibleDiscoverState: CargoYouTubeDiscoverState? {
        guard var state = discoverState else { return nil }
        for action in coordinator.undoQueue.hidden {
            switch action {
            case .discoverVideo(let id): state = state.hiding(videoID: id)
            case .discoverChannel(let id): state = state.hiding(channelID: id)
            default: break
            }
        }
        return state
    }

    /// Not Interested, Fewer from This Channel and More Like This. A hide shows an Undo toast and sends the
    /// feedback after the undo delay. More Like This sends at once.
    private func feedbackActions(for row: CargoYouTubeResultRow, channelID: String?) -> [RowAction] {
        let videoID = row.isExtensionVideo ? row.playID : row.videoID
        func queue(_ action: CargoYouTubeFeedbackAction, hide: CargoUndoAction, message: String) -> RowAction {
            RowAction(title: action.title) { [weak self] in
                guard let self else { return }
                let coordinator = self.coordinator
                coordinator.undoQueue.enqueue(hide, message: message) { [weak self] in
                    do {
                        try await coordinator.sendYouTubeFeedback(videoID: videoID, action: action)
                    } catch {
                        self?.discoverError = error.localizedDescription
                    }
                    self?.reload()
                }
                self.reload()
            }
        }
        var actions = [RowAction.separator(), queue(.notInterested, hide: .discoverVideo(videoID), message: "Hiding \(row.title)…")]
        if let channelID {
            actions.append(queue(.fewerFromChannel, hide: .discoverChannel(channelID), message: "Showing fewer from this channel…"))
        }
        actions.append(RowAction(title: CargoYouTubeFeedbackAction.moreLikeThis.title) { [weak self] in
            self?.run { try await self?.coordinator.sendYouTubeFeedback(videoID: videoID, action: .moreLikeThis) }
        })
        return actions
    }

    private func loadDiscoverRows(refresh: Bool) {
        guard coordinator.dashboardHasVideoDiscover, !discoverLoading else { return }
        discoverLoading = true
        discoverError = nil
        reload()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.discoverLoading = false; self.reload() }
            do {
                self.discoverState = try await self.coordinator.loadYouTubeDiscover(refresh: refresh)
            } catch {
                self.discoverError = error.localizedDescription
            }
        }
    }

    private func titleMenuActions(for hit: CargoIMDbLiteSearchHit) -> [RowAction] {
        let chillQuery = CargoReleaseRanking.query(title: hit.title, year: hit.year, season: hit.returningSeason)
        let openDetails = RowAction(title: CargoTitleMenu.open.title) { [weak self] in
            self?.showDetail(for: hit)
        }
        let get = RowAction(title: CargoTitleMenu.search.title) { [weak self] in
            self?.coordinator.requestChillSearch(query: chillQuery)
        }
        let libraryItem = coordinator.visibleDashboardLibraryItems.first { $0.id == hit.libraryItemID }
        var menu = coordinator.titleMenu(
            for: hit.personalTitle, hit: hit, libraryItemID: libraryItem?.id,
            supplied: [.open: [openDetails], .get: [get], .play: coordinator.playRowActions(libraryItem)]
        )
        if let season = hit.returningSeason {
            // A series in the Library has no Search in its menu, so a Returning row names the season to search.
            menu.append(RowAction(title: "Search Season \(season)") { [weak self] in
                self?.coordinator.requestChillSearch(query: chillQuery)
            })
        }
        if let libraryItem, let root = coordinator.libraryRootURL() {
            menu.append(RowAction(title: "Reveal in Library") {
                NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(libraryItem.relativePath)])
            })
        }
        return menu
    }

    /// A title in the trash queue is not in the Library for the marks.
    private func titleMarks(for hit: CargoIMDbLiteSearchHit, state: CargoTitleState?) -> [CargoTitleMark] {
        let inLibrary = hit.libraryItemID.map { !coordinator.isPendingLibraryTrash(itemID: $0) } ?? false
        return CargoTitleMark.marks(for: state, inLibrary: inLibrary)
    }

    private func filteredCredits(for person: CargoIMDbLitePerson) -> [CargoIMDbLitePersonCredit] {
        CargoPersonCreditRow.filter(person.credits, mediaType: personMediaType, roleFilter: personRoleFilter)
    }

    private func personTableEntries(for person: CargoIMDbLitePerson) -> [PersonFilmographyTableController.Entry] {
        filteredCredits(for: person).map { credit in
            let state = coordinator.titleState(for: credit.title.personalTitle)
            return PersonFilmographyTableController.Entry(
                row: CargoPersonCreditRow(credit: credit, roleFilter: personRoleFilter),
                marks: titleMarks(for: credit.title, state: state),
                watchedNote: CargoTitleLine.watched(state)
            )
        }
    }

    private func titleRow(for hit: CargoIMDbLiteSearchHit, extraDetail: String? = nil) -> ListRow {
        let openDetails = RowAction(title: CargoTitleMenu.open.title) { [weak self] in
            self?.showDetail(for: hit)
        }
        let isSaved = coordinator.isIMDbLiteBookmarked(hit)
        let personal = hit.personalTitle
        let menu = titleMenuActions(for: hit)

        let isListMode = !shouldShowPosterGrid
        let state = coordinator.titleState(for: personal)
        let presentation = CargoDiscoverRowPresentation(hit: hit, isSaved: isSaved, state: state)
        let marks = titleMarks(for: hit, state: state)
        var details = [presentation.metadata]
        if let extraDetail, !extraDetail.isEmpty {
            if isListMode {
                details.append(extraDetail)
            } else {
                details[0] += " · " + extraDetail
            }
        }

        return ListRow(
            id: "\(hit.rowKey)-\(extraDetail ?? "")",
            title: isListMode ? hit.title : (hit.year.map { "\(hit.title) (\($0))" } ?? hit.title),
            details: details,
            summary: isListMode ? presentation.synopsis : nil,
            thumbnail: (hit.stillURL ?? hit.posterURL).flatMap(URL.init(string:)),
            reservesPosterSlot: isListMode,
            marks: marks,
            primaryAction: openDetails,
            menuActions: menu
        )
    }

    func showDetail(for hit: CargoIMDbLiteSearchHit) {
        let detail = DiscoverDetailViewController(
            seed: DiscoverTitle(hit: hit),
            coordinator: coordinator,
            onBack: { [weak self] in self?.closeTitleCard() },
            onPersonSelected: { [weak self] id, name in
                self?.closeTitleCard()
                self?.openPerson(id: id, name: name)
            },
            onCompanySelected: { [weak self] company in
                self?.closeTitleCard()
                self?.browse(company: company)
            },
            onTitleSelected: { [weak self] nextHit in self?.showDetail(for: nextHit) },
            backButtonTitle: "Back to Discover"
        )
        presentTitleCard(detail)
    }

    private func loadInitialTitlesIfAvailable() {
        guard !hasRequestedTitles, coordinator.hasTMDBKey || coordinator.isRemoteClientMode else { return }
        loadTitles(page: 1, append: false)
    }

    private func schedulePaginationCheck() {
        let hasNextPage = (scope == .titles && nextTitlePage != nil && loadError == nil)
            || (scope == .people && lookup.nextPage != nil && !lookup.isLoading && lookup.error == nil)
        guard !paginationCheckPending, !isLoading, hasNextPage else { return }
        paginationCheckPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            paginationCheckPending = false
            guard !showsTitleCard, selectedPersonName == nil, view.window?.isVisible == true,
                  !view.isHiddenOrHasHiddenAncestor, !isLoading else { return }
            view.layoutSubtreeIfNeeded()
            if scope == .people, list.isNearScrollEnd {
                lookup.loadMore()
            } else if scope == .titles, loadError == nil, let page = nextTitlePage {
                let nearEnd = shouldShowPosterGrid ? posterGridController?.isNearScrollEnd == true : list.isNearScrollEnd
                if nearEnd || titleResults.isEmpty { loadTitles(page: page, append: true) }
            }
        }
    }

    @objc private func retryTitles() {
        if scope == .titles {
            loadTitles(page: nextTitlePage ?? 1, append: nextTitlePage != nil)
        } else {
            lookup.retry()
        }
    }

    private func loadTitles(page: Int, append: Bool) {
        guard !append || !isLoading else { return }
        activeTask?.cancel()
        hasRequestedTitles = true
        if !append {
            titleResults = []
            nextTitlePage = nil
            cachedAt = nil
        }
        loadError = nil
        isLoading = true
        reload()

        let query = browser.query(page: page)
        activeTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let response = try await coordinator.discover(query)
                guard !Task.isCancelled else { return }
                if append {
                    var seen = Set(titleResults.map(\.id))
                    titleResults.append(contentsOf: response.results.filter { seen.insert($0.id).inserted })
                } else {
                    titleResults = response.results
                }
                nextTitlePage = response.nextPage.flatMap { $0 > page ? $0 : nil }
                cachedAt = [cachedAt, response.cachedAt].compactMap { $0 }.min()
                isLoading = false
                reload()
            } catch {
                guard !Task.isCancelled else { return }
                isLoading = false
                loadError = error.localizedDescription
                reload()
            }
        }
    }

    private func openPerson(id: Int, name: String) {
        scope = .people
        scopePicker.selectItem(at: CargoDiscoverScope.people.rawValue)
        loadPerson(id: id, name: name)
    }

    private func resetPersonFilters() {
        personMediaType = .all
        personRoleFilter = .all
        personTableController?.resetSort()
    }

    private func clearSelectedPerson() {
        activeTask?.cancel()
        selectedPerson = nil
        selectedPersonName = nil
        isLoading = false
        loadError = nil
        resetPersonFilters()
    }

    private func loadPerson(id: Int, name: String) {
        activeTask?.cancel()
        selectedPerson = nil
        selectedPersonName = name
        loadError = nil
        isLoading = true
        resetPersonFilters()
        reload()

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let person = try await coordinator.imdbLitePerson(id: id)
                guard !Task.isCancelled else { return }
                selectedPerson = person
                selectedPersonName = person.name
                isLoading = false
                reload()
            } catch {
                guard !Task.isCancelled else { return }
                isLoading = false
                loadError = error.localizedDescription
                reload()
            }
        }
    }

    private func browse(company: CargoIMDbLiteCompany) {
        selectSource(.company(company))
    }

    func browse(genre: CargoIMDbLiteGenre) {
        returnToTitles()
        browser.setGenre(id: genre.id, name: genre.name)
        reloadTitlesFromBrowser()
    }

    private func selectSource(_ newSource: CargoDiscoverQuerySource) {
        returnToTitles()
        browser.select(newSource)
        reloadTitlesFromBrowser()
    }

    private func returnToTitles() {
        closeTitleCard()
        scope = .titles
        scopePicker.selectItem(at: CargoDiscoverScope.titles.rawValue)
        clearSelectedPerson()
        lookup.clear()
    }

    private func reloadTitlesFromBrowser() {
        searchField.stringValue = browser.searchText
        loadTitles(page: 1, append: false)
    }

    private func refreshSourceMenu() {
        let groups = browser.sourceGroups
        let countries = browser.networkCountries
        let signature = SourceMenuSignature(
            groups: groups,
            savedViews: browser.savedViews,
            networkCountries: countries,
            kind: browser.kind,
            source: browser.source
        )
        guard signature != menuSignature else { return }
        menuSignature = signature

        let menu = NSMenu()
        func addSourceItem(_ title: String, source: CargoDiscoverQuerySource, to targetMenu: NSMenu, selected: Bool) {
            let item = NSMenuItem(title: title, action: #selector(chooseSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = source
            item.state = selected ? .on : .off
            targetMenu.addItem(item)
        }

        if !browser.savedViews.isEmpty {
            menu.addItem(NSMenuItem.sectionHeader(title: "Saved Views"))
            for view in browser.savedViews {
                let label = view.pinnedOnHome ? "\(view.name) (Home)" : view.name
                let item = NSMenuItem(title: label, action: #selector(chooseSavedView(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = view
                menu.addItem(item)
            }
        }

        let myServiceIDs = Set(browser.myServices.map(\.providerID))
        var hasTopLevelSelected = false
        for group in groups {
            if group.title == "Streamers" {
                menu.addItem(NSMenuItem.sectionHeader(title: "Streamers"))
                var primaryCount = 0
                var extraItems: [CargoDiscoverSourceItem] = []
                for entry in group.items {
                    let isMine: Bool = {
                        if case .streamer(let id, _) = entry.source { return myServiceIDs.contains(id) }
                        return false
                    }()
                    if isMine || primaryCount < 12 || entry.isSelected {
                        if !isMine && !entry.isSelected { primaryCount += 1 }
                        addSourceItem(entry.title, source: entry.source, to: menu, selected: entry.isSelected)
                        if entry.isSelected { hasTopLevelSelected = true }
                    } else {
                        extraItems.append(entry)
                    }
                }
                if !extraItems.isEmpty {
                    let moreItem = NSMenuItem(title: "More Services", action: nil, keyEquivalent: "")
                    let sub = NSMenu(title: "More Services")
                    for entry in extraItems {
                        addSourceItem(entry.title, source: entry.source, to: sub, selected: entry.isSelected)
                    }
                    moreItem.submenu = sub
                    menu.addItem(moreItem)
                }
                continue
            }
            if group.title == "Charts" {
                menu.addItem(NSMenuItem.sectionHeader(title: group.title))
                for entry in group.items {
                    addSourceItem(entry.title, source: entry.source, to: menu, selected: entry.isSelected)
                    if entry.isSelected { hasTopLevelSelected = true }
                }
                let collectionItem = NSMenuItem(title: "Find Collection…", action: #selector(promptCollection), keyEquivalent: "")
                collectionItem.target = self
                menu.addItem(collectionItem)
                continue
            }
            menu.addItem(NSMenuItem.sectionHeader(title: group.title))
            for entry in group.items {
                addSourceItem(entry.title, source: entry.source, to: menu, selected: entry.isSelected)
                if entry.isSelected { hasTopLevelSelected = true }
            }
        }

        if browser.kind == .tv {
            menu.addItem(NSMenuItem.sectionHeader(title: "TV Networks"))
            if case .network = browser.source, !hasTopLevelSelected {
                addSourceItem(CargoDiscoverBrowser.sourceTitle(browser.source), source: browser.source, to: menu, selected: true)
                hasTopLevelSelected = true
            }
            let networksItem = NSMenuItem(title: "Browse TV Networks", action: nil, keyEquivalent: "")
            let networksMenu = NSMenu(title: "Browse TV Networks")
            for country in countries {
                networksMenu.addItem(NSMenuItem.sectionHeader(title: country.name))
                for network in country.networks {
                    addSourceItem(
                        network.name,
                        source: network.source,
                        to: networksMenu,
                        selected: browser.source == network.source
                    )
                }
            }
            networksMenu.addItem(.separator())
            let addNetworkItem = NSMenuItem(
                title: "Add Network by TMDB ID…", action: #selector(promptAddNetwork), keyEquivalent: ""
            )
            addNetworkItem.target = self
            networksMenu.addItem(addNetworkItem)
            if !browser.customNetworks.isEmpty {
                let removeItem = NSMenuItem(title: "Remove Custom Network", action: nil, keyEquivalent: "")
                let removeSub = NSMenu(title: "Remove Custom Network")
                for network in browser.customNetworks {
                    let entry = NSMenuItem(title: network.name, action: #selector(removeCustomNetwork(_:)), keyEquivalent: "")
                    entry.target = self
                    entry.representedObject = network.id
                    removeSub.addItem(entry)
                }
                removeItem.submenu = removeSub
                networksMenu.addItem(removeItem)
            }
            networksItem.submenu = networksMenu
            menu.addItem(networksItem)
        }

        if !hasTopLevelSelected {
            addSourceItem(CargoDiscoverBrowser.sourceTitle(browser.source), source: browser.source, to: menu, selected: true)
        }

        sourcePopup.menu = menu
        if let selected = menu.items.first(where: { $0.state == .on }) { sourcePopup.select(selected) }
    }

    private func refreshChips() {
        let chips = browser.chips
        guard chips != chipSignature else { return }
        chipSignature = chips
        chipsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, chip) in chips.enumerated() {
            let button = NSButton(title: chip.label + " ✕", target: self, action: #selector(removeChip(_:)))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.tag = index
            button.setAccessibilityLabel("Remove \(chip.label)")
            chipsStack.addArrangedSubview(button)
        }
        if !chips.isEmpty {
            let clear = NSButton(title: "Clear", target: self, action: #selector(clearAll))
            clear.bezelStyle = .inline
            clear.controlSize = .small
            chipsStack.addArrangedSubview(clear)
        }
        chipsStack.isHidden = chips.isEmpty
    }

    /// Passes extensions, saved views, custom networks, and services to the browser.
    private func syncDashboardState() {
        let before = browser.source
        browser.setExtensions(coordinator.dashboardExtensions)
        browser.setSavedViews(coordinator.dashboardSavedDiscoverViews)
        browser.setCustomNetworks(coordinator.dashboardCustomTVNetworks)
        browser.setFilmLists(coordinator.filmLists)
        if !coordinator.isRemoteClientMode {
            browser.setMyServices(coordinator.dashboardMyServices)
        }
        if browser.source != before, hasRequestedTitles { loadTitles(page: 1, append: false) }
    }

    private func loadGenres() {
        genreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if let genres = try? await coordinator.imdbLiteGenres(), !Task.isCancelled {
                browser.setGenres(genres)
            }
            genreTask = nil
        }
    }

    private func loadServices() {
        servicesTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if let config = try? await coordinator.servicesConfig(), !Task.isCancelled {
                browser.setRegion(config.region)
                browser.setMyServices(config.services)
                refreshAccessories()
            }
            servicesTask = nil
        }
    }

    private func loadDestinations() {
        destinationsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if let list = try? await coordinator.loadDiscoverDestinations(), !Task.isCancelled {
                availableDestinations = list
                refreshAccessories()
            }
            destinationsTask = nil
        }
    }

    @objc private func showDestinationsMenu(_ sender: NSButton) {
        let destinations = availableDestinations.isEmpty ? coordinator.dashboardDestinations : availableDestinations
        guard !destinations.isEmpty else { return }
        let menu = NSMenu()
        for destination in destinations {
            let label = destination.sourceLabel.map { "\(destination.name) · \($0)" } ?? destination.name
            let item = NSMenuItem(title: label, action: #selector(openDestination(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = destination
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func openDestination(_ sender: NSMenuItem) {
        guard let destination = sender.representedObject as? CargoDestinationSummary else { return }
        let controller = CargoDestinationViewController(
            summary: destination,
            coordinator: coordinator,
            onBack: { [weak self] in self?.closeTitleCard() }
        )
        presentTitleCard(controller)
    }

    private func loadStreamers(for kind: CargoDiscoverKind) {
        streamerTasks[kind]?.cancel()
        streamerTasks[kind] = Task { @MainActor [weak self] in
            guard let self else { return }
            if let list = try? await coordinator.discoverStreamers(kind: kind), !Task.isCancelled {
                browser.setStreamers(list, for: kind)
                refreshAccessories()
            }
            streamerTasks[kind] = nil
        }
    }

    @objc private func kindChanged(_ sender: NSSegmentedControl) {
        let pills = CargoDiscoverPill.available(
            youtubeReady: coordinator.dashboardYouTubeReady,
            hasVideoSources: coordinator.dashboardHasVideoDiscover
        )
        guard pills.indices.contains(sender.selectedSegment) else { return }
        // The search text stays, and the new pill searches it at once (#482).
        // The switch to YouTube counts as a submit.
        let text = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .kind(let kind) = pills[sender.selectedSegment] else {
            guard scope != .youtube else { return }
            select(scope: .youtube, keepingText: true)
            if !text.isEmpty { searchLookup(text: text, debounce: false) }
            return
        }
        let kindChanged = kind != browser.kind
        let textChanged = text != browser.searchText
        if kindChanged {
            browser.setKind(kind)
            if browser.streamers[kind] == nil { loadStreamers(for: kind) }
        }
        if textChanged { browser.searchText = text }
        if scope == .youtube { select(scope: .titles, keepingText: true) }
        if kindChanged || textChanged { reloadTitlesFromBrowser() }
    }

    @objc private func chooseSource(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? CargoDiscoverQuerySource else { return }
        selectSource(source)
    }

    @objc private func chooseSavedView(_ sender: NSMenuItem) {
        guard let view = sender.representedObject as? CargoSavedDiscoverView else { return }
        returnToTitles()
        browser.applySavedView(view)
        if browser.streamers[browser.kind] == nil { loadStreamers(for: browser.kind) }
        reloadTitlesFromBrowser()
    }

    @objc private func removeChip(_ sender: NSButton) {
        let chips = browser.chips
        guard chips.indices.contains(sender.tag) else { return }
        browser.remove(chips[sender.tag])
        reloadTitlesFromBrowser()
    }

    @objc private func clearAll() {
        browser.clear()
        reloadTitlesFromBrowser()
    }

    @objc private func browsePerson() {
        guard let person = selectedPerson else { return }
        selectSource(.person(id: person.id, name: person.name))
    }

    @objc private func changeScope(_ sender: NSPopUpButton) {
        let scopes = CargoDiscoverScope.searchScopes
        guard scopes.indices.contains(sender.indexOfSelectedItem) else { return }
        select(scope: scopes[sender.indexOfSelectedItem])
    }

    /// `keepingText` leaves the search field as it is: a pill switch keeps the one Discover query.
    private func select(scope choice: CargoDiscoverScope, keepingText: Bool = false) {
        guard choice != scope else { return }
        if isLoading, scope == .titles, titleResults.isEmpty { hasRequestedTitles = false }
        closeTitleCard()
        clearSelectedPerson()
        scope = choice
        if !keepingText { searchField.stringValue = scope == .titles ? browser.searchText : "" }
        lookup.clear()
        if scope == .titles { loadInitialTitlesIfAvailable() }
        if scope == .youtube { loadDiscoverRows(refresh: false) }
        view.window?.makeFirstResponder(searchField)
        reload()
    }

    @objc private func showFilters(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, to menu: NSMenu, action: Selector, value: Any? = nil, selected: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = selected ? .on : .off
            menu.addItem(item)
        }
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: title)
            item.submenu = sub
            menu.addItem(item)
            return sub
        }

        let genreMenu = submenu("Genre")
        add("Any genre", to: genreMenu, action: #selector(chooseGenre(_:)), selected: browser.filters.genreID == nil)
        for genre in browser.kindGenres {
            add(genre.name, to: genreMenu, action: #selector(chooseGenre(_:)), value: genre,
                selected: browser.filters.genreID == genre.id)
        }
        if !browser.isFilmList {
            if browser.filters.keywordID != nil {
                let kwMenu = submenu("Keyword")
                add("Change Keyword…", to: kwMenu, action: #selector(promptKeyword))
                add("Clear Keyword", to: kwMenu, action: #selector(clearKeyword))
            } else {
                add("Keyword…", to: menu, action: #selector(promptKeyword))
            }
        }
        let yearMenu = submenu("Year")
        for preset in CargoDiscoverYearPreset.allCases {
            add(preset.title, to: yearMenu, action: #selector(chooseYear(_:)), value: preset,
                selected: browser.yearPreset == preset)
        }
        if !browser.isFilmList {
            let runtimeMenu = submenu("Runtime")
            for preset in CargoDiscoverRuntimePreset.allCases {
                add(preset.title, to: runtimeMenu, action: #selector(chooseRuntime(_:)), value: preset,
                    selected: browser.runtimePreset == preset)
            }
        }
        let ratingMenu = submenu("Minimum rating")
        for rating in CargoDiscoverBrowser.ratingChoices {
            add(rating.map { "\(Int($0))+" } ?? "Any rating", to: ratingMenu, action: #selector(chooseRating(_:)),
                value: rating ?? 0, selected: browser.filters.minRating == rating)
        }
        if !browser.isFilmList {
            let languageMenu = submenu("Language")
            add("Any language", to: languageMenu, action: #selector(chooseLanguage(_:)), selected: browser.filters.originalLanguage == nil)
            for option in CargoDiscoverBrowser.languageChoices {
                add(option.name, to: languageMenu, action: #selector(chooseLanguage(_:)), value: option.code,
                    selected: browser.filters.originalLanguage == option.code)
            }
            let countryMenu = submenu("Country")
            add("Any country", to: countryMenu, action: #selector(chooseCountry(_:)), selected: browser.filters.originCountry == nil)
            for option in CargoDiscoverBrowser.countryChoices {
                add(option.name, to: countryMenu, action: #selector(chooseCountry(_:)), value: option.code,
                    selected: browser.filters.originCountry == option.code)
            }
        }
        let sortMenu = submenu("Sort")
        add(browser.defaultSortTitle, to: sortMenu, action: #selector(chooseSort(_:)), selected: browser.filters.sortBy == nil)
        for option in CargoDiscoverSort.allCases {
            add(option.title, to: sortMenu, action: #selector(chooseSort(_:)), value: option,
                selected: browser.filters.sortBy == option)
        }
        menu.addItem(.separator())
        if !browser.isFilmList {
            add("Free to watch", to: menu, action: #selector(toggleFreeOnly), selected: browser.filters.freeOnly)
        }
        add("Hide titles in Library", to: menu, action: #selector(toggleHideLibrary), selected: browser.filters.hideInLibrary)
        add("Hide titles on Watchlist", to: menu, action: #selector(toggleHideWatchlist), selected: browser.filters.hideOnWatchlist)
        if browser.isFilmList {
            add("Hide Watched", to: menu, action: #selector(toggleHideWatched), selected: browser.filters.hideWatched)
        } else {
            add("Show Watched", to: menu, action: #selector(toggleShowWatched), selected: browser.showWatched)
        }
        menu.addItem(.separator())
        add("Save Current View…", to: menu, action: #selector(promptSaveView))
        if !browser.savedViews.isEmpty {
            let removeViewMenu = submenu("Remove Saved View")
            for view in browser.savedViews {
                add(view.name, to: removeViewMenu, action: #selector(removeSavedView(_:)), value: view.id)
            }
        }
        if browser.hasActiveState {
            menu.addItem(.separator())
            add("Clear", to: menu, action: #selector(clearAll))
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    @objc private func chooseGenre(_ sender: NSMenuItem) {
        let genre = sender.representedObject as? CargoIMDbLiteGenre
        browser.setGenre(id: genre?.id, name: genre?.name)
        reloadTitlesFromBrowser()
    }

    @objc private func chooseYear(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? CargoDiscoverYearPreset else { return }
        browser.setYear(preset)
        reloadTitlesFromBrowser()
    }

    @objc private func chooseRuntime(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? CargoDiscoverRuntimePreset else { return }
        browser.setRuntime(preset)
        reloadTitlesFromBrowser()
    }

    @objc private func chooseRating(_ sender: NSMenuItem) {
        let value = sender.representedObject as? Double ?? 0
        browser.setMinRating(value > 0 ? value : nil)
        reloadTitlesFromBrowser()
    }

    @objc private func chooseLanguage(_ sender: NSMenuItem) {
        browser.setOriginalLanguage(sender.representedObject as? String)
        reloadTitlesFromBrowser()
    }

    @objc private func chooseCountry(_ sender: NSMenuItem) {
        browser.setOriginCountry(sender.representedObject as? String)
        reloadTitlesFromBrowser()
    }

    @objc private func chooseSort(_ sender: NSMenuItem) {
        browser.setSortBy(sender.representedObject as? CargoDiscoverSort)
        reloadTitlesFromBrowser()
    }

    @objc private func clearKeyword() {
        browser.setKeyword(id: nil, name: nil)
        reloadTitlesFromBrowser()
    }

    @objc private func toggleFreeOnly() {
        browser.setFreeOnly(!browser.filters.freeOnly)
        reloadTitlesFromBrowser()
    }

    @objc private func toggleHideLibrary() {
        browser.setHideInLibrary(!browser.filters.hideInLibrary)
        reloadTitlesFromBrowser()
    }

    @objc private func toggleShowWatched() {
        browser.setShowWatched(!browser.showWatched)
        reloadTitlesFromBrowser()
    }

    @objc private func toggleHideWatched() {
        browser.setHideWatched(!browser.filters.hideWatched)
        reloadTitlesFromBrowser()
    }

    @objc private func toggleHideWatchlist() {
        browser.setHideOnWatchlist(!browser.filters.hideOnWatchlist)
        reloadTitlesFromBrowser()
    }

    @objc private func promptKeyword() {
        guard let query = promptText(
            title: "Filter by Keyword",
            message: "Search TMDB keywords (for example time travel, cyberpunk, heist).",
            placeholder: "Keyword",
            defaultValue: browser.keywordName ?? ""
        ) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let matches = try await coordinator.discoverKeywords(query: query)
                guard !matches.isEmpty else {
                    showInfoAlert(title: "No Matching Keywords", message: "TMDB returned no keywords for \"\(query)\".")
                    return
                }
                guard let picked = pickChoice(
                    title: "Choose Keyword",
                    message: "Select a TMDB keyword to apply.",
                    titles: matches.map(\.name),
                    items: matches
                ) else { return }
                browser.setKeyword(id: picked.id, name: picked.name)
                reloadTitlesFromBrowser()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func promptCollection() {
        guard let query = promptText(
            title: "Browse Collection",
            message: "Search TMDB movie collections and franchises.",
            placeholder: "Collection name"
        ) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let matches = try await coordinator.discoverCollections(query: query)
                guard !matches.isEmpty else {
                    showInfoAlert(title: "No Matching Collections", message: "TMDB returned no collections for \"\(query)\".")
                    return
                }
                guard let picked = pickChoice(
                    title: "Choose Collection",
                    message: "Select a collection to browse.",
                    titles: matches.map(\.name),
                    items: matches
                ) else { return }
                selectSource(.collection(id: picked.id, name: picked.name))
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func promptAddNetwork() {
        guard let raw = promptText(
            title: "Add TV Network",
            message: "Enter a TMDB network ID (for example 14 for PBS or 2739 for Disney+ Originals).",
            placeholder: "TMDB network ID"
        ) else { return }
        guard let id = Int(raw), id > 0 else {
            showInfoAlert(title: "Invalid Network ID", message: "Enter a positive TMDB network number.")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await coordinator.discoverCustomNetworks(
                    CargoCustomNetworkRequest(action: .add, network: CargoTVNetwork(id: id, name: ""))
                )
                browser.setCustomNetworks(updated)
                if let added = updated.first(where: { $0.id == id }) {
                    selectSource(.network(id: added.id, name: added.name))
                } else {
                    refreshAccessories()
                }
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func removeCustomNetwork(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await coordinator.discoverCustomNetworks(
                    CargoCustomNetworkRequest(action: .remove, id: id)
                )
                browser.setCustomNetworks(updated)
                refreshAccessories()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func promptSaveView() {
        let alert = NSAlert()
        alert.messageText = "Save Discover View"
        alert.informativeText = "Saves this source, filters, and search so you can reopen or pin it."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 28, width: 280, height: 24))
        field.stringValue = browser.heading
        field.placeholderString = "View name"
        let pinCheckbox = NSButton(checkboxWithTitle: "Pin on Apple TV Home", target: nil, action: nil)
        pinCheckbox.frame = NSRect(x: 0, y: 0, width: 280, height: 22)

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
        accessory.addSubview(field)
        accessory.addSubview(pinCheckbox)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let view = CargoSavedDiscoverView(
            name: name,
            query: browser.query(page: 1),
            pinnedOnHome: pinCheckbox.state == .on
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await coordinator.discoverSavedViews(
                    CargoSavedDiscoverViewRequest(action: .save, view: view)
                )
                browser.setSavedViews(updated)
                refreshAccessories()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func removeSavedView(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await coordinator.discoverSavedViews(
                    CargoSavedDiscoverViewRequest(action: .remove, id: id)
                )
                browser.setSavedViews(updated)
                refreshAccessories()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func promptText(
        title: String, message: String, placeholder: String, defaultValue: String = ""
    ) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = placeholder
        field.stringValue = defaultValue
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func pickChoice<T>(title: String, message: String, titles: [String], items: [T]) -> T? {
        guard let first = items.first else { return nil }
        if items.count == 1 { return first }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        popup.addItems(withTitles: titles)
        alert.accessoryView = popup
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let index = popup.indexOfSelectedItem
        return items.indices.contains(index) ? items[index] : first
    }

    private func showInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func personMediaChanged(_ sender: NSSegmentedControl) {
        let index = min(max(sender.selectedSegment, 0), CargoIMDbLiteMediaType.allCases.count - 1)
        let selected = CargoIMDbLiteMediaType.allCases[index]
        guard selected != personMediaType else { return }
        personMediaType = selected
        reload()
    }

    @objc private func personRoleChanged(_ sender: NSSegmentedControl) {
        let index = min(max(sender.selectedSegment, 0), CargoPersonCreditRoleFilter.allCases.count - 1)
        let selected = CargoPersonCreditRoleFilter.allCases[index]
        guard selected != personRoleFilter else { return }
        personRoleFilter = selected
        reload()
    }

    @objc private func viewModeChanged(_ sender: NSSegmentedControl) {
        viewMode = ViewMode(rawValue: sender.selectedSegment) ?? .posters
        reload()
    }

    @objc private func backToPeople() {
        closeTitleCard()
        clearSelectedPerson()
        reload()
    }

    @objc private func submitSearch(_ sender: NSSearchField) {
        let query = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        closeTitleCard()
        if scope == .titles {
            browser.searchText = query
            reloadTitlesFromBrowser()
        } else {
            searchLookup(text: query, debounce: false)
        }
    }

    private func searchLookup(text: String, debounce: Bool) {
        if selectedPersonName != nil || selectedPerson != nil {
            clearSelectedPerson()
        }
        lookup.search(scope: scope, text: text, debounce: debounce) { [weak coordinator] scope, query, page in
            guard let coordinator else { throw CancellationError() }
            if scope == .people {
                return .init(people: try await coordinator.imdbLitePeople(query: query, page: page))
            }
            if scope == .youtube {
                return .init(videos: try await coordinator.searchYouTube(query: query))
            }
            return .init(companies: try await coordinator.imdbLiteCompanies(query: query), query: query)
        }
    }

    func showPersonForTesting(_ person: CargoIMDbLitePerson, asList: Bool = true) {
        scope = .people
        scopePicker.selectItem(at: CargoDiscoverScope.people.rawValue)
        activeTask?.cancel()
        loadError = nil
        isLoading = false
        selectedPerson = person
        selectedPersonName = person.name
        resetPersonFilters()
        viewMode = asList ? .list : .posters
        viewModeSegment.selectedSegment = viewMode.rawValue
        reload()
    }

    var isShowingPersonTableForTesting: Bool {
        personTableController?.view.isHidden == false
    }

    var isShowingPosterGridForTesting: Bool {
        posterGridController?.view.isHidden == false
    }

    var isShowingListForTesting: Bool {
        !list.view.isHidden
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchField else { return }
        if scope == .titles {
            if field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !submittedQuery.isEmpty {
                browser.searchText = ""
                reloadTitlesFromBrowser()
            }
        } else {
            searchLookup(text: field.stringValue, debounce: true)
            if scope == .youtube, discoverState == nil,
               field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                loadDiscoverRows(refresh: false)
            }
        }
    }
}
