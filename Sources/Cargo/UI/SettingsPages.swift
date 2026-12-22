import CargoRemoteKit
import AppKit
import EasySubsKit
import HouseKit
import ItsytvCore

/// The pages of Mac Settings, in sidebar order, by the job a person does (cargo#206). The sidebar shows
/// each group title above its first page. Open a page by `index`, never by a number.
enum CargoSettingsPage: CaseIterable {
    case general, library, accounts
    case automation, playback, myServices
    case devices, network, theater
    case extensions, diagnostics, about

    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    var title: String {
        switch self {
        case .general: "General"
        case .library: "Library"
        case .accounts: "Accounts and sources"
        case .automation: "Automation"
        case .playback: "Playback"
        case .myServices: "My services"
        case .devices: "Devices"
        case .network: "Network and access"
        case .theater: "Theater"
        case .extensions: "Extensions"
        case .diagnostics: "Diagnostics"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .library: "externaldrive"
        case .accounts: "icloud.and.arrow.down"
        case .automation: "gearshape.2"
        case .playback: "play.rectangle"
        case .myServices: "tv"
        case .devices: "iphone.and.arrow.forward"
        case .network: "network"
        case .theater: "popcorn"
        case .extensions: "puzzlepiece.extension"
        case .diagnostics: "waveform.path"
        case .about: "info.circle"
        }
    }

    /// What a person does in the first hour comes first, then what runs without them, then who may
    /// connect, then the rest.
    var group: String {
        switch self {
        case .general, .library, .accounts: "Start"
        case .automation, .playback, .myServices: "What runs without you"
        case .devices, .network, .theater: "Who can connect"
        case .extensions, .diagnostics, .about: "Maintenance"
        }
    }
}

