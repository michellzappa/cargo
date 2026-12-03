import AppKit
import CargoRemoteKit

/// Library header strip: free space bar, forecast line, and a menu with the size per shelf.
@MainActor
final class LibrarySpaceView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let bar = CargoProgressBar()
    private var summary: CargoLibraryDiskSummary?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        addSubview(bar)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 300),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel("Library disk space")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ summary: CargoLibraryDiskSummary?) {
        self.summary = summary
        isHidden = summary == nil
        guard let summary else { return }
        label.stringValue = "\(summary.freeLine) · \(summary.forecast.line)"
        bar.fraction = summary.usedFraction
        toolTip = "Click for size per shelf"
        setAccessibilityValue(label.stringValue)
    }

    override func mouseDown(with event: NSEvent) {
        guard let summary else { return }
        let menu = NSMenu()
        let header = NSMenuItem(title: "Size per shelf", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for shelf in summary.shelves {
            let count = shelf.titles == 1 ? "1 title" : "\(shelf.titles) titles"
            menu.addItem(NSMenuItem(title: "\(shelf.name)  \(Formatters.bytes(shelf.bytes)) · \(count)", action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Library total  \(Formatters.bytes(summary.libraryBytes))", action: nil, keyEquivalent: ""))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }
}
