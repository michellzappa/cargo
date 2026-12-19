import AppKit
import CargoRemoteKit

/// One action a row offers — as the trailing button, in the context menu, or both.
struct RowAction {
    /// Asked once before the handler runs — once for the whole selection when
    /// several rows are selected, so a multi-delete is one dialog, not ten.
    struct Confirmation {
        let message: String
        let detail: String
        let button: String
        /// Message when applied to several rows; `%d` is the count.
        var pluralMessage: String? = nil
    }

    let title: String
    var isDestructive = false
    var isEnabled = true
    var isSeparatorBefore = false
    var confirmation: Confirmation? = nil
    /// Set for Play. The menu offers these instead of running `handler`.
    var choices: (@MainActor () -> [CargoPlayChoice])? = nil
    /// Set for a submenu such as Watch Status. The menu shows the children and ignores `handler`.
    var children: [RowAction] = []
    let handler: @MainActor () -> Void

    static func separator() -> RowAction {
        RowAction(title: "", isSeparatorBefore: true) {}
    }
}

extension Collection where Element == RowAction {
    /// The enabled action with this title. It also looks inside submenus.
    func action(titled title: String) -> RowAction? {
        for action in self {
            if action.title == title, action.isEnabled { return action }
            if let child = action.children.action(titled: title) { return child }
        }
        return nil
    }
}

/// Everything a list needs to draw one row. Pages build these; the table renders them.
struct ListRow {
    let id: String
    let title: String
    var titleColor: NSColor? = nil
    var details: [String] = []
    var summary: String? = nil
    var badge: StatusBadge? = nil
    var progress: Double? = nil
    /// Poster/artwork shown at the leading edge, loaded lazily.
    var thumbnail: URL? = nil
    var reservesPosterSlot = false
    /// A 16:9 video thumbnail (YouTube, local video) instead of a 2:3 poster. The list draws it wide,
    /// and a poster grid whose rows are all wide draws video cards.
    var isWideThumbnail = false
    var marks: [CargoTitleMark] = []
    /// True only where the marks are the point of a poster grid: the Add Series picker.
    var showsMarks = false
    /// Release chips (resolution, HDR, codec) under the title, from `CargoReleaseDisplay.chips`.
    var chips: [CargoReleaseDisplay.Chip] = []
    var primaryAction: RowAction? = nil
    var menuActions: [RowAction] = []
}

struct ListSection {
    var title: String? = nil
    var rows: [ListRow]
}

struct EmptyState {
    let symbol: String
    let title: String
    var detail: String? = nil
}

extension EmptyState {
    /// An empty list from the shared catalog (`CargoEmptyState.make`).
    init(_ state: CargoEmptyState) {
        self.init(symbol: state.symbol, title: state.title, detail: state.detail)
    }

    init(_ list: CargoEmptyList, _ context: CargoEmptyContext = CargoEmptyContext()) {
        self.init(CargoEmptyState.make(list, context))
    }
}

