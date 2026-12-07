import CargoRemoteKit
import AppKit
import UniformTypeIdentifiers

/// Dedicated Theater management page: create expiring screening links for any
/// local media file, copy links, inspect minimal view/download counts, and revoke.
final class TheaterPageViewController: PageViewController {
    private enum Filter: Int {
        case all, active, ended
    }

    private var filter = Filter.all

    private lazy var filterControl: NSSegmentedControl = {
        let control = modernFilterSegments(labels: ["All", "Active", "Ended"], action: #selector(filterChanged(_:)))
        control.selectedSegment = filter.rawValue
        return control
    }()

    private lazy var shareFileButton = barButton("Share File or Folder…", action: #selector(shareLocalFile))
    private lazy var funnelButton = barButton("Refresh Link Status", action: #selector(toggleOrRefreshFunnel))

    override var subtitle: String {
        if coordinator.isRemoteClientMode {
            let remoteShares = coordinator.remoteClientSession.snapshot?.theaterShares ?? []
            let activeCount = remoteShares.filter { $0.status == .active }.count
            return activeCount > 0 ? "\(activeCount) active · Resident" : "Resident"
        }
        let shares = coordinator.state.theaterShares
        let activeCount = shares.filter { share in
            let exists = coordinator.resolveFileURL(for: share).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            return share.status(fileExists: exists) == .active
        }.count
        var parts: [String] = []
        if activeCount > 0 {
            parts.append("\(activeCount) active")
        }
        if let exposure = coordinator.theaterExposureStatus {
            switch exposure.mode {
            case .customDomain:
                parts.append(exposure.baseURL)
            case .tailscaleFunnel:
                parts.append("Tailscale Funnel HTTPS")
            case .localOnly:
                parts.append("Local only")
            }
        }
        return parts.joined(separator: " · ")
    }

    override var emptyState: EmptyState {
        if coordinator.isRemoteClientMode {
            return EmptyState(
                symbol: "popcorn",
                title: "No Theater links on resident",
                detail: "Open Library and choose Share in Theater… on any movie or series to create a private streaming link on the resident Mac."
            )
        }
        return EmptyState(
            symbol: "popcorn",
            title: "No Theater links yet",
            detail: "Share a movie, whole series, or episode from Library, or click Share File or Folder… to share any video or series folder on this Mac."
        )
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        Task { @MainActor [weak self] in
            await self?.coordinator.refreshTheaterExposureStatus()
        }
    }

    override func leadingAccessoryView() -> NSView? { filterControl }

    override func accessoryView() -> NSView? {
        let stack = NSStackView(views: [funnelButton, shareFileButton])
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }

    override func refreshAccessories() {
        shareFileButton.isEnabled = !coordinator.isRemoteClientMode
        guard !coordinator.isRemoteClientMode else {
            funnelButton.isHidden = true
            return
        }
        funnelButton.isHidden = false
        if let exposure = coordinator.theaterExposureStatus {
            switch exposure.mode {
            case .customDomain:
                funnelButton.title = "Custom URL"
                funnelButton.toolTip = exposure.detail
            case .tailscaleFunnel:
                funnelButton.title = "Funnel Active"
                funnelButton.toolTip = exposure.detail
            case .localOnly:
                funnelButton.title = exposure.tailscaleDNSName != nil ? "Enable Funnel" : "Local Only"
                funnelButton.toolTip = exposure.detail
            }
        } else {
            funnelButton.title = "Check Funnel"
        }
    }

    override func listActions() -> [RowAction] {
        [
            RowAction(title: "Share File or Folder…", isEnabled: !coordinator.isRemoteClientMode) { [weak self] in
                self?.shareLocalFile()
            },
            RowAction(title: "Refresh Exposure Status", isEnabled: !coordinator.isRemoteClientMode) { [weak self] in
                guard let self else { return }
                Task { await self.coordinator.refreshTheaterExposureStatus() }
            }
        ]
    }

    @objc private func filterChanged(_ sender: NSSegmentedControl) {
        filter = Filter(rawValue: sender.selectedSegment) ?? .all
        reload()
    }

    @objc private func shareLocalFile() {
        guard !coordinator.isRemoteClientMode else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Media"
        panel.message = "Select a video file or a folder/series of videos to share in Theater."
        guard panel.runModal() == .OK, let targetURL = panel.url else { return }

        var isDir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir)
        let defaultTitle = isDir.boolValue
            ? targetURL.lastPathComponent
            : targetURL.deletingPathExtension().lastPathComponent
        guard let result = TheaterSharePrompt.present(
            defaultTitle: defaultTitle,
            defaults: coordinator.state.settings.defaultTheaterOptions
        ) else { return }

        do {
            let share = try coordinator.createTheaterShare(
                fileURL: targetURL,
                title: result.title,
                options: result.options
            )
            let urlString = coordinator.theaterURLString(for: share)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urlString, forType: .string)
            TheaterSharePrompt.showLinkCreatedAlert(
                title: share.title,
                urlString: urlString,
                exposure: coordinator.theaterExposureStatus
            )
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func toggleOrRefreshFunnel() {
        guard !coordinator.isRemoteClientMode else { return }
        if let exposure = coordinator.theaterExposureStatus,
           exposure.mode == .localOnly,
           exposure.tailscaleDNSName != nil {
            run { [weak self] in
                guard let self else { return }
                let updated = try await self.coordinator.enableTheaterFunnel()
                let alert = NSAlert()
                alert.messageText = "Tailscale Funnel enabled"
                alert.informativeText = updated.detail
                alert.runModal()
            }
            return
        }
        Task { @MainActor [weak self] in
            await self?.coordinator.refreshTheaterExposureStatus()
        }
    }

    override func sections() -> [ListSection] {
        let now = Date()
        if coordinator.isRemoteClientMode {
            let remoteShares = (coordinator.remoteClientSession.snapshot?.theaterShares ?? [])
                .filter { !coordinator.undoQueue.hides(.theaterRecord($0.token)) }
                .sorted { $0.createdAt > $1.createdAt }
            let filtered = remoteShares.filter { share in
                switch filter {
                case .all: return true
                case .active: return share.status == .active
                case .ended: return share.status != .active
                }
            }
            return [ListSection(rows: filtered.map { remoteRow(for: $0, now: now) })]
        }

        let shares = coordinator.state.theaterShares
            .filter { !coordinator.undoQueue.hides(.theaterRecord($0.token)) }
            .sorted { $0.createdAt > $1.createdAt }

        let filtered = shares.filter { share in
            let exists = coordinator.resolveFileURL(for: share).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            let status = share.status(at: now, fileExists: exists)
            switch filter {
            case .all: return true
            case .active: return status == .active
            case .ended: return status != .active
            }
        }
        return [ListSection(rows: filtered.map { row(for: $0, now: now) })]
    }

    private func remoteRow(for share: CargoRemoteTheaterShare, now: Date) -> ListRow {
        var stats: [String] = []
        if let maxViews = share.maxFullViews {
            stats.append("\(share.fullViews)/\(maxViews) full views")
        } else {
            stats.append("\(share.fullViews) full view\(share.fullViews == 1 ? "" : "s")")
        }
        if let maxUnique = share.maxUniqueViewers {
            stats.append("\(share.uniqueViewerCount)/\(maxUnique) viewers")
        } else if share.uniqueViewerCount > 0 {
            stats.append("\(share.uniqueViewerCount) viewer\(share.uniqueViewerCount == 1 ? "" : "s")")
        }
        stats.append(share.allowDownload ? "\(share.downloads) download\(share.downloads == 1 ? "" : "s")" : "Stream only")
        if share.blockedViewerAttempts > 0 {
            stats.append("\(share.blockedViewerAttempts) blocked")
        }

        let expiryLine: String
        if let expiresAt = share.expiresAt {
            if now >= expiresAt {
                expiryLine = "Expired \(Formatters.dateTime.string(from: expiresAt))"
            } else {
                let days = max(1, Int(ceil(expiresAt.timeIntervalSince(now) / 86_400)))
                expiryLine = days == 1 ? "Expires in 1 day" : "Expires in \(days) days"
            }
        } else {
            expiryLine = "No time expiry"
        }

        var details = [share.shareURL, ([expiryLine] + stats).joined(separator: " · ")]
        if let subtitle = share.subtitle, !subtitle.isEmpty {
            details.insert(subtitle, at: 0)
        }

        let badge: StatusBadge = switch share.status {
        case .active: .success("Active")
        case .expired: .neutral("Expired")
        case .viewLimitReached: .warning("Views used")
        case .revoked: .failure("Revoked")
        case .fileMissing: .failure("File missing")
        }

        let copyLink = RowAction(title: "Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(share.shareURL, forType: .string)
        }
        let openInBrowser = RowAction(title: "Open in Browser", isEnabled: share.status == .active) {
            if let url = URL(string: share.shareURL) { NSWorkspace.shared.open(url) }
        }
        let toggleDownload = RowAction(title: share.allowDownload ? "Disable Download" : "Allow Download") { [weak self] in
            self?.run {
                try await self?.coordinator.executeRemoteCommand(.updateTheaterShare(
                    idOrToken: share.token,
                    expiresAfterDays: nil,
                    maxFullViews: nil,
                    maxUniqueViewers: nil,
                    allowDownload: !share.allowDownload
                ))
            }
        }
        var actions = [copyLink, openInBrowser, toggleDownload]
        if share.status == .active {
            actions.append(RowAction(
                title: "Revoke Link",
                isDestructive: true,
                isSeparatorBefore: true,
                confirmation: .init(
                    message: "Revoke Theater link for \"\(share.title)\"?",
                    detail: "Anyone opening the link will immediately see that the screening has ended.",
                    button: "Revoke Link",
                    pluralMessage: "Revoke %d Theater links?"
                )
            ) { [weak self] in
                self?.run { try await self?.coordinator.executeRemoteCommand(.revokeTheaterShare(idOrToken: share.token)) }
            })
        }
        actions.append(RowAction(title: "Delete Record", isDestructive: true, isSeparatorBefore: share.status != .active) { [weak self] in
            self?.runWithUndo(.theaterRecord(share.token)) { try await $0.executeRemoteCommand(.deleteTheaterShare(idOrToken: share.token)) }
        })

        return ListRow(
            id: share.id.uuidString,
            title: share.title,
            details: details,
            badge: badge,
            thumbnail: share.posterURL.flatMap(URL.init(string:)),
            primaryAction: copyLink,
            menuActions: actions
        )
    }

    private func row(for share: TheaterShare, now: Date) -> ListRow {
        let fileURL = coordinator.resolveFileURL(for: share)
        let fileExists = fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let status = share.status(at: now, fileExists: fileExists)
        let urlString = coordinator.theaterURLString(for: share)

        var stats: [String] = []
        if let maxViews = share.maxFullViews {
            stats.append("\(share.fullViews)/\(maxViews) full views")
        } else {
            stats.append("\(share.fullViews) full view\(share.fullViews == 1 ? "" : "s")")
        }
        if let maxUnique = share.maxUniqueViewers {
            stats.append("\(share.uniqueViewerHashes.count)/\(maxUnique) viewers")
        } else if !share.uniqueViewerHashes.isEmpty {
            stats.append("\(share.uniqueViewerHashes.count) viewer\(share.uniqueViewerHashes.count == 1 ? "" : "s")")
        }
        if share.allowDownload {
            stats.append("\(share.downloads) download\(share.downloads == 1 ? "" : "s")")
        } else {
            stats.append("Stream only")
        }
        if share.blockedViewerAttempts > 0 {
            stats.append("\(share.blockedViewerAttempts) blocked")
        }

        let expiryLine: String
        if let expiresAt = share.expiresAt {
            if now >= expiresAt {
                expiryLine = "Expired \(Formatters.dateTime.string(from: expiresAt))"
            } else {
                let days = max(1, Int(ceil(expiresAt.timeIntervalSince(now) / 86_400)))
                expiryLine = days == 1 ? "Expires in 1 day" : "Expires in \(days) days"
            }
        } else {
            expiryLine = "No time expiry"
        }

        var details = [
            urlString,
            ([expiryLine] + stats).joined(separator: " · ")
        ]
        if let subtitle = share.subtitle, !subtitle.isEmpty {
            details.insert(subtitle, at: 0)
        }

        let badge: StatusBadge = switch status {
        case .active: .success("Active")
        case .expired: .neutral("Expired")
        case .viewLimitReached: .warning("Views used")
        case .revoked: .failure("Revoked")
        case .fileMissing: .failure("File missing")
        }

        let copyLink = RowAction(title: "Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urlString, forType: .string)
        }
        let openInBrowser = RowAction(title: "Open in Browser", isEnabled: status == .active) {
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        }
        let extend = RowAction(title: "Extend (+7 Days / +3 Views)") { [weak self] in
            self?.run { try self?.coordinator.extendTheaterShare(id: share.id, extraDays: 7, extraViews: 3) }
        }
        let toggleDownload = RowAction(title: share.allowDownload ? "Disable Download" : "Allow Download") { [weak self] in
            self?.run { try self?.coordinator.setTheaterShareAllowDownload(id: share.id, allowDownload: !share.allowDownload) }
        }
        // A file outside the Library gets no automatic TMDB guess. This is the explicit choice.
        let matchOnTMDB = RowAction(title: "Match on TMDB", isEnabled: share.libraryItemID == nil) { [weak self] in
            self?.run { _ = try await self?.coordinator.matchTheaterShareOnTMDB(idOrToken: share.id.uuidString) }
        }
        let reveal = revealAction(fileURL?.path)
        var actions = [copyLink, openInBrowser, extend, toggleDownload, matchOnTMDB, reveal]
        if status == .active {
            actions.append(RowAction(
                title: "Revoke Link",
                isDestructive: true,
                isSeparatorBefore: true,
                confirmation: .init(
                    message: "Revoke Theater link for \"\(share.title)\"?",
                    detail: "Anyone opening the link will immediately see that the screening has ended.",
                    button: "Revoke Link",
                    pluralMessage: "Revoke %d Theater links?"
                )
            ) { [weak self] in
                self?.run { try self?.coordinator.revokeTheaterShare(id: share.id) }
            })
        }
        actions.append(RowAction(
            title: "Delete Record",
            isDestructive: true,
            isSeparatorBefore: status != .active
        ) { [weak self] in
            self?.runWithUndo(.theaterRecord(share.token)) { try $0.deleteTheaterShare(id: share.id) }
        })

        return ListRow(
            id: share.id.uuidString,
            title: share.title,
            details: details,
            badge: badge,
            thumbnail: share.posterURL.flatMap(URL.init(string:)),
            primaryAction: copyLink,
            menuActions: actions
        )
    }
}

/// Reusable modal prompt to configure a new Theater link (expiry, view limit, viewer cap, download toggle).
@MainActor
enum TheaterSharePrompt {
    struct Result {
        let title: String
        let options: TheaterCreateOptions
    }

    private static let expiryChoices: [(String, Int?)] = [
        ("1 day", 1),
        ("3 days", 3),
        ("7 days", 7),
        ("14 days", 14),
        ("30 days", 30),
        ("Never", nil)
    ]

    private static let viewChoices: [(String, Int?)] = [
        ("1 full view", 1),
        ("2 full views", 2),
        ("3 full views", 3),
        ("5 full views", 5),
        ("10 full views", 10),
        ("Unlimited", nil)
    ]

    private static let viewerCapChoices: [(String, Int?)] = [
        ("2 unique viewers", 2),
        ("5 unique viewers", 5),
        ("10 unique viewers", 10),
        ("Unlimited", nil)
    ]

    static func present(defaultTitle: String, defaults: TheaterCreateOptions) -> Result? {
        let titleField = NSTextField(string: defaultTitle)
        titleField.placeholderString = "Screening title"

        let expiryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (index, choice) in expiryChoices.enumerated() {
            expiryPopup.addItem(withTitle: choice.0)
            if choice.1 == defaults.expiresAfterDays { expiryPopup.selectItem(at: index) }
        }

        let viewsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (index, choice) in viewChoices.enumerated() {
            viewsPopup.addItem(withTitle: choice.0)
            if choice.1 == defaults.maxFullViews { viewsPopup.selectItem(at: index) }
        }

        let viewersPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (index, choice) in viewerCapChoices.enumerated() {
            viewersPopup.addItem(withTitle: choice.0)
            if choice.1 == defaults.maxUniqueViewers { viewersPopup.selectItem(at: index) }
        }

        let allowDownloadCheckbox = NSButton(checkboxWithTitle: "Allow viewer to download file and subtitles", target: nil, action: nil)
        allowDownloadCheckbox.state = defaults.allowDownload ? .on : .off

        func labeledRow(_ labelText: String, control: NSView) -> NSStackView {
            let label = NSTextField(labelWithString: labelText)
            label.alignment = .right
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.widthAnchor.constraint(equalToConstant: 110).isActive = true
            control.widthAnchor.constraint(equalToConstant: 230).isActive = true
            let row = NSStackView(views: [label, control])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            return row
        }

        let stack = NSStackView(views: [
            labeledRow("Title", control: titleField),
            labeledRow("Expires after", control: expiryPopup),
            labeledRow("View limit", control: viewsPopup),
            labeledRow("Misuse cap", control: viewersPopup),
            allowDownloadCheckbox
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.frame = NSRect(x: 0, y: 0, width: 360, height: 174)

        let alert = NSAlert()
        alert.messageText = "Share in Theater"
        alert.informativeText = "Creates a private unguessable streaming link with subtitles. Raw viewer IPs are never stored."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Create & Copy Link")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = titleField
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let chosenTitle = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = TheaterCreateOptions(
            expiresAfterDays: expiryChoices[expiryPopup.indexOfSelectedItem].1,
            maxFullViews: viewChoices[viewsPopup.indexOfSelectedItem].1,
            maxUniqueViewers: viewerCapChoices[viewersPopup.indexOfSelectedItem].1,
            allowDownload: allowDownloadCheckbox.state == .on
        )
        return Result(title: chosenTitle.isEmpty ? defaultTitle : chosenTitle, options: options)
    }

    static func pickEpisode(for show: LibraryItem, files: [(season: Int, episode: Int, url: URL)]) -> (season: Int, episode: Int, url: URL)? {
        guard !files.isEmpty else { return nil }
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        for item in files {
            let label = String(format: "S%02dE%02d · %@", item.season, item.episode, item.url.lastPathComponent)
            popup.addItem(withTitle: label)
        }
        let alert = NSAlert()
        alert.messageText = "Choose an episode of \(show.displayTitle)"
        alert.informativeText = "Theater shares one file per private link."
        alert.accessoryView = popup
        alert.addButton(withTitle: "Next…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let idx = popup.indexOfSelectedItem
        guard files.indices.contains(idx) else { return nil }
        return files[idx]
    }

    static func showLinkCreatedAlert(title: String, urlString: String, exposure: TheaterExposureStatus?) {
        let alert = NSAlert()
        alert.messageText = "Theater link copied"
        var lines = [
            "Link for \"\(title)\" is on your clipboard:",
            urlString
        ]
        if let exposure, exposure.mode == .localOnly {
            lines.append("")
            lines.append("Note: \(exposure.detail) Enable Tailscale Funnel or set a custom URL in Settings → Theater to share outside your network.")
        }
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open in Browser")
        if alert.runModal() == .alertSecondButtonReturn, let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
