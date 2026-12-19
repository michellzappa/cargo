import AppKit
import CargoRemoteKit

/// Poster-card presentation for catalog rows. The list remains the canonical
/// presentation; this controller is only used by pages that opt into cards.
@MainActor
final class PosterGridViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private static let itemIdentifier = NSUserInterfaceItemIdentifier("PosterGridItem")
    private static let headerIdentifier = NSUserInterfaceItemIdentifier("PosterGridHeader")

    /// Posters are 2:3 cards. Videos (every row has `isWideThumbnail`) are 16:9 cards.
    private enum CardShape {
        case poster, video

        var itemSize: NSSize {
            switch self {
            case .poster: NSSize(width: 156, height: 282)
            case .video: NSSize(width: 240, height: 196)
            }
        }
    }

    private struct ActionRenderKey: Equatable {
        let title: String
        let isDestructive: Bool
        let isEnabled: Bool
        let isSeparatorBefore: Bool
        let children: [ActionRenderKey]
    }

    private struct RowRenderKey: Equatable {
        let id: String
        let title: String
        let detail: String?
        let thumbnail: URL?
        let marks: [CargoTitleMark]
        let primaryAction: ActionRenderKey?
        let menuActions: [ActionRenderKey]
    }

    private let scrollView = NSScrollView()
    private let collectionView = PosterCollectionView()
    private let emptyLabel = Theme.label(style: .body, color: .secondaryLabelColor, wraps: true)
    private var sections: [ListSection] = []
    private var rows: [ListRow] { sections.flatMap(\.rows) }
    private var renderKey: [RowRenderKey] = []
    private var sectionTitles: [String?] = []
    private let layout = NSCollectionViewFlowLayout()
    private var shape = CardShape.poster

    /// The collection view, for the key view loop (#185).
    var keyView: NSView { collectionView }

    var onScroll: (() -> Void)?
    var isNearScrollEnd: Bool { scrollView.isNearDocumentEnd }

    var emptyState = EmptyState(symbol: "film.stack", title: "Nothing here") {
        didSet { updateEmptyState() }
    }

    /// Poster-shaped placeholders while the first load runs (#269). The page sets it from
    /// `CargoPosterPlaceholders`. Loaded rows always win, so a refresh keeps the cards.
    var placeholderCount = 0 {
        didSet {
            guard placeholderCount != oldValue, isViewLoaded, rows.isEmpty else { return }
            collectionView.reloadData()
            updateEmptyState()
        }
    }

    private var showsPlaceholders: Bool { rows.isEmpty && placeholderCount > 0 }

    override func loadView() {
        view = NSView()

        layout.itemSize = shape.itemSize
        layout.minimumInteritemSpacing = 18
        layout.minimumLineSpacing = 22
        layout.sectionInset = NSEdgeInsets(top: 18, left: 18, bottom: 24, right: 18)

        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.onOpenSelection = { [weak self] in self?.openSelection() }
        collectionView.onShowMenu = { [weak self] in self?.showMenuForSelection() }
        collectionView.register(PosterGridItem.self, forItemWithIdentifier: Self.itemIdentifier)
        collectionView.register(
            PosterGridHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: Self.headerIdentifier
        )

        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.observeBoundsChanges(self, action: #selector(didScroll))
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        emptyLabel.alignment = .center
        emptyLabel.preferredMaxLayoutWidth = 360
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])
        updateEmptyState()
    }

    @objc private func didScroll() {
        onScroll?()
    }

    func apply(_ rows: [ListRow]) {
        apply(sections: [ListSection(rows: rows)])
    }

    /// Sections with a title get a header above their cards, like the list's group rows.
    func apply(sections newSections: [ListSection]) {
        let sections = newSections.filter { !$0.rows.isEmpty }
        self.sections = sections
        let rows = sections.flatMap(\.rows)
        let newShape: CardShape = !rows.isEmpty && rows.allSatisfy(\.isWideThumbnail) ? .video : .poster
        let newTitles = sections.map(\.title)
        let structureChanged = newShape != shape || newTitles != sectionTitles
        if newShape != shape {
            shape = newShape
            layout.itemSize = shape.itemSize
        }
        sectionTitles = newTitles
        layout.headerReferenceSize = newTitles.contains { $0 != nil } ? NSSize(width: 0, height: 34) : .zero
        let newRenderKey = rows.map { row in
            func key(for action: RowAction) -> ActionRenderKey {
                ActionRenderKey(
                    title: action.title,
                    isDestructive: action.isDestructive,
                    isEnabled: action.isEnabled,
                    isSeparatorBefore: action.isSeparatorBefore,
                    children: action.children.map(key)
                )
            }
            return RowRenderKey(
                id: row.id,
                title: row.title,
                detail: row.details.first,
                thumbnail: row.thumbnail,
                marks: row.marks,
                primaryAction: row.primaryAction.map(key),
                menuActions: row.menuActions.map(key)
            )
        }
        guard newRenderKey != renderKey else {
            updateEmptyState()
            return
        }
        let oldRenderKey = renderKey
        renderKey = newRenderKey
        if structureChanged || sections.count > 1 || oldRenderKey.isEmpty || newRenderKey.isEmpty {
            // A new card shape, new section headers or more than one section: one reload.
            // Placeholders give way to the cards, or the cards to placeholders: one reload.
            collectionView.reloadData()
        } else if newRenderKey.starts(with: oldRenderKey) {
            let rows = oldRenderKey.count..<newRenderKey.count
            collectionView.insertItems(at: Set(rows.map { IndexPath(item: $0, section: 0) }))
        } else if let removed = CargoRemovals.indexes(from: oldRenderKey, to: newRenderKey), !newRenderKey.isEmpty {
            collectionView.animator().deleteItems(at: Set(removed.map { IndexPath(item: $0, section: 0) }))
        } else {
            collectionView.reloadData()
        }
        updateEmptyState()
    }

    private func updateEmptyState() {
        guard isViewLoaded else { return }
        let hasRows = !rows.isEmpty || showsPlaceholders
        collectionView.setAccessibilityLabel(showsPlaceholders ? CargoPosterPlaceholders.accessibilityLabel : nil)
        scrollView.isHidden = !hasRows
        emptyLabel.isHidden = hasRows
        emptyLabel.stringValue = [emptyState.title, emptyState.detail]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int {
        showsPlaceholders ? 1 : max(sections.count, 1)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        if showsPlaceholders { return placeholderCount }
        return sections.indices.contains(section) ? sections[section].rows.count : 0
    }

    private func row(at indexPath: IndexPath) -> ListRow? {
        guard sections.indices.contains(indexPath.section) else { return nil }
        let rows = sections[indexPath.section].rows
        return rows.indices.contains(indexPath.item) ? rows[indexPath.item] : nil
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
        at indexPath: IndexPath
    ) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: Self.headerIdentifier, for: indexPath)
        let title = showsPlaceholders || !sections.indices.contains(indexPath.section) ? nil : sections[indexPath.section].title
        (view as? PosterGridHeader)?.title = title ?? ""
        return view
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.itemIdentifier, for: indexPath)
        if showsPlaceholders {
            (item as? PosterGridItem)?.configurePlaceholder()
            return item
        }
        guard let posterItem = item as? PosterGridItem, let row = row(at: indexPath) else { return item }
        posterItem.configure(with: row, isVideo: shape == .video)
        return posterItem
    }

    // Keep activation at the collection-view level. Poster cards contain an
    // image view and labels, so handling mouseUp on the card itself can leave
    // AppKit's selection/context-menu routing bypassed.
    // A click opens the title at once. An arrow-key selection only moves the
    // focus look; Return or Space opens it (#185).
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard !showsPlaceholders, let indexPath = indexPaths.first, let row = row(at: indexPath) else {
            collectionView.deselectItems(at: indexPaths)
            return
        }
        guard self.collectionView.isMouseSelecting else {
            collectionView.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
            return
        }
        collectionView.deselectItems(at: indexPaths)
        row.primaryAction?.handler()
    }

    private func openSelection() {
        guard !showsPlaceholders, let indexPath = collectionView.selectionIndexPaths.first,
              rows.indices.contains(indexPath.item) else { return }
        collectionView.deselectItems(at: [indexPath])
        rows[indexPath.item].primaryAction?.handler()
    }

    /// The context-menu key: opens the row actions of the selected card.
    private func showMenuForSelection() {
        guard !showsPlaceholders, let indexPath = collectionView.selectionIndexPaths.first,
              let item = collectionView.item(at: indexPath), let menu = item.view.menu else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 12, y: item.view.bounds.height - 12), in: item.view)
    }
}

