import AppKit
import CargoRemoteKit

/// The Trivia section of the Mac title page: a few IMDb trivia items, Show All, and spoilers
/// hidden until the person clicks Show Spoiler. The page loads the trivia after it opens and
/// sets `state`. The section hides itself when there is nothing to show.
@MainActor
final class CargoTriviaSectionView: NSStackView {
    enum State: Equatable {
        case loading
        case loaded(CargoTitleTrivia)
    }

    var state: State = .loading {
        didSet {
            guard state != oldValue else { return }
            showAll = false
            revealed = []
            rebuild()
        }
    }

    private var showAll = false
    private var revealed: Set<String> = []
    private static let textWidth: CGFloat = 520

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

    /// True when the section has nothing to show: a failed read or a title without trivia.
    var isEmpty: Bool {
        if case .loaded(let trivia) = state { return trivia.items.isEmpty }
        return false
    }

    private func rebuild() {
        arrangedSubviews.forEach {
            removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        isHidden = isEmpty
        addArrangedSubview(Theme.label("Trivia", style: .sectionHeader))
        switch state {
        case .loading:
            addArrangedSubview(Theme.label("Loading trivia from IMDb", style: .detail, color: .secondaryLabelColor))
        case .loaded(let trivia):
            for item in trivia.shownItems(showAll: showAll) {
                addArrangedSubview(row(for: item))
            }
            if trivia.hasMore, !showAll {
                let button = NSButton(title: trivia.showAllTitle, target: self, action: #selector(showAllItems))
                button.bezelStyle = .rounded
                button.controlSize = .small
                addArrangedSubview(button)
            }
            addArrangedSubview(Theme.label("From IMDb", style: .caption))
        }
    }

    private func row(for item: CargoTriviaItem) -> NSView {
        var views: [NSView] = []
        let caption = item.isSpoiler ? "Spoiler" : item.category
        if let caption {
            views.append(Theme.label(caption, style: .caption, color: .secondaryLabelColor))
        }
        if item.isSpoiler, !revealed.contains(item.id) {
            let button = TriviaRevealButton(itemID: item.id, target: self, action: #selector(revealSpoiler(_:)))
            views.append(button)
        } else {
            let text = Theme.label(item.text, style: .body, wraps: true)
            text.preferredMaxLayoutWidth = Self.textWidth
            text.isSelectable = true
            views.append(text)
            if let line = item.interestLine {
                views.append(Theme.label(line, style: .caption))
            }
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        return stack
    }

    @objc private func showAllItems() {
        showAll = true
        rebuild()
    }

    @objc private func revealSpoiler(_ sender: TriviaRevealButton) {
        revealed.insert(sender.itemID)
        rebuild()
    }
}

/// The Show Spoiler button of one trivia item.
private final class TriviaRevealButton: NSButton {
    let itemID: String

    init(itemID: String, target: AnyObject, action: Selector) {
        self.itemID = itemID
        super.init(frame: .zero)
        title = "Show Spoiler"
        bezelStyle = .rounded
        controlSize = .small
        self.target = target
        self.action = action
        setAccessibilityLabel("Show Spoiler. The trivia item reveals part of the story.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
