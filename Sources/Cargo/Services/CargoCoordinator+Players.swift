import AppKit
import CargoRemoteKit
import Foundation

/// The Mac is a controller. It lists screens and sends player commands.
/// On the resident it reads the local player registry. In client mode it
/// reads the snapshot and posts to the resident.
extension CargoCoordinator {
    private static let lastScreenKey = "lastPlayScreenID"

    /// The state of every screen: from the snapshot in client mode, else from the registry.
    var screenPlayers: [CargoRemotePlayerState] {
        isRemoteClientMode
            ? (remoteClientSession.snapshot?.players ?? [])
            : (playerRegistry?.players() ?? [])
    }

    /// Screens to play on: online Apple TVs by name, then iPhones whose
    /// player is open (`CargoScreenList`).
    var playScreens: [CargoRemotePlayerState] { CargoScreenList.targets(screenPlayers) }

    /// The last screen used if it is online, else the first online screen.
    var currentPlayScreen: CargoRemotePlayerState? {
        let screens = playScreens
        let last = UserDefaults.standard.string(forKey: Self.lastScreenKey).flatMap(UUID.init)
        return screens.first { $0.screenID == last } ?? screens.first
    }

    /// The screen that shows Now Playing in the menu bar menu.
    var nowPlayingScreen: CargoRemotePlayerState? {
        let active = playScreens.filter { [.playing, .paused, .loading].contains($0.status) }
        return active.first { $0.screenID == currentPlayScreen?.screenID } ?? active.first
    }

