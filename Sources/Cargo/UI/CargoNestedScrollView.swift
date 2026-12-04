import AppKit

/// A scroll view inside a scrolling page, for example a row of cast cards
/// on a title page. A wheel or trackpad move that this view cannot use goes
/// to the enclosing scroll view. The page then scrolls wherever the pointer
/// is.
///
/// The view passes on a move when it is mostly vertical and the view has no
/// vertical room, or is already at its top or bottom edge in that direction.
final class CargoNestedScrollView: NSScrollView {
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