/// Native table-backed list shared by every page: inset style, automatic row heights,
/// group rows for sections, context menus, double-click → primary action, empty state.
@MainActor
final class ListTableViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum Item {
        case header(String)
        case row(ListRow)
    }

    /// The parts of a row that are visible in the table. Row actions contain
    /// closures, so comparing ListRow values directly is not possible. Keeping
    /// this small render key lets coordinator notifications update the model
    /// without tearing down an unchanged table (and its loaded thumbnails).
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
        let details: [String]
        let summary: String?
        let badge: StatusBadge?
        let marks: [CargoTitleMark]
        let showsMarks: Bool
        let chips: [CargoReleaseDisplay.Chip]
        let progress: Double?
        let thumbnail: URL?
        let reservesPosterSlot: Bool
        let isWideThumbnail: Bool
        let primaryAction: ActionRenderKey?
        let menuActions: [ActionRenderKey]
    }

    private enum ItemRenderKey: Equatable {
        case header(String)
        case row(RowRenderKey)
    }

    private let tableView = ListTableView()
    private let scrollView = NSScrollView()
    private let emptyStateView = NSStackView()
    private let emptySymbolView = NSImageView()
    private let emptyTitleLabel = Theme.label(style: .body, color: .secondaryLabelColor)
    private let emptyDetailLabel = Theme.label(style: .detail, wraps: true)
    private let contextMenu = NSMenu()
    private var items: [Item] = []
    private var renderKey: [ItemRenderKey] = []
    private var menuActions: [RowAction] = []

    var onScroll: (() -> Void)?
    var isNearScrollEnd: Bool { scrollView.isNearDocumentEnd }

    var emptyState = EmptyState(symbol: "tray", title: "Nothing here") {
        didSet { updateEmptyState() }
    }
    /// Shown when right-clicking empty space (e.g. Refresh, Add transfer).
    var listActions: [RowAction] = []

    override func loadView() {
        view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ListColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .inset
        tableView.usesAutomaticRowHeights = true
        tableView.rowHeight = 44
        tableView.intercellSpacing = NSSize(width: 0, height: 4)
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        // Actions apply to every selected row; ⌫ runs the destructive one.
        tableView.allowsMultipleSelection = true
        tableView.onDeleteKey = { [weak self] in self?.performDestructiveActionOnSelection() }
        tableView.onReturnKey = { [weak self] in self?.performPrimaryActionOnSelection() }
        tableView.onMenuKey = { [weak self] in self?.showMenuForSelection() }
        tableView.floatsGroupRows = false
        tableView.gridStyleMask = []
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick(_:))
        tableView.menu = contextMenu
        contextMenu.delegate = self

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.observeBoundsChanges(self, action: #selector(didScroll))
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        emptySymbolView.symbolConfiguration = .init(pointSize: 36, weight: .light)
        emptySymbolView.contentTintColor = .tertiaryLabelColor
        emptyTitleLabel.alignment = .center
        emptyDetailLabel.alignment = .center
        emptyDetailLabel.preferredMaxLayoutWidth = 360
        emptyStateView.orientation = .vertical
        emptyStateView.alignment = .centerX
        emptyStateView.spacing = 8
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addArrangedSubview(emptySymbolView)
        emptyStateView.addArrangedSubview(emptyTitleLabel)
        emptyStateView.addArrangedSubview(emptyDetailLabel)
        emptyStateView.setCustomSpacing(14, after: emptySymbolView)
        view.addSubview(emptyStateView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            emptyStateView.widthAnchor.constraint(lessThanOrEqualToConstant: 380)
        ])
        updateEmptyState()
    }

    // MARK: - Data

    @objc private func didScroll() {
        onScroll?()
    }

    func apply(_ sections: [ListSection]) {
        let selectedID = selectedRow?.id
        let newItems = sections.flatMap { section -> [Item] in
            guard !section.rows.isEmpty else { return [] }
            var result: [Item] = []
            if let title = section.title { result.append(.header(title)) }
            result.append(contentsOf: section.rows.map(Item.row))
            return result
        }
        let newRenderKey = newItems.map(renderKey(for:))
        items = newItems

        // A coordinator update is often unrelated to this page. Avoid
        // reloadData in that case; rebuilding the table causes a visible flash
        // and clears the window in which poster thumbnails are displayed.
        guard newRenderKey != renderKey else {
            updateEmptyState()
            return
        }
        let oldRenderKey = renderKey
        renderKey = newRenderKey
        if !oldRenderKey.isEmpty, newRenderKey.starts(with: oldRenderKey) {
            tableView.insertRows(at: IndexSet(oldRenderKey.count..<newRenderKey.count), withAnimation: [])
            updateEmptyState()
            return
        }
        // Rows that only leave fade out. Anything else rebuilds the table.
        if let removed = CargoRemovals.indexes(from: oldRenderKey, to: newRenderKey), !newRenderKey.isEmpty {
            tableView.removeRows(at: removed, withAnimation: .effectFade)
            updateEmptyState()
            return
        }
        tableView.reloadData()
        if let selectedID, let index = items.firstIndex(where: {
            if case .row(let row) = $0 { return row.id == selectedID }
            return false
        }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        updateEmptyState()
    }

    private func renderKey(for item: Item) -> ItemRenderKey {
        switch item {
        case .header(let title):
            return .header(title)
        case .row(let row):
            func key(for action: RowAction) -> ActionRenderKey {
                ActionRenderKey(
                    title: action.title,
                    isDestructive: action.isDestructive,
                    isEnabled: action.isEnabled,
                    isSeparatorBefore: action.isSeparatorBefore,
                    children: action.children.map(key)
                )
            }
            return .row(RowRenderKey(
                id: row.id,
                title: row.title,
                details: row.details,
                summary: row.summary,
                badge: row.badge,
                marks: row.marks,
                showsMarks: row.showsMarks,
                chips: row.chips,
                progress: row.progress,
                thumbnail: row.thumbnail,
                reservesPosterSlot: row.reservesPosterSlot,
                isWideThumbnail: row.isWideThumbnail,
                primaryAction: row.primaryAction.map(key),
                menuActions: row.menuActions.map(key)
            ))
        }
    }

    private var selectedRow: ListRow? {
        row(at: tableView.selectedRow)
    }

    private func row(at index: Int) -> ListRow? {
        guard items.indices.contains(index), case .row(let row) = items[index] else { return nil }
        return row
    }

    private func updateEmptyState() {
        emptySymbolView.image = Theme.symbol(emptyState.symbol, pointSize: 36, weight: .light)
        emptyTitleLabel.stringValue = emptyState.title
        emptyDetailLabel.stringValue = emptyState.detail ?? ""
        emptyDetailLabel.isHidden = emptyState.detail == nil
        let isEmpty = items.isEmpty
        emptyStateView.isHidden = !isEmpty
        scrollView.isHidden = isEmpty
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = items[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !self.tableView(tableView, isGroupRow: row)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        CargoSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        switch items[index] {
        case .header(let title):
            let identifier = NSUserInterfaceItemIdentifier("SectionHeader")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SectionHeaderCellView
                ?? SectionHeaderCellView(identifier: identifier)
            cell.title = title
            return cell
        case .row(let row):
            let identifier = NSUserInterfaceItemIdentifier("ListCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? ListCellView
                ?? ListCellView(identifier: identifier)
            cell.configure(with: row)
            return cell
        }
    }

    @objc private func handleDoubleClick(_ sender: Any?) {
        guard let row = row(at: tableView.clickedRow), let action = row.primaryAction, action.isEnabled else { return }
        action.handler()
    }

    // MARK: - Context menu

    /// The rows an action applies to: the whole selection when the clicked
    /// row is part of it, otherwise just the clicked row.
    private var targetRows: [ListRow] {
        let clicked = tableView.clickedRow
        let selected = tableView.selectedRowIndexes
        let indexes = clicked >= 0 && !selected.contains(clicked) ? IndexSet(integer: clicked) : selected
        return indexes.compactMap(row(at:))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let rows = targetRows
        guard let first = rows.first else {
            menuActions = listActions
            build(menu, from: menuActions, count: 1)
            return
        }
        // Only actions every selected row offers, so a mixed selection can't do the wrong thing.
        // Play takes one row.
        menuActions = first.menuActions.filter { action in
            (action.choices == nil || rows.count == 1) && rows.allSatisfy { row in row.menuActions.contains { $0.title == action.title } }
        }
        build(menu, from: menuActions, count: rows.count)
    }

    private func build(_ menu: NSMenu, from actions: [RowAction], count: Int) {
        for (index, action) in actions.enumerated() {
            if action.isSeparatorBefore {
                menu.addItem(.separator())
                if action.title.isEmpty { continue }
            }
            if let choices = action.choices {
                menu.addItem(CargoClosureMenuItem.play(title: action.title, choices: choices()))
                continue
            }
            if !action.children.isEmpty {
                menu.addItem(CargoClosureMenuItem.submenu(title: action.title, children: action.children) { [weak self] child in
                    guard let self else { return }
                    let rows = self.targetRows
                    if rows.isEmpty { child.handler() } else { self.perform(child, on: rows) }
                })
                continue
            }
            let title = count > 1 ? "\(action.title)  (\(count))" : action.title
            let item = NSMenuItem(title: title, action: #selector(performMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.isEnabled = action.isEnabled
            if action.isDestructive {
                item.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.systemRed])
            }
            menu.addItem(item)
        }
    }

    @objc private func performMenuAction(_ sender: NSMenuItem) {
        guard menuActions.indices.contains(sender.tag) else { return }
        let template = menuActions[sender.tag]
        let rows = targetRows
        guard !rows.isEmpty else {
            template.handler()
            return
        }
        perform(template, on: rows)
    }

    private func perform(_ template: RowAction, on rows: [ListRow]) {
        let actions = rows.compactMap { row in row.menuActions.action(titled: template.title) }
        guard !actions.isEmpty else { return }
        if let confirmation = template.confirmation {
            let alert = NSAlert()
            alert.messageText = actions.count > 1
                ? String(format: confirmation.pluralMessage ?? "%d items: \(confirmation.message)", actions.count)
                : confirmation.message
            alert.informativeText = confirmation.detail
            alert.addButton(withTitle: confirmation.button)
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = template.isDestructive
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        for action in actions { action.handler() }
    }

    /// The table itself, for the key view loop (#185).
    var keyView: NSView { tableView }

    /// Return runs the primary action of the selected row, as a double click does.
    private func performPrimaryActionOnSelection() {
        guard tableView.selectedRowIndexes.count == 1, let row = selectedRow,
              let action = row.primaryAction, action.isEnabled else { return }
        action.handler()
    }

    /// The context-menu key: opens the row actions under the selected row.
    private func showMenuForSelection() {
        let index = tableView.selectedRow
        guard index >= 0 else { return }
        let rect = tableView.rect(ofRow: index)
        contextMenu.popUp(positioning: nil, at: NSPoint(x: rect.minX + 24, y: rect.maxY), in: tableView)
    }

    private func performDestructiveActionOnSelection() {
        let rows = tableView.selectedRowIndexes.compactMap(row(at:))
        guard let first = rows.first,
              let template = first.menuActions.first(where: { $0.isDestructive && $0.isEnabled })
        else { return }
        perform(template, on: rows)
    }
}

enum CargoRemovals {
    /// The old positions that disappeared, when `new` is `old` minus some items.
    static func indexes<Key: Equatable>(from old: [Key], to new: [Key]) -> IndexSet? {
        guard new.count < old.count else { return nil }
        var removed = IndexSet()
        var next = 0
        for (index, key) in old.enumerated() {
            if next < new.count, new[next] == key { next += 1 } else { removed.insert(index) }
        }
        return next == new.count ? removed : nil
    }
}

/// Forwards ⌫ / ⌦ so the list can run the row's destructive action. Return
/// runs the primary action. The menu key shows the row actions.
private final class ListTableView: NSTableView {
    var onDeleteKey: () -> Void = {}
    var onReturnKey: () -> Void = {}
    var onMenuKey: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        guard selectedRow >= 0 else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 51, 117: onDeleteKey()
        case 36, 76: onReturnKey() // Return, Enter
        case 110: onMenuKey() // Menu key
        default: super.keyDown(with: event)
        }
    }
}

