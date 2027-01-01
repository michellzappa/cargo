import AppKit
import CargoRemoteKit

/// "Find releases": searches Chill for a title and sends a release to Put.io.
/// It replaces the old Chill sidebar page. Discover rows, title details, the library and the
/// watchlist open it through `CargoCoordinator.requestChillSearch(query:)`.
@MainActor
final class ReleaseSearchWindowController: NSWindowController {
    private let coordinator: CargoCoordinator

    init(coordinator: CargoCoordinator) {
        self.coordinator = coordinator
        let controller = ReleaseSearchViewController(page: .discover, coordinator: coordinator)
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = CargoTitleMenu.findReleases.title
        window.setContentSize(NSSize(width: 760, height: 560))
        window.minSize = NSSize(width: 520, height: 360)
        window.setFrameAutosaveName("CargoReleaseSearchWindow")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        NotificationCenter.default.addObserver(
            self, selector: #selector(openForRequest), name: CargoCoordinator.didRequestChillSearch, object: coordinator
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func openForRequest() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        let query = coordinator.chillSearchQuery
        Task { await coordinator.searchChill(query: query) }
    }
}

@MainActor
final class ReleaseSearchViewController: PageViewController, NSSearchFieldDelegate {
    private lazy var searchField: NSSearchField = {
        let field = NSSearchField()
        field.placeholderString = "Search releases"
        field.controlSize = .large
        field.font = .systemFont(ofSize: 13)
        field.widthAnchor.constraint(equalToConstant: 360).isActive = true
        field.target = self
        field.action = #selector(search)
        field.delegate = self
        return field
    }()
    private lazy var searchButton = barButton("Search", action: #selector(search))

    /// The filter and the sort last for the life of the window. Both come from the shared release types.
    private var releaseFilter = CargoReleaseFilter.all
    private var releaseSort = CargoReleaseSort.best
    private var availableFilters: [CargoReleaseFilter] = [.all]

    /// Get sends at once, with no dialog, one release at a time. The row button shows the shared
    /// send state (`CargoReleaseSendState`): Getting… while it sends, then Sent. A failure shows as
    /// an error toast in this window (`CargoReleaseSendState.failureToast`), and the button goes back to Get.
    private var sendingID: String?
    private var sentIDs: Set<String> = []
    private var sendFailure: CargoToast?
    private var sendFailureTask: Task<Void, Never>?
    private let toastStack = CargoToastStackView()
    private lazy var filterPopup: NSPopUpButton = {
        let popup = modernFilterPopup(width: 110)
        popup.target = self
        popup.action = #selector(filterChanged(_:))
        popup.toolTip = "Resolution"
        popup.setAccessibilityLabel("Resolution")
        return popup
    }()

    override var subtitle: String {
        [coordinator.chillSearchBetter?.headline, coordinator.dashboardChillSearchStatus]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: CargoTitleLine.separator)
    }

    override var emptyState: EmptyState {
        if !coordinator.dashboardIsChillConnected {
            return EmptyState(
                symbol: "magnifyingglass",
                title: "Connect Chill to find releases",
                detail: "Add your Chill token in Settings → Accounts and sources."
            )
        }
        if coordinator.dashboardChillSearchQuery.isEmpty {
            return EmptyState(symbol: "magnifyingglass", title: "Search for a release", detail: "Enter a movie, show, or episode.")
        }
        let found = coordinator.dashboardChillSearchResults.count
        let empty = CargoEmptyState.releases(
            query: coordinator.dashboardChillSearchQuery, found: found, better: coordinator.chillSearchBetter
        )
        // With no results the status line carries the reason: still searching, an error, or none found.
        return EmptyState(
            symbol: empty.symbol, title: empty.title,
            detail: found == 0 ? coordinator.dashboardChillSearchStatus : empty.detail ?? ""
        )
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(toastStack)
        NSLayoutConstraint.activate([
            toastStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            toastStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            toastStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        ])
    }

    override func leadingAccessoryView() -> NSView? {
        let stack = NSStackView(views: [searchField, searchButton, filterPopup])
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }

    override func accessoryView() -> NSView? {
        sortPullDown(
            options: CargoReleaseSort.allCases.map { ($0.rawValue, $0.title) },
            current: { [weak self] in self?.releaseSort.rawValue ?? "" },
            onPick: { [weak self] raw in
                guard let self, let next = CargoReleaseSort(rawValue: raw) else { return }
                self.releaseSort = next
                self.reload()
            }
        )
    }

