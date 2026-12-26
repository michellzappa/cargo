import CargoRemoteKit
import AppKit

/// Native macOS Seasons & Episodes browser for series detail pages.
@MainActor
final class CargoSeasonsEpisodesView: NSView {
    private static let pillStripHeight: CGFloat = 32

    private let tmdbID: Int
    private let showTitle: String
    private let seasons: [CargoIMDbLiteSeasonSummary]
    private let nextEpisode: CargoIMDbLiteEpisodeStub?
    private let ownedEpisodesBySeason: [Int: Set<Int>]
    /// File names of the episodes on the SSD, keyed by `CargoLibraryFiles.episodeKey`.
    private let episodeFileNames: [String: String]
    /// Format lines of the episodes (#531), keyed by `CargoLibraryFiles.episodeKey`.
    private let episodeFormatLines: [String: String]
    private let coordinator: CargoCoordinator
    private let personalTitle: CargoPersonalTitle?
    private let onSearchEpisode: (String) -> Void
    private let onPlayEpisode: ((String, Int, Int, NSView) -> Void)?

    private let mainStack = NSStackView()
    private let pillsScrollView = CargoNestedScrollView()
    private let pillsStack = NSStackView()
    private let contentContainer = NSView()
    private var pillButtons: [Int: SeasonPillButton] = [:]

    private var seasonCache: [Int: CargoIMDbLiteSeason] = [:]
    private var selectedSeasonNumber: Int?
    private var loadingSeasonNumber: Int?
    private var loadError: (season: Int, message: String)?
    private var loadTask: Task<Void, Never>?