// MARK: - Cells

private final class SectionHeaderCellView: NSTableCellView {
    private let label = Theme.label(style: .sectionHeader, color: .secondaryLabelColor)

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }
}

private final class ListCellView: NSTableCellView {
    private let titleLabel = Theme.label(style: .rowTitle)
    private let badgeView = StatusBadgeView()
    private let detailLabels = (0..<3).map { _ in Theme.label(style: .detail, lineBreak: .byTruncatingMiddle) }
    private let summaryLabel = Theme.label(style: .detail, wraps: true)
    private let progressIndicator = CargoProgressBar()
    private let chipRow = NSStackView()
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private let textStack = NSStackView()
    private let thumbnailView = CargoPosterArtworkView(cornerRadius: 4, placeholderSize: 14)
    private var thumbnailLeading: NSLayoutConstraint!
    private var thumbnailWidth: NSLayoutConstraint!
    private var thumbnailHeight: NSLayoutConstraint!
    private var action: RowAction?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        thumbnailView.setContentHuggingPriority(.required, for: .vertical)
        thumbnailView.setContentCompressionResistancePriority(.init(1), for: .vertical)
        thumbnailView.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        addSubview(thumbnailView)

        let titleRow = NSStackView(views: [titleLabel, badgeView])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 8
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        progressIndicator.setAccessibilityLabel("Progress")

        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.addArrangedSubview(titleRow)
        chipRow.orientation = .horizontal
        chipRow.spacing = 4
        chipRow.isHidden = true
        textStack.addArrangedSubview(chipRow)
        textStack.addArrangedSubview(progressIndicator)
        detailLabels.forEach(textStack.addArrangedSubview)
        summaryLabel.maximumNumberOfLines = 2
        textStack.addArrangedSubview(summaryLabel)
        titleRow.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true
        progressIndicator.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true
        detailLabels.forEach { $0.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true }
        summaryLabel.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true

