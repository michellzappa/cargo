import AppKit
import CargoRemoteKit

/// The Connections section of the Mac title page: the IMDb movie connections of a title (Follows,
/// Followed by, References, and so on), a few per category, with Show All. A connected title opens
/// its own title page. The page loads the connections after it opens and sets `state`. The section
/// hides itself when there is nothing to show.
@MainActor
final class CargoConnectionsSectionView: NSStackView {
    enum State: Equatable {
        case loading
        case loaded(CargoTitleConnections)
    }

    var state: State = .loading {
        didSet {
            guard state != oldValue else { return }
            showAll = false
            rebuild()
        }
    }

    /// Opens the title page of a connected title, by IMDb ID. Nil leaves the titles as plain text.
    var onOpen: ((String) -> Void)? {
        didSet { rebuild() }
    }

    private var showAll = false

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// True when the section has nothing to show: a failed read or a title without connections.
    var isEmpty: Bool {
        if case .loaded(let connections) = state { return connections.isEmpty }
        return false
    }

    private func rebuild() {
        arrangedSubviews.forEach {
            removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        isHidden = isEmpty
        addArrangedSubview(Theme.label("Connections", style: .sectionHeader))
        switch state {
        case .loading:
            addArrangedSubview(Theme.label("Loading connections from IMDb", style: .detail, color: .secondaryLabelColor))
        case .loaded(let connections):
            for group in connections.shownGroups(showAll: showAll) {
                addArrangedSubview(Theme.label(group.name, style: .caption, color: .secondaryLabelColor))
                for item in group.items {
                    addArrangedSubview(row(for: item))
                }
            }
            if connections.hasMore, !showAll {
                let button = NSButton(title: connections.showAllTitle, target: self, action: #selector(showAllItems))
                button.bezelStyle = .rounded
                button.controlSize = .small
                addArrangedSubview(button)
            }
            addArrangedSubview(Theme.label("From IMDb", style: .caption))
        }
    }

    private func row(for item: CargoConnectionItem) -> NSView {
        guard onOpen != nil else { return Theme.label(item.line, style: .body) }
        let button = ConnectionButton(imdbID: item.imdbID, title: item.line, target: self, action: #selector(open(_:)))
        return button
    }

    @objc private func showAllItems() {
        showAll = true
        rebuild()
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
        contentTintColor = .controlAccentColor
        self.target = target
        self.action = action
        setAccessibilityLabel("Open \(title)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
