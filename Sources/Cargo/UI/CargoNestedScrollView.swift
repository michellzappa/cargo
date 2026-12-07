import AppKit

/// A scroll view inside a scrolling page, for example a row of cast cards
/// on a title page. A wheel or trackpad move that this view cannot use goes
/// to the enclosing scroll view. The page then scrolls wherever the pointer
/// is.
///
/// The view passes on a move when it is mostly vertical and the view has no
/// vertical room, or is already at its top or bottom edge in that direction.
class CargoNestedScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if passesOn(event), let outer = superview?.enclosingScrollView {
            outer.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    private func passesOn(_ event: NSEvent) -> Bool {
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        guard abs(dy) > abs(dx) else { return false }
        guard let document = documentView else { return true }
        let visible = contentView.bounds
        let height = document.frame.height
        if height <= visible.height + 0.5 { return true }
        // A positive delta moves toward the top of the document.
        let atTop = document.isFlipped ? visible.minY <= 0.5 : visible.maxY >= height - 0.5
        let atBottom = document.isFlipped ? visible.maxY >= height - 0.5 : visible.minY <= 0.5
        return (dy > 0 && atTop) || (dy < 0 && atBottom)
    }
}

/// A card in a keyboard strip. Return or Space on the focused card runs `activate`.
@MainActor
protocol CargoStripCard: NSView {
    /// False for a card that does nothing, so the arrow keys skip it.
    var isActivatable: Bool { get }
    func activate()
    func setKeyboardFocused(_ focused: Bool)
}

extension CargoStripCard {
    func setKeyboardFocused(_ focused: Bool) {
        wantsLayer = true
        layer?.borderWidth = focused ? 2 : 0
        layer?.borderColor = Theme.accentColor.cgColor
        layer?.cornerRadius = 8
        if focused { scrollToVisible(bounds.insetBy(dx: -12, dy: 0)) }
    }
}

/// A row of cards that takes keyboard focus (#185). Left and Right move
/// between cards, Return or Space opens the focused one. The cards are the
/// arranged views of the stack in the document view.
final class CargoStripScrollView: CargoNestedScrollView {
    private var focusedIndex: Int?

    override var acceptsFirstResponder: Bool { !cards.isEmpty }
    override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }

    private var cards: [any CargoStripCard] {
        ((documentView as? NSStackView)?.arrangedSubviews ?? []).compactMap { $0 as? any CargoStripCard }
            .filter { $0.isActivatable }
    }

    override func becomeFirstResponder() -> Bool {
        let cards = self.cards
        guard !cards.isEmpty else { return false }
        let index = min(focusedIndex ?? 0, cards.count - 1)
        focusedIndex = index
        cards[index].setKeyboardFocused(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        let cards = self.cards
        if let focusedIndex, cards.indices.contains(focusedIndex) { cards[focusedIndex].setKeyboardFocused(false) }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let cards = self.cards
        guard !cards.isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 123: move(by: -1, in: cards) // Left
        case 124: move(by: 1, in: cards) // Right
        case 36, 76, 49: // Return, Enter, Space
            if let focusedIndex, cards.indices.contains(focusedIndex) { cards[focusedIndex].activate() }
        case 125, 126: // Up and Down scroll the page, not the strip.
            if let outer = enclosingScrollView { outer.keyDown(with: event) } else { super.keyDown(with: event) }
        default:
            super.keyDown(with: event)
        }
    }

    private func move(by delta: Int, in cards: [any CargoStripCard]) {
        let old = focusedIndex ?? 0
        let new = max(0, min(cards.count - 1, old + delta))
        if cards.indices.contains(old) { cards[old].setKeyboardFocused(false) }
        focusedIndex = new
        cards[new].setKeyboardFocused(true)
    }
}

/// Finds the views Tab should visit inside a view tree (#185).
enum CargoKeyViews {
    /// The controls and card strips in these views, in order. It does not
    /// look inside a control it returns.
    @MainActor
    static func controls(in views: [NSView]) -> [NSView] {
        views.flatMap { view -> [NSView] in
            if view is CargoStripScrollView || (view is NSControl && view.acceptsFirstResponder) { return [view] }
            return controls(in: view.subviews)
        }
    }
}
