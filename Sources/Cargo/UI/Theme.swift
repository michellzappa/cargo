import AppKit

@MainActor
enum CargoMacAppearance: String, CaseIterable {
    case dark, light, system

    private static let key = "cargo.macAppearance"

    var displayName: String { rawValue.capitalized }

    var appearanceName: NSAppearance.Name? {
        switch self {
        case .dark: .darkAqua
        case .light: .aqua
        case .system: nil
        }
    }

    static func selected(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .dark
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
    }

    func apply(to application: NSApplication) {
        application.appearance = appearanceName.flatMap { NSAppearance(named: $0) }
    }
}

/// Shared label styles, badge view and formatters so pages don't hand-roll fonts and colors.
enum Theme {
    static let selectedIconBackground = NSColor(cgColor: CargoBrand.yellow) ?? .systemYellow
    static let accentColor = NSColor(named: "CargoAccent") ?? NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(cgColor: isDark ? CargoBrand.yellow : CargoBrand.yellowOnLight) ?? .systemYellow
    }

    enum LabelStyle {
        case pageTitle
        case sectionHeader
        case rowTitle
        case body
        case detail
        case caption

        var font: NSFont {
            switch self {
            case .pageTitle: .systemFont(ofSize: 22, weight: .semibold)
            case .sectionHeader: .systemFont(ofSize: 13, weight: .semibold)
            case .rowTitle: .systemFont(ofSize: 13, weight: .medium)
            case .body: .systemFont(ofSize: 13)
            case .detail: .systemFont(ofSize: 11)
            case .caption: .systemFont(ofSize: 11)
            }
        }

        var color: NSColor {
            switch self {
            case .pageTitle, .sectionHeader, .rowTitle, .body: .labelColor
            case .detail: .secondaryLabelColor
            case .caption: .tertiaryLabelColor
            }
        }
    }

    @MainActor
    static func label(
        _ text: String = "",
        style: LabelStyle,
        color: NSColor? = nil,
        lineBreak: NSLineBreakMode = .byTruncatingTail,
        wraps: Bool = false
    ) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = style.font
        label.textColor = color ?? style.color
        label.lineBreakMode = wraps ? .byWordWrapping : lineBreak
        label.maximumNumberOfLines = wraps ? 0 : 1
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    @MainActor
    static func symbol(_ name: String, pointSize: CGFloat = 13, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
    }
}

/// Draws Cargo's table selection with a legible fill in both appearances.
class CargoSelectionRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 2, dy: 1)
        guard !rect.isEmpty else { return }
        let shape = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        let color = isEmphasized ? Theme.accentColor : NSColor.labelColor
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        color.withAlphaComponent(isEmphasized ? 0.24 : 0.10).setFill()
        shape.fill()

        if isEmphasized || increasedContrast {
            color.withAlphaComponent(increasedContrast ? 0.75 : 0.44).setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).stroke()
        }
    }
}

/// A determinate progress bar that uses Cargo's palette.
final class CargoProgressBar: NSView {
    var fraction: Double = 0 {
        didSet {
            setAccessibilityValue(Formatters.percent(clampedFraction))
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityValue(Formatters.percent(0))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 5)
    }

    private var clampedFraction: Double {
        fraction.isFinite ? min(1, max(0, fraction)) : 0
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let completedWidth = bounds.width * clampedFraction
        guard completedWidth > 0 else { return }
        var completed = bounds
        completed.size.width = completedWidth
        let fillRadius = min(radius, completedWidth / 2)
        Theme.accentColor.setFill()
        NSBezierPath(roundedRect: completed, xRadius: fillRadius, yRadius: radius).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

enum Formatters {
    static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    static let dateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    static let date: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    static func percent(_ progress: Double) -> String {
        "\(Int((progress * 100).rounded()))%"
    }

    static func bytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "104 GB", "1.4 TB" — for places where the number has to fit on one short line.
    static func shortBytes(_ bytes: Int64) -> String {
        let tb = Double(bytes) / 1_000_000_000_000
        if tb >= 1 { return String(format: tb < 10 ? "%.1f TB" : "%.0f TB", tb) }
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1 { return String(format: gb < 10 ? "%.1f GB" : "%.0f GB", gb) }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Tinted capsule used for row status ("Wanted", "Seeding", "Organized").
struct StatusBadge: Equatable {
    let text: String
    let color: NSColor

    static func neutral(_ text: String) -> StatusBadge { .init(text: text, color: .secondaryLabelColor) }
    static func info(_ text: String) -> StatusBadge { .init(text: text, color: Theme.accentColor) }
    static func success(_ text: String) -> StatusBadge { .init(text: text, color: Theme.accentColor) }
    static func warning(_ text: String) -> StatusBadge { .init(text: text, color: Theme.accentColor) }
    static func failure(_ text: String) -> StatusBadge { .init(text: text, color: Theme.accentColor) }
    static func highlight(_ text: String) -> StatusBadge { .init(text: text, color: Theme.accentColor) }
}

final class StatusBadgeView: NSView {
    private let label = Theme.label(style: .caption)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var badge: StatusBadge? {
        didSet {
            guard let badge else {
                isHidden = true
                return
            }
            isHidden = false
            label.stringValue = badge.text.uppercased()
            label.textColor = badge.color
            layer?.backgroundColor = badge.color.withAlphaComponent(0.14).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let current = badge
        badge = current
    }
}

/// A pull-down sort control. It shows the sort icon. Its menu has a "Sort By" header and a checkmark on the current choice.
final class SortPullDownButton: NSPopUpButton, NSMenuDelegate {
    private let current: () -> String
    private let onPick: (String) -> Void
    /// Set when the choices change with the page, such as the sorts of a shelf. The menu is built again each time it opens.
    private var dynamicOptions: (() -> [(raw: String, label: String)])?
    private var builtOptions: [String] = []

    convenience init(
        options: @escaping () -> [(raw: String, label: String)], current: @escaping () -> String,
        onPick: @escaping (String) -> Void
    ) {
        self.init(options: options(), current: current, onPick: onPick)
        dynamicOptions = options
        builtOptions = options().map { $0.raw + "|" + $0.label }
    }

    init(options: [(raw: String, label: String)], current: @escaping () -> String, onPick: @escaping (String) -> Void) {
        self.current = current
        self.onPick = onPick
        super.init(frame: .zero, pullsDown: true)
        bezelStyle = .automatic
        controlSize = .regular
        toolTip = "Sort By"
        setAccessibilityLabel("Sort By")
        menu?.delegate = self
        // The first item of a pull-down menu is the button face.
        let face = NSMenuItem()
        face.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort By")
        addItem(withTitle: "")
        menu?.items[0].image = face.image
        imagePosition = .imageOnly
        menu?.addItem(NSMenuItem.sectionHeader(title: "Sort By"))
        for option in options {
            let item = NSMenuItem(title: option.label, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.raw
            menu?.addItem(item)
        }
        updateChecks()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        onPick(raw)
        updateChecks()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let dynamicOptions {
            let options = dynamicOptions()
            let signature = options.map { $0.raw + "|" + $0.label }
            if signature != builtOptions {
                builtOptions = signature
                while menu.items.count > 2 { menu.removeItem(at: 2) }
                for option in options {
                    let item = NSMenuItem(title: option.label, action: #selector(pick(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = option.raw
                    menu.addItem(item)
                }
            }
        }
        updateChecks()
    }

    private func updateChecks() {
        let now = current()
        for item in menu?.items ?? [] {
            guard let raw = item.representedObject as? String else { continue }
            item.state = raw == now ? .on : .off
        }
    }
}
