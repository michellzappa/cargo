import AppKit

/// Lays out controls or chips within the width assigned by the parent.
@MainActor
final class CargoWrappingView: NSView {
    private let items: [NSView]
    private let horizontalSpacing: CGFloat
    private let verticalSpacing: CGFloat
    private let edgeInsets: NSEdgeInsets
    private let trailingItem: NSView?

    init(
        views: [NSView], horizontalSpacing: CGFloat = 6, verticalSpacing: CGFloat = 6,
        edgeInsets: NSEdgeInsets = .init(), trailingItem: NSView? = nil
    ) {
        items = views
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        self.edgeInsets = edgeInsets
        self.trailingItem = trailingItem
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        for item in items {
            item.translatesAutoresizingMaskIntoConstraints = true
            addSubview(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(bounds.width - newSize.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { refreshLayout() }
    }

    /// Call after visibility or fitting sizes change.
    func refreshLayout() {
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        for (item, frame) in placement.frames {
            item.frame = frame
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: placement.height)
    }

    private var placement: (frames: [(NSView, NSRect)], height: CGFloat) {
        let width = bounds.width > 0 ? bounds.width : 560
        let left = edgeInsets.left
        let right = max(left, width - edgeInsets.right)
        var frames: [(NSView, NSRect)] = []
        var rowStart = 0
        var x = left
        var y = edgeInsets.top
        var rowHeight: CGFloat = 0

        func centerRow() {
            for index in rowStart..<frames.count {
                frames[index].1.origin.y += (rowHeight - frames[index].1.height) / 2
            }
        }

        for item in items where !item.isHidden {
            let fittingSize = item.fittingSize
            let size = NSSize(width: min(fittingSize.width, right - left), height: fittingSize.height)
            if x > left, x + size.width > right {
                centerRow()
                rowStart = frames.count
                x = left
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            if item === trailingItem { x = right - size.width }
            frames.append((item, NSRect(origin: NSPoint(x: x, y: y), size: size)))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        centerRow()
        return (frames, y + rowHeight + edgeInsets.bottom)
    }
}
