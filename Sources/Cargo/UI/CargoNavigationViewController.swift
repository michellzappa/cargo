import AppKit
import struct CargoRemoteKit.CargoIMDbLiteGenre

private extension CargoStartPage {
    var page: Page {
        switch self {
        case .discover: .discover
        case .watchlist: .watchlist
        case .library: .library
        case .chill: .chill
        case .subscriptions: .subscriptions
        case .transfers: .transfers
        case .inbox: .inbox
        case .files: .files
        case .theater: .theater
        case .history: .history
        }
    }
}

/// Sidebar + content split. Owns one view controller per page and swaps them in the detail pane.
@MainActor
final class CargoNavigationViewController: NSSplitViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum SidebarRow: Equatable {
        case header(CargoNavigationSection)
        case page(Page)
    }

    private let sidebarRows: [SidebarRow] = Page.macSidebarSections.flatMap { group in
        [.header(group.section)] + group.items.map(SidebarRow.page)
    }
    private let coordinator: CargoCoordinator
    private let sidebarTableView = NSTableView()
    private let connectionDot = NSView()
    private let diskLabel = Theme.label(style: .caption)
    private let diskIndicator = CargoProgressBar()
    private var emptyingTrash = false
    private lazy var emptyTrashMenuItem: NSMenuItem = {
        let item = NSMenuItem(
            title: "Empty Put.io Trash…",
            action: #selector(emptyPutIOTrashFromMenu(_:)),
            keyEquivalent: ""
        )
        item.target = self
        return item
    }()
    private lazy var storageMenu: NSMenu = {
        let menu = NSMenu()
        menu.addItem(emptyTrashMenuItem)
        return menu
    }()
    private let ssdLabel = Theme.label(style: .caption)
    private let ssdIndicator = CargoProgressBar()
    private let contentContainer = NSViewController()
    private let undoToast = NSVisualEffectView()
    private let undoMessage = Theme.label(style: .body)
    private let undoButton = NSButton()
    private var pages: [Page: PageViewController] = [:]
    private(set) var selectedPage: Page = .transfers

    /// Called when the page or its subtitle changes so the window can update its title.
    var onSelectionChange: ((Page, String) -> Void)?

    init(coordinator: CargoCoordinator) {
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: makeSidebarViewController())
        // Keep the navigation rail stable. Intrinsic widths from long media
        // titles and footer readouts must never resize it per page.
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 220
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.titlebarSeparatorStyle = .none

        contentContainer.view = NSView()
        let contentItem = NSSplitViewItem(viewController: contentContainer)
        contentItem.minimumThickness = 560
        contentItem.titlebarSeparatorStyle = .line

        addSplitViewItem(sidebarItem)
        addSplitViewItem(contentItem)
        splitView.autosaveName = "CargoMainSplit"
        installUndoToast()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(coordinatorDidChange),
            name: CargoCoordinator.didChange,
            object: coordinator
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(chillSearchRequested),
            name: CargoCoordinator.didRequestChillSearch,
            object: coordinator
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(discoverGenreRequested(_:)),
            name: .cargoDiscoverGenreRequested,
            object: coordinator
        )
        select(coordinator.state.settings.startPage.page)
        updateFooter()
    }

    func select(_ page: Page) {
        selectedPage = page
        let controller = pages[page] ?? {
            let controller = page.makeViewController(coordinator: coordinator)
            pages[page] = controller
            return controller
        }()

        for child in contentContainer.children where child !== controller {
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        if controller.parent == nil {
            contentContainer.addChild(controller)
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.view.addSubview(controller.view, positioned: .below, relativeTo: undoToast)
            NSLayoutConstraint.activate([
                controller.view.leadingAnchor.constraint(equalTo: contentContainer.view.leadingAnchor),
                controller.view.trailingAnchor.constraint(equalTo: contentContainer.view.trailingAnchor),
                controller.view.topAnchor.constraint(equalTo: contentContainer.view.topAnchor),
                controller.view.bottomAnchor.constraint(equalTo: contentContainer.view.bottomAnchor)
            ])
        }

        if let row = sidebarRows.firstIndex(of: .page(page)), sidebarTableView.selectedRow != row {
            sidebarTableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        onSelectionChange?(page, controller.subtitle)
    }

    var currentPage: PageViewController? { pages[selectedPage] }

    private func installUndoToast() {
        undoToast.material = .popover
        undoToast.blendingMode = .withinWindow
        undoToast.wantsLayer = true
        undoToast.layer?.cornerRadius = 12
        undoToast.layer?.masksToBounds = true
        undoToast.translatesAutoresizingMaskIntoConstraints = false

        undoButton.bezelStyle = .rounded
        undoButton.contentTintColor = Theme.accentColor
        undoButton.target = self
        undoButton.action = #selector(undoPendingActions)
        undoButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = NSStackView(views: [undoMessage, undoButton])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        undoToast.addSubview(stack)
        contentContainer.view.addSubview(undoToast)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: undoToast.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: undoToast.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: undoToast.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: undoToast.bottomAnchor, constant: -8),
            undoToast.leadingAnchor.constraint(greaterThanOrEqualTo: contentContainer.view.leadingAnchor, constant: 16),
            undoToast.trailingAnchor.constraint(equalTo: contentContainer.view.trailingAnchor, constant: -16),
            undoToast.bottomAnchor.constraint(equalTo: contentContainer.view.bottomAnchor, constant: -16)
        ])
        coordinator.undoQueue.onChange = { [weak self] in self?.updateUndoToast() }
        updateUndoToast()
    }

    private func updateUndoToast() {
        let queue = coordinator.undoQueue
        let message = queue.message
        undoToast.isHidden = message == nil
        undoMessage.stringValue = message ?? ""
        undoButton.title = queue.undoLabel
    }

    @objc private func undoPendingActions() {
        coordinator.undoQueue.undoAll()
    }

    @objc private func coordinatorDidChange() {
        sidebarTableView.reloadData(forRowIndexes: IndexSet(0..<sidebarRows.count), columnIndexes: IndexSet(integer: 0))
        updateFooter()
        if let controller = pages[selectedPage] {
            onSelectionChange?(selectedPage, controller.subtitle)
        }
    }

    @objc private func chillSearchRequested() {
        select(.chill)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await coordinator.searchChill(query: coordinator.chillSearchQuery)
        }
    }

    @objc private func discoverGenreRequested(_ notification: Notification) {
        guard let genre = notification.userInfo?["genre"] as? CargoIMDbLiteGenre else { return }
        select(.discover)
        (currentPage as? IMDbLiteDiscoverPageViewController)?.browse(genre: genre)
    }

    // MARK: - Sidebar

    private func makeSidebarViewController() -> NSViewController {
        let controller = NSViewController()
        let root = NSView()

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CargoSidebar"))
        column.resizingMask = .autoresizingMask
        sidebarTableView.addTableColumn(column)
        sidebarTableView.headerView = nil
        sidebarTableView.style = .sourceList
        sidebarTableView.selectionHighlightStyle = .regular
        sidebarTableView.rowHeight = 28
        sidebarTableView.backgroundColor = .clear
        sidebarTableView.allowsEmptySelection = false
        sidebarTableView.dataSource = self
        sidebarTableView.delegate = self
        scrollView.documentView = sidebarTableView

        // Footer: one Put.io status/storage item and one SSD status/storage item.
        connectionDot.wantsLayer = true
        connectionDot.layer?.cornerRadius = 4
        connectionDot.translatesAutoresizingMaskIntoConstraints = false
        connectionDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        connectionDot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let putIORow = NSStackView(views: [connectionDot, diskLabel])
        putIORow.orientation = .horizontal
        putIORow.alignment = .centerY
        putIORow.spacing = 6

        diskIndicator.setAccessibilityLabel("Put.io storage used")
        ssdIndicator.setAccessibilityLabel("Library storage used")

        // The Put.io storage readout is also the quick path to clearing files
        // that were manually moved to Put.io's trash.
        diskLabel.menu = storageMenu
        diskIndicator.menu = storageMenu

        diskLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openPutIOStorage(_:))))
        diskIndicator.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openPutIOStorage(_:))))
        ssdLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openSSDStorage(_:))))
        ssdIndicator.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openSSDStorage(_:))))

        let footer = NSStackView(views: [putIORow, diskIndicator, ssdLabel, ssdIndicator])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 4
        footer.translatesAutoresizingMaskIntoConstraints = false
        diskIndicator.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        ssdIndicator.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        putIORow.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        footer.setCustomSpacing(8, after: diskIndicator)

        root.addSubview(scrollView)
        root.addSubview(footer)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            footer.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 8),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
        controller.view = root
        return controller
    }

    private func updateFooter() {
        let connected = coordinator.dashboardIsConnected
        connectionDot.isHidden = connected
        connectionDot.layer?.backgroundColor = (connected ? NSColor.clear : NSColor.systemRed).cgColor
        let putIOName = coordinator.dashboardPutIOStatus.replacingOccurrences(of: "Connected as ", with: "")

        if let disk = coordinator.dashboardDiskUsage {
            diskLabel.stringValue = "Put.io · \(putIOName) · \(Formatters.shortBytes(disk.availableBytes)) free"
            diskLabel.toolTip = "\(Formatters.bytes(disk.usedBytes)) used of \(Formatters.bytes(disk.totalBytes)). Click to open Put.io files."
            diskIndicator.fraction = disk.fraction
            emptyTrashMenuItem.isEnabled = !coordinator.isRemoteClientMode
                && (coordinator.trashSummary?.count ?? 0) > 0
                && !emptyingTrash
            diskLabel.isHidden = false
            diskIndicator.isHidden = false
        } else {
            emptyTrashMenuItem.isEnabled = false
            diskLabel.stringValue = connected ? "Put.io · \(putIOName) · Availability unavailable" : "Put.io · Not connected"
            diskLabel.toolTip = "Click to open Put.io files. \(coordinator.dashboardPutIOStatus)"
            diskLabel.isHidden = false
            diskIndicator.isHidden = true
        }

        if coordinator.isRemoteClientMode {
            ssdLabel.stringValue = "SSD · Resident only"
            ssdLabel.toolTip = "The resident Mac owns the local SSD. Click to open the resident library."
            ssdLabel.isHidden = false
            ssdIndicator.isHidden = true
            return
        }

        // The library volume: same shape as the Put.io line, so the two read together.
        if let root = coordinator.libraryRootURL(),
           let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey, .volumeNameKey]),
           let free = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity, total > 0 {
            let volumeName = values.volumeName ?? "SSD"
            let repairSuffix = coordinator.libraryRootBookmarkNeedsRepair ? " · bookmark repair needed" : ""
            ssdLabel.stringValue = "SSD · \(volumeName) · \(Formatters.shortBytes(free)) free\(repairSuffix)"
            ssdLabel.toolTip = coordinator.libraryRootBookmarkNeedsRepair
                ? "\(Formatters.bytes(Int64(total) - free)) used of \(Formatters.bytes(Int64(total))). The saved path is working without prompting; click to open the library. Re-select the library root in Settings only if you want to renew its bookmark."
                : "\(Formatters.bytes(Int64(total) - free)) used of \(Formatters.bytes(Int64(total))). Click to open the library."
            ssdIndicator.fraction = 1 - Double(free) / Double(total)
            ssdLabel.isHidden = false
            ssdIndicator.isHidden = false
        } else {
            if coordinator.state.settings.libraryRootPath == nil {
                ssdLabel.stringValue = "SSD · Library not configured"
                ssdLabel.toolTip = "Choose a library root in Cargo Settings."
            } else {
                ssdLabel.stringValue = "SSD · Access unavailable"
                ssdLabel.toolTip = "Re-select the library root in Cargo Settings to refresh its permission bookmark."
            }
            ssdLabel.isHidden = false
            ssdIndicator.isHidden = true
        }
    }

    @objc private func openPutIOStorage(_ sender: Any?) {
        select(.files)
    }

    @objc private func openSSDStorage(_ sender: Any?) {
        select(.library)
    }

    @objc private func emptyPutIOTrashFromMenu(_ sender: Any?) {
        guard !emptyingTrash else { return }
        let alert = NSAlert()
        alert.messageText = "Empty Put.io trash?"
        alert.informativeText = "Everything in the trash is deleted for good. This includes files you trashed outside Cargo."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        emptyingTrash = true
        emptyTrashMenuItem.isEnabled = false

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.emptyingTrash = false
                self.updateFooter()
            }
            do {
                try await coordinator.emptyPutIOTrash()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        sidebarRows.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        guard sidebarRows.indices.contains(row) else { return false }
        if case .header = sidebarRows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard sidebarRows.indices.contains(row) else { return false }
        if case .page = sidebarRows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard sidebarRows.indices.contains(row) else { return 28 }
        if case .header = sidebarRows[row] { return 24 }
        return 28
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SidebarSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        (rowView as? SidebarSelectionRowView)?.refreshSelectionAppearance()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard sidebarRows.indices.contains(row) else { return nil }
        switch sidebarRows[row] {
        case .header(let section):
            let identifier = NSUserInterfaceItemIdentifier("SidebarHeaderCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SidebarHeaderCellView
                ?? SidebarHeaderCellView(identifier: identifier)
            cell.configure(title: section.title)
            return cell
        case .page(let page):
            let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SidebarCellView
                ?? SidebarCellView(identifier: identifier)
            cell.configure(title: page.title, symbol: page.symbolName, count: page.count(in: coordinator))
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = sidebarTableView.selectedRow
        guard sidebarRows.indices.contains(row), case .page(let page) = sidebarRows[row] else { return }
        guard page != selectedPage else { return }
        select(page)
    }
}

private final class SidebarHeaderCellView: NSTableCellView {
    private let titleLabel = Theme.label(style: .caption, color: .secondaryLabelColor)

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)
        textField = titleLabel
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String) {
        titleLabel.stringValue = title
    }
}