    init(
        tmdbID: Int,
        showTitle: String,
        seasons: [CargoIMDbLiteSeasonSummary],
        nextEpisode: CargoIMDbLiteEpisodeStub?,
        ownedEpisodesBySeason: [Int: Set<Int>],
        episodeFileNames: [String: String] = [:],
        episodeFormatLines: [String: String] = [:],
        coordinator: CargoCoordinator,
        personalTitle: CargoPersonalTitle?,
        onSearchEpisode: @escaping (String) -> Void,
        onPlayEpisode: ((String, Int, Int, NSView) -> Void)? = nil
    ) {
        self.tmdbID = tmdbID
        self.showTitle = showTitle
        self.seasons = seasons.sorted { $0.seasonNumber < $1.seasonNumber }
        self.nextEpisode = nextEpisode
        self.ownedEpisodesBySeason = ownedEpisodesBySeason
        self.episodeFileNames = episodeFileNames
        self.episodeFormatLines = episodeFormatLines
        self.coordinator = coordinator
        self.personalTitle = personalTitle
        self.onSearchEpisode = onSearchEpisode
        self.onPlayEpisode = onPlayEpisode
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        configureLayout()

        if let initialSeason = Self.initialSeasonNumber(
            seasons: self.seasons,
            ownedEpisodesBySeason: ownedEpisodesBySeason
        ) {
            selectSeason(initialSeason)
        } else {
            renderSeasonContent()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loadTask?.cancel()
    }

    private func watchedControl(for episode: CargoIMDbLiteEpisode) -> CargoWatchedButton? {
        guard let personalTitle, episode.isAired else { return nil }
        let button = CargoWatchedButton()
        button.configure(title: personalTitle, episode: .init(
            season: episode.seasonNumber, episode: episode.episodeNumber, name: episode.title
        ), coordinator: coordinator)
        return button
    }

    private func configureLayout() {
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.distribution = .fill
        mainStack.spacing = 10
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        mainStack.setHuggingPriority(.required, for: .vertical)
        mainStack.setContentCompressionResistancePriority(.required, for: .vertical)
        addSubview(mainStack)

        let heading = Theme.label(seasons.count > 1 ? "Seasons & Episodes" : "Episodes", style: .sectionHeader)
        heading.setContentCompressionResistancePriority(.required, for: .vertical)
        mainStack.addArrangedSubview(heading)

        if let nextEpisode {
            let banner = NextEpisodeBannerView(episode: nextEpisode)
            mainStack.addArrangedSubview(banner)
            banner.widthAnchor.constraint(lessThanOrEqualTo: mainStack.widthAnchor).isActive = true
        }

        if seasons.count > 1 {
            configureSeasonPills()
            mainStack.addArrangedSubview(pillsScrollView)
            NSLayoutConstraint.activate([
                pillsScrollView.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
                pillsScrollView.heightAnchor.constraint(equalToConstant: Self.pillStripHeight),
                pillsStack.leadingAnchor.constraint(equalTo: pillsScrollView.contentView.leadingAnchor),
                pillsStack.topAnchor.constraint(equalTo: pillsScrollView.contentView.topAnchor),
                pillsStack.heightAnchor.constraint(equalTo: pillsScrollView.contentView.heightAnchor)
            ])
        } else if let season = seasons.first {
            let ownership = Self.episodeOwnership(for: season, ownedEpisodes: ownedEpisodesBySeason[season.seasonNumber])
                .map { "\($0) in Library" }
            let subtitle = [season.seasonNumber == 0 ? "Specials" : nil, season.airYear, ownership]
                .compactMap { $0 }
                .joined(separator: " · ")
            if !subtitle.isEmpty {
                mainStack.addArrangedSubview(Theme.label(subtitle, style: .detail))
            }
        }

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.setContentHuggingPriority(.required, for: .vertical)
        contentContainer.setContentCompressionResistancePriority(.required, for: .vertical)
        mainStack.addArrangedSubview(contentContainer)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: topAnchor),
            mainStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            mainStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor)
        ])
    }

    private func configureSeasonPills() {
        pillsStack.orientation = .horizontal
        pillsStack.alignment = .centerY
        pillsStack.distribution = .fill
        pillsStack.spacing = 8
        pillsStack.translatesAutoresizingMaskIntoConstraints = false
        pillsStack.setHuggingPriority(.required, for: .horizontal)
        pillsStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        for summary in seasons {
            let title = Self.pillTitle(for: summary, ownedEpisodes: ownedEpisodesBySeason[summary.seasonNumber], isSelected: false)
            let pill = SeasonPillButton(
                title: title,
                seasonNumber: summary.seasonNumber,
                isSelected: false
            ) { [weak self] seasonNumber in
                self?.selectSeason(seasonNumber)
            }
            pillButtons[summary.seasonNumber] = pill
            pillsStack.addArrangedSubview(pill)
        }

        pillsScrollView.documentView = pillsStack
        pillsScrollView.hasHorizontalScroller = true
        pillsScrollView.autohidesScrollers = true
        pillsScrollView.hasVerticalScroller = false
        pillsScrollView.drawsBackground = false
        pillsScrollView.borderType = .noBorder
        pillsScrollView.automaticallyAdjustsContentInsets = false
        pillsScrollView.translatesAutoresizingMaskIntoConstraints = false
    }

    private static func pillTitle(
        for summary: CargoIMDbLiteSeasonSummary,
        ownedEpisodes: Set<Int>?,
        isSelected: Bool
    ) -> String {
        var base = summary.seasonNumber == 0 ? "Specials" : "\(summary.seasonNumber)"
        if isSelected, let year = summary.airYear {
            base += " · \(year)"
        }
        if let ownership = episodeOwnership(for: summary, ownedEpisodes: ownedEpisodes) {
            return "\(base) (\(ownership))"
        }
        return base
    }

    private static func episodeOwnership(
        for summary: CargoIMDbLiteSeasonSummary,
        ownedEpisodes: Set<Int>?
    ) -> String? {
        guard let ownedEpisodes, !ownedEpisodes.isEmpty else { return nil }
        let ownedCount: Int
        if summary.episodeCount > 0 {
            ownedCount = ownedEpisodes.filter { (1...summary.episodeCount).contains($0) }.count
        } else {
            ownedCount = ownedEpisodes.count
        }
        guard ownedCount > 0 else { return nil }
        if summary.episodeCount > 0 {
            return "\(ownedCount)/\(summary.episodeCount)"
        }
        return "\(ownedCount)"
    }

    private static func initialSeasonNumber(
        seasons: [CargoIMDbLiteSeasonSummary],
        ownedEpisodesBySeason: [Int: Set<Int>]
    ) -> Int? {
        guard !seasons.isEmpty else { return nil }

        let seasonsWithOwned = seasons.filter { summary in
            let owned = ownedEpisodesBySeason[summary.seasonNumber] ?? []
            if summary.episodeCount > 0 {
                return owned.contains { (1...summary.episodeCount).contains($0) }
            }
            return !owned.isEmpty
        }

        let totalEpisodes = seasons.reduce(0) { $0 + max(0, $1.episodeCount) }
        let totalOwned = seasons.reduce(0) { sum, summary in
            let owned = ownedEpisodesBySeason[summary.seasonNumber] ?? []
            if summary.episodeCount > 0 {
                return sum + owned.filter { (1...summary.episodeCount).contains($0) }.count
            }
            return sum + owned.count
        }

        if totalOwned > 0, (totalEpisodes == 0 || totalOwned < totalEpisodes), let latestOwned = seasonsWithOwned.map(\.seasonNumber).max() {
            return latestOwned
        }

        return seasons.first(where: { $0.seasonNumber == 1 })?.seasonNumber ?? seasons.first?.seasonNumber
    }

    private func selectSeason(_ seasonNumber: Int) {
        selectedSeasonNumber = seasonNumber
        for summary in seasons {
            guard let pill = pillButtons[summary.seasonNumber] else { continue }
            let selected = summary.seasonNumber == seasonNumber
            let title = Self.pillTitle(
                for: summary,
                ownedEpisodes: ownedEpisodesBySeason[summary.seasonNumber],
                isSelected: selected
            )
            pill.update(title: title, isSelected: selected)
        }

        if seasonCache[seasonNumber] != nil {
            loadTask?.cancel()
            loadTask = nil
            loadingSeasonNumber = nil
            loadError = nil
            renderSeasonContent()
            return
        }

        loadSeason(seasonNumber)
    }

    private func loadSeason(_ seasonNumber: Int) {
        loadTask?.cancel()
        loadingSeasonNumber = seasonNumber
        loadError = nil
        renderSeasonContent()

        guard tmdbID > 0 else {
            loadingSeasonNumber = nil
            loadError = (seasonNumber, "TMDB ID unavailable for this series.")
            renderSeasonContent()
            return
        }

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let season = try await coordinator.imdbLiteSeason(tmdbID: tmdbID, season: seasonNumber)
                guard !Task.isCancelled else { return }
                self.seasonCache[seasonNumber] = season
                guard self.selectedSeasonNumber == seasonNumber else { return }
                self.loadingSeasonNumber = nil
                self.loadError = nil
                self.loadTask = nil
                self.renderSeasonContent()
            } catch {
                guard !Task.isCancelled, self.selectedSeasonNumber == seasonNumber else { return }
                self.loadingSeasonNumber = nil
                self.loadError = (seasonNumber, error.localizedDescription)
                self.loadTask = nil
                self.renderSeasonContent()
            }
        }
    }

    private func renderSeasonContent() {
        contentContainer.subviews.forEach { $0.removeFromSuperview() }

        let bodyView: NSView
        if let selectedSeasonNumber, let season = seasonCache[selectedSeasonNumber] {
            if season.episodes.isEmpty {
                bodyView = makeEmptyStateView(
                    message: CargoEmptyState.make(.seasonEpisodes, CargoEmptyContext(season: selectedSeasonNumber)).title
                )
            } else {
                let stack = NSStackView()
                stack.orientation = .vertical
                stack.alignment = .leading
                stack.distribution = .fill
                stack.spacing = 10
                stack.translatesAutoresizingMaskIntoConstraints = false
                stack.setHuggingPriority(.required, for: .vertical)
                stack.setContentCompressionResistancePriority(.required, for: .vertical)

                for episode in season.episodes {
                    let isOwnedInLibrary = ownedEpisodesBySeason[episode.seasonNumber]?.contains(episode.episodeNumber) ?? false
                    let fileKey = CargoLibraryFiles.episodeKey(season: episode.seasonNumber, episode: episode.episodeNumber)
                    let row = EpisodeRowView(
                        showTitle: showTitle,
                        episode: episode,
                        isOwnedInLibrary: isOwnedInLibrary,
                        fileName: isOwnedInLibrary ? episodeFileNames[fileKey] : nil,
                        formatLine: isOwnedInLibrary ? episodeFormatLines[fileKey] : nil,
                        onSearchEpisode: onSearchEpisode,
                        onPlayEpisode: onPlayEpisode,
                        watchedControl: watchedControl(for: episode)
                    )
                    stack.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }
                bodyView = stack
            }
        } else if let loadingSeasonNumber, loadingSeasonNumber == selectedSeasonNumber {
            bodyView = makeLoadingView(seasonNumber: loadingSeasonNumber)
        } else if let error = loadError, error.season == selectedSeasonNumber {
            bodyView = makeErrorView(seasonNumber: error.season, message: error.message)
        } else {
            bodyView = makeEmptyStateView(message: CargoEmptyState.make(.noSeason).title)
        }

        contentContainer.addSubview(bodyView)
        NSLayoutConstraint.activate([
            bodyView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            bodyView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            bodyView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            bodyView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])
    }

    private func makeLoadingView(seasonNumber: Int) -> NSView {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimation(nil)

        let label = Theme.label(CargoEmptyState.loadingSeason(seasonNumber), style: .detail, color: .secondaryLabelColor)

        let stack = NSStackView(views: [spinner, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 4, bottom: 12, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func makeErrorView(seasonNumber: Int, message: String) -> NSView {
        let container = SeasonCardView()

        let messageLabel = Theme.label(
            "\(CargoErrorCopy.couldntLoad(CargoEpisodeCode.seasonName(seasonNumber))): \(message)",
            style: .detail,
            color: .secondaryLabelColor,
            wraps: true
        )
        let retryButton = EpisodeActionButton(title: CargoErrorCopy.retry) { [weak self] in
            self?.loadSeason(seasonNumber)
        }
        retryButton.bezelStyle = .rounded
        retryButton.controlSize = .small

        let stack = NSStackView(views: [messageLabel, retryButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ])
        return container
    }

    private func makeEmptyStateView(message: String) -> NSView {
        let container = SeasonCardView()
        let label = Theme.label(message, style: .detail, color: .secondaryLabelColor, wraps: true)
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ])
        return container
    }
}

