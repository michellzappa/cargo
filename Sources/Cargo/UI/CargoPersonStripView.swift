import CargoRemoteKit
import AppKit

/// Portrait card displaying a person's headshot, name, and optional role.
@MainActor
final class CargoPersonCardView: NSView, CargoStripCard {
    private static let cardWidth: CGFloat = 88
    private static let portraitHeight: CGFloat = 132

    private let member: CargoIMDbLiteCastMember
    private let onSelect: ((Int, String) -> Void)?
    private let portraitView: PersonPortraitView

    private var isInteractive: Bool { onSelect != nil && member.id > 0 }

    init(member: CargoIMDbLiteCastMember, onSelect: ((Int, String) -> Void)? = nil) {
        self.member = member
        self.onSelect = onSelect
        self.portraitView = PersonPortraitView(cornerRadius: 10, symbolPointSize: 28)
        super.init(frame: .zero)
        // No hover tooltip (mz): the card shows the name and role. VoiceOver reads them.
        let accessibilityText: String
        translatesAutoresizingMaskIntoConstraints = false

        portraitView.load(member.profileURL)
        addSubview(portraitView)

        let nameLabel = Theme.label(member.name, style: .rowTitle, lineBreak: .byTruncatingTail, wraps: false)
        nameLabel.font = .systemFont(ofSize: 12, weight: .bold)
        nameLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        nameLabel.preferredMaxLayoutWidth = Self.cardWidth
        addSubview(nameLabel)

        var constraints: [NSLayoutConstraint] = [
            widthAnchor.constraint(equalToConstant: Self.cardWidth),
            portraitView.topAnchor.constraint(equalTo: topAnchor),
            portraitView.leadingAnchor.constraint(equalTo: leadingAnchor),
            portraitView.trailingAnchor.constraint(equalTo: trailingAnchor),
            portraitView.heightAnchor.constraint(equalToConstant: Self.portraitHeight),

            nameLabel.topAnchor.constraint(equalTo: portraitView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor)
        ]

        let trimmedRole = member.role?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let role = trimmedRole, !role.isEmpty {
            let roleLabel = NSTextField(wrappingLabelWithString: role)
            roleLabel.font = .systemFont(ofSize: 11)
            roleLabel.textColor = .secondaryLabelColor
            roleLabel.maximumNumberOfLines = 2
            roleLabel.lineBreakMode = .byTruncatingTail
            roleLabel.cell?.truncatesLastVisibleLine = true
            roleLabel.preferredMaxLayoutWidth = Self.cardWidth
            roleLabel.setContentHuggingPriority(.required, for: .vertical)
            roleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
            roleLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(roleLabel)

            constraints.append(contentsOf: [
                roleLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
                roleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
                roleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
                roleLabel.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            accessibilityText = "\(member.name) · \(role)"
        } else {
            constraints.append(nameLabel.bottomAnchor.constraint(equalTo: bottomAnchor))
            accessibilityText = member.name
        }

        NSLayoutConstraint.activate(constraints)

        if isInteractive {
            let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick))
            addGestureRecognizer(click)
            setAccessibilityRole(.button)
            setAccessibilityLabel(accessibilityText)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isInteractive }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isInteractive {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    @objc private func handleClick() {
        guard isInteractive else { return }
        onSelect?(member.id, member.name)
    }

    var isActivatable: Bool { isInteractive }

    func activate() { handleClick() }
}

/// Horizontal scrolling strip of person cards with a section header and optional "See All" popover.
@MainActor
final class CargoPersonStripView: NSView {
    private static let stripHeight: CGFloat = 192

    private let title: String
    private let members: [CargoIMDbLiteCastMember]
    private let onSelect: ((Int, String) -> Void)?
    private let scrollView = CargoStripScrollView()
    private let cardsStack = NSStackView()
    private var activePopover: NSPopover?

    init(
        title: String,
        members: [CargoIMDbLiteCastMember],
        previewLimit: Int = 12,
        onSelect: ((Int, String) -> Void)? = nil
    ) {
        self.title = title
        self.members = members
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        let headerView = makeHeaderView(previewLimit: previewLimit)
        addSubview(headerView)

        cardsStack.orientation = .horizontal
        cardsStack.alignment = .top
        cardsStack.distribution = .fill
        cardsStack.spacing = 12
        cardsStack.translatesAutoresizingMaskIntoConstraints = false
        cardsStack.setHuggingPriority(.required, for: .horizontal)
        cardsStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        for member in members.prefix(max(0, previewLimit)) {
            cardsStack.addArrangedSubview(CargoPersonCardView(member: member, onSelect: onSelect))
        }

        scrollView.documentView = cardsStack
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: topAnchor),
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.heightAnchor.constraint(equalToConstant: Self.stripHeight),

            cardsStack.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            cardsStack.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            cardsStack.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func makeHeaderView(previewLimit: Int) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = Theme.label(title, style: .sectionHeader)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        container.addSubview(titleLabel)

        if members.count > previewLimit {
            let seeAllButton = NSButton(title: "See All (\(members.count))", target: self, action: #selector(toggleAllPopover(_:)))
            seeAllButton.bezelStyle = .rounded
            seeAllButton.controlSize = .small
            seeAllButton.setContentHuggingPriority(.required, for: .horizontal)
            seeAllButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            seeAllButton.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(seeAllButton)

            NSLayoutConstraint.activate([
                titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                titleLabel.centerYAnchor.constraint(equalTo: seeAllButton.centerYAnchor),
                titleLabel.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor),
                titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),

                seeAllButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),
                seeAllButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                seeAllButton.topAnchor.constraint(equalTo: container.topAnchor),
                seeAllButton.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        } else {
            NSLayoutConstraint.activate([
                titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
                titleLabel.topAnchor.constraint(equalTo: container.topAnchor),
                titleLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }

        return container
    }

    @objc private func toggleAllPopover(_ sender: NSButton) {
        if let activePopover, activePopover.isShown {
            activePopover.close()
            self.activePopover = nil
            return
        }

        let popover = NSPopover()
        popover.behavior = .transient
        let controller = AllCreditsPopoverViewController(
            title: title,
            members: members,
            onSelect: { [weak self, weak popover] id, name in
                popover?.close()
                self?.activePopover = nil
                self?.onSelect?(id, name)
            }
        )
        popover.contentViewController = controller
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        activePopover = popover
    }
}

@MainActor
private final class PersonPortraitView: NSImageView {
    private let symbolPointSize: CGFloat
    private var targetURL: URL?
    private var loadTask: Task<Void, Never>?

    init(cornerRadius: CGFloat, symbolPointSize: CGFloat) {
        self.symbolPointSize = symbolPointSize
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        showFallback()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }

    func load(_ urlString: String?) {
        loadTask?.cancel()
        loadTask = nil

        guard let url = urlString.flatMap(URL.init(string:)) else {
            targetURL = nil
            showFallback()
            return
        }

        targetURL = url
        if let cached = PosterCache.shared.cachedImage(for: url) {
            showPortrait(cached)
            return
        }

        showFallback()
        loadTask = Task { @MainActor [weak self] in
            let image = await PosterCache.shared.image(for: url)
            guard let self, !Task.isCancelled, self.targetURL == url else { return }
            if let image {
                self.showPortrait(image)
            }
            self.loadTask = nil
        }
    }

    private func showFallback() {
        imageScaling = .scaleNone
        contentTintColor = .tertiaryLabelColor
        image = Theme.symbol("person.fill", pointSize: symbolPointSize, weight: .light)
    }

    private func showPortrait(_ image: NSImage) {
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = nil
        self.image = image
    }
}

@MainActor
private final class AllCreditsPopoverViewController: NSViewController {
    private let sectionTitle: String
    private let members: [CargoIMDbLiteCastMember]
    private let onSelect: ((Int, String) -> Void)?

    init(title: String, members: [CargoIMDbLiteCastMember], onSelect: ((Int, String) -> Void)?) {
        self.sectionTitle = title
        self.members = members
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        let contentHeight = min(420, max(160, CGFloat(members.count) * 62 + 52))
        preferredContentSize = NSSize(width: 340, height: contentHeight)

        let heading = Theme.label("\(sectionTitle) (\(members.count))", style: .sectionHeader)
        root.addSubview(heading)

        let listStack = NSStackView()
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        listStack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 10, right: 10)
        listStack.translatesAutoresizingMaskIntoConstraints = false

        for member in members {
            let row = CreditRowView(member: member, onSelect: onSelect)
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor, constant: -20).isActive = true
        }

        let scrollView = CargoNestedScrollView()
        scrollView.documentView = listStack
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollView)

        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -14),

