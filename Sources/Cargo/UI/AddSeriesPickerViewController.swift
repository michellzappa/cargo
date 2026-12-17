import AppKit
import CargoRemoteKit
import Observation

/// Add Series (#27): a poster grid of TV series to browse and search before you follow one. It opens as the
/// title card of the Subscriptions page. `CargoAddSeriesPicker` (CargoShared) owns the query, the debounce and
/// the paging, and reads the Discover TV sources. The grid is the one Discover uses.
@MainActor
final class AddSeriesPickerViewController: NSViewController, NSSearchFieldDelegate {
    private let coordinator: CargoCoordinator
    private let picker: CargoAddSeriesPicker
    private let onBack: () -> Void

    private let grid = PosterGridViewController()
    private var detail: DiscoverDetailViewController?
    private let detailHost = AddSeriesPickerDetailHost()
    private var paginationCheckPending = false

    private lazy var backButton: NSButton = {
        let button = NSButton(title: "Back to Following", target: self, action: #selector(backToSubscriptions))
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = .systemFont(ofSize: 13, weight: .medium)
        return button
    }()

    private let titleLabel = Theme.label("Add Series", style: .pageTitle)
    private let headingLabel = Theme.label(style: .sectionHeader)
    private let statusLabel = Theme.label(style: .caption, color: .secondaryLabelColor)

    private lazy var retryButton: NSButton = {
        let button = NSButton(title: CargoErrorCopy.retry, target: self, action: #selector(retry))
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.isHidden = true
        return button
    }()

    private lazy var sourcePopup: NSPopUpButton = {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: CargoAddSeriesPicker.sources.map { CargoDiscoverBrowser.sourceTitle($0) })
        popup.target = self
        popup.action = #selector(sourceChanged(_:))
        popup.setAccessibilityLabel("Source")
        return popup
    }()

    private lazy var searchField: NSSearchField = {
        let field = NSSearchField()
        field.placeholderString = "Series name or IMDb ID"
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = true
        field.controlSize = .large
        field.delegate = self
        field.target = self
        field.action = #selector(submitSearch(_:))
        field.widthAnchor.constraint(equalToConstant: 240).isActive = true
        return field
    }()

    init(coordinator: CargoCoordinator, onBack: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onBack = onBack
        self.picker = CargoAddSeriesPicker { [weak coordinator] query in
            guard let coordinator else { throw CancellationError() }
            return try await coordinator.discover(query)
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let topBar = NSStackView(views: [backButton, titleLabel, spacer, sourcePopup, searchField])
        topBar.orientation = .horizontal
        topBar.spacing = 12
        topBar.alignment = .centerY

        let statusRow = NSStackView(views: [headingLabel, statusLabel, retryButton])
        statusRow.orientation = .horizontal
        statusRow.spacing = 10
        statusRow.alignment = .firstBaseline

        grid.onScroll = { [weak self] in self?.schedulePaginationCheck() }
        addChild(grid)

        for subview in [topBar, statusRow, grid.view, detailHost] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        detailHost.isHidden = true
        detailHost.clipsToBounds = true
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            statusRow.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),
            statusRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            statusRow.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
            grid.view.topAnchor.constraint(equalTo: statusRow.bottomAnchor, constant: 8),
            grid.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            grid.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            grid.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            detailHost.topAnchor.constraint(equalTo: view.topAnchor),
            detailHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            detailHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            detailHost.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(coordinatorChanged), name: CargoCoordinator.didChange, object: coordinator
        )
        track()
        picker.start()
    }

    // MARK: Drawing

    /// Draws the picker, and again each time something it read changes.
    private func track() {
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }

    @objc private func coordinatorChanged() {
        render()
    }

    private func render() {
        let selected = CargoAddSeriesPicker.sources.firstIndex(of: picker.source) ?? 0
        if sourcePopup.indexOfSelectedItem != selected { sourcePopup.selectItem(at: selected) }
        sourcePopup.isEnabled = !picker.isSearching
        headingLabel.stringValue = picker.heading

        if let error = picker.error {
            statusLabel.stringValue = picker.hits.isEmpty ? "\(CargoErrorCopy.couldntLoad("series")). \(error)" : error
            statusLabel.textColor = .systemRed
        } else {
            statusLabel.stringValue = picker.isLoading ? "Loading…" : (picker.cacheLabel ?? "")
            statusLabel.textColor = .secondaryLabelColor
        }
        retryButton.isHidden = picker.error == nil

        grid.placeholderCount = picker.isLoading && picker.hits.isEmpty ? CargoPosterPlaceholders.gridCount : 0
        grid.emptyState = EmptyState(
            symbol: "tv", title: picker.isSearching ? "No series found" : "No series to show", detail: picker.emptyDetail
        )
        grid.apply(picker.hits.map(row(for:)))
        schedulePaginationCheck()
    }