/// Takes keyboard focus. Arrow keys move the selection, Return or Space opens
/// it and the menu key shows the row actions. Mouse clicks open at once.
private final class PosterCollectionView: NSCollectionView {
    var onOpenSelection: () -> Void = {}
    var onShowMenu: () -> Void = {}
    private(set) var isMouseSelecting = false

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        isMouseSelecting = true
        defer { isMouseSelecting = false }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 49: // Return, Enter, Space
            onOpenSelection()
        case 110: // Menu key
            onShowMenu()
        default:
            super.keyDown(with: event)
        }
    }
}

@MainActor
private final class PosterGridItem: NSCollectionViewItem, NSMenuDelegate {
    private let posterView = CargoPosterArtworkView(cornerRadius: 6, placeholderSize: 28)
    private let titleLabel = Theme.label(style: .rowTitle, wraps: true)
    private let detailLabel = Theme.label(style: .detail, wraps: false)
    private var action: RowAction?
    private var menuActions: [RowAction] = []
    private var isMenuOpen = false { didSet { updateFocus() } }
    private var posterAspect: NSLayoutConstraint!
    private var videoAspect: NSLayoutConstraint!

    /// Selection and the open context menu both show the focus treatment.
    /// Clicks still deselect at once, so only a keyboard selection stays lit.
    override var isSelected: Bool {
        didSet { updateFocus() }
    }

