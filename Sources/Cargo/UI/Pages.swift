import AppKit
import CargoRemoteKit

/// macOS page behavior layered onto the shared cross-platform destination model.
typealias Page = CargoNavigationDestination

extension CargoNavigationDestination {
    @MainActor
    func count(in coordinator: CargoCoordinator) -> Int {
        switch self {
        case .discover: 0
        case .watchlist:
            coordinator.dashboardIMDbLiteBookmarks.count + coordinator.dashboardState.imdbWatchlistItems.count
        case .library: coordinator.visibleDashboardLibraryItems.count
        case .subscriptions: coordinator.dashboardState.subscriptions.count
        case .transfers: coordinator.dashboardState.transfers.count
        case .activity: coordinator.dashboardExternalJobs.filter { $0.state.isActive }.count
        case .inbox: coordinator.isRemoteClientMode
            ? coordinator.dashboardState.localJobs.filter { $0.status != .completed }.count
            : coordinator.inboxListing.count
        case .files: coordinator.dashboardState.remoteMediaFiles.count
        case .theater:
            if coordinator.isRemoteClientMode {
                coordinator.remoteClientSession.snapshot?.theaterShares.filter { $0.status == .active }.count ?? 0
            } else {
                coordinator.state.theaterShares.filter { $0.status(fileExists: true) == .active }.count
            }
        case .history: coordinator.dashboardState.history.count + coordinator.dashboardState.personalCatalog.viewingHistory.count
        case .settings: 0
        }
    }

    @MainActor
    func makeViewController(coordinator: CargoCoordinator) -> PageViewController {
        switch self {
        case .discover: IMDbLiteDiscoverPageViewController(page: self, coordinator: coordinator)
        case .watchlist: WatchlistPageViewController(page: self, coordinator: coordinator)
        case .library: LibraryPageViewController(page: self, coordinator: coordinator)
        case .subscriptions: SubscriptionsPageViewController(page: self, coordinator: coordinator)
        case .transfers: TransfersPageViewController(page: self, coordinator: coordinator)
        case .activity: ActivityPageViewController(page: self, coordinator: coordinator)
        case .inbox: InboxPageViewController(page: self, coordinator: coordinator)
        case .files: FilesPageViewController(page: self, coordinator: coordinator)
        case .theater: TheaterPageViewController(page: self, coordinator: coordinator)
        case .history: HistoryPageViewController(page: self, coordinator: coordinator)
        case .settings:
            preconditionFailure("Settings opens in its own macOS Settings window")
        }
    }
}

/// A segmented control with the separated, soft capsules used by the page toolbars.
/// It keeps NSSegmentedControl's target/action API so the pages can share one control
/// without changing their existing filtering behavior.
@MainActor
final class ModernPillControl: NSSegmentedControl {
    private let segmentGap: CGFloat = 6
    private let horizontalPadding: CGFloat = 18
    private let controlHeight: CGFloat = 36

    override var selectedSegment: Int {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: segmentWidths.reduce(0, +) + CGFloat(max(segmentCount - 1, 0)) * segmentGap,
               height: controlHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let font = self.font ?? .systemFont(ofSize: 14, weight: .medium)
        let rects = segmentRects()

        for (index, rect) in rects.enumerated() {
            let isSelected = index == selectedSegment
            let image = image(forSegment: index)
            let fillColor: NSColor
            let borderColor: NSColor
            if isSelected {
                fillColor = image == nil ? Theme.accentColor.withAlphaComponent(0.12) : Theme.selectedIconBackground
                borderColor = image == nil ? Theme.accentColor.withAlphaComponent(0.30) : Theme.selectedIconBackground
            } else {
                fillColor = NSColor.controlBackgroundColor.withAlphaComponent(0.58)
                borderColor = NSColor.separatorColor.withAlphaComponent(0.30)
            }

            fillColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            borderColor.setStroke()
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                                      xRadius: rect.height / 2,
                                      yRadius: rect.height / 2)
            border.lineWidth = 1
            border.stroke()

            let foreground = isSelected ? Theme.accentColor : NSColor.secondaryLabelColor
            if let image {
                let configuration = NSImage.SymbolConfiguration(paletteColors: [isSelected ? .black : foreground])
                let icon = image.withSymbolConfiguration(configuration) ?? image
                icon.draw(in: NSRect(
                    x: rect.midX - icon.size.width / 2, y: rect.midY - icon.size.height / 2,
                    width: icon.size.width, height: icon.size.height
                ))
                continue
            }

            let title = label(forSegment: index) ?? ""
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: foreground
            ]
            let titleSize = title.size(withAttributes: attributes)
            title.draw(at: NSPoint(x: rect.midX - titleSize.width / 2,
                                   y: rect.midY - titleSize.height / 2 + 1),
                       withAttributes: attributes)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        let rects = segmentRects()
        guard let index = rects.firstIndex(where: { $0.contains(point) }) else { return }
        selectedSegment = index
        sendAction(action, to: target)
    }

    private var segmentWidths: [CGFloat] {
        let font = self.font ?? .systemFont(ofSize: 14, weight: .medium)
        return (0..<segmentCount).map { index in
            if let image = image(forSegment: index) { return max(40, image.size.width + horizontalPadding) }
            return max(52, (label(forSegment: index) ?? "").size(withAttributes: [.font: font]).width + horizontalPadding * 2)
        }
    }

    private func segmentRects() -> [NSRect] {
        var x: CGFloat = 0
        let height = min(controlHeight, bounds.height)
        let y = bounds.midY - height / 2
        return segmentWidths.map { width in
            defer { x += width + segmentGap }
            return NSRect(x: x, y: y, width: width, height: height)
        }
    }
}

/// A popup button that preserves AppKit menus while drawing a larger, quieter capsule.
@MainActor
final class ModernPillPopupButton: NSPopUpButton {
    private let controlHeight: CGFloat = 36

    override var intrinsicContentSize: NSSize {
        NSSize(width: 180, height: controlHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        (isEnabled ? NSColor.controlBackgroundColor.withAlphaComponent(0.62) : NSColor.controlBackgroundColor.withAlphaComponent(0.40)).setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(isEnabled ? 0.32 : 0.20).setStroke()
        path.lineWidth = 1
        path.stroke()

        let font = self.font ?? .systemFont(ofSize: 14, weight: .medium)
        let textColor = isEnabled ? NSColor.labelColor : NSColor.secondaryLabelColor
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let currentTitle = selectedItem?.title ?? self.title
        var textRect = rect.insetBy(dx: 14, dy: 0)

        if let image {
            let imageRect = NSRect(x: textRect.minX,
                                   y: rect.midY - 8,
                                   width: 16,
                                   height: 16)
            image.draw(in: imageRect)
            textRect.origin.x += 23
            textRect.size.width -= 23
        }

        let chevron = Theme.symbol("chevron.down", pointSize: 11, weight: .semibold)
        if let chevron {
            chevron.draw(in: NSRect(x: rect.maxX - 27, y: rect.midY - 6, width: 12, height: 12))
        }
        textRect.size.width -= 22
        let titleSize = currentTitle.size(withAttributes: attributes)
        currentTitle.draw(at: NSPoint(x: textRect.minX,
                                     y: rect.midY - titleSize.height / 2 + 1),
                          withAttributes: attributes)
    }
}

/// A capsule shelf button matching the iOS shelf pills, with black text and icon on the selected yellow pill.
@MainActor
final class CargoShelfPillButton: NSButton {
    let key: String
    private let labelText: String
    private let symbolName: String

    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            state = isSelected ? .on : .off
            setAccessibilityValue(isSelected ? 1 : 0)
            updateAppearance()
        }
    }

    init(key: String, title: String, symbolName: String, target: AnyObject?, action: Selector?) {
        self.key = key
        self.labelText = title
        self.symbolName = symbolName
        super.init(frame: .zero)
        self.title = title
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageLeading
        imageHugsTitle = true
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.borderWidth = 1
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        setAccessibilityValue(0)
        self.target = target
        self.action = action
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 24, height: 30)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fillColor: NSColor = isSelected
                ? Theme.selectedIconBackground
                : NSColor.labelColor.withAlphaComponent(0.08)
            let borderColor: NSColor = isSelected
                ? Theme.selectedIconBackground
                : NSColor.separatorColor.withAlphaComponent(0.30)
            let foreground: NSColor = isSelected ? .black : .labelColor

            layer?.backgroundColor = fillColor.cgColor
            layer?.borderColor = borderColor.cgColor

            let font = NSFont.systemFont(ofSize: 13, weight: .medium)
            self.font = font
            attributedTitle = NSAttributedString(
                string: labelText,
                attributes: [
                    .font: font,
                    .foregroundColor: foreground
                ]
            )
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [foreground]))
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            invalidateIntrinsicContentSize()
        }
    }
}

/// Base for every content page: owns a list table, re-renders on coordinator changes.
@MainActor
class PageViewController: NSViewController {
    let page: Page
    let coordinator: CargoCoordinator
    let list = ListTableViewController()
    private var header: CargoWrappingView?
    private var headerAccessoryViews: [NSView] = []
    private var headerTrailing: NSView?
    private var titleCard: NSViewController?
    private let titleCardHost = CargoTitleCardHostView()
    var showsTitleCard: Bool { titleCard != nil }
    /// Called when the views that Tab visits change, so the window relinks the key view loop (#185).
    var onKeyViewsChanged: (() -> Void)?
    var headerHorizontalSpacing: CGFloat { 12 }

    /// The views Tab visits in this page, in order: the header controls, then the content.
    /// Hidden views stay in the list. AppKit skips them.
    var keyViewLoop: [NSView] {
        _ = view
        return CargoKeyViews.controls(in: headerAccessoryViews) + contentKeyViews()
    }

    /// The content of the page: the title card and what it holds, else the list.
    func contentKeyViews() -> [NSView] {
        guard showsTitleCard else { return [list.keyView] }
        return [titleCardHost] + CargoKeyViews.controls(in: [titleCardHost])
    }

    /// Secondary line shown under the window title.
    var subtitle: String {
        let count = page.count(in: coordinator)
        return count > 0 ? "\(count)" : ""
    }