    private func row(for hit: CargoIMDbLiteSearchHit) -> ListRow {
        let personal = hit.personalTitle
        let subscription = followedSubscription(for: hit)
        let marks = CargoTitleMark.marks(
            for: coordinator.titleState(for: personal), inLibrary: hit.libraryItemID != nil, following: subscription != nil
        )
        let open = RowAction(title: CargoTitleMenu.open.title) { [weak self] in self?.showDetail(for: hit) }
        let follow: RowAction
        if let subscription {
            follow = RowAction(title: "Unfollow") { [weak self] in
                self?.perform { try await $0.unsubscribe(id: subscription.id) }
            }
        } else {
            follow = RowAction(title: "Follow") { [weak self] in
                self?.perform { try await $0.followSeries(hit: hit) }
            }
        }
        let details = [
            hit.tmdbRating.map { String(format: "TMDB %.1f", $0) },
            hit.newSeasonLabel,
            hit.libraryItemID == nil ? nil : "In Library",
            subscription == nil ? nil : "Following"
        ].compactMap { $0 }.joined(separator: " · ")
        return ListRow(
            id: hit.id,
            title: hit.year.map { "\(hit.title) (\($0))" } ?? hit.title,
            details: [details],
            thumbnail: hit.posterURL.flatMap(URL.init(string:)),
            marks: marks,
            showsMarks: true,
            primaryAction: open,
            menuActions: [open, follow]
        )
    }

    /// The followed series for a hit. It matches through `CargoTitleRef`, the rule behind the Follow menu name.
    private func followedSubscription(for hit: CargoIMDbLiteSearchHit) -> Subscription? {
        let personal = hit.personalTitle
        guard let ref = coordinator.titleState(for: personal)?.ref ?? personal.ref else { return nil }
        return coordinator.dashboardSeriesSubscription(matching: ref)
    }

    private func perform(_ operation: @escaping @MainActor (CargoCoordinator) async throws -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await operation(coordinator)
            } catch {
                NSAlert(error: error).runModal()
            }
            render()
        }
    }

    // MARK: Title details

    private func showDetail(for hit: CargoIMDbLiteSearchHit) {
        closeDetail()
        let controller = DiscoverDetailViewController(
            seed: DiscoverTitle(hit: hit),
            coordinator: coordinator,
            onBack: { [weak self] in self?.closeDetail() },
            onTitleSelected: { [weak self] in self?.showDetail(for: $0) },
            backButtonTitle: "Back to Add Series"
        )
        detail = controller
        addChild(controller)
        controller.view.translatesAutoresizingMaskIntoConstraints = true
        controller.view.autoresizingMask = []
        detailHost.addSubview(controller.view)
        detailHost.isHidden = false
        detailHost.layoutSubtreeIfNeeded()
        controller.view.frame = detailHost.bounds
    }

    private func closeDetail() {
        guard let detail else { return }
        detail.view.removeFromSuperview()
        detail.removeFromParent()
        self.detail = nil
        detailHost.isHidden = true
        render()
    }

    // MARK: Actions

    @objc private func backToSubscriptions() {
        if detail != nil { closeDetail() } else { onBack() }
    }

    @objc private func retry() {
        picker.retry()
    }

    @objc private func sourceChanged(_ sender: NSPopUpButton) {
        guard CargoAddSeriesPicker.sources.indices.contains(sender.indexOfSelectedItem) else { return }
        picker.select(CargoAddSeriesPicker.sources[sender.indexOfSelectedItem])
    }

    @objc private func submitSearch(_ sender: NSSearchField) {
        picker.setText(sender.stringValue)
        picker.submit()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchField else { return }
        picker.setText(field.stringValue)
    }

    private func schedulePaginationCheck() {
        guard !paginationCheckPending, picker.nextPage != nil, !picker.isLoading, picker.error == nil else { return }
        paginationCheckPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            paginationCheckPending = false
            guard view.window?.isVisible == true, detail == nil else { return }
            view.layoutSubtreeIfNeeded()
            if grid.isNearScrollEnd || picker.hits.isEmpty { picker.loadMore() }
        }
    }
}

/// Keeps the title details the size of the picker.
private final class AddSeriesPickerDetailHost: NSView {
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        subviews.first?.frame = bounds
    }
}
