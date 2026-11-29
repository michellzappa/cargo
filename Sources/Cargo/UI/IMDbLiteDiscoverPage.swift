import AppKit
import struct CargoRemoteKit.CargoIMDbLiteCompany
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
    private enum BrowseMode: Int {
        case titles, people
    }

    private enum ViewMode: Int {
        case list, posters
    }

    private static let a24Company = CargoIMDbLiteCompany(id: 41077, name: "A24", logoURL: nil, originCountry: "US")

    private var browseMode: BrowseMode = .titles
    private var mediaType: CargoIMDbLiteMediaType = .all
    private var viewMode: ViewMode = .posters

    private var titleResults: [CargoIMDbLiteSearchHit] = []
    private var nextTitlePage: Int?
    private var submittedQuery = ""
    private var selectedCompany: CargoIMDbLiteCompany?
    private var hasLoadedTrending = false

    private var peopleResults: [CargoIMDbLitePersonSummary] = []
    private var nextPeoplePage: Int?
    private var submittedPeopleQuery = ""
    private var selectedPerson: CargoIMDbLitePerson?
    private var selectedPersonName: String?

    private var isLoading = false
    private var loadError: String?
    private var activeTask: Task<Void, Never>?

    private var posterGridController: PosterGridViewController?
    private var detailController: DiscoverDetailViewController?

    private lazy var modeSegment: NSSegmentedControl = {
        let control = modernFilterSegments(labels: ["Titles", "People"], action: #selector(modeChanged(_:)))
        control.selectedSegment = browseMode.rawValue
        return control
    }()

    private lazy var a24Button: NSButton = {
        let button = barButton("A24", action: #selector(browseA24))
        button.controlSize = .regular
        return button
    }()

    private lazy var companyButton: NSButton = {
        let button = barButton("Studio…", action: #selector(promptCompanySearch))
        button.controlSize = .regular
        return button
    }()

    private lazy var resetFilterButton: NSButton = {
        let button = barButton("Trending", action: #selector(resetToTrending))
        button.controlSize = .regular
        button.isHidden = true
        return button
    }()

    private lazy var mediaTypeSegment: NSSegmentedControl = {
        let control = modernFilterSegments(labels: ["All", "Movies", "TV"], action: #selector(mediaTypeChanged(_:)))
        control.selectedSegment = 0
        return control
    }()

    private lazy var searchField: NSSearchField = {
        let field = NSSearchField()
        field.placeholderString = "Search titles, IMDb ID, or URL"
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = true
        field.controlSize = .large
        field.font = .systemFont(ofSize: 13)
        field.delegate = self
        field.target = self
        field.action = #selector(submitSearch(_:))
        field.widthAnchor.constraint(equalToConstant: 240).isActive = true
        return field
    }()

    private lazy var viewModeSegment: NSSegmentedControl = {
        let control = NSSegmentedControl(
            images: [
                Theme.symbol("list.bullet", pointSize: 13, weight: .medium) ?? NSImage(),
                Theme.symbol("square.grid.2x2", pointSize: 13, weight: .medium) ?? NSImage()
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(viewModeChanged(_:))
        )
        control.selectedSegment = viewMode.rawValue
        control.segmentStyle = .texturedRounded
        control.controlSize = .large
        control.setToolTip("List view", forSegment: 0)
        control.setToolTip("Poster grid", forSegment: 1)
        return control
    }()

    deinit {
        activeTask?.cancel()
    }

    override func leadingAccessoryView() -> NSView? {
        let stack = NSStackView(views: [modeSegment, a24Button, companyButton, resetFilterButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    override func accessoryView() -> NSView? {
        let stack = NSStackView(views: [searchField, mediaTypeSegment, viewModeSegment])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let grid = PosterGridViewController()
        posterGridController = grid
        addChild(grid)
        grid.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(grid.view)
        NSLayoutConstraint.activate([
            grid.view.leadingAnchor.constraint(equalTo: list.view.leadingAnchor),
            grid.view.trailingAnchor.constraint(equalTo: list.view.trailingAnchor),
            grid.view.topAnchor.constraint(equalTo: list.view.topAnchor),
            grid.view.bottomAnchor.constraint(equalTo: list.view.bottomAnchor)
        ])

        reload()
        loadTrendingIfAvailable()
    }

    override var subtitle: String {
        if let person = selectedPerson {
            return "\(person.name) · \(person.credits.count) credits"
        }
        if let selectedPersonName, isLoading {
            return "Loading \(selectedPersonName)…"
        }
        if browseMode == .people {
            return submittedPeopleQuery.isEmpty ? "Search actors, directors, and creators" : "People matching \"\(submittedPeopleQuery)\""
        }
        if let company = selectedCompany {
            return "\(company.name) · \(titleResults.count) titles"
        }
        if !submittedQuery.isEmpty {
            return "Search \"\(submittedQuery)\" · \(titleResults.count) results"
        }
        if isLoading { return "Loading trending movies…" }
        return titleResults.isEmpty ? "Weekly trending movies and TMDB search" : "Trending movies · \(titleResults.count)"
    }

    override var emptyState: EmptyState {
        if let loadError {
            return EmptyState(symbol: "exclamationmark.triangle", title: "Couldn’t load Discover", detail: loadError)
        }
        if isLoading {
            return EmptyState(symbol: "sparkles", title: "Loading…", detail: "Fetching titles from TMDB.")
        }
        if !coordinator.hasTMDBKey && !coordinator.isRemoteClientMode {
            return EmptyState(
                symbol: "sparkles",
                title: "Add a TMDB API key",
                detail: "Configure your TMDB key in Settings → Library to browse trending movies, studios, and people."
            )
        }
        if browseMode == .people {
            if let person = selectedPerson {
                return EmptyState(symbol: "person.crop.circle", title: "No credits found", detail: person.name)
            }
            return EmptyState(
                symbol: "person.crop.circle",
                title: submittedPeopleQuery.isEmpty ? "Search for a person" : "No people found",
                detail: submittedPeopleQuery.isEmpty
                    ? "Enter an actor, director, or creator’s name above."
                    : "No TMDB matches for \"\(submittedPeopleQuery)\"."
            )
        }
        return EmptyState(
            symbol: "sparkles",
            title: "No titles found",
            detail: submittedQuery.isEmpty
                ? "Refresh to load weekly trending movies, or search by title, IMDb ID, or studio."
                : "No TMDB results for \"\(submittedQuery)\"."
        )
    }

    override func listActions() -> [RowAction] {
        [
            RowAction(title: "Refresh Trending") { [weak self] in
                self?.resetToTrending()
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
        let isTitlesMode = browseMode == .titles
        let inPersonDetail = selectedPerson != nil || selectedPersonName != nil
        a24Button.isHidden = !isTitlesMode
        companyButton.isHidden = !isTitlesMode
        mediaTypeSegment.isHidden = !isTitlesMode || (submittedQuery.isEmpty && selectedCompany == nil)
        viewModeSegment.isHidden = browseMode == .people && !inPersonDetail
        if inPersonDetail {
            resetFilterButton.title = "Back to People"
            resetFilterButton.isHidden = false
        } else if isTitlesMode && (selectedCompany != nil || !submittedQuery.isEmpty) {
            resetFilterButton.title = "Trending"
            resetFilterButton.isHidden = false
        } else {
            resetFilterButton.isHidden = true
        }
        searchField.placeholderString = isTitlesMode
            ? "Search titles, IMDb ID, or URL"
            : "Search actor, director, or creator"
    }

    override func sections() -> [ListSection] {
        if let person = selectedPerson {
            let rows = person.credits.map { credit -> ListRow in
                titleRow(for: credit.title, extraDetail: roleSummary(for: credit))
            }
            return [ListSection(title: "\(person.name) · Filmography", rows: rows)]
        }

        if browseMode == .people {
            var rows = peopleResults.map { person -> ListRow in
                let open = RowAction(title: "Open Filmography") { [weak self] in
                    self?.loadPerson(id: person.id, name: person.name)
                }
                return ListRow(
                    id: "person-\(person.id)",
                    title: person.name,
                    details: [person.knownForDepartment ?? "Person"],
                    thumbnail: person.profileURL.flatMap(URL.init(string:)),
                    primaryAction: open,
                    menuActions: [open]
                )
            }
            if let nextPage = nextPeoplePage, !submittedPeopleQuery.isEmpty {
                rows.append(ListRow(
                    id: "load-more-people-\(nextPage)",
                    title: "Load More People…",
                    details: ["Page \(nextPage)"],
                    primaryAction: RowAction(title: "Load More") { [weak self] in
                        self?.loadPeople(page: nextPage, append: true)
                    }
                ))
            }
            return [ListSection(rows: rows)]
        }

        var rows = titleResults.map { titleRow(for: $0) }
        if let nextPage = nextTitlePage {
            rows.append(ListRow(
                id: "load-more-titles-\(nextPage)",
                title: "Load More Titles…",
                details: ["Page \(nextPage)"],
                primaryAction: RowAction(title: "Load More") { [weak self] in
                    self?.loadTitles(page: nextPage, append: true)
                }
            ))
        }
        let heading: String?
        if let company = selectedCompany {
            heading = company.name
        } else if !submittedQuery.isEmpty {
            heading = "Results for \"\(submittedQuery)\""
        } else {
            heading = titleResults.isEmpty ? nil : "Trending Movies"
        }
        return [ListSection(title: heading, rows: rows)]
    }

    private var shouldShowPosterGrid: Bool {
        if browseMode == .people && selectedPerson == nil { return false }
        return viewMode == .posters
    }

    private func updatePresentation() {
        guard let posterGridController else { return }
        let showingDetail = detailController != nil
        let showingGrid = !showingDetail && shouldShowPosterGrid
        list.view.isHidden = showingDetail || showingGrid
        posterGridController.view.isHidden = !showingGrid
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

        var detailParts = [
            hit.mediaType == .movie ? "Movie" : "TV",
            hit.year.map(String.init),
            hit.tmdbRating.map { String(format: "TMDB %.1f", $0) }
        ].compactMap { $0 }
        if let extraDetail, !extraDetail.isEmpty {
            detailParts.append(extraDetail)
        }

        return ListRow(
            id: "\(hit.id)-\(extraDetail ?? "")",
            title: hit.year.map { "\(hit.title) (\($0))" } ?? hit.title,
            details: [detailParts.joined(separator: " · ")],
            badge: badge(for: hit),
            thumbnail: hit.posterURL.flatMap(URL.init(string:)),
            primaryAction: openDetails,
            menuActions: menu
        )
    }

    private func badge(for hit: CargoIMDbLiteSearchHit) -> StatusBadge? {
        if hit.libraryItemID != nil { return .success("In Library") }
        if coordinator.isIMDbLiteBookmarked(hit) { return .highlight("Saved in Cargo") }
        if hit.isWatchlisted { return .warning("IMDb Watchlist") }
        return nil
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
        let seed = DiscoverTitle(
            id: hit.id,
            title: hit.title,
            year: hit.year,
            kind: hit.mediaType == .tv ? .series : .movie,
            posterURL: hit.posterURL.flatMap(URL.init(string:)),
            overview: hit.overview,
            rating: hit.tmdbRating,
            genres: [],
            networks: [],
            imdbID: hit.imdbID,
            externalURL: hit.imdbID.flatMap { URL(string: "https://www.imdb.com/title/\($0)/") },
            searchQuery: hit.year.map { "\(hit.title) \($0)" } ?? hit.title,
            bookmarkHit: hit
        )
        let detail = DiscoverDetailViewController(
            seed: seed,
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

    private func loadTrendingIfAvailable() {
        guard !hasLoadedTrending, coordinator.hasTMDBKey || coordinator.isRemoteClientMode else { return }
        hasLoadedTrending = true
        loadTitles(page: 1, append: false)
    }

    private func loadTitles(page: Int, append: Bool) {
        activeTask?.cancel()
        if !append {
            titleResults = []
            nextTitlePage = nil
        }
        loadError = nil
        isLoading = true
        reload()

        let company = selectedCompany
        let query = company == nil ? submittedQuery : ""
        let type = mediaType

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let response: CargoIMDbLiteSearchPage
                if company == nil && query.isEmpty {
                    response = try await coordinator.imdbLiteTrending(page: page)
                } else {
                    response = try await coordinator.imdbLiteSearch(
                        CargoIMDbLiteSearchRequest(query: query, mediaType: type, companyID: company?.id, page: page)
                    )
                }
                guard !Task.isCancelled else { return }
                if append {
                    var seen = Set(titleResults.map(\.id))
                    titleResults.append(contentsOf: response.results.filter { seen.insert($0.id).inserted })
                } else {
                    titleResults = response.results
                }
                nextTitlePage = response.nextPage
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

    private func loadPeople(page: Int, append: Bool) {
        let query = submittedPeopleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        activeTask?.cancel()
        if !append {
            peopleResults = []
            nextPeoplePage = nil
        }
        selectedPerson = nil
        selectedPersonName = nil
        loadError = nil
        isLoading = true
        reload()

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let response = try await coordinator.imdbLitePeople(query: query, page: page)
                guard !Task.isCancelled else { return }
                if append {
                    var seen = Set(peopleResults.map(\.id))
                    peopleResults.append(contentsOf: response.results.filter { seen.insert($0.id).inserted })
                } else {
                    peopleResults = response.results
                }
                nextPeoplePage = response.nextPage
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
        browseMode = .people
        modeSegment.selectedSegment = BrowseMode.people.rawValue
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
        browseMode = .titles
        modeSegment.selectedSegment = BrowseMode.titles.rawValue
        selectedPerson = nil
        selectedPersonName = nil
        selectedCompany = company
        submittedQuery = ""
        searchField.stringValue = ""
        loadTitles(page: 1, append: false)
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        browseMode = BrowseMode(rawValue: sender.selectedSegment) ?? .titles
        dismissDetail()
        selectedPerson = nil
        selectedPersonName = nil
        loadError = nil
        searchField.stringValue = browseMode == .titles ? submittedQuery : submittedPeopleQuery
        if browseMode == .titles && titleResults.isEmpty {
            loadTrendingIfAvailable()
        }
        reload()
    }

    @objc private func mediaTypeChanged(_ sender: NSSegmentedControl) {
        let types: [CargoIMDbLiteMediaType] = [.all, .movie, .tv]
        mediaType = types.indices.contains(sender.selectedSegment) ? types[sender.selectedSegment] : .all
        if !submittedQuery.isEmpty || selectedCompany != nil {
            loadTitles(page: 1, append: false)
        }
    }

    @objc private func viewModeChanged(_ sender: NSSegmentedControl) {
        viewMode = ViewMode(rawValue: sender.selectedSegment) ?? .posters
        reload()
    }

    @objc private func browseA24() {
        browse(company: Self.a24Company)
    }

    @objc private func promptCompanySearch() {
        let alert = NSAlert()
        alert.messageText = "Browse Production Company"
        alert.informativeText = "Enter a studio or production company name (for example A24, Neon, or Pixar)."
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.placeholderString = "Studio name"
        alert.accessoryView = input
        alert.addButton(withTitle: "Search")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let query = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let companies = try await coordinator.imdbLiteCompanies(query: query)
                guard let first = companies.first else {
                    let missing = NSAlert()
                    missing.messageText = "No matching studio"
                    missing.informativeText = "TMDB did not return a production company for \"\(query)\"."
                    missing.runModal()
                    return
                }
                if companies.count == 1 {
                    browse(company: first)
                } else {
                    let picker = NSAlert()
                    picker.messageText = "Choose Production Company"
                    let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
                    for company in companies.prefix(15) {
                        popup.addItem(withTitle: company.name)
                    }
                    picker.accessoryView = popup
                    picker.addButton(withTitle: "Browse")
                    picker.addButton(withTitle: "Cancel")
                    guard picker.runModal() == .alertFirstButtonReturn else { return }
                    let chosen = companies[max(0, popup.indexOfSelectedItem)]
                    browse(company: chosen)
                }
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func resetToTrending() {
        dismissDetail()
        if browseMode == .people && (selectedPerson != nil || selectedPersonName != nil) {
            selectedPerson = nil
            selectedPersonName = nil
            loadError = nil
            reload()
            return
        }
        browseMode = .titles
        modeSegment.selectedSegment = BrowseMode.titles.rawValue
        selectedCompany = nil
        submittedQuery = ""
        searchField.stringValue = ""
        hasLoadedTrending = true
        loadTitles(page: 1, append: false)
    }

    @objc private func submitSearch(_ sender: NSSearchField) {
        let query = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        dismissDetail()
        if browseMode == .people {
            submittedPeopleQuery = query
            if query.isEmpty {
                peopleResults = []
                nextPeoplePage = nil
                selectedPerson = nil
                selectedPersonName = nil
                reload()
            } else {
                loadPeople(page: 1, append: false)
            }
            return
        }

        selectedCompany = nil
        submittedQuery = query
        loadTitles(page: 1, append: false)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchField else { return }
        if field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if browseMode == .titles && (!submittedQuery.isEmpty || selectedCompany != nil) {
                resetToTrending()
            } else if browseMode == .people && !submittedPeopleQuery.isEmpty {
                submittedPeopleQuery = ""
                peopleResults = []
                nextPeoplePage = nil
                reload()
            }
        }
    }
}
