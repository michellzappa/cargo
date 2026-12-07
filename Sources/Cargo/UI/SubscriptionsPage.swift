import AppKit
import CargoRemoteKit

/// Series and feeds Cargo follows. The background cycle sends each aired
/// episode of a followed series (`CargoCoordinator+EpisodeFetch`); Check Now
/// runs the same fetch at once.
final class SubscriptionsPageViewController: PageViewController {
    private enum Filter: Int {
        case all, series, feeds
    }

    private var filter = Filter.all

    private lazy var filterControl: NSSegmentedControl = {
        let control = modernFilterSegments(labels: ["All", "Series", "Feeds"], action: #selector(filterChanged(_:)))
        control.selectedSegment = filter.rawValue
        return control
    }()

    private lazy var addSeriesButton = barButton("Add Series…", action: #selector(addSeries))
    private lazy var addFeedButton = barButton("Add Feed…", action: #selector(addFeed))
    private lazy var refreshScheduleButton = barButton("Refresh Schedule", action: #selector(refreshSchedule))
    private lazy var checkNowButton = barButton("Check Now", action: #selector(checkAllNow))

    override var emptyState: EmptyState {
        EmptyState(
            symbol: page.symbolName,
            title: "Not following anything yet",
            detail: "Add a series by name, or use Follow on a show in Library or Discover. Cargo gets each new episode when it airs."
        )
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
        filter = Filter(rawValue: sender.selectedSegment) ?? .all
        reload()
    }

    override func sections() -> [ListSection] {
        let subscriptions = coordinator.dashboardState.subscriptions
            .filter { !coordinator.undoQueue.hides(.subscription($0.id)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let series = subscriptions.filter { $0.imdbID != nil }
        let feeds = subscriptions.filter { $0.feedURL != nil }
        var result: [ListSection] = []
        let schedule = coordinator.dashboardSubscriptionSchedule
        let byID = Dictionary(uniqueKeysWithValues: series.map { ($0.id, $0) })
        let upcoming = schedule.filter { $0.isUpcoming && byID[$0.subscriptionID] != nil }
        let scheduledIDs = Set(upcoming.map(\.subscriptionID))
        if filter != .feeds, !upcoming.isEmpty {
            result.append(ListSection(title: "Upcoming", rows: upcoming.map { scheduleRow($0, subscription: byID[$0.subscriptionID]) }))
        }
        let remaining = series.filter { !scheduledIDs.contains($0.id) }
        if filter != .feeds, !remaining.isEmpty {
            result.append(ListSection(title: "Following", rows: remaining.map { subscription in
                guard let entry = schedule.first(where: { $0.subscriptionID == subscription.id }) else { return row(for: subscription) }
                return scheduleRow(entry, subscription: subscription)
            }))
        }
        if filter != .series, !feeds.isEmpty {
            result.append(ListSection(title: "Feeds", rows: feeds.map(row)))
        }
        return result
    }

    private func scheduleRow(_ entry: CargoRemoteSubscriptionSchedule, subscription: Subscription?) -> ListRow {
        var title = entry.title
        if let year = entry.year { title += " (\(year))" }
        var episode = "No upcoming episode reported"
        if let season = entry.season, let number = entry.episode {
            episode = String(format: "S%02dE%02d", season, number)
            if let episodeTitle = entry.episodeTitle, !episodeTitle.isEmpty { episode += " · \(episodeTitle)" }
        } else if entry.showStatus?.localizedCaseInsensitiveContains("ended") == true {
            episode = "No upcoming episode · Ended"
        }
        let airDate = entry.airDate ?? "Air date not announced"
        var details = [episode, "\(entry.status.label) · \(airDate)"]
        if let updatedAt = entry.scheduleUpdatedAt {
            let stale = Date().timeIntervalSince(updatedAt) > 6 * 60 * 60
            details.append("\(stale ? "Stale schedule" : "Updated") \(Formatters.dateTime.string(from: updatedAt))")
        } else {
            details.append("Schedule unavailable")
        }
        let badge: StatusBadge = if entry.paused {
            .neutral("Paused")
        } else {
            switch entry.status {
            case .scheduled: .info("Scheduled")
            case .waitingForRelease: .warning("Waiting")
            case .queued: .success("Queued")
            case .downloaded: .info("Downloaded")
            case .inLibrary: .success("In Library")
            case .skipped: .neutral("Skipped")
            case .dateUnknown: .neutral("Date TBA")
            case .ended: .neutral("Ended")
            case .unavailable: .neutral("Unavailable")
            }
        }
        let posterURL = entry.posterURL.flatMap(URL.init(string:))
        let open = seriesAction(
            title: entry.title, year: entry.year, imdbID: entry.imdbID, tmdbID: entry.tmdbID,
            posterURL: posterURL
        )
        let actions = [open] + (subscription.map(menuActions(for:)) ?? [])
        return ListRow(
            id: "schedule-\(entry.subscriptionID.uuidString)",
            title: title,
            details: details,
            badge: badge,
            thumbnail: posterURL,
            reservesPosterSlot: true,
            primaryAction: open,
            menuActions: actions
        )
    }

    @objc private func refreshSchedule() {
        run { try await self.coordinator.refreshSubscriptionSchedulesFromDashboard() }
    }

    /// Check Now for every followed series: new aired episodes go to Put.io at once.
    @objc private func checkAllNow() {
        run { try await self.coordinator.checkSubscriptionsFromDashboard(id: nil) }
    }

    private func row(for subscription: Subscription) -> ListRow {
        var details: [String] = []
        var title = subscription.title
        let posterURL = coordinator.posterURL(for: subscription)
        let open: RowAction?
        switch subscription.kind {
        case .series(let imdbID, let tmdbID, let name, let year):
            open = seriesAction(title: name, year: year, imdbID: imdbID, tmdbID: tmdbID, posterURL: posterURL)
            if let year { title += " (\(year))" }
            details.append("Series · \(subscription.backfill.displayName) · added \(Formatters.date.string(from: subscription.createdAt))")
        case .feed(_, _, let keywords, let unwanted):
            open = nil
            let backfill = subscription.backfill == .newOnly ? "New items only" : subscription.backfill.displayName
            var line = "Feed · \(backfill)"
            if !keywords.isEmpty { line += " · must match \(keywords.joined(separator: ", "))" }
            if !unwanted.isEmpty { line += " · skips \(unwanted.joined(separator: ", "))" }
            details.append(line)
        }
        let ledger = ledgerSummary(for: subscription)
        let checked = subscription.lastCheckedAt.map { "Last checked \(Formatters.dateTime.string(from: $0))" } ?? "Not checked yet"
        details.append(ledger.isEmpty ? checked : "\(checked) · \(ledger)")
        if let error = subscription.lastError, !error.isEmpty {
            details.append(error)
        }

        let badge: StatusBadge = if subscription.paused {
            .neutral("Paused")
        } else if subscription.lastError?.isEmpty == false {
            .failure("Error")
        } else {
            .success("Active")
        }

        return ListRow(
            id: subscription.id.uuidString,
            title: title,
            details: details,
            badge: badge,
            thumbnail: posterURL,
            reservesPosterSlot: subscription.tmdbID != nil,
            primaryAction: open,
            menuActions: [open].compactMap { $0 } + menuActions(for: subscription)
        )
    }

    private func seriesAction(title: String, year: Int?, imdbID: String, tmdbID: Int, posterURL: URL?) -> RowAction {
        RowAction(title: "View Title") { [weak self] in
            let key = tmdbID > 0 ? "tmdb:tv:\(tmdbID)" : imdbID
            self?.openTitleCard(DiscoverTitle(
                id: key, title: title, year: year, kind: .series,
                posterURL: posterURL, overview: nil, rating: nil, genres: [], networks: [], imdbID: imdbID,
                externalURL: nil, searchQuery: year.map { "\(title) \($0)" } ?? title, imdbLiteKey: key
            ))
        }
    }

    /// "4 episodes · 1 sent" from the ledger entries that belong to this subscription.
    private func ledgerSummary(for subscription: Subscription) -> String {
        let entries = coordinator.dashboardState.episodeLedger.filter { entry in
            entry.subscriptionID == subscription.id
                || (subscription.imdbID.map(EpisodeLedgerEntry.normalizeIMDbID) == EpisodeLedgerEntry.normalizeIMDbID(entry.imdbID))
        }
        guard !entries.isEmpty else { return "" }
        var parts = ["\(entries.count) episode\(entries.count == 1 ? "" : "s")"]
        let counts = Dictionary(grouping: entries, by: \.state).mapValues(\.count)
        for state in EpisodeLedgerState.allCases {
            if let count = counts[state], count > 0 { parts.append("\(count) \(state.displayName.lowercased())") }
        }
        return parts.joined(separator: " · ")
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
        let field = NSTextField(string: "")
        field.placeholderString = "Series name, for example Severance"
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        let alert = NSAlert()
        alert.messageText = "Add a series"
        alert.informativeText = "Cargo looks the name up on TMDB."
        alert.accessoryView = field
        alert.addButton(withTitle: "Find")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let (name, year) = Self.nameAndYear(field.stringValue)
        guard !name.isEmpty else { return }
        run {
            let metadata = try await self.coordinator.fetchDiscoverMetadata(title: name, year: year, type: .tv, imdbID: nil)
            guard self.confirmSubscribe(to: metadata) else { return }
            try await self.coordinator.subscribeSeries(metadata: metadata)
        }
    }

    /// Shows what TMDB matched, so a wrong match is caught before it is saved.
    private func confirmSubscribe(to metadata: TMDBMetadata) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Follow \(metadata.title)\(metadata.year.map { " (\($0))" } ?? "")?"
        var info = metadata.overview.map { String($0.prefix(280)) } ?? ""
        if coordinator.dashboardSeriesSubscription(imdbID: metadata.imdbID) != nil {
            info = "You already follow this series."
        }
        alert.informativeText = info.isEmpty ? "Cargo gets each new episode when it airs." : info
        alert.addButton(withTitle: "Follow")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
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

    /// "Abbott Elementary 2021" → ("Abbott Elementary", 2021). A trailing year narrows the TMDB match.
    static func nameAndYear(_ text: String) -> (String, Int?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ")
        if parts.count > 1, let last = parts.last,
           let year = Int(last.trimmingCharacters(in: CharacterSet(charactersIn: "()"))), (1900...2100).contains(year) {
            return (parts.dropLast().joined(separator: " "), year)
        }
        return (trimmed, nil)
    }
}