    init(page: Page, coordinator: CargoCoordinator) {
        self.page = page
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
        title = page.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        addChild(list)
        list.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(list.view)
        var top = view.topAnchor
        let trailing = accessoryView()
        headerTrailing = trailing
        let accessories = headerAccessories() ?? [leadingAccessoryView(), trailing].compactMap { $0 }
        headerAccessoryViews = accessories
        if !accessories.isEmpty {
            let bar = CargoWrappingView(
                views: accessories, horizontalSpacing: headerHorizontalSpacing, verticalSpacing: 8,
                edgeInsets: .init(top: 12, left: 20, bottom: 10, right: 20), trailingItem: trailing
            )
            header = bar
            view.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
            ])
            top = bar.bottomAnchor
        }
        NSLayoutConstraint.activate([
            list.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            list.view.topAnchor.constraint(equalTo: top),
            list.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        list.emptyState = emptyState
        list.listActions = listActions()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(coordinatorDidChange),
            name: CargoCoordinator.didChange,
            object: coordinator
        )
        reload()
    }

    @objc private func coordinatorDidChange() {
        reload()
        refreshHeaderLayout()
    }

    func reload() {
        list.apply(sections())
        refreshAccessories()
        refreshHeaderLayout()
    }

    /// Supply individual controls when they must be able to wrap independently.
    func headerAccessories() -> [NSView]? { nil }

    func refreshHeaderLayout() {
        header?.refreshLayout()
    }

    /// Replaces the header controls when dynamic entries (such as shelves) change.
    func updateHeaderAccessories(_ views: [NSView], trailing: NSView? = nil) {
        let resolvedTrailing = trailing ?? headerTrailing
        headerTrailing = resolvedTrailing
        headerAccessoryViews = views
        header?.replaceViews(views, trailingItem: resolvedTrailing)
        onKeyViewsChanged?()
    }

    func openTitleCard(_ seed: DiscoverTitle) {
        let detail = DiscoverDetailViewController(
            seed: seed, coordinator: coordinator,
            onBack: { [weak self] in self?.closeTitleCard() },
            onTitleSelected: { [weak self] in self?.openTitleCard(DiscoverTitle(hit: $0)) },
            backButtonTitle: "Back to \(page.title)"
        )
        presentTitleCard(detail)
    }

    func presentTitleCard(_ detail: NSViewController) {
        closeTitleCard()
        titleCard = detail
        (detail as? DiscoverDetailViewController)?.onContentChanged = { [weak self] in self?.titleCardContentChanged() }
        addChild(detail)
        // The host sets the frame. With no autoresizing constraints the
        // layout engine shrinks the detail to its fitting height.
        detail.view.translatesAutoresizingMaskIntoConstraints = true
        detail.view.autoresizingMask = []
        titleCardHost.translatesAutoresizingMaskIntoConstraints = false
        titleCardHost.clipsToBounds = true
        titleCardHost.addSubview(detail.view)
        detail.view.frame = titleCardHost.bounds
        titleCardHost.onCancel = { [weak self] in self?.closeTitleCard() }
        view.addSubview(titleCardHost)
        NSLayoutConstraint.activate([
            titleCardHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            titleCardHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            titleCardHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            titleCardHost.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        titleCardVisibilityChanged()
        // Focus the card so Escape goes back (#185).
        view.window?.makeFirstResponder(titleCardHost)
    }

    func titleCardVisibilityChanged() {
        header?.isHidden = showsTitleCard
        list.view.isHidden = showsTitleCard
        onKeyViewsChanged?()
    }

    /// The card rebuilt its sections after async content loaded. Relink the
    /// key view loop. When the focused strip left with the old sections, take
    /// focus back so Escape still goes back (#185).
    private func titleCardContentChanged() {
        guard showsTitleCard else { return }
        onKeyViewsChanged?()
        guard let window = view.window, window.firstResponder == nil || window.firstResponder === window else { return }
        window.makeFirstResponder(titleCardHost)
    }

    /// Opens the YouTube video page or channel page in the title card slot.
    func openYouTubePage(_ route: CargoYouTubePageRoute) {
        let page = CargoYouTubePageController(
            coordinator: coordinator, start: route, backTitle: self.page.title,
            onBack: { [weak self] in self?.closeTitleCard() },
            trash: { [weak self] item in
                self?.trashAction(for: item) ?? RowAction(title: CargoTitleMenu.trash.title) {}
            },
            run: { [weak self] operation in self?.run(operation) }
        )
        presentTitleCard(page)
    }

    /// Leaves the title card, if one shows. Returns whether it did.
    @discardableResult
    func goBack() -> Bool {
        guard showsTitleCard else { return false }
        closeTitleCard()
        return true
    }

    /// Moves focus to the page's search field. Pages with none return false.
    func focusSearch() -> Bool { false }

    func closeTitleCard() {
        guard let titleCard else { return }
        titleCard.view.removeFromSuperview()
        titleCard.removeFromParent()
        titleCardHost.removeFromSuperview()
        self.titleCard = nil
        titleCardVisibilityChanged()
    }

    // Subclass API
    var emptyState: EmptyState { EmptyState(symbol: page.symbolName, title: "Nothing here") }
    func sections() -> [ListSection] { [] }
    func listActions() -> [RowAction] { [refreshAction()] }
    /// Optional control shown right-aligned above the list.
    func accessoryView() -> NSView? { nil }
    /// Called after every reload so bar controls can enable/disable themselves.
    func refreshAccessories() {}

    func barButton(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = .systemFont(ofSize: 13, weight: .medium)
        return button
    }

    func modernFilterSegments(labels: [String], action: Selector) -> NSSegmentedControl {
        let control = ModernPillControl(labels: labels, trackingMode: .selectOne, target: self, action: action)
        control.controlSize = .large
        control.segmentStyle = .capsule
        control.font = .systemFont(ofSize: 14, weight: .medium)
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        return control
    }

    /// The standard macOS view toggle: icon-only, select one, like Finder's view switch.
    func viewModeToggle(selected: Int, action: Selector) -> NSSegmentedControl {
        let specs = [("list.bullet", "List"), ("square.grid.2x2", "Posters")]
        let images = specs.map { NSImage(systemSymbolName: $0.0, accessibilityDescription: $0.1) ?? NSImage() }
        let control = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: action)
        control.segmentStyle = .automatic
        control.controlSize = .regular
        for (index, spec) in specs.enumerated() {
            control.setToolTip(spec.1, forSegment: index)
            control.setWidth(34, forSegment: index)
        }
        control.setAccessibilityLabel("View")
        control.selectedSegment = selected
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        return control
    }

    /// The standard sort control: a pull-down with the sort icon, a "Sort By" header and a checkmark on the current choice.
    func sortPullDown(options: [(raw: String, label: String)], current: @escaping () -> String, onPick: @escaping (String) -> Void) -> NSPopUpButton {
        let popup = SortPullDownButton(options: options, current: current, onPick: onPick)
        popup.setContentHuggingPriority(.required, for: .horizontal)
        popup.setContentCompressionResistancePriority(.required, for: .horizontal)
        return popup
    }

    /// A sort control whose choices change with the page. The menu reads `options` each time it opens.
    func sortPullDown(
        dynamicOptions options: @escaping () -> [(raw: String, label: String)], current: @escaping () -> String,
        onPick: @escaping (String) -> Void
    ) -> NSPopUpButton {
        let popup = SortPullDownButton(options: options, current: current, onPick: onPick)
        popup.setContentHuggingPriority(.required, for: .horizontal)
        popup.setContentCompressionResistancePriority(.required, for: .horizontal)
        return popup
    }

    func modernFilterPopup(width: CGFloat? = nil, symbolName: String? = nil) -> NSPopUpButton {
        let popup = ModernPillPopupButton(frame: .zero, pullsDown: false)
        popup.controlSize = .large
        popup.bezelStyle = .rounded
        popup.focusRingType = .none
        popup.isBordered = false
        popup.font = .systemFont(ofSize: 14, weight: .medium)
        popup.widthAnchor.constraint(equalToConstant: width ?? 180).isActive = true
        if let symbolName {
            popup.image = Theme.symbol(symbolName, pointSize: 13, weight: .medium)
            popup.imagePosition = .imageLeading
        }
        popup.setContentHuggingPriority(.required, for: .horizontal)
        popup.setContentCompressionResistancePriority(.required, for: .horizontal)
        return popup
    }
    /// Optional control shown left-aligned above the list (tabs).
    func leadingAccessoryView() -> NSView? { nil }

    // MARK: - Shared helpers

    func refreshAction() -> RowAction {
        RowAction(title: "Refresh") { [weak self] in
            guard let self else { return }
            Task { _ = await self.coordinator.runBackgroundCycle() }
        }
    }

    func copyAction(_ title: String = "Copy Name", _ value: String) -> RowAction {
        RowAction(title: title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }
    }

    func revealAction(_ path: String?) -> RowAction {
        RowAction(title: "Reveal in Finder", isEnabled: path.map { FileManager.default.fileExists(atPath: $0) } ?? false) {
            guard let path else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    /// Fix Match: the shared sheet that picks the TMDB title of a movie or series.
    func fixMatchAction(for item: LibraryItem) -> RowAction {
        RowAction(title: CargoTitleMenu.fixMatch.title) { [weak self] in
            self?.coordinator.presentFixMatch(libraryItemID: item.id)
        }
    }

    /// Trash through the undo queue, or Cancel Trash Request while a request waits.
    func trashAction(for item: LibraryItem) -> RowAction {
        if let pending = coordinator.dashboardPendingLibraryTrash.first(where: { $0.libraryItemID == item.id }) {
            return RowAction(title: "Cancel Trash Request") { [weak self] in
                self?.run { [weak self] in try await self?.coordinator.cancelLibraryTrash(id: pending.id) }
            }
        }
        return RowAction(title: CargoTitleMenu.trash.title, isDestructive: true, isSeparatorBefore: true) { [weak self] in
            self?.runWithUndo(.libraryTrash(item.id)) {
                let plan = try await $0.prepareLibraryTrash(itemID: item.id)
                try await $0.confirmLibraryTrash(planID: plan.id)
            }
        }
    }

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await operation()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    func runWithUndo(
        _ action: CargoUndoAction, message: String? = nil,
        _ operation: @escaping @MainActor (CargoCoordinator) async throws -> Void
    ) {
        let remoteMode = coordinator.isRemoteClientMode
        let client = coordinator.remoteClientSession.client
        let putIOGeneration = coordinator.putIOConnectionGeneration
        coordinator.undoQueue.enqueue(action, message: message) { [weak coordinator] in
            guard let coordinator else { return }
            guard coordinator.isRemoteClientMode == remoteMode,
                  coordinator.remoteClientSession.client === client,
                  coordinator.putIOConnectionGeneration == putIOGeneration else {
                let alert = NSAlert()
                alert.messageText = "Action canceled"
                alert.informativeText = "The Cargo connection changed."
                alert.runModal()
                return
            }
            do {
                try await operation(coordinator)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    func confirm(_ message: String, detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Resize the detail from the dashboard pane. Keep its fitting size out of
/// the window's constraint system when metadata or artwork changes.
private final class CargoTitleCardHostView: NSView {
    var onCancel: () -> Void = {}

    override var acceptsFirstResponder: Bool { true }

    /// Escape goes back to the list.
    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        subviews.first?.frame = bounds
    }
}

// MARK: - Transfers

final class TransfersPageViewController: PageViewController {
    override var emptyState: EmptyState {
        EmptyState(.transfers)
    }

    override func listActions() -> [RowAction] {
        [
            RowAction(title: "Add Transfer…") { [weak self] in self?.addTransferFromPrompt() },
            RowAction(title: "Add Transfer from Clipboard") { [weak self] in self?.addTransferFromClipboard() },
            RowAction(title: "Clear Finished Transfers", isSeparatorBefore: true) { [weak self] in
                self?.run { try await self?.coordinator.cleanFinishedTransfers() }
            },
            RowAction(title: "Refresh", isSeparatorBefore: true) { [weak self] in
                guard let self else { return }
                Task { _ = await self.coordinator.runBackgroundCycle() }
            }
        ]
    }

    private lazy var clearFinishedButton = barButton("Clear Finished", action: #selector(clearFinished))

    override func accessoryView() -> NSView? { clearFinishedButton }

    override func refreshAccessories() {
        clearFinishedButton.isEnabled = coordinator.dashboardState.transfers.contains { [.completed, .seeding].contains($0.status) }
    }

    @objc private func clearFinished() {
        run { [weak self] in try await self?.coordinator.cleanFinishedTransfers() }
    }

    /// A transfer has no link to its local file. A finished download job with
    /// the same display title gives the exact file; otherwise the library
    /// entry gives the movie file or the show folder.
    private func localPath(for transfer: RemoteTransfer, displayName: String, state: CargoState) -> String? {
        if let job = state.localJobs.first(where: {
            $0.status == .completed && LibraryOrganizer.displayTitle(for: $0.name) == displayName
        }), let destination = job.destination {
            return destination
        }
        guard let root = coordinator.libraryRootURL(),
              let item = state.libraryItems.first(where: { CargoTitleMatch.matches($0.displayTitle, displayName) }) else {
            return nil
        }
        return root.appendingPathComponent(item.relativePath).path
    }

    override func sections() -> [ListSection] {
        let state = coordinator.dashboardState
        let rows = state.transfers.filter { !coordinator.undoQueue.hides(.transfer($0.id)) }.map { transfer -> ListRow in
            let isActive = transfer.status == .downloading || transfer.status == .waiting
            let displayName = LibraryOrganizer.displayTitle(for: transfer.name)
            let posterURL = transfer.posterURL.flatMap(URL.init(string:))
                ?? LibraryOrganizer.posterURL(for: transfer.name, library: state.libraryItems, metadata: state.metadata)
            let open = RowAction(title: CargoTitleMenu.open.title) { [weak self] in
                self?.openTransferTitle(transfer, displayName: displayName, posterURL: posterURL)
            }
            var actions = [open] + coordinator.playRowActions(libraryItem(for: transfer, displayName: displayName, state: state))
            if transfer.status == .failed {
                actions.append(RowAction(title: "Retry") { [weak self] in
                    self?.run { try await self?.coordinator.retryTransfer(id: transfer.id) }
                })
            }
            actions.append(RowAction(
                title: isActive ? "Cancel Transfer" : "Remove Transfer",
                isDestructive: true
            ) { [weak self] in
                self?.runWithUndo(.transfer(transfer.id)) { try await $0.cancelTransfer(id: transfer.id) }
            })
            actions.append(revealAction(localPath(for: transfer, displayName: displayName, state: state)))
            actions.append(copyAction("Copy Name", displayName))

            return ListRow(
                id: String(transfer.id),
                title: displayName,
                details: [
                    CargoTransferLine.putio(
                        progress: transfer.progress, sizeText: Formatters.bytes(transfer.sizeBytes), isActive: isActive
                    ) + " · \(isActive ? "Started" : "Transferred") \(Formatters.dateTime.string(from: transfer.updatedAt))"
                ] + [transfer.problem].compactMap { $0 },
                badge: transfer.status.badge,
                progress: isActive ? transfer.progress : nil,
                thumbnail: posterURL,
                primaryAction: open,
                menuActions: actions
            )
        }
        return [ListSection(rows: downloadJobRows(state: state) + rows)]
    }

    /// The jobs of the download sources (YouTube), beside the Put.io transfers. They look like a Put.io row:
    /// the status registry words and tones, the source first in the detail line, and Open. The text
    /// comes from CargoRemoteKit (`badge`, `transferLine`).
    private func downloadJobRows(state: CargoState) -> [ListRow] {
        state.youtubeJobs.map { job in
            let open = job.youtubeVideoID.map { videoID in
                RowAction(title: CargoTitleMenu.open.title) { [weak self] in self?.openYouTubePage(.video(videoID)) }
            }
            var menu: [RowAction] = [open].compactMap { $0 } + [copyAction("Copy Name", job.title)]
            if job.state == .failed, let videoID = job.youtubeVideoID {
                menu.insert(RowAction(title: "Retry") { [weak self] in
                    self?.run { try await self?.coordinator.getYouTube(videoID: videoID, title: job.title) }
                }, at: open == nil ? 0 : 1)
            }
            return ListRow(
                id: "job-\(job.id)",
                title: job.title,
                details: [job.transferLine],
                badge: job.badge,
                progress: job.state == .running ? job.progress : nil,
                thumbnail: job.youtubeVideoID.flatMap { URL(string: CargoVideoNaming.thumbnailURL(videoID: $0)) },
                isWideThumbnail: job.youtubeVideoID != nil,
                primaryAction: open,
                menuActions: menu
            )
        }
    }

    private func libraryItem(for transfer: RemoteTransfer, displayName: String, state: CargoState) -> LibraryItem? {
        let reference = CargoTitleReference(releaseName: transfer.name, displayName: displayName)
        let matches = state.libraryItems.filter { item in
            item.kind != .video && reference.matches(title: item.title, year: item.year, mediaType: item.kind == .movie ? .movie : .tv)
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func openTransferTitle(_ transfer: RemoteTransfer, displayName: String, posterURL: URL?) {
        let reference = CargoTitleReference(releaseName: transfer.name, displayName: displayName)
        let state = coordinator.dashboardState
        let item = libraryItem(for: transfer, displayName: displayName, state: state)
        let metadata = item.flatMap { state.metadata[$0.id] }
        openTitleCard(DiscoverTitle(
            id: "transfer-\(transfer.id)", title: item?.title ?? reference.title, year: item?.year ?? reference.year,
            kind: item?.kind == .show || reference.mediaType == .tv ? .series : .movie,
            posterURL: metadata?.posterURL ?? posterURL, overview: metadata?.overview, rating: metadata?.voteAverage,
            genres: [], networks: [], imdbID: metadata?.imdbID, externalURL: nil,
            searchQuery: reference.releaseQuery,
            imdbLiteKey: metadata.map { "tmdb:\($0.mediaType.rawValue):\($0.tmdbID)" },
            libraryItemID: item?.id, releaseReference: reference, context: transfer.status.badge.text
        ))
    }

    func addTransferFromClipboard() {
        guard let value = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.hasPrefix("magnet:") || value.hasPrefix("http") else {
            addTransferFromPrompt()
            return
        }
        run { [weak self] in try await self?.coordinator.addTransfer(url: value) }
    }

    func addTransferFromPrompt() {
        let alert = NSAlert()
        alert.messageText = "Add transfer to Put.io"
        alert.informativeText = "Magnet link or torrent / HTTP URL."
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "magnet:?xt=…"
        if let clip = NSPasteboard.general.string(forType: .string), clip.hasPrefix("magnet:") || clip.hasPrefix("http") {
            field.stringValue = clip
        }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let value = field.stringValue
        run { [weak self] in try await self?.coordinator.addTransfer(url: value) }
    }
}

// MARK: - Files

final class FilesPageViewController: PageViewController {
    private lazy var backButton = barButton("Back", action: #selector(goUpFolder))
    private let folderLabel = Theme.label(style: .caption, color: .secondaryLabelColor)

    override func leadingAccessoryView() -> NSView? {
        NSStackView(views: [backButton, folderLabel])
    }

    override func refreshAccessories() {
        let snapshot = coordinator.remoteClientSession.snapshot
        backButton.isHidden = !(snapshot?.canGoBackRemoteFolder ?? coordinator.canGoBackRemoteFolder)
        folderLabel.stringValue = snapshot?.remoteFolderName ?? coordinator.remoteFolderName
        refreshHeaderLayout()
    }

    @objc private func goUpFolder() {
        run { [weak self] in try await self?.coordinator.goBackRemoteFolder() }
    }

    override var emptyState: EmptyState {
        EmptyState(
            symbol: CargoEmptyState.make(.putioFolder).symbol, title: CargoEmptyState.make(.putioFolder).title,
            detail: coordinator.dashboardIsConnected ? nil : coordinator.dashboardPutIOStatus
        )
    }

    override func sections() -> [ListSection] {
        let state = coordinator.dashboardState
        let folders = state.remoteFiles.filter(\.isFolder).map { folder -> ListRow in
            let open = RowAction(title: "Open Folder") { [weak self] in
                self?.run { [weak self] in try await self?.coordinator.openRemoteFolder(remoteFolderID: folder.id) }
            }
            let line = CargoPutIOFileRowPresentation(kind: .folder, sizeBytes: 0)
            return ListRow(id: "folder-\(folder.id)", title: folder.name, details: [line.detail],
                           primaryAction: open, menuActions: [open])
        }
        let rows = state.remoteFiles.filter { $0.isMediaFile && !coordinator.undoQueue.hides(.putIOFile($0.id)) }.map { file -> ListRow in
            let job = state.localJobs
                .filter { $0.remoteFileID == file.id }
                .max { $0.updatedAt < $1.updatedAt }
            let deleted = state.deletedRemoteFileIDs.contains(file.id)

            let line = CargoPutIOFileRowPresentation(
                kind: .media, sizeBytes: file.sizeBytes, jobBadge: job?.status.badge, isDeleted: deleted
            )

            let syncTitle: String = switch job?.status {
            case nil: "Sync"
            case .failed: "Retry"
            case let status?: status.badge.text
            }
            let canSync = !deleted && (job == nil || job?.status == .failed)
            let sync = RowAction(title: syncTitle, isEnabled: canSync) { [weak self] in
                guard let self else { return }
                if coordinator.isRemoteClientMode {
                    self.run { try await self.coordinator.executeRemoteCommand(.enqueueLocalSync(remoteFileID: file.id)) }
                } else {
                    coordinator.enqueueLocalSync(remoteFileID: file.id)
                    Task { await self.coordinator.processLocalSync(remoteFileID: file.id) }
                }
            }
            let delete = RowAction(
                title: "Delete from Put.io",
                isDestructive: true,
                isEnabled: !deleted,
                isSeparatorBefore: true
            ) { [weak self] in
                self?.runWithUndo(.putIOFile(file.id)) { _ = try await $0.deleteRemoteFile(remoteFileID: file.id) }
            }
            let subtitles = RowAction(title: "Download Subtitles…", isEnabled: !deleted && !coordinator.isRemoteClientMode) { [weak self] in
                self?.chooseSubtitle(for: file)
            }
            let copyLink = RowAction(title: "Copy Download Link", isEnabled: !deleted && !coordinator.isRemoteClientMode) { [weak self] in
                self?.run {
                    guard let url = try await self?.coordinator.downloadURL(remoteFileID: file.id) else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }

            return ListRow(
                id: String(file.id),
                title: file.displayPath,
                details: [line.detail, job?.errorMessage].compactMap { $0 },
                badge: line.badge,
                progress: job.map { $0.status == .downloading ? $0.progress : nil } ?? nil,
                primaryAction: sync,
                menuActions: [
                    sync,
                    subtitles,
                    copyLink,
                    revealAction(job?.destination),
                    copyAction("Copy Name", file.name),
                    delete
                ]
            )
        }
        let archives = state.remoteFiles.filter { $0.isArchive && !coordinator.undoQueue.hides(.putIOFile($0.id)) }.map { archive -> ListRow in
            let requested = state.requestedExtractionFileIDs.contains(archive.id)
            let extract = RowAction(title: requested ? "Extracting…" : "Extract on Put.io", isEnabled: !requested) { [weak self] in
                self?.run { try await self?.coordinator.requestExtraction(remoteFileID: archive.id) }
            }
            let delete = RowAction(
                title: "Delete from Put.io",
                isDestructive: true,
                isSeparatorBefore: true
            ) { [weak self] in
                self?.runWithUndo(.putIOFile(archive.id)) { _ = try await $0.deleteRemoteFile(remoteFileID: archive.id) }
            }
            let line = CargoPutIOFileRowPresentation(kind: .archive, sizeBytes: archive.sizeBytes, extractionRequested: requested)
            return ListRow(
                id: "archive-\(archive.id)",
                title: archive.displayPath,
                details: [line.detail],
                badge: line.badge,
                primaryAction: extract,
                menuActions: [extract, copyAction("Copy Name", archive.name), delete]
            )
        }
        var sections = [ListSection(rows: folders + rows)]
        if !archives.isEmpty {
            sections.append(ListSection(title: "Archives (Put.io unpacks these server-side)", rows: archives))
        }
        return sections
    }

    private func chooseSubtitle(for file: RemoteFile) {
        run { [weak self] in
            guard let self else { return }
            let subtitles = try await coordinator.fetchSubtitles(remoteFileID: file.id)
            guard !subtitles.isEmpty else {
                let alert = NSAlert()
                alert.messageText = "No subtitles on Put.io"
                alert.informativeText = "Put.io has no subtitles for “\(file.name)”."
                alert.runModal()
                return
            }
            let alert = NSAlert()
            alert.messageText = "Download subtitle"
            alert.informativeText = "Saved as an .srt next to the local copy (or in the staging folder)."
            alert.addButton(withTitle: "Download")
            alert.addButton(withTitle: "Cancel")
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
            for subtitle in subtitles {
                popup.addItem(withTitle: "\(subtitle.language) · \(subtitle.name)\(subtitle.source.isEmpty ? "" : " (\(subtitle.source))")")
            }
            alert.accessoryView = popup
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let chosen = subtitles[max(0, popup.indexOfSelectedItem)]
            let url = try await coordinator.downloadSubtitle(chosen, remoteFileID: file.id)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

// MARK: - Inbox

final class InboxPageViewController: PageViewController {
    override func viewWillAppear() {
        super.viewWillAppear()
        coordinator.refreshInboxListing()
    }

    private struct InboxEntry {
        let sourceURL: URL
        let job: LocalSyncJob?
        var name: String { job?.name ?? sourceURL.lastPathComponent }
    }

    override var emptyState: EmptyState {
        EmptyState(.inbox, CargoEmptyContext(
            isRemote: coordinator.isRemoteClientMode, inboxFolder: coordinator.state.settings.stagingDirectoryName
        ))
    }

    private lazy var clearFailedButton = barButton("Clear Failed", action: #selector(clearFailed))

    override func accessoryView() -> NSView? { clearFailedButton }

    override func refreshAccessories() {
        clearFailedButton.isEnabled = coordinator.dashboardState.localJobs.contains { $0.status == .failed }
    }

    @objc private func clearFailed() {
        coordinator.clearFailedJobs()
    }

    override func listActions() -> [RowAction] {
        let inbox = coordinator.isRemoteClientMode ? nil : coordinator.libraryRootURL()?
            .appendingPathComponent(coordinator.state.settings.stagingDirectoryName, isDirectory: true)
        return [
            RowAction(title: "Open Inbox in Finder", isEnabled: inbox != nil) {
                guard let inbox else { return }
                NSWorkspace.shared.open(inbox)
            },
            RowAction(title: "Clear Failed", isEnabled: coordinator.dashboardState.localJobs.contains { $0.status == .failed }) { [weak self] in
                self?.coordinator.clearFailedJobs()
            },
            refreshAction()
        ]
    }

    override func sections() -> [ListSection] {
        let state = coordinator.dashboardState

        let downloading: [ListRow] = state.localJobs
            .filter { coordinator.isRemoteClientMode ? $0.status != .completed : [.queued, .downloading, .importing, .failed].contains($0.status) }
            .filter { !coordinator.undoQueue.hides(.inboxFile($0.id.uuidString)) }
            .map { jobRow($0, state: state) }

        if coordinator.isRemoteClientMode {
            // Files in the resident's Inbox with no job. The resident resolves the ID to the file.
            let otherFiles = (coordinator.remoteClientSession.snapshot?.inboxItems ?? [])
                .filter { $0.jobID == nil }
                .filter { !coordinator.undoQueue.hides(.inboxFile($0.id)) }
                .map { item -> ListRow in
                    let line = CargoInboxRowPresentation.waiting(
                        destination: nil, canOrganize: item.canOrganize, reason: nil, isTracked: false
                    )
                    let organize: RowAction? = item.canOrganize
                        ? RowAction(title: "Organize") { [weak self] in
                            self?.run { [weak self] in
                                guard let self else { return }
                                _ = try await coordinator.organizeInboxItemRouted(id: item.id)
                            }
                        }
                        : nil
                    let skip = RowAction(title: "Skip", isDestructive: true, isSeparatorBefore: true) { [weak self] in
                        self?.runWithUndo(.inboxFile(item.id)) { coordinator in
                            try await coordinator.skipInboxItemRouted(id: item.id)
                        }
                    }
                    var replace: RowAction?
                    if item.replaces != nil { replace = self.replaceAction(for: item, hidingKey: item.id) }
                    var details: [String] = line.lines
                    if let note = item.replaces?.line { details.append(note) }
                    details.append(item.name)
                    var menu: [RowAction] = []
                    if let replace { menu.append(replace) }
                    if let organize { menu.append(organize) }
                    menu.append(contentsOf: [copyAction("Copy Name", item.name), skip])
                    return ListRow(
                        id: "inbox-item-\(item.id)",
                        title: item.title,
                        details: details,
                        badge: line.badge,
                        primaryAction: replace ?? organize,
                        menuActions: menu
                    )
                }
            return [
                ListSection(title: "Resident downloads", rows: downloading),
                ListSection(title: otherFiles.isEmpty ? nil : "Other Files", rows: otherFiles)
            ]
        }

        let pendingByDestination = state.localJobs
            .filter { $0.status == .needsReview }
            .reduce(into: [String: LocalSyncJob]()) { result, job in
                if let destination = job.destination { result[destination] = job }
            }
        let inbox = coordinator.inboxListing
            .filter { !coordinator.undoQueue.hides(.inboxFile($0.path)) }
            .map { InboxEntry(sourceURL: $0, job: pendingByDestination[$0.path]) }
            .map { entry -> ListRow in
                let exists = FileManager.default.fileExists(atPath: entry.sourceURL.path)
                let preview = LibraryOrganizer.preview(
                    for: entry.name, settings: state.settings, existingShows: state.libraryItems
                )
                let destination = preview.relativePath.map { relative in
                    state.settings.libraryRootPath.map {
                        URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(relative).path
                    } ?? relative
                }

                let organize = RowAction(title: "Organize", isEnabled: exists && destination != nil) { [weak self] in
                    self?.organize(entry: entry)
                }
                var replacement: CargoInboxReplacement?
                var replace: RowAction?
                if exists, let match = coordinator.inboxReplacement(forFileNamed: entry.name) {
                    replacement = match.replacement
                    replace = RowAction(title: "Replace") { [weak self] in
                        self?.runWithUndo(.inboxFile(entry.sourceURL.path), message: Self.replaceMessage(entry.name)) { coordinator in
                            _ = try await coordinator.replaceInboxFile(at: entry.sourceURL, jobID: entry.job?.id)
                        }
                    }
                }
                let line = CargoInboxRowPresentation.waiting(
                    destination: destination, libraryRoot: state.settings.libraryRootPath,
                    canOrganize: destination != nil, reason: preview.explanation,
                    isTracked: entry.job != nil, exists: exists
                )
                var localDetails: [String] = line.lines
                if let replacement { localDetails.append(replacement.line) }
                var localMenu: [RowAction] = []
                if let replace { localMenu.append(replace) }
                return ListRow(
                    id: entry.sourceURL.path,
                    title: LibraryOrganizer.displayTitle(for: entry.name),
                    details: localDetails,
                    badge: line.badge,
                    thumbnail: LibraryOrganizer.posterURL(
                        for: entry.name,
                        library: state.libraryItems,
                        metadata: state.metadata
                    ),
                    primaryAction: replace ?? organize,
                    menuActions: localMenu + [
                        organize,
                        revealAction(entry.sourceURL.path),
                        copyAction("Copy Path", entry.sourceURL.path),
                        RowAction(
                            title: "Skip",
                            isDestructive: true,
                            isEnabled: exists,
                            isSeparatorBefore: true
                        ) { [weak self] in
                            self?.runWithUndo(.inboxFile(entry.sourceURL.path)) { coordinator in
                                if let job = entry.job {
                                    try await coordinator.skipInboxJobRouted(jobID: job.id)
                                } else {
                                    try coordinator.skipInboxFile(at: entry.sourceURL)
                                }
                            }
                        }
                    ]
                )
            }

        let organized = state.localJobs
            .filter { $0.status == .completed }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(10)
            .map { job in
                let displayName = LibraryOrganizer.displayTitle(for: job.name)
                let line = CargoInboxRowPresentation.organized(destination: job.destination, libraryRoot: state.settings.libraryRootPath)
                return ListRow(
                    id: "organized-\(job.id.uuidString)",
                    title: displayName,
                    details: line.lines,
                    badge: line.badge,
                    thumbnail: job.posterURL.flatMap(URL.init(string:))
                        ?? LibraryOrganizer.posterURL(for: job.name, library: state.libraryItems, metadata: state.metadata),
                    menuActions: [revealAction(job.destination), copyAction("Copy Name", displayName)]
                )
            }

        return [
            ListSection(title: "Downloading to \(state.settings.stagingDirectoryName)", rows: downloading),
            ListSection(title: inbox.isEmpty ? nil : "Waiting for organization", rows: inbox),
            ListSection(title: "Recently organized", rows: Array(organized))
        ]
    }

    private func jobRow(_ job: LocalSyncJob, state: CargoState) -> ListRow {
        let displayName = LibraryOrganizer.displayTitle(for: job.name)
        // Only a remote client lists waiting jobs here. The resident skips the file.
        let skip: [RowAction] = job.status == .needsReview ? [
            RowAction(title: "Skip", isDestructive: true, isSeparatorBefore: true) { [weak self] in
                self?.runWithUndo(.inboxFile(job.id.uuidString)) { coordinator in
                    try await coordinator.skipInboxJobRouted(jobID: job.id)
                }
            }
        ] : []
        let organize: RowAction? = coordinator.isRemoteClientMode && job.status == .needsReview
            ? RowAction(title: "Organize") { [weak self] in
                self?.run { [weak self] in
                    guard let self else { return }
                    _ = try await coordinator.organizeLocalJobRouted(jobID: job.id)
                }
            }
            : nil
        let line = CargoInboxRowPresentation.job(
            destination: job.destination, libraryRoot: state.settings.libraryRootPath,
            errorMessage: job.errorMessage, badge: job.status.badge
        )
        var replaceItem: CargoRemoteInboxItem?
        if coordinator.isRemoteClientMode, job.status == .needsReview {
            replaceItem = coordinator.remoteClientSession.snapshot?.inboxItems?.first(where: {
                $0.jobID == job.id && $0.replaces != nil
            })
        }
        var replace: RowAction?
        if let replaceItem { replace = replaceAction(for: replaceItem, hidingKey: job.id.uuidString) }
        var jobDetails: [String] = line.lines
        if let note = replaceItem?.replaces?.line { jobDetails.append(note) }
        if let error = line.error { jobDetails.append(error) }
        var jobMenu: [RowAction] = []
        if let replace { jobMenu.append(replace) }
        if let organize { jobMenu.append(organize) }
        jobMenu.append(copyAction("Copy Name", displayName))
        jobMenu.append(revealAction(job.destination))
        jobMenu.append(contentsOf: skip)
        var jobThumbnail: URL? = job.posterURL.flatMap(URL.init(string:))
        if jobThumbnail == nil {
            jobThumbnail = LibraryOrganizer.posterURL(for: job.name, library: state.libraryItems, metadata: state.metadata)
        }
        return ListRow(
            id: job.id.uuidString,
            title: displayName,
            details: jobDetails,
            badge: line.badge,
            progress: job.status == .downloading ? job.progress : nil,
            thumbnail: jobThumbnail,
            primaryAction: replace ?? organize,
            menuActions: jobMenu
        )
    }

    /// The undo toast of Replace names the file, as the Skip toast names none.
    private static func replaceMessage(_ name: String) -> String {
        "Replacing \(LibraryOrganizer.displayTitle(for: name))…"
    }

    /// Replace for a file of the resident's Inbox that a remote client lists. It waits the undo delay, then
    /// the resident puts the old file in the macOS Trash and organizes this one.
    private func replaceAction(for item: CargoRemoteInboxItem, hidingKey: String) -> RowAction {
        RowAction(title: "Replace") { [weak self] in
            self?.runWithUndo(.inboxFile(hidingKey), message: Self.replaceMessage(item.name)) { coordinator in
                _ = try await coordinator.replaceInboxItemRouted(id: item.id)
            }
        }
    }

    private func organize(entry: InboxEntry) {
        run { [weak self] in
            guard let self else { return }
            if let job = entry.job {
                try await coordinator.organizeLocalJobRouted(jobID: job.id)
            } else {
                try await coordinator.organizeInboxFileRouted(at: entry.sourceURL)
            }
        }
    }
}

// MARK: - Watchlist

final class WatchlistPageViewController: PageViewController {
    private enum ViewMode: Int {
        case list, posters
    }

    private var viewMode = ViewMode.posters
    private var posterGridController: PosterGridViewController?
    private var searchQuery = ""

    private lazy var clearSearchButton: NSButton = {
        let button = NSButton(image: Theme.symbol("xmark.circle.fill", pointSize: 15, weight: .medium) ?? NSImage(), target: self, action: #selector(clearSearch))
        button.isBordered = false
        button.toolTip = "Clear search"
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }()

    private lazy var viewModeControl: NSSegmentedControl = viewModeToggle(selected: viewMode.rawValue, action: #selector(viewModeChanged(_:)))

    /// The sorts and the tabs come from `CargoWatchlistSort` and `CargoWatchlistFilter`, as on the iPhone.
    private static let sortKey = "cargo.watchlist.sort"
    private static let filterKey = "cargo.watchlist.filter"

    private var sort = CargoWatchlistSort(rawValue: UserDefaults.standard.string(forKey: WatchlistPageViewController.sortKey) ?? "") ?? .added {
        didSet {
            UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey)
            reload()
        }
    }

    private enum Scope: Int {
        case toWatch, watched, notInterested
    }

    private var scope = Scope.toWatch {
        didSet {
            reload()
        }
    }

    private var filter = CargoWatchlistFilter(rawValue: UserDefaults.standard.string(forKey: WatchlistPageViewController.filterKey) ?? "") ?? .all {
        didSet {
            UserDefaults.standard.set(filter.rawValue, forKey: Self.filterKey)
            reload()
        }
    }

    override func leadingAccessoryView() -> NSView? {
        let scopeControl = modernFilterSegments(labels: ["To Watch", "Watched", "Not Interested"], action: #selector(scopeChanged(_:)))
        scopeControl.selectedSegment = scope.rawValue
        let control = modernFilterSegments(labels: CargoWatchlistFilter.allCases.map(\.title), action: #selector(filterChanged(_:)))
        control.selectedSegment = CargoWatchlistFilter.allCases.firstIndex(of: filter) ?? 0
        statusFilterControl = control
        control.isHidden = scope != .toWatch
        let stack = NSStackView(views: [clearSearchButton, scopeControl, control])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        clearSearchButton.isHidden = searchQuery.isEmpty
        return stack
    }

    override func accessoryView() -> NSView? {
        let stack = NSStackView(views: [viewModeControl, sortPopup()])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        return stack
    }

    override func refreshAccessories() {
        viewModeControl.selectedSegment = viewMode.rawValue
        clearSearchButton.isHidden = searchQuery.isEmpty
        statusFilterControl?.isHidden = scope != .toWatch
    }

    @objc private func clearSearch() {
        searchQuery = ""
        reload()
    }

    private weak var statusFilterControl: NSSegmentedControl?

    @objc private func scopeChanged(_ sender: NSSegmentedControl) {
        scope = Scope(rawValue: sender.selectedSegment) ?? .toWatch
    }

    func focusSearchResult(id: String) {
        guard let item = coordinator.dashboardState.imdbWatchlistItems.first(where: { $0.id == id }) else { return }
        if filter != .all { filter = .all }
        searchQuery = item.title
        reload()
    }

    func openSearchResult(id: String) {
        let state = coordinator.dashboardState
        if let saved = state.imdbLiteBookmarks.first(where: { $0.id == id }) {
            openTitleCard(DiscoverTitle(hit: saved.title))
        } else if let item = state.imdbWatchlistItems.first(where: { $0.id == id }) {
            openWatchlistTitle(item)
        }
    }

    private func openWatchlistTitle(_ item: IMDbWatchlistItem) {
        let state = coordinator.dashboardState
        let metadata = state.metadata[item.id]
        let type = item.titleType?.lowercased() ?? ""
        openTitleCard(DiscoverTitle(
            id: item.id, title: item.title, year: item.year,
            kind: metadata?.mediaType == .tv || type.contains("series") || type.contains("tv") ? .series : .movie,
            posterURL: metadata?.posterURL, overview: metadata?.overview, rating: metadata?.voteAverage,
            genres: [], networks: [], imdbID: item.id, externalURL: nil,
            searchQuery: item.year.map { "\(item.title) \($0)" } ?? item.title,
            libraryItemID: state.libraryItem(matching: item)?.id
        ))
    }

    @objc private func filterChanged(_ sender: NSSegmentedControl) {
        let cases = CargoWatchlistFilter.allCases
        filter = cases.indices.contains(sender.selectedSegment) ? cases[sender.selectedSegment] : .all
    }

    private func sortPopup() -> NSPopUpButton {
        sortPullDown(
            options: CargoWatchlistSort.allCases.map { ($0.rawValue, $0.title) },
            current: { [weak self] in self?.sort.rawValue ?? "" },
            onPick: { [weak self] raw in if let next = CargoWatchlistSort(rawValue: raw) { self?.sort = next } }
        )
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
        // The service report fills the service filter and badges. It reads the cache, so this costs few TMDB calls.
        Task { [coordinator] in _ = try? await coordinator.refreshWatchlistServices() }
    }

    override func reload() {
        guard let posterGridController else {
            super.reload()
            return
        }

        let showingGrid = viewMode == .posters
        list.emptyState = emptyState
        posterGridController.emptyState = emptyState
        if showingGrid {
            posterGridController.apply(posterRows())
        } else {
            list.apply(sections())
        }
        refreshAccessories()
        updateWatchlistPresentation()
    }

    private func posterRows() -> [ListRow] {
        sections().flatMap(\.rows)
    }

    override func titleCardVisibilityChanged() {
        super.titleCardVisibilityChanged()
        updateWatchlistPresentation()
    }

    private func updateWatchlistPresentation() {
        guard let posterGridController else { return }
        let showingGrid = viewMode == .posters && !showsTitleCard
        setHidden(showingGrid || showsTitleCard, for: list.view)
        setHidden(!showingGrid, for: posterGridController.view)
    }

    private func setHidden(_ hidden: Bool, for view: NSView) {
        guard view.isHidden != hidden else { return }
        view.isHidden = hidden
    }

    @objc private func viewModeChanged(_ sender: NSSegmentedControl) {
        viewMode = ViewMode(rawValue: sender.selectedSegment) ?? .list
        reload()
    }

    /// Where a saved title stands against mz's services. Nil until the service report has run.
    private func serviceStatus(of bookmark: CargoIMDbLiteBookmark) -> CargoWatchlistServiceStatus? {
        coordinator.watchlistServiceReport?.statuses[bookmark.id]
    }

    private func sorted(_ items: [IMDbWatchlistItem], state: CargoState) -> [IMDbWatchlistItem] {
        sort.ordered(
            items, added: { $0.addedAt }, year: { $0.year }, title: { $0.title }, progress: { self.progress(for: $0, state: state) }
        )
    }

    /// The progress of a title saved in Cargo, from its title state.
    private func savedProgress(_ bookmark: CargoIMDbLiteBookmark) -> CargoWatchlistProgress {
        CargoWatchlistProgress.saved(
            isInLibrary: bookmark.title.libraryItemID != nil,
            stage: coordinator.titleState(for: bookmark.title.personalTitle)?.stage
        )
    }

    override var subtitle: String {
        let state = coordinator.dashboardState
        let shownSaved = state.imdbLiteBookmarks.filter { coordinator.isVisibleOnWatchlist($0.title.personalTitle) }
        let shownImported = state.imdbWatchlistItems.filter {
            coordinator.isVisibleOnWatchlist($0.personalTitle(metadata: state.metadata[$0.id]))
        }
        let savedCount = shownSaved.count
        guard savedCount > 0 || !shownImported.isEmpty else { return coordinator.dashboardWatchlistStatus }
        var parts: [String] = []
        if savedCount > 0 {
            parts.append("\(savedCount) saved in Cargo")
        }
        let counts = shownImported.reduce(into: [CargoWatchlistProgress: Int]()) { counts, item in
            counts[progress(for: item, state: state), default: 0] += 1
        }
        parts.append(contentsOf: CargoWatchlistProgress.journey.reversed().compactMap { key -> String? in
            guard let count = counts[key], count > 0 else { return nil }
            return "\(count) \(key.badge.text.lowercased())"
        })
        return parts.joined(separator: " · ")
    }

    override var emptyState: EmptyState {
        switch scope {
        case .watched:
            EmptyState(.watched)
        case .notInterested:
            EmptyState(.notInterested)
        case .toWatch:
            EmptyState(.watchlist)
        }
    }

    override func listActions() -> [RowAction] {
        [
            RowAction(title: "Import from Link…") { [weak self] in
                guard let self else { return }
                CargoListImportSheet.present(from: self.view.window, coordinator: self.coordinator)
            },
            RowAction(title: "Refresh Watchlist") { [weak self] in
                guard let self else { return }
                Task { _ = await self.coordinator.refreshIMDbWatchlist() }
            },
            RowAction(title: "Open Watchlist on IMDb") { [weak self] in
                guard let self, let url = URL(string: coordinator.state.settings.imdbWatchlistURL) else { return }
                NSWorkspace.shared.open(url)
            }
        ]
    }

    override func sections() -> [ListSection] {
        let state = coordinator.dashboardState
        if scope == .watched { return [ListSection(rows: personalRows(state: state, notInterested: false))] }
        if scope == .notInterested { return [ListSection(rows: personalRows(state: state, notInterested: true))] }
        var result: [ListSection] = []

        let visibleSaved = sortedSaved(
            state.imdbLiteBookmarks.filter { bookmark in
                if state.personalCatalog.isWatched(bookmark.title.personalTitle) { return false }
                if !coordinator.isVisibleOnWatchlist(bookmark.title.personalTitle) { return false }
                if coordinator.undoQueue.hides(.leaveToWatch(bookmark.title.personalTitle.listKey)) { return false }
                let matchesSearch = searchQuery.isEmpty || Self.matchesSearch(searchQuery, bookmark: bookmark)
                return matchesSearch && filter.matches(savedProgress(bookmark), service: serviceStatus(of: bookmark))
            }
        )
        if !visibleSaved.isEmpty {
            let savedRows = visibleSaved.map { bookmark -> ListRow in
                let hit = bookmark.title
                let chillQuery = hit.year.map { "\(hit.title) \($0)" } ?? hit.title
                let get = RowAction(title: CargoTitleMenu.search.title) { [weak self] in
                    self?.coordinator.requestChillSearch(query: chillQuery)
                }
                let open = RowAction(title: CargoTitleMenu.open.title) { [weak self] in
                    self?.openTitleCard(DiscoverTitle(hit: hit))
                }
                let libraryItem = state.libraryItems.first { $0.id == hit.libraryItemID }
                var menu = coordinator.titleMenu(
                    for: hit.personalTitle, hit: hit, libraryItemID: libraryItem?.id,
                    supplied: [.open: [open], .get: [get], .play: coordinator.playRowActions(libraryItem)]
                )
                if let libraryItem, let root = coordinator.libraryRootURL() {
                    menu.append(RowAction(title: "Reveal in Library") {
                        NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(libraryItem.relativePath)])
                    })
                }
                let savedDetail = CargoTitleLine.metadata(
                    noun: hit.mediaType.noun, year: nil,
                    extras: ["Saved \(CargoTitleLine.date(bookmark.savedAt))", serviceStatus(of: bookmark).map(\.badge)]
                )
                return ListRow(
                    id: "saved-\(bookmark.id)",
                    title: hit.year.map { "\(hit.title) (\($0))" } ?? hit.title,
                    details: [savedDetail],
                    badge: savedProgress(bookmark).rowBadge,
                    thumbnail: hit.posterURL.flatMap(URL.init(string:)),
                    marks: coordinator.titleMarks(for: hit.personalTitle, inLibrary: hit.libraryItemID != nil),
                    primaryAction: open,
                    menuActions: menu
                )
            }
            result.append(ListSection(title: "Saved Titles", rows: savedRows))
        }

        let visible = state.imdbWatchlistItems.filter { item in
            let personal = item.personalTitle(metadata: state.metadata[item.id])
            if state.personalCatalog.isWatched(personal) { return false }
            if !coordinator.isVisibleOnWatchlist(personal) { return false }
            if coordinator.undoQueue.hides(.leaveToWatch(personal.listKey)) { return false }
            let matchesSearch = searchQuery.isEmpty || Self.matchesSearch(searchQuery, item: item)
            return matchesSearch && filter.matches(progress(for: item, state: state), service: nil)
        }
        let index = CargoWatchlistIndex(state)
        let rows = sorted(visible, state: state).map { item -> ListRow in
            let chillQuery = item.year.map { "\(item.title) \($0)" } ?? item.title
            let search = RowAction(title: CargoTitleMenu.search.title) {
                self.coordinator.requestChillSearch(query: chillQuery)
            }
            let meta = state.metadata[item.id]
            let open = RowAction(title: CargoTitleMenu.open.title) { [weak self] in self?.openWatchlistTitle(item) }
            let personal = item.personalTitle(metadata: meta)
            let library = index.libraryItem(matching: item)
            var menu = coordinator.titleMenu(
                for: personal, libraryItemID: library?.id,
                supplied: [.open: [open], .get: [search], .play: coordinator.playRowActions(library)]
            )
            if let library, let root = coordinator.libraryRootURL() {
                menu.append(RowAction(title: "Reveal in Library") {
                    NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(library.relativePath)])
                })
            }
            return ListRow(
                id: item.id,
                title: item.title,
                details: [CargoWatchlistRowLine.imported(
                    year: item.year, titleType: item.titleType, addedAt: item.addedAt, imdbID: item.id
                )],
                badge: progress(for: item, state: state).rowBadge,
                thumbnail: meta?.posterURL,
                marks: coordinator.titleMarks(for: personal, inLibrary: library != nil),
                primaryAction: open,
                menuActions: menu
            )
        }
        if !rows.isEmpty || result.isEmpty {
            result.append(ListSection(title: visibleSaved.isEmpty ? nil : "Imported IMDb Watchlist", rows: rows))
        }
        return result
    }

    /// The Watched list and the Not Interested list. Both read the personal catalog and use the one title menu.
    private func personalRows(state: CargoState, notInterested: Bool) -> [ListRow] {
        let source = notInterested ? state.personalCatalog.notInterestedTitles : state.personalCatalog.watchedTitles
        var entries = source.filter {
            !coordinator.undoQueue.hides(.leaveWatched($0.title.listKey))
                && (searchQuery.isEmpty || $0.title.title.localizedCaseInsensitiveContains(searchQuery))
        }
        // The Watched and Not Interested lists have no pipeline, so Status sorts by title.
        entries = sort.ordered(
            entries, added: { notInterested ? ($0.notInterestedAt ?? $0.updatedAt) : $0.updatedAt },
            year: { $0.title.year }, title: { $0.title.title }, progress: { _ in .wanted }
        )
        return entries.map { entry in
            let title = entry.title
            let poster = (title.posterURL ?? state.knownPoster(for: title)).flatMap(URL.init(string:))
            let query = title.year.map { "\(title.title) \($0)" } ?? title.title
            let open = RowAction(title: CargoTitleMenu.open.title) { [weak self] in
                self?.openTitleCard(DiscoverTitle(
                    id: title.key ?? title.title, title: title.title, year: title.year,
                    kind: title.mediaType == .tv ? .series : .movie, posterURL: poster, overview: nil, rating: nil,
                    genres: [], networks: [], imdbID: title.imdbID, externalURL: nil,
                    searchQuery: query, imdbLiteKey: title.key
                ))
            }
            let get = RowAction(title: CargoTitleMenu.search.title) { [weak self] in
                self?.coordinator.requestChillSearch(query: query)
            }
            let date = notInterested ? (entry.notInterestedAt ?? entry.updatedAt) : entry.updatedAt
            return ListRow(
                id: "\(notInterested ? "not-interested" : "watched")-\(title.key ?? title.title)",
                title: title.displayTitle,
                details: [CargoTitleLine.metadata(
                    noun: title.mediaType.noun, year: nil,
                    extras: [notInterested ? "Not Interested \(CargoTitleLine.date(date))" : CargoTitleLine.watched(at: date)]
                )],
                thumbnail: poster,
                marks: [notInterested ? .notInterested : .watched],
                primaryAction: open,
                menuActions: coordinator.titleMenu(for: title, supplied: [.open: [open], .get: [get]])
            )
        }
    }

    private func sortedSaved(_ bookmarks: [CargoIMDbLiteBookmark]) -> [CargoIMDbLiteBookmark] {
        sort.ordered(
            bookmarks, added: { $0.savedAt }, year: { $0.title.year }, title: { $0.title.title },
            progress: { self.savedProgress($0) }
        )
    }

    private static func matchesSearch(_ query: String, bookmark: CargoIMDbLiteBookmark) -> Bool {
        let hit = bookmark.title
        let haystack = normalize([hit.title, hit.imdbID ?? "", hit.year.map(String.init) ?? ""].joined(separator: " "))
        return normalize(query).split(separator: " ").allSatisfy { haystack.contains($0) }
    }

    private func progress(for item: IMDbWatchlistItem, state: CargoState) -> CargoWatchlistProgress {
        coordinator.dashboardWatchlistProgress(for: item, state: state)
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .split(separator: " ")
            .joined(separator: " ")
    }

    private static func matchesSearch(_ query: String, item: IMDbWatchlistItem) -> Bool {
        let haystack = normalize([item.title, item.id, item.year.map(String.init) ?? ""].joined(separator: " "))
        return normalize(query).split(separator: " ").allSatisfy { haystack.contains($0) }
    }
}

// MARK: - Library

final class LibraryPageViewController: PageViewController {
    private enum ViewMode: Int {
        case list, posters
    }

    private var viewMode = ViewMode.posters
    private var posterGridController: PosterGridViewController?
    private var searchQuery = ""

    private lazy var clearSearchButton: NSButton = {
        let button = NSButton(image: Theme.symbol("xmark.circle.fill", pointSize: 15, weight: .medium) ?? NSImage(), target: self, action: #selector(clearSearch))
        button.isBordered = false
        button.toolTip = "Clear search"
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }()

    private lazy var viewModeControl: NSSegmentedControl = viewModeToggle(selected: viewMode.rawValue, action: #selector(viewModeChanged(_:)))

    enum Sort: String, CaseIterable {
        case added, title, size
        var label: String {
            switch self {
            case .added: "Recently Added"
            case .title: "Title"
            case .size: "Size"
            }
        }
        static let defaultsKey = "cargo.library.sort"
    }

    private var sort: Sort = Sort(rawValue: UserDefaults.standard.string(forKey: Sort.defaultsKey) ?? "") ?? .added {
        didSet {
            UserDefaults.standard.set(sort.rawValue, forKey: Sort.defaultsKey)
            reload()
        }
    }

    /// The tabs above the list. Unmatched is a Show Only check of the filter menu (`CargoLibraryCheck`).
    enum Tab: Int, CaseIterable {
        case movies, shows
        var label: String {
            switch self {
            case .movies: "Movies"
            case .shows: "TV Shows"
            }
        }
        /// The old key stored an index that included the removed tabs. The new key stores the name, so an old or
        /// unknown value, such as "all" or "unmatched", falls back to Movies.
        static let defaultsKey = "cargo.library.tabName"
        var storedName: String {
            switch self {
            case .movies: "movies"
            case .shows: "shows"
            }
        }
        static func stored(_ name: String?) -> Tab {
            allCases.first { $0.storedName == name } ?? .movies
        }
    }

    private var tab: Tab = Tab.stored(UserDefaults.standard.string(forKey: Tab.defaultsKey)) {
        didSet {
            UserDefaults.standard.set(tab.storedName, forKey: Tab.defaultsKey)
            reload()
        }
    }

    /// The shelf picked in the tab control. Nil while a built-in tab is selected.
    private var selectedShelfID: String? = UserDefaults.standard.string(forKey: "cargo.library.shelf") {
        didSet {
            UserDefaults.standard.set(selectedShelfID, forKey: "cargo.library.shelf")
            if oldValue != selectedShelfID, selectedVideoChannel != nil {
                selectedVideoChannel = nil
                return
            }
            reload()
        }
    }
    private var pillButtons: [CargoShelfPillButton] = []
    private var pillSignature: [String] = []

    override var headerHorizontalSpacing: CGFloat { 8 }

    /// The sort of a video shelf (cargo#346): Newest, Oldest, Unwatched, Longest.
    private var videoSort = CargoVideoShelfSort(stored: UserDefaults.standard.string(forKey: "cargo.library.videoSort")) {
        didSet {
            UserDefaults.standard.set(videoSort.rawValue, forKey: "cargo.library.videoSort")
            reload()
        }
    }

    /// The channel picked in the channel outline of a video shelf. Nil shows the whole shelf.
    private var selectedVideoChannel: String? {
        didSet { reload() }
    }
    private lazy var channelControl: NSPopUpButton = {
        let control = NSPopUpButton(frame: .zero, pullsDown: false)
        control.controlSize = .regular
        control.target = self
        control.action = #selector(videoChannelChanged(_:))
        control.toolTip = "Channel"
        control.setAccessibilityLabel("Channel")
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }()
    private var channelControlSignature: [String] = []

    private var libraryShelves: [CargoShelf] { coordinator.dashboardState.settings.shelves }

    /// Hide Watched and the Show Only check, the same filter menu as the iPhone (`CargoLibraryFilter`).
    private var libraryFilter = CargoLibraryFilter(
        hideWatched: UserDefaults.standard.bool(forKey: "cargo.library.hideWatched"),
        check: UserDefaults.standard.string(forKey: "cargo.library.check").flatMap(CargoLibraryCheck.init(rawValue:)),
        list: UserDefaults.standard.string(forKey: "cargo.library.filmList").flatMap(CargoFilmList.init(rawValue:))
    ) {
        didSet {
            UserDefaults.standard.set(libraryFilter.hideWatched, forKey: "cargo.library.hideWatched")
            UserDefaults.standard.set(libraryFilter.check?.rawValue, forKey: "cargo.library.check")
            UserDefaults.standard.set(libraryFilter.list?.rawValue, forKey: "cargo.library.filmList")
            reload()
        }
    }

    private lazy var filterButton = LibraryFilterPullDownButton(
        current: { [weak self] in self?.libraryFilter ?? CargoLibraryFilter() },
        lists: { [weak self] in self?.coordinator.filmLists.map(\.list) ?? [] },
        onChange: { [weak self] in self?.libraryFilter = $0 }
    )

    /// The shelf pills list Movies, TV Shows, then each custom shelf.
    private func shelfMenuEntries() -> [(key: String, title: String, symbol: String)] {
        var entries: [(String, String, String)] = [
            ("movies", Tab.movies.label, CargoShelf.moviesSymbol), ("shows", Tab.shows.label, CargoShelf.tvSymbol)
        ]
        entries += libraryShelves.map { ("shelf:" + $0.id, $0.name, $0.displaySymbol) }
        return entries
    }

    private var selectedKey: String {
        if let id = selectedShelfID { return "shelf:" + id }
        return tab.storedName
    }

    private func rebuildShelfPillsIfNeeded(updateHeader: Bool) {
        let entries = shelfMenuEntries()
        let signature = entries.map { $0.key + "|" + $0.title + "|" + $0.symbol }
        guard signature != pillSignature else { return }
        pillSignature = signature
        pillButtons = entries.map { entry in
            let pill = CargoShelfPillButton(
                key: entry.key, title: entry.title, symbolName: entry.symbol,
                target: self, action: #selector(shelfPillClicked(_:))
            )
            pill.isSelected = entry.key == selectedKey
            return pill
        }
        if updateHeader {
            updateHeaderAccessories([clearSearchButton] + pillButtons + [trailingControls], trailing: trailingControls)
        }
    }

    private func syncShelfPills() {
        // A removed shelf falls back to Movies.
        if let id = selectedShelfID, !libraryShelves.contains(where: { $0.id == id }) { selectedShelfID = nil }
        rebuildShelfPillsIfNeeded(updateHeader: true)
        clearSearchButton.isHidden = searchQuery.isEmpty
        for pill in pillButtons {
            pill.isSelected = pill.key == selectedKey
        }
    }

    override func headerAccessories() -> [NSView]? {
        rebuildShelfPillsIfNeeded(updateHeader: false)
        clearSearchButton.isHidden = searchQuery.isEmpty
        return [clearSearchButton] + pillButtons + [trailingControls]
    }

    @objc private func clearSearch() {
        searchQuery = ""
        reload()
    }

    func focusSearchResult(id: String) {
        guard let item = coordinator.dashboardState.libraryItems.first(where: { $0.id == id }) else { return }
        if let shelfID = item.shelfID {
            if selectedShelfID != shelfID { selectedShelfID = shelfID }
        } else {
            if selectedShelfID != nil { selectedShelfID = nil }
            let wanted: Tab = item.kind == .movie ? .movies : .shows
            if tab != wanted { tab = wanted }
        }
        searchQuery = item.title
        reload()
    }

    func openSearchResult(id: String) {
        guard let item = coordinator.dashboardState.libraryItems.first(where: { $0.id == id }) else { return }
        closeTitleCard()
        showDetail(for: item, metadata: coordinator.dashboardState.metadata[item.id])
    }

    @objc private func shelfPillClicked(_ sender: CargoShelfPillButton) {
        let key = sender.key
        if key.hasPrefix("shelf:") {
            selectedShelfID = String(key.dropFirst("shelf:".count))
        } else {
            let wasShelf = selectedShelfID != nil
            tab = Tab.stored(key)
            if wasShelf { selectedShelfID = nil }
        }
    }

    /// The channel outline of a video shelf: All Channels, then each channel with its count, newest upload
    /// first. It shows only on a video shelf with more than one channel.
    private func syncChannelControl() {
        let channels = selectedShelfVideos.map { videos in
            CargoVideoShelfLayout.channels(videos, video: coordinator.videoShelfDescriber())
        } ?? []
        if let channel = selectedVideoChannel, !channels.contains(where: { $0.name == channel }) {
            selectedVideoChannel = nil
            return
        }
        channelControl.isHidden = channels.count < 2
        let signature = channels.map { "\($0.name)|\($0.count)" }
        if signature != channelControlSignature {
            channelControlSignature = signature
            channelControl.removeAllItems()
            channelControl.addItem(withTitle: "All Channels")
            channelControl.lastItem?.representedObject = nil
            if !channels.isEmpty { channelControl.menu?.addItem(.separator()) }
            for channel in channels {
                channelControl.addItem(withTitle: "\(channel.name) (\(channel.count))")
                channelControl.lastItem?.representedObject = channel.name
            }
        }
        let index = channelControl.menu?.items.firstIndex { ($0.representedObject as? String) == selectedVideoChannel } ?? 0
        channelControl.selectItem(at: selectedVideoChannel == nil ? 0 : index)
    }

    @objc private func videoChannelChanged(_ sender: NSPopUpButton) {
        selectedVideoChannel = sender.selectedItem?.representedObject as? String
    }

    /// The YouTube channel ID of the channel on screen, from the sidecar of one of its videos.
    private var selectedVideoChannelID: String? {
        guard let channel = selectedVideoChannel else { return nil }
        return selectedShelfVideos?.first { $0.channel == channel && $0.channelID != nil }?.channelID
    }

    /// The sections of a video shelf from `CargoVideoShelfLayout` (cargo#346). The list shows the rows; a channel
    /// row with more videos than it shows ends in a See All row that opens the channel. The poster grid has no
    /// headers, so it shows one grid. A picked channel shows only its videos.
    private func videoShelfSections(_ videos: [LibraryItem], row: (LibraryItem) -> ListRow) -> [ListSection] {
        guard !videos.isEmpty else { return [] }
        let describe = coordinator.videoShelfDescriber()
        func decorated(_ item: LibraryItem, in sectionID: String? = nil) -> ListRow {
            var line = row(item)
            let video = describe(item)
            if video.isWatched {
                line.titleColor = .secondaryLabelColor
                if !line.marks.contains(.watched) { line.marks.append(.watched) }
            }
            if video.isStarted { line.progress = video.progress }
            return sectionID.map { line.withID($0 + "/" + line.id) } ?? line
        }
        if let channel = selectedVideoChannel {
            let items = CargoVideoShelfLayout.videos(videos, inChannel: channel, sort: videoSort, video: describe)
            let title = "\(channel) · \(CargoVideoShelfLayout.countText(videos.filter { $0.channel == channel }.count))"
            return [ListSection(title: title, rows: items.map { decorated($0) })]
        }
        if viewMode == .posters {
            return [ListSection(rows: CargoVideoShelfLayout.sorted(videos, by: videoSort, video: describe).map { decorated($0) })]
        }
        return CargoVideoShelfLayout.sections(videos, sort: videoSort, video: describe).map { section in
            var rows = section.items.map { decorated($0, in: section.isRow ? section.id : nil) }
            if let channel = section.channel, section.totalCount > section.items.count {
                rows.append(ListRow(
                    id: section.id + "/seeAll",
                    title: "See All \(CargoVideoShelfLayout.countText(section.totalCount))",
                    titleColor: .controlAccentColor,
                    primaryAction: RowAction(title: "See All") { [weak self] in self?.selectedVideoChannel = channel },
                    menuActions: [RowAction(title: "See All") { [weak self] in self?.selectedVideoChannel = channel }]
                ))
            }
            let title = section.kind == .allVideos ? "All Videos · \(videoSort.label)" : section.title
            return ListSection(title: title, rows: rows)
        }
    }

    override var subtitle: String {
        let items = coordinator.visibleDashboardLibraryItems
        guard !items.isEmpty else { return "" }
        let movies = items.filter { $0.kind == .movie }.count
        let shows = items.filter { $0.kind == .show }
        let episodes = shows.reduce(0) { $0 + $1.episodeCount }
        let size = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return "\(movies) movies · \(shows.count) shows · \(episodes) episodes · \(Formatters.bytes(size))"
    }

    override var emptyState: EmptyState {
        EmptyState(.library, CargoEmptyContext(
            isFiltered: libraryFilter.isActive || !searchQuery.isEmpty,
            isRemote: coordinator.isRemoteClientMode, hasLibraryRoot: coordinator.state.settings.hasLibraryRoot
        ))
    }

    override func listActions() -> [RowAction] {
        var actions = [
            RowAction(title: "Rescan Library", isEnabled: !coordinator.isRemoteClientMode) { [weak self] in
                guard let self else { return }
                Task { await self.coordinator.scanLibrary(); self.coordinator.refreshInboxListing() }
            },
            RowAction(title: "Open Library in Finder", isEnabled: !coordinator.isRemoteClientMode && coordinator.libraryRootURL() != nil) { [weak self] in
                guard let url = self?.coordinator.libraryRootURL() else { return }
                NSWorkspace.shared.open(url)
            }
        ]
        // The Library channel page: Follow and the YouTube channel page of the channel on screen.
        if let channelID = selectedVideoChannelID, coordinator.dashboardYouTubeReady {
            let following = coordinator.isFollowingYouTubeChannel(channelID)
            actions.append(RowAction(title: CargoTitleMenu.follow(isFollowed: following).title, isSeparatorBefore: true) { [weak self] in
                guard let self else { return }
                run { try await self.coordinator.setYouTubeFollow(channelID: channelID, follow: !following) }
            })
            actions.append(RowAction(title: "Open Channel Page") { [weak self] in
                self?.openYouTubePage(.channel(channelID))
            })
        }
        return actions
    }

    private lazy var pendingTrashButton = barButton("Pending Trash", action: #selector(showPendingTrash(_:)))

    @objc private func showPendingTrash(_ sender: NSButton) {
        let menu = NSMenu()
        for request in coordinator.dashboardPendingLibraryTrash {
            let status = NSMenuItem(title: "\(request.title) · \(request.statusDetail)", action: nil, keyEquivalent: "")
            menu.addItem(status)
            let cancel = NSMenuItem(title: "Cancel Trash Request", action: #selector(cancelPendingTrash(_:)), keyEquivalent: "")
            cancel.target = self
            cancel.representedObject = request.id
            menu.addItem(cancel)
            menu.addItem(.separator())
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    @objc private func cancelPendingTrash(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        run { [weak self] in try await self?.coordinator.cancelLibraryTrash(id: id) }
    }

    /// One action per place the title can go: each shelf that takes it, and
    /// the built-in folder when it sits on a shelf. Each asks first and shows
    /// the exact move. Cargo never overwrites.
    private func shelfMoveActions(for item: LibraryItem) -> [RowAction] {
        let settings = coordinator.dashboardState.settings
        var targets: [(id: String?, name: String)] = settings.shelves.map { ($0.id, $0.name) }
        if item.shelfID != nil, item.kind != .video { targets.append((nil, item.kind == .movie ? "Movies" : "TV Shows")) }
        var actions: [RowAction] = []
        for target in targets where target.id != item.shelfID {
            guard let plan = try? CargoShelfPlanner.movePlan(item: item, shelfID: target.id, settings: settings) else { continue }
            actions.append(RowAction(
                title: "Move to \(target.name)…",
                isSeparatorBefore: actions.isEmpty,
                confirmation: .init(
                    message: "Move \(item.displayTitle) to \(target.name)?",
                    detail: "From: \(plan.from)\nTo: \(plan.to)\n\nCargo moves the files. It does not overwrite anything.",
                    button: "Move"
                )
            ) { [weak self] in
                guard let self else { return }
                run { try await self.coordinator.moveLibraryItemToShelf(itemID: item.id, shelfID: target.id) }
            })
        }
        return actions
    }

    /// The custom shelf on screen. Nil on Movies, TV Shows and Unmatched.
    private var selectedShelf: CargoShelf? {
        selectedShelfID.flatMap { id in libraryShelves.first { $0.id == id } }
    }

    /// A shelf has its own sort (#118). Its choices replace the Mac sorts while the shelf is on screen. The
    /// shelf sort is a resident setting, so a Mac that connects to a resident cannot change it here.
    private static let shelfSortPrefix = "shelf:"

    private static let videoSortPrefix = "video:"

    /// The film list's own order, offered first while the filter shows one film list.
    private static let listOrderSortKey = "list:"

    /// The videos on the shelf on screen, when the shelf holds only videos (YouTube, Practice). Nil otherwise.
    private var selectedShelfVideos: [LibraryItem]? {
        guard let shelfID = selectedShelfID else { return nil }
        let items = coordinator.visibleDashboardLibraryItems.filter {
            $0.shelfID == shelfID && !coordinator.undoQueue.hides(.libraryTrash($0.id))
        }
        guard !items.isEmpty, items.allSatisfy({ $0.kind == .video }) else { return nil }
        return items
    }

    private func sortOptions() -> [(raw: String, label: String)] {
        if selectedShelfVideos != nil {
            return CargoVideoShelfSort.allCases.map { (Self.videoSortPrefix + $0.rawValue, $0.label) }
        }
        let listOrder = libraryFilter.list.map { [(raw: Self.listOrderSortKey, label: $0.orderTitle)] } ?? []
        guard selectedShelf != nil, !coordinator.isRemoteClientMode else {
            return listOrder + Sort.allCases.map { ($0.rawValue, $0.label) }
        }
        return listOrder + [(Self.shelfSortPrefix, "Library Default")]
            + CargoShelfSort.allCases.map { (Self.shelfSortPrefix + $0.rawValue, $0.label) }
    }

    private func currentSortKey() -> String {
        if selectedShelfVideos != nil { return Self.videoSortPrefix + videoSort.rawValue }
        if libraryFilter.list != nil, libraryFilter.listOrder { return Self.listOrderSortKey }
        if let shelf = selectedShelf, !coordinator.isRemoteClientMode {
            return Self.shelfSortPrefix + (shelf.sort?.rawValue ?? "")
        }
        return sort.rawValue
    }

    private func pickSort(_ raw: String) {
        if raw.hasPrefix(Self.videoSortPrefix) {
            videoSort = CargoVideoShelfSort(stored: String(raw.dropFirst(Self.videoSortPrefix.count)))
            return
        }
        if raw == Self.listOrderSortKey {
            libraryFilter.listOrder = true
            return
        }
        if libraryFilter.list != nil { libraryFilter.listOrder = false }
        guard raw.hasPrefix(Self.shelfSortPrefix) else {
            if let next = Sort(rawValue: raw) { sort = next }
            return
        }
        guard var shelf = selectedShelf else { return }
        shelf.sort = CargoShelfSort(rawValue: String(raw.dropFirst(Self.shelfSortPrefix.count)))
        do {
            try coordinator.saveShelf(shelf)
        } catch {
            NSAlert(error: error).runModal()
        }
        reload()
    }

    private lazy var trailingControls: NSView = {
        let popup = sortPullDown(
            dynamicOptions: { [weak self] in self?.sortOptions() ?? [] },
            current: { [weak self] in self?.currentSortKey() ?? "" },
            onPick: { [weak self] raw in self?.pickSort(raw) }
        )
        let stack = NSStackView(views: [pendingTrashButton, channelControl, filterButton, viewModeControl, popup])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        return stack
    }()

    override func accessoryView() -> NSView? {
        trailingControls
    }

    override func refreshAccessories() {
        syncShelfPills()
        syncChannelControl()
        viewModeControl.selectedSegment = viewMode.rawValue
        pendingTrashButton.isHidden = coordinator.dashboardPendingLibraryTrash.isEmpty
        filterButton.refreshFace()
        refreshHeaderLayout()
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
    }

    override func reload() {
        guard let posterGridController else {
            super.reload()
            return
        }

        let showingGrid = viewMode == .posters
        list.emptyState = emptyState
        posterGridController.emptyState = emptyState
        if showingGrid {
            posterGridController.apply(posterRows())
        } else {
            list.apply(sections())
        }
        refreshAccessories()
        updateLibraryPresentation()
    }

    private func posterRows() -> [ListRow] {
        sections().flatMap(\.rows)
    }

    override func titleCardVisibilityChanged() {
        super.titleCardVisibilityChanged()
        updateLibraryPresentation()
    }

    private func updateLibraryPresentation() {
        guard let posterGridController else { return }
        if showsTitleCard {
            setHidden(true, for: list.view)
            setHidden(true, for: posterGridController.view)
            return
        }
        let showingGrid = viewMode == .posters
        setHidden(showingGrid, for: list.view)
        setHidden(!showingGrid, for: posterGridController.view)
    }

    private func setHidden(_ hidden: Bool, for view: NSView) {
        guard view.isHidden != hidden else { return }
        view.isHidden = hidden
    }

    private func showDetail(for item: LibraryItem, metadata: TMDBMetadata?) {
        guard !showsTitleCard else { return }
        let title = DiscoverTitle(
            id: item.id,
            title: item.title,
            year: item.year,
            kind: item.kind == .movie ? .movie : .series,
            posterURL: metadata?.posterURL,
            overview: nil,
            rating: nil,
            genres: [],
            networks: [],
            imdbID: metadata?.imdbID,
            externalURL: nil,
            searchQuery: item.year.map { "\(item.title) \($0)" } ?? item.title,
            imdbLiteKey: metadata.map { "tmdb:\($0.mediaType.rawValue):\($0.tmdbID)" },
            libraryItemID: item.id
        )
        let detail = DiscoverDetailViewController(
            seed: title,
            coordinator: coordinator,
            onBack: { [weak self] in self?.closeTitleCard() },
            onShareInTheater: { [weak self] in
                self?.shareLibraryItemInTheater(item, singleEpisode: false)
            },
            onShareEpisodeInTheater: (item.kind == .show && !coordinator.isRemoteClientMode) ? { [weak self] in
                self?.shareLibraryItemInTheater(item, singleEpisode: true)
            } : nil,
            backButtonTitle: "Back to Library"
        )
        presentTitleCard(detail)
    }

    @objc private func viewModeChanged(_ sender: NSSegmentedControl) {
        viewMode = ViewMode(rawValue: sender.selectedSegment) ?? .list
        reload()
    }

    /// A shelf with its own sort uses it. Everything else uses the Mac sort.
    private func sorted(_ items: [LibraryItem], shelfID: String? = nil) -> [LibraryItem] {
        if let shelfSort = CargoShelf.sort(shelfID: shelfID ?? selectedShelfID, shelves: libraryShelves) {
            let metadata = coordinator.dashboardState.metadata
            return shelfSort.ordered(
                items, added: \.addedAt, title: \.displayTitle, year: { $0.year ?? metadata[$0.id]?.year }
            )
        }
        return switch sort {
        case .added: items.sorted { $0.addedAt > $1.addedAt }
        case .title: items.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        case .size: items.sorted { $0.sizeBytes > $1.sizeBytes }
        }
    }

    override func sections() -> [ListSection] {
        let state = coordinator.dashboardState
        if coordinator.isRemoteClientMode {
            return remoteSections(state: state)
        }
        guard let root = coordinator.libraryRootURL() else { return [] }
        let cleanup = coordinator.dashboardLibraryCleanup
        let health = coordinator.dashboardFileHealth
        let now = Date()
        func row(_ item: LibraryItem) -> ListRow {
            let meta = state.metadata[item.id]
            let url = root.appendingPathComponent(item.relativePath)
            let wire = CargoRemoteLibraryItem(item, metadata: meta)
            // The detail line, the notes and the badge are the shared Library row (`CargoLibraryRowPresentation`).
            let presentation = CargoLibraryRowPresentation(
                wire,
                pendingTrash: coordinator.dashboardPendingLibraryTrash.first { $0.libraryItemID == item.id },
                cleanup: cleanup, health: health,
                lookedUp: coordinator.hasTMDBKey ? state.metadataMisses[item.id] != nil : nil,
                now: now
            )
            let primary: RowAction? = wire.isIncomplete
                ? RowAction(title: "Find on Put.io") { [weak self] in self?.findMissing(for: item) }
                : nil
            let reveal = RowAction(title: "Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            let openDetail = RowAction(title: CargoTitleMenu.open.title) { [weak self] in
                self?.showDetail(for: item, metadata: meta)
            }
            var theater = [RowAction(title: item.kind != .show ? "Share in Theater…" : "Share Series in Theater…") { [weak self] in
                self?.shareLibraryItemInTheater(item, singleEpisode: false)
            }]
            if item.kind == .show {
                theater.append(RowAction(title: "Share Episode in Theater…") { [weak self] in
                    self?.shareLibraryItemInTheater(item, singleEpisode: true)
                })
            }
            let personal = item.personalTitle(metadata: meta)
            // A downloaded video has no title page. Its menu is Play or Resume, Keep Forever and Trash,
            // from `CargoTitleMenu.videoSections`.
            var menu = item.kind == .video
                ? coordinator.videoMenu(for: item, supplied: [.play: coordinator.playRowActions(item), .trash: [trashAction(for: item)]])
                : coordinator.titleMenu(
                    for: personal, libraryItemID: item.id, cleanup: cleanup,
                    supplied: [
                        .open: [openDetail], .play: coordinator.playRowActions(item), .shareInTheater: theater,
                        .fixMatch: [fixMatchAction(for: item)], .trash: [trashAction(for: item)]
                    ],
                    named: [.follow: subscriptionAction(for: meta, personal: personal)]
                )
            menu.append(reveal)
            if let primary { menu.insert(primary, at: 0) }
            if item.kind != .video { menu.append(RowAction(title: "Get Subtitles") { [weak self] in
                guard let self else { return }
                run {
                    let result = await self.coordinator.fetchSubtitles(for: item)
                    let alert = NSAlert()
                    alert.messageText = result.saved == 0 && result.failed == 0
                        ? "\(item.displayTitle) already has subtitles"
                        : "Saved \(result.saved) subtitle\(result.saved == 1 ? "" : "s")" + (result.failed > 0 ? " · \(result.failed) not found" : "")
                    alert.runModal()
                }
            }) }
            menu.append(copyAction("Copy Path", url.path))
            menu.append(contentsOf: shelfMoveActions(for: item))
            menu.insert(contentsOf: healthActions(for: item, report: health), at: 0)
            return ListRow(
                id: item.id,
                title: item.displayTitle,
                details: [presentation.detail] + presentation.notes,
                badge: presentation.badge,
                thumbnail: item.kind == .video ? Self.videoThumbnail(item) : meta?.posterURL,
                isWideThumbnail: item.kind == .video,
                marks: coordinator.titleMarks(for: personal),
                primaryAction: item.kind == .video ? openVideoPage(for: item) : openDetail,
                menuActions: menu
            )
        }
        let visible = filteredItems(state: state, now: now)
        if selectedShelfID != nil {
            return shelfSections(ordered(visible), row: row)
        }
        return librarySections(ordered(visible).map(row), state: state, row: row)
    }

    /// The Movies tab with no search and no filter opens with the unwatched films of each film list. The Mac
    /// has no Home page, so these rows are here. A list with no such film has no section.
    private func librarySections(
        _ rows: [ListRow], state: CargoState, row: (LibraryItem) -> ListRow
    ) -> [ListSection] {
        guard tab == .movies, selectedShelfID == nil, !libraryFilter.isActive, searchQuery.isEmpty else {
            return [ListSection(rows: rows)]
        }
        let items = Dictionary(state.libraryItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let unwatched: [ListSection] = CargoFilmList.allCases.compactMap { list in
            let films = coordinator.unwatchedFilmItemIDs(list)
                .filter { !coordinator.undoQueue.hides(.libraryTrash($0)) }
                .compactMap { items[$0] }
                .prefix(5)
            guard !films.isEmpty else { return nil }
            return ListSection(
                title: list.unwatchedTitle, rows: films.map { row($0).withID("\(list.rawValue):\($0.id)") }
            )
        }
        guard !unwatched.isEmpty else { return [ListSection(rows: rows)] }
        return unwatched + [ListSection(title: "Movies", rows: rows)]
    }

    /// The items of the tab or shelf on screen, after the search and the filter menu
    /// (`CargoLibraryFilter`). Under Leaving Soon the title that leaves first comes first.
    private func filteredItems(state: CargoState, now: Date) -> [LibraryItem] {
        let health = coordinator.dashboardFileHealth
        let leaving = coordinator.dashboardLibraryCleanup?.leavingSoon(at: now) ?? []
        let leavingIDs = Set(leaving.map(\.id))
        let betterIDs = libraryFilter.check == .betterVersion ? coordinator.dashboardQualityUpgradeIDs : []
        let pending = coordinator.dashboardPendingLibraryTrash
        let listItemIDs = Set(libraryFilter.list.map { coordinator.filmListRankByItemID($0).keys.map { $0 } } ?? [])
        return state.libraryItems.filter { item in
            guard !coordinator.undoQueue.hides(.libraryTrash(item.id)) else { return false }
            guard CargoTitleVisibility.isVisibleInLibrary(itemID: item.id, pendingLibraryTrash: pending) else { return false }
            guard searchQuery.isEmpty || Self.matchesSearch(searchQuery, item: item) else { return false }
            let inScope: Bool
            if let shelfID = selectedShelfID {
                inScope = item.shelfID == shelfID
            } else {
                inScope = item.shelfID == nil && item.kind == (tab == .movies ? .movie : .show)
            }
            guard inScope else { return false }
            guard libraryFilter.isActive else { return true }
            let wire = CargoRemoteLibraryItem(item, metadata: state.metadata[item.id])
            return libraryFilter.includes(
                wire, leavingSoonIDs: leavingIDs, health: health, betterVersionIDs: betterIDs, listItemIDs: listItemIDs
            ) {
                CargoTitleVisibility.showsWhenHidingWatched(
                    wire, state: coordinator.titleState(for: wire.personalTitle), catalog: state.personalCatalog
                )
            }
        }
    }

    /// The Mac sort, or under Leaving Soon the order of the clean-up.
    private func ordered(_ items: [LibraryItem], shelfID: String? = nil) -> [LibraryItem] {
        libraryFilter.ordered(
            sorted(items, shelfID: shelfID), id: \.id,
            leavingSoon: coordinator.dashboardLibraryCleanup?.leavingSoon(at: Date()) ?? [],
            listRank: libraryFilter.list.map { coordinator.filmListRankByItemID($0) } ?? [:]
        )
    }

    /// YouTube's thumbnail, or for a local video the frame the resident made (a file on this Mac).
    private static func videoThumbnail(_ item: LibraryItem) -> URL? {
        item.videoID.flatMap { URL(string: CargoVideoNaming.thumbnailURL(videoID: $0)) }
            ?? CargoLocalVideoArt.shared.fileURL(forPath: item.relativePath)
    }

    /// A shelf's titles. Videos follow the video shelf layout (cargo#346).
    private func shelfSections(_ items: [LibraryItem], row: (LibraryItem) -> ListRow) -> [ListSection] {
        let videos = items.filter { $0.kind == .video }
        let others = items.filter { $0.kind != .video }
        var sections = others.isEmpty ? [] : [ListSection(rows: others.map(row))]
        sections += videoShelfSections(videos, row: row)
        return sections.isEmpty ? [ListSection(rows: [])] : sections
    }

    /// Double-click on a video opens its video page. Play stays in the row menu.
    private func openVideoPage(for item: LibraryItem) -> RowAction {
        RowAction(title: CargoTitleMenu.open.title) { [weak self] in
            if let videoID = item.videoID {
                self?.openYouTubePage(.video(videoID))
            } else {
                self?.coordinator.playChoices(item).first?.handler()
            }
        }
    }

    private func remoteSections(state: CargoState) -> [ListSection] {
        let cleanup = coordinator.dashboardLibraryCleanup
        let health = coordinator.dashboardFileHealth
        let now = Date()
        let visible = filteredItems(state: state, now: now)
        let remoteRow: (LibraryItem) -> ListRow = { [self] item in
            let meta = state.metadata[item.id]
            // The same row as Mac local mode and the iPhone (`CargoLibraryRowPresentation`). It never shows a path.
            let presentation = CargoLibraryRowPresentation(
                CargoRemoteLibraryItem(item, metadata: meta),
                pendingTrash: coordinator.dashboardPendingLibraryTrash.first { $0.libraryItemID == item.id },
                cleanup: cleanup, health: health, now: now
            )
            let openDetail = RowAction(title: CargoTitleMenu.open.title) { [weak self] in
                self?.showDetail(for: item, metadata: meta)
            }
            let shareInTheater = RowAction(title: item.kind != .show ? "Share in Theater…" : "Share Series in Theater…") { [weak self] in
                self?.shareLibraryItemInTheater(item, singleEpisode: false)
            }
            let personal = item.personalTitle(metadata: meta)
            return ListRow(
                id: item.id,
                title: item.displayTitle,
                details: [presentation.detail] + presentation.notes,
                badge: presentation.badge,
                thumbnail: item.kind == .video ? Self.videoThumbnail(item) : meta?.posterURL,
                isWideThumbnail: item.kind == .video,
                marks: coordinator.titleMarks(for: personal),
                primaryAction: item.kind == .video ? openVideoPage(for: item) : openDetail,
                menuActions: (item.kind == .video
                    ? coordinator.videoMenu(for: item, supplied: [.play: coordinator.playRowActions(item), .trash: [trashAction(for: item)]])
                    : coordinator.titleMenu(
                        for: personal, libraryItemID: item.id, cleanup: cleanup,
                        supplied: [
                            .open: [openDetail], .play: coordinator.playRowActions(item), .shareInTheater: [shareInTheater],
                            .fixMatch: [fixMatchAction(for: item)], .trash: [trashAction(for: item)]
                        ],
                        named: [.follow: subscriptionAction(for: meta, personal: personal)]
                    )) + [copyAction("Copy Relative Path", item.relativePath)]
                    + shelfMoveActions(for: item)
                    + healthActions(for: item, report: health)
            )
        }
        if selectedShelfID != nil {
            return shelfSections(ordered(visible), row: remoteRow)
        }
        return librarySections(ordered(visible).map(remoteRow), state: state, row: remoteRow)
    }

    /// The file health actions of one library row (#104). The badge and the lines come from `CargoLibraryRowPresentation`.
    private func healthActions(for item: LibraryItem, report: CargoFileHealthReport?) -> [RowAction] {
        let findings = report?.findings(forLibraryItem: item.id) ?? []
        guard !findings.isEmpty else { return [] }
        var actions: [RowAction] = []
        if findings.contains(where: { $0.action == .getAnotherRelease }) {
            let query = item.year.map { "\(item.title) \($0)" } ?? item.title
            actions.append(RowAction(title: "Get Another Release") { [weak self] in self?.coordinator.requestChillSearch(query: query) })
        }
        if findings.contains(where: { $0.action == .fetchSubtitles }) {
            actions.append(RowAction(title: "Fetch Subtitles") { [weak self] in
                guard let self else { return }
                run { try await self.coordinator.requestLibrarySubtitles(for: item) }
            })
        }
        return actions
    }

    private static func matchesSearch(_ query: String, item: LibraryItem) -> Bool {
        let normalizedQuery = normalizeSearch(query)
        guard !normalizedQuery.isEmpty else { return true }
        let haystack = normalizeSearch([item.title, item.displayTitle, item.relativePath, item.year.map(String.init) ?? ""].joined(separator: " "))
        return normalizedQuery.split(separator: " ").allSatisfy { haystack.contains($0) }
    }

    private static func normalizeSearch(_ value: String) -> String {
        value.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .split(separator: " ")
            .joined(separator: " ")
    }

    /// Follow or Unfollow a show. `CargoTitleMenu` names it. The follow state is the one that names it: the
    /// subscription matches through `CargoTitleRef`.
    private func subscriptionAction(for meta: TMDBMetadata?, personal: CargoPersonalTitle?) -> (CargoTitleMenuItem) -> RowAction {
        { [weak self] menuItem in
            guard let self else { return RowAction(title: menuItem.title) {} }
            if let personal, let ref = coordinator.titleState(for: personal)?.ref ?? personal.ref,
               let existing = coordinator.dashboardSeriesSubscription(matching: ref) {
                return RowAction(title: menuItem.title) { [weak self] in
                    guard let self else { return }
                    run { try await self.coordinator.unsubscribe(id: existing.id) }
                }
            }
            return RowAction(title: menuItem.title, isEnabled: meta?.imdbID?.isEmpty == false) { [weak self] in
                guard let self, let meta else { return }
                run { try await self.coordinator.subscribeSeries(metadata: meta) }
            }
        }
    }

    private func shareLibraryItemInTheater(_ item: LibraryItem, singleEpisode: Bool) {
        let defaults = coordinator.state.settings.defaultTheaterOptions

        if coordinator.isRemoteClientMode {
            guard let prompt = TheaterSharePrompt.present(defaultTitle: item.displayTitle, defaults: defaults) else { return }
            run { [weak self] in
                guard let self else { return }
                let snapshot = try await self.coordinator.remoteClientSession.execute(
                    .createTheaterShare(
                        filePath: nil,
                        libraryItemID: item.id,
                        season: nil,
                        episode: nil,
                        title: prompt.title,
                        expiresAfterDays: prompt.options.expiresAfterDays ?? 0,
                        maxFullViews: prompt.options.maxFullViews ?? 0,
                        maxUniqueViewers: prompt.options.maxUniqueViewers ?? 0,
                        allowDownload: prompt.options.allowDownload
                    )
                )
                if let created = snapshot.theaterShares.first {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(created.shareURL, forType: .string)
                    TheaterSharePrompt.showLinkCreatedAlert(
                        title: created.title,
                        urlString: created.shareURL,
                        exposure: nil
                    )
                }
            }
            return
        }

        switch item.kind {
        case .movie, .video:
            guard let prompt = TheaterSharePrompt.present(defaultTitle: item.displayTitle, defaults: defaults) else { return }
            do {
                var share = try coordinator.createTheaterShare(forLibraryItem: item, options: prompt.options)
                if prompt.title != share.title, let idx = coordinator.state.theaterShares.firstIndex(where: { $0.id == share.id }) {
                    coordinator.state.theaterShares[idx].title = prompt.title
                    share.title = prompt.title
                    try coordinator.persist()
                }
                let urlString = coordinator.theaterURLString(for: share)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urlString, forType: .string)
                TheaterSharePrompt.showLinkCreatedAlert(
                    title: share.title,
                    urlString: urlString,
                    exposure: coordinator.theaterExposureStatus
                )
            } catch {
                NSAlert(error: error).runModal()
            }

        case .show:
            if !singleEpisode {
                guard let prompt = TheaterSharePrompt.present(defaultTitle: item.displayTitle, defaults: defaults) else { return }
                do {
                    var share = try coordinator.createTheaterShare(forLibraryItem: item, options: prompt.options)
                    if prompt.title != share.title, let idx = coordinator.state.theaterShares.firstIndex(where: { $0.id == share.id }) {
                        coordinator.state.theaterShares[idx].title = prompt.title
                        share.title = prompt.title
                        try coordinator.persist()
                    }
                    let urlString = coordinator.theaterURLString(for: share)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(urlString, forType: .string)
                    TheaterSharePrompt.showLinkCreatedAlert(
                        title: share.title,
                        urlString: urlString,
                        exposure: coordinator.theaterExposureStatus
                    )
                } catch {
                    NSAlert(error: error).runModal()
                }
                return
            }

            let episodes = coordinator.episodeFiles(for: item)
            guard !episodes.isEmpty else {
                let alert = NSAlert()
                alert.messageText = "No episode files found"
                alert.informativeText = "Cargo could not find any video files on disk for \(item.displayTitle)."
                alert.runModal()
                return
            }
            guard let chosen = TheaterSharePrompt.pickEpisode(for: item, files: episodes) else { return }
            let defaultTitle = CargoEpisodeCode.title(item.title, season: chosen.season, episode: chosen.episode)
            guard let prompt = TheaterSharePrompt.present(defaultTitle: defaultTitle, defaults: defaults) else { return }
            do {
                var share = try coordinator.createTheaterShare(
                    forLibraryItem: item,
                    season: chosen.season,
                    episode: chosen.episode,
                    options: prompt.options
                )
                if prompt.title != share.title, let idx = coordinator.state.theaterShares.firstIndex(where: { $0.id == share.id }) {
                    coordinator.state.theaterShares[idx].title = prompt.title
                    share.title = prompt.title
                    try coordinator.persist()
                }
                let urlString = coordinator.theaterURLString(for: share)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urlString, forType: .string)
                TheaterSharePrompt.showLinkCreatedAlert(
                    title: share.title,
                    urlString: urlString,
                    exposure: coordinator.theaterExposureStatus
                )
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func findMissing(for item: LibraryItem) {
        run { [weak self] in
            guard let self else { return }
            let result = try await coordinator.findMissingOnPutIO(for: item)
            let alert = NSAlert()
            if result.queued.isEmpty {
                alert.messageText = "Nothing on Put.io for \(item.title)"
                alert.informativeText = "None of the \(result.stillMissing) missing episodes are in your Put.io account. ShowRSS or a manual transfer has to bring them in first."
            } else {
                alert.messageText = "Queued \(result.queued.count) episode\(result.queued.count == 1 ? "" : "s") from Put.io"
                alert.informativeText = result.queued.joined(separator: "\n") + (result.stillMissing > 0 ? "\n\n\(result.stillMissing) still missing." : "")
            }
            alert.runModal()
        }
    }
}

// MARK: - History

final class HistoryPageViewController: PageViewController, NSSearchFieldDelegate {
    /// Viewing is the plain log. Diary adds the Rewatch mark and the note. Year is the review (#405).
    private enum Mode: Int { case viewing, diary, year, activity }

    private var mode = Mode.viewing
    private lazy var modeControl = modernFilterSegments(labels: ["Viewing", "Diary", "Year", "Activity"], action: #selector(changeMode(_:)))
    private lazy var search = NSSearchField()
    private lazy var yearPopup: NSPopUpButton = {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.target = self
        popup.action = #selector(yearChanged(_:))
        return popup
    }()
    private lazy var exportButton = barButton("Export…", action: #selector(showExportMenu(_:)))
    private lazy var clearHistoryButton = barButton("Clear Activity", action: #selector(clearHistory))
    /// The diary shows one year, or all of them when nil.
    private var diaryYear: Int?
    private var reviewYear = CargoViewingDiary.year(of: Date(), calendar: .current)
    private var review: CargoYearInReview?
    private var reviewFailure: String?
    private var reviewTask: Task<Void, Never>?

    override var emptyState: EmptyState {
        switch mode {
        case .viewing:
            return EmptyState(.history)
        case .diary:
            return EmptyState(.diary)
        case .year:
            return EmptyState(.yearReview, CargoEmptyContext(
                year: reviewYear, isLoading: review == nil, failure: reviewFailure
            ))
        case .activity:
            return EmptyState(.activity)
        }
    }

    override func leadingAccessoryView() -> NSView? {
        modeControl.selectedSegment = mode.rawValue
        return modeControl
    }

    override func accessoryView() -> NSView? {
        search.placeholderString = "Find a watched title"
        search.delegate = self
        search.widthAnchor.constraint(equalToConstant: 190).isActive = true
        return NSStackView(views: [search, yearPopup, exportButton, clearHistoryButton])
    }

    override func focusSearch() -> Bool {
        guard !search.isHidden else { return false }
        view.window?.makeFirstResponder(search)
        return true
    }

    override func refreshAccessories() {
        list.emptyState = emptyState
        search.isHidden = !(mode == .viewing || mode == .diary)
        yearPopup.isHidden = !(mode == .diary || mode == .year)
        exportButton.isHidden = !(mode == .diary || mode == .year)
        clearHistoryButton.isHidden = mode != .activity
        clearHistoryButton.isEnabled = !coordinator.dashboardState.history.isEmpty
        refreshYearPopup()
        refreshHeaderLayout()
    }

    /// The Diary offers All Time and every year with a watch. The Year page offers the years only.
    private func refreshYearPopup() {
        guard mode == .diary || mode == .year else { return }
        let years = CargoDiaryPresentation.years(in: coordinator.dashboardState.personalCatalog)
        let tags = (mode == .diary ? [0] : []) + years
        // A reload from the coordinator must not rebuild a menu the person has open.
        if yearPopup.itemArray.map(\.tag) != tags {
            yearPopup.removeAllItems()
            for tag in tags {
                yearPopup.addItem(withTitle: tag == 0 ? "All Time" : String(tag))
                yearPopup.lastItem?.tag = tag
            }
        }
        _ = yearPopup.selectItem(withTag: (mode == .diary ? diaryYear : reviewYear) ?? 0)
    }

    @objc private func changeMode(_ sender: NSSegmentedControl) {
        mode = Mode(rawValue: sender.selectedSegment) ?? .viewing
        if mode == .year { loadReview() }
        reload()
    }

    @objc private func yearChanged(_ sender: NSPopUpButton) {
        let tag = sender.selectedTag()
        if mode == .diary {
            diaryYear = tag == 0 ? nil : tag
        } else {
            reviewYear = tag
            loadReview()
        }
        reload()
    }

    /// The review comes from the resident: runtimes and genres live on the SSD copy.
    private func loadReview() {
        let year = reviewYear
        review = nil
        reviewFailure = nil
        reviewTask?.cancel()
        reviewTask = Task { @MainActor [weak self] in
            var result: CargoYearInReview?
            var failure: String?
            do {
                result = try await self?.coordinator.yearInReview(year: year)
            } catch {
                failure = error.localizedDescription
            }
            guard let self, !Task.isCancelled, mode == .year, year == reviewYear else { return }
            review = result
            reviewFailure = failure
            reload()
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        reload()
    }

    @objc private func clearHistory() {
        guard confirm("Clear the workflow activity?", detail: "Viewing History is kept separately.", button: "Clear") else { return }
        coordinator.clearHistory()
    }

    @objc private func showExportMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for format in [CargoDiaryExportFormat.letterboxd, .json] {
            let item = NSMenuItem(
                title: "Save \(CargoDiaryPresentation.exportLabel(format))…", action: #selector(exportDiary(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = format.rawValue
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// Saves the diary of the chosen year (the whole history under All Time) as one file.
    @objc private func exportDiary(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let format = CargoDiaryExportFormat(rawValue: raw) else { return }
        do {
            let year = mode == .year ? reviewYear : diaryYear
            let file = try CargoViewingDiary.export(coordinator.dashboardState.personalCatalog, format: format, year: year)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = file.filename
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try Data(file.content.utf8).write(to: url, options: .atomic)
            if file.skipped > 0 {
                let alert = NSAlert()
                alert.messageText = "Diary saved"
                alert.informativeText = CargoDiaryPresentation.exportSummary(file)
                alert.runModal()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    override func sections() -> [ListSection] {
        let state = coordinator.dashboardState
        switch mode {
        case .viewing:
            let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let events = state.personalCatalog.viewingHistory.filter {
                !coordinator.undoQueue.hides(.viewingEntry($0.id))
                    && (query.isEmpty || $0.title.title.localizedCaseInsensitiveContains(query)
                        || $0.episode?.label.localizedCaseInsensitiveContains(query) == true)
            }.sorted { $0.watchedAt > $1.watchedAt }
            // The wire items, so availability uses the one rule (`CargoViewingEvent.isAvailable`).
            let library = state.libraryItems.map {
                CargoRemoteKit.CargoRemoteLibraryItem($0, metadata: state.metadata[$0.id])
            }
            return [ListSection(rows: events.map { viewingRow($0, library: library) })]
        case .diary:
            return [ListSection(rows: diaryRows(state.personalCatalog))]
        case .year:
            return reviewSections()
        case .activity:
            let rows = state.history.prefix(200).map { entry in
                let line = CargoHistoryRowPresentation(
                    title: entry.title, detail: entry.detail, date: entry.date,
                    kind: CargoRemoteHistoryKind(rawValue: entry.kind.rawValue) ?? .info
                )
                return ListRow(
                    id: entry.id.uuidString,
                    title: entry.title,
                    titleColor: line.titleTone?.color,
                    details: [[Formatters.dateTime.string(from: entry.date), line.detail].filter { !$0.isEmpty }.joined(separator: CargoTitleLine.separator)],
                    badge: line.badge,
                    menuActions: [copyAction("Copy Entry", line.copyText)]
                )
            }
            return [ListSection(rows: rows)]
        }
    }

    // MARK: Diary and Year in Review (#405)

    private func diaryRows(_ catalog: CargoPersonalCatalog) -> [ListRow] {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let events = Dictionary(catalog.viewingHistory.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return CargoViewingDiary.entries(catalog, year: diaryYear).compactMap { entry in
            guard let event = events[entry.id], !coordinator.undoQueue.hides(.viewingEntry(entry.id)) else { return nil }
            guard query.isEmpty || entry.title.localizedCaseInsensitiveContains(query)
                    || entry.note?.localizedCaseInsensitiveContains(query) == true
                    || event.episode?.label.localizedCaseInsensitiveContains(query) == true else { return nil }
            let open = openTitleAction(for: event)
            let editNote = RowAction(
                title: entry.note == nil ? "Add Note…" : "Edit Note…", isEnabled: event.title.validated() != nil
            ) { [weak self] in self?.editNote(for: event, current: entry.note) }
            let changeDate = RowAction(title: "Change Date…") { [weak self] in self?.changeViewingDate(event) }
            return ListRow(
                id: entry.id.uuidString,
                title: entry.year.map { "\(entry.title) (\($0))" } ?? entry.title,
                details: CargoDiaryPresentation.detailLines(entry),
                summary: entry.note,
                primaryAction: open, menuActions: [open, editNote, changeDate, removeAction(for: event)]
            )
        }
    }

    /// One line of note per title, written with `setViewingNote`. Empty text removes the note.
    private func editNote(for event: CargoViewingEvent, current: String?) {
        let alert = NSAlert()
        alert.messageText = "Note on \(event.title.displayTitle)"
        alert.informativeText = "One short line. It shows on every watch of this title."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = current ?? ""
        field.placeholderString = "Your note"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let note = CargoViewingDiary.normalizedNote(field.stringValue)
        run { [weak self] in
            try await self?.coordinator.editPersonalCatalog(.setViewingNote(title: event.title, note: note))
        }
    }

    private func reviewSections() -> [ListSection] {
        guard let review, review.watches > 0 else { return [] }
        let lines = CargoDiaryPresentation.lines(review).map { line in
            ListRow(id: "line-\(line.title)", title: line.title, details: [line.value, line.detail].compactMap { $0 })
        }
        let months = review.byMonth.map { month in
            ListRow(
                id: "month-\(month.month)", title: CargoDiaryPresentation.monthName(month.month),
                details: ["\(month.watches) watch\(month.watches == 1 ? "" : "es")"]
            )
        }
        let top = review.topTitles.enumerated().map { index, title in
            ListRow(id: "top-\(index)", title: CargoDiaryPresentation.topTitleLine(title))
        }
        return [
            ListSection(title: "\(review.year)", rows: lines),
            ListSection(title: "Watches per month", rows: months),
            ListSection(title: "Most watched", rows: top)
        ].filter { !$0.rows.isEmpty }
    }

    private func openTitleAction(for event: CargoViewingEvent) -> RowAction {
        let title = event.title
        return RowAction(title: CargoTitleMenu.open.title) { [weak self] in
            guard let self else { return }
            openTitleCard(DiscoverTitle(
                id: title.key ?? event.id.uuidString, title: title.title, year: title.year,
                kind: title.mediaType == .tv ? .series : .movie, posterURL: nil, overview: nil, rating: nil,
                genres: [], networks: [], imdbID: title.imdbID, externalURL: nil,
                searchQuery: title.year.map { "\(title.title) \($0)" } ?? title.title, imdbLiteKey: title.key
            ))
        }
    }

    private func removeAction(for event: CargoViewingEvent) -> RowAction {
        RowAction(title: "Remove Viewing Entry", isDestructive: true) { [weak self] in
            self?.runWithUndo(.viewingEntry(event.id)) { try await $0.editPersonalCatalog(.removeViewingEvent(id: event.id)) }
        }
    }

    private func viewingRow(_ event: CargoViewingEvent, library: [CargoRemoteKit.CargoRemoteLibraryItem]) -> ListRow {
        let title = event.title
        let online = coordinator.isRemoteClientMode
            ? coordinator.remoteClientSession.snapshot?.libraryAvailable
            : coordinator.watchlistLibraryAvailable
        let available = event.isAvailable(in: library, libraryAvailable: online)
        let open = openTitleAction(for: event)
        let remove = removeAction(for: event)
        let changeDate = RowAction(title: "Change Date…") { [weak self] in self?.changeViewingDate(event) }
        let details = [
            event.episode?.label,
            Formatters.dateTime.string(from: event.watchedAt),
            event.source == .manual ? "Logged manually" : "Playback"
        ].compactMap { $0 }
        return ListRow(
            id: event.id.uuidString, title: title.displayTitle, details: details,
            badge: available ? CargoPipelineStep.inLibrary.label : .unavailable,
            primaryAction: open, menuActions: [open, changeDate, remove]
        )
    }

    /// Corrects the date of one viewing entry. The other entries of the title stay.
    private func changeViewingDate(_ event: CargoViewingEvent) {
        let alert = NSAlert()
        alert.messageText = "Change the watch date"
        alert.informativeText = [event.title.displayTitle, event.episode?.label].compactMap { $0 }.joined(separator: " · ")
        alert.addButton(withTitle: "Change")
        alert.addButton(withTitle: "Cancel")
        let picker = NSDatePicker(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinute]
        picker.minDate = CargoViewingEvent.earliestDate
        picker.maxDate = Date()
        picker.dateValue = event.watchedAt
        alert.accessoryView = picker
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let date = picker.dateValue
        run { [weak self] in
            try await self?.coordinator.editPersonalCatalog(.setViewingEventDate(id: event.id, watchedAt: date))
        }
    }

}

extension ListRow {
    /// The same row under another ID. A video can sit in two sections of a video shelf (Continue Watching
    /// and its channel), and each table row needs its own ID.
    func withID(_ id: String) -> ListRow {
        ListRow(
            id: id, title: title, titleColor: titleColor, details: details, summary: summary, badge: badge,
            progress: progress, thumbnail: thumbnail, reservesPosterSlot: reservesPosterSlot,
            isWideThumbnail: isWideThumbnail, marks: marks,
            primaryAction: primaryAction, menuActions: menuActions
        )
    }
}