@MainActor
private final class SeasonCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        applyLayerColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.42).cgColor
    }
}

@MainActor
private final class NextEpisodeBannerView: NSView {
    init(episode: CargoIMDbLiteEpisodeStub) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        applyColors()

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = Theme.symbol("calendar", pointSize: 12, weight: .medium)
        icon.contentTintColor = Theme.accentColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        var parts: [String] = [
            "Next Episode",
            CargoEpisodeCode.text(season: episode.seasonNumber, episode: episode.episodeNumber)
        ]
        if let name = episode.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            parts.append(name)
        }
        if let airDate = episode.airDate?.trimmingCharacters(in: .whitespacesAndNewlines), !airDate.isEmpty {
            parts.append(airDate)
        }

        let label = Theme.label(parts.joined(separator: " · "), style: .detail, color: .labelColor, wraps: true)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [icon, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.5).cgColor
    }
}

@MainActor
private final class SeasonPillButton: NSButton {
    let seasonNumber: Int
    private let onSelect: (Int) -> Void

    var isPillSelected: Bool = false {
        didSet {
            if isPillSelected != oldValue {
                updateAppearance()
            }
        }
    }

    init(title: String, seasonNumber: Int, isSelected: Bool, onSelect: @escaping (Int) -> Void) {
        self.seasonNumber = seasonNumber
        self.onSelect = onSelect
        super.init(frame: .zero)
        self.title = title
        self.isPillSelected = isSelected
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.borderWidth = 1
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        target = self
        action = #selector(handlePress)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 22, height: 26)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    func update(title: String, isSelected: Bool) {
        self.title = title
        self.isPillSelected = isSelected
        updateAppearance()
        invalidateIntrinsicContentSize()
    }

