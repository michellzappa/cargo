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

    /// Play for a row menu. Empty for a series, which plays from its episodes.
    func playRowActions(_ item: LibraryItem?) -> [RowAction] {
        guard let item, item.kind == .movie else { return [] }
        return [RowAction(title: "Play", choices: { [weak self] in self?.playChoices(item) ?? [] }) {}]
    }

    private func play(_ item: LibraryItem, season: Int?, episode: Int?, on screen: CargoRemotePlayerState) {
        guard let audience = playAudience(for: item) else { return }
        Task { @MainActor [weak self] in
            do {
                try await self?.sendPlayerAction(
                    .play(libraryItemID: item.id, season: season, episode: episode, startAt: nil, audience: audience), to: screen
                )
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// The watch rules over what this Mac shows: the Library, saved positions and the personal catalog.
    var watchState: CargoWatchState {
        let state = dashboardState
        return CargoWatchState(
            library: state.libraryItems.map { item in
                // The Mac has its own CargoRemoteLibraryItem. The rules read the shared one.
                CargoRemoteKit.CargoRemoteLibraryItem(
                    id: item.id, kind: item.kind == .movie ? .movie : .show, title: item.title, year: item.year,
                    relativePath: item.relativePath, sizeBytes: item.sizeBytes, addedAt: item.addedAt,
                    seasonCount: item.seasonCount, episodeCount: item.episodeCount, episodes: item.episodes,
                    metadata: state.metadata[item.id].map { metadata in
                        CargoRemoteKit.CargoRemoteTitleMetadata(
                            tmdbID: metadata.tmdbID, imdbID: metadata.imdbID, mediaType: metadata.mediaType.rawValue,
                            posterURL: metadata.posterURL?.absoluteString, overview: nil, rating: nil,
                            externalURL: metadata.pageURL.absoluteString, episodeCounts: metadata.episodeCounts
                        )
                    },
                    shelfID: item.shelfID
                )
            },
            playbackProgress: Array(state.playbackProgress.values),
            personalCatalog: state.personalCatalog
        )
    }

    /// Who watches this playback. A show with Together activity and no
    /// remembered choice asks first, and the answer becomes the title's default.
    /// Nil means the person cancelled.
    func playAudience(for item: LibraryItem) -> CargoAudienceID? {
        let watch = watchState
        guard let remote = watch.library.first(where: { $0.id == item.id }) else { return .me }
        switch watch.audienceChoice(for: remote) {
        case .use(let audience):
            return audience
        case .ask:
            let names = watch.audienceNames
            let alert = NSAlert()
            alert.messageText = "Who watches “\(item.displayTitle)”?"
            alert.informativeText = "Cargo remembers the answer for this title. Change it on the title page."
            alert.addButton(withTitle: names.name(for: .me))
            alert.addButton(withTitle: names.name(for: .together))
            alert.addButton(withTitle: "Cancel")
            let chosen: CargoAudienceID
            switch alert.runModal() {
            case .alertFirstButtonReturn: chosen = .me
            case .alertSecondButtonReturn: chosen = .together
            default: return nil
            }
            if let title = remote.personalTitle {
                Task { try? await editPersonalCatalog(.setDefaultAudience(title: title, audience: chosen)) }
            }
            return chosen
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
}
