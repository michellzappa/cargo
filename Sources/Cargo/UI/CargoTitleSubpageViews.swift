import AppKit
import CargoRemoteKit

/// The Trivia, Connections and Production Companies rows of the Mac title page (cargo#485). Each row
/// shows its name and count (`CargoTitleSubpage.rowTitle`) and opens its own page. A row with no
/// items does not show. The page sets the counts as the loads finish.
@MainActor
final class CargoTitleSubpageRowsView: NSStackView {
    /// Opens the page of a row.
    var onOpen: ((CargoTitleSubpage) -> Void)?

    private var counts: [CargoTitleSubpage: Int] = [:]

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        translatesAutoresizingMaskIntoConstraints = false
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Sets the count of one row. Zero hides the row.
    func setCount(_ count: Int, for page: CargoTitleSubpage) {
        guard counts[page] != count else { return }
        counts[page] = count
        rebuild()
    }

    private func rebuild() {
        arrangedSubviews.forEach {
            removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for page in CargoTitleSubpage.allCases {
            let count = counts[page] ?? 0
            guard let title = page.rowTitle(count: count) else { continue }
            addArrangedSubview(SubpageRowButton(page: page, title: title, count: count, target: self, action: #selector(open(_:))))
        }
        isHidden = arrangedSubviews.isEmpty
    }

    @objc private func open(_ sender: SubpageRowButton) {
        onOpen?(sender.page)
    }
}

/// One row button: the symbol, "Trivia · 42" and a chevron.
private final class SubpageRowButton: NSButton {
    let page: CargoTitleSubpage

    init(page: CargoTitleSubpage, title: String, count: Int, target: AnyObject, action: Selector) {
        self.page = page
        super.init(frame: .zero)
        isBordered = false
        image = Theme.symbol(page.symbol)
        imagePosition = .imageLeading
        imageHugsTitle = true
        contentTintColor = .labelColor
        let text = NSMutableAttributedString(
            string: title + "  ",
            attributes: [.font: Theme.LabelStyle.sectionHeader.font, .foregroundColor: NSColor.labelColor]
        )
        if let chevron = Theme.symbol("chevron.right", pointSize: 10, weight: .semibold) {
            let attachment = NSTextAttachment()
            attachment.image = chevron
            text.append(NSAttributedString(attachment: attachment))
        }
        attributedTitle = text
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityLabel(page.accessibilityLabel(count: count))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The Trivia page of the Mac title page: one section per IMDb category, then the spoilers, each
/// hidden until the person clicks Show Spoiler.
@MainActor
final class CargoTriviaPageView: NSStackView {
    private let trivia: CargoTitleTrivia
    private var spoilers = CargoSpoilerReveal()
    private static let textWidth: CGFloat = 560

    init(trivia: CargoTitleTrivia) {
        self.trivia = trivia
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        arrangedSubviews.forEach {
            removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        if trivia.items.contains(where: \.isSpoiler) {
            let toggle = NSButton(title: spoilers.toggleTitle, target: self, action: #selector(toggleSpoilers))
            toggle.bezelStyle = .rounded
            toggle.controlSize = .small
            addArrangedSubview(toggle)
        }
        for (index, section) in trivia.sections.enumerated() {
            let heading = Theme.label(section.name, style: .sectionHeader)
            addArrangedSubview(heading)
            if index > 0, let previous = arrangedSubviews.dropLast().last { setCustomSpacing(18, after: previous) }
            for (place, item) in section.items.enumerated() {
                if place > 0 { addArrangedSubview(divider()) }
                addArrangedSubview(row(for: item))
            }
        }
        if let source = CargoTitleSubpage.trivia.sourceLine {
            addArrangedSubview(Theme.label(source, style: .caption))
        }
    }

    private func divider() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: Self.textWidth).isActive = true
        return line
    }

    private func row(for item: CargoTriviaItem) -> NSView {
        if spoilers.isHidden(item) {
            return TriviaRevealButton(itemID: item.id, target: self, action: #selector(revealSpoiler(_:)))
        }
        var views: [NSView] = []
        let text = Theme.label(item.text, style: .body, wraps: true)
        text.preferredMaxLayoutWidth = Self.textWidth
        text.isSelectable = true
        views.append(text)
        if let line = item.interestLine {
            views.append(Theme.label(line, style: .caption))
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        return stack
    }

    @objc private func revealSpoiler(_ sender: TriviaRevealButton) {
        guard let item = trivia.items.first(where: { $0.id == sender.itemID }) else { return }
        spoilers.show(item)
        rebuild()
    }

    @objc private func toggleSpoilers() {
        spoilers.toggleAll()
        rebuild()
    }
}

/// The Show Spoiler button of one trivia item.
private final class TriviaRevealButton: NSButton {
    let itemID: String

    init(itemID: String, target: AnyObject, action: Selector) {
        self.itemID = itemID
        super.init(frame: .zero)
        title = CargoTitleSubpage.showSpoiler
        bezelStyle = .rounded
        controlSize = .small
        self.target = target
        self.action = action
        setAccessibilityLabel("\(CargoTitleSubpage.showSpoiler). The trivia item reveals part of the story.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The Connections page of the Mac title page: every IMDb movie connection of a title, one section per
/// category (Follows, Followed by, References, and so on). A connected title opens its own title page.
@MainActor
final class CargoConnectionsPageView: NSStackView {
    /// Opens the title page of a connected title, by IMDb ID. Nil leaves the titles as plain text.
    private let onOpen: ((String) -> Void)?

    init(connections: CargoTitleConnections, onOpen: ((String) -> Void)?) {
        self.onOpen = onOpen
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        for (index, group) in connections.groups.enumerated() {
            if index > 0, let previous = arrangedSubviews.last { setCustomSpacing(18, after: previous) }
            addArrangedSubview(Theme.label(group.name, style: .sectionHeader))
            for item in group.items {
                addArrangedSubview(row(for: item))
            }
        }
        if let source = CargoTitleSubpage.connections.sourceLine {
            addArrangedSubview(Theme.label(source, style: .caption))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func row(for item: CargoConnectionItem) -> NSView {
        let title: NSView
        if onOpen != nil {
            title = ConnectionButton(imdbID: item.imdbID, title: item.line, target: self, action: #selector(open(_:)))
        } else {
            title = Theme.label(item.line, style: .body)
        }
        guard let note = item.note else { return title }
        let stack = NSStackView(views: [title, Theme.label(note, style: .detail, wraps: true)])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        return stack
    }

    @objc private func open(_ sender: ConnectionButton) {
        onOpen?(sender.imdbID)
    }
}

/// The link-style button of one connected title.
private final class ConnectionButton: NSButton {
    let imdbID: String

    init(imdbID: String, title: String, target: AnyObject, action: Selector) {
        self.imdbID = imdbID
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        alignment = .left
        lineBreakMode = .byTruncatingTail
        contentTintColor = .controlAccentColor
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.target = target
        self.action = action
        setAccessibilityLabel("Open \(title)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The Production Companies page of the Mac title page. A company opens its Discover list, when the
/// page can open one.
@MainActor
final class CargoCompaniesPageView: NSStackView {
    private let companies: [CargoIMDbLiteCompany]
    private let onSelect: ((CargoIMDbLiteCompany) -> Void)?

    init(companies: [CargoIMDbLiteCompany], onSelect: ((CargoIMDbLiteCompany) -> Void)?) {
        self.companies = companies
        self.onSelect = onSelect
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        for (index, company) in companies.enumerated() {
            guard onSelect != nil else {
                addArrangedSubview(Theme.label(company.name, style: .body))
                continue
            }
            let button = NSButton(title: company.name, target: self, action: #selector(open(_:)))
            button.tag = index
            button.isBordered = false
            button.alignment = .left
            button.image = Theme.symbol(CargoTitleSubpage.companies.symbol)
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.contentTintColor = .controlAccentColor
            button.lineBreakMode = .byTruncatingTail
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.setAccessibilityLabel(company.name)
            addArrangedSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func open(_ sender: NSButton) {
        guard companies.indices.contains(sender.tag) else { return }
        onSelect?(companies[sender.tag])
    }
}
