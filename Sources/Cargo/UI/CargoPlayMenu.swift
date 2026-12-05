import AppKit
import CargoRemoteKit

/// One place that Play can send a movie or an episode to.
struct CargoPlayChoice {
    let title: String
    let isThisMac: Bool
    let handler: @MainActor () -> Void
}

/// Play on Mac. The choices are this Mac, when it holds the file, and every
/// online screen. One choice plays at once. More than one asks where.
extension CargoCoordinator {
    func playChoices(_ item: LibraryItem, season: Int? = nil, episode: Int? = nil) -> [CargoPlayChoice] {
        var choices: [CargoPlayChoice] = []
        if !isRemoteClientMode {
            choices.append(CargoPlayChoice(title: "This Mac", isThisMac: true) { [weak self] in
                self?.playOnThisMac(item, season: season, episode: episode)
            })
        }
        let current = currentPlayScreen?.screenID
        let screens = playScreens
        for screen in screens.filter({ $0.screenID == current }) + screens.filter({ $0.screenID != current }) {
            choices.append(CargoPlayChoice(title: screen.screenName, isThisMac: false) { [weak self] in
                self?.play(item, season: season, episode: episode, on: screen)
            })
        }
        return choices
    }

    /// Play for a button. `view` anchors the menu.
    func play(_ item: LibraryItem, season: Int? = nil, episode: Int? = nil, from view: NSView) {
        let choices = playChoices(item, season: season, episode: episode)
        if choices.count == 1 {
            choices[0].handler()
        } else if choices.isEmpty {
            let alert = NSAlert()
            alert.messageText = "No screen is online"
            alert.informativeText = "Open Cargo on an Apple TV, then try again."
            alert.runModal()
        } else {
            let menu = NSMenu()
            choices.forEach { menu.addItem(CargoClosureMenuItem(title: $0.title, handler: $0.handler)) }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 2), in: view)
        }
    }

    /// Play for a row menu. A movie or a downloaded video plays. Empty for a series, which plays from its episodes.
    func playRowActions(_ item: LibraryItem?) -> [RowAction] {
        guard let item, item.kind == .movie || item.kind == .video else { return [] }
        return [RowAction(title: "Play", choices: { [weak self] in self?.playChoices(item) ?? [] }) {}]
    }

    private func play(_ item: LibraryItem, season: Int?, episode: Int?, on screen: CargoRemotePlayerState) {
        Task { @MainActor [weak self] in
            do {
                try await self?.sendPlayerAction(
                    .play(libraryItemID: item.id, season: season, episode: episode, startAt: nil), to: screen
                )
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// Opens the file in the default video app of this Mac.
    @discardableResult
    func playOnThisMac(_ item: LibraryItem, season: Int?, episode: Int?) -> Bool {
        var opened = false
        if let root = libraryRootURL() {
            let accessing = root.startAccessingSecurityScopedResource()
            defer { if accessing { root.stopAccessingSecurityScopedResource() } }
            let url: URL? = if let season, let episode {
                episodeFileURL(for: item, season: season, episode: episode)
            } else {
                root.appendingPathComponent(item.relativePath)
            }
            if let url, FileManager.default.fileExists(atPath: url.path) {
                opened = NSWorkspace.shared.open(url)
            }
        }
        if !opened {
            let alert = NSAlert()
            alert.messageText = "Cannot play “\(item.displayTitle)” on this Mac"
            alert.informativeText = "Check that the library drive is connected and that an app on this Mac can open the video."
            alert.runModal()
        }
        return opened
    }
}

/// A menu item that runs a closure.
final class CargoClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @MainActor @objc private func run() { handler() }

    /// The item for a row action with choices. It reads the choices when the
    /// menu opens, so the screen list is current.
    @MainActor
    static func play(title: String, choices: [CargoPlayChoice]) -> NSMenuItem {
        if choices.count == 1, let only = choices.first {
            return CargoClosureMenuItem(title: only.isThisMac ? title : "\(title) on \(only.title)", handler: only.handler)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if !choices.isEmpty {
            let submenu = NSMenu()
            choices.forEach { submenu.addItem(CargoClosureMenuItem(title: $0.title, handler: $0.handler)) }
            item.submenu = submenu
        }
        return item
    }

    /// The item for a row action with children. `run` runs the child that the user picks.
    @MainActor
    static func submenu(
        title: String, children: [RowAction], run: @escaping @MainActor (RowAction) -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for child in children {
            if child.isSeparatorBefore { submenu.addItem(.separator()) }
            let entry = CargoClosureMenuItem(title: child.title) { run(child) }
            entry.isEnabled = child.isEnabled
            if child.isDestructive {
                entry.attributedTitle = NSAttributedString(string: child.title, attributes: [.foregroundColor: NSColor.systemRed])
            }
            submenu.addItem(entry)
        }
        item.submenu = submenu
        return item
    }
}

extension NSMenu {
    /// A menu for row actions, such as the More menu of a title page. It runs the handler of the
    /// action the user picks. A title page builds it from the same row actions as the row menus.
    @MainActor
    convenience init(rowActions: [RowAction]) {
        self.init()
        autoenablesItems = false
        for action in rowActions {
            if action.isSeparatorBefore {
                addItem(.separator())
                if action.title.isEmpty { continue }
            }
            if let choices = action.choices {
                addItem(CargoClosureMenuItem.play(title: action.title, choices: choices()))
            } else if !action.children.isEmpty {
                addItem(CargoClosureMenuItem.submenu(title: action.title, children: action.children) { $0.handler() })
            } else {
                let item = CargoClosureMenuItem(title: action.title, handler: action.handler)
                item.isEnabled = action.isEnabled
                if action.isDestructive {
                    item.attributedTitle = NSAttributedString(
                        string: action.title, attributes: [.foregroundColor: NSColor.systemRed]
                    )
                }
                addItem(item)
            }
        }
    }
}
