import AppKit

/// A titled block in the sidebar footer that folds away to its header line.
/// The header uses the same type as the sidebar's group headers. A folded
/// section shows a one-line summary in its header. The fold state persists.
@MainActor
final class CargoSidebarFoldSection: NSStackView {
    private let title: String
    private let content: NSView
    private let defaultsKey: String
    private let titleLabel = Theme.label(style: .caption, color: .secondaryLabelColor)
    private let summaryLabel = Theme.label(style: .caption, color: .tertiaryLabelColor)
    private let chevron = NSButton()

    /// The text the header shows while the section is folded.
    var summary: String = "" {
        didSet { summaryLabel.stringValue = summary }
    }

    private(set) var isFolded: Bool {
        didSet {
            UserDefaults.standard.set(isFolded, forKey: defaultsKey)
            applyFold()
        }
    }

    init(title: String, content: NSView, defaultsKey: String) {
        self.title = title
        self.content = content
        self.defaultsKey = defaultsKey
        self.isFolded = UserDefaults.standard.bool(forKey: defaultsKey)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.stringValue = title
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        summaryLabel.font = .systemFont(ofSize: 11)
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        chevron.isBordered = false
        chevron.bezelStyle = .regularSquare
        chevron.imagePosition = .imageOnly
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.target = self
        chevron.action = #selector(toggleFold)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [titleLabel, summaryLabel, spacer, chevron])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toggleFold)))

        content.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(header)
        addArrangedSubview(content)
        header.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        content.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        applyFold()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func toggleFold() {
        isFolded.toggle()
    }

    private func applyFold() {
        content.isHidden = isFolded
        summaryLabel.isHidden = !isFolded || summary.isEmpty
        chevron.image = Theme.symbol(isFolded ? "chevron.right" : "chevron.down", pointSize: 10, weight: .semibold)
        let action = isFolded ? "Show" : "Hide"
        chevron.setAccessibilityLabel("\(action) \(title)")
        chevron.toolTip = "\(action) \(title)"
    }
}
