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

    override var subtitle: String { coordinator.dashboardChillSearchStatus }

    override var emptyState: EmptyState {
        if !coordinator.dashboardIsChillConnected {
            return EmptyState(
                symbol: "magnifyingglass",
                title: "Connect Chill to find releases",
                detail: "Add your Chill token in Settings → Sources."
            )
        }
        if coordinator.dashboardChillSearchQuery.isEmpty {
            return EmptyState(symbol: "magnifyingglass", title: "Search for a release", detail: "Enter a movie, show, or episode.")
        }
        return EmptyState(
            symbol: CargoEmptyState.make(.releases).symbol, title: CargoEmptyState.make(.releases).title,
            detail: coordinator.dashboardChillSearchStatus
        )
    }

    override func leadingAccessoryView() -> NSView? {
        let stack = NSStackView(views: [searchField, searchButton])
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }

    override func refreshAccessories() {
        if searchField.currentEditor() == nil {
            searchField.stringValue = coordinator.dashboardChillSearchQuery
        }
        searchButton.isEnabled = coordinator.dashboardIsChillConnected
            && !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        view.window?.subtitle = subtitle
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
        let rows = coordinator.dashboardChillSearchResults.map { result -> ListRow in
            let canSend = coordinator.dashboardIsChillConnected && coordinator.dashboardIsConnected && !result.link.isEmpty
            let send = RowAction(
                title: CargoTitleMenu.get.title,
                isEnabled: canSend,
                confirmation: .init(
                    message: "Send “\(result.releaseTitle)” to Put.io?",
                    detail: "Chill supplies the release link; Cargo will then use its normal Put.io → Inbox → Library pipeline.",
                    button: "Send"
                )
            ) { [weak self] in
                guard let self else { return }
                self.run { try await self.coordinator.sendChillResult(result) }
            }
            let open = RowAction(title: "Open Release Link", isEnabled: !result.link.isEmpty) {
                guard let url = URL(string: result.link) else { return }
                NSWorkspace.shared.open(url)
            }
            // "Uploaded 3d ago". Chill sends a date that indexers round, so the age is approximate.
            let age = CargoReleaseDisplay.ageText(result.uploadedAt).map { "Uploaded \($0) ago" }
            let details = [result.indexer, result.displayTraits, age].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: " · ")
            return ListRow(
                id: result.id,
                title: result.releaseTitle,
                details: [details, result.title == result.releaseTitle ? nil : result.title].compactMap { $0 }.filter { !$0.isEmpty },
                badge: .seeders(result.seeders),
                primaryAction: send,
                menuActions: [send, open, copyAction("Copy Link", result.link)]
            )
        }
        return [ListSection(rows: rows)]
    }

    @objc private func search() {
        Task { await coordinator.searchChill(query: searchField.stringValue) }
    }
}
