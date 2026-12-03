import CargoRemoteKit
import AppKit
import EasySubsKit
import HouseKit
import ItsytvCore

extension SettingsWindowController {
    /// Library · Sources · Automation · Playback · Services · Devices · Theater · General · About.
    static func cargo(
        coordinator: CargoCoordinator,
        devicesPage: ((DevicesPage) -> Void)? = nil
    ) -> SettingsWindowController {
        let devices = DevicesPage(coordinator: coordinator)
        devicesPage?(devices)
        let generalControls = CargoGeneralControls(coordinator: coordinator)
        return SettingsWindowController(appName: "Cargo", pages: [
            SettingsPage("Library", symbol: "externaldrive", controller: LibraryPage(coordinator: coordinator)),
            SettingsPage("Sources", symbol: "icloud.and.arrow.down", controller: SourcesPage(coordinator: coordinator)),
            SettingsPage("Automation", symbol: "gearshape.2", controller: AutomationPage(coordinator: coordinator)),
            SettingsPage("Playback", symbol: "play.rectangle", controller: PlaybackPage(coordinator: coordinator)),
            SettingsPage("Services", symbol: "tv", controller: ServicesPage(coordinator: coordinator)),
            SettingsPage("Devices", symbol: "network", controller: devices),
            SettingsPage("Theater", symbol: "popcorn", controller: TheaterSettingsPage(coordinator: coordinator)),
            SettingsPage("General", symbol: "gearshape", controller: GeneralPage(
                launchAtLogin: (
                    get: { coordinator.state.settings.launchAtLoginEnabled },
                    set: { value in try? coordinator.updateSettings { $0.launchAtLoginEnabled = value } }
                ),
                permissions: [.notifications],
                extras: { form in generalControls.add(to: form) }
            )),
            SettingsPage("About", symbol: "info.circle", controller: AboutPage(
                appName: "Cargo",
                tagline: "A movie and TV library for Mac and iPhone.",
                links: [("GitHub", URL(string: "https://github.com/michellzappa/cargo")!)]
            ))
        ])
    }
}

@MainActor
private final class CargoGeneralControls: NSObject {
    private let coordinator: CargoCoordinator
    private let startPagePopup = SettingsForm.popup()
    private let appearancePopup = SettingsForm.popup()

    init(coordinator: CargoCoordinator) {
        self.coordinator = coordinator
        super.init()
        for page in CargoStartPage.allCases {
            startPagePopup.addItem(withTitle: page.displayName)
            startPagePopup.lastItem?.representedObject = page
        }
        startPagePopup.target = self
        startPagePopup.action = #selector(startPageChanged(_:))
        for appearance in CargoMacAppearance.allCases {
            appearancePopup.addItem(withTitle: appearance.displayName)
            appearancePopup.lastItem?.representedObject = appearance
        }
        appearancePopup.target = self
        appearancePopup.action = #selector(appearanceChanged(_:))
    }

    func add(to form: SettingsForm) {
        form.section("Appearance")
        form.row("Theme", appearancePopup)
        form.section("Dashboard")
        form.row("Start in", startPagePopup)
        form.note("Choose the page Cargo opens when the main window appears.")
        refresh()
    }

    private func refresh() {
        let appearance = CargoMacAppearance.selected()
        if let index = appearancePopup.itemArray.firstIndex(where: { ($0.representedObject as? CargoMacAppearance) == appearance }) {
            appearancePopup.selectItem(at: index)
        }
        let page = coordinator.state.settings.startPage
        if let index = startPagePopup.itemArray.firstIndex(where: { ($0.representedObject as? CargoStartPage) == page }) {
            startPagePopup.selectItem(at: index)
        }
    }

    @objc private func startPageChanged(_ sender: NSPopUpButton) {
        guard let page = sender.selectedItem?.representedObject as? CargoStartPage else { return }
        try? coordinator.updateSettings { $0.startPage = page }
    }

    @objc private func appearanceChanged(_ sender: NSPopUpButton) {
        guard let appearance = sender.selectedItem?.representedObject as? CargoMacAppearance else { return }
        appearance.save()
        appearance.apply(to: NSApplication.shared)
    }
}

// MARK: - Devices

