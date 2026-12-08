import AppKit
import CargoRemoteKit

/// Series and feeds Cargo follows. The background cycle sends each aired
/// episode of a followed series (`CargoCoordinator+EpisodeFetch`); Check Now
/// runs the same fetch at once.
final class SubscriptionsPageViewController: PageViewController {
    private var filter = CargoFollowingFilter(rawValue: UserDefaults.standard.string(forKey: "cargo.following.filter") ?? "") ?? .all {
        didSet { UserDefaults.standard.set(filter.rawValue, forKey: "cargo.following.filter") }
    }

    private lazy var filterControl: NSSegmentedControl = {
        let control = modernFilterSegments(
            labels: CargoFollowingFilter.allCases.map(\.title), action: #selector(filterChanged(_:))
        )
        control.selectedSegment = CargoFollowingFilter.allCases.firstIndex(of: filter) ?? 0
        return control
    }()

    private lazy var addSeriesButton = barButton("Add Series…", action: #selector(addSeries))
    private lazy var addFeedButton = barButton("Add Feed…", action: #selector(addFeed))
    private lazy var refreshScheduleButton = barButton("Refresh Schedule", action: #selector(refreshSchedule))
    private lazy var checkNowButton = barButton("Check Now", action: #selector(checkAllNow))

    override var emptyState: EmptyState {
        filter == .calendar && !coordinator.dashboardState.subscriptions.isEmpty
            ? EmptyState(.followingCalendar) : EmptyState(.following)
    }

    override func leadingAccessoryView() -> NSView? { filterControl }

    override func viewWillAppear() {
        super.viewWillAppear()
        Task { [weak coordinator] in
            try? await coordinator?.refreshSubscriptionSchedulesFromDashboard(onlyIfMissing: true)
        }
    }

    override func accessoryView() -> NSView? {
        let stack = NSStackView(views: [checkNowButton, refreshScheduleButton, addSeriesButton, addFeedButton])
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }

    override func listActions() -> [RowAction] {
        [
            RowAction(title: "Add Series…") { [weak self] in self?.addSeries() },
            RowAction(title: "Add Feed…") { [weak self] in self?.addFeed() }
        ]
    }

    @objc private func filterChanged(_ sender: NSSegmentedControl) {
        let cases = CargoFollowingFilter.allCases
        filter = cases.indices.contains(sender.selectedSegment) ? cases[sender.selectedSegment] : .all
        reload()
    }

    /// The sections and rows come from `CargoFollowingList` and the row presentations in CargoRemoteKit.
    override func sections() -> [ListSection] {
        let state = coordinator.dashboardState
        let subscriptions = state.subscriptions
            .filter { !coordinator.undoQueue.hides(.subscription($0.id)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let byID = Dictionary(subscriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ledger = state.episodeLedger.map(CargoRemoteEpisodeLedgerEntry.init)
        if filter == .calendar {
            return CargoFollowingCalendar.days(
                episodes: coordinator.dashboardUpcomingEpisodes,
                schedule: coordinator.dashboardSubscriptionSchedule,
                subscriptions: subscriptions.map(CargoRemoteSubscription.init)
            ).map { day in
                ListSection(title: day.title, rows: day.rows.compactMap { row in
                    byID[row.entry.subscriptionID].map { calendarRow(row, subscription: $0) }
                })
            }
        }
        return CargoFollowingList.sections(
            subscriptions: subscriptions.map(CargoRemoteSubscription.init),
            schedule: coordinator.dashboardSubscriptionSchedule,
            filter: filter
        ).map { section in
            ListSection(title: section.section.title, rows: section.rows.compactMap { row in
                guard let subscription = byID[row.id] else { return nil }
                if let entry = row.schedule { return scheduleRow(entry, subscription: subscription) }
                return self.row(for: subscription, wire: row.subscription, ledger: ledger)
            })
        }
    }

    private func scheduleRow(_ entry: CargoRemoteSubscriptionSchedule, subscription: Subscription) -> ListRow {
        let presentation = CargoScheduleRowPresentation(entry)
        let posterURL = entry.posterURL.flatMap(URL.init(string:))
        let open = seriesAction(
            title: entry.title, year: entry.year, imdbID: entry.imdbID, tmdbID: entry.tmdbID,
            posterURL: posterURL
        )
        return ListRow(
            id: "schedule-\(entry.subscriptionID.uuidString)",
            title: presentation.title,
            details: [presentation.episodeLine, presentation.airDateLine, presentation.freshness.text],
            badge: presentation.badge,
            thumbnail: posterURL,
            reservesPosterSlot: true,
            primaryAction: open,
            menuActions: [open] + menuActions(for: subscription)
        )
    }

    /// One episode of the calendar. The day is the section, so the row shows no date.
    private func calendarRow(_ row: CargoFollowingCalendarRow, subscription: Subscription) -> ListRow {
        let entry = row.entry
        let posterURL = entry.posterURL.flatMap(URL.init(string:))
        let open = seriesAction(
            title: entry.title, year: entry.year, imdbID: entry.imdbID, tmdbID: entry.tmdbID,
            posterURL: posterURL
        )
        return ListRow(
            id: "calendar-\(row.id)",
            title: row.presentation.title,
            details: [row.presentation.episodeLine],
            badge: row.presentation.badge,
            thumbnail: posterURL,
            reservesPosterSlot: true,
            primaryAction: open,
            menuActions: [open] + menuActions(for: subscription)
        )
    }

    @objc private func refreshSchedule() {
        run { try await self.coordinator.refreshSubscriptionSchedulesFromDashboard() }
    }

    /// Check Now for every followed series: new aired episodes go to Put.io at once.
    @objc private func checkAllNow() {
        run { try await self.coordinator.checkSubscriptionsFromDashboard(id: nil) }
    }

    private func row(
        for subscription: Subscription, wire: CargoRemoteSubscription, ledger: [CargoRemoteEpisodeLedgerEntry]
    ) -> ListRow {
        let presentation = CargoSubscriptionRowPresentation(wire, ledger: ledger)
        let posterURL = coordinator.posterURL(for: subscription)
        let open: RowAction?
        switch subscription.kind {
        case .series(let imdbID, let tmdbID, let name, let year):
            open = seriesAction(title: name, year: year, imdbID: imdbID, tmdbID: tmdbID, posterURL: posterURL)
        case .feed:
            open = nil
        }
        return ListRow(
            id: subscription.id.uuidString,
            title: presentation.title,
            details: [presentation.detail, presentation.checked.text, presentation.error].compactMap { $0 },
            badge: presentation.badge,
            thumbnail: posterURL,
            reservesPosterSlot: subscription.tmdbID != nil,
            primaryAction: open,
            menuActions: [open].compactMap { $0 } + menuActions(for: subscription)
        )
    }

    private func seriesAction(title: String, year: Int?, imdbID: String, tmdbID: Int, posterURL: URL?) -> RowAction {
        RowAction(title: CargoTitleMenu.open.title) { [weak self] in
            let key = tmdbID > 0 ? "tmdb:tv:\(tmdbID)" : imdbID
            self?.openTitleCard(DiscoverTitle(
                id: key, title: title, year: year, kind: .series,
                posterURL: posterURL, overview: nil, rating: nil, genres: [], networks: [], imdbID: imdbID,
                externalURL: nil, searchQuery: year.map { "\(title) \($0)" } ?? title, imdbLiteKey: key
            ))
        }
    }

    private func menuActions(for subscription: Subscription) -> [RowAction] {
        var actions: [RowAction] = []
        if subscription.imdbID != nil, !subscription.paused {
            actions.append(RowAction(title: "Check Now") { [weak self] in
                guard let self else { return }
                run { try await self.coordinator.checkSubscriptionsFromDashboard(id: subscription.id) }
            })
        }
        if subscription.imdbID != nil, !subscription.paused {
            actions.append(RowAction(title: "Get Season…") { [weak self] in
                self?.getSeason(for: subscription)
            })
        }
        if subscription.imdbID != nil {
            actions.append(RowAction(title: "Edit Profile…") { [weak self] in
                self?.editProfile(for: subscription)
            })
        }
        actions.append(RowAction(title: subscription.paused ? "Resume" : "Pause") { [weak self] in
            guard let self else { return }
            run { try await self.coordinator.setSubscriptionPausedFromDashboard(id: subscription.id, paused: !subscription.paused) }
        })
        if let tmdbID = subscription.tmdbID, let url = URL(string: "https://www.themoviedb.org/tv/\(tmdbID)") {
            actions.append(RowAction(title: "Open on TMDB") { NSWorkspace.shared.open(url) })
        }
        if let imdbID = subscription.imdbID, let url = URL(string: "https://www.imdb.com/title/\(imdbID)/") {
            actions.append(RowAction(title: "Open on IMDb") { NSWorkspace.shared.open(url) })
        }
        if let feedURL = subscription.feedURL {
            actions.append(copyAction("Copy Feed URL", feedURL))
        }
        actions.append(RowAction(
            title: "Unfollow",
            isDestructive: true,
            isSeparatorBefore: true
        ) { [weak self] in
            self?.runWithUndo(.subscription(subscription.id)) { try await $0.unsubscribe(id: subscription.id) }
        })
        return actions
    }

    // MARK: - Get Season and Edit Profile

    /// Asks for a season, then sends each aired episode of it that Cargo does not have.
    private func getSeason(for subscription: Subscription) {
        let newest = coordinator.dashboardState.episodeLedger
            .filter { $0.subscriptionID == subscription.id }
            .map(\.season).max()
        let field = NSTextField(string: newest.map(String.init) ?? "")
        field.placeholderString = "Season number"
        field.frame = NSRect(x: 0, y: 0, width: 160, height: 24)
        let alert = NSAlert()
        alert.messageText = "Get a season of \(subscription.title)"
        alert.informativeText = "Cargo sends each aired episode of this season that it does not have. It picks one release per episode."
        alert.accessoryView = field
        alert.addButton(withTitle: "Get Season")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let season = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), season > 0 else {
            let warning = NSAlert()
            warning.messageText = "Enter a season number"
            warning.informativeText = "Use a whole number of 1 or more."
            warning.runModal()
            return
        }
        run { try await self.coordinator.getSeasonFromDashboard(subscriptionID: subscription.id, season: season) }
    }

    /// Sets the quality profile of one series. "Use the default profile" clears it.
    private func editProfile(for subscription: Subscription) {
        let global = coordinator.dashboardState.settings.qualityProfile
        let current = subscription.effectiveQuality(default: global)
        let resolution = NSTextField(string: current.preferredResolution)
        resolution.placeholderString = "Resolution, for example 1080p"
        let maxGB = NSTextField(string: String(format: "%g", Double(current.maxSizeBytes) / 1_000_000_000))
        maxGB.placeholderString = "Size cap per episode in GB, 0 for none"
        let codec = NSTextField(string: current.preferredCodec ?? "")
        codec.placeholderString = "Codec, for example x265 (optional)"
        let pool = NSTextField(string: String(current.topSeedersPoolSize))
        pool.placeholderString = "Seeder pool size"
        let useDefault = NSButton(checkboxWithTitle: "Use the default profile", target: nil, action: nil)
        useDefault.state = subscription.quality == nil ? .on : .off
        let fields = [resolution, maxGB, codec, pool]
        let stack = NSStackView(views: fields + [useDefault])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 4 * 24 + 24 + 4 * 8)
        for field in fields { field.widthAnchor.constraint(equalToConstant: 320).isActive = true }

        let alert = NSAlert()
        alert.messageText = "Profile for \(subscription.title)"
        alert.informativeText = "Cargo uses this profile to pick a release for each episode of this series."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = resolution
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        if useDefault.state == .on {
            run { try await self.coordinator.setSubscriptionQualityFromDashboard(id: subscription.id, profile: nil) }
            return
        }
        guard let gb = Double(maxGB.stringValue.trimmingCharacters(in: .whitespaces)), gb >= 0, gb.isFinite,
              let poolSize = Int(pool.stringValue.trimmingCharacters(in: .whitespaces)), poolSize >= 1 else {
            let warning = NSAlert()
            warning.messageText = "Check the profile"
            warning.informativeText = "The size cap is 0 or more. The seeder pool is a whole number of 1 or more."
            warning.runModal()
            return
        }
        let codecText = codec.stringValue.trimmingCharacters(in: .whitespaces)
        let profile = QualityProfile(
            preferredResolution: resolution.stringValue.trimmingCharacters(in: .whitespaces),
            maxSizeBytes: Int64((gb * 1_000_000_000).rounded()),
            preferredCodec: codecText.isEmpty ? nil : codecText,
            topSeedersPoolSize: poolSize
        )
        run { try await self.coordinator.setSubscriptionQualityFromDashboard(id: subscription.id, profile: profile) }
    }

    // MARK: - Adding

    @objc private func addSeries() {
        guard coordinator.hasTMDBKey || coordinator.isRemoteClientMode else {
            let alert = NSAlert()
            alert.messageText = "Add a TMDB key first"
            alert.informativeText = "Cargo finds series and their episodes on TMDB. Add a key in Settings → Library."
            alert.runModal()
            return
        }
        presentTitleCard(AddSeriesPickerViewController(coordinator: coordinator, onBack: { [weak self] in
            self?.closeTitleCard()
        }))
    }

    @objc private func addFeed() {
        let urlField = NSTextField(string: "")
        urlField.placeholderString = "https://example.com/feed.rss"
        let titleField = NSTextField(string: "")
        titleField.placeholderString = "Name"
        let keywordsField = NSTextField(string: "")
        keywordsField.placeholderString = "Must contain (comma-separated, optional)"
        let unwantedField = NSTextField(string: "")
        unwantedField.placeholderString = "Skip if it contains (comma-separated, optional)"
        let stack = NSStackView(views: [urlField, titleField, keywordsField, unwantedField])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 360, height: 4 * 24 + 3 * 8)
        for field in [urlField, titleField, keywordsField, unwantedField] {
            field.widthAnchor.constraint(equalToConstant: 360).isActive = true
        }

        let alert = NSAlert()
        alert.messageText = "Add a feed"
        alert.informativeText = "Use an RSS or Atom feed that has magnet or torrent links."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = urlField
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let url = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.isEmpty ? (URL(string: url)?.host ?? url) : name
        run {
            try await self.coordinator.subscribeFeed(
                url: url,
                title: title,
                keywords: Self.list(keywordsField.stringValue),
                unwantedKeywords: Self.list(unwantedField.stringValue)
            )
        }
    }

    private static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