extension SettingsWindowController {
    static func cargo(
        coordinator: CargoCoordinator,
        diagnostics: CargoDiagnosticsPage,
        devicesPage: ((DevicesPage) -> Void)? = nil
    ) -> SettingsWindowController {
        let network = DevicesPage(coordinator: coordinator, part: .network)
        devicesPage?(network)
        let generalControls = CargoGeneralControls(coordinator: coordinator)
        func controller(for page: CargoSettingsPage) -> NSViewController {
            switch page {
            case .general:
                GeneralPage(
                    launchAtLogin: (
                        get: { coordinator.state.settings.launchAtLoginEnabled },
                        set: { value in try? coordinator.updateSettings { $0.launchAtLoginEnabled = value } }
                    ),
                    permissions: [.notifications],
                    extras: { form in generalControls.add(to: form) }
                )
            case .library: LibraryPage(coordinator: coordinator)
            case .accounts: SourcesPage(coordinator: coordinator)
            case .automation: AutomationPage(coordinator: coordinator)
            case .playback: PlaybackPage(coordinator: coordinator)
            case .myServices: ServicesPage(coordinator: coordinator)
            case .devices: DevicesPage(coordinator: coordinator, part: .devices)
            case .network: network
            case .theater: TheaterSettingsPage(coordinator: coordinator)
            case .extensions: ExtensionsPage(coordinator: coordinator)
            case .diagnostics: diagnostics
            case .about:
                AboutPage(
                    appName: "Cargo",
                    tagline: "A movie and TV library for Mac and iPhone.",
                    links: [("GitHub", URL(string: "https://github.com/michellzappa/cargo")!)]
                )
            }
        }
        return SettingsWindowController(appName: "Cargo", pages: CargoSettingsPage.allCases.map {
            SettingsPage($0.title, symbol: $0.symbol, group: $0.group, controller: controller(for: $0))
        })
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
        form.section("Screenshots")
        let neutralizer = SettingsCheckbox(title: "Hide titles and posters") { value in
            UserDefaults.standard.set(value, forKey: CargoNeutralizer.defaultsKey)
        }
        neutralizer.controlSize = .small
        neutralizer.state = CargoNeutralizer.isOn ? .on : .off
        form.row(nil, neutralizer)
        form.info("Shows each title as blocks and each poster as a blob, so a screenshot carries no real title. It changes nothing on the resident. Each screen redraws when you open it.")
        form.section("Dashboard")
        form.row("Start in", startPagePopup)
        form.info("Choose the page Cargo opens when the main window appears.")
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
    /// Settings has two pages from this class (cargo#206). Devices adds, approves and lists devices.
    /// Network and access decides who may reach the resident and connects this Mac to another Cargo.
    enum Part { case devices, network }

    private let part: Part

    init(coordinator: CargoCoordinator, part: Part) {
        self.part = part
        super.init(coordinator: coordinator)
    }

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
    private lazy var copyTokenButton = SettingsForm.button("Copy new token", target: self, action: #selector(copyToken))
    private lazy var copyPairingLinkButton = SettingsForm.button("Copy pairing link", target: self, action: #selector(copyPairingLink))
    private lazy var rotateTokenButton = SettingsForm.button("Rotate…", target: self, action: #selector(rotateToken))
    private let sharedTokenUsersLabel = SettingsForm.caption("")
    private let failedSignInsLabel = SettingsForm.caption("")
    private let pairedDevicesStack: NSStackView = {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }()
    private var pairedDevicesSignature = ""
    private lazy var copyCalendarLinkButton = SettingsForm.button("Copy calendar link", target: self, action: #selector(copyCalendarLink))
    private lazy var newCalendarLinkButton = SettingsForm.button("New link…", target: self, action: #selector(newCalendarLink))
    private lazy var turnOffCalendarButton = SettingsForm.button("Turn off", target: self, action: #selector(turnOffCalendar))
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
        switch part {
        case .devices:
            section("Pair a device")
            row("Pairing link", copyPairingLinkButton)
            row("Token only", copyTokenButton)
            note("Each link or token belongs to one new device. Open the link on another Mac or iPhone, or paste it into Cargo's connection screen. Share it only with a trusted device.")

            section("Pending Screens")
            row("Waiting", pendingScreensStack)
            row("Add by code", [screenCodeField, approveCodeButton])
            note("An Apple TV shows a 6-digit code and a QR code when it asks to join. Approve it here, or scan the QR code with Cargo on a paired iPhone. The TV finds this Mac only when Network is Local network.")

            section("Paired devices")
            row(nil, pairedDevicesStack)
            info("Each device has its own token. Revoke cuts that device at once and leaves the others connected. Pair it again to bring it back.")

            section("Devices")
            row(nil, devicesStack)
            info("Controllers are Macs and iPhones that connect to this resident. Screens are Apple TVs that run Cargo.")

            section("Screens")
            row(nil, screensStack)
            info("When a play command targets an offline screen, Cargo wakes the Apple TV chosen here over Companion and opens Cargo on it. Automatic matches the screen name to the Apple TV name. Pair the Apple TV below first.")

            section("Apple TV pairing")
            coordinator.appleTVPlayback.start()
            row("Apple TV", [devicePopup, connectButton, refreshButton])
            row("Status", connectionLabel)
            row("Pairing PIN", [pinField, submitPINButton])
            row(nil, disconnectButton)
            note("Cargo discovers Apple TVs on this Mac's local network. Choose one, tap Connect, then enter the four-digit PIN shown on the TV. Pairing credentials are kept in the system Keychain.")
            row(nil, statusLabel)
        case .network:
            section("Resident API")
            for scope in CargoRemoteNetworkScope.allCases {
                scopePopup.addItem(withTitle: scope.displayName)
                scopePopup.lastItem?.representedObject = scope.rawValue
            }
            scopePopup.target = self
            scopePopup.action = #selector(scopeChanged)
            row("Network", scopePopup)
            row("Endpoint", endpointLabel)
            row("Shared token", [tokenLabel, rotateTokenButton])
            row("Still in use by", sharedTokenUsersLabel)
            row("Failed sign-ins", failedSignInsLabel)
            info("Loopback is the safe default. Local network mode listens on all local IPv4 interfaces; keep it behind your Mac firewall. Off refuses every other device. Cargo on this Mac and cargoctl keep working. A failed sign-in is a request with a missing or wrong token. Cargo keeps the time, the address and the route, never the token. Devices paired before this version still use the shared token. Pair them again, then rotate the shared token to retire it.")

            section("Calendar feed")
            row("Feed", [copyCalendarLinkButton, newCalendarLinkButton, turnOffCalendarButton])
            // Subscribe and Calendar Subscription are Apple Calendar's own menu words, not Cargo terms.
            info("Subscribe in Apple Calendar (File, New Calendar Subscription) to see episodes of followed series and digital releases of Watchlist movies. The link holds its own read-only token, apart from the device tokens. Anyone with the link can read the titles. New link stops the old one, Turn off stops the feed.") // cargo-lint:allow retired-term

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
            info("This is the same Cargo app in client mode. The resident remains the source of truth and holds Put.io, Chill, metadata, subtitle, and library credentials. This device only needs the resident token and network access; use one resident and as many trusted client devices as needed.")
            row(nil, statusLabel)

        }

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
            selector: #selector(pairedDevicesDidChange),
            name: CargoPairedDevices.didChange,
            object: coordinator.pairedDevices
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
        let port = CargoHTTPServer.Configuration.defaultPort
        switch settings.remoteNetworkScope {
        case .localhost:
            endpointLabel.stringValue = "http://127.0.0.1:\(port)"
        case .localNetwork:
            endpointLabel.stringValue = "http://<this Mac's local address>:\(port)"
        case .off:
            endpointLabel.stringValue = "Off · other devices cannot connect · http://127.0.0.1:\(port) for cargoctl only"
        }
        rebuildPendingScreens()
        rebuildPairedDevices()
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

    @objc private func pairedDevicesDidChange() {
        rebuildPairedDevices()
    }

    /// "None since Cargo started", or the count and the latest few: time, address and route.
    static func failedSignInsText(_ log: CargoAuthFailureLog, now: Date, formatter: RelativeDateTimeFormatter) -> String {
        guard let last = log.last else { return "None since Cargo started" }
        let recent = log.recent.prefix(5).map { failure in
            "\(formatter.localizedString(for: failure.at, relativeTo: now)) · \(failure.address ?? "unknown address") · \(failure.route)"
        }
        let head = "\(log.count) since Cargo started, last \(formatter.localizedString(for: last.at, relativeTo: now))"
        return head + ": " + recent.joined(separator: "; ")
    }

    /// One row per paired device with its last seen time and Revoke, and the
    /// clients that still use the shared token.
    private func rebuildPairedDevices() {
        let now = Date()
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        func seen(_ date: Date?) -> String {
            guard let date else { return "never seen" }
            return now.timeIntervalSince(date) < 60 ? "seen just now" : "seen \(formatter.localizedString(for: date, relativeTo: now))"
        }
        let report = coordinator.pairedDevices.report()
        sharedTokenUsersLabel.stringValue = report.sharedTokenUsers.isEmpty
            ? "No client since this version"
            : report.sharedTokenUsers.map { "\($0.name) (\(seen($0.lastSeenAt)))" }.joined(separator: ", ")

        failedSignInsLabel.stringValue = Self.failedSignInsText(report.authFailures, now: now, formatter: formatter)

        let lines = report.devices.map { device in
            [device.name, device.platform, seen(device.lastSeenAt)].compactMap { $0 }.joined(separator: " · ")
        }
        let signature = zip(report.devices, lines).map { "\($0.id)|\($1)" }.joined(separator: "\n")
        guard signature != pairedDevicesSignature || pairedDevicesStack.arrangedSubviews.isEmpty else { return }
        pairedDevicesSignature = signature
        for view in pairedDevicesStack.arrangedSubviews {
            pairedDevicesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if report.devices.isEmpty {
            pairedDevicesStack.addArrangedSubview(SettingsForm.caption("No device has its own token yet"))
            return
        }
        for (device, line) in zip(report.devices, lines) {
            let revoke = SettingsForm.button("Revoke…", target: self, action: #selector(revokePairedDevice(_:)))
            revoke.identifier = NSUserInterfaceItemIdentifier(device.id.uuidString)
            pairedDevicesStack.addArrangedSubview(NSStackView(views: [SettingsForm.label(line), revoke]))
        }
    }

    @objc private func revokePairedDevice(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = UUID(uuidString: raw),
              let device = coordinator.pairedDevices.state.devices.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Revoke \(device.name)?"
        alert.informativeText = "This device loses access at once. Other devices stay connected. Pair it again to bring it back."
        alert.addButton(withTitle: "Revoke")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if coordinator.pairedDevices.revoke(id: id) != nil {
            statusLabel.stringValue = "\(device.name) can no longer connect"
        }
        rebuildPairedDevices()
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

    /// A new token for one device. Cargo keeps only its hash.
    @objc private func copyToken() {
        let token = coordinator.issueDeviceToken(name: "Copied token", method: .copiedToken)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(token, forType: .string)
        statusLabel.stringValue = "A new device token is on the clipboard · it shows under Paired devices"
        refresh()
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
                var notes: [String] = []
                if coordinator.state.settings.remoteNetworkScope == .off {
                    statusLabel.stringValue = "Network is Off. Pick This Mac only or Local network first, then copy the link"
                    return
                }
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
                    token: coordinator.issueDeviceToken(name: "Pairing link", method: .pairingLink)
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
    /// An opened link never changes the resident without a click (cargo#381).
    /// The question names the link's host, and the current resident when this
    /// Mac is already a client of one.
    func connect(with link: CargoPairingLink) {
        let settings = coordinator.state.settings
        let paired = settings.remoteClientEnabled && !settings.remoteServerURL.isEmpty
        guard let confirmation = CargoPairingLinkConfirmation(
            link: link,
            device: "Mac",
            currentAddress: paired ? settings.remoteServerURL : nil,
            currentName: nil
        ) else {
            statusLabel.stringValue = "This pairing link has no valid Mac address."
            return
        }
        let alert = NSAlert()
        alert.messageText = confirmation.title
        alert.informativeText = confirmation.message
        alert.addButton(withTitle: "Pair")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        serverURLField.stringValue = link.serverURL
        remoteTokenField.stringValue = link.token
        connectClient()
    }

    /// Copies the calendar feed link. Turns the feed on when it is off.
    @objc private func copyCalendarLink() {
        do {
            copyCalendarFeed(token: try coordinator.calendarFeedTokens.ensure(), message: "Calendar link copied")
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func newCalendarLink() {
        let alert = NSAlert()
        alert.messageText = "Make a new calendar link?"
        // Subscribe is Apple Calendar's own menu word, not a Cargo term.
        alert.informativeText = "Calendars that use the current link stop updating. Subscribe again with the new link." // cargo-lint:allow retired-term
        alert.addButton(withTitle: "New Link and Copy")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            copyCalendarFeed(token: try coordinator.calendarFeedTokens.rotate(), message: "New calendar link copied")
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func turnOffCalendar() {
        do {
            try coordinator.calendarFeedTokens.revoke()
            statusLabel.stringValue = "Calendar feed off"
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    private func copyCalendarFeed(token: String, message: String) {
        copyCalendarLinkButton.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { copyCalendarLinkButton.isEnabled = true }
            let info = await coordinator.calendarFeedInfo(token: token)
            guard let url = info.url else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url, forType: .string)
            statusLabel.stringValue = ([message] + info.notes.dropLast()).joined(separator: " · ")
        }
    }

    @objc private func rotateToken() {
        let alert = NSAlert()
        alert.messageText = "Rotate the shared token?"
        alert.informativeText = "Every client that still uses the shared token stops working and must pair again. Devices with their own token keep working."
        alert.addButton(withTitle: "Rotate")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try coordinator.rotateRemoteAPIToken()
            statusLabel.stringValue = "The shared token changed · old clients must pair again"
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
        rebuildPairedDevices()
        devicesTimer?.invalidate()
        devicesTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDevicesList()
                self?.rebuildPairedDevices()
            }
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

    private var residentNoticeLabel: NSTextField?
    private var residentNoticeRow: NSGridRow?

    /// Adds a line at the top of a page whose settings belong to the resident.
    /// It shows only while this Mac is a client. Call it first in `build()`.
    func addResidentNotice() {
        let label = SettingsForm.label("", font: .systemFont(ofSize: 11), color: .systemOrange, wraps: true)
        label.preferredMaxLayoutWidth = SettingsForm.labelColumnWidth + 14 + SettingsForm.contentWidth
        fullWidthRow(label)
        residentNoticeLabel = label
        residentNoticeRow = grid.row(at: grid.numberOfRows - 1)
        refreshResidentNotice()
    }

    private func refreshResidentNotice() {
        guard let label = residentNoticeLabel, let row = residentNoticeRow else { return }
        let client = coordinator.isRemoteClientMode
        row.isHidden = !client
        if client {
            let name = coordinator.remoteClientSession.presence?.residentName ?? "the resident"
            label.stringValue = "These settings belong to \(name). Change them on that Mac."
        }
    }

    @objc private func coordinatorDidChange() {
        refreshResidentNotice()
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

private extension CargoPage {
    /// Fill the pane so full-width checkbox rows wrap at its trailing margin.
    func useAvailableSettingsWidth() {
        guard let content = grid.superview else { return }
        grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20).isActive = true
    }

    @discardableResult
    func checkbox(_ title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> NSButton {
        let control = SettingsCheckbox(title: title, onChange: onChange)
        control.controlSize = .small
        control.state = isOn ? .on : .off
        control.cell?.wraps = true
        control.cell?.usesSingleLineMode = false
        control.cell?.lineBreakMode = .byWordWrapping
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = grid.addRow(with: [control, NSGridCell.emptyContentView])
        row.mergeCells(in: NSRange(location: 0, length: 2))
        row.cell(at: 0).xPlacement = .fill
        return control
    }
}

@MainActor
private final class SettingsCheckbox: NSButton {
    private let onChange: (Bool) -> Void

    override var intrinsicContentSize: NSSize {
        let naturalSize = super.intrinsicContentSize
        guard let cell, cell.wraps else { return naturalSize }
        let width = bounds.width > 0 ? bounds.width : naturalSize.width
        let measuredSize = cell.cellSize(forBounds: NSRect(
            x: 0,
            y: 0,
            width: width,
            height: .greatestFiniteMagnitude
        ))
        return NSSize(width: naturalSize.width, height: max(naturalSize.height, measuredSize.height))
    }

    init(title: String, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        target = self
        action = #selector(changed(_:))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = frame.width != newSize.width
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize() }
    }

    @objc private func changed(_ sender: NSButton) {
        onChange(sender.state == .on)
    }
}

// MARK: - Sources

/// Optional places Cargo gets media from: Put.io, Chill and an IMDb watchlist.
final class SourcesPage: CargoPage, NSTextFieldDelegate {
    private lazy var putIOCard: CargoServiceCardView = makePutIOCard()
    private let storageLabel = SettingsForm.label("")
    private let trashLabel = SettingsForm.label("")
    private lazy var emptyTrashButton = SettingsForm.button("Empty Trash…", target: self, action: #selector(emptyTrash))
    private let intervalPopup = SettingsForm.popup()
    private var emptyingTrash = false
    private lazy var chillCard: CargoServiceCardView = makeChillCard()
    private let watchlistURLField = SettingsForm.textField(placeholder: "https://www.imdb.com/user/…/watchlist/", width: 300)
    private let watchlistStatusLabel = SettingsForm.caption("")
    private var skipSponsorsCheckbox: NSButton?
    private lazy var youtubeCard: CargoServiceCardView = makeKeyedCard(
        .youtube,
        getURL: "https://console.cloud.google.com/apis/library/youtube.googleapis.com",
        save: { coordinator, values in try coordinator.saveYouTubeKey(values["key"] ?? "") },
        remove: { try $0.removeYouTubeKey() }
    )
    private lazy var openSubtitlesCard: CargoServiceCardView = makeKeyedCard(
        .openSubtitles,
        getURL: "https://www.opensubtitles.com/en/consumers",
        save: { coordinator, values in
            let key = values["key"] ?? "", username = values["username"] ?? "", password = values["password"] ?? ""
            if !key.isEmpty || !username.isEmpty {
                try coordinator.updateSettings {
                    if !key.isEmpty { $0.openSubtitlesAPIKey = key }
                    if !username.isEmpty { $0.openSubtitlesUsername = username }
                }
            }
            if !password.isEmpty { try coordinator.saveOpenSubtitlesPassword(password) }
        },
        remove: { coordinator in
            try coordinator.updateSettings {
                $0.openSubtitlesAPIKey = ""
                $0.openSubtitlesUsername = ""
            }
            try coordinator.saveOpenSubtitlesPassword("")
        }
    )
    private lazy var tmdbCard: CargoServiceCardView = makeKeyedCard(
        .tmdb,
        getURL: "https://www.themoviedb.org/settings/api",
        save: { coordinator, values in
            try coordinator.saveTMDBKey(values["key"] ?? "")
            Task { await coordinator.enrichMetadata() }
        },
        remove: { try $0.saveTMDBKey("") }
    )
    private lazy var omdbCard: CargoServiceCardView = makeKeyedCard(
        .omdb,
        getURL: "https://www.omdbapi.com/apikey.aspx",
        save: { coordinator, values in try coordinator.saveOMDBKey(values["key"] ?? "") },
        remove: { try $0.saveOMDBKey("") }
    )
    private let tmdbStatusLabel = SettingsForm.caption("")
    /// Rows that belong to the resident. They hide while this Mac is a client.
    private var residentOnlyRows: [NSGridRow] = []
    private let youtubeToolLabels: [String: NSTextField] = Dictionary(
        uniqueKeysWithValues: CargoYouTubeStatus.toolNames.map { ($0, SettingsForm.caption("")) }
    )
    private let youtubeFixLabel = SettingsForm.label("", wraps: true)
    private let youtubeFollowsLabel = SettingsForm.label("", wraps: true)
    private let youtubeUnfollowPopup = SettingsForm.popup()
    private lazy var youtubeUnfollowButton = SettingsForm.button("Unfollow", target: self, action: #selector(unfollowYouTubeChannel))
    private lazy var seedsView = YouTubeSeedsView(coordinator: coordinator) { [weak self] in
        self?.statusLabel.stringValue = $0
    }
    /// The yt-dlp version from the last check. The check runs once per page load and on Check Again.
    private var ytDlpVersion: String?
    private var checkingYouTube = false

    override func build() {
        addResidentNotice()
        section("Put.io (optional)")
        fullWidthRow(putIOCard)
        info("Authorization happens in the browser and returns through cargo://oauth/callback. The token lives in Keychain, never in the state file or logs.")
        row("Disk", storageLabel)
        row("Trash", [trashLabel, emptyTrashButton])
        info("Files Cargo removes after a verified local copy skip the trash. Files you delete by hand go to the trash and still count against your quota until it is emptied.")
        for minutes in CargoSettings.refreshIntervalChoices {
            intervalPopup.addItem(withTitle: minutes == 1 ? "1 minute" : "\(minutes) minutes")
            intervalPopup.lastItem?.tag = minutes
        }
        intervalPopup.target = self
        intervalPopup.action = #selector(intervalChanged)
        row("Check Put.io every", intervalPopup)

        section("Chill (optional)")
        fullWidthRow(chillCard)

        let youtubeStart = grid.numberOfRows
        section("YouTube (optional)")
        fullWidthRow(youtubeCard)
        residentOnlyRows += (youtubeStart..<grid.numberOfRows).map { grid.row(at: $0) }
        for name in CargoYouTubeStatus.toolNames {
            if let label = youtubeToolLabels[name] { row(name, label) }
        }
        row(nil, youtubeFixLabel)
        row(nil, SettingsForm.button("Check Again", target: self, action: #selector(checkYouTubeTools)))
        row("Followed channels", youtubeFollowsLabel)
        row(nil, [youtubeUnfollowPopup, youtubeUnfollowButton])
        info("Follow a channel from its page. Cargo downloads its 5 newest uploads and checks every 3 hours. Watched clean-up removes them; Keep Forever exempts a video.")
        let skipSponsors = checkbox("Skip sponsor segments (SponsorBlock)", isOn: coordinator.state.settings.youtubeSkipSponsors) { [weak self] value in
            self?.save { $0.youtubeSkipSponsors = value }
        }
        skipSponsorsCheckbox = skipSponsors
        info("The players skip sponsor, self-promotion and interaction reminder segments and show a Back button. Downloads keep the whole video. Cargo asks sponsor.ajay.app with the first 4 characters of a hash of the video ID, so the service never sees which video you watch. YouTube downloads also fetch captions in your subtitle language.")
        info("The key is stored in Keychain, never in the state file or logs. Downloads need yt-dlp, deno and ffmpeg on this Mac.")
        checkYouTubeTools()

        section("YouTube Discover")
        row("Seeds", seedsView)
        info("A seed is a topic, a channel or a playlist that Cargo adds to the Discover mix. Boost doubles its weight. A topic costs 100 quota units a day. A channel or a playlist costs 8.")
        seedsView.reload()

        let accountsStart = grid.numberOfRows
        section("OpenSubtitles (optional)")
        fullWidthRow(openSubtitlesCard)
        info("After a file is organized, Cargo saves Put.io's subtitle for it when there is one, else asks OpenSubtitles (the EasySubs engine: hash match first, filename second). The password lives in Keychain. The subtitle language is in Playback.")

        section("TMDB")
        fullWidthRow(tmdbCard)
        row(nil, [tmdbStatusLabel, SettingsForm.button("Retry Misses", target: self, action: #selector(retryMisses))])
        info("Posters, years and episode counts for the Library, Watchlist and Discover. Free for personal use. The key lives in Keychain.")

        section("Additional ratings")
        fullWidthRow(omdbCard)
        info("OMDb supplies IMDb, Rotten Tomatoes and Metacritic scores when a title has an IMDb ID. The key lives in Keychain.")
        residentOnlyRows += (accountsStart..<grid.numberOfRows).map { grid.row(at: $0) }

        section("IMDb Watchlist (optional)")
        watchlistURLField.delegate = self
        let refresh = SettingsForm.button("Refresh", target: self, action: #selector(refreshWatchlistNow))
        let open = SettingsForm.button("Edit on IMDb…", target: self, action: #selector(openWatchlist))
        row("Public list URL", [watchlistURLField, refresh, open])
        row(nil, watchlistStatusLabel)
        row(nil, statusLabel)
    }

    override func refresh() {
        let client = coordinator.isRemoteClientMode
        residentOnlyRows.forEach { $0.isHidden = client }
        if !client {
            [CargoServiceSetup.youtube, .openSubtitles, .tmdb, .omdb].forEach { coordinator.checkServiceOnce($0.id) }
        }
        putIOCard.update(putIOCardStatus())
        youtubeCard.update(keyedStatus(.youtube))
        openSubtitlesCard.update(keyedStatus(.openSubtitles, fieldValues: [
            "username": coordinator.state.settings.openSubtitlesUsername
        ]))
        tmdbCard.update(keyedStatus(.tmdb))
        omdbCard.update(keyedStatus(.omdb))
        let hasTMDB = coordinator.hasTMDBKey
        var tmdbLine = hasTMDB ? "\(coordinator.state.metadata.count) matched" : ""
        let misses = coordinator.state.metadataMisses.count
        if misses > 0 { tmdbLine += (tmdbLine.isEmpty ? "" : " · ") + "\(misses) not found" }
        if let error = coordinator.tmdbStatus { tmdbLine += (tmdbLine.isEmpty ? "" : " · ") + error }
        tmdbStatusLabel.stringValue = tmdbLine
        intervalPopup.selectItem(withTag: coordinator.state.settings.refreshIntervalMinutes)
        if let disk = coordinator.diskUsage {
            storageLabel.stringValue = CargoDiskText.freeLine(free: disk.availableBytes, total: disk.totalBytes)
        } else {
            storageLabel.stringValue = "-"
        }
        if let trash = coordinator.trashSummary {
            trashLabel.stringValue = trash.count == 0 ? "Empty" : "\(trash.count) item\(trash.count == 1 ? "" : "s") · \(Formatters.bytes(trash.bytes))"
            emptyTrashButton.isEnabled = trash.count > 0 && !emptyingTrash
        } else {
            trashLabel.stringValue = "-"
            emptyTrashButton.isEnabled = false
        }
        chillCard.update(chillCardStatus())
        if !isEditing(watchlistURLField) { watchlistURLField.stringValue = coordinator.state.settings.imdbWatchlistURL }
        watchlistStatusLabel.stringValue = coordinator.dashboardWatchlistStatus
        refreshYouTube()
        skipSponsorsCheckbox?.state = coordinator.state.settings.youtubeSkipSponsors ? .on : .off
    }

    private func refreshYouTube() {
        let status = coordinator.youtubeQuickStatus()
        for tool in status.tools {
            guard let label = youtubeToolLabels[tool.name] else { continue }
            if tool.found {
                let version = tool.name == "yt-dlp" ? ytDlpVersion : nil
                label.stringValue = version.map { "Found · \($0)" } ?? "Found"
                label.textColor = .systemGreen
            } else {
                label.stringValue = "Not found"
                label.textColor = .secondaryLabelColor
            }
        }
        youtubeFixLabel.stringValue = status.fixes.joined(separator: "\n")
        youtubeFixLabel.isHidden = status.fixes.isEmpty
        refreshYouTubeFollows()
    }

    private func refreshYouTubeFollows() {
        let follows = coordinator.dashboardYouTubeFollows.sortedByTitle
        youtubeFollowsLabel.stringValue = follows.isEmpty
            ? "None"
            : follows.map { "\($0.title) · \($0.detailLine)" }.joined(separator: "\n")
        let selected = youtubeUnfollowPopup.selectedItem?.representedObject as? String
        youtubeUnfollowPopup.removeAllItems()
        for follow in follows {
            youtubeUnfollowPopup.addItem(withTitle: follow.title)
            youtubeUnfollowPopup.lastItem?.representedObject = follow.channelID
        }
        if let selected, let index = follows.firstIndex(where: { $0.channelID == selected }) {
            youtubeUnfollowPopup.selectItem(at: index)
        }
        youtubeUnfollowPopup.isHidden = follows.isEmpty
        youtubeUnfollowButton.isHidden = follows.isEmpty
    }

    @objc private func unfollowYouTubeChannel() {
        guard let channelID = youtubeUnfollowPopup.selectedItem?.representedObject as? String else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.coordinator.setYouTubeFollow(channelID: channelID, follow: false)
                self.statusLabel.stringValue = "Stopped following the channel"
            } catch {
                self.statusLabel.stringValue = error.localizedDescription
            }
            self.refreshYouTubeFollows()
        }
    }

    @objc private func checkYouTubeTools() {
        guard !checkingYouTube else { return }
        checkingYouTube = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await self.coordinator.youtubeStatus()
            self.ytDlpVersion = status.tools.first { $0.name == "yt-dlp" }?.version
            self.checkingYouTube = false
            self.refreshYouTube()
        }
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

    @objc private func intervalChanged() {
        let minutes = intervalPopup.selectedTag()
        save { $0.refreshIntervalMinutes = minutes }
    }

    /// The Put.io card. The sign in goes through the browser and returns by `cargo://oauth/callback`.
    private func makePutIOCard() -> CargoServiceCardView {
        let card = CargoServiceCardView(setup: .putIO)
        card.onAction = { [weak self] step, _ in
            guard let self else { return }
            switch step.kind {
            case .signIn, .get:
                do {
                    NSWorkspace.shared.open(try coordinator.beginPutIOAuthorization())
                } catch {
                    statusLabel.stringValue = error.localizedDescription
                }
            case .test:
                Task { await self.coordinator.refreshFromPutIO() }
            case .enter:
                break
            }
        }
        card.onRemove = { [weak self] in
            guard let self else { return }
            do {
                try coordinator.removePutIOToken()
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        }
        return card
    }

    /// Steps done: none without a token, the sign in with a token that is not checked yet or failed,
    /// both once the account answered. In client mode the resident owns the token.
    private func putIOCardStatus() -> CargoServiceCardView.Status {
        let status = coordinator.putIOStatus
        let client = coordinator.isRemoteClientMode
        let connected = client ? coordinator.dashboardIsConnected : coordinator.isConnected
        let failed = status.hasPrefix("Put.io error")
        let hasToken = connected || failed || status.hasPrefix("Token saved")
        return CargoServiceCardView.Status(
            completed: connected ? 2 : (hasToken ? 1 : 0),
            testFailed: failed,
            resultLine: hasToken && !client ? status : "",
            canRemove: hasToken,
            isEditable: !client
        )
    }

    /// A card for a service with a key (or an account) and a test. The credential and every call stay
    /// here and in the coordinator: the card only draws the steps.
    private func makeKeyedCard(
        _ setup: CargoServiceSetup,
        getURL: String,
        save: @escaping @MainActor (CargoCoordinator, [String: String]) throws -> Void,
        remove: @escaping @MainActor (CargoCoordinator) throws -> Void
    ) -> CargoServiceCardView {
        let card = CargoServiceCardView(setup: setup)
        card.onAction = { [weak self] step, values in
            guard let self else { return }
            switch step.kind {
            case .get, .signIn:
                if let url = URL(string: getURL) { NSWorkspace.shared.open(url) }
            case .enter:
                do {
                    try save(coordinator, values)
                    Task { await self.coordinator.checkService(setup.id) }
                } catch {
                    statusLabel.stringValue = error.localizedDescription
                }
            case .test:
                Task { await self.coordinator.checkService(setup.id) }
            }
        }
        card.onRemove = { [weak self] in
            guard let self else { return }
            do {
                try remove(coordinator)
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        }
        return card
    }

    private func keyedStatus(_ setup: CargoServiceSetup, fieldValues: [String: String] = [:]) -> CargoServiceCardView.Status {
        let has = coordinator.hasServiceCredential(setup.id)
        let check = coordinator.serviceChecks[setup.id]
        return CargoServiceCardView.Status(
            completed: CargoServiceSetup.keyedCompleted(hasCredential: has, testPassed: check?.passed == true),
            testFailed: check?.failed == true,
            resultLine: has ? (check?.line ?? "") : "",
            canRemove: has,
            isEditable: !coordinator.isRemoteClientMode,
            fieldValues: fieldValues
        )
    }

    @objc private func retryMisses() {
        coordinator.retryMetadataMisses()
    }

    /// The Chill card. The credential and every call stay here: the card only draws the steps.
    private func makeChillCard() -> CargoServiceCardView {
        let card = CargoServiceCardView(setup: .chill)
        card.onAction = { [weak self] step, values in
            guard let self else { return }
            switch step.kind {
            case .get, .signIn:
                NSWorkspace.shared.open(URL(string: "https://chill.institute/auth/cli-token")!)
            case .enter:
                do {
                    try coordinator.saveChillToken(values["token"] ?? "")
                    Task { await self.coordinator.verifyChillConnection() }
                } catch {
                    statusLabel.stringValue = error.localizedDescription
                }
            case .test:
                Task { await self.coordinator.verifyChillConnection() }
            }
        }
        card.onRemove = { [weak self] in
            guard let self else { return }
            do {
                try coordinator.removeChillToken()
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
        }
        return card
    }

    /// Steps done: none without a token, the first two with a token that is not checked yet or failed,
    /// all three once the check passed. In client mode the resident owns the token.
    private func chillCardStatus() -> CargoServiceCardView.Status {
        let status = coordinator.chillStatus
        let connected = coordinator.isChillConnected
        let hasToken = connected || coordinator.needsChillVerification
        return CargoServiceCardView.Status(
            completed: connected ? 3 : (hasToken ? 2 : 0),
            testFailed: status.hasPrefix("Chill error"),
            resultLine: hasToken ? status : "",
            canRemove: hasToken,
            isEditable: !coordinator.isRemoteClientMode
        )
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
        if field === watchlistURLField {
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


final class LibraryPage: CargoPage, NSTextFieldDelegate, NSPathControlDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let libraryPath = NSPathControl()
    private let stagingField = SettingsForm.textField(width: 220)
    private let shelfTable = NSTableView()
    private let shelfScroll = NSScrollView()
    private var shelfScrollHeight: NSLayoutConstraint?
    private var shelfSignature = ""
    private var genreCatalog: [CargoIMDbLiteGenre] = []
    private var genreLoading = false
    private var genreLastAttempt: Date?
    private lazy var shelfControls: NSSegmentedControl = {
        let images = [NSImage.addTemplateName, NSImage.removeTemplateName].map { NSImage(named: $0) ?? NSImage() }
        let control = NSSegmentedControl(images: images, trackingMode: .momentary, target: self, action: #selector(shelfControlPressed(_:)))
        control.segmentStyle = .smallSquare
        control.setWidth(26, forSegment: 0)
        control.setWidth(26, forSegment: 1)
        control.setToolTip("Add a shelf", forSegment: 0)
        control.setToolTip("Remove the selected shelf", forSegment: 1)
        return control
    }()

    /// One row of the shelf list. Movies and TV Shows come first. They stand for the built-in folders
    /// (`shelfID == nil` on the wire), so they are not in `settings.shelves`.
    private struct ShelfRow {
        static let moviesID = "builtin:movies"
        static let showsID = "builtin:shows"
        let id: String
        let name: String
        let folder: String
        let media: CargoShelfMedia
        let genreIDs: [Int]
        let symbol: String
        var showInHome = true
        var keepTitles = false
        var sort: CargoShelfSort?
        var isBuiltIn: Bool { id.hasPrefix("builtin:") }
    }

    private var shelfRows: [ShelfRow] {
        let settings = coordinator.state.settings
        let builtIn = [
            ShelfRow(id: ShelfRow.moviesID, name: "Movies", folder: settings.moviesDirectoryName, media: .movies,
                     genreIDs: [], symbol: CargoShelf.moviesSymbol),
            ShelfRow(id: ShelfRow.showsID, name: "TV Shows", folder: settings.tvShowsDirectoryName, media: .tv,
                     genreIDs: [], symbol: CargoShelf.tvSymbol)
        ]
        return builtIn + settings.shelves.map {
            ShelfRow(id: $0.id, name: $0.name, folder: $0.folderName, media: $0.media, genreIDs: $0.genreIDs,
                     symbol: $0.displaySymbol, showInHome: $0.showsInHome, keepTitles: $0.keepsTitles, sort: $0.sort)
        }
    }

    override func build() {
        addResidentNotice()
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
        info("Your library folder. Cargo never rearranges it; it only adds into the folders below.")
        for (title, field) in [("Staging folder", stagingField)] {
            field.delegate = self
            row(title, field)
        }

        section("Shelves")
        buildShelfTable()
        let listStack = NSStackView(views: [shelfScroll, shelfControls])
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 6
        fullWidthRow(listStack)
        info("Movies and TV Shows are the built-in shelves. Add a shelf for a special-interest folder, such as Documentaries. A new file whose TMDB match has one of the shelf genres goes to that shelf. When a title fits a shelf with the Music genre and another shelf, a performance (a concert, an opera, a ballet) goes to the Music shelf and a story goes to the other one. Cargo never moves a title that is already in the library. Use Move to Shelf for that. Changing a folder name does not rename the folder on the SSD. A shelf that holds titles cannot be removed. Options: turn off Show in All and Home to keep a shelf such as Practice out of the iPhone All list and the Apple TV Home rows. Keep Titles stops watched clean-up on the shelf. The sort sets the order of the shelf in Library on every app.")

        row(nil, statusLabel)
    }

    private func buildShelfTable() {
        let columns: [(id: String, title: String, width: CGFloat)] = [
            ("symbol", "Icon", 52), ("name", "Name", 120), ("folder", "Folder", 130), ("takes", "Takes", 140),
            ("genres", "Genres", 150), ("options", "Options", 130)
        ]
        for column in columns {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.id))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 60
            shelfTable.addTableColumn(tableColumn)
        }
        shelfTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        shelfTable.rowHeight = 30
        shelfTable.intercellSpacing = NSSize(width: 12, height: 0)
        shelfTable.usesAlternatingRowBackgroundColors = true
        shelfTable.style = .inset
        shelfTable.allowsMultipleSelection = false
        shelfTable.allowsEmptySelection = true
        shelfTable.dataSource = self
        shelfTable.delegate = self
        shelfTable.setAccessibilityLabel("Shelves")
        shelfScroll.documentView = shelfTable
        shelfScroll.hasVerticalScroller = true
        shelfScroll.borderType = .bezelBorder
        shelfScroll.translatesAutoresizingMaskIntoConstraints = false
        shelfScroll.widthAnchor.constraint(
            equalToConstant: SettingsForm.labelColumnWidth + 14 + SettingsForm.contentWidth
        ).isActive = true
        let height = shelfScroll.heightAnchor.constraint(equalToConstant: 160)
        height.isActive = true
        shelfScrollHeight = height
    }

    private var selectedShelfRow: ShelfRow? {
        let rows = shelfRows
        let index = shelfTable.selectedRow
        return rows.indices.contains(index) ? rows[index] : nil
    }

    /// The list is about 5 rows tall and grows with its content, up to 9 rows.
    private func sizeShelfList(rowCount: Int) {
        let visibleRows = min(max(rowCount, 5), 9)
        shelfScrollHeight?.constant = CGFloat(visibleRows) * shelfTable.rowHeight + 28
    }

    private func refreshShelves(_ settings: CargoSettings) {
        loadGenresIfNeeded()
        let rows = shelfRows
        let remote = coordinator.isRemoteClientMode
        let held = Set(coordinator.state.libraryItems.compactMap(\.shelfID))
        let signature = rows.map {
            "\($0.id)|\($0.name)|\($0.folder)|\($0.media.rawValue)|\($0.genreIDs)|\($0.symbol)|\($0.showInHome)|\($0.keepTitles)|\($0.sort?.rawValue ?? "")"
        }.joined(separator: ";")
            + "|\(genreCatalog.count)|\(remote)"
        if signature != shelfSignature, shelfTable.editedRow < 0 || rows.count != shelfTable.numberOfRows {
            shelfSignature = signature
            let selected = selectedShelfRow?.id
            shelfTable.reloadData()
            sizeShelfList(rowCount: rows.count)
            if let selected, let index = rows.firstIndex(where: { $0.id == selected }) {
                shelfTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
        }
        shelfTable.isEnabled = !remote
        shelfControls.setEnabled(!remote, forSegment: 0)
        var canRemove = false
        var removeTip = "Remove the selected shelf"
        if let row = selectedShelfRow, !remote {
            if row.isBuiltIn {
                removeTip = "Movies and TV Shows are built in and cannot be removed."
            } else if held.contains(row.id) {
                removeTip = "\(row.name) holds titles. Move them to another shelf first."
            } else {
                canRemove = true
            }
        }
        shelfControls.setEnabled(canRemove, forSegment: 1)
        shelfControls.setToolTip(removeTip, forSegment: 1)
    }

    /// The TMDB genre names for the Genres pull-down. With no list (no TMDB key, offline), the column shows IDs.
    private func loadGenresIfNeeded() {
        guard genreCatalog.isEmpty, !genreLoading, coordinator.hasTMDBKey || coordinator.isRemoteClientMode else { return }
        if let last = genreLastAttempt, Date().timeIntervalSince(last) < 60 { return }
        genreLoading = true
        genreLastAttempt = Date()
        Task {
            let genres = (try? await coordinator.imdbLiteGenres()) ?? []
            genreLoading = false
            if !genres.isEmpty {
                genreCatalog = genres
                refresh()
            }
        }
    }

    private func genres(for media: CargoShelfMedia, keeping chosen: [Int]) -> [CargoIMDbLiteGenre] {
        genreCatalog.filter { genre in
            chosen.contains(genre.id) || genre.mediaTypes.contains { type in
                switch (media, type) {
                case (.both, _), (.movies, .movie), (.tv, .tv): true
                default: false
                }
            }
        }
    }

    /// Saves one edit to a shelf. `edit` returns false when it rejects the input. `saveShelf` holds the save rules.
    private func commitShelf(id: String, edit: (inout CargoShelf) -> Bool) {
        guard var shelf = coordinator.state.settings.shelves.first(where: { $0.id == id }) else { return }
        let original = shelf
        guard edit(&shelf) else { refresh(); return }
        guard shelf != original else { return }
        do {
            try coordinator.saveShelf(shelf)
            statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refresh()
    }

    /// The Movies and TV Shows folder names are the built-in directory settings.
    private func commitBuiltInFolder(id: String, folder: String) {
        let settings = coordinator.state.settings
        var movies = settings.moviesDirectoryName
        var shows = settings.tvShowsDirectoryName
        if id == ShelfRow.moviesID { movies = folder } else { shows = folder }
        guard movies != settings.moviesDirectoryName || shows != settings.tvShowsDirectoryName else { return }
        do {
            try coordinator.saveDirectorySettings(staging: settings.stagingDirectoryName, movies: movies, tvShows: shows)
            statusLabel.stringValue = "Saved \(Formatters.time.string(from: Date()))"
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refresh()
    }

    @objc private func shelfControlPressed(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { addShelf() } else { removeShelf() }
    }

    private func addShelf() {
        let existing = coordinator.state.settings.shelves
        var name = "New Shelf"
        var number = 2
        let taken = Set(existing.map { $0.folderName.lowercased() })
            .union([coordinator.state.settings.moviesDirectoryName.lowercased(), coordinator.state.settings.tvShowsDirectoryName.lowercased()])
        while taken.contains(name.lowercased()) { name = "New Shelf \(number)"; number += 1 }
        let id = CargoShelf.makeID(from: name, existing: existing.map(\.id))
        do {
            try coordinator.saveShelf(CargoShelf(id: id, name: name, folderName: name, media: .both, genreIDs: []))
            statusLabel.stringValue = "Added \(name)."
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refresh()
        if let index = shelfRows.firstIndex(where: { $0.id == id }) {
            shelfTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            shelfTable.scrollRowToVisible(index)
            shelfTable.editColumn(0, row: index, with: nil, select: true)
        }
    }

    private func removeShelf() {
        guard let row = selectedShelfRow, !row.isBuiltIn else { return }
        do {
            try coordinator.removeShelf(id: row.id)
            statusLabel.stringValue = "Removed \(row.name). Its folder stays on the SSD."
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refresh()
    }

    // MARK: Shelf table

    func numberOfRows(in tableView: NSTableView) -> Int { shelfRows.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshShelves(coordinator.state.settings)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        shelfCellContent(tableColumn, row: row).map(Self.centeredCell)
    }

    /// Text fields and pop-ups have different heights. Each cell centers its
    /// control on the row, so every column lines up.
    private static func centeredCell(_ content: NSView) -> NSView {
        let cell = NSTableCellView()
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        if let field = content as? NSTextField { cell.textField = field }
        return cell
    }

    private func shelfCellContent(_ tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let rows = shelfRows
        guard let column = tableColumn?.identifier, rows.indices.contains(row) else { return nil }
        let shelf = rows[row]
        let editable = !coordinator.isRemoteClientMode
        switch column.rawValue {
        case "symbol":
            if shelf.isBuiltIn {
                let image = NSImageView(image: NSImage(systemSymbolName: shelf.symbol, accessibilityDescription: shelf.name) ?? NSImage())
                image.contentTintColor = .secondaryLabelColor
                image.imageAlignment = .alignLeft
                return image
            }
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.controlSize = .regular
            popup.isBordered = false
            popup.imagePosition = .imageOnly
            var choices = CargoShelf.symbolChoices
            if !choices.contains(where: { $0.symbol == shelf.symbol }) { choices.insert((shelf.symbol, shelf.symbol), at: 0) }
            for choice in choices {
                let item = NSMenuItem(title: choice.label, action: nil, keyEquivalent: "")
                item.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: choice.label)
                item.representedObject = choice.symbol
                popup.menu?.addItem(item)
            }
            if let index = choices.firstIndex(where: { $0.symbol == shelf.symbol }) { popup.selectItem(at: index) }
            popup.isEnabled = editable
            popup.identifier = NSUserInterfaceItemIdentifier(shelf.id)
            popup.toolTip = "Icon"
            popup.setAccessibilityLabel("Icon for \(shelf.name)")
            popup.target = self
            popup.action = #selector(symbolChanged(_:))
            return popup
        case "name", "folder":
            let isName = column.rawValue == "name"
            let field = textCell(column)
            field.stringValue = isName ? shelf.name : shelf.folder
            field.isEditable = editable && !(isName && shelf.isBuiltIn)
            field.textColor = field.isEditable ? .labelColor : .secondaryLabelColor
            return field
        case "takes":
            if shelf.isBuiltIn { return staticCell(column, shelf.media.displayName) }
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.controlSize = .regular
            popup.font = .systemFont(ofSize: NSFont.systemFontSize)
            popup.isBordered = false
            for choice in CargoShelfMedia.allCases {
                popup.addItem(withTitle: choice.displayName)
                popup.lastItem?.representedObject = choice.rawValue
            }
            if let index = CargoShelfMedia.allCases.firstIndex(of: shelf.media) { popup.selectItem(at: index) }
            popup.isEnabled = editable
            popup.identifier = NSUserInterfaceItemIdentifier(shelf.id)
            popup.target = self
            popup.action = #selector(takesChanged(_:))
            return popup
        case "options":
            if shelf.isBuiltIn { return staticCell(column, "Shown, cleaned up") }
            return optionsPopup(for: shelf, editable: editable)
        default:
            if shelf.isBuiltIn { return staticCell(column, "Everything else") }
            if genreCatalog.isEmpty {
                let field = textCell(column)
                field.stringValue = shelf.genreIDs.map(String.init).joined(separator: ", ")
                field.placeholderString = "TMDB IDs"
                field.isEditable = editable
                field.textColor = .labelColor
                return field
            }
            let popup = NSPopUpButton(frame: .zero, pullsDown: true)
            popup.controlSize = .regular
            popup.font = .systemFont(ofSize: NSFont.systemFontSize)
            popup.isBordered = false
            let names = shelf.genreIDs.map { id in genreCatalog.first { $0.id == id }?.name ?? String(id) }
            popup.addItem(withTitle: names.isEmpty ? "None" : names.joined(separator: ", "))
            for genre in genres(for: shelf.media, keeping: shelf.genreIDs) {
                let item = NSMenuItem(title: genre.name, action: #selector(genreToggled(_:)), keyEquivalent: "")
                item.target = self
                item.tag = genre.id
                item.state = shelf.genreIDs.contains(genre.id) ? .on : .off
                item.representedObject = shelf.id
                popup.menu?.addItem(item)
            }
            popup.isEnabled = editable
            popup.toolTip = names.joined(separator: ", ")
            return popup
        }
    }

    private func textCell(_ column: NSUserInterfaceItemIdentifier) -> NSTextField {
        let field = NSTextField()
        field.identifier = column
        field.isBordered = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.delegate = self
        return field
    }

    private func staticCell(_ column: NSUserInterfaceItemIdentifier, _ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.identifier = column
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    /// One pull-down per shelf: Show in All and Home, Keep Titles, and the shelf's sort in Library.
    private func optionsPopup(for shelf: ShelfRow, editable: Bool) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: true)
        popup.controlSize = .regular
        popup.font = .systemFont(ofSize: NSFont.systemFontSize)
        popup.isBordered = false
        var summary: [String] = []
        if !shelf.showInHome { summary.append("Not in Home") }
        if shelf.keepTitles { summary.append("Kept") }
        if let sort = shelf.sort { summary.append(sort.label) }
        popup.addItem(withTitle: summary.isEmpty ? "Default" : summary.joined(separator: ", "))
        func add(_ title: String, tag: Int, on: Bool) {
            let item = NSMenuItem(title: title, action: #selector(shelfOptionPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = on ? .on : .off
            item.representedObject = shelf.id
            popup.menu?.addItem(item)
        }
        add("Show in All and Home", tag: Self.optionHomeTag, on: shelf.showInHome)
        add("Keep Titles (No Watched Clean-up)", tag: Self.optionKeepTag, on: shelf.keepTitles)
        popup.menu?.addItem(.separator())
        popup.menu?.addItem(NSMenuItem.sectionHeader(title: "Sort in Library"))
        add("Library Default", tag: Self.optionSortTag, on: shelf.sort == nil)
        for (index, sort) in CargoShelfSort.allCases.enumerated() {
            add(sort.label, tag: Self.optionSortTag + 1 + index, on: shelf.sort == sort)
        }
        popup.isEnabled = editable
        popup.toolTip = "Show in All and Home, Keep Titles and the sort of \(shelf.name)"
        popup.setAccessibilityLabel("Options for \(shelf.name)")
        return popup
    }

    private static let optionHomeTag = 1
    private static let optionKeepTag = 2
    private static let optionSortTag = 10

    @objc private func shelfOptionPicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        commitShelf(id: id) { shelf in
            switch sender.tag {
            case Self.optionHomeTag: shelf.showInHome = !shelf.showsInHome
            case Self.optionKeepTag: shelf.keepTitles = !shelf.keepsTitles
            case Self.optionSortTag: shelf.sort = nil
            default:
                let index = sender.tag - Self.optionSortTag - 1
                guard CargoShelfSort.allCases.indices.contains(index) else { return false }
                shelf.sort = CargoShelfSort.allCases[index]
            }
            return true
        }
    }

    @objc private func takesChanged(_ sender: NSPopUpButton) {
        guard let id = sender.identifier?.rawValue,
              let raw = sender.selectedItem?.representedObject as? String, let media = CargoShelfMedia(rawValue: raw) else { return }
        commitShelf(id: id) { $0.media = media; return true }
    }

    @objc private func symbolChanged(_ sender: NSPopUpButton) {
        guard let id = sender.identifier?.rawValue, let symbol = sender.selectedItem?.representedObject as? String else { return }
        commitShelf(id: id) { $0.symbol = symbol; return true }
    }

    @objc private func genreToggled(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        commitShelf(id: id) { shelf in
            if let index = shelf.genreIDs.firstIndex(of: sender.tag) {
                shelf.genreIDs.remove(at: index)
            } else {
                shelf.genreIDs.append(sender.tag)
            }
            return true
        }
    }

    /// Commits an inline edit of the Name, Folder or ID-fallback Genres cell.
    private func commitShelfCell(_ field: NSTextField) {
        let rowIndex = shelfTable.row(for: field)
        let rows = shelfRows
        guard rows.indices.contains(rowIndex), let column = field.identifier?.rawValue else { return }
        let shelf = rows[rowIndex]
        let value = field.stringValue
        if shelf.isBuiltIn {
            if column == "folder" { commitBuiltInFolder(id: shelf.id, folder: value) }
            return
        }
        commitShelf(id: shelf.id) { edited in
            switch column {
            case "name": edited.name = value
            case "folder": edited.folderName = value
            default:
                let genres = value.split(whereSeparator: { $0 == "," || $0 == " " }).map { Int($0) }
                guard !genres.contains(nil) else {
                    statusLabel.stringValue = "Genre IDs are numbers, such as 99."
                    return false
                }
                edited.genreIDs = genres.compactMap { $0 }
            }
            return true
        }
    }

    override func refresh() {
        let settings = coordinator.state.settings
        libraryPath.url = settings.libraryRootPath.map { URL(fileURLWithPath: $0) }
        for (field, value) in [(stagingField, settings.stagingDirectoryName)]
        where !isEditing(field) {
            field.stringValue = value
        }
        refreshShelves(settings)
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
        if field.superview === shelfTable || shelfTable.row(for: field) >= 0 {
            commitShelfCell(field)
        } else {
            commitDirectoryNames()
        }
    }

    private func commitDirectoryNames() {
        let settings = coordinator.state.settings
        guard stagingField.stringValue != settings.stagingDirectoryName else { return }
        do {
            try coordinator.saveDirectorySettings(
                staging: stagingField.stringValue,
                movies: settings.moviesDirectoryName,
                tvShows: settings.tvShowsDirectoryName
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
final class PlaybackPage: CargoPage {
    private let ffmpegLabel = SettingsForm.caption("")
    private let ffprobeLabel = SettingsForm.caption("")
    private let languagePopup = SettingsForm.popup()

    override func build() {
        addResidentNotice()
        section("Conversion tools")
        row("FFmpeg", ffmpegLabel)
        row("FFprobe", ffprobeLabel)
        note("Cargo finds these tools on its own. They convert formats such as MKV for iPhone playback and Theater. Install them with brew install ffmpeg.")

        section("Skip Intro")
        info("Cargo asks TheIntroDB.org and IntroDB.app for intro, recap, credits and preview times when a movie or episode starts, and keeps each answer 30 days. Chapters named Intro or Credits in the file win. The Mac has no player. Skip Intro and Skip Credits (Off, Button or Auto) are set in Settings on each iPhone and Apple TV. Check one title with cargoctl markers.")

        section("Subtitles")
        for language in SubtitleLanguage.common {
            languagePopup.addItem(withTitle: language.name)
            languagePopup.lastItem?.representedObject = language.code
        }
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)
        row("Language", languagePopup)
        info("Cargo saves Put.io's subtitle for a file when there is one, else asks OpenSubtitles. The OpenSubtitles account is in Accounts and sources.")
    }

    @objc private func languageChanged() {
        guard let code = languagePopup.selectedItem?.representedObject as? String else { return }
        save { $0.subtitleLanguage = code }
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
    }
}

// MARK: - Automation

final class AutomationPage: CargoPage, NSTextFieldDelegate {
    private var checkboxes: [(NSButton, WritableKeyPath<CargoSettings, Bool>)] = []
    private let cleanupDaysField = SettingsForm.textField(placeholder: "30", width: 70)
    private let resolutionPopup = SettingsForm.popup()
    private let sizeCapField = SettingsForm.textField(placeholder: "None", width: 70)
    private let bannedGroupsField = SettingsForm.textField(placeholder: "Group, group", width: 220)
    private var qualityChecks: [(NSButton, WritableKeyPath<CargoHardwareQualityProfile, Bool>)] = []

    override func build() {
        addResidentNotice()
        useAvailableSettingsWidth()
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
            let control = checkbox(title, isOn: coordinator.state.settings[keyPath: keyPath]) { [weak self] value in
                self?.save { $0[keyPath: keyPath] = value }
            }
            checkboxes.append((control, keyPath))
        }
        info("Put.io deletion happens only after a verified local copy and skips the trash. Extracted archives are removed the same way. Inbox cleanup removes non-media sidecars only when a nested folder has no media or subfolders left.")

        section("Library clean-up")
        let cleanup = checkbox("Move watched titles to the Trash", isOn: coordinator.state.settings.libraryCleanup.enabled) { [weak self] value in
            self?.save { $0.libraryCleanup.enabled = value }
        }
        checkboxes.append((cleanup, \.libraryCleanup.enabled))
        cleanupDaysField.delegate = self
        row("Wait (days)", cleanupDaysField)
        info("A title is done when everyone who started it has watched it to the end. A series is done when each of them has watched every episode on the SSD. After the wait, Cargo moves the title to the Trash. A Theater link still protects it, and Keep Forever in the title menu stops it. Cargo does nothing while the SSD is offline.")

        section("Quality profile")
        for resolution in CargoHardwareQualityProfile.resolutions {
            resolutionPopup.addItem(withTitle: resolution)
        }
        resolutionPopup.target = self
        resolutionPopup.action = #selector(resolutionChanged)
        row("Preferred resolution", resolutionPopup)
        let preferences: [(String, WritableKeyPath<CargoHardwareQualityProfile, Bool>)] = [
            ("Prefer Dolby Vision", \.preferDolbyVision),
            ("Prefer HDR10", \.preferHDR10),
            ("Prefer Atmos", \.preferAtmos),
            ("Prefer original audio", \.preferOriginalAudio)
        ]
        for (title, keyPath) in preferences {
            let control = checkbox(title, isOn: coordinator.state.settings.hardwareQualityProfile[keyPath: keyPath]) { [weak self] value in
                self?.save { $0.hardwareQualityProfile[keyPath: keyPath] = value }
            }
            qualityChecks.append((control, keyPath))
        }
        sizeCapField.delegate = self
        row("Size cap (MB per minute)", sizeCapField)
        bannedGroupsField.delegate = self
        row("Banned release groups", bannedGroupsField)
        info("The profile ranks releases in every search and decides which Library movies show under Show Only, Better Version. Cargo never replaces a file by itself: Find Better Release in the More menu of a movie lists only releases that beat your file, and an Inbox file that beats it offers Replace.")

        section("Notifications")
        let notifications = checkbox("Send notifications", isOn: coordinator.state.settings.notificationsEnabled) { [weak self] value in
            self?.save { $0.notificationsEnabled = value }
        }
        checkboxes.append((notifications, \.notificationsEnabled))
        row(nil, statusLabel)
    }

    @objc private func resolutionChanged() {
        guard let resolution = resolutionPopup.titleOfSelectedItem else { return }
        save { $0.hardwareQualityProfile.preferredResolution = resolution }
    }

    override func refresh() {
        let settings = coordinator.state.settings
        for (control, keyPath) in checkboxes {
            control.state = settings[keyPath: keyPath] ? .on : .off
        }
        if !isEditing(cleanupDaysField) { cleanupDaysField.stringValue = String(settings.libraryCleanup.waitDays) }
        let profile = settings.hardwareQualityProfile
        for (control, keyPath) in qualityChecks {
            control.state = profile[keyPath: keyPath] ? .on : .off
        }
        resolutionPopup.selectItem(withTitle: profile.preferredResolution)
        if !isEditing(sizeCapField) { sizeCapField.stringValue = profile.maxMegabytesPerMinute.map { String(Int($0.rounded())) } ?? "" }
        if !isEditing(bannedGroupsField) { bannedGroupsField.stringValue = profile.bannedReleaseGroups.joined(separator: ", ") }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        switch notification.object as? NSTextField {
        case cleanupDaysField:
            let value = Int(cleanupDaysField.stringValue.trimmingCharacters(in: .whitespaces)) ?? CargoCleanupSettings.defaultWaitDays
            save { $0.libraryCleanup.waitDays = CargoCleanupSettings.clamped(value) }
        case sizeCapField:
            let cap = Double(sizeCapField.stringValue.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
            save { $0.hardwareQualityProfile.maxMegabytesPerMinute = cap }
        case bannedGroupsField:
            let groups = CargoHardwareQualityProfile.groups(from: bannedGroupsField.stringValue)
            save { $0.hardwareQualityProfile.bannedReleaseGroups = groups }
        default:
            return
        }
        refresh()
    }
}

// MARK: - Theater

final class TheaterSettingsPage: CargoPage, NSTextFieldDelegate {
    private var enabledCheckbox: NSButton?
    private var bindAllCheckbox: NSButton?
    private var funnelCheckbox: NSButton?
    private var allowDownloadCheckbox: NSButton?
    private let portField = SettingsForm.textField(placeholder: "39818", width: 90)
    private let customURLField: NSTextField = {
        let field = NSTextField()
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "https://watch.example.com (optional)"
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }()
    private let expiryField = SettingsForm.textField(placeholder: "30", width: 70)
    private let maxViewsField = SettingsForm.textField(placeholder: "10", width: 70)
    private let maxViewersField = SettingsForm.textField(placeholder: "5", width: 70)
    private let exposureLabel = SettingsForm.caption("")
    private let ffmpegLabel = SettingsForm.caption("")
    private lazy var enableFunnelButton = SettingsForm.button("Enable Funnel", target: self, action: #selector(enableFunnel))
    private lazy var disableFunnelButton = SettingsForm.button("Disable Funnel", target: self, action: #selector(disableFunnel))
    private lazy var refreshStatusButton = SettingsForm.button("Check", target: self, action: #selector(refreshExposure))

    override func build() {
        useAvailableSettingsWidth()
        section("Theater Server")
        enabledCheckbox = checkbox("Run isolated Theater streaming server", isOn: coordinator.state.settings.theaterEnabled) { [weak self] value in
            self?.save { $0.theaterEnabled = value }
        }
        portField.delegate = self
        row("Port", portField)
        bindAllCheckbox = checkbox("Listen on all network interfaces (LAN)", isOn: coordinator.state.settings.theaterBindAllInterfaces) { [weak self] value in
            self?.save { $0.theaterBindAllInterfaces = value }
        }
        info("Theater runs on its own HTTP port separate from Cargo's Control API (39817). Keep LAN off when using Tailscale Funnel or a local reverse proxy.")

        section("Public Links")
        funnelCheckbox = checkbox("Use Tailscale Funnel HTTPS when no custom URL is set", isOn: coordinator.state.settings.theaterUseTailscaleFunnel) { [weak self] value in
            self?.save { $0.theaterUseTailscaleFunnel = value }
            Task { @MainActor [weak self] in await self?.coordinator.refreshTheaterExposureStatus() }
        }
        row("Tailscale Funnel", [enableFunnelButton, disableFunnelButton, refreshStatusButton])
        customURLField.delegate = self
        row("Custom public URL", customURLField)
        row("Active endpoint", exposureLabel)
        info("Tailscale Funnel exposes only /watch on port 443 without exposing Cargo's Control API. Set a custom URL if you front Theater with Caddy, Nginx, or Cloudflare Tunnel.")

        section("Defaults for New Links")
        expiryField.delegate = self
        maxViewsField.delegate = self
        maxViewersField.delegate = self
        row("Expire after (days)", expiryField)
        row("Max full views", maxViewsField)
        row("Max unique viewers", maxViewersField)
        allowDownloadCheckbox = checkbox("Allow viewer to download file and subtitles", isOn: coordinator.state.settings.theaterDefaultAllowDownload) { [weak self] value in
            self?.save { $0.theaterDefaultAllowDownload = value }
        }
        info("Use 0 for unlimited days, views, or viewers. Full views count once playback reaches 80%. Viewer caps store only a per-share salted hash, never raw IP addresses.")

        section("Streaming Engine")
        row("ffmpeg", ffmpegLabel)
        row(nil, statusLabel)

        Task { @MainActor [weak self] in
            await self?.coordinator.refreshTheaterExposureStatus()
        }
    }

    override func refresh() {
        let settings = coordinator.state.settings
        enabledCheckbox?.state = settings.theaterEnabled ? .on : .off
        bindAllCheckbox?.state = settings.theaterBindAllInterfaces ? .on : .off
        funnelCheckbox?.state = settings.theaterUseTailscaleFunnel ? .on : .off
        allowDownloadCheckbox?.state = settings.theaterDefaultAllowDownload ? .on : .off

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
            guard let port = try? CargoSettingKey.theaterPort(portField.stringValue) else {
                statusLabel.stringValue = TheaterError.invalidPort.localizedDescription
                refresh()
                return
            }
            save { $0.theaterPort = port }
        } else if field === customURLField {
            guard let trimmed = try? CargoSettingKey.theaterPublicURL(customURLField.stringValue) else {
                statusLabel.stringValue = TheaterError.invalidBaseURL.localizedDescription
                refresh()
                return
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

/// Settings > Extensions (ADR 0004, #398): the cargo.ext.v1 extensions on this Mac. Add reads the manifest
/// first and saves nothing when it fails. The URL stays on this Mac and the token goes to the Keychain.
/// The page lists the same summaries that clients get, so it shows no URL and no token.
final class ExtensionsPage: CargoPage {
    private let urlField = SettingsForm.textField(placeholder: "http://127.0.0.1:41200", width: 260)
    private let tokenField: NSSecureTextField = {
        let field = NSSecureTextField()
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "Optional"
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        return field
    }()
    private var allowRemoteCheckbox: NSButton?
    private lazy var addButton = SettingsForm.button("Add", target: self, action: #selector(addExtension))
    private lazy var refreshAllButton = SettingsForm.button("Check All", target: self, action: #selector(refreshAll))
    private let listStack: NSStackView = {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        return stack
    }()
    private var listSignature = ""
    private var allowRemote = false

    override func build() {
        useAvailableSettingsWidth()
        section("Extensions")
        row(nil, listStack)
        row(nil, refreshAllButton)
        info("An extension is a small service on this Mac that adds Discover catalogs, title actions and jobs. Cargo asks it for its manifest and hides all extension screens when there is none.")

        section("Add an Extension")
        row("Address", urlField)
        row("Token", tokenField)
        allowRemoteCheckbox = checkbox("Allow an address on another computer", isOn: false) { [weak self] value in
            self?.allowRemote = value
        }
        row(nil, addButton)
        info("The address stays on this Mac. The token goes to the Keychain. iPhone and Apple TV never see either. A Mac that connects to another Cargo only lists that Cargo's extensions.")
        row(nil, statusLabel)
    }

    override func refresh() {
        // A Mac client lists the resident's extensions and changes nothing: they are the resident's setting.
        let isClient = coordinator.isRemoteClientMode
        addButton.isEnabled = !isClient
        urlField.isEnabled = !isClient
        tokenField.isEnabled = !isClient
        allowRemoteCheckbox?.isEnabled = !isClient
        let summaries = coordinator.dashboardExtensions
        let lines = summaries.map(Self.lines(for:))
        // The resident draws a setup card per extension that declares setup. A client Mac shows the status line only.
        let cards = Dictionary(uniqueKeysWithValues: summaries.compactMap { summary in
            isClient ? nil : coordinator.extensionRegistry.setupCard(for: summary.id).map { (summary.id, $0) }
        })
        let signature = "\(isClient)|" + zip(summaries, lines).map {
            "\($0.id)|\($1.joined(separator: "|"))|\(cards[$0.id].map { String(describing: $0) } ?? "")"
        }.joined(separator: "\n")
        guard signature != listSignature || listStack.arrangedSubviews.isEmpty else { return }
        listSignature = signature
        for view in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        refreshAllButton.isEnabled = !summaries.isEmpty && !isClient
        if summaries.isEmpty {
            listStack.addArrangedSubview(SettingsForm.caption("No extensions"))
            return
        }
        for (summary, text) in zip(summaries, lines) {
            let check = SettingsForm.button("Check", target: self, action: #selector(refreshOne(_:)))
            check.identifier = NSUserInterfaceItemIdentifier(summary.id)
            let remove = SettingsForm.button("Remove…", target: self, action: #selector(removeExtension(_:)))
            remove.identifier = NSUserInterfaceItemIdentifier(summary.id)
            let details = NSStackView(views: text.dropFirst().map { SettingsForm.caption($0) })
            details.orientation = .vertical
            details.alignment = .leading
            details.spacing = 2
            let name = SettingsForm.label(text[0])
            let column = NSStackView(views: [name, details])
            if let state = cards[summary.id] {
                column.addArrangedSubview(makeSetupCard(extensionID: summary.id, state: state))
            }
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 2
            listStack.addArrangedSubview(NSStackView(views: isClient ? [column] : [column, check, remove]))
        }
    }

    /// The setup card of one extension (ADR 0005). The extension keeps every value. Cargo sends a value
    /// once, keeps none, and the card clears a secret field after Save.
    private func makeSetupCard(extensionID: String, state: CargoExtensionRegistry.SetupCardState) -> CargoServiceCardView {
        let card = CargoServiceCardView(setup: state.setup.toServiceSetup(id: extensionID, name: state.name))
        card.update(CargoServiceCardView.Status(
            completed: min(state.completedSteps, state.setup.steps.count),
            testFailed: state.testFailed,
            resultLine: state.resultLine,
            canRemove: false,
            isEditable: true,
            fieldValues: state.fieldValues
        ))
        let urls = Dictionary(uniqueKeysWithValues: state.setup.steps.compactMap { step in
            step.url.map { (step.id, $0) }
        })
        card.onAction = { [weak self] step, values in
            guard let self else { return }
            switch step.kind {
            case .get, .signIn:
                if let raw = urls[step.id], let url = URL(string: raw), url.scheme == "https" {
                    NSWorkspace.shared.open(url)
                }
            case .enter:
                run { try await self.coordinator.extensionRegistry.configureSetup(
                    extensionID: extensionID, stepID: step.id, values: values
                ) }
            case .test:
                run { try await self.coordinator.extensionRegistry.testSetup(extensionID: extensionID) }
            }
        }
        return card
    }

    private func run<T>(_ work: @escaping @MainActor () async throws -> T) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await work()
                statusLabel.stringValue = ""
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
            refresh()
        }
    }

    /// The name line, then the state line, then what the extension offers.
    private static func lines(for summary: CargoRemoteExtensionSummary) -> [String] {
        let name = [summary.name, summary.version].compactMap { $0 }.joined(separator: " ")
        let state: String
        if !summary.enabled {
            state = "Off"
        } else if summary.online {
            state = "Online"
        } else {
            state = "Not answering" + (summary.lastError.map { ": \($0)" } ?? "")
        }
        var offers: [String] = []
        if !summary.catalogs.isEmpty {
            offers.append("Catalogs: " + summary.catalogs.map(\.name).joined(separator: ", "))
        }
        if !summary.titleActions.isEmpty {
            offers.append("Title actions: " + summary.titleActions.map(\.label).joined(separator: ", "))
        }
        if summary.supportsJobs { offers.append("Jobs") }
        if let setup = summary.setupStatus {
            offers.append("Setup: \(setup.label.text) (\(setup.completedSteps)/\(setup.totalSteps))")
        }
        return [name, state] + offers
    }

    @objc private func addExtension() {
        let url = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            statusLabel.stringValue = "Enter the address of the extension."
            return
        }
        let token = tokenField.stringValue
        let allowRemote = allowRemote
        addButton.isEnabled = false
        statusLabel.stringValue = "Reading the manifest…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { addButton.isEnabled = true }
            do {
                let summary = try await coordinator.extensionRegistry.register(
                    urlString: url, token: token.isEmpty ? nil : token, allowNonLoopback: allowRemote
                )
                urlField.stringValue = ""
                tokenField.stringValue = ""
                statusLabel.stringValue = "Added \(summary.name)"
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
            refresh()
        }
    }

    @objc private func refreshAll() {
        refresh(id: nil)
    }

    @objc private func refreshOne(_ sender: NSButton) {
        refresh(id: sender.identifier?.rawValue)
    }

    private func refresh(id: String?) {
        statusLabel.stringValue = "Checking…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let summaries = try await coordinator.extensionRegistry.refresh(id: id)
                let online = summaries.filter(\.online).count
                statusLabel.stringValue = "\(online) of \(summaries.count) answering"
            } catch {
                statusLabel.stringValue = error.localizedDescription
            }
            refresh()
        }
    }

    /// Remove keeps a dialog, like Revoke Device: the token leaves the Keychain and Undo cannot bring it back.
    @objc private func removeExtension(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let summary = coordinator.extensionRegistry.summaries().first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Remove \(summary.name)?"
        alert.informativeText = "Its catalogs, title actions and jobs leave Cargo. Files it already put in the Inbox stay."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            _ = try coordinator.extensionRegistry.remove(id: id)
            statusLabel.stringValue = "Removed \(summary.name)"
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refresh()
    }
}

extension SettingsForm {
    /// A control that spans the label and content columns, for a list that
    /// needs the full width of the page. It has no label on the left.
    func fullWidthRow(_ view: NSView) {
        grid.addRow(with: [view, NSGridCell.emptyContentView])
        let row = grid.row(at: grid.numberOfRows - 1)
        row.mergeCells(in: NSRange(location: 0, length: 2))
        row.cell(at: 0).xPlacement = .leading
    }
}
