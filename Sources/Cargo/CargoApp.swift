import AppKit
import CargoRemoteKit
import HouseKit
import HouseKitSparkle

@main
@MainActor
final class CargoAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// Sparkle. Feed and key come from Info.plist (housekit docs/releasing.md).
    private let updates = SparkleUpdater(appName: "Cargo")
    private lazy var updateRelaunchHold = CargoUpdateRelaunchHold { [weak self] in
        guard let self else { return false }
        let screenPlays = self.remotePlayerRegistry.players().contains { $0.status == .playing || $0.status == .loading }
        return screenPlays || !self.streamMetrics.streams().isEmpty
    }
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var statusHeaderItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private var refreshTask: Task<Void, Never>?
    private let coordinator = CargoCoordinator()
    private let keychainStore = KeychainStore()
    private let notificationService = CargoNotificationService()
    private lazy var mainWindowController = MainWindowController(coordinator: coordinator)
    private var devicesPage: DevicesPage?
    private let connectionSampler = CargoConnectionSampler()
    private let streamMetrics = CargoStreamMetrics(historyURL: CargoStreamMetrics.defaultHistoryURL)
    private let cpuSampler = CargoProcessCPUSampler()
    private let buildThrottle = CargoBuildThrottle()
    private var buildThrottleTask: Task<Void, Never>?
    /// Held while a stream plays: no App Nap, no idle sleep, low timer latency.
    private var streamActivity: NSObjectProtocol?
    private lazy var settingsWindowController = SettingsWindowController.cargo(
        coordinator: coordinator,
        diagnostics: CargoDiagnosticsPage(
            sampler: connectionSampler,
            cpuSampler: cpuSampler,
            streamMetrics: streamMetrics,
            buildThrottle: buildThrottle,
            playerRegistry: remotePlayerRegistry,
            listenerStatus: { [weak self] in self?.residentListenerStatus ?? "Stopped" }
        ),
        devicesPage: { [weak self] page in self?.devicesPage = page }
    )
    private lazy var remoteAPIController = CargoRemoteController(coordinator: coordinator)
    private let remoteAPIEventFeed = CargoRemoteEventFeed()
    private lazy var remotePlayerRegistry = CargoRemotePlayerRegistry(presence: coordinator.remotePresenceRegistry)
    private var remoteAPIServer: CargoHTTPServer?
    private let bonjour = CargoBonjourAdvertiser()
    private var remoteAPIToken: String?
    private var remoteAPIScope: CargoRemoteNetworkScope?
    private var theaterServer: TheaterHTTPServer?
    private var theaterServerConfig: TheaterHTTPServer.Configuration?

    private var residentListenerStatus: String {
        guard remoteAPIServer != nil, let scope = remoteAPIScope else { return "Stopped" }
        if scope == .off { return "Off · this Mac only, Port \(CargoHTTPServer.Configuration.defaultPort)" }
        return "\(scope.displayName) · Port \(CargoHTTPServer.Configuration.defaultPort)"
    }

    static func main() {
        if CargoCLI.isInvocation { CargoCLI.runAndExit() }
        if CargoMCP.isInvocation { CargoMCP.runAndExit() }
        let application = NSApplication.shared
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            // Tests build their own coordinators and windows. Avoid starting
            // the live resident app, HTTP server, or background cycle.
            application.run()
            return
        }
        CargoMacAppearance.selected().apply(to: application)
        let delegate = CargoAppDelegate()
        application.delegate = delegate
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Cargo is resident in the menu bar when it has no UI open. A window
        // promotes it to a normal foreground app; see MainWindowController.
        NSApplication.shared.setActivationPolicy(.accessory)
        updates.relaunchGate = { [weak self] version, resume in
            self?.updateRelaunchHold.gate(version: version, resume: resume) ?? false
        }
        NSApplication.shared.mainMenu = makeMainMenu()
        notificationService.requestAuthorization()
        coordinator.onDiskWarning = { [notificationService] title, body in
            notificationService.post(title: title, body: body)
        }
        coordinator.onLeavingSoonNotice = { [notificationService] title, body in
            notificationService.post(title: title, body: body)
        }
        coordinator.onNewSeasonNotice = { [notificationService] title, body in
            notificationService.post(title: title, body: body)
        }
        coordinator.onDigitalReleaseNotice = { [notificationService] title, body in
            notificationService.post(title: title, body: body)
        }
        coordinator.onYouTubeNotice = { [notificationService] title, body in
            notificationService.post(title: title, body: body)
        }
        coordinator.startTheaterCache()
        // The Mac widget reads what plays from a file in the App Group (#125).
        coordinator.nowPlayingWidgetWriter = CargoNowPlayingWidgetWriter { [coordinator] in coordinator.screenPlayers }
        coordinator.nowPlayingWidgetWriter?.playersChanged()
        if LaunchAtLogin.isEnabled != coordinator.state.settings.launchAtLoginEnabled {
            try? LaunchAtLogin.setEnabled(coordinator.state.settings.launchAtLoginEnabled)
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = MenuBarPlate.image { context in
                CargoBrand.drawPlayMark(in: context, rect: MenuBarPlate.field, color: CGColor(gray: 1, alpha: 0.94))
            }
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Cargo menu")
            button.toolTip = "Cargo"
        }

        startRemoteAPI()
        startBuildThrottle()
        startTheaterServer()
        startRemoteClientIfConfigured()
        if coordinator.needsChillVerification {
            Task { await coordinator.verifyChillConnection() }
        }

        // House menu: header, the actions, then the shared tail.
        statusMenu = NSMenu()
        statusHeaderItem = StatusMenu.sectionHeader("Cargo")
        statusMenu.addItem(statusHeaderItem)
        statusMenu.addItem(NSMenuItem(title: "Open Cargo", action: #selector(showDashboard(_:)), keyEquivalent: "o"))
        statusMenu.addItem(NSMenuItem(title: "Add Transfer…", action: #selector(addTransfer(_:)), keyEquivalent: "n"))
        statusMenu.addItem(NSMenuItem(title: "Refresh", action: #selector(refreshNow(_:)), keyEquivalent: "r"))
        statusMenu.addItem(.separator())
        statusMenu.addItem(NSMenuItem(title: "Edit Watchlist on IMDb…", action: #selector(openWatchlist(_:)), keyEquivalent: "i"))
        statusMenu.items.forEach { $0.target = self }
        StatusMenu.appendStandardTail(
            to: statusMenu,
            appName: "Cargo",
            target: self,
            settings: #selector(showSettings(_:)),
            launchAtLogin: #selector(toggleLaunchAtLogin(_:)),
            launchAtLoginEnabled: coordinator.state.settings.launchAtLoginEnabled,
            quit: #selector(quitCargo(_:)),
            updates: updates
        )
        launchAtLoginItem = statusMenu.items.first { $0.title == "Launch at Login" }
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        statusItem.isVisible = true

        mainWindowController.openSettings = { [weak self] in self?.showSettings(nil) }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(coordinatorDidChange(_:)),
            name: CargoCoordinator.didChange,
            object: coordinator
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
        updateStatusMenu()
        // Cargo always starts quietly in the menu bar and opens its window
        // only on explicit user action (Open Cargo, Finder/Spotlight reopen, or cargo://).
        coordinator.recheckPendingLibraryTrash()
        startBackgroundCycle()
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTask?.cancel()
        buildThrottleTask?.cancel()
        buildThrottle.release()
        remoteAPIServer?.stop()
        bonjour.stop()
        theaterServer?.stop()
        Task {
            await CargoVODHLS.shared.releaseAll()
            await TheaterMediaEngine.shared.stopAll()
            await coordinator.remoteClientSession.disconnect()
        }
    }

    /// Every 5 s: build processes go to the background band while a stream
    /// plays. The first step gives back the priority a crashed run left.
    private func startBuildThrottle() {
        buildThrottle.release()
        buildThrottleTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                let streaming = !self.streamMetrics.streams().isEmpty
                self.buildThrottle.update(streaming: streaming)
                self.holdStreamActivity(streaming)
            }
        }
    }

    /// Cargo has no window most of the time, so macOS may put it in App Nap:
    /// lower CPU and I/O priority and late timers. A stream must not wait for that.
    private func holdStreamActivity(_ streaming: Bool) {
        if streaming, streamActivity == nil {
            streamActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled, .latencyCritical],
                reason: "Cargo is streaming to a screen"
            )
        } else if !streaming, let activity = streamActivity {
            ProcessInfo.processInfo.endActivity(activity)
            streamActivity = nil
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == PutIOOAuth.redirectURI.scheme {
            switch url.host {
            case "oauth":
                Task { @MainActor in
                    do {
                        try await coordinator.finishPutIOAuthorization(from: url)
                    } catch {
                        NSAlert(error: error).runModal()
                    }
                }
            case "settings":
                showSettings(nil)
            case "pair":
                // cargo://pair?url=…&token=… — the resident's pairing link, opened directly.
                guard let link = CargoPairingLink(parsing: url) else { break }
                showSettings(nil)
                settingsWindowController.show(page: CargoSettingsPage.network.index)
                devicesPage?.connect(with: link)
            case "open":
                // cargo://open?page=library
                let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?.value
                mainWindowController.show(page: Page.macSidebarOrder.first { $0.title.lowercased() == name?.lowercased() })
            case "snapshot":
                // cargo://snapshot?page=library&to=/path.png — debugging aid: renders the window to a PNG.
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let name = items.first { $0.name == "page" }?.value
                let path = items.first { $0.name == "to" }?.value ?? NSTemporaryDirectory() + "cargo-snapshot.png"
                mainWindowController.show(page: Page.macSidebarOrder.first { $0.title.lowercased() == name?.lowercased() })
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [mainWindowController] in
                    guard let view = mainWindowController.window?.contentView?.superview,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
            default:
                break
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { mainWindowController.show() }
        return true
    }

    // MARK: - Background cycle

    private func startRemoteAPI() {
        coordinator.playerRegistry = remotePlayerRegistry
        remoteAPIServer?.stop()
        remoteAPIServer = nil
        bonjour.stop()
        do {
            let token = try keychainStore.ensureRemoteAPIToken()
            let localCLIToken = try keychainStore.ensureLocalCLIToken()
            let scope = coordinator.state.settings.remoteNetworkScope
            let playbackSessions = CargoPlaybackSessionStore(extensionVideoResolver: { [weak coordinator] target in
                guard let coordinator else {
                    throw CargoExtensionVideoRelayError.unsupportedFormat
                }
                let (_, resolved) = try await coordinator.extensionRegistry.resolveVideo(
                    extensionID: target.extensionID,
                    sourceID: target.sourceID,
                    videoID: target.videoID
                )
                return try await CargoExtensionVideoRelay.prepareStream(target: target, resolved: resolved)
            }, sponsorSegments: { [weak coordinator] videoID, file in
                await coordinator?.sponsorSegments(videoID: videoID, videoFile: file) ?? []
            }, introMarkers: { [weak coordinator] target, duration in
                await coordinator?.introMarkers(for: target, durationSeconds: duration) ?? []
            })
            let router = CargoRemoteAPIRouter(
                controller: remoteAPIController,
                token: token,
                localCLIToken: localCLIToken,
                networkScope: scope,
                pairedDevices: coordinator.pairedDevices,
                eventFeed: remoteAPIEventFeed,
                presenceRegistry: coordinator.remotePresenceRegistry,
                playerRegistry: remotePlayerRegistry,
                playbackSessions: playbackSessions,
                knownScreens: coordinator.knownScreens,
                screenPairings: coordinator.screenPairings,
                waker: coordinator.screenWaker,
                connectionSampler: connectionSampler,
                streamMetrics: streamMetrics,
                cpuSampler: cpuSampler,
                buildThrottle: buildThrottle
            )
            // The key-frame pre-scan waits while a stream plays.
            let metrics = streamMetrics
            Task { await CargoKeyframePrescan.shared.setBusyCheck { !metrics.streams().isEmpty } }
            // So do the seek previews (cargo#497).
            Task { await CargoSeekPreviews.shared.setBusyCheck { !metrics.streams().isEmpty } }
            let configuration = CargoHTTPServer.Configuration(
                host: scope.bindHost,
                port: CargoHTTPServer.Configuration.defaultPort
            )
            // Media requests skip the main actor, so a busy main thread cannot stall a stream (cargo#329).
            let streamRoute = CargoPlaybackStreamRoute(sessions: playbackSessions)
            let server = CargoHTTPServer(configuration: configuration, streamMetrics: streamMetrics) { request in
                if CargoPlaybackStreamRoute.matches(request) {
                    return await streamRoute.respond(request)
                }
                return await router.handle(request)
            }
            try server.start()
            remoteAPIServer = server
            remoteAPIToken = token
            remoteAPIScope = scope
            // Only a resident that listens beyond this Mac is findable.
            bonjour.update(
                enabled: scope == .localNetwork,
                id: coordinator.remotePresenceRegistry.residentID,
                name: coordinator.remotePresenceRegistry.snapshot().residentName,
                port: CargoHTTPServer.Configuration.defaultPort
            )
        } catch {
            remoteAPIToken = nil
            remoteAPIScope = nil
            bonjour.stop()
            NSLog("Cargo remote API could not start: %@", error.localizedDescription)
        }
    }

    private func startRemoteClientIfConfigured() {
        let settings = coordinator.state.settings
        guard settings.remoteClientEnabled, !settings.remoteServerURL.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await coordinator.remoteClientSession.connect(
                baseURLString: settings.remoteServerURL,
                token: keychainStore.readRemoteClientToken() ?? ""
            )
        }
    }

    private func restartRemoteAPIIfNeeded() {
        let scope = coordinator.state.settings.remoteNetworkScope
        let token = keychainStore.readRemoteAPIToken()
        guard remoteAPIScope == scope, remoteAPIToken != nil, remoteAPIToken == token else {
            startRemoteAPI()
            return
        }
    }

    private func startTheaterServer() {
        theaterServer?.stop()
        theaterServer = nil
        theaterServerConfig = nil

        let settings = coordinator.state.settings
        guard settings.theaterEnabled else { return }
        let host = settings.theaterBindAllInterfaces ? "0.0.0.0" : "127.0.0.1"
        let port = (1024...65535).contains(settings.theaterPort)
            ? settings.theaterPort
            : TheaterHTTPServer.Configuration.defaultPort
        let configuration = TheaterHTTPServer.Configuration(host: host, port: port)
        let router = TheaterRouter(store: coordinator)
        let server = TheaterHTTPServer(configuration: configuration) { request in
            await router.handle(request)
        }
        do {
            try server.start()
            theaterServer = server
            theaterServerConfig = configuration
            Task { @MainActor [weak self] in
                await self?.coordinator.refreshTheaterExposureStatus()
            }
        } catch {
            NSLog("Cargo Theater server could not start: %@", error.localizedDescription)
        }
    }

    private func restartTheaterServerIfNeeded() {
        let settings = coordinator.state.settings
        if !settings.theaterEnabled {
            if theaterServer != nil {
                theaterServer?.stop()
                theaterServer = nil
                theaterServerConfig = nil
            }
            return
        }
        let host = settings.theaterBindAllInterfaces ? "0.0.0.0" : "127.0.0.1"
        let port = (1024...65535).contains(settings.theaterPort)
            ? settings.theaterPort
            : TheaterHTTPServer.Configuration.defaultPort
        let desired = TheaterHTTPServer.Configuration(host: host, port: port)
        guard theaterServerConfig == desired, theaterServer != nil else {
            startTheaterServer()
            return
        }
    }

    private func startBackgroundCycle() {
        refreshTask?.cancel()
        coordinator.refreshInboxListing()
        coordinator.youtubeDiscover.startLoop()
        coordinator.extensionRegistry.startLoop()
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let summary = await coordinator.runBackgroundCycle()
                notify(summary)
                coordinator.startTitlePreload()
                let minutes = max(1, coordinator.state.settings.refreshIntervalMinutes)
                try? await Task.sleep(for: .seconds(minutes * 60))
            }
        }
    }

    @objc private func coordinatorDidChange(_ notification: Notification) {
        let isPlaybackOnly = notification.userInfo?[CargoCoordinator.isPlaybackOnlyKey] as? Bool == true
        remoteAPIEventFeed.publish(isPlaybackOnly ? .playback : .content)
        restartRemoteAPIIfNeeded()
        restartTheaterServerIfNeeded()
        updateStatusMenu()
    }

    // MARK: - Menus

    private func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        let appMenu = NSMenu(title: "Cargo")
        appMenu.addItem(withTitle: "About Cargo", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Cargo", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Close Cargo", action: #selector(closeToMenuBar(_:)), keyEquivalent: "q").target = self
        mainMenu.addItem(withTitle: "Cargo", action: nil, keyEquivalent: "").submenu = appMenu

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open Cargo", action: #selector(showDashboard(_:)), keyEquivalent: "o").target = self
        fileMenu.addItem(withTitle: "Add Transfer…", action: #selector(addTransfer(_:)), keyEquivalent: "n").target = self
        fileMenu.addItem(withTitle: "Add Transfer from Clipboard", action: #selector(pasteTransfer(_:)), keyEquivalent: "V").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Refresh", action: #selector(refreshNow(_:)), keyEquivalent: "r").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Edit Watchlist on IMDb…", action: #selector(openWatchlist(_:)), keyEquivalent: "i").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        mainMenu.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = fileMenu

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Search Cargo…", action: #selector(MainWindowController.showSearch(_:)), keyEquivalent: "k").target = mainWindowController
        mainMenu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = editMenu

        let viewMenu = NSMenu(title: "View")
        for (index, page) in Page.macSidebarOrder.enumerated() {
            let item = viewMenu.addItem(
                withTitle: page.title,
                action: #selector(MainWindowController.selectPage(_:)),
                keyEquivalent: index < 9 ? String(index + 1) : ""
            )
            item.tag = index
            item.target = mainWindowController
        }
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Toggle Sidebar", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
            .keyEquivalentModifierMask = [.command, .control]
        mainMenu.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = viewMenu

        let goMenu = NSMenu(title: "Go")
        goMenu.addItem(withTitle: "Back", action: #selector(MainWindowController.goBack(_:)), keyEquivalent: "[").target = mainWindowController
        goMenu.addItem(.separator())
        goMenu.addItem(withTitle: "Find on Page", action: #selector(MainWindowController.findOnPage(_:)), keyEquivalent: "f").target = mainWindowController
        goMenu.addItem(.separator())
        let next = goMenu.addItem(withTitle: "Next Page", action: #selector(MainWindowController.selectNextPage(_:)), keyEquivalent: "\t")
        next.keyEquivalentModifierMask = [.control]
        next.target = mainWindowController
        let previous = goMenu.addItem(withTitle: "Previous Page", action: #selector(MainWindowController.selectPreviousPage(_:)), keyEquivalent: "\t")
        previous.keyEquivalentModifierMask = [.control, .shift]
        previous.target = mainWindowController
        mainMenu.addItem(withTitle: "Go", action: nil, keyEquivalent: "").submenu = goMenu

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        mainMenu.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu
        NSApplication.shared.windowsMenu = windowMenu

        return mainMenu
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        updateStatusMenu()
    }

    private func updateStatusMenu() {
        guard statusMenu != nil else { return }
        let state = coordinator.dashboardState
        var parts: [String] = []
        parts.append(coordinator.dashboardIsConnected
            ? coordinator.dashboardPutIOStatus.replacingOccurrences(of: "Connected as ", with: "")
            : "Not connected")
        if !state.transfers.isEmpty { parts.append("\(state.transfers.count) transfers") }
        let inboxCount = coordinator.isRemoteClientMode
            ? state.localJobs.filter { $0.status != .completed }.count
            : coordinator.inboxListing.count
        if inboxCount > 0 { parts.append("\(inboxCount) in Inbox") }
        if coordinator.lastPersistError != nil { parts.append("⚠︎ state not saved") }
        statusHeaderItem.title = parts.joined(separator: " · ")
        launchAtLoginItem.state = state.settings.launchAtLoginEnabled ? .on : .off
        updateNowPlayingItems()
    }

    private static let nowPlayingTag = 7_100

    /// A "Now Playing" section after the header while a screen plays.
    private func updateNowPlayingItems() {
        for item in statusMenu.items.filter({ $0.tag == Self.nowPlayingTag }) {
            statusMenu.removeItem(item)
        }
        guard let screen = coordinator.nowPlayingScreen else { return }
        var items: [NSMenuItem] = [.separator(), StatusMenu.sectionHeader("Now Playing")]
        var title = screen.title ?? "Now Playing"
        if let season = screen.season, let episode = screen.episode {
            title += " · " + CargoEpisodeCode.text(season: season, episode: episode)
        }
        let line = NSMenuItem(
            title: "\(title) · \(screen.screenName) · \(CargoNowPlayingFormat.progress(of: screen))",
            action: nil, keyEquivalent: ""
        )
        line.isEnabled = false
        items.append(line)
        if screen.status != .loading {
            let toggle = NSMenuItem(
                title: screen.status == .playing ? "Pause" : "Play",
                action: #selector(toggleNowPlaying(_:)), keyEquivalent: ""
            )
            toggle.target = self
            toggle.representedObject = screen.screenID
            items.append(toggle)
        }
        items += coordinator.nowPlayingMenuItems(for: screen)
        for (offset, item) in items.enumerated() {
            item.tag = Self.nowPlayingTag
            statusMenu.insertItem(item, at: 1 + offset)
        }
    }

    @objc func toggleNowPlaying(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let screen = coordinator.playScreens.first(where: { $0.screenID == id }) else { return }
        let action: CargoRemotePlayerAction = screen.status == .playing ? .pause : .resume
        Task { @MainActor [weak self] in
            do {
                try await self?.coordinator.sendPlayerAction(action, to: screen)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    // MARK: - Actions

    @objc func showDashboard(_ sender: Any?) {
        mainWindowController.show()
    }

    @objc func showSettings(_ sender: Any?) {
        showAsRegularApp()
        settingsWindowController.show()
    }

    @objc func addTransfer(_ sender: Any?) {
        mainWindowController.show()
        mainWindowController.addTransfer(sender)
    }

    @objc func pasteTransfer(_ sender: Any?) {
        mainWindowController.show()
        mainWindowController.pasteTransfer(sender)
    }

    /// The configured IMDb list, in the browser — that is where the list is edited.
    @objc func openWatchlist(_ sender: Any?) {
        guard let url = URL(string: coordinator.state.settings.imdbWatchlistURL) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func refreshNow(_ sender: Any?) {
        mainWindowController.refreshNow(sender)
    }

    @objc func toggleLaunchAtLogin(_ sender: Any?) {
        let enabled = !coordinator.state.settings.launchAtLoginEnabled
        do {
            try coordinator.updateSettings { $0.launchAtLoginEnabled = enabled }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc func quitCargo(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    /// ⌘Q closes the normal app UI but leaves Cargo's background services and
    /// menu-bar item running. The explicit Quit action in the status menu is
    /// still a real termination path.
    @objc private func closeToMenuBar(_ sender: Any?) {
        for window in NSApp.windows where window.isVisible {
            window.close()
        }
        NSApp.setActivationPolicy(.accessory)
        NSApp.hide(nil)
    }

    private func showAsRegularApp() {
        NSApp.setActivationPolicy(.regular)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard NSApp.activationPolicy() != .accessory else { return }
        let closing = notification.object as? NSWindow
        let hasOtherVisibleWindow = NSApp.windows.contains { window in
            window !== closing && window.isVisible && window.level == .normal && window.canBecomeMain
        }
        if !hasOtherVisibleWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - Notifications

    private func notify(_ summary: CargoBackgroundCycleSummary) {
        guard coordinator.state.settings.notificationsEnabled, summary.hasMeaningfulChanges else { return }

        func plural(_ count: Int, _ noun: String, _ pluralNoun: String? = nil) -> String {
            "\(count) \(count == 1 ? noun : (pluralNoun ?? noun + "s"))"
        }
        var lines: [String] = []
        if !summary.discovered.isEmpty { lines.append("Found \(plural(summary.discovered.count, "new media item"))") }
        if !summary.watchlistAdded.isEmpty { lines.append("Watchlist added \(plural(summary.watchlistAdded.count, "title"))") }
        if !summary.deleted.isEmpty { lines.append("Removed \(plural(summary.deleted.count, "remote file"))") }
        if !summary.deletedFolders.isEmpty { lines.append("Removed \(plural(summary.deletedFolders.count, "empty folder"))") }
        if !summary.extracting.isEmpty { lines.append("Unpacking \(plural(summary.extracting.count, "archive"))") }
        if !summary.organized.isEmpty {
            lines.append("Organized \(plural(summary.organized.count, "item"))")
        } else if !summary.downloaded.isEmpty {
            lines.append("Downloaded \(plural(summary.downloaded.count, "item")) to Inbox")
        }
        if !summary.failures.isEmpty {
            lines.append(summary.failures.count == 1 ? "1 item needs attention" : "\(summary.failures.count) items need attention")
        }
        notificationService.post(title: "Cargo workflow updated", body: lines.joined(separator: " · "))
    }
}
