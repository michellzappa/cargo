import AppKit
import CargoRemoteKit

/// Poster-card presentation for catalog rows. The list remains the canonical
/// presentation; this controller is only used by pages that opt into cards.
@MainActor
final class PosterGridViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private static let itemIdentifier = NSUserInterfaceItemIdentifier("PosterGridItem")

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
    private let collectionView = NSCollectionView()
    private let emptyLabel = Theme.label(style: .body, color: .secondaryLabelColor, wraps: true)
    private var rows: [ListRow] = []
    private var renderKey: [RowRenderKey] = []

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

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 156, height: 282)
        layout.minimumInteritemSpacing = 18
        layout.minimumLineSpacing = 22
        layout.sectionInset = NSEdgeInsets(top: 18, left: 18, bottom: 24, right: 18)

        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(PosterGridItem.self, forItemWithIdentifier: Self.itemIdentifier)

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
        self.rows = rows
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
        if oldRenderKey.isEmpty || newRenderKey.isEmpty {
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

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        showsPlaceholders ? placeholderCount : rows.count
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
        guard let posterItem = item as? PosterGridItem, rows.indices.contains(indexPath.item) else { return item }
        posterItem.configure(with: rows[indexPath.item])
        return posterItem
    }

    // Keep activation at the collection-view level. Poster cards contain an
    // image view and labels, so handling mouseUp on the card itself can leave
    // AppKit's selection/context-menu routing bypassed.
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard !showsPlaceholders, let indexPath = indexPaths.first, rows.indices.contains(indexPath.item) else {
            collectionView.deselectItems(at: indexPaths)
            return
        }
        collectionView.deselectItems(at: indexPaths)
        rows[indexPath.item].primaryAction?.handler()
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
        NSLayoutConstraint.activate([
            posterView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            posterView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            posterView.topAnchor.constraint(equalTo: view.topAnchor),
            posterView.heightAnchor.constraint(equalTo: posterView.widthAnchor, multiplier: 1.5),
            labels.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            labels.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            labels.topAnchor.constraint(equalTo: posterView.bottomAnchor, constant: 8),
            labels.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor)
        ])
    }

    /// A poster-shaped blank with no title, no menu and no action (#269).
    func configurePlaceholder() {
        isMenuOpen = false
        posterView.load(nil, asPoster: false)
        posterView.marks = []
        action = nil
        menuActions = []
        titleLabel.stringValue = ""
        detailLabel.stringValue = ""
        detailLabel.isHidden = true
        view.toolTip = nil
        installMenu()
    }

    func configure(with row: ListRow) {
        isMenuOpen = false
        posterView.load(row.thumbnail)
        posterView.marks = row.marks
        action = row.primaryAction
        menuActions = row.menuActions
        titleLabel.stringValue = row.title
        detailLabel.stringValue = row.details.first ?? ""
        detailLabel.isHidden = row.details.first == nil
        view.toolTip = row.title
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

private final class PosterCardView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
