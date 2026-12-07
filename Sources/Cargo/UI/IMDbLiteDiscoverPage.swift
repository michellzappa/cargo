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
        guard browser.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return titleResults }
        return titleResults.filter { coordinator.isVisibleInDiscover($0, showWatched: browser.showWatched) }
    }
    private var nextTitlePage: Int?
    private var paginationCheckPending = false
    private var hasRequestedTitles = false
    private var cachedAt: Date?
    private var genreTask: Task<Void, Never>?

    private var submittedQuery: String { browser.searchText }
    private var menuSignature: [CargoDiscoverSourceGroup] = []
    private var chipSignature: [CargoDiscoverChip] = []
    private var streamerTasks: [CargoDiscoverKind: Task<Void, Never>] = [:]

    private var selectedPerson: CargoIMDbLitePerson?
    private var selectedPersonName: String?

    private var isLoading = false
    private var loadError: String?
    private var activeTask: Task<Void, Never>?

    private var posterGridController: PosterGridViewController?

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

    private lazy var viewModeSegment: NSSegmentedControl = viewModeToggle(selected: viewMode.rawValue, action: #selector(viewModeChanged(_:)))

    deinit {
        activeTask?.cancel()
        genreTask?.cancel()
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
            kindSegment, scopePicker, searchField, sourcePopup, filterButton, viewModeSegment, resetFilterButton,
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

        lookup.onChange = { [weak self] in self?.reload() }
        reload()
        loadInitialTitlesIfAvailable()
        loadGenres()
        loadStreamers(for: browser.kind)
    }

    override var subtitle: String {
        if let person = selectedPerson {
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
        return "\(browser.heading) · \(visibleTitleResults.count) titles"
    }

    override var emptyState: EmptyState {
        if showsDiscoverRows {
            if let discoverError {
                return EmptyState(symbol: "exclamationmark.triangle", title: "Couldn’t load Discover", detail: discoverError)
            }
            if discoverLoading {
                return EmptyState(symbol: scope.symbol, title: "Loading…", detail: "Building your YouTube mix.")
            }
            return EmptyState(symbol: scope.symbol, title: scope.emptyPrompt, detail: discoverState?.note)
        }
        if let loadError = loadError ?? lookup.error {
            return EmptyState(symbol: "exclamationmark.triangle", title: "Couldn’t load Discover", detail: loadError)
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
            return EmptyState(symbol: scope.symbol, title: "No credits found", detail: person.name)
        }
        if scope != .titles {
            return EmptyState(
                symbol: scope.symbol,
                title: lookup.query.isEmpty ? scope.emptyPrompt : "No results for “\(lookup.query)”"
            )
        }
        return EmptyState(
            symbol: "sparkles",
            title: "No titles found",
            detail: browser.emptyDetail
        )
    }

    override func listActions() -> [RowAction] {
        if scope == .youtube, !lookup.query.isEmpty, coordinator.dashboardYouTubeReady {
            let query = lookup.query
            return [
                RowAction(title: "Add This Search to Discover") { [weak self] in
                    self?.run {
                        _ = try await self?.coordinator.loadYouTubeSeeds(CargoYouTubeSeedRequest(action: .add, text: query))
                    }
                }
            ]
        }
        if showsDiscoverRows, coordinator.dashboardYouTubeReady {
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
        syncExtensionCatalogs()
        guard let posterGridController else {
            super.reload()
            return
        }
        let sections = self.sections()
        let showingGrid = shouldShowPosterGrid
        list.emptyState = emptyState
        posterGridController.emptyState = emptyState
        // The first load of a title list shows poster placeholders (#269). YouTube results are 16:9, not posters.
        let posterRows = sections.reduce(0) { $0 + $1.rows.count }
        let phase = CargoPosterPlaceholders.phase(
            itemCount: posterRows, isLoading: isLoading, hasLoaded: true, error: loadError
        )
        posterGridController.placeholderCount = scope == .titles && !showsDiscoverRows && selectedPerson == nil
            ? (phase.isPlaceholder ? CargoPosterPlaceholders.gridCount : 0) : 0
        if showingGrid, scope == .youtube {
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
        let pills = CargoDiscoverPill.available(youtubeReady: youtubeReady)
        if kindSegment.segmentCount != pills.count {
            kindSegment.segmentCount = pills.count
            for (index, pill) in pills.enumerated() { kindSegment.setLabel(pill.title, forSegment: index) }
            kindSegment.invalidateIntrinsicContentSize()
        }
        kindSegment.selectedSegment = pills.firstIndex(of: CargoDiscoverPill.selected(scope: scope, kind: browser.kind)) ?? 0
        if let index = CargoDiscoverScope.searchScopes.firstIndex(of: scope) {
            scopePicker.selectItem(at: index)
        } else if scope != .youtube || !youtubeReady {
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
        let inPersonDetail = selectedPerson != nil || selectedPersonName != nil
        kindSegment.isHidden = !isTitlesMode && scope != .youtube
        scopePicker.isHidden = scope == .youtube
        sourcePopup.isHidden = !isTitlesMode
        refreshSourceMenu()
        refreshChips()
        filterButton.isHidden = !isTitlesMode
        let activeFilters = browser.chips.filter { $0.kind != .source }.count
        filterButton.title = activeFilters == 0 ? "Filters" : "Filters (\(activeFilters))"
        browsePersonButton.isHidden = selectedPerson == nil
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
            let rows = person.credits.map { credit -> ListRow in
                titleRow(for: credit.title, extraDetail: roleSummary(for: credit))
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

    private var shouldShowPosterGrid: Bool {
        if scope != .titles && scope != .youtube && selectedPerson == nil { return false }
        return viewMode == .posters
    }

    override func titleCardVisibilityChanged() {
        super.titleCardVisibilityChanged()
        updatePresentation()
    }

    private func updatePresentation() {
        guard let posterGridController else { return }
        let showingGrid = !showsTitleCard && shouldShowPosterGrid
        list.view.isHidden = showsTitleCard || showingGrid
        posterGridController.view.isHidden = !showingGrid
        schedulePaginationCheck()
    }

    /// One YouTube result: thumbnail, channel, length and age, with Play now and Get.
    /// `CargoYouTubeResultRow` in CargoRemoteKit owns the text.
    private func youtubeRow(for row: CargoYouTubeResultRow, channelID: String? = nil) -> ListRow {
        let state = coordinator.youtubeGetState(videoID: row.videoID)
        let get = RowAction(title: CargoTitleMenu.get.title, isEnabled: state.canGet) { [weak self] in
            self?.run { try await self?.coordinator.getYouTube(videoID: row.videoID, title: row.title) }
        }
        let playNow = coordinator.playNowRowAction(row)
        let open = RowAction(title: "Open") { [weak self] in self?.openYouTubePage(.video(row.videoID)) }
        var details = [row.detailLine].filter { !$0.isEmpty }
        var badge: StatusBadge?
        var progress: Double?
        switch state {
        case .available:
            if row.isLive { badge = .highlight(CargoYouTubeResultRow.liveBadgeText) }
        case .inProgress(let job):
            details.append(job.statusLine)
            badge = .neutral(state.label)
            progress = job.state == .running ? job.progress : nil
        case .inLibrary:
            badge = .success(state.label)
        }
        return ListRow(
            id: "video-\(row.id)", title: row.title, details: details, badge: badge, progress: progress,
            thumbnail: row.thumbnailURL, isWideThumbnail: true, primaryAction: open,
            menuActions: (row.isLive ? [open, playNow] : [open, playNow, get]).compactMap { $0 }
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
        let videoID = row.videoID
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
        guard coordinator.dashboardYouTubeReady, !discoverLoading else { return }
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

    private func titleRow(for hit: CargoIMDbLiteSearchHit, extraDetail: String? = nil) -> ListRow {
        let chillQuery = CargoReleaseRanking.query(title: hit.title, year: hit.year, season: hit.returningSeason)
        let openDetails = RowAction(title: "Open") { [weak self] in
            self?.showDetail(for: hit)
        }
        let get = RowAction(title: "Get") { [weak self] in
            self?.coordinator.requestChillSearch(query: chillQuery)
        }
        let isSaved = coordinator.isIMDbLiteBookmarked(hit)
        let personal = hit.personalTitle

        let libraryItem = coordinator.dashboardState.libraryItems.first { $0.id == hit.libraryItemID }
        var menu = coordinator.titleMenu(
            for: personal, hit: hit, libraryItemID: libraryItem?.id,
            supplied: [.open: [openDetails], .get: [get], .play: coordinator.playRowActions(libraryItem)]
        )
        if let season = hit.returningSeason {
            // A series in the Library has no Get in its menu, so a Returning row names the season to get.
            menu.append(RowAction(title: "Get Season \(season)") { [weak self] in
                self?.coordinator.requestChillSearch(query: chillQuery)
            })
        }
        if let libraryID = hit.libraryItemID,
           let item = coordinator.dashboardState.libraryItems.first(where: { $0.id == libraryID }),
           let root = coordinator.libraryRootURL() {
            menu.append(RowAction(title: "Reveal in Library") {
                NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(item.relativePath)])
            })
        }

        let isListMode = !shouldShowPosterGrid
        let presentation: CargoDiscoverRowPresentation? = isListMode
            ? CargoDiscoverRowPresentation(hit: hit, isSaved: isSaved)
            : nil
        let state = coordinator.titleState(for: personal)
        let marks = CargoTitleMark.marks(for: state, inLibrary: hit.libraryItemID != nil)
        let watchedNote = state.flatMap { state in
            state.isWatched
                ? "Watched" + (state.watchedAt.map { " " + Formatters.date.string(from: $0) } ?? "") : nil
        }
        let posterMetadata = [
            hit.mediaType == .movie ? "Movie" : "TV",
            hit.year.map(String.init),
            hit.tmdbRating.map { String(format: "TMDB %.1f", $0) },
            hit.newSeasonLabel
        ].compactMap { $0 }.joined(separator: " · ")
        var details = [presentation?.metadata ?? posterMetadata]
        if let watchedNote { details[0] += " · " + watchedNote }
        if let extraDetail, !extraDetail.isEmpty {
            if isListMode {
                details.append(extraDetail)
            } else {
                details[0] += " · " + extraDetail
            }
        }

        return ListRow(
            id: "\(hit.id)-\(extraDetail ?? "")",
            title: isListMode ? hit.title : (hit.year.map { "\(hit.title) (\($0))" } ?? hit.title),
            details: details,
            summary: presentation?.synopsis,
            thumbnail: hit.posterURL.flatMap(URL.init(string:)),
            reservesPosterSlot: isListMode,
            marks: marks,
            primaryAction: openDetails,
            menuActions: menu
        )
    }

    private func roleSummary(for credit: CargoIMDbLitePersonCredit) -> String? {
        var values: [String] = []
        if credit.isActing {
            values.append(credit.actingRoles.isEmpty ? "Acting" : credit.actingRoles.joined(separator: ", "))
        }
        if credit.isCrew {
            values.append(credit.crewJobs.isEmpty ? "Crew" : credit.crewJobs.joined(separator: ", "))
        }
        return values.isEmpty ? nil : values.joined(separator: " / ")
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

    private func loadPerson(id: Int, name: String) {
        activeTask?.cancel()
        selectedPerson = nil
        selectedPersonName = name
        loadError = nil
        isLoading = true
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
        selectedPerson = nil
        selectedPersonName = nil
        lookup.clear()
    }

    private func reloadTitlesFromBrowser() {
        searchField.stringValue = browser.searchText
        loadTitles(page: 1, append: false)
    }

    private func refreshSourceMenu() {
        let groups = browser.sourceGroups
        guard groups != menuSignature else { return }
        menuSignature = groups
        let menu = NSMenu()
        for group in groups {
            menu.addItem(NSMenuItem.sectionHeader(title: group.title))
            for entry in group.items {
                let item = NSMenuItem(title: entry.title, action: #selector(chooseSource(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = entry.source
                item.state = entry.isSelected ? .on : .off
                menu.addItem(item)
            }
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

    /// Passes the extensions to the browser, so the source menu lists their catalogs. A catalog that left
    /// falls back to Trending and the list loads again.
    private func syncExtensionCatalogs() {
        let before = browser.source
        browser.setExtensions(coordinator.dashboardExtensions)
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
        let pills = CargoDiscoverPill.available(youtubeReady: coordinator.dashboardYouTubeReady)
        guard pills.indices.contains(sender.selectedSegment) else { return }
        guard case .kind(let kind) = pills[sender.selectedSegment] else {
            select(scope: .youtube)
            return
        }
        if scope == .youtube {
            let kindChanged = kind != browser.kind
            if kindChanged { browser.setKind(kind) }
            select(scope: .titles)
            if kindChanged {
                if browser.streamers[kind] == nil { loadStreamers(for: kind) }
                reloadTitlesFromBrowser()
            }
            return
        }
        guard kind != browser.kind else { return }
        browser.setKind(kind)
        if browser.streamers[kind] == nil { loadStreamers(for: kind) }
        reloadTitlesFromBrowser()
    }

    @objc private func chooseSource(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? CargoDiscoverQuerySource else { return }
        selectSource(source)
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

    private func select(scope choice: CargoDiscoverScope) {
        guard choice != scope else { return }
        if isLoading, scope == .titles, titleResults.isEmpty { hasRequestedTitles = false }
        activeTask?.cancel()
        isLoading = false
        closeTitleCard()
        selectedPerson = nil
        selectedPersonName = nil
        loadError = nil
        scope = choice
        searchField.stringValue = scope == .titles ? browser.searchText : ""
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
        let yearMenu = submenu("Year")
        for preset in CargoDiscoverYearPreset.allCases {
            add(preset.title, to: yearMenu, action: #selector(chooseYear(_:)), value: preset,
                selected: browser.yearPreset == preset)
        }
        let ratingMenu = submenu("Minimum rating")
        for rating in CargoDiscoverBrowser.ratingChoices {
            add(rating.map { "\(Int($0))+" } ?? "Any rating", to: ratingMenu, action: #selector(chooseRating(_:)),
                value: rating ?? 0, selected: browser.filters.minRating == rating)
        }
        menu.addItem(.separator())
        add("Hide titles in Library", to: menu, action: #selector(toggleHideLibrary), selected: browser.filters.hideInLibrary)
        add("Hide titles on Watchlist", to: menu, action: #selector(toggleHideWatchlist), selected: browser.filters.hideOnWatchlist)
        add("Show Watched", to: menu, action: #selector(toggleShowWatched), selected: browser.showWatched)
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

    @objc private func chooseRating(_ sender: NSMenuItem) {
        let value = sender.representedObject as? Double ?? 0
        browser.setMinRating(value > 0 ? value : nil)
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

    @objc private func toggleHideWatchlist() {
        browser.setHideOnWatchlist(!browser.filters.hideOnWatchlist)
        reloadTitlesFromBrowser()
    }

    @objc private func viewModeChanged(_ sender: NSSegmentedControl) {
        viewMode = ViewMode(rawValue: sender.selectedSegment) ?? .posters
        reload()
    }

    @objc private func backToPeople() {
        closeTitleCard()
        activeTask?.cancel()
        selectedPerson = nil
        selectedPersonName = nil
        isLoading = false
        loadError = nil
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
            activeTask?.cancel()
            selectedPerson = nil
            selectedPersonName = nil
            isLoading = false
            loadError = nil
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
