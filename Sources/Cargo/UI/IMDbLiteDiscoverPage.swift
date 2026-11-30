import AppKit
import struct CargoRemoteKit.CargoIMDbLiteCompany
import struct CargoRemoteKit.CargoIMDbLiteGenre
import enum CargoRemoteKit.CargoIMDbLiteMediaType
import struct CargoRemoteKit.CargoIMDbLitePerson
import struct CargoRemoteKit.CargoIMDbLitePersonCredit
import struct CargoRemoteKit.CargoIMDbLitePersonSummary
import struct CargoRemoteKit.CargoIMDbLiteSearchHit
import struct CargoRemoteKit.CargoIMDbLiteSearchPage
import struct CargoRemoteKit.CargoIMDbLiteSearchRequest

/// Native macOS Discover page backed by the same IMDb Lite TMDB endpoints as iPhone.
@MainActor
final class IMDbLiteDiscoverPageViewController: PageViewController, NSSearchFieldDelegate {
    private enum ViewMode: Int {
        case list, posters
    }

    private var scope = CargoDiscoverScope.titles
    private let lookup = CargoDiscoverLookup()
    private var mediaType: CargoIMDbLiteMediaType = .all
    private var viewMode: ViewMode = .posters

    private var titleResults: [CargoIMDbLiteSearchHit] = []
    private var nextTitlePage: Int?
    private var paginationCheckPending = false
    private var source: CargoDiscoverSource = .trending
    private var hasRequestedTitles = false
    private var cachedAt: Date?
    private var genreTask: Task<Void, Never>?

    private var submittedQuery: String {
        if case .search(let query) = source { return query }
        return ""
    }

    private var selectedPerson: CargoIMDbLitePerson?
    private var selectedPersonName: String?

    private var isLoading = false
    private var loadError: String?
    private var activeTask: Task<Void, Never>?

    private var posterGridController: PosterGridViewController?
    private var detailController: DiscoverDetailViewController?

