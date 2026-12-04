import AppKit

@MainActor
final class CargoPosterArtworkView: NSView {
    private let placeholder = NSImageView()
    private let cornerRadius: CGFloat
    private var posterURL: URL?
    private var loadTask: Task<Void, Never>? { didSet { updateAppearance() } }
    private var isPoster = true
    private var image: NSImage? { didSet { updateAppearance() } }
    private let markStack = NSStackView()
    private let markSize: CGFloat

    /// True while a context menu or a selection belongs to this title. Draws
    /// the shared focus treatment: a ring and a slight lift. It never animates,
    /// so Reduce Motion needs no special case.
    var isFocused = false {
        didSet {
            guard isFocused != oldValue else { return }
            needsDisplay = true
        }
    }

    /// State icons in the top right corner.
    var marks: [CargoTitleMark] = [] {
        didSet {
            guard marks != oldValue else { return }
            markStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            marks.forEach { markStack.addArrangedSubview(markView($0)) }
            toolTip = marks.isEmpty ? nil : marks.map(\.label).joined(separator: ", ")
        }
    }

    private func markView(_ mark: CargoTitleMark) -> NSView {
        let icon = NSImageView()
        icon.image = Theme.symbol(mark.symbolName, pointSize: markSize * 0.5, weight: .semibold)
        icon.contentTintColor = .white
        icon.wantsLayer = true
        icon.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        icon.layer?.cornerRadius = markSize / 2
        icon.setAccessibilityLabel(mark.label)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: markSize).isActive = true
        icon.heightAnchor.constraint(equalToConstant: markSize).isActive = true
        return icon
    }

    private func updateAppearance() {
        placeholder.isHidden = image != nil || !isPoster || loadTask != nil
        needsDisplay = true
    }

    init(cornerRadius: CGFloat, placeholderSize: CGFloat) {
        self.cornerRadius = cornerRadius
        markSize = placeholderSize < 20 ? 15 : 24
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor

        placeholder.image = Theme.symbol("film", pointSize: placeholderSize, weight: .light)
        placeholder.imageScaling = .scaleNone
        placeholder.contentTintColor = .tertiaryLabelColor
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: topAnchor),
            placeholder.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        markStack.orientation = .vertical
        markStack.spacing = 3
        markStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(markStack)
        let inset: CGFloat = placeholderSize < 20 ? 2 : 6
        NSLayoutConstraint.activate([
            markStack.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            markStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loadTask?.cancel()
    }

    func load(_ url: URL?, asPoster: Bool = true) {
        if isPoster != asPoster {
            isPoster = asPoster
            updateAppearance()
        }
        guard posterURL != url else { return }
        posterURL = url
        loadTask?.cancel()
        loadTask = nil
        image = url.flatMap { PosterCache.shared.cachedImage(for: $0) }
        guard let url, image == nil else { return }

        loadTask = Task { @MainActor [weak self] in
            let image = await PosterCache.shared.image(for: url)
            guard let self, !Task.isCancelled, self.posterURL == url else { return }
            self.image = image
            self.loadTask = nil
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }

    /// The focus ring and lift, drawn over the artwork inside the rounded rect.
    private func drawFocus() {
        guard isFocused, !bounds.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let shape = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        shape.addClip()
        NSColor.white.withAlphaComponent(0.10).setFill()
        shape.fill()
        let width: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 5 : 3
        let ring = NSBezierPath(
            roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2),
            xRadius: max(0, cornerRadius - width / 2), yRadius: max(0, cornerRadius - width / 2)
        )
        ring.lineWidth = width
        NSColor.keyboardFocusIndicatorColor.setStroke()
        ring.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        defer { drawFocus() }
        if isPoster, loadTask != nil,
           let gradient = NSGradient(colors: [.clear, NSColor.labelColor.withAlphaComponent(0.06), .clear]) {
            gradient.draw(in: NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius), angle: 45)
            return
        }
        guard let image, image.size.width > 0, image.size.height > 0, !bounds.isEmpty else { return }

        let horizontalScale = bounds.width / image.size.width
        let verticalScale = bounds.height / image.size.height
        let scale = isPoster ? max(horizontalScale, verticalScale) : min(horizontalScale, verticalScale)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let destination = NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        image.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
    }
}