    private func updateAppearance() {
        let textColor: NSColor = isPillSelected ? Theme.accentColor : .secondaryLabelColor
        let fillColor: NSColor = isPillSelected
            ? Theme.accentColor.withAlphaComponent(0.14)
            : NSColor.controlBackgroundColor.withAlphaComponent(0.58)
        let borderColor: NSColor = isPillSelected
            ? Theme.accentColor.withAlphaComponent(0.45)
            : NSColor.separatorColor.withAlphaComponent(0.35)

        layer?.backgroundColor = fillColor.cgColor
        layer?.borderColor = borderColor.cgColor

        let font = NSFont.systemFont(ofSize: 12, weight: isPillSelected ? .semibold : .medium)
        self.font = font
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font,
                .foregroundColor: textColor
            ]
        )
        invalidateIntrinsicContentSize()
    }

    @objc private func handlePress() {
        onSelect(seasonNumber)
    }
}

@MainActor
private final class EpisodeRowView: NSView {
    private static let stillWidth: CGFloat = 128
    private static let stillHeight: CGFloat = 72

    init(
        showTitle: String,
        episode: CargoIMDbLiteEpisode,
        isOwnedInLibrary: Bool,
        fileName: String?,
        formatLine: String?,
        onSearchEpisode: @escaping (String) -> Void,
        onPlayEpisode: ((String, Int, Int, NSView) -> Void)?,
        watchedControl: CargoWatchedButton?
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        applyLayerColors()

        let stillView = EpisodeStillView()
        stillView.load(episode.stillURL)

        let middleStack = makeMiddleStack(episode: episode, fileName: fileName, formatLine: formatLine)
        let trailingStack = makeTrailingStack(
            showTitle: showTitle,
            episode: episode,
            isOwnedInLibrary: isOwnedInLibrary,
            onSearchEpisode: onSearchEpisode,
            onPlayEpisode: onPlayEpisode,
            watchedControl: watchedControl
        )

        let rowStack = NSStackView(views: [stillView, middleStack, trailingStack])
        rowStack.orientation = .horizontal
        rowStack.alignment = .top
        rowStack.distribution = .fill
        rowStack.spacing = 12
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.setHuggingPriority(.required, for: .vertical)
        rowStack.setContentCompressionResistancePriority(.required, for: .vertical)
        addSubview(rowStack)

        NSLayoutConstraint.activate([
            stillView.widthAnchor.constraint(equalToConstant: Self.stillWidth),
            stillView.heightAnchor.constraint(equalToConstant: Self.stillHeight),

            rowStack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            rowStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.42).cgColor
    }

    private func makeMiddleStack(episode: CargoIMDbLiteEpisode, fileName: String?, formatLine: String?) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.setHuggingPriority(.required, for: .vertical)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)