final class DevicesPage: CargoPage {
    private let scopePopup = SettingsForm.popup()
    private let endpointLabel = SettingsForm.caption("")
    private let tokenLabel = SettingsForm.caption("")
    private let serverURLField = SettingsForm.textField(
        placeholder: "cargo://pair?… or http://192.168.1.20:39817",
        width: 300
    )
    private let clientNameField = SettingsForm.textField(
        placeholder: "This device",
        width: 180
    )
    private let remoteTokenField: NSSecureTextField = {
        let field = NSSecureTextField()
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "Paste the resident token"
        field.widthAnchor.constraint(equalToConstant: 220).isActive = true
        return field
    }()
    private let clientStatusLabel = SettingsForm.caption("")
    private let clientsLabel = SettingsForm.caption("")
    private let tailscalePopup = SettingsForm.popup()
    private lazy var copyTokenButton = SettingsForm.button("Copy token", target: self, action: #selector(copyToken))
    private lazy var copyPairingLinkButton = SettingsForm.button("Copy pairing link", target: self, action: #selector(copyPairingLink))
    private lazy var rotateTokenButton = SettingsForm.button("Rotate…", target: self, action: #selector(rotateToken))
    private lazy var connectClientButton = SettingsForm.button("Connect", target: self, action: #selector(connectClient))
    private lazy var disconnectClientButton = SettingsForm.button("Disconnect", target: self, action: #selector(disconnectClient))
    private lazy var findTailscaleButton = SettingsForm.button("Find servers", target: self, action: #selector(findTailscaleServers))
    private var discoveredTailscaleServers: [CargoTailscaleServer] = []
    private let devicePopup = SettingsForm.popup()
    private let pinField = SettingsForm.textField(placeholder: "4-digit PIN", width: 120)
    private let connectionLabel = SettingsForm.caption("")
    private lazy var refreshButton = SettingsForm.button("Refresh", target: self, action: #selector(refreshAppleTVs))
    private lazy var connectButton = SettingsForm.button("Connect", target: self, action: #selector(connectAppleTV))
    private lazy var submitPINButton = SettingsForm.button("Submit PIN", target: self, action: #selector(submitPIN))
    private lazy var disconnectButton = SettingsForm.button("Disconnect", target: self, action: #selector(disconnectAppleTV))
    private let screensStack: NSStackView = {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }()
    private var screensSignature = ""
    private let devicesStack: NSStackView = {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 8
        return stack
    }()
    private var devicesSignature = ""
    private let pendingScreensStack: NSStackView = {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }()
    private let screenCodeField = SettingsForm.textField(placeholder: "6-digit code", width: 110)
    private lazy var approveCodeButton = SettingsForm.button("Approve", target: self, action: #selector(approveEnteredCode))
    private var devicesTimer: Timer?

    override func build() {
        section("Resident API")
        for scope in CargoRemoteNetworkScope.allCases {
            scopePopup.addItem(withTitle: scope.displayName)
            scopePopup.lastItem?.representedObject = scope.rawValue
        }
        scopePopup.target = self
        scopePopup.action = #selector(scopeChanged)
        row("Network", scopePopup)
        row("Endpoint", endpointLabel)
        row("Token", [tokenLabel, copyTokenButton, rotateTokenButton])
        note("Loopback is the safe default. Local network mode listens on all local IPv4 interfaces; keep it behind your Mac firewall and rotate the token if another device has seen it.")

        section("Pair a device")
        row("Pairing link", copyPairingLinkButton)
        note("Open the link on another Mac or iPhone, or paste it into Cargo's connection screen. The link includes the resident token. Share it only with trusted devices.")

        section("Pending Screens")
        row("Waiting", pendingScreensStack)
        row("Add by code", [screenCodeField, approveCodeButton])
        note("An Apple TV shows a 6-digit code and a QR code when it asks to join. Approve it here, or scan the QR code with Cargo on a paired iPhone. The TV finds this Mac only when Network is Local network.")

        section("Devices")
        row(nil, devicesStack)
        note("Controllers are Macs and iPhones that connect to this resident. Screens are Apple TVs that run Cargo.")

        section("Screens")
        row(nil, screensStack)
        note("When a play command targets an offline screen, Cargo wakes the Apple TV chosen here over Companion and opens Cargo on it. Automatic matches the screen name to the Apple TV name. Pair the Apple TV below first.")

        section("Apple TV pairing")
        coordinator.appleTVPlayback.start()
        row("Apple TV", [devicePopup, connectButton, refreshButton])
        row("Status", connectionLabel)
        row("Pairing PIN", [pinField, submitPINButton])
        row(nil, disconnectButton)
        note("Cargo discovers Apple TVs on this Mac's local network. Choose one, tap Connect, then enter the four-digit PIN shown on the TV. Pairing credentials are kept in the system Keychain.")

        section("Connect to another Cargo")
        tailscalePopup.addItem(withTitle: "Tailscale servers…")
        tailscalePopup.target = self
        tailscalePopup.action = #selector(tailscaleServerSelected)
        row("Auto-find", [tailscalePopup, findTailscaleButton])
        row("Resident address", serverURLField)
        note("Paste the resident's pairing link here and press Connect; it fills the address and token.")
        row("Client name", clientNameField)
        row("Token", [remoteTokenField, connectClientButton, disconnectClientButton])
        row("Status", clientStatusLabel)
        row("Clients", clientsLabel)
        note("This is the same Cargo app in client mode. The resident remains the source of truth and holds Put.io, Chill, metadata, subtitle, and library credentials. This device only needs the resident token and network access; use one resident and as many trusted client devices as needed.")
        row(nil, statusLabel)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(remoteSessionDidChange(_:)),
            name: CargoRemoteClientSession.didChange,
            object: coordinator.remoteClientSession
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pendingScreensDidChange),
            name: CargoScreenPairingStore.didChange,
            object: coordinator.screenPairings
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(remotePresenceDidChange(_:)),
            name: CargoRemotePresenceRegistry.didChange,
            object: coordinator.remotePresenceRegistry
        )
    }

    override func refresh() {
        let settings = coordinator.state.settings
        if let index = scopePopup.itemArray.firstIndex(where: {
            ($0.representedObject as? String) == settings.remoteNetworkScope.rawValue
        }) {
            scopePopup.selectItem(at: index)
        }
        endpointLabel.stringValue = settings.remoteNetworkScope == .localhost
            ? "http://127.0.0.1:\(CargoHTTPServer.Configuration.defaultPort)"
            : "http://<this Mac's local address>:\(CargoHTTPServer.Configuration.defaultPort)"
        rebuildPendingScreens()
        tokenLabel.stringValue = coordinator.remoteAPITokenExists ? "Saved in Keychain" : "Not created yet"
        if !isEditing(serverURLField) {
            serverURLField.stringValue = settings.remoteServerURL
        }
        if !isEditing(clientNameField), clientNameField.stringValue.isEmpty {
            clientNameField.stringValue = coordinator.remoteClientSession.defaultClientName
        }
        if !isEditing(remoteTokenField) {
            remoteTokenField.stringValue = coordinator.remoteClientSession.isConnected || coordinator.remoteClientSession.status != "Not connected"
                ? "••••••••••••••••"
                : ""
        }
        clientStatusLabel.stringValue = coordinator.remoteClientSession.status
        disconnectClientButton.isEnabled = coordinator.remoteClientSession.isConnected

        let localPresence = coordinator.remotePresenceRegistry.snapshot()
        if let remotePresence = coordinator.remoteClientSession.presence {
            let names = remotePresence.clients.map(\.name).joined(separator: ", ")
            clientsLabel.stringValue = names.isEmpty
                ? "Connected to \(remotePresence.residentName); no clients listed"
                : "\(remotePresence.residentName): \(names)"
        } else if localPresence.clients.isEmpty {
            clientsLabel.stringValue = "No remote clients connected"
        } else {
            clientsLabel.stringValue = localPresence.clients.map(\.name).joined(separator: ", ")
        }

        let service = coordinator.appleTVPlayback
        let devices = service.devices
        let selectedID = service.manager.connectedDeviceID ?? service.manager.lastConnectedDeviceID
        devicePopup.removeAllItems()
        if devices.isEmpty {
            devicePopup.addItem(withTitle: "Looking for Apple TVs…")
            devicePopup.isEnabled = false
            connectButton.isEnabled = false
        } else {
            for device in devices {
                devicePopup.addItem(withTitle: device.name)
                devicePopup.lastItem?.representedObject = device
            }
            devicePopup.isEnabled = true
            connectButton.isEnabled = true
            if let selectedID,
               let index = devices.firstIndex(where: { $0.id == selectedID }) {
                devicePopup.selectItem(at: index)
            }
        }
        refreshScreens(devices: devices)
        refreshDevicesList()
        connectionLabel.stringValue = service.statusText
        connectionLabel.textColor = service.isConnected ? .systemGreen : .secondaryLabelColor
        disconnectButton.isEnabled = service.manager.connectionStatus != .disconnected
        submitPINButton.isEnabled = service.manager.connectionStatus == .pairing
    }

    @objc private func pendingScreensDidChange() {
        rebuildPendingScreens()
    }

    private func rebuildPendingScreens() {
        for view in pendingScreensStack.arrangedSubviews {
            pendingScreensStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let pending = coordinator.screenPairings.pending()
        if pending.isEmpty {
            pendingScreensStack.addArrangedSubview(SettingsForm.caption("No screens are waiting"))
            return
        }
        for item in pending {
            let identifier = NSUserInterfaceItemIdentifier(item.requestID.uuidString)
            let approve = SettingsForm.button("Approve", target: self, action: #selector(approvePending(_:)))
            approve.identifier = identifier
            let deny = SettingsForm.button("Deny", target: self, action: #selector(denyPending(_:)))
            deny.identifier = identifier
            let title = SettingsForm.label("\(item.screenName) · \(item.code)")
            pendingScreensStack.addArrangedSubview(NSStackView(views: [title, approve, deny]))
        }
    }

    @objc private func approvePending(_ sender: NSButton) {
        decide(sender, approve: true)
    }

    @objc private func denyPending(_ sender: NSButton) {
        decide(sender, approve: false)
    }

    private func decide(_ sender: NSButton, approve: Bool) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw) else { return }
        do {
            let result = approve
                ? try coordinator.screenPairings.approve(requestID: id, code: nil)
                : try coordinator.screenPairings.deny(requestID: id, code: nil)
            statusLabel.stringValue = approve ? "\(result.screenName) can join" : "\(result.screenName) was turned away"
        } catch {
            statusLabel.stringValue = "That request is gone. It may have expired."
        }
        rebuildPendingScreens()
    }

    @objc private func approveEnteredCode() {
        let code = CargoScreenPairingCode.normalized(screenCodeField.stringValue)
        guard CargoScreenPairingCode.isValid(code) else {
            statusLabel.stringValue = "Enter the 6 digits shown on the TV"
            return
        }
        do {
            let result = try coordinator.screenPairings.approve(requestID: nil, code: code)
            statusLabel.stringValue = "\(result.screenName) can join"
            screenCodeField.stringValue = ""
        } catch {
            statusLabel.stringValue = "No waiting screen has that code"
        }
        rebuildPendingScreens()
    }

    @objc private func scopeChanged() {
        guard let raw = scopePopup.selectedItem?.representedObject as? String,
              let scope = CargoRemoteNetworkScope(rawValue: raw) else { return }
        save { $0.remoteNetworkScope = scope }
    }

    @objc private func copyToken() {
        do {
            let token = try coordinator.ensureRemoteAPIToken()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(token, forType: .string)
            statusLabel.stringValue = "Token copied to the clipboard"
            refresh()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    /// Everything a client needs, in one string. Switches the resident to
    /// local-network scope when it is loopback-only, since a link nobody can
    /// reach is worse than none.
    @objc private func copyPairingLink() {
        copyPairingLinkButton.isEnabled = false
        statusLabel.stringValue = "Building pairing link…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { copyPairingLinkButton.isEnabled = true }
            do {
                let token = try coordinator.ensureRemoteAPIToken()
                var notes: [String] = []
                if coordinator.state.settings.remoteNetworkScope == .localhost {
                    try coordinator.updateSettings { $0.remoteNetworkScope = .localNetwork }
                    notes.append("Network set to Local network")
                }
                let host: String
                if let dnsName = await CargoTailscaleDiscovery.selfDNSName() {
                    host = dnsName
                } else {
                    host = ProcessInfo.processInfo.hostName
                    notes.append("no Tailscale, using \(host)")
                }
                let link = CargoPairingLink(
                    serverURL: "http://\(host):\(CargoHTTPServer.Configuration.defaultPort)",
                    token: token
                )
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.urlString, forType: .string)
                statusLabel.stringValue = (["Pairing link copied · paste it into the other Cargo's Resident address"] + notes).joined(separator: " · ")
                refresh()
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        }
    }

    /// Fills the client fields from a pairing link and connects.
    func connect(with link: CargoPairingLink) {
        serverURLField.stringValue = link.serverURL
        remoteTokenField.stringValue = link.token
        connectClient()
    }

    @objc private func rotateToken() {
        let alert = NSAlert()
        alert.messageText = "Rotate remote-access token?"
        alert.informativeText = "Any remote client using the current token will stop working. Cargo will generate a new token and copy it to the clipboard."
        alert.addButton(withTitle: "Rotate and Copy")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            let token = try coordinator.rotateRemoteAPIToken()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(token, forType: .string)
            statusLabel.stringValue = "New token copied to the clipboard"
            refresh()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func connectClient() {
        if let link = CargoPairingLink(parsing: serverURLField.stringValue) {
            serverURLField.stringValue = link.serverURL
            remoteTokenField.stringValue = link.token
        }
        let address = serverURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            statusLabel.stringValue = "Enter the resident Cargo address"
            return
        }

        do {
            try coordinator.updateSettings {
                $0.remoteClientEnabled = true
                $0.remoteServerURL = address
            }
        } catch {
            statusLabel.stringValue = error.localizedDescription
            return
        }

        let token = remoteTokenField.stringValue.hasPrefix("••") ? "" : remoteTokenField.stringValue
        let name = clientNameField.stringValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            await coordinator.remoteClientSession.connect(
                baseURLString: address,
                token: token,
                clientName: name
            )
            refresh()
        }
    }

    @objc private func disconnectClient() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await coordinator.remoteClientSession.disconnect()
            try? coordinator.updateSettings { $0.remoteClientEnabled = false }
            refresh()
        }
    }

    @objc private func findTailscaleServers() {
        findTailscaleButton.isEnabled = false
        statusLabel.stringValue = "Looking for Cargo servers on Tailscale…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { findTailscaleButton.isEnabled = true }
            do {
                let servers = try await CargoTailscaleDiscovery().findServers()
                discoveredTailscaleServers = servers
                tailscalePopup.removeAllItems()
                if servers.isEmpty {
                    tailscalePopup.addItem(withTitle: "No Cargo servers found")
                    statusLabel.stringValue = "No reachable Cargo servers found on Tailscale"
                } else {
                    for server in servers {
                        tailscalePopup.addItem(withTitle: server.displayName)
                        tailscalePopup.lastItem?.representedObject = server.address
                    }
                    tailscalePopup.selectItem(at: 0)
                    serverURLField.stringValue = servers[0].address
                    statusLabel.stringValue = "Found \(servers.count) Cargo server\(servers.count == 1 ? "" : "s")"
                }
            } catch {
                tailscalePopup.removeAllItems()
                tailscalePopup.addItem(withTitle: "Tailscale unavailable")
                statusLabel.stringValue = error.localizedDescription
            }
        }
    }

    @objc private func tailscaleServerSelected() {
        guard let address = tailscalePopup.selectedItem?.representedObject as? String else { return }
        serverURLField.stringValue = address
    }

    /// One card per device: the resident Mac, connected controllers and
    /// screens, then known screens that are offline.
    private func refreshDevicesList() {
        let presence = coordinator.remotePresenceRegistry.snapshot()
        let items = CargoDeviceListItem.build(
            presence: presence,
            players: coordinator.playerRegistry?.players() ?? [],
            thisDeviceID: nil,
            thisDeviceTag: "This Mac"
        )
        let now = Date()
        let signature = items.map { item in
            [item.id, item.name, item.detailText(now: now), item.nowPlayingText ?? "", String(Int((item.progress ?? 0) * 200))]
                .joined(separator: "|")
        }.joined(separator: "\n")
        guard signature != devicesSignature else { return }
        devicesSignature = signature
        for view in devicesStack.arrangedSubviews {
            devicesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for item in items {
            devicesStack.addArrangedSubview(CargoDeviceRowView(item: item, now: now))
        }
        if items.count == 1 {
            devicesStack.addArrangedSubview(SettingsForm.caption("No other device has connected to this resident yet."))
        }
    }

    // The relative times ("2 hr. ago") age without any notification, so a
    // timer redraws them while the page is on screen.
    override func viewDidAppear() {
        super.viewDidAppear()
        refreshDevicesList()
        devicesTimer?.invalidate()
        devicesTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDevicesList() }
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        devicesTimer?.invalidate()
        devicesTimer = nil
    }

    private func refreshScreens(devices: [AppleTVDevice]) {
        let screens = coordinator.knownScreens.sorted()
        let signature = screens.map { "\($0.id)|\($0.name)|\($0.wakeLink)" }.joined(separator: ";")
            + "#" + devices.map { "\($0.id)|\($0.name)" }.joined(separator: ";")
        guard signature != screensSignature else { return }
        screensSignature = signature
        for view in screensStack.arrangedSubviews {
            screensStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if screens.isEmpty {
            screensStack.addArrangedSubview(SettingsForm.caption("No Apple TV screen has connected to Cargo yet."))
            return
        }
        for screen in screens {
            let popup = SettingsForm.popup()
            popup.identifier = NSUserInterfaceItemIdentifier(screen.id.uuidString)
            popup.addItem(withTitle: "Automatic (match by name)")
            popup.lastItem?.representedObject = CargoScreenWakeLink.automatic
            popup.addItem(withTitle: "None")
            popup.lastItem?.representedObject = CargoScreenWakeLink.none
            var links: [CargoScreenWakeLink] = [.automatic, .none]
            var choices = devices.map { (id: $0.id, name: $0.name) }
            if case .device(let id, let name) = screen.wakeLink, !choices.contains(where: { $0.id == id }) {
                choices.append((id, "\(name) (not visible)"))
            }
            for choice in choices {
                let link = CargoScreenWakeLink.device(id: choice.id, name: choice.name)
                popup.addItem(withTitle: choice.name)
                popup.lastItem?.representedObject = link
                links.append(link)
            }
            if case .device(let id, _) = screen.wakeLink,
               let index = links.firstIndex(where: { if case .device(let other, _) = $0 { other == id } else { false } }) {
                popup.selectItem(at: index)
            } else if let index = links.firstIndex(of: screen.wakeLink) {
                popup.selectItem(at: index)
            }
            popup.target = self
            popup.action = #selector(screenLinkChanged(_:))
            let label = NSTextField(labelWithString: screen.name)
            label.setContentHuggingPriority(.required, for: .horizontal)
            let line = NSStackView(views: [label, popup])
            line.orientation = .horizontal
            line.spacing = 8
            screensStack.addArrangedSubview(line)
        }
    }

    @objc private func screenLinkChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw),
              let link = sender.selectedItem?.representedObject as? CargoScreenWakeLink else { return }
        coordinator.knownScreens.setWakeLink(link, for: id)
    }

    @objc private func refreshAppleTVs() {
        coordinator.appleTVPlayback.refresh()
        refresh()
    }

    @objc private func connectAppleTV() {
        guard let device = devicePopup.selectedItem?.representedObject as? AppleTVDevice else { return }
        coordinator.appleTVPlayback.connect(to: device)
        connectionLabel.stringValue = "Connecting to \(device.name)…"
    }

    @objc private func submitPIN() {
        coordinator.appleTVPlayback.submitPIN(pinField.stringValue)
        pinField.stringValue = ""
        connectionLabel.stringValue = coordinator.appleTVPlayback.statusText
    }

    @objc private func disconnectAppleTV() {
        coordinator.appleTVPlayback.disconnect()
        refresh()
    }

    @objc private func remoteSessionDidChange(_ notification: Notification) { refresh() }
    @objc private func remotePresenceDidChange(_ notification: Notification) { refresh() }
}

/// A form that re-reads coordinator state whenever it changes. Every control
/// saves on change; `status` shows the last save or error.
@MainActor
class CargoPage: SettingsForm {
    let coordinator: CargoCoordinator
    let statusLabel = SettingsForm.caption("")

    init(coordinator: CargoCoordinator) {
        self.coordinator = coordinator
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(coordinatorDidChange),
            name: CargoCoordinator.didChange,
            object: coordinator
        )
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
        refresh()
    }

    func build() {}
    func refresh() {}

    @objc private func coordinatorDidChange() {
        refresh()
    }

    func save(_ mutate: (inout CargoSettings) throws -> Void) {
        do {
            try coordinator.updateSettings(mutate)
            statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
        } catch {
            statusLabel.stringValue = error.localizedDescription
            refresh()
        }
    }

    /// True while the user is typing in `field`, so refresh doesn't clobber it.
    func isEditing(_ field: NSTextField) -> Bool {
        guard let editor = field.currentEditor() else { return false }
        return view.window?.firstResponder === editor
    }
}

// MARK: - Sources

/// Optional places Cargo gets media from: Put.io, Chill and an IMDb watchlist.
final class SourcesPage: CargoPage, NSTextFieldDelegate {
    private lazy var connectPutIOButton = SettingsForm.button("Connect with Put.io…", target: self, action: #selector(connectPutIO))
    private lazy var disconnectPutIOButton = SettingsForm.button("Disconnect", target: self, action: #selector(disconnectPutIO))
    private let putIOAccountLabel = SettingsForm.caption("")
    private let storageLabel = SettingsForm.label("")
    private let trashLabel = SettingsForm.label("")
    private lazy var emptyTrashButton = SettingsForm.button("Empty Trash…", target: self, action: #selector(emptyTrash))
    private let intervalPopup = SettingsForm.popup()
    private var emptyingTrash = false
    private let chillAccountLabel = SettingsForm.caption("")
    private let tokenField: NSSecureTextField = {
        let field = NSSecureTextField()
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "Paste the token from chill.institute"
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        return field
    }()
    private lazy var saveChillButton = SettingsForm.button("Save & Test", target: self, action: #selector(saveToken))
    private lazy var disconnectChillButton = SettingsForm.button("Disconnect", target: self, action: #selector(disconnectChill))
    private let watchlistURLField = SettingsForm.textField(placeholder: "https://www.imdb.com/user/…/watchlist/", width: 300)
    private let watchlistStatusLabel = SettingsForm.caption("")

    override func build() {
        section("Put.io (optional)")
        row("Status", putIOAccountLabel)
        row(nil, [connectPutIOButton, disconnectPutIOButton])
        note("Authorization happens in the browser and returns through cargo://oauth/callback. The token lives in Keychain, never in the state file or logs.")
        row("Disk", storageLabel)
        row("Trash", [trashLabel, emptyTrashButton])
        note("Files Cargo removes after a verified local copy skip the trash. Files you delete by hand go to the trash and still count against your quota until it is emptied.")
        for minutes in CargoSettings.refreshIntervalChoices {
            intervalPopup.addItem(withTitle: minutes == 1 ? "1 minute" : "\(minutes) minutes")
            intervalPopup.lastItem?.tag = minutes
        }
        intervalPopup.target = self
        intervalPopup.action = #selector(intervalChanged)
        row("Check Put.io every", intervalPopup)

        section("Chill (optional)")
        row("Status", chillAccountLabel)
        row("Token", [tokenField, saveChillButton, disconnectChillButton])
        row(nil, SettingsForm.button("Get a token…", target: self, action: #selector(openTokenPage)))
        note("Chill searches releases and hands the selected link to Put.io. The token is stored in Keychain; Cargo does not manage indexers or files on Chill.")
        tokenField.delegate = self

        section("IMDb Watchlist (optional)")
        watchlistURLField.delegate = self
        let refresh = SettingsForm.button("Refresh", target: self, action: #selector(refreshWatchlistNow))
        let open = SettingsForm.button("Edit on IMDb…", target: self, action: #selector(openWatchlist))
        row("Public list URL", [watchlistURLField, refresh, open])
        row(nil, watchlistStatusLabel)
        row(nil, statusLabel)
    }

    override func refresh() {
        let connected = coordinator.isConnected
        connectPutIOButton.isHidden = connected
        disconnectPutIOButton.isHidden = !connected
        putIOAccountLabel.stringValue = coordinator.putIOStatus
        intervalPopup.selectItem(withTag: coordinator.state.settings.refreshIntervalMinutes)
        if let disk = coordinator.diskUsage {
            storageLabel.stringValue = "\(Formatters.bytes(disk.usedBytes)) used · \(Formatters.bytes(disk.availableBytes)) free of \(Formatters.bytes(disk.totalBytes))"
        } else {
            storageLabel.stringValue = "—"
        }
        if let trash = coordinator.trashSummary {
            trashLabel.stringValue = trash.count == 0 ? "Empty" : "\(trash.count) item\(trash.count == 1 ? "" : "s") · \(Formatters.bytes(trash.bytes))"
            emptyTrashButton.isEnabled = trash.count > 0 && !emptyingTrash
        } else {
            trashLabel.stringValue = "—"
            emptyTrashButton.isEnabled = false
        }
        chillAccountLabel.stringValue = coordinator.chillStatus
        disconnectChillButton.isHidden = !coordinator.isChillConnected
        if !isEditing(tokenField) {
            tokenField.stringValue = coordinator.chillStatus.contains("Token saved") || coordinator.isChillConnected
                ? "••••••••••••••••"
                : ""
        }
        if !isEditing(watchlistURLField) { watchlistURLField.stringValue = coordinator.state.settings.imdbWatchlistURL }
        watchlistStatusLabel.stringValue = coordinator.dashboardWatchlistStatus
    }

    @objc private func emptyTrash() {
        guard !emptyingTrash else { return }
        let alert = NSAlert()
        alert.messageText = "Empty Put.io trash?"
        alert.informativeText = "Everything in the trash is deleted for good. This includes files you trashed outside Cargo."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        emptyingTrash = true
        emptyTrashButton.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.emptyingTrash = false
                self.refresh()
            }
            do {
                try await self.coordinator.emptyPutIOTrash()
            } catch {
                self.statusLabel.stringValue = error.localizedDescription
            }
        }
    }

    @objc private func connectPutIO() {
        do {
            NSWorkspace.shared.open(try coordinator.beginPutIOAuthorization())
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func disconnectPutIO() {
        do {
            try coordinator.removePutIOToken()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func intervalChanged() {
        let minutes = intervalPopup.selectedTag()
        save { $0.refreshIntervalMinutes = minutes }
    }

    @objc private func openTokenPage() {
        NSWorkspace.shared.open(URL(string: "https://chill.institute/auth/cli-token")!)
    }

    @objc private func saveToken() {
        let value = tokenField.stringValue
        guard !value.hasPrefix("••") else {
            Task { await coordinator.verifyChillConnection() }
            return
        }
        do {
            try coordinator.saveChillToken(value)
            tokenField.stringValue = "••••••••••••••••"
            Task { await coordinator.verifyChillConnection() }
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func disconnectChill() {
        do {
            try coordinator.removeChillToken()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func openWatchlist() {
        commitWatchlistURL()
        guard let url = URL(string: coordinator.state.settings.imdbWatchlistURL) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func refreshWatchlistNow() {
        commitWatchlistURL()
        Task { _ = await coordinator.refreshIMDbWatchlist() }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === tokenField {
            saveToken()
        } else if field === watchlistURLField {
            commitWatchlistURL()
        }
    }

    private func commitWatchlistURL() {
        let value = watchlistURLField.stringValue
        guard value != coordinator.state.settings.imdbWatchlistURL else { return }
        do {
            try coordinator.saveIMDbWatchlistURL(value)
            statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }
}

// MARK: - Library


final class LibraryPage: CargoPage, NSTextFieldDelegate, NSPathControlDelegate {
    private let libraryPath = NSPathControl()
    private let stagingField = SettingsForm.textField(width: 220)
    private let moviesField = SettingsForm.textField(width: 220)
    private let tvShowsField = SettingsForm.textField(width: 220)
    private let tmdbKeyField: NSSecureTextField = {
        let field = NSSecureTextField()
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "v3 API key"
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        return field
    }()
    private let tmdbStatusLabel = SettingsForm.caption("")
    private let omdbKeyField: NSSecureTextField = {
        let field = NSSecureTextField()
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "OMDb API key (optional)"
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        return field
    }()
    private let omdbStatusLabel = SettingsForm.caption("")
    private let shelfPopup = SettingsForm.popup()
    private let shelfNameField = SettingsForm.textField(width: 220)
    private let shelfFolderField = SettingsForm.textField(width: 220)
    private let shelfMediaPopup = SettingsForm.popup()
    private let shelfGenresField = SettingsForm.textField(placeholder: "99", width: 220)
    private var selectedShelfID: String?
    private var shownShelfIDs: [String] = []
    private lazy var addShelfButton = SettingsForm.button("Add Shelf", target: self, action: #selector(addShelf))
    private lazy var removeShelfButton = SettingsForm.button("Remove Shelf", target: self, action: #selector(removeShelf))

    override func build() {
        section("Local library")
        // Pop-up path control: shows the chosen folder, click to choose, drop a folder to set.
        libraryPath.pathStyle = .popUp
        libraryPath.controlSize = .small
        libraryPath.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        libraryPath.placeholderString = "Choose your media folder…"
        libraryPath.delegate = self
        libraryPath.target = self
        libraryPath.action = #selector(libraryPathChanged)
        libraryPath.widthAnchor.constraint(equalToConstant: 300).isActive = true
        row("Library folder", libraryPath)
        note("Your library folder. Cargo never rearranges it; it only adds into the folders below.")
        for (title, field) in [("Staging folder", stagingField), ("Movies folder", moviesField), ("TV Shows folder", tvShowsField)] {
            field.delegate = self
            row(title, field)
        }

        section("Shelves")
        for choice in CargoShelfMedia.allCases {
            shelfMediaPopup.addItem(withTitle: choice.displayName)
            shelfMediaPopup.lastItem?.representedObject = choice.rawValue
        }
        shelfPopup.target = self
        shelfPopup.action = #selector(shelfSelected)
        shelfMediaPopup.target = self
        shelfMediaPopup.action = #selector(commitShelf)
        shelfNameField.delegate = self
        shelfFolderField.delegate = self
        shelfGenresField.delegate = self
        row("Shelf", [shelfPopup, addShelfButton, removeShelfButton])
        row("Name", shelfNameField)
        row("Folder", shelfFolderField)
        row("Takes", shelfMediaPopup)
        row("TMDB genres", shelfGenresField)
        note("A shelf is a special-interest folder under the library folder, such as Documentaries. A new file whose TMDB match has one of the genre IDs (99 is Documentary) goes to the shelf, with the same layout as Movies and TV Shows. Cargo never moves a title that is already in the library. Use Move to Shelf on a title for that. Changing a folder name does not rename the folder on the SSD. A shelf that holds titles cannot be removed.")

        section("TMDB")
        tmdbKeyField.delegate = self
        let getKey = SettingsForm.button("Get a key…", target: self, action: #selector(openTMDBSignup))
        row("API key", [tmdbKeyField, getKey])
        row(nil, [tmdbStatusLabel, SettingsForm.button("Retry Misses", target: self, action: #selector(retryMisses))])
        note("Posters, years and episode counts for the Library and Watchlist. Paste the v3 API key (32 hex characters), not the read access token. Free for personal use; the key lives in Keychain.")

        section("Additional ratings")
        omdbKeyField.delegate = self
        let getOMDBKey = SettingsForm.button("Get a key…", target: self, action: #selector(openOMDBSignup))
        row("OMDb API key", [omdbKeyField, getOMDBKey])
        row(nil, omdbStatusLabel)
        note("Optional. OMDb supplies IMDb, Rotten Tomatoes and Metacritic scores when a title has an IMDb id. The key is stored in Keychain.")

        row(nil, statusLabel)
    }

    @objc private func retryMisses() {
        coordinator.retryMetadataMisses()
    }

    private var currentShelf: CargoShelf? {
        let shelves = coordinator.state.settings.shelves
        return shelves.first { $0.id == selectedShelfID } ?? shelves.first
    }

    private func refreshShelves(_ settings: CargoSettings) {
        let shelves = settings.shelves
        let ids = shelves.map(\.id)
        if ids != shownShelfIDs || shelves.map(\.name) != (0..<shelfPopup.numberOfItems).map({ shelfPopup.item(at: $0)?.title ?? "" }) {
            shownShelfIDs = ids
            shelfPopup.removeAllItems()
            for shelf in shelves {
                shelfPopup.addItem(withTitle: shelf.name)
                shelfPopup.lastItem?.representedObject = shelf.id
            }
        }
        let shelf = currentShelf
        selectedShelfID = shelf?.id
        if let shelf, let index = ids.firstIndex(of: shelf.id) { shelfPopup.selectItem(at: index) }
        let enabled = shelf != nil && !coordinator.isRemoteClientMode
        for control in [shelfNameField, shelfFolderField, shelfGenresField] as [NSControl] { control.isEnabled = enabled }
        shelfMediaPopup.isEnabled = enabled
        shelfPopup.isEnabled = shelf != nil
        addShelfButton.isEnabled = !coordinator.isRemoteClientMode
        removeShelfButton.isEnabled = enabled
        guard let shelf else {
            for field in [shelfNameField, shelfFolderField, shelfGenresField] where !isEditing(field) { field.stringValue = "" }
            return
        }
        if !isEditing(shelfNameField) { shelfNameField.stringValue = shelf.name }
        if !isEditing(shelfFolderField) { shelfFolderField.stringValue = shelf.folderName }
        if !isEditing(shelfGenresField) { shelfGenresField.stringValue = shelf.genreIDs.map(String.init).joined(separator: ", ") }
        if let index = CargoShelfMedia.allCases.firstIndex(of: shelf.media) { shelfMediaPopup.selectItem(at: index) }
    }

    @objc private func shelfSelected() {
        selectedShelfID = shelfPopup.selectedItem?.representedObject as? String
        refresh()
    }

    @objc private func commitShelf() {
        guard var shelf = currentShelf else { return }
        let genres = shelfGenresField.stringValue.split(whereSeparator: { $0 == "," || $0 == " " }).map { Int($0) }
        guard !genres.contains(nil) else {
            statusLabel.stringValue = "Genre IDs are numbers, such as 99."
            return
        }
        shelf.name = shelfNameField.stringValue
        shelf.folderName = shelfFolderField.stringValue
        shelf.genreIDs = genres.compactMap { $0 }
        if let raw = shelfMediaPopup.selectedItem?.representedObject as? String, let media = CargoShelfMedia(rawValue: raw) {
            shelf.media = media
        }
        guard shelf != currentShelf else { return }
        do {
            try coordinator.saveShelf(shelf)
            statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refresh()
    }

    @objc private func addShelf() {
        let existing = coordinator.state.settings.shelves
        var name = "New Shelf"
        var number = 2
        let taken = Set(existing.map { $0.folderName.lowercased() })
        while taken.contains(name.lowercased()) { name = "New Shelf \(number)"; number += 1 }
        let id = CargoShelf.makeID(from: name, existing: existing.map(\.id))
        do {
            try coordinator.saveShelf(CargoShelf(id: id, name: name, folderName: name, media: .both, genreIDs: []))
            selectedShelfID = id
            statusLabel.stringValue = "Added \(name). Set its name, folder and genres."
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refresh()
    }

    @objc private func removeShelf() {
        guard let shelf = currentShelf else { return }
        do {
            try coordinator.removeShelf(id: shelf.id)
            selectedShelfID = nil
            statusLabel.stringValue = "Removed \(shelf.name). Its folder stays on the SSD."
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refresh()
    }

    @objc private func openTMDBSignup() {
        NSWorkspace.shared.open(URL(string: "https://www.themoviedb.org/settings/api")!)
    }

    @objc private func openOMDBSignup() {
        NSWorkspace.shared.open(URL(string: "https://www.omdbapi.com/apikey.aspx")!)
    }

    override func refresh() {
        let settings = coordinator.state.settings
        libraryPath.url = settings.libraryRootPath.map { URL(fileURLWithPath: $0) }
        for (field, value) in [(stagingField, settings.stagingDirectoryName), (moviesField, settings.moviesDirectoryName), (tvShowsField, settings.tvShowsDirectoryName)]
        where !isEditing(field) {
            field.stringValue = value
        }
        refreshShelves(settings)
        let hasKey = coordinator.hasTMDBKey
        if !isEditing(tmdbKeyField) { tmdbKeyField.stringValue = hasKey ? "••••••••••••••••" : "" }
        let enriched = coordinator.state.metadata.count
        let misses = coordinator.state.metadataMisses.count
        var status = hasKey ? "Key saved · \(enriched) matched" : "No key"
        if misses > 0 { status += " · \(misses) not found" }
        if let error = coordinator.tmdbStatus { status += " · \(error)" }
        tmdbStatusLabel.stringValue = status
        let hasOMDBKey = coordinator.hasOMDBKey
        if !isEditing(omdbKeyField) { omdbKeyField.stringValue = hasOMDBKey ? "••••••••••••••••" : "" }
        omdbStatusLabel.stringValue = hasOMDBKey ? "Key saved" : "No key · optional"
    }

    func pathControl(_ pathControl: NSPathControl, willDisplay openPanel: NSOpenPanel) {
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = "Use as Library Root"
        openPanel.message = "Choose your library folder on the SSD."
    }

    func pathControl(_ pathControl: NSPathControl, acceptDrop info: any NSDraggingInfo) -> Bool {
        guard let url = NSURL(from: info.draggingPasteboard) as URL?,
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        else { return false }
        pathControl.url = url
        libraryPathChanged()
        return true
    }

    @objc private func libraryPathChanged() {
        guard let url = libraryPath.url, url.path != coordinator.state.settings.libraryRootPath else { return }
        do {
            try coordinator.saveLibraryRoot(url)
        } catch {
            NSAlert(error: error).runModal()
            refresh()
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === tmdbKeyField {
            let value = tmdbKeyField.stringValue
            guard !value.hasPrefix("••") else { return }
            do {
                try coordinator.saveTMDBKey(value)
                statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
                Task { await coordinator.enrichMetadata() }
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        } else if field === omdbKeyField {
            let value = omdbKeyField.stringValue
            guard !value.hasPrefix("••") else { return }
            do {
                try coordinator.saveOMDBKey(value)
                statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        } else if field === shelfNameField || field === shelfFolderField || field === shelfGenresField {
            commitShelf()
        } else {
            commitDirectoryNames()
        }
    }

    private func commitDirectoryNames() {
        let settings = coordinator.state.settings
        guard stagingField.stringValue != settings.stagingDirectoryName
            || moviesField.stringValue != settings.moviesDirectoryName
            || tvShowsField.stringValue != settings.tvShowsDirectoryName else { return }
        do {
            try coordinator.saveDirectorySettings(
                staging: stagingField.stringValue,
                movies: moviesField.stringValue,
                tvShows: tvShowsField.stringValue
            )
            statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
        } catch {
            statusLabel.stringValue = error.localizedDescription
            refresh()
        }
    }
}

// MARK: - Playback

/// How Cargo plays and prepares files: conversion tools and subtitles.
/// FFmpeg and FFprobe have no path setting. Cargo finds them on its own, so
/// this page shows what it found.
final class PlaybackPage: CargoPage, NSTextFieldDelegate {
    private let ffmpegLabel = SettingsForm.caption("")
    private let ffprobeLabel = SettingsForm.caption("")
    private let languagePopup = SettingsForm.popup()
    private let osUsernameField = SettingsForm.textField(placeholder: "username", width: 180)
    private let osAPIKeyField = SettingsForm.textField(placeholder: "API key", width: 300)
    private let osPasswordField: NSSecureTextField = {
        let field = NSSecureTextField()
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "password"
        field.widthAnchor.constraint(equalToConstant: 180).isActive = true
        return field
    }()
    private let osStatusLabel = SettingsForm.caption("")
    private let partnerField = SettingsForm.textField(placeholder: "Together", width: 180)

    override func build() {
        section("Watch together")
        partnerField.delegate = self
        row("Partner", partnerField)
        note("A show you watch together keeps its own progress and Up Next. Solo viewing never moves it ahead. Leave the name empty to show Together.")

        section("Conversion tools")
        row("FFmpeg", ffmpegLabel)
        row("FFprobe", ffprobeLabel)
        note("Cargo finds these tools on its own. They convert formats such as MKV for iPhone playback and Theater. Install them with brew install ffmpeg.")

        section("Subtitles")
        for language in SubtitleLanguage.common {
            languagePopup.addItem(withTitle: language.name)
            languagePopup.lastItem?.representedObject = language.code
        }
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)
        row("Language", languagePopup)
        osUsernameField.delegate = self
        osPasswordField.delegate = self
        osAPIKeyField.delegate = self
        row("OpenSubtitles", [osUsernameField, osPasswordField])
        let getOSKey = SettingsForm.button("Get a key…", target: self, action: #selector(openOpenSubtitles))
        row("API key", [osAPIKeyField, getOSKey])
        row(nil, osStatusLabel)
        note("After a file is organized, Cargo saves Put.io's subtitle for it when there is one, else asks OpenSubtitles (the EasySubs engine: hash match first, filename second). Free account + API consumer key; the password lives in Keychain.")

    }

    @objc private func languageChanged() {
        guard let code = languagePopup.selectedItem?.representedObject as? String else { return }
        save { $0.subtitleLanguage = code }
    }

    @objc private func openOpenSubtitles() {
        NSWorkspace.shared.open(URL(string: "https://www.opensubtitles.com/en/consumers")!)
    }

    override func refresh() {
        let settings = coordinator.state.settings
        if let ffmpeg = TheaterMediaEngine.ffmpegPath() {
            ffmpegLabel.stringValue = "Found · \(ffmpeg)"
            ffmpegLabel.textColor = .systemGreen
        } else {
            ffmpegLabel.stringValue = "Not found"
            ffmpegLabel.textColor = .secondaryLabelColor
        }
        if let ffprobe = TheaterMediaEngine.ffprobePath() {
            ffprobeLabel.stringValue = "Found · \(ffprobe)"
            ffprobeLabel.textColor = .systemGreen
        } else {
            ffprobeLabel.stringValue = "Not found"
            ffprobeLabel.textColor = .secondaryLabelColor
        }
        if let index = languagePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == settings.subtitleLanguage }) {
            languagePopup.selectItem(at: index)
        }
        if !isEditing(partnerField) { partnerField.stringValue = coordinator.dashboardState.personalCatalog.audienceNames.partnerName ?? "" }
        if !isEditing(osUsernameField) { osUsernameField.stringValue = settings.openSubtitlesUsername }
        if !isEditing(osAPIKeyField) { osAPIKeyField.stringValue = settings.openSubtitlesAPIKey }
        let hasPassword = !(coordinator.openSubtitlesCredentials.password.isEmpty)
        if !isEditing(osPasswordField) { osPasswordField.stringValue = hasPassword ? "••••••••" : "" }
        osStatusLabel.stringValue = coordinator.openSubtitlesCredentials.isComplete ? "Ready" : "Put.io subtitles only until username, password and API key are set"
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === partnerField {
            let value = partnerField.stringValue
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await coordinator.editPersonalCatalog(.setPersonName(person: .partner, name: value))
                    statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
                } catch {
                    statusLabel.stringValue = error.localizedDescription
                    refresh()
                }
            }
        } else if field === osUsernameField {
            let value = osUsernameField.stringValue.trimmingCharacters(in: .whitespaces)
            save { $0.openSubtitlesUsername = value }
        } else if field === osAPIKeyField {
            let value = osAPIKeyField.stringValue.trimmingCharacters(in: .whitespaces)
            save { $0.openSubtitlesAPIKey = value }
        } else if field === osPasswordField {
            let value = osPasswordField.stringValue
            guard !value.hasPrefix("••") else { return }
            do {
                try coordinator.saveOpenSubtitlesPassword(value)
                statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        }
    }
}

// MARK: - Automation

final class AutomationPage: CargoPage, NSTextFieldDelegate {
    private var switches: [(NSSwitch, WritableKeyPath<CargoSettings, Bool>)] = []
    private let cleanupDaysField = SettingsForm.textField(placeholder: "30", width: 70)

    override func build() {
        section("Background cycle")
        let toggles: [(String, WritableKeyPath<CargoSettings, Bool>)] = [
            ("Sync new completed Put.io media", \.automaticSyncEnabled),
            ("Ask Put.io to unpack archives (rar releases)", \.automaticExtractEnabled),
            ("Organize and rename Inbox media", \.automaticOrganizationEnabled),
            ("Delete Put.io file after verified local copy", \.automaticRemoteCleanupEnabled),
            ("Remove Inbox sidecars and empty folders", \.automaticInboxCleanupEnabled),
            ("Clear finished transfers from Put.io after each cycle", \.automaticTransferCleanEnabled),
            ("Fetch subtitles after organizing", \.automaticSubtitlesEnabled)
        ]
        for (title, keyPath) in toggles {
            let control = toggle(title, isOn: coordinator.state.settings[keyPath: keyPath]) { [weak self] value in
                self?.save { $0[keyPath: keyPath] = value }
            }
            switches.append((control, keyPath))
        }
        note("Put.io deletion happens only after a verified local copy and skips the trash. Extracted archives are removed the same way. Inbox cleanup removes non-media sidecars only when a nested folder has no media or subfolders left.")

        section("Library clean-up")
        let cleanup = toggle("Move watched titles to the Trash", isOn: coordinator.state.settings.libraryCleanup.enabled) { [weak self] value in
            self?.save { $0.libraryCleanup.enabled = value }
        }
        switches.append((cleanup, \.libraryCleanup.enabled))
        cleanupDaysField.delegate = self
        row("Wait (days)", cleanupDaysField)
        note("A title is done when everyone who started it has watched it to the end. A series is done when each of them has watched every episode on the SSD. After the wait, Cargo moves the title to the Trash. A Theater link still protects it, and Keep Forever in the title menu stops it. Cargo does nothing while the SSD is offline. The Library tab Leaving Soon lists the titles that go in the next 7 days.")

        section("Notifications")
        let notifications = toggle("Send notifications", isOn: coordinator.state.settings.notificationsEnabled) { [weak self] value in
            self?.save { $0.notificationsEnabled = value }
        }
        switches.append((notifications, \.notificationsEnabled))
        row(nil, statusLabel)
    }

    override func refresh() {
        let settings = coordinator.state.settings
        for (control, keyPath) in switches {
            control.state = settings[keyPath: keyPath] ? .on : .off
        }
        if !isEditing(cleanupDaysField) { cleanupDaysField.stringValue = String(settings.libraryCleanup.waitDays) }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard (notification.object as? NSTextField) === cleanupDaysField else { return }
        let value = Int(cleanupDaysField.stringValue.trimmingCharacters(in: .whitespaces)) ?? CargoCleanupSettings.defaultWaitDays
        save { $0.libraryCleanup.waitDays = CargoCleanupSettings.clamped(value) }
        refresh()
    }
}

// MARK: - Theater

final class TheaterSettingsPage: CargoPage, NSTextFieldDelegate {
    private var enabledSwitch: NSSwitch?
    private var bindAllSwitch: NSSwitch?
    private var funnelSwitch: NSSwitch?
    private var allowDownloadSwitch: NSSwitch?
    private let portField = SettingsForm.textField(placeholder: "39818", width: 90)
    private let customURLField = SettingsForm.textField(placeholder: "https://watch.example.com (optional)", width: 280)
    private let expiryField = SettingsForm.textField(placeholder: "30", width: 70)
    private let maxViewsField = SettingsForm.textField(placeholder: "10", width: 70)
    private let maxViewersField = SettingsForm.textField(placeholder: "5", width: 70)
    private let exposureLabel = SettingsForm.caption("")
    private let ffmpegLabel = SettingsForm.caption("")
    private lazy var enableFunnelButton = SettingsForm.button("Enable Funnel", target: self, action: #selector(enableFunnel))
    private lazy var disableFunnelButton = SettingsForm.button("Disable Funnel", target: self, action: #selector(disableFunnel))
    private lazy var refreshStatusButton = SettingsForm.button("Check", target: self, action: #selector(refreshExposure))

    override func build() {
        section("Theater Server")
        enabledSwitch = toggle("Run isolated Theater streaming server", isOn: coordinator.state.settings.theaterEnabled) { [weak self] value in
            self?.save { $0.theaterEnabled = value }
        }
        portField.delegate = self
        row("Port", portField)
        bindAllSwitch = toggle("Listen on all network interfaces (LAN)", isOn: coordinator.state.settings.theaterBindAllInterfaces) { [weak self] value in
            self?.save { $0.theaterBindAllInterfaces = value }
        }
        note("Theater runs on its own HTTP port separate from Cargo's Control API (39817). Keep LAN off when using Tailscale Funnel or a local reverse proxy.")

        section("Public Links")
        funnelSwitch = toggle("Use Tailscale Funnel HTTPS when no custom URL is set", isOn: coordinator.state.settings.theaterUseTailscaleFunnel) { [weak self] value in
            self?.save { $0.theaterUseTailscaleFunnel = value }
            Task { @MainActor [weak self] in await self?.coordinator.refreshTheaterExposureStatus() }
        }
        row("Tailscale Funnel", [enableFunnelButton, disableFunnelButton, refreshStatusButton])
        customURLField.delegate = self
        row("Custom public URL", customURLField)
        row("Active endpoint", exposureLabel)
        note("Tailscale Funnel exposes only /watch on port 443 without exposing Cargo's Control API. Set a custom URL if you front Theater with Caddy, Nginx, or Cloudflare Tunnel.")

        section("Defaults for New Links")
        expiryField.delegate = self
        maxViewsField.delegate = self
        maxViewersField.delegate = self
        row("Expire after (days)", expiryField)
        row("Max full views", maxViewsField)
        row("Max unique viewers", maxViewersField)
        allowDownloadSwitch = toggle("Allow viewer to download file and subtitles", isOn: coordinator.state.settings.theaterDefaultAllowDownload) { [weak self] value in
            self?.save { $0.theaterDefaultAllowDownload = value }
        }
        note("Use 0 for unlimited days, views, or viewers. Full views count once playback reaches 80%. Viewer caps store only a per-share salted hash, never raw IP addresses.")

        section("Streaming Engine")
        row("ffmpeg", ffmpegLabel)
        row(nil, statusLabel)

        Task { @MainActor [weak self] in
            await self?.coordinator.refreshTheaterExposureStatus()
        }
    }

    override func refresh() {
        let settings = coordinator.state.settings
        enabledSwitch?.state = settings.theaterEnabled ? .on : .off
        bindAllSwitch?.state = settings.theaterBindAllInterfaces ? .on : .off
        funnelSwitch?.state = settings.theaterUseTailscaleFunnel ? .on : .off
        allowDownloadSwitch?.state = settings.theaterDefaultAllowDownload ? .on : .off

        if !isEditing(portField) { portField.stringValue = String(settings.theaterPort) }
        if !isEditing(customURLField) { customURLField.stringValue = settings.theaterPublicBaseURL }
        if !isEditing(expiryField) { expiryField.stringValue = String(settings.theaterDefaultExpiryDays) }
        if !isEditing(maxViewsField) { maxViewsField.stringValue = String(settings.theaterDefaultMaxViews) }
        if !isEditing(maxViewersField) { maxViewersField.stringValue = String(settings.theaterDefaultMaxUniqueViewers) }

        if let exposure = coordinator.theaterExposureStatus {
            exposureLabel.stringValue = exposure.detail
            exposureLabel.textColor = exposure.mode == .localOnly ? .secondaryLabelColor : .systemGreen
            disableFunnelButton.isEnabled = exposure.funnelActive
        } else {
            exposureLabel.stringValue = "Checking Tailscale Funnel…"
            exposureLabel.textColor = .secondaryLabelColor
            disableFunnelButton.isEnabled = false
        }

        if let ffmpeg = TheaterMediaEngine.ffmpegPath() {
            ffmpegLabel.stringValue = "Ready · \(ffmpeg)"
            ffmpegLabel.textColor = .systemGreen
        } else {
            ffmpegLabel.stringValue = "Not found · install ffmpeg (brew install ffmpeg) to stream MKV files in browsers"
            ffmpegLabel.textColor = .secondaryLabelColor
        }
    }

    @objc private func enableFunnel() {
        enableFunnelButton.isEnabled = false
        statusLabel.stringValue = "Enabling Tailscale Funnel…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { enableFunnelButton.isEnabled = true }
            do {
                let status = try await coordinator.enableTheaterFunnel()
                statusLabel.stringValue = status.detail
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
            refresh()
        }
    }

    @objc private func disableFunnel() {
        disableFunnelButton.isEnabled = false
        statusLabel.stringValue = "Disabling Tailscale Funnel…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let status = try await coordinator.disableTheaterFunnel()
                statusLabel.stringValue = status.detail
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
            refresh()
        }
    }

    @objc private func refreshExposure() {
        statusLabel.stringValue = "Checking…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            await coordinator.refreshTheaterExposureStatus()
            statusLabel.stringValue = coordinator.theaterExposureStatus?.detail ?? ""
            refresh()
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === portField {
            guard let port = Int(portField.stringValue.trimmingCharacters(in: .whitespaces)),
                  (1024...65535).contains(port) else {
                statusLabel.stringValue = TheaterError.invalidPort.localizedDescription
                refresh()
                return
            }
            save { $0.theaterPort = port }
        } else if field === customURLField {
            let trimmed = TheaterFunnelService.normalizedBaseURL(customURLField.stringValue)
            if !trimmed.isEmpty {
                guard let url = URL(string: trimmed),
                      let scheme = url.scheme?.lowercased(),
                      ["http", "https"].contains(scheme),
                      url.host != nil else {
                    statusLabel.stringValue = TheaterError.invalidBaseURL.localizedDescription
                    refresh()
                    return
                }
            }
            save { $0.theaterPublicBaseURL = trimmed }
            Task { @MainActor [weak self] in await self?.coordinator.refreshTheaterExposureStatus() }
        } else if field === expiryField {
            let value = max(0, Int(expiryField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 30)
            save { $0.theaterDefaultExpiryDays = value }
        } else if field === maxViewsField {
            let value = max(0, Int(maxViewsField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 10)
            save { $0.theaterDefaultMaxViews = value }
        } else if field === maxViewersField {
            let value = max(0, Int(maxViewersField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 5)
            save { $0.theaterDefaultMaxUniqueViewers = value }
        }
    }
}