    func sendPlayerAction(_ action: CargoRemotePlayerAction, to screen: CargoRemotePlayerState) async throws {
        if case .play = action {
            UserDefaults.standard.set(screen.screenID.uuidString, forKey: Self.lastScreenKey)
        }
        // The resident presses the Apple TV's volume button itself; the screen gets nothing.
        if case .volume(let step) = action, !isRemoteClientMode, let known = knownScreens.screen(id: screen.screenID) {
            guard let target = known.wakeTarget(devices: screenWaker.wakeDevices) else {
                throw CargoRemoteAPIError.playerTargetNotLinked(known.name)
            }
            let outcome = await screenWaker.pressVolume(up: step > 0, target: target)
            guard outcome.succeeded else { throw CargoRemoteAPIError.commandFailed(outcome.message) }
            return
        }
        let command: CargoRemotePlayerCommand
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            command = try await client.sendPlayerCommand(
                target: screen.screenID, action: action, issuedByName: remoteClientSession.defaultClientName
            )
        } else if let playerRegistry {
            command = CargoRemotePlayerCommand(
                targetScreenID: screen.screenID,
                issuedByName: Host.current().localizedName ?? "Cargo",
                issuedAt: Date(),
                action: action
            )
            try playerRegistry.enqueue(command, screenName: screen.screenName)
        } else {
            return
        }
        if playerCommandNotices.fetch == nil {
            playerCommandNotices.fetch = { [weak self] in await self?.playerCommandReceipts() }
        }
        playerCommandNotices.watch(command)
    }

    /// The receipts of recent player commands: from the registry on the
    /// resident, from the resident in client mode. Nil when it cannot be reached.
    private func playerCommandReceipts() async -> [CargoRemotePlayerCommandReceipt]? {
        if isRemoteClientMode {
            return try? await remoteClientSession.client?.playerCommandReceipts()
        }
        return playerRegistry?.commandReceipts()
    }

    // MARK: Now Playing actions

    /// Sends one command and shows an alert when it fails.
    func runPlayerAction(_ action: CargoRemotePlayerAction, on screen: CargoRemotePlayerState) {
        Task { @MainActor [weak self] in
            do {
                try await self?.sendPlayerAction(action, to: screen)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// Send to: play the same title on another screen at the same position,
    /// then stop the source.
    func moveTitle(from source: CargoRemotePlayerState, to target: CargoRemotePlayerState) {
        guard let play = CargoHandoff.playAction(
            for: source, positionSeconds: CargoHandoff.estimatedPosition(of: source, at: Date())
        ) else { return }
        Task { @MainActor [weak self] in
            do {
                try await self?.sendPlayerAction(play, to: target)
                try await self?.sendPlayerAction(.stop, to: source)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// The Library item behind a screen's title, when this Mac holds the file.
    private func localItem(for screen: CargoRemotePlayerState) -> LibraryItem? {
        guard !isRemoteClientMode, let id = screen.libraryItemID else { return nil }
        return state.libraryItems.first { $0.id == id }
    }

    /// Continue on This Mac: open the file here and stop the screen. The
    /// default video app of this Mac cannot start at a position, so the
    /// position does not carry over.
    func continueOnThisMac(_ screen: CargoRemotePlayerState) {
        guard let item = localItem(for: screen) else { return }
        guard playOnThisMac(item, season: screen.season, episode: screen.episode) else { return }
        runPlayerAction(.stop, on: screen)
    }

    /// The title or video page for what plays on `screen`, if it has one.
    func nowPlayingDestination(for screen: CargoRemotePlayerState) -> CargoNowPlayingDestination? {
        let items = dashboardState.libraryItems
        return screen.pageDestination { id in
            guard let item = items.first(where: { $0.id == id }) else { return nil }
            return (item.kind == .video, item.videoID)
        }
    }

    /// Asks the dashboard window to open the title or video page for Now Playing.
    func requestNowPlayingDestination(_ destination: CargoNowPlayingDestination) {
        NotificationCenter.default.post(
            name: .cargoNowPlayingDestinationRequested,
            object: self,
            userInfo: ["destination": destination]
        )
    }

    /// The Now Playing controls that follow the play/pause line, for the
    /// status menu and the sidebar menu.
    func nowPlayingMenuItems(for screen: CargoRemotePlayerState) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let destination = nowPlayingDestination(for: screen) {
            items.append(CargoClosureMenuItem(title: destination.openTitle) { [weak self] in
                self?.requestNowPlayingDestination(destination)
            })
            items.append(.separator())
        }
        func add(_ title: String, _ action: CargoRemotePlayerAction) {
            items.append(CargoClosureMenuItem(title: title) { [weak self] in self?.runPlayerAction(action, on: screen) })
        }
        add("Back 10 Seconds", .skip(seconds: -10))
        add("Forward 30 Seconds", .skip(seconds: 30))
        if screen.season != nil { add("Next Episode", .nextEpisode) }
        add(CargoSoundText.volumeUp, .volume(step: 1))
        add(CargoSoundText.volumeDown, .volume(step: -1))
        add(screen.isMuted ? CargoSoundText.unmute : CargoSoundText.mute, .mute(!screen.isMuted))

        let sleep = NSMenuItem(title: screen.sleepTimer.map { "Sleep Timer: \($0.label(at: Date()))" } ?? "Sleep Timer", action: nil, keyEquivalent: "")
        let sleepMenu = NSMenu()
        for choice in CargoSleepTimerSetting.menuChoices {
            let title = choice == .endOfItem && screen.season == nil ? "End of this movie" : choice.title
            sleepMenu.addItem(CargoClosureMenuItem(title: title) { [weak self] in
                self?.runPlayerAction(.sleepTimer(choice), on: screen)
            })
        }
        if screen.sleepTimer != nil {
            sleepMenu.addItem(.separator())
            sleepMenu.addItem(CargoClosureMenuItem(title: "Turn Off") { [weak self] in
                self?.runPlayerAction(.sleepTimer(.off), on: screen)
            })
        }
        sleep.submenu = sleepMenu
        items.append(sleep)

        if !screen.subtitleTracks.isEmpty {
            let tracks: [(String, String?)] = [("Off", nil)] + screen.subtitleTracks.map { ($0.label, $0.id) }
            items.append(trackMenu("Subtitles", tracks: tracks, selectedID: screen.subtitleTrackID) { [weak self] id in
                self?.runPlayerAction(.setSubtitle(trackID: id), on: screen)
            })
        }
        if !screen.audioTracks.isEmpty {
            let tracks: [(String, String?)] = screen.audioTracks.map { ($0.label, $0.id) }
            items.append(trackMenu("Audio", tracks: tracks, selectedID: screen.audioTrackID) { [weak self] id in
                guard let id else { return }
                self?.runPlayerAction(.setAudio(trackID: id), on: screen)
            })
        }

        let targets = CargoHandoff.targets(from: screen, among: playScreens)
        if !targets.isEmpty {
            let send = NSMenuItem(title: "Send to", action: nil, keyEquivalent: "")
            let sendMenu = NSMenu()
            for target in targets {
                sendMenu.addItem(CargoClosureMenuItem(title: target.screenName) { [weak self] in
                    self?.moveTitle(from: screen, to: target)
                })
            }
            send.submenu = sendMenu
            items.append(send)
        }
        if localItem(for: screen) != nil {
            items.append(CargoClosureMenuItem(title: "Continue on This Mac") { [weak self] in
                self?.continueOnThisMac(screen)
            })
        }
        items.append(.separator())
        add("Stop", .stop)
        return items
    }

    private func trackMenu(
        _ title: String, tracks: [(label: String, id: String?)], selectedID: String?,
        select: @escaping (String?) -> Void
    ) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for track in tracks {
            let item = CargoClosureMenuItem(title: track.label) { select(track.id) }
            item.state = track.id == selectedID ? .on : .off
            menu.addItem(item)
        }
        parent.submenu = menu
        return parent
    }
}