        let epPrefix = CargoEpisodeCode.episode(episode.episodeNumber)
        let titleLabel = Theme.label("\(epPrefix) · \(episode.title)", style: .rowTitle, lineBreak: .byTruncatingTail, wraps: false)
        titleLabel.font = .systemFont(ofSize: 13, weight: .bold)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(titleLabel)
        titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        var metaParts: [String] = []
        if let airDate = episode.airDate?.trimmingCharacters(in: .whitespacesAndNewlines), !airDate.isEmpty {
            metaParts.append(airDate)
        }
        if let runtime = episode.runtimeMinutes, runtime > 0 {
            metaParts.append(CargoTitleFacts.runtime(minutes: runtime))
        }
        if let rating = episode.tmdbRating, rating > 0 {
            metaParts.append(String(format: "TMDB %.1f", locale: Locale(identifier: "en_US_POSIX"), rating))
        }
        if !metaParts.isEmpty {
            let metaLabel = Theme.label(
                metaParts.joined(separator: " · "),
                style: .detail,
                color: .secondaryLabelColor,
                lineBreak: .byTruncatingTail,
                wraps: false
            )
            metaLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
            metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(metaLabel)
            metaLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        if let overview = episode.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
            let overviewLabel = NSTextField(wrappingLabelWithString: overview)
            overviewLabel.font = .systemFont(ofSize: 12)
            overviewLabel.textColor = .secondaryLabelColor
            overviewLabel.maximumNumberOfLines = 2
            overviewLabel.lineBreakMode = .byTruncatingTail
            overviewLabel.cell?.truncatesLastVisibleLine = true
            overviewLabel.translatesAutoresizingMaskIntoConstraints = false
            overviewLabel.setContentHuggingPriority(.required, for: .vertical)
            overviewLabel.setContentCompressionResistancePriority(.required, for: .vertical)
            overviewLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
            overviewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(overviewLabel)
            overviewLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        if let fileName {
            let fileLabel = Theme.label(
                CargoLibraryFiles.line(fileName), style: .detail, color: .tertiaryLabelColor, lineBreak: .byTruncatingMiddle
            )
            fileLabel.isSelectable = true
            fileLabel.toolTip = fileName
            fileLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
            fileLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(fileLabel)
            fileLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        if let formatLine {
            let formatLabel = Theme.label(
                formatLine, style: .detail, color: .tertiaryLabelColor, lineBreak: .byTruncatingTail, wraps: false
            )
            formatLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
            formatLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(formatLabel)
            formatLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        return stack
    }

    private func makeTrailingStack(
        showTitle: String,
        episode: CargoIMDbLiteEpisode,
        isOwnedInLibrary: Bool,
        onSearchEpisode: @escaping (String) -> Void,
        onPlayEpisode: ((String, Int, Int, NSView) -> Void)?,
        watchedControl: CargoWatchedButton?
    ) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.distribution = .fill
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.required, for: .horizontal)
        stack.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.setHuggingPriority(.required, for: .vertical)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)

        let badgeView = StatusBadgeView()
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.badge = CargoEpisodeStatus(episode: episode, isOwnedInLibrary: isOwnedInLibrary).badge
        stack.addArrangedSubview(badgeView)