        actionButton.bezelStyle = .rounded
        actionButton.controlSize = .small
        actionButton.target = self
        actionButton.action = #selector(performAction(_:))
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        textStack.setContentHuggingPriority(.init(1), for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addSubview(textStack)
        addSubview(actionButton)
        thumbnailWidth = thumbnailView.widthAnchor.constraint(equalToConstant: 0)
        thumbnailHeight = thumbnailView.heightAnchor.constraint(equalToConstant: 0)
        thumbnailLeading = textStack.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: 0)
        NSLayoutConstraint.activate([
            thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            thumbnailView.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnailView.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
            thumbnailView.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6),
            thumbnailHeight,
            thumbnailWidth,
            thumbnailLeading,
            textStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionButton.leadingAnchor.constraint(equalTo: textStack.trailingAnchor, constant: 12),
            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            actionButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(with row: ListRow) {
        let showsThumbnail = row.reservesPosterSlot || row.thumbnail != nil
        thumbnailWidth.constant = showsThumbnail ? (row.isWideThumbnail ? 96 : 40) : 0
        thumbnailHeight.constant = showsThumbnail ? (row.isWideThumbnail ? 54 : 60) : 0
        thumbnailLeading.constant = showsThumbnail ? 10 : 0
        thumbnailView.isHidden = !showsThumbnail
        // A wide thumbnail fills its 16:9 frame, which also crops the black bars of a 4:3 YouTube image.
        thumbnailView.load(row.thumbnail, asPoster: row.reservesPosterSlot || row.isWideThumbnail)
        thumbnailView.showsMarkIcons = row.isWideThumbnail || row.showsMarks
        thumbnailView.marks = row.marks
        titleLabel.stringValue = CargoNeutralizer.shown(row.title)
        titleLabel.textColor = row.titleColor ?? Theme.LabelStyle.rowTitle.color
        badgeView.badge = row.badge

        chipRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        row.chips.forEach { chipRow.addArrangedSubview(ReleaseChipView(chip: $0)) }
        chipRow.isHidden = row.chips.isEmpty

        for (index, label) in detailLabels.enumerated() {
            if row.details.indices.contains(index) {
                label.stringValue = CargoNeutralizer.shown(row.details[index])
                label.isHidden = false
            } else {
                label.isHidden = true
            }
        }

        if let summary = row.summary, !summary.isEmpty {
            summaryLabel.stringValue = CargoNeutralizer.shown(summary)
            summaryLabel.isHidden = false
        } else {
            summaryLabel.stringValue = ""
            summaryLabel.isHidden = true
        }

        if let progress = row.progress {
            progressIndicator.fraction = progress
            progressIndicator.isHidden = false
        } else {
            progressIndicator.isHidden = true
        }

        action = row.primaryAction
        if let action = row.primaryAction {
            actionButton.title = action.title
            actionButton.isEnabled = action.isEnabled
            actionButton.hasDestructiveAction = action.isDestructive
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
        }
    }

    @objc private func performAction(_ sender: Any?) {
        action?.handler()
    }
}

/// One release chip in a capsule, coloured by kind as on the iPhone and Apple TV: HDR orange, the
/// resolution neutral in bold, the rest grey.
private final class ReleaseChipView: NSView {
    init(chip: CargoReleaseDisplay.Chip) {
        super.init(frame: .zero)
        let label = Theme.label(chip.text, style: .detail)
        label.font = .systemFont(ofSize: 11, weight: chip.kind == .plain ? .regular : .semibold)
        let tint: NSColor = switch chip.kind {
        case .highlight: .systemOrange
        case .resolution, .plain: .secondaryLabelColor
        }
        label.textColor = switch chip.kind {
        case .resolution: .labelColor
        case .highlight: tint
        case .plain: .secondaryLabelColor
        }
        label.translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = tint.withAlphaComponent(0.15).cgColor
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1)
        ])
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

extension NSScrollView {
    func observeBoundsChanges(_ observer: Any, action: Selector) {
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            observer, selector: action, name: NSView.boundsDidChangeNotification, object: contentView
        )
    }

    var isNearDocumentEnd: Bool {
        guard let documentView, contentView.bounds.height > 0 else { return false }
        let visible = documentVisibleRect
        let distance = documentView.isFlipped
            ? documentView.bounds.maxY - visible.maxY
            : visible.minY - documentView.bounds.minY
        return distance <= 220
    }
}