    override func refreshAccessories() {
        if searchField.currentEditor() == nil {
            searchField.stringValue = coordinator.dashboardChillSearchQuery
        }
        searchButton.isEnabled = coordinator.dashboardIsChillConnected
            && !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        view.window?.subtitle = subtitle
        filterPopup.removeAllItems()
        for option in availableFilters {
            filterPopup.addItem(withTitle: option.title)
            filterPopup.lastItem?.representedObject = option.id
        }
        if let index = availableFilters.firstIndex(of: releaseFilter) { filterPopup.selectItem(at: index) }
        filterPopup.isHidden = availableFilters.count < 2
    }

    @objc private func filterChanged(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String, let next = CargoReleaseFilter(id: id) else { return }
        releaseFilter = next
        reload()
    }

    override func listActions() -> [RowAction] {
        [
            RowAction(title: "Open Chill in Browser") {
                NSWorkspace.shared.open(URL(string: "https://chill.institute/search")!)
            },
            RowAction(title: "Refresh Results", isEnabled: !coordinator.dashboardChillSearchQuery.isEmpty) { [weak self] in
                guard let self else { return }
                Task { await self.coordinator.searchChill(query: self.coordinator.dashboardChillSearchQuery) }
            }
        ]
    }

    override func sections() -> [ListSection] {
        var results = coordinator.dashboardChillSearchResults
        if let better = coordinator.chillSearchBetter {
            let profile = coordinator.state.settings.hardwareQualityProfile
            results = results.filter { better.accepts(title: $0.title, size: $0.size, profile: profile) }
        }
        availableFilters = CargoReleaseFilter.available(in: results, resolution: { $0.releaseInfo?.resolution ?? "" })
        // A new search can drop the chosen resolution. Fall back to All.
        if !availableFilters.contains(releaseFilter) { releaseFilter = .all }
        let shown = releaseSort.ordered(
            releaseFilter.filtered(results, resolution: { $0.releaseInfo?.resolution ?? "" }),
            seeders: { $0.seeders }, size: { $0.size }, uploadedAt: { $0.uploadedAt }
        )
        let canSend = coordinator.dashboardIsChillConnected && coordinator.dashboardIsConnected
        let rows = shown.map { result -> ListRow in
            let state = CargoReleaseSendState.state(
                releaseID: result.id, link: result.link, sendingID: sendingID,
                sentID: sentIDs.contains(result.id) ? result.id : nil, canSend: canSend
            )
            let send = RowAction(title: state.title, isEnabled: state.canSend) { [weak self] in
                self?.send(result)
            }
            let open = RowAction(title: "Open Release Link", isEnabled: !result.link.isEmpty) {
                guard let url = URL(string: result.link) else { return }
                NSWorkspace.shared.open(url)
            }
            // The chips, the source and the numbers are the shared release row (`CargoReleaseDisplay`),
            // as on the iPhone and Apple TV.
            let wire = CargoRemoteSearchResult(result)
            let source = CargoReleaseDisplay.sourceLine(wire)
            let lines = [
                [source, CargoReleaseDisplay.numbersLine(wire, includesSeeds: false)].filter { !$0.isEmpty }.joined(separator: CargoTitleLine.separator),
                result.title == result.releaseTitle ? "" : result.title
            ].filter { !$0.isEmpty }
            return ListRow(
                id: result.id,
                title: result.releaseTitle,
                details: lines,
                badge: .seeders(result.seeders),
                chips: CargoReleaseDisplay.chips(wire),
                primaryAction: send,
                menuActions: [send, open, copyAction("Copy Link", result.link)]
            )
        }
        return [ListSection(rows: rows)]
    }

    private func send(_ result: ChillSearchResult) {
        guard sendingID == nil else { return }
        sendingID = result.id
        showSendFailure(nil)
        reload()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await coordinator.sendChillResult(result)
                sentIDs.insert(result.id)
            } catch {
                showSendFailure(error)
            }
            sendingID = nil
            reload()
        }
    }

    private func showSendFailure(_ error: Error?) {
        sendFailureTask?.cancel()
        sendFailure = error.map { CargoReleaseSendState.failureToast($0.localizedDescription) }
        toastStack.show([sendFailure])
        guard let toast = sendFailure, case .after(let seconds) = toast.dismissal else { return }
        sendFailureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            sendFailure = nil
            toastStack.show([])
        }
    }

    @objc private func search() {
        // A typed search is a new question: it leaves Find Better Release.
        coordinator.chillSearchBetter = nil
        Task { await coordinator.searchChill(query: searchField.stringValue) }
    }
}