private final class SidebarSelectionRowView: CargoSelectionRowView {
    override var isSelected: Bool {
        didSet { refreshSelectionAppearance() }
    }

    override var isEmphasized: Bool {
        didSet { refreshSelectionAppearance() }
    }

    func refreshSelectionAppearance() {
        for case let cell as SidebarCellView in subviews {
            cell.updateSelection(selected: isSelected, emphasized: isEmphasized)
        }
        needsDisplay = true
    }

    override func drawSelection(in dirtyRect: NSRect) {
        if isEmphasized {
            let rect = bounds.insetBy(dx: 2, dy: 1)
            guard !rect.isEmpty else { return }
            Theme.selectedIconBackground.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
        } else {
            super.drawSelection(in: dirtyRect)
        }
    }
}

private final class SidebarCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleLabel = Theme.label(style: .body)
    private let countLabel = Theme.label(style: .detail)

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        iconView.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(countLabel)
        imageView = iconView
        textField = titleLabel
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 6),
            countLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func updateSelection(selected: Bool, emphasized: Bool) {
        let usesGoldFill = selected && emphasized
        iconView.contentTintColor = usesGoldFill ? .black : selected ? .secondaryLabelColor : Theme.accentColor
        titleLabel.textColor = usesGoldFill ? .black : .labelColor
        countLabel.textColor = usesGoldFill ? NSColor.black.withAlphaComponent(0.72) : .secondaryLabelColor
    }

    func configure(title: String, symbol: String, count: Int) {
        iconView.image = Theme.symbol(symbol, pointSize: 14, weight: .regular)
        if let row = superview as? SidebarSelectionRowView {
            updateSelection(selected: row.isSelected, emphasized: row.isEmphasized)
        } else {
            updateSelection(selected: false, emphasized: false)
        }
        titleLabel.stringValue = title
        countLabel.stringValue = count > 0 ? String(count) : ""
    }
}

extension Notification.Name {
    static let cargoDiscoverGenreRequested = Self("CargoNavigation.discoverGenreRequested")
}