    private lazy var scopePicker: NSPopUpButton = {
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        picker.addItems(withTitles: CargoDiscoverScope.allCases.map(\.label))
        picker.target = self
        picker.action = #selector(changeScope(_:))
        picker.setAccessibilityLabel("Search scope")
        return picker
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

    private lazy var viewModeSegment: NSSegmentedControl = {
        let control = modernFilterSegments(labels: ["List", "Posters"], action: #selector(viewModeChanged(_:)))
        control.setImage(Theme.symbol("list.bullet", pointSize: 13, weight: .medium), forSegment: 0)
        control.setImage(Theme.symbol("square.grid.2x2", pointSize: 13, weight: .medium), forSegment: 1)
        control.selectedSegment = viewMode.rawValue
        control.setToolTip("List view", forSegment: 0)
        control.setToolTip("Poster grid", forSegment: 1)
        return control
    }()

    deinit {
        activeTask?.cancel()
        genreTask?.cancel()
    }

    override func headerAccessories() -> [NSView]? {
        [
            scopePicker, searchField, filterButton, viewModeSegment, resetFilterButton,
            freshnessLabel, paginationLabel, retryTitlesButton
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
    }

    override var subtitle: String {
        if let person = selectedPerson {
            return "\(person.name) · \(person.credits.count) credits"
        }
        if let selectedPersonName, isLoading {
            return "Loading \(selectedPersonName)…"
        }
        if scope != .titles {
            return lookup.query.isEmpty ? scope.emptyPrompt : "\(scope.label) matching “\(lookup.query)”"
        }
        if isLoading { return "Loading titles…" }
        let heading = submittedQuery.isEmpty ? source.heading : "Search \"\(submittedQuery)\""
        return "\(heading) · \(titleResults.count) titles"
    }

    override var emptyState: EmptyState {
        if let loadError = loadError ?? lookup.error {
            return EmptyState(symbol: "exclamationmark.triangle", title: "Couldn’t load Discover", detail: loadError)
        }
        if isLoading || lookup.isLoading {
            return EmptyState(symbol: "sparkles", title: "Loading…", detail: "Fetching results from TMDB.")
        }
        if !coordinator.hasTMDBKey && !coordinator.isRemoteClientMode {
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
            detail: submittedQuery.isEmpty
                ? source.heading
                : "No TMDB results for \"\(submittedQuery)\"."
        )
    }

    override func listActions() -> [RowAction] {
        guard scope == .titles else { return [] }
        return [
            RowAction(title: "Refresh Titles") { [weak self] in
                self?.loadTitles(page: 1, append: false)
            }
        ]
    }

    override func reload() {
        guard let posterGridController else {
            super.reload()
            return
        }
        let sections = self.sections()
        let showingGrid = shouldShowPosterGrid
        list.emptyState = emptyState
        posterGridController.emptyState = emptyState
        if showingGrid {
            posterGridController.apply(sections.flatMap(\.rows))
        } else {
            list.apply(sections)
        }
        refreshAccessories()
        updatePresentation()
    }

    override func refreshAccessories() {
        let isTitlesMode = scope == .titles
        let inPersonDetail = selectedPerson != nil || selectedPersonName != nil
        filterButton.isHidden = !isTitlesMode
        filterButton.isEnabled = genreTask == nil
        let filter = [source.filterName, mediaType == .all || source.mediaTypes.isEmpty ? nil : mediaType.title]
            .compactMap { $0 }.joined(separator: " · ")
        filterButton.title = filter.isEmpty ? "Filters" : filter + " ▾"
        filterButton.setAccessibilityLabel(filter.isEmpty ? "Filters" : "Filters, " + filter)
        freshnessLabel.stringValue = cachedAt.map(CargoDiscoverSource.cacheLabel(fetchedAt:)) ?? ""
        freshnessLabel.isHidden = !isTitlesMode || cachedAt == nil
        viewModeSegment.isHidden = !isTitlesMode && !inPersonDetail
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
                }
            })]
        }

        let rows = titleResults.map { titleRow(for: $0) }
        let heading = submittedQuery.isEmpty ? source.heading : "Results for \"\(submittedQuery)\""
        return [ListSection(title: heading, rows: rows)]
    }

    private var shouldShowPosterGrid: Bool {
        if scope != .titles && selectedPerson == nil { return false }
        return viewMode == .posters
    }

    private func updatePresentation() {
        guard let posterGridController else { return }
        let showingDetail = detailController != nil
        let showingGrid = !showingDetail && shouldShowPosterGrid
        list.view.isHidden = showingDetail || showingGrid
        posterGridController.view.isHidden = !showingGrid
        schedulePaginationCheck()
    }

    private func titleRow(for hit: CargoIMDbLiteSearchHit, extraDetail: String? = nil) -> ListRow {
        let chillQuery = hit.year.map { "\(hit.title) \($0)" } ?? hit.title
        let openDetails = RowAction(title: "View Details") { [weak self] in
            self?.showDetail(for: hit)
        }
        let searchReleases = RowAction(title: "Search Releases") { [weak self] in
            self?.coordinator.requestChillSearch(query: chillQuery)
        }
        let isSaved = coordinator.isIMDbLiteBookmarked(hit)
        let toggleSave = RowAction(title: isSaved ? "Remove from Watchlist" : "Save to Watchlist") { [weak self] in
            self?.toggleBookmark(hit, isSaved: !isSaved)
        }

        var menu = [openDetails, searchReleases, toggleSave]
        if let tmdbURL = URL(string: "https://www.themoviedb.org/\(hit.mediaType.rawValue)/\(hit.tmdbID)") {
            menu.append(RowAction(title: "Open on TMDB") { NSWorkspace.shared.open(tmdbURL) })
        }
        if let imdbID = hit.imdbID, imdbID.hasPrefix("tt"),
           let imdbURL = URL(string: "https://www.imdb.com/title/\(imdbID)/") {
            menu.append(RowAction(title: "Open on IMDb") { NSWorkspace.shared.open(imdbURL) })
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
        let status = CargoDiscoverRowPresentation.status(for: hit, isSaved: isSaved)
        let posterMetadata = [
            hit.mediaType == .movie ? "Movie" : "TV",
            hit.year.map(String.init),
            hit.tmdbRating.map { String(format: "TMDB %.1f", $0) }
        ].compactMap { $0 }.joined(separator: " · ")
        var details = [presentation?.metadata ?? posterMetadata]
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
            badge: badge(for: status),
            thumbnail: hit.posterURL.flatMap(URL.init(string:)),
            reservesPosterSlot: isListMode,
            primaryAction: openDetails,
            menuActions: menu
        )
    }

    private func badge(for status: CargoDiscoverRowStatus?) -> StatusBadge? {
        guard let status else { return nil }
        return switch status {
        case .inLibrary: .success(status.label)
        case .savedInCargo: .highlight(status.label)
        case .imdbWatchlist: .warning(status.label)
        }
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

    private func toggleBookmark(_ hit: CargoIMDbLiteSearchHit, isSaved: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await coordinator.setIMDbLiteBookmark(hit, isSaved: isSaved)
                reload()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func showDetail(for hit: CargoIMDbLiteSearchHit) {
        dismissDetail()
        let detail = DiscoverDetailViewController(
            seed: DiscoverTitle(hit: hit),
            coordinator: coordinator,
            onBack: { [weak self] in self?.dismissDetail() },
            onPersonSelected: { [weak self] id, name in
                self?.dismissDetail()
                self?.openPerson(id: id, name: name)
            },
            onCompanySelected: { [weak self] company in
                self?.dismissDetail()
                self?.browse(company: company)
            },
            onTitleSelected: { [weak self] nextHit in self?.showDetail(for: nextHit) },
            backButtonTitle: "Back to Discover"
        )
        detailController = detail
        addChild(detail)
        detail.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detail.view)
        NSLayoutConstraint.activate([
            detail.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            detail.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            detail.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            detail.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        updatePresentation()
    }

    private func dismissDetail() {
        guard let detail = detailController else { return }
        detail.view.removeFromSuperview()
        detail.removeFromParent()
        detailController = nil
        updatePresentation()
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
            guard detailController == nil, selectedPersonName == nil, view.window?.isVisible == true,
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

        let request = source.request(mediaType: mediaType, page: page)
        activeTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let response: CargoIMDbLiteSearchPage
                switch request {
                case .trending(let page):
                    response = try await coordinator.imdbLiteTrending(page: page)
                case .recent(let recent):
                    response = try await coordinator.imdbLiteRecent(recent)
                case .search(let search):
                    response = try await coordinator.imdbLiteSearch(search)
                }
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
        selectSource(.genre(genre))
    }

    private func selectSource(_ newSource: CargoDiscoverSource) {
        dismissDetail()
        scope = .titles
        scopePicker.selectItem(at: CargoDiscoverScope.titles.rawValue)
        selectedPerson = nil
        selectedPersonName = nil
        source = newSource
        lookup.clear()
        if newSource != .trending {
            mediaType = newSource.defaultMediaType(keeping: mediaType)
        }
        searchField.stringValue = submittedQuery
        loadTitles(page: 1, append: false)
    }

    @objc private func changeScope(_ sender: NSPopUpButton) {
        guard let choice = CargoDiscoverScope(rawValue: sender.indexOfSelectedItem), choice != scope else { return }
        if isLoading, scope == .titles, titleResults.isEmpty { hasRequestedTitles = false }
        activeTask?.cancel()
        isLoading = false
        dismissDetail()
        selectedPerson = nil
        selectedPersonName = nil
        loadError = nil
        scope = choice
        searchField.stringValue = scope == .titles ? submittedQuery : ""
        lookup.clear()
        if scope == .titles { loadInitialTitlesIfAvailable() }
        view.window?.makeFirstResponder(searchField)
        reload()
    }

    @objc private func showFilters(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, action: Selector, value: Any? = nil, selected: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = selected ? .on : .off
            menu.addItem(item)
        }

        add("Trending Movies", action: #selector(selectFeed(_:)), value: false, selected: source == .trending)
        add("Recent", action: #selector(selectFeed(_:)), value: true, selected: source == .recent)
        add("Choose Genre…", action: #selector(promptGenres))
        if source.mediaTypes.count > 1 {
            menu.addItem(.separator())
            for type in source.mediaTypes {
                add(type.title, action: #selector(selectMediaType(_:)), value: type, selected: mediaType == type)
            }
        }
        if source.filterName != nil {
            menu.addItem(.separator())
            add("Clear Filter", action: #selector(clearFilter))
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    @objc private func clearFilter() { selectSource(.trending) }

    @objc private func selectFeed(_ sender: NSMenuItem) {
        selectSource(sender.representedObject as? Bool == true ? .recent : .trending)
    }

    @objc private func selectMediaType(_ sender: NSMenuItem) {
        guard let type = sender.representedObject as? CargoIMDbLiteMediaType, mediaType != type else { return }
        mediaType = type
        loadTitles(page: 1, append: false)
    }

    @objc private func promptGenres() {
        guard genreTask == nil else { return }
        genreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                genreTask = nil
                refreshAccessories()
            }
            do {
                let genres = try await coordinator.imdbLiteGenres()
                guard !Task.isCancelled, scope == .titles, view.window != nil else { return }
                let menu = NSMenu()
                if genres.isEmpty {
                    menu.addItem(withTitle: "No genres found", action: nil, keyEquivalent: "")
                }
                for genre in genres {
                    let suffix = genre.mediaTypes.count == 1 ? " (\(genre.mediaTypes[0].title))" : ""
                    let item = NSMenuItem(title: genre.name + suffix, action: #selector(chooseGenre(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = genre
                    if case .genre(let selected) = source, selected.id == genre.id { item.state = .on }
                    menu.addItem(item)
                }
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: filterButton.bounds.maxY), in: filterButton)
            } catch {
                guard !Task.isCancelled, scope == .titles, view.window != nil else { return }
                NSAlert(error: error).runModal()
            }
        }
        refreshAccessories()
    }

    @objc private func viewModeChanged(_ sender: NSSegmentedControl) {
        viewMode = ViewMode(rawValue: sender.selectedSegment) ?? .posters
        reload()
    }

    @objc private func chooseGenre(_ sender: NSMenuItem) {
        if let genre = sender.representedObject as? CargoIMDbLiteGenre { browse(genre: genre) }
    }

    @objc private func backToPeople() {
        dismissDetail()
        activeTask?.cancel()
        selectedPerson = nil
        selectedPersonName = nil
        isLoading = false
        loadError = nil
        reload()
    }

    @objc private func submitSearch(_ sender: NSSearchField) {
        let query = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        dismissDetail()
        if scope == .titles {
            selectSource(query.isEmpty ? .trending : .search(query))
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
            return .init(companies: try await coordinator.imdbLiteCompanies(query: query), query: query)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchField else { return }
        if scope == .titles {
            if field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !submittedQuery.isEmpty {
                selectSource(.trending)
            }
        } else {
            searchLookup(text: field.stringValue, debounce: true)
        }
    }
}
