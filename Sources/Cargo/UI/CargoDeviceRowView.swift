import AppKit

/// A rounded card for one device in Settings > Devices. It draws from a
/// `CargoDeviceListItem` and holds no state of its own.
final class CargoDeviceRowView: NSView {
    /// The brand gold: bright on dark, deep on light.
    static let gold = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(cgColor: dark ? CargoBrand.yellow : CargoBrand.yellowOnLight) ?? .controlAccentColor
    }

    private let iconCircle = CargoDeviceTintView()
    private let progressBar = CargoDeviceProgressView()

    init(item: CargoDeviceListItem, now: Date = Date()) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: item.symbolName, accessibilityDescription: item.kind.title)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        icon.contentTintColor = Self.gold
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.addSubview(icon)
        NSLayoutConstraint.activate([
            iconCircle.widthAnchor.constraint(equalToConstant: 34),
            iconCircle.heightAnchor.constraint(equalToConstant: 34),
            icon.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor)
        ])

        let name = NSTextField(labelWithString: item.name)
        name.font = .systemFont(ofSize: NSFont.systemFontSize)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var titleViews: [NSView] = [name]
        titleViews += item.tags.map { CargoDeviceTagView(text: $0) }
        let titleRow = NSStackView(views: titleViews)
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6

        let detail = NSTextField(labelWithString: item.detailText(now: now))
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail

        var lines: [NSView] = [titleRow, detail]
        if let text = item.nowPlayingText {
            let playing = NSTextField(labelWithString: text)
            playing.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            playing.lineBreakMode = .byTruncatingTail
            lines.append(playing)
            if let progress = item.progress {
                progressBar.progress = progress
                progressBar.translatesAutoresizingMaskIntoConstraints = false
                progressBar.heightAnchor.constraint(equalToConstant: 3).isActive = true
                lines.append(progressBar)
            }
        }
        let text = NSStackView(views: lines)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        for line in lines where line is CargoDeviceProgressView {
            line.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        }

        let dot = CargoDeviceStatusDot(online: item.isOnline)
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.toolTip = item.isOnline ? "Online" : "Offline"
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8)
        ])

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [iconCircle, text, spacer, dot])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 340)
        ])
        setAccessibilityElement(true)
        setAccessibilityLabel([item.name, item.detailText(now: now), item.nowPlayingText].compactMap { $0 }.joined(separator: ", "))
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// The tinted circle behind a device symbol.
private final class CargoDeviceTintView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.width / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = CargoDeviceRowView.gold.withAlphaComponent(0.16).cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeEffectiveAppearance()
    }
}

/// A small capsule such as "This Mac" or "Resident".
private final class CargoDeviceTagView: NSView {
    private let label: NSTextField

    init(text: String) {
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.18).cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeEffectiveAppearance()
    }
}

private final class CargoDeviceStatusDot: NSView {
    private let online: Bool

    init(online: Bool) {
        self.online = online
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.width / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (online ? NSColor.systemGreen : NSColor.tertiaryLabelColor).cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeEffectiveAppearance()
    }
}

/// A thin playback bar in the brand gold.
private final class CargoDeviceProgressView: NSView {
    var progress: Double = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.quaternaryLabelColor.withAlphaComponent(0.25).setFill()
        track.fill()
        var fill = bounds
        fill.size.width = bounds.width * CGFloat(min(max(progress, 0), 1))
        guard fill.width > 0 else { return }
        CargoDeviceRowView.gold.setFill()
        NSBezierPath(roundedRect: fill, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}
