import AppKit
import CargoRemoteKit

/// The dashboard window: unified toolbar, full-height sidebar, page title + subtitle in the title bar.
@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSMenuItemValidation {
    private enum ToolbarID {
        static let refresh = NSToolbarItem.Identifier("cargo.refresh")
        static let addTransfer = NSToolbarItem.Identifier("cargo.addTransfer")
        static let settings = NSToolbarItem.Identifier("cargo.settings")
    }

    private let coordinator: CargoCoordinator
    let navigation: CargoNavigationViewController
    private let refreshItem = NSToolbarItem(itemIdentifier: ToolbarID.refresh)
    private var refreshing = false
    private var searchWindowController: CargoSearchWindowController?
    private let releaseSearchWindowController: ReleaseSearchWindowController
    var openSettings: (() -> Void)?

    init(coordinator: CargoCoordinator) {
        self.coordinator = coordinator
        self.navigation = CargoNavigationViewController(coordinator: coordinator)
        self.releaseSearchWindowController = ReleaseSearchWindowController(coordinator: coordinator)

        let window = NSWindow(contentViewController: navigation)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "Cargo"
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.setContentSize(NSSize(width: 1020, height: 680))
        window.minSize = NSSize(width: 820, height: 480)
        window.setFrameAutosaveName("CargoMainWindow")
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)

        let toolbar = NSToolbar(identifier: "CargoMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        navigation.onSelectionChange = { [weak self] page, subtitle in
            self?.window?.title = page.title
            self?.window?.subtitle = subtitle
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(nowPlayingDestinationRequested(_:)),
            name: .cargoNowPlayingDestinationRequested,
            object: coordinator
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(page: Page? = nil) {
        if let page { navigation.select(page) }
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, ToolbarID.addTransfer, ToolbarID.refresh, ToolbarID.settings]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case ToolbarID.refresh:
            refreshItem.label = "Refresh"
            refreshItem.toolTip = "Check Put.io and the watchlist now (⌘R)"
            refreshItem.image = Theme.symbol("arrow.clockwise", pointSize: 15, weight: .regular)
            refreshItem.isBordered = true
            refreshItem.target = self
            refreshItem.action = #selector(refreshNow(_:))
            return refreshItem
        case ToolbarID.addTransfer:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Add Transfer"
            item.toolTip = "Add a magnet link or URL to Put.io (⌘N)"
            item.image = Theme.symbol("plus", pointSize: 15, weight: .regular)
            item.isBordered = true
            item.target = self
            item.action = #selector(addTransfer(_:))
            return item
        case ToolbarID.settings:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Settings"
            item.toolTip = "Cargo Settings (⌘,)"
            item.image = Theme.symbol("gearshape", pointSize: 15, weight: .regular)
            item.isBordered = true
            item.target = self
            item.action = #selector(showSettings(_:))
            return item
        default:
            return nil
        }
    }

    // MARK: - Actions (also reachable from the main menu)

    @objc func refreshNow(_ sender: Any?) {
        guard !refreshing else { return }
        refreshing = true
        refreshItem.isEnabled = false
        Task { @MainActor in
            _ = await coordinator.runBackgroundCycle()
            refreshing = false
            refreshItem.isEnabled = true
        }
    }

    @objc func addTransfer(_ sender: Any?) {
        navigation.select(.transfers)
        (navigation.currentPage as? TransfersPageViewController)?.addTransferFromPrompt()
    }

    @objc func pasteTransfer(_ sender: Any?) {
        navigation.select(.transfers)
        (navigation.currentPage as? TransfersPageViewController)?.addTransferFromClipboard()
    }

    @objc func showSettings(_ sender: Any?) {
        openSettings?()
    }

    @objc func showSearch(_ sender: Any?) {
        show()
        if searchWindowController == nil {
            searchWindowController = CargoSearchWindowController(
                coordinator: coordinator,
                onSelect: { [weak self] result in
                    self?.openSearchResult(result)
                }
            )
        }
        searchWindowController?.show(relativeTo: window)
    }

    private func openSearchResult(_ result: CargoSearchResult) {
        searchWindowController?.close()

        switch result.destination {
        case .discover(let query):
            coordinator.requestChillSearch(query: query)
        case .library(let id):
            navigation.select(.library)
            (navigation.currentPage as? LibraryPageViewController)?.openSearchResult(id: id)
        case .watchlist(let id):
            navigation.select(.watchlist)
            (navigation.currentPage as? WatchlistPageViewController)?.openSearchResult(id: id)
        }
    }

    @objc func selectPage(_ sender: NSMenuItem) {
        guard Page.macSidebarOrder.indices.contains(sender.tag) else { return }
        let page = Page.macSidebarOrder[sender.tag]
        navigation.select(page)
    }

    // MARK: - Go menu (#185)

    @objc func goBack(_ sender: Any?) {
        navigation.currentPage?.goBack()
    }

    /// Cmd-F: the page's own search field, else the global search.
    @objc func findOnPage(_ sender: Any?) {
        show()
        if navigation.currentPage?.focusSearch() != true { showSearch(sender) }
    }

    @objc func selectNextPage(_ sender: Any?) { stepPage(by: 1) }

    @objc func selectPreviousPage(_ sender: Any?) { stepPage(by: -1) }

    private func stepPage(by delta: Int) {
        let order = Page.macSidebarOrder
        guard let index = order.firstIndex(of: navigation.selectedPage) else { return }
        navigation.select(order[(index + delta + order.count) % order.count])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(goBack(_:)) { return navigation.currentPage?.showsTitleCard == true }
        return true
    }

    @objc private func nowPlayingDestinationRequested(_ notification: Notification) {
        guard let destination = notification.userInfo?["destination"] as? CargoNowPlayingDestination else { return }
        openNowPlayingDestination(destination)
    }

    func openNowPlayingDestination(_ destination: CargoNowPlayingDestination) {
        show(page: .library)
        guard let library = navigation.currentPage as? LibraryPageViewController else { return }
        switch destination {
        case .title(let id):
            library.openSearchResult(id: id)
        case .youtubeVideo(let videoID):
            library.openYouTubePage(.video(videoID))
        }
    }
}
