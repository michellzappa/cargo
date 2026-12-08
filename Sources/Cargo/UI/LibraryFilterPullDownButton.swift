import AppKit
import CargoRemoteKit

/// The filter menu of the Library: Hide Watched and one Show Only check (`CargoLibraryFilter`), the same
/// choices as the iPhone filter menu. The menu is built each time it opens.
final class LibraryFilterPullDownButton: NSPopUpButton, NSMenuDelegate {
    private let current: () -> CargoLibraryFilter
    private let onChange: (CargoLibraryFilter) -> Void

    init(current: @escaping () -> CargoLibraryFilter, onChange: @escaping (CargoLibraryFilter) -> Void) {
        self.current = current
        self.onChange = onChange
        super.init(frame: .zero, pullsDown: true)
        bezelStyle = .automatic
        controlSize = .regular
        toolTip = "Filter"
        setAccessibilityLabel("Filter")
        imagePosition = .imageOnly
        menu?.delegate = self
        // The first item of a pull-down menu is the button face.
        addItem(withTitle: "")
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshFace()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The face shows a filled symbol while the filter hides rows.
    func refreshFace() {
        let filter = current()
        let symbol = filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease"
        menu?.items.first?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Filter")
        setAccessibilityValue(filter.summary)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let filter = current()
        while menu.items.count > 1 { menu.removeItem(at: 1) }
        let hide = NSMenuItem(
            title: CargoLibraryFilter.hideWatchedTitle, action: #selector(toggleHideWatched(_:)), keyEquivalent: ""
        )
        hide.target = self
        hide.state = filter.hideWatched ? .on : .off
        menu.addItem(hide)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: CargoLibraryFilter.showOnlyTitle))
        let everything = NSMenuItem(
            title: CargoLibraryFilter.everythingTitle, action: #selector(pickCheck(_:)), keyEquivalent: ""
        )
        everything.target = self
        everything.state = filter.check == nil ? .on : .off
        menu.addItem(everything)
        for check in CargoLibraryCheck.allCases {
            let item = NSMenuItem(title: check.title, action: #selector(pickCheck(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = check.rawValue
            item.state = filter.check == check ? .on : .off
            menu.addItem(item)
        }
    }

    @objc private func toggleHideWatched(_ sender: NSMenuItem) {
        var filter = current()
        filter.hideWatched.toggle()
        onChange(filter)
        refreshFace()
    }

    @objc private func pickCheck(_ sender: NSMenuItem) {
        var filter = current()
        filter.check = (sender.representedObject as? String).flatMap(CargoLibraryCheck.init(rawValue:))
        onChange(filter)
        refreshFace()
    }
}
