import AppKit
import CargoRemoteKit

/// Compact, sortable multi-column table for a person's filmography on macOS.
@MainActor
final class PersonFilmographyTableController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    struct Entry: Equatable {
        let row: CargoPersonCreditRow
        let marks: [CargoTitleMark]
        let watchedNote: String?
    }

    private enum ColumnID {
        static let year = NSUserInterfaceItemIdentifier(CargoPersonCreditSortColumn.year.rawValue)
        static let title = NSUserInterfaceItemIdentifier(CargoPersonCreditSortColumn.title.rawValue)
        static let type = NSUserInterfaceItemIdentifier(CargoPersonCreditSortColumn.type.rawValue)
        static let role = NSUserInterfaceItemIdentifier(CargoPersonCreditSortColumn.role.rawValue)
        static let rating = NSUserInterfaceItemIdentifier(CargoPersonCreditSortColumn.rating.rawValue)
    }

    private let tableView = FilmographyTableView()
    private let scrollView = NSScrollView()
    private let emptyStateView = NSStackView()
    private let emptySymbolView = NSImageView()
    private let emptyTitleLabel = Theme.label(style: .body, color: .secondaryLabelColor)
    private let emptyDetailLabel = Theme.label(style: .detail, wraps: true)
    private let contextMenu = NSMenu()

    private var sourceEntries: [Entry] = []
    private(set) var displayedEntries: [Entry] = []
    private var menuActions: [RowAction] = []
    private var isUpdatingSortDescriptors = false

    private(set) var sortColumn: CargoPersonCreditSortColumn = .year
    private(set) var sortAscending = false
    var tableViewForTesting: NSTableView { tableView }

    var onOpen: ((CargoIMDbLiteSearchHit) -> Void)?
    var menuProvider: ((CargoIMDbLiteSearchHit) -> [RowAction])?

    var emptyState = EmptyState(symbol: "person.2", title: "No credits found") {
        didSet { updateEmptyState() }
    }

    override func loadView() {
        view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false

        configureColumns()
        tableView.style = .inset
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = 40
        tableView.intercellSpacing = NSSize(width: 8, height: 2)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.gridStyleMask = []
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick(_:))
        tableView.onActivateSelection = { [weak self] in self?.openSelectedEntry() }
        tableView.menu = contextMenu
        contextMenu.delegate = self
        syncSortDescriptors()

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = true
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

    private func configureColumns() {
        let year = NSTableColumn(identifier: ColumnID.year)
        year.title = "Year"
        year.width = 56
        year.minWidth = 48
        year.maxWidth = 72
        year.resizingMask = .userResizingMask
        year.sortDescriptorPrototype = NSSortDescriptor(key: CargoPersonCreditSortColumn.year.rawValue, ascending: false)

        let title = NSTableColumn(identifier: ColumnID.title)
        title.title = "Title"
        title.width = 280
        title.minWidth = 150
        title.resizingMask = [.autoresizingMask, .userResizingMask]
        title.sortDescriptorPrototype = NSSortDescriptor(key: CargoPersonCreditSortColumn.title.rawValue, ascending: true)

        let type = NSTableColumn(identifier: ColumnID.type)
        type.title = "Type"
        type.width = 58
        type.minWidth = 50
        type.maxWidth = 74
        type.resizingMask = .userResizingMask
        type.sortDescriptorPrototype = NSSortDescriptor(key: CargoPersonCreditSortColumn.type.rawValue, ascending: true)

        let role = NSTableColumn(identifier: ColumnID.role)
        role.title = "Role"
        role.width = 220
        role.minWidth = 110
        role.resizingMask = [.autoresizingMask, .userResizingMask]
        role.sortDescriptorPrototype = NSSortDescriptor(key: CargoPersonCreditSortColumn.role.rawValue, ascending: true)

        let rating = NSTableColumn(identifier: ColumnID.rating)
        rating.title = "Rating"
        rating.width = 64
        rating.minWidth = 54
        rating.maxWidth = 78
        rating.resizingMask = .userResizingMask
        rating.sortDescriptorPrototype = NSSortDescriptor(key: CargoPersonCreditSortColumn.rating.rawValue, ascending: false)

        for column in [year, title, type, role, rating] {
            tableView.addTableColumn(column)
        }
    }

    func resetSort() {
        sortColumn = .year
        sortAscending = false
        syncSortDescriptors()
        resortAndReload(preservingSelection: true)
    }

    func apply(_ entries: [Entry]) {
        sourceEntries = entries
        resortAndReload(preservingSelection: true)
    }

    private func syncSortDescriptors() {
        isUpdatingSortDescriptors = true
        tableView.sortDescriptors = [NSSortDescriptor(key: sortColumn.rawValue, ascending: sortAscending)]
        isUpdatingSortDescriptors = false
    }

    private func resortAndReload(preservingSelection: Bool) {
        let selectedID = preservingSelection ? entry(at: tableView.selectedRow)?.row.id : nil
        let sorted = sortedEntries(from: sourceEntries)
        guard sorted != displayedEntries else {
            updateEmptyState()
            return
        }
        displayedEntries = sorted
        tableView.reloadData()
        if let selectedID, let index = displayedEntries.firstIndex(where: { $0.row.id == selectedID }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        updateEmptyState()
    }

    private func sortedEntries(from entries: [Entry]) -> [Entry] {
        let byID = Dictionary(entries.map { ($0.row.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sortedRows = CargoPersonCreditRow.sort(entries.map(\.row), by: sortColumn, ascending: sortAscending)
        return sortedRows.compactMap { byID[$0.id] }
    }

    private func entry(at index: Int) -> Entry? {
        displayedEntries.indices.contains(index) ? displayedEntries[index] : nil
    }

    private func updateEmptyState() {
        emptySymbolView.image = Theme.symbol(emptyState.symbol, pointSize: 36, weight: .light)
        emptyTitleLabel.stringValue = emptyState.title
        emptyDetailLabel.stringValue = emptyState.detail ?? ""
        emptyDetailLabel.isHidden = emptyState.detail == nil
        let isEmpty = displayedEntries.isEmpty
        emptyStateView.isHidden = !isEmpty
        scrollView.isHidden = isEmpty
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedEntries.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        CargoSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isUpdatingSortDescriptors, let primary = tableView.sortDescriptors.first,
              let key = primary.key, let column = CargoPersonCreditSortColumn(rawValue: key) else { return }
        guard column != sortColumn || primary.ascending != sortAscending else { return }
        sortColumn = column
        sortAscending = primary.ascending
        resortAndReload(preservingSelection: true)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard let tableColumn, displayedEntries.indices.contains(index) else { return nil }
        let entry = displayedEntries[index]
        switch tableColumn.identifier {
        case ColumnID.title:
            let identifier = NSUserInterfaceItemIdentifier("PersonTitleCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? FilmographyTitleCellView
                ?? FilmographyTitleCellView(identifier: identifier)
            cell.configure(with: entry)
            return cell
        case ColumnID.year:
            let cell = makeTextCell(identifier: "PersonYearCell", alignment: .right, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
            cell.configure(text: entry.row.yearText, color: entry.row.credit.title.year ?? 0 > 0 ? .secondaryLabelColor : .tertiaryLabelColor)
            return cell
        case ColumnID.type:
            let cell = makeTextCell(identifier: "PersonTypeCell", alignment: .left, font: .systemFont(ofSize: 12, weight: .medium))
            cell.configure(text: entry.row.typeLabel, color: .secondaryLabelColor)
            return cell
        case ColumnID.role:
            let cell = makeTextCell(identifier: "PersonRoleCell", alignment: .left, font: .systemFont(ofSize: 12))
            cell.configure(
                text: entry.row.roleText,
                color: entry.row.roleText.isEmpty ? .tertiaryLabelColor : .secondaryLabelColor,
                toolTip: entry.row.roleText.isEmpty ? nil : entry.row.roleText
            )
            return cell
        case ColumnID.rating:
            let cell = makeTextCell(identifier: "PersonRatingCell", alignment: .right, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
            let rating = entry.row.credit.title.tmdbRating ?? 0
            cell.configureRating(text: entry.row.ratingText, hasRating: rating > 0)
            return cell
        default:
            return nil
        }
    }

    private func makeTextCell(identifier: String, alignment: NSTextAlignment, font: NSFont) -> FilmographyTextCellView {
        let id = NSUserInterfaceItemIdentifier(identifier)
        return tableView.makeView(withIdentifier: id, owner: nil) as? FilmographyTextCellView
            ?? FilmographyTextCellView(identifier: id, alignment: alignment, font: font)
    }

    @objc private func handleDoubleClick(_ sender: Any?) {
        guard let entry = entry(at: tableView.clickedRow) else { return }
        onOpen?(entry.row.credit.title)
    }

    private func openSelectedEntry() {
        guard let entry = entry(at: tableView.selectedRow) else { return }
        onOpen?(entry.row.credit.title)
    }

    // MARK: - Context menu

    private var targetEntry: Entry? {
        let clicked = tableView.clickedRow
        if let clickedEntry = entry(at: clicked) { return clickedEntry }
        return entry(at: tableView.selectedRow)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menuActions = []
        guard let target = targetEntry, let actions = menuProvider?(target.row.credit.title) else { return }
        menuActions = actions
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
                    self?.perform(child)
                })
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

    @objc private func performMenuAction(_ sender: NSMenuItem) {
        guard menuActions.indices.contains(sender.tag) else { return }
        perform(menuActions[sender.tag])
    }

    private func perform(_ action: RowAction) {
        if let confirmation = action.confirmation {
            let alert = NSAlert()
            alert.messageText = confirmation.message
            alert.informativeText = confirmation.detail
            alert.addButton(withTitle: confirmation.button)
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = action.isDestructive
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        action.handler()
    }
}

private final class FilmographyTableView: NSTableView {
    var onActivateSelection: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), selectedRow >= 0 {
            onActivateSelection()
            return
        }
        super.keyDown(with: event)
    }
}

private final class FilmographyTitleCellView: NSTableCellView {
    private let posterView = CargoPosterArtworkView(cornerRadius: 3, placeholderSize: 10)
    private let titleLabel = Theme.label(style: .rowTitle, lineBreak: .byTruncatingTail)
    private let marksStack = NSStackView()
    private let titleRow = NSStackView()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        posterView.setContentHuggingPriority(.required, for: .horizontal)
        posterView.setContentHuggingPriority(.required, for: .vertical)
        addSubview(posterView)

        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        marksStack.orientation = .horizontal
        marksStack.alignment = .centerY
        marksStack.spacing = 4
        marksStack.setContentHuggingPriority(.required, for: .horizontal)
        marksStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6
        titleRow.detachesHiddenViews = true
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.addArrangedSubview(titleLabel)
        titleRow.addArrangedSubview(marksStack)
        addSubview(titleRow)

        NSLayoutConstraint.activate([
            posterView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            posterView.centerYAnchor.constraint(equalTo: centerYAnchor),
            posterView.widthAnchor.constraint(equalToConstant: 22),
            posterView.heightAnchor.constraint(equalToConstant: 33),
            titleRow.leadingAnchor.constraint(equalTo: posterView.trailingAnchor, constant: 8),
            titleRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            titleRow.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(with entry: PersonFilmographyTableController.Entry) {
        let hit = entry.row.credit.title
        posterView.load(hit.posterURL.flatMap(URL.init(string:)), asPoster: true)
        titleLabel.stringValue = hit.title

        marksStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for mark in entry.marks {
            marksStack.addArrangedSubview(markIcon(for: mark, watchedNote: entry.watchedNote))
        }
        marksStack.isHidden = entry.marks.isEmpty
    }

    private func markIcon(for mark: CargoTitleMark, watchedNote: String?) -> NSView {
        let icon = NSImageView()
        icon.image = Theme.symbol(mark.symbolName, pointSize: 11, weight: .semibold)
        icon.contentTintColor = mark == .notInterested ? .tertiaryLabelColor : Theme.accentColor
        icon.toolTip = (mark == .watched ? watchedNote : nil) ?? mark.label
        icon.setAccessibilityLabel(mark.label)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 12).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 12).isActive = true
        return icon
    }
}

private final class FilmographyTextCellView: NSTableCellView {
    private let label = Theme.label(style: .detail, lineBreak: .byTruncatingTail)
    private var ratingDisplay: (text: String, hasRating: Bool)?

    init(identifier: NSUserInterfaceItemIdentifier, alignment: NSTextAlignment, font: NSFont) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = font
        label.alignment = alignment
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, color: NSColor, toolTip: String? = nil) {
        ratingDisplay = nil
        label.stringValue = text
        label.textColor = color
        self.toolTip = toolTip
    }

    func configureRating(text: String, hasRating: Bool) {
        ratingDisplay = (text, hasRating)
        self.toolTip = nil
        applyRating()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyRating()
    }

    private func applyRating() {
        guard let ratingDisplay else { return }
        if ratingDisplay.hasRating {
            let font = label.font ?? .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            let formatted = NSMutableAttributedString(
                string: "★ ",
                attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: Theme.accentColor]
            )
            formatted.append(NSAttributedString(
                string: ratingDisplay.text,
                attributes: [.font: font, .foregroundColor: NSColor.labelColor]
            ))
            label.attributedStringValue = formatted
        } else {
            label.stringValue = ratingDisplay.text
            label.textColor = .tertiaryLabelColor
        }
    }
}