        if let watchedControl { stack.addArrangedSubview(watchedControl) }
        if let libraryItemID = episode.libraryItemID, let onPlayEpisode {
            weak var anchor: NSView?
            let playButton = EpisodeActionButton(title: "Play") {
                guard let anchor else { return }
                onPlayEpisode(libraryItemID, episode.seasonNumber, episode.episodeNumber, anchor)
            }
            anchor = playButton
            playButton.bezelStyle = .rounded
            playButton.controlSize = .small
            stack.addArrangedSubview(playButton)
        } else if episode.isAired {
            let code = CargoEpisodeCode.text(
                season: episode.seasonNumber,
                episode: episode.episodeNumber
            )
            let searchButton = EpisodeActionButton(title: CargoTitleMenu.findReleases.title) {
                onSearchEpisode("\(showTitle) \(code)")
            }
            searchButton.bezelStyle = .rounded
            searchButton.controlSize = .small
            stack.addArrangedSubview(searchButton)
        }

        return stack
    }
}

@MainActor
private final class EpisodeStillView: NSImageView {
    private var targetURL: URL?
    private var loadTask: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        showFallback()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }

    func load(_ urlString: String?) {
        loadTask?.cancel()
        loadTask = nil

        guard let url = urlString.flatMap(URL.init(string:)) else {
            targetURL = nil
            showFallback()
            return
        }

        targetURL = url
        if let cached = PosterCache.shared.cachedImage(for: url) {
            showStill(cached)
            return
        }

        showFallback()
        loadTask = Task { @MainActor [weak self] in
            let image = await PosterCache.shared.image(for: url)
            guard let self, !Task.isCancelled, self.targetURL == url else { return }
            if let image {
                self.showStill(image)
            }
            self.loadTask = nil
        }
    }

    private func showFallback() {
        imageScaling = .scaleNone
        contentTintColor = .tertiaryLabelColor
        image = Theme.symbol("tv", pointSize: 22, weight: .light)
    }

    private func showStill(_ image: NSImage) {
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = nil
        self.image = image
    }
}

@MainActor
private final class EpisodeActionButton: NSButton {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        self.target = self
        self.action = #selector(run)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

@MainActor
final class CargoWatchedButton: NSButton {
    private weak var coordinator: CargoCoordinator?
    private var titleIdentity: CargoPersonalTitle?
    private var episode: CargoPersonalEpisode?

    func configure(title: CargoPersonalTitle, episode: CargoPersonalEpisode?, coordinator: CargoCoordinator) {
        if self.coordinator !== coordinator {
            NotificationCenter.default.addObserver(
                self, selector: #selector(refresh), name: CargoCoordinator.didChange, object: coordinator
            )
        }
        self.coordinator = coordinator
        titleIdentity = title
        self.episode = episode
        target = self
        action = #selector(activate(_:))
        bezelStyle = .rounded
        controlSize = .small
        imagePosition = .imageLeading
        refresh()
    }

    private var isWatched: Bool {
        guard let titleIdentity, let coordinator else { return false }
        return coordinator.dashboardState.personalCatalog.entry(for: titleIdentity, episode: episode)?.isWatched == true
    }

    @objc private func refresh() {
        title = isWatched ? "Watched" : "Mark Watched"
        image = Theme.symbol(isWatched ? "checkmark.circle.fill" : "checkmark.circle", pointSize: 12)
    }

    @objc private func activate(_ sender: NSButton) {
        guard let titleIdentity else { return }
        if !isWatched {
            perform(.setWatched(title: titleIdentity, episode: episode, watched: true, requestID: UUID()))
            return
        }
        // A whole series has no single watch to log again.
        var choices = [("Mark Unwatched", #selector(markUnwatched))]
        if episode != nil || titleIdentity.mediaType == .movie {
            choices.append(("Log Another Watch", #selector(recordRewatch)))
        }
        let menu = NSMenu()
        for (title, action) in choices {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }

    @objc private func markUnwatched() {
        guard let titleIdentity else { return }
        perform(.setWatched(title: titleIdentity, episode: episode, watched: false, requestID: UUID()))
    }

    @objc private func recordRewatch() {
        guard let titleIdentity else { return }
        perform(.recordRewatch(title: titleIdentity, episode: episode, requestID: UUID()))
    }

    private func perform(_ change: CargoPersonalCatalogChange) {
        guard let coordinator else { return }
        Task { @MainActor in
            do { try await coordinator.editPersonalCatalog(change) }
            catch { NSAlert(error: error).runModal() }
        }
    }
}