    private func updateFocus() {
        posterView.isFocused = isMenuOpen || isSelected
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
    }

    override func loadView() {
        let card = PosterCardView()
        view = card

        titleLabel.alignment = .center
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.alignment = .center

        let labels = NSStackView(views: [titleLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .centerX
        labels.spacing = 3
        labels.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(posterView)
        view.addSubview(labels)
        posterAspect = posterView.heightAnchor.constraint(equalTo: posterView.widthAnchor, multiplier: 1.5)
        videoAspect = posterView.heightAnchor.constraint(equalTo: posterView.widthAnchor, multiplier: 9.0 / 16.0)
        NSLayoutConstraint.activate([
            posterView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            posterView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            posterView.topAnchor.constraint(equalTo: view.topAnchor),
            posterAspect,
            labels.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            labels.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            labels.topAnchor.constraint(equalTo: posterView.bottomAnchor, constant: 8),
            labels.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor)
        ])
    }

    /// A poster-shaped blank with no title, no menu and no action (#269).
    func configurePlaceholder() {
        isMenuOpen = false
        videoAspect.isActive = false
        posterAspect.isActive = true
        posterView.load(nil, asPoster: false)
        posterView.marks = []
        action = nil
        menuActions = []
        titleLabel.stringValue = ""
        detailLabel.stringValue = ""
        detailLabel.isHidden = true
        view.setAccessibilityLabel(nil)
        installMenu()
    }

    func configure(with row: ListRow, isVideo: Bool) {
        isMenuOpen = false
        posterAspect.isActive = !isVideo
        videoAspect.isActive = isVideo
        posterView.load(row.thumbnail)
        posterView.showsMarkIcons = isVideo || row.showsMarks
        posterView.marks = row.marks
        action = row.primaryAction
        menuActions = row.menuActions
        titleLabel.stringValue = CargoNeutralizer.shown(row.title)
        detailLabel.stringValue = CargoNeutralizer.shown(row.details.first) ?? ""
        detailLabel.isHidden = row.details.first == nil
        view.setAccessibilityLabel(CargoNeutralizer.shown(row.title))
        installMenu()

    }

    private func installMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        installMenu(menu, on: view)
    }

    /// Rebuilds on every open, so Play lists the screens that are online now.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for (index, action) in menuActions.enumerated() {
            if action.isSeparatorBefore { menu.addItem(.separator()) }
            if let choices = action.choices {
                menu.addItem(CargoClosureMenuItem.play(title: action.title, choices: choices()))
                continue
            }
            if !action.children.isEmpty {
                menu.addItem(CargoClosureMenuItem.submenu(title: action.title, children: action.children) { $0.handler() })
                continue
            }
            let item = NSMenuItem(title: action.title, action: #selector(performMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.isEnabled = action.isEnabled
            if action.isDestructive {
                item.attributedTitle = NSAttributedString(string: action.title, attributes: [.foregroundColor: NSColor.systemRed])
            }
            menu.addItem(item)
        }
    }

    private func installMenu(_ menu: NSMenu, on view: NSView) {
        view.menu = menu
        for subview in view.subviews {
            installMenu(menu, on: subview)
        }
    }

    @objc private func performMenuAction(_ sender: NSMenuItem) {
        guard menuActions.indices.contains(sender.tag) else { return }
        let action = menuActions[sender.tag]
        guard action.isEnabled else { return }
        if let confirmation = action.confirmation {
            let alert = NSAlert()
            alert.messageText = confirmation.message
            alert.informativeText = confirmation.detail
            alert.addButton(withTitle: confirmation.button)
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        action.handler()
    }
}

/// The title of one section in the grid, styled like the list's group rows.
private final class PosterGridHeader: NSView, NSCollectionViewElement {
    private let label = Theme.label(style: .sectionHeader)

    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private final class PosterCardView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
