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

    /// True while a context menu or a selection belongs to this title. Shows
    /// the shared focus treatment: a soft warm gold glow behind the artwork.
    /// Nothing covers the poster. The glow fades in and out; with Reduce
    /// Motion it shows and hides at once.
    var isFocused = false {
        didSet {
            guard isFocused != oldValue else { return }
            updateGlow(animated: true)
        }
    }

    /// The glow is the layer shadow. The layer does not clip, so the shadow
    /// can show outside the rounded rect. `draw(_:)` clips the artwork itself.
    /// The shadow path is inset, so the glow comes from behind the poster
    /// and has no hard edge.
    private func updateGlow(animated: Bool = false) {
        guard let layer else { return }
        let inset = min(bounds.width, bounds.height) * 0.08
        layer.shadowPath = CGPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil
        )
        layer.shadowColor = Theme.accentColor.cgColor
        layer.shadowOffset = .zero
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer.shadowRadius = strong ? 14 : 22
        let target: Float = isFocused ? (strong ? 0.9 : 0.55) : 0
        guard layer.shadowOpacity != target else { return }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "shadowOpacity")
            fade.fromValue = layer.presentation()?.shadowOpacity ?? layer.shadowOpacity
            fade.toValue = target
            fade.duration = isFocused ? 0.2 : 0.35
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "glow")
        }
        layer.shadowOpacity = target
    }

    override func layout() {
        super.layout()
        if isFocused { updateGlow() }
    }

    /// The state of the title. VoiceOver says it. A poster draws no icons, unless `showsMarkIcons` asks.
    var marks: [CargoTitleMark] = [] {
        didSet {
            guard marks != oldValue else { return }
            drawMarks()
            setAccessibilityHelp(marks.isEmpty ? nil : marks.map(\.label).joined(separator: ", "))
        }
    }

    /// True for a video thumbnail (the watched check) and the Add Series picker.
    var showsMarkIcons = false {
        didSet {
            guard showsMarkIcons != oldValue else { return }
            drawMarks()
        }
    }

    private func drawMarks() {
        markStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard showsMarkIcons else { return }
        marks.forEach { markStack.addArrangedSubview(markView($0)) }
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
        // No clip: the focus glow is a shadow outside the bounds.
        layer?.masksToBounds = false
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

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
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