            scrollView.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            listStack.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            listStack.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor)
        ])

        view = root
    }
}

@MainActor
private final class CreditRowView: NSView {
    private let member: CargoIMDbLiteCastMember
    private let onSelect: ((Int, String) -> Void)?

    private var isInteractive: Bool { onSelect != nil && member.id > 0 }

    init(member: CargoIMDbLiteCastMember, onSelect: ((Int, String) -> Void)?) {
        self.member = member
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let portrait = PersonPortraitView(cornerRadius: 6, symbolPointSize: 16)
        portrait.load(member.profileURL)

        let nameLabel = Theme.label(member.name, style: .rowTitle, lineBreak: .byTruncatingTail, wraps: false)
        let textStack = NSStackView(views: [nameLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let trimmedRole = member.role?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let role = trimmedRole, !role.isEmpty {
            let roleLabel = Theme.label(role, style: .detail, color: .secondaryLabelColor, lineBreak: .byTruncatingTail, wraps: false)
            textStack.addArrangedSubview(roleLabel)
        }

        addSubview(portrait)
        addSubview(textStack)

        NSLayoutConstraint.activate([
            portrait.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            portrait.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            portrait.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            portrait.widthAnchor.constraint(equalToConstant: 36),
            portrait.heightAnchor.constraint(equalToConstant: 54),

            textStack.leadingAnchor.constraint(equalTo: portrait.trailingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            textStack.centerYAnchor.constraint(equalTo: portrait.centerYAnchor)
        ])

        if isInteractive {
            let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick))
            addGestureRecognizer(click)
            setAccessibilityRole(.button)
            setAccessibilityLabel(member.name)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isInteractive }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isInteractive {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    @objc private func handleClick() {
        guard isInteractive else { return }
        onSelect?(member.id, member.name)
    }
}
