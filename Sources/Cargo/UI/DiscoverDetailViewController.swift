import CargoRemoteKit
import AppKit
import SwiftUI
import WebKit

struct DiscoverTitle: Equatable, Sendable {
    enum Kind: String, Sendable {
        case movie
        case series

        var tmdbType: TMDBMetadata.MediaType {
            switch self {
            case .movie: .movie
            case .series: .tv
            }
        }
    }

    let id: String
    let title: String
    let year: Int?
    let kind: Kind
    let posterURL: URL?
    let overview: String?
    let rating: Double?
    let genres: [String]
    let networks: [String]
    let imdbID: String?
    let externalURL: URL?
    let searchQuery: String
    var bookmarkHit: CargoIMDbLiteSearchHit? = nil
    var imdbLiteKey: String? = nil
    var libraryItemID: String? = nil
    var releaseReference: CargoTitleReference? = nil
    var context: String? = nil
}

extension DiscoverTitle {
    init(hit: CargoIMDbLiteSearchHit) {
        self.init(
            id: hit.id, title: hit.title, year: hit.year, kind: hit.mediaType == .tv ? .series : .movie,
            posterURL: hit.posterURL.flatMap(URL.init(string:)), overview: hit.overview, rating: hit.tmdbRating,
            genres: [], networks: [], imdbID: hit.imdbID, externalURL: nil,
            searchQuery: hit.year.map { "\(hit.title) \($0)" } ?? hit.title,
            bookmarkHit: hit, libraryItemID: hit.libraryItemID
        )
    }
}

@MainActor
final class DiscoverDetailViewController: NSViewController {
    private let coordinator: CargoCoordinator
    private let seed: DiscoverTitle
    private let onBack: () -> Void
    /// Called after the sections rebuild, when async content arrives (#185).
    var onContentChanged: (() -> Void)?
    private let onSend: (() -> Void)?
    private let onShareInTheater: (() -> Void)?
    private let onShareEpisodeInTheater: (() -> Void)?
    private let onPersonSelected: ((Int, String) -> Void)?
    private let onCompanySelected: ((CargoIMDbLiteCompany) -> Void)?
    private let onTitleSelected: ((CargoIMDbLiteSearchHit) -> Void)?
    private let backButtonTitle: String

    private let scrollView = NSScrollView()
    private let contentStack = NSStackView()
    private let heroCard = NSVisualEffectView()
    private let backdropView = DiscoverBackdropView()
    private let factsSkeleton = TitleDetailSkeleton(height: 20, widths: [56, 64, 47])
    private let synopsisSkeleton = TitleDetailSkeleton(height: 52, widths: [0, 0, 144], vertical: true)
    private let castSkeleton = TitleDetailSkeleton(height: 86, widths: [58, 58, 58])
    private let titleLabel = Theme.label(style: .pageTitle, wraps: true)
    /// The TMDB clear logo, shown in place of `titleLabel` when it reads on the page (cargo#499).
    private let logoView = NSImageView()
    private var logoTask: Task<Void, Never>?
    private var logoURL: URL?
    private let originalTitleLabel = Theme.label(style: .caption, color: .secondaryLabelColor, wraps: true)
    private let taglineLabel = Theme.label(style: .body, color: .secondaryLabelColor, wraps: true)
    private let metadataLabel = Theme.label(style: .body, color: .secondaryLabelColor, wraps: true)
    /// One chip per rating source, from `CargoTitleRatings`.
    private let ratingsView = NSHostingView(rootView: CargoRatingChipsView(ratings: []))
    private let heroHeatmapView = NSHostingView(rootView: AnyView(EmptyView()))
    private let genreLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private let overviewLabel = Theme.label(style: .body, wraps: true)
    private let awardsLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private let provenanceLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    /// The action row of the page: the primary button, the Watch Status button and one More menu, as on
    /// iPhone and Apple TV (`CargoTitleMenu.pageRow`).
    private lazy var primaryActions = CargoWrappingView(views: [primaryButton, watchStatusButton, moreButton])
    private lazy var actionStack = CargoWrappingView(views: [sendButton, shareEpisodeTheaterButton])
    private let primaryButton = NSButton(title: CargoTitleMenu.search.title, target: nil, action: nil)
    private let moreButton = NSButton(title: "", target: nil, action: nil)
    /// The bookmark button. Its menu holds every watch action of the title.
    private let watchStatusButton = NSButton(title: "", target: nil, action: nil)
    /// The capsule on the artwork that plays the trailer. A click anywhere on the artwork plays it too.
    private let trailerButton = NSButton(title: CargoTrailerPlay.item.title, target: nil, action: nil)
    private lazy var trailerClick = NSClickGestureRecognizer(target: self, action: #selector(openTrailer))
    /// What the primary button does, from `CargoTitleMenu.pageRow`.
    private var primaryAction: CargoTitleAction = .get
    /// What the screens held at the last check. Screen state posts no coordinator change.
    private var screenHoldings: [String] = []
    private var screenWatchTask: Task<Void, Never>?
    private let sectionsStack = NSStackView()
    private let shareEpisodeTheaterButton = NSButton(title: "Share Episode…", target: nil, action: nil)
    private let cleanupLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private let sendButton = NSButton(title: CargoTitleMenu.get.title, target: nil, action: nil)
    private let contextLabel = Theme.label(style: .caption, color: .secondaryLabelColor)
    private let statusLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private var tmdbMetadata: TMDBMetadata?
    private var imdbLiteTitle: CargoIMDbLiteTitle?
    /// Where the title streams in the resident's region, with mz's services marked.
    private var availability: CargoTitleAvailability?
    private var requestTask: Task<Void, Never>?
    private var ratingsTask: Task<Void, Never>?
    private var enrichmentTask: Task<Void, Never>?
    /// The Trivia, Connections and Production Companies rows (cargo#485). Trivia and connections load
    /// after the page opens, for the counts, and never block it.
    private let subpageRows = CargoTitleSubpageRowsView()
    private var trivia: CargoTitleTrivia?
    private var triviaTask: Task<Void, Never>?
    private var triviaIMDbID: String?
    private var connections: CargoTitleConnections?
    private var connectionsTask: Task<Void, Never>?
    private var connectionsIMDbID: String?
    /// The pane of an open row page. It replaces the title page in the same pane, so the window keeps its frame.
    private let subpageScrollView = NSScrollView()
    private var openSubpage: CargoTitleSubpage?
    private lazy var backButton = NSButton(title: backButtonTitle, target: self, action: #selector(back))
    private var openConnectionTask: Task<Void, Never>?
    private var omdbRatings: OMDBRatings?
    private var pendingDetailRequests = 0

    init(
        seed: DiscoverTitle,
        coordinator: CargoCoordinator,
        onBack: @escaping () -> Void,
        onSend: (() -> Void)? = nil,
        onShareInTheater: (() -> Void)? = nil,
        onShareEpisodeInTheater: (() -> Void)? = nil,
        onPersonSelected: ((Int, String) -> Void)? = nil,
        onCompanySelected: ((CargoIMDbLiteCompany) -> Void)? = nil,
        onTitleSelected: ((CargoIMDbLiteSearchHit) -> Void)? = nil,
        backButtonTitle: String = "Back to Discover"
    ) {
        self.seed = seed
        self.coordinator = coordinator
        self.onBack = onBack
        self.onSend = onSend
        self.onShareInTheater = onShareInTheater
        self.onShareEpisodeInTheater = onShareEpisodeInTheater
        self.onPersonSelected = onPersonSelected
        self.onCompanySelected = onCompanySelected
        self.onTitleSelected = onTitleSelected
        self.backButtonTitle = backButtonTitle
        super.init(nibName: nil, bundle: nil)
        title = seed.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        requestTask?.cancel()
        ratingsTask?.cancel()
        enrichmentTask?.cancel()
        triviaTask?.cancel()
        connectionsTask?.cancel()
        openConnectionTask?.cancel()
        logoTask?.cancel()
        screenWatchTask?.cancel()
    }

    override func loadView() {
        view = NSView()
        view.clipsToBounds = true

        let topBar = NSStackView()
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 8
        topBar.translatesAutoresizingMaskIntoConstraints = false

        backButton.bezelStyle = .rounded
        backButton.controlSize = .small
        topBar.addArrangedSubview(backButton)
        topBar.addArrangedSubview(NSView())
        topBar.addArrangedSubview(contextLabel)
        view.addSubview(topBar)

        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        subpageScrollView.hasVerticalScroller = true
        subpageScrollView.drawsBackground = false
        subpageScrollView.borderType = .noBorder
        subpageScrollView.automaticallyAdjustsContentInsets = true
        subpageScrollView.translatesAutoresizingMaskIntoConstraints = false
        subpageScrollView.isHidden = true
        view.addSubview(subpageScrollView)

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.distribution = .fill
        contentStack.spacing = 10
        contentStack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 18, right: 16)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = contentStack

        configureHero()
        configureActions()
        configureSections()
        contentStack.addArrangedSubview(backdropView)
        contentStack.addArrangedSubview(heroCard)
        contentStack.addArrangedSubview(primaryActions)
        contentStack.addArrangedSubview(cleanupLabel)
        cleanupLabel.isHidden = true
        contentStack.addArrangedSubview(actionStack)
        contentStack.addArrangedSubview(statusLabel)
        contentStack.addArrangedSubview(castSkeleton)
        contentStack.addArrangedSubview(sectionsStack)

        let backdropAspect = backdropView.heightAnchor.constraint(equalTo: backdropView.widthAnchor, multiplier: 9.0 / 16.0)
        backdropAspect.priority = .defaultHigh
        NSLayoutConstraint.activate([
            backdropAspect,
            backdropView.heightAnchor.constraint(lessThanOrEqualToConstant: 360),
            backdropView.widthAnchor.constraint(equalTo: heroCard.widthAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 2),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            subpageScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            subpageScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            subpageScrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 2),
            subpageScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            heroCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32),
            primaryActions.widthAnchor.constraint(equalTo: heroCard.widthAnchor),
            actionStack.widthAnchor.constraint(equalTo: heroCard.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32),
            castSkeleton.widthAnchor.constraint(equalTo: heroCard.widthAnchor),
            sectionsStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32)
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        apply(seed: seed, metadata: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshPersonalActions), name: CargoCoordinator.didChange, object: coordinator
        )
        loadMetadata()
        loadRatings()
        watchScreens()
    }

    /// The primary button names the screen that plays the title, so it follows the screens. The loop
    /// ends when the page goes away.
    private func watchScreens() {
        screenWatchTask?.cancel()
        screenWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                guard view.window?.isVisible == true else { continue }
                let holdings = coordinator.screenPlayers.map {
                    "\($0.screenID)|\($0.screenName)|\($0.status.rawValue)|\($0.inFront)|\($0.libraryItemID ?? "")"
                }
                guard holdings != screenHoldings else { continue }
                screenHoldings = holdings
                refreshPrimaryAction()
                primaryActions.refreshLayout()
            }
        }
    }

    private func configureHero() {
        heroCard.material = .contentBackground
        heroCard.blendingMode = .withinWindow
        heroCard.state = .active
        heroCard.wantsLayer = true
        heroCard.layer?.cornerRadius = 12
        heroCard.layer?.masksToBounds = true
        heroCard.setContentHuggingPriority(.required, for: .vertical)
        heroCard.setContentCompressionResistancePriority(.required, for: .vertical)
        heroCard.translatesAutoresizingMaskIntoConstraints = false

        backdropView.imageScaling = .scaleProportionallyUpOrDown
        backdropView.wantsLayer = true
        backdropView.layer?.cornerRadius = 12
        backdropView.layer?.masksToBounds = true
        backdropView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        backdropView.isHidden = true

        // The artwork plays the trailer, as on iPhone and Apple TV.
        trailerButton.bezelStyle = .push
        trailerButton.controlSize = .large
        trailerButton.image = Theme.symbol("play.fill", pointSize: 12, weight: .semibold)
        trailerButton.imagePosition = .imageLeading
        trailerButton.setAccessibilityLabel(CargoTrailerPlay.accessibilityLabel)
        trailerButton.target = self
        trailerButton.action = #selector(openTrailer)
        trailerButton.isHidden = true
        trailerButton.translatesAutoresizingMaskIntoConstraints = false
        backdropView.addSubview(trailerButton)
        NSLayoutConstraint.activate([
            trailerButton.centerXAnchor.constraint(equalTo: backdropView.centerXAnchor),
            trailerButton.centerYAnchor.constraint(equalTo: backdropView.centerYAnchor),
        ])
        trailerClick.isEnabled = false
        backdropView.addGestureRecognizer(trailerClick)

        titleLabel.font = .systemFont(ofSize: 26, weight: .bold)
        logoView.imageScaling = .scaleProportionallyDown
        logoView.imageAlignment = .alignLeft
        logoView.isHidden = true
        logoView.setAccessibilityRole(.staticText)
        logoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logoView.heightAnchor.constraint(equalToConstant: 72),
            logoView.widthAnchor.constraint(equalToConstant: 360)
        ])
        originalTitleLabel.isHidden = true
        originalTitleLabel.preferredMaxLayoutWidth = 520

        let baseTaglineFont = Theme.LabelStyle.body.font
        taglineLabel.font = NSFontManager.shared.convert(baseTaglineFont, toHaveTrait: .italicFontMask)
        taglineLabel.isHidden = true
        taglineLabel.preferredMaxLayoutWidth = 520

        ratingsView.isHidden = true
        metadataLabel.preferredMaxLayoutWidth = 520
        genreLabel.preferredMaxLayoutWidth = 520
        overviewLabel.preferredMaxLayoutWidth = 520
        overviewLabel.setContentHuggingPriority(.defaultLow, for: .vertical)
        overviewLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        awardsLabel.isHidden = true
        awardsLabel.preferredMaxLayoutWidth = 520
        provenanceLabel.isHidden = true
        provenanceLabel.isSelectable = true
        provenanceLabel.allowsEditingTextAttributes = true
        provenanceLabel.preferredMaxLayoutWidth = 520

        let copyStack = NSStackView(views: [
            logoView,
            titleLabel,
            originalTitleLabel,
            taglineLabel,
            metadataLabel,
            ratingsView,
            genreLabel,
            factsSkeleton,
            overviewLabel,
            synopsisSkeleton,
            provenanceLabel,
            awardsLabel
        ])
        copyStack.orientation = .vertical
        copyStack.alignment = .leading
        copyStack.spacing = 5
        copyStack.setCustomSpacing(9, after: genreLabel)
        copyStack.translatesAutoresizingMaskIntoConstraints = false
        factsSkeleton.widthAnchor.constraint(equalTo: copyStack.widthAnchor).isActive = true
        synopsisSkeleton.widthAnchor.constraint(equalTo: copyStack.widthAnchor).isActive = true

        heroHeatmapView.isHidden = true
        heroHeatmapView.translatesAutoresizingMaskIntoConstraints = false
        heroHeatmapView.setContentHuggingPriority(.required, for: .horizontal)
        heroHeatmapView.setContentCompressionResistancePriority(.required, for: .horizontal)

        let heroSplit = NSStackView(views: [copyStack, heroHeatmapView])
        heroSplit.orientation = .horizontal
        heroSplit.alignment = .top
        heroSplit.distribution = .fill
        heroSplit.spacing = 16
        heroSplit.translatesAutoresizingMaskIntoConstraints = false

        heroCard.addSubview(heroSplit)
        NSLayoutConstraint.activate([
            heroSplit.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor, constant: 16),
            heroSplit.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor, constant: -16),
            heroSplit.topAnchor.constraint(equalTo: heroCard.topAnchor, constant: 14),
            heroSplit.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor, constant: -14)
        ])
    }

    private func configureActions() {
        for button in [shareEpisodeTheaterButton, sendButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        shareEpisodeTheaterButton.target = self
        shareEpisodeTheaterButton.action = #selector(shareEpisodeInTheater)
        sendButton.target = self
        sendButton.action = #selector(sendToPutIO)

        // The prominent push button: Return runs it.
        primaryButton.bezelStyle = .push
        primaryButton.controlSize = .regular
        primaryButton.keyEquivalent = "\r"
        primaryButton.imagePosition = .imageLeading
        primaryButton.target = self
        primaryButton.action = #selector(runPrimaryAction(_:))

        watchStatusButton.bezelStyle = .push
        watchStatusButton.controlSize = .regular
        watchStatusButton.title = ""
        watchStatusButton.image = Theme.symbol("bookmark", pointSize: 13, weight: .medium)
        watchStatusButton.imagePosition = .imageOnly
        watchStatusButton.isHidden = true
        watchStatusButton.setAccessibilityLabel(CargoTitleMenu.watchStatusTitle)
        watchStatusButton.toolTip = CargoTitleMenu.watchStatusTitle
        watchStatusButton.target = self
        watchStatusButton.action = #selector(showWatchStatusMenu(_:))

        moreButton.bezelStyle = .push
        moreButton.controlSize = .regular
        moreButton.title = ""
        moreButton.image = Theme.symbol("ellipsis.circle", pointSize: 13, weight: .medium)
        moreButton.imagePosition = .imageOnly
        moreButton.setAccessibilityLabel("More Title Actions")
        moreButton.toolTip = "More Title Actions"
        moreButton.target = self
        moreButton.action = #selector(showMoreMenu(_:))
    }

    private func configureSections() {
        sectionsStack.orientation = .vertical
        sectionsStack.alignment = .leading
        sectionsStack.spacing = 12
        sectionsStack.translatesAutoresizingMaskIntoConstraints = false
    }

    private func loadMetadata() {
        guard seed.releaseReference == nil, seed.bookmarkHit == nil, seed.imdbLiteKey == nil,
              resolvedIMDbID == nil, coordinator.hasTMDBKey else { return }

        beginLoadingDetails()
        requestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { finishLoadingDetails() }
            do {
                let metadata = try await coordinator.fetchDiscoverMetadata(
                    title: seed.title,
                    year: seed.year,
                    type: seed.kind.tmdbType,
                    imdbID: seed.imdbID
                )
                guard !Task.isCancelled else { return }
                tmdbMetadata = metadata
                apply(seed: seed, metadata: metadata)
                loadRatings()
                statusLabel.stringValue = ""
                statusLabel.isHidden = true
            } catch {
                statusLabel.stringValue = "Showing Chill catalog data · TMDB lookup failed: \(error.localizedDescription)"
            }
        }
    }

    private func loadRatings() {
        guard coordinator.hasOMDBKey, let imdbID = resolvedIMDbID else { return }
        ratingsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ratings = try await coordinator.fetchDiscoverRatings(imdbID: imdbID)
                guard !Task.isCancelled else { return }
                applyRatings(ratings)
            } catch {
                // Ratings are supplementary; a missing or expired OMDb lookup
                // should never prevent the TMDB title page from rendering.
            }
        }
    }

    private func apply(seed: DiscoverTitle, metadata: TMDBMetadata?) {
        let title = metadata?.title.isEmpty == false ? metadata!.title : seed.title
        titleLabel.stringValue = CargoNeutralizer.shown(title)
        contextLabel.stringValue = seed.releaseReference != nil && seed.releaseReference?.mediaType == nil
            ? CargoIMDbLiteMediaType.all.noun : (seed.kind == .series ? CargoIMDbLiteMediaType.tv : .movie).noun
        var facts: [String] = []
        if let year = metadata?.year ?? seed.year { facts.append(String(year)) }
        if seed.kind == .series, let count = metadata?.episodeCounts.count, count > 0 {
            facts.append("\(count) seasons")
        }
        if let context = seed.context { facts.append(context) }
        metadataLabel.stringValue = facts.joined(separator: "  ·  ")

        updateRatingsLabel()

        let genres = seed.genres
        genreLabel.stringValue = genres.isEmpty ? seed.networks.joined(separator: "  ·  ") : genres.joined(separator: "  ·  ")
        genreLabel.isHidden = genreLabel.stringValue.isEmpty
        overviewLabel.stringValue = metadata?.overview ?? seed.overview ?? "No synopsis available."
        updateDetailSkeleton()

        shareEpisodeTheaterButton.isHidden = onShareEpisodeInTheater == nil
        sendButton.isHidden = onSend == nil
        refreshPersonalActions()
        updateActionLayout()

        rebuildDetailSections(metadata: metadata)
        if let imdbLiteTitle {
            applyIMDbLitePresentation(imdbLiteTitle)
        }
        loadIMDbLiteEnrichmentIfNeeded()
    }

    private func applyRatings(_ ratings: OMDBRatings) {
        omdbRatings = ratings
        updateRatingsLabel()
    }

    private func updateRatingsLabel() {
        var ratings = imdbLiteTitle.map(CargoTitleRatings.ratings(for:)) ?? []
        if ratings.isEmpty {
            ratings = CargoTitleRatings.ratings(
                imdb: omdbRatings?.imdbRating, rottenTomatoes: omdbRatings?.rottenTomatoes,
                metacritic: omdbRatings?.metacritic, tmdb: tmdbMetadata?.voteAverage ?? seed.rating,
                tmdbVotes: tmdbMetadata?.voteCount
            )
        }
        let enrichment = imdbLiteTitle?.enrichment
        ratingsView.rootView = CargoRatingChipsView(
            ratings: ratings,
            histogram: enrichment?.histogram,
            assessments: enrichment?.assessments ?? [],
            awards: enrichment?.awards ?? [],
            contentAdvisory: enrichment?.contentAdvisory,
            postCreditsScene: enrichment?.postCreditsScene
        )
        ratingsView.isHidden = ratings.isEmpty && (enrichment?.isEmpty ?? true)
    }

    private func rebuildDetailSections(metadata: TMDBMetadata?) {
        sectionsStack.arrangedSubviews.forEach {
            sectionsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        defer { onContentChanged?() }

        // Which film lists hold the title, and where: "IMDb Top 250 · #12".
        for membership in coordinator.filmListMemberships(of: coordinator.titleState(for: personalTitle)?.ref) {
            let label = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
            label.stringValue = membership.line
            sectionsStack.addArrangedSubview(label)
        }

        // An owned Library title that Cargo can play skips availability.
        let showsAvailability = coordinator.titleState(for: personalTitle)
            .map { CargoTitleAvailability.showsOnTitlePage(state: $0) } ?? (matchingLibraryItem(metadata: metadata) == nil)
        if let availability, showsAvailability {
            let chips = NSHostingView(rootView: CargoProviderChipsView(chips: availability.chips()))
            sectionsStack.addArrangedSubview(chips)
        }

        // A movie in the Library shows quiet format tags here; the raw filename sits in Details below.
        let libraryItem = matchingLibraryItem(metadata: metadata)
        if let libraryItem, libraryItem.kind != .show,
           let format = coordinator.libraryFiles(itemID: libraryItem.id)?.titleFormat,
           !format.badges.isEmpty {
            let tags = NSHostingView(rootView: CargoFormatTagsView(format: format))
            sectionsStack.addArrangedSubview(tags)
        }

        if isSeries {
            if let heatmap = imdbLiteTitle?.enrichment?.episodeHeatmap {
                let years = CargoIMDbLiteSeasonSummary.seasonYears(from: imdbLiteTitle?.seasonSummaries)
                heroHeatmapView.rootView = AnyView(CargoHeroEpisodeHeatmapView(heatmap: heatmap, seasonYears: years))
                heroHeatmapView.isHidden = false
            } else {
                heroHeatmapView.rootView = AnyView(EmptyView())
                heroHeatmapView.isHidden = true
            }
            if let loaded = imdbLiteTitle,
               let summaries = loaded.seasonSummaries,
               !summaries.isEmpty {
                let ownedEpisodesBySeason = (libraryItem?.episodes ?? [:])
                    .mapValues(Set.init)
                let libraryFiles = libraryItem.flatMap { coordinator.libraryFiles(itemID: $0.id) }
                let episodeFileNames = libraryFiles?.episodeFileNames ?? [:]
                let episodeFormatLines = libraryFiles?.formatLines ?? [:]
                let resolvedTMDBID = loaded.tmdbID > 0 ? loaded.tmdbID : (metadata?.tmdbID ?? 0)
                let showTitle = loaded.title.isEmpty ? seed.title : loaded.title
                let seasonsView = CargoSeasonsEpisodesView(
                    tmdbID: resolvedTMDBID,
                    showTitle: showTitle,
                    seasons: summaries,
                    nextEpisode: loaded.nextEpisodeToAir,
                    ownedEpisodesBySeason: ownedEpisodesBySeason,
                    episodeFileNames: episodeFileNames,
                    episodeFormatLines: episodeFormatLines,
                    coordinator: coordinator,
                    personalTitle: personalTitle,
                    onSearchEpisode: { [weak self] query in
                        guard let self else { return }
                        self.onBack()
                        self.coordinator.requestChillSearch(query: query)
                    },
                    onPlayEpisode: { [weak self] id, season, episode, anchor in
                        guard let self,
                              let item = coordinator.dashboardState.libraryItems.first(where: { $0.id == id })
                        else { return }
                        coordinator.play(item, season: season, episode: episode, from: anchor)
                    }
                )
                sectionsStack.addArrangedSubview(seasonsView)
                seasonsView.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            } else if let metadata, !metadata.episodeCounts.isEmpty {
                let completeness = makeCompletenessSection(metadata: metadata)
                sectionsStack.addArrangedSubview(completeness)
                completeness.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }
        }

        if let imdbLiteTitle {
            let presentation = CargoTitlePresentation(title: imdbLiteTitle)

            if !presentation.genreOptions.isEmpty {
                let buttons = presentation.genreOptions.map { genre in
                    let button = ActionButton(title: genre.name) { [weak self] in
                        guard let self else { return }
                        NotificationCenter.default.post(
                            name: .cargoDiscoverGenreRequested, object: coordinator, userInfo: ["genre": genre]
                        )
                    }
                    button.bezelStyle = .rounded
                    button.controlSize = .small
                    return button
                }
                let flow = CargoWrappingView(views: buttons)
                sectionsStack.addArrangedSubview(flow)
                flow.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }

            for section in presentation.creditSections {
                let strip = CargoPersonStripView(
                    title: section.title,
                    members: section.members,
                    onSelect: onPersonSelected
                )
                sectionsStack.addArrangedSubview(strip)
                strip.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }

            if !presentation.creditSections.contains(where: { $0.id == "director-or-creator" }),
               !imdbLiteTitle.directorOrCreator.isEmpty {
                let heading = Theme.label("Director / Creator", style: .sectionHeader)
                let names = Theme.label(imdbLiteTitle.directorOrCreator.joined(separator: ", "), style: .body, color: .secondaryLabelColor, wraps: true)
                let stack = NSStackView(views: [heading, names])
                stack.orientation = .vertical
                stack.alignment = .leading
                stack.spacing = 4
                sectionsStack.addArrangedSubview(stack)
            }

            if !(availability != nil && showsAvailability),
               !presentation.streamingProviders.isEmpty || !presentation.rentOrBuyProviders.isEmpty {
                let watchSection = makeWhereToWatchSection(
                    streaming: presentation.streamingProviders,
                    rentOrBuy: presentation.rentOrBuyProviders
                )
                sectionsStack.addArrangedSubview(watchSection)
                watchSection.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }

            if let libraryItem, libraryItem.kind != .show,
               let fileName = CargoLibraryFiles.fileName(ofPath: libraryItem.relativePath) {
                let fileLabel = Theme.label("File: \(fileName)", style: .detail, color: .secondaryLabelColor, wraps: true)
                fileLabel.isSelectable = true
                sectionsStack.addArrangedSubview(fileLabel)
            }

            if let networks = imdbLiteTitle.networks, !networks.isEmpty {
                let networksSection = makeNetworksSection(networks: networks)
                sectionsStack.addArrangedSubview(networksSection)
                networksSection.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }

            addSubpageRows()

            if let recs = imdbLiteTitle.recommendations, !recs.isEmpty {
                let strip = RecommendationStripView(
                    recommendations: recs,
                    marks: { [coordinator] hit in coordinator.titleMarks(for: hit.personalTitle, inLibrary: hit.libraryItemID != nil) },
                    onSelect: onTitleSelected
                )
                sectionsStack.addArrangedSubview(strip)
                strip.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }
        } else {
            addSubpageRows()
        }
    }

    /// Adds the Trivia, Connections and Production Companies rows, and starts the trivia and connections
    /// loads once per IMDb ID.
    private func addSubpageRows() {
        sectionsStack.addArrangedSubview(subpageRows)
        subpageRows.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
        subpageRows.onOpen = { [weak self] page in self?.showSubpage(page) }
        subpageRows.setCount(imdbLiteTitle?.productionCompanies?.count ?? 0, for: .companies)
        loadTrivia()
        loadConnections()
    }

    /// Loads the trivia of a title with an IMDb ID, once per ID, for the Trivia row.
    private func loadTrivia() {
        guard let imdbID = personalTitle?.ref?.imdbID ?? resolvedIMDbID, triviaIMDbID != imdbID else { return }
        triviaIMDbID = imdbID
        trivia = nil
        subpageRows.setCount(0, for: .trivia)
        triviaTask?.cancel()
        triviaTask = Task { @MainActor [weak self] in
            guard let self, let loaded = try? await coordinator.loadTitleTrivia(imdbID: imdbID),
                  !Task.isCancelled, triviaIMDbID == imdbID else { return }
            trivia = loaded
            subpageRows.setCount(loaded.items.count, for: .trivia)
            onContentChanged?()
        }
    }

    /// Loads the connections of a title with an IMDb ID, once per ID, for the Connections row.
    private func loadConnections() {
        guard let imdbID = personalTitle?.ref?.imdbID ?? resolvedIMDbID, connectionsIMDbID != imdbID else { return }
        connectionsIMDbID = imdbID
        connections = nil
        subpageRows.setCount(0, for: .connections)
        connectionsTask?.cancel()
        connectionsTask = Task { @MainActor [weak self] in
            guard let self, let loaded = try? await coordinator.loadTitleConnections(imdbID: imdbID),
                  !Task.isCancelled, connectionsIMDbID == imdbID else { return }
            connections = loaded
            subpageRows.setCount(loaded.itemCount, for: .connections)
            onContentChanged?()
        }
    }

    /// Shows the page of a row in place of the title page. Back returns to the title page.
    private func showSubpage(_ page: CargoTitleSubpage) {
        let content: NSView
        switch page {
        case .trivia:
            guard let trivia else { return }
            content = CargoTriviaPageView(trivia: trivia)
        case .connections:
            guard let connections else { return }
            content = CargoConnectionsPageView(
                connections: connections,
                onOpen: onTitleSelected == nil ? nil : { [weak self] imdbID in self?.openConnection(imdbID: imdbID) }
            )
        case .companies:
            content = CargoCompaniesPageView(companies: imdbLiteTitle?.productionCompanies ?? [], onSelect: onCompanySelected)
        }
        let heading = Theme.label(page.title, style: .pageTitle, wraps: true)
        let titleName = Theme.label(displayTitle, style: .body, color: .secondaryLabelColor, wraps: true)
        let stack = NSStackView(views: [heading, titleName, content])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(16, after: titleName)
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 18, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        subpageScrollView.documentView = stack
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: subpageScrollView.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: subpageScrollView.contentView.topAnchor),
            stack.widthAnchor.constraint(equalTo: subpageScrollView.contentView.widthAnchor),
            heading.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -32),
            titleName.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -32),
            content.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -32)
        ])
        openSubpage = page
        scrollView.isHidden = true
        subpageScrollView.isHidden = false
        backButton.title = "Back to \(displayTitle)"
        subpageScrollView.contentView.scroll(to: .zero)
        subpageScrollView.reflectScrolledClipView(subpageScrollView.contentView)
    }

    /// Closes the page of a row and shows the title page again.
    private func closeSubpage() {
        openSubpage = nil
        subpageScrollView.isHidden = true
        subpageScrollView.documentView = nil
        scrollView.isHidden = false
        backButton.title = backButtonTitle
    }

    /// The title name of the page: the loaded title, else the seed.
    private var displayTitle: String {
        if let name = imdbLiteTitle?.title, !name.isEmpty { return name }
        return seed.title
    }

    /// Opens the title page of a connected title. A title that is not a movie or a show stays closed.
    private func openConnection(imdbID: String) {
        openConnectionTask?.cancel()
        openConnectionTask = Task { @MainActor [weak self] in
            guard let self,
                  let title = try? await coordinator.imdbLiteTitle(key: imdbID),
                  !Task.isCancelled, let hit = title.searchHit else { return }
            onTitleSelected?(hit)
        }
    }

    private func loadIMDbLiteEnrichmentIfNeeded() {
        guard imdbLiteTitle == nil, enrichmentTask == nil else { return }
        let key = seed.bookmarkHit?.id ?? seed.imdbLiteKey
            ?? tmdbMetadata.map { "tmdb:\($0.mediaType.rawValue):\($0.tmdbID)" }
            ?? resolvedIMDbID
        let reference = seed.releaseReference
        guard key != nil || reference != nil else { return }
        beginLoadingDetails()
        enrichmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { finishLoadingDetails() }
            var resolvedKey = key
            if resolvedKey == nil, let reference,
               let page = try? await coordinator.imdbLiteSearch(reference.searchRequest) {
                resolvedKey = reference.uniqueHit(in: page)?.id
            }
            guard let resolvedKey, !Task.isCancelled,
                  let loaded = try? await coordinator.imdbLiteTitle(key: resolvedKey), !Task.isCancelled else { return }
            self.imdbLiteTitle = loaded
            self.loadAvailability(for: loaded)
            self.applyIMDbLitePresentation(loaded)
            self.rebuildDetailSections(metadata: self.tmdbMetadata)
            self.refreshPersonalActions()
        }
    }

    private func loadAvailability(for loaded: CargoIMDbLiteTitle) {
        guard loaded.tmdbID > 0, loaded.mediaType == "movie" || loaded.mediaType == "tv" else { return }
        let key = "tmdb:\(loaded.mediaType):\(loaded.tmdbID)"
        Task { @MainActor [weak self] in
            guard let self, let found = try? await coordinator.availability(key: key), !Task.isCancelled else { return }
            self.availability = found
            self.rebuildDetailSections(metadata: self.tmdbMetadata)
        }
    }

    private func beginLoadingDetails() {
        pendingDetailRequests += 1
        updateDetailSkeleton()
    }

    private func finishLoadingDetails() {
        pendingDetailRequests -= 1
        updateDetailSkeleton()
    }

    private func updateDetailSkeleton() {
        let isLoading = pendingDetailRequests > 0 && imdbLiteTitle == nil
        let synopsis = tmdbMetadata?.overview ?? seed.overview
        let hasSynopsis = synopsis?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        backdropView.isHidden = !isLoading && imdbLiteTitle?.backdropURL.flatMap(URL.init(string:)) == nil && !hasTrailer
        factsSkeleton.isHidden = !isLoading
        synopsisSkeleton.isHidden = !isLoading || hasSynopsis
        overviewLabel.isHidden = isLoading && !hasSynopsis
        castSkeleton.isHidden = !isLoading
    }

    /// Shows the clear logo in place of the title text when it reads on this appearance.
    private func applyLogo(_ url: URL?, title: String) {
        guard url != logoURL else { return }
        logoURL = url
        logoTask?.cancel()
        logoView.isHidden = true
        titleLabel.isHidden = false
        guard let url else { return }
        logoTask = Task { @MainActor [weak self] in
            guard let logo = await CargoTitleLogoLoader.shared.logo(at: url), !Task.isCancelled, let self else { return }
            let isDark = self.view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            guard logo.isLegible(onDarkBackground: isDark) else { return }
            let image = NSImage(cgImage: logo.image, size: NSSize(width: logo.image.width, height: logo.image.height))
            self.logoView.image = image
            self.logoView.setAccessibilityLabel(title)
            self.logoView.toolTip = title
            self.logoView.isHidden = false
            self.titleLabel.isHidden = true
        }
    }

    private var isSeries: Bool {
        imdbLiteTitle.map { $0.mediaType == "tv" } ?? (seed.kind == .series)
    }

    private func applyIMDbLitePresentation(_ loaded: CargoIMDbLiteTitle) {
        let presentation = CargoTitlePresentation(title: loaded)
        titleLabel.stringValue = CargoNeutralizer.shown(loaded.title)
        contextLabel.stringValue = (isSeries ? CargoIMDbLiteMediaType.tv : .movie).noun
        applyLogo(loaded.logoURL.flatMap(URL.init(string:)), title: loaded.title)

        if let url = loaded.backdropURL.flatMap(URL.init(string:)) {
            loadPoster(url, into: backdropView)
            backdropView.isHidden = false
        } else if loaded.trailerURL != nil {
            // No backdrop: the poster carries the trailer button, as on iPhone.
            loadPoster(loaded.posterURL.flatMap(URL.init(string:)) ?? seed.posterURL, into: backdropView)
            backdropView.isHidden = false
        }
        trailerButton.isHidden = loaded.trailerURL == nil
        trailerClick.isEnabled = loaded.trailerURL != nil

        if let originalTitle = presentation.displayOriginalTitle {
            originalTitleLabel.stringValue = originalTitle
            originalTitleLabel.isHidden = false
        } else {
            originalTitleLabel.stringValue = ""
            originalTitleLabel.isHidden = true
        }

        if let tagline = presentation.tagline {
            taglineLabel.stringValue = tagline
            taglineLabel.isHidden = false
        } else {
            taglineLabel.stringValue = ""
            taglineLabel.isHidden = true
        }

        if !presentation.factPills.isEmpty {
            let isMovie = loaded.mediaType.caseInsensitiveCompare("tv") != .orderedSame
            let ends = isMovie ? CargoTitleFacts.endsAt(minutes: loaded.runtimeMinutes) : nil
            metadataLabel.stringValue = (presentation.factPills + [ends, seed.context].compactMap { $0 })
                .joined(separator: "  ·  ")
        }

        updateRatingsLabel()

        if !presentation.genreOptions.isEmpty {
            genreLabel.isHidden = true
        } else if genreLabel.isHidden, let genres = loaded.genres, !genres.isEmpty {
            genreLabel.stringValue = genres.joined(separator: "  ·  ")
            genreLabel.isHidden = false
        }

        if (tmdbMetadata?.overview ?? seed.overview)?.isEmpty != false,
           let loadedOverview = loaded.overview,
           !loadedOverview.isEmpty {
            overviewLabel.stringValue = loadedOverview
        }

        if let awards = presentation.awards, presentation.majorAwards.isEmpty {
            awardsLabel.stringValue = awards
            awardsLabel.isHidden = false
        } else {
            awardsLabel.stringValue = ""
            awardsLabel.isHidden = true
        }

        refreshPersonalActions()
        updateActionLayout()
    }

    private func updateActionLayout() {
        primaryActions.refreshLayout()
        actionStack.isHidden = actionStack.subviews.allSatisfy(\.isHidden)
        actionStack.refreshLayout()
    }

    private var personalTitle: CargoPersonalTitle? {
        if let hit = resolvedBookmarkHit {
            return .init(mediaType: hit.mediaType, tmdbID: hit.tmdbID, imdbID: hit.imdbID, title: hit.title, year: hit.year)
        }
        guard let imdbID = resolvedIMDbID else { return nil }
        return .init(mediaType: isSeries ? .tv : .movie, tmdbID: nil, imdbID: imdbID, title: seed.title, year: seed.year)
    }

    @objc private func refreshPersonalActions() {
        refreshPrimaryAction()
        refreshProvenance()
        refreshCleanup()
        primaryActions.refreshLayout()
    }

    /// The clean-up line of a title in the library. Keep Forever is in the More menu.
    private func refreshCleanup() {
        let cleanup = coordinator.dashboardLibraryCleanup
        let libraryItem = matchingLibraryItem(metadata: tmdbMetadata)
        let line = personalTitle == nil ? nil : libraryItem.flatMap { cleanup?.pageLine(forLibraryItem: $0.id) }
        cleanupLabel.stringValue = line ?? ""
        cleanupLabel.isHidden = line == nil
    }

    private var hasTrailer: Bool { imdbLiteTitle?.trailerURL != nil }

    /// The page actions from `CargoTitleMenu.pageRow`, with what only this page can run.
    private var pageActions: CargoMacTitlePageActions {
        let libraryItem = matchingLibraryItem(metadata: tmdbMetadata)
        var handlers: [CargoTitleAction: @MainActor () -> Void] = [
            .findReleases: { [weak self] in self?.searchReleases() }
        ]
        if let libraryItem, libraryItem.kind == .movie,
           let better = CargoBetterRelease(files: coordinator.libraryFiles(itemID: libraryItem.id)) {
            handlers[.findBetter] = { [weak self] in self?.openReleaseSearch(better: better) }
        }
        if onShareInTheater != nil { handlers[.shareInTheater] = { [weak self] in self?.shareInTheater() } }
        if isSeries, subscriptionIsAvailable {
            handlers[.follow] = { [weak self] in self?.toggleSubscription() }
        }
        let playTitle = libraryItem.map { coordinator.nextUp(for: $0).playTitle(isSeries: $0.kind == .show) }
        var stage = CargoTitleStage.none
        if libraryItem == nil, let hit = resolvedBookmarkHit { stage = coordinator.titleStage(for: hit) }
        return coordinator.titlePageActions(
            for: personalTitle, hit: resolvedBookmarkHit, libraryItemID: libraryItem?.id, stage: stage,
            playTitle: playTitle, handlers: handlers
        )
    }

    private func refreshPrimaryAction() {
        let actions = pageActions
        if let primary = actions.primary {
            primaryAction = primary.action
            primaryButton.isHidden = false
            primaryButton.isEnabled = !actions.isWorking
            primaryButton.title = primary.title
            primaryButton.image = Theme.symbol(primary.symbolName, pointSize: 12, weight: .medium)
            primaryButton.toolTip = actions.isWorking
                ? "Cargo is moving this title to your Library. Play appears here when it is ready."
                : primary.action == .get ? "Find releases for this title" : nil
        } else {
            primaryButton.isHidden = true
        }
        // The More button shows only when its menu has an item.
        moreButton.isHidden = actions.more.isEmpty
        if let watchStatus = actions.watchStatus {
            watchStatusButton.isHidden = false
            watchStatusButton.image = Theme.symbol(watchStatus.symbolName, pointSize: 13, weight: .medium)
        } else {
            watchStatusButton.isHidden = true
        }
    }

    @objc private func runPrimaryAction(_ sender: NSButton) {
        switch primaryAction {
        case .play, .open:
            // Another screen holds the title: the button is its remote.
            if let screen = pageActions.playingOn {
                showScreenMenu(screen, from: sender)
                return
            }
            guard let item = matchingLibraryItem(metadata: tmdbMetadata) else { return }
            let next = coordinator.nextUp(for: item)
            if item.kind == .show {
                // A series plays the episode the button names.
                guard let episode = next.episode else { return }
                coordinator.play(item, season: episode.season, episode: episode.episode, from: sender)
            } else {
                coordinator.play(item, from: sender)
            }
        default:
            searchReleases()
        }
    }

    /// The Now Playing controls of the screen.
    private func showScreenMenu(_ screen: CargoRemotePlayerState, from sender: NSButton) {
        let menu = NSMenu()
        coordinator.nowPlayingMenuItems(for: screen).forEach(menu.addItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func showWatchStatusMenu(_ sender: NSButton) {
        guard let actions = pageActions.watchStatus?.actions else { return }
        let menu = NSMenu(rowActions: actions)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func showMoreMenu(_ sender: NSButton) {
        let menu = NSMenu(rowActions: pageActions.more)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    private func makeWhereToWatchSection(
        streaming: [CargoIMDbLiteWatchProvider],
        rentOrBuy: [CargoIMDbLiteWatchProvider]
    ) -> NSView {
        let heading = Theme.label("Where to Watch", style: .sectionHeader)
        let stack = NSStackView(views: [heading])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        if !streaming.isEmpty {
            let subheading = Theme.label("Stream", style: .detail, color: .secondaryLabelColor)
            let flow = CargoWrappingView(views: streaming.map { ChipView(text: $0.name) })
            stack.addArrangedSubview(subheading)
            stack.addArrangedSubview(flow)
            flow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        if !rentOrBuy.isEmpty {
            let subheading = Theme.label("Rent & Buy", style: .detail, color: .secondaryLabelColor)
            let flow = CargoWrappingView(views: rentOrBuy.map { ChipView(text: $0.name) })
            stack.addArrangedSubview(subheading)
            stack.addArrangedSubview(flow)
            flow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        return stack
    }

    private func makeNetworksSection(networks: [String]) -> NSView {
        let heading = Theme.label("Networks", style: .sectionHeader)
        let flow = CargoWrappingView(views: networks.map { ChipView(text: $0) })
        let stack = NSStackView(views: [heading, flow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        flow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func makeCompletenessSection(metadata: TMDBMetadata) -> NSView {
        let counts = metadata.episodeCounts
            .filter { $0.value > 0 }
            .sorted { $0.key < $1.key }
        let libraryItem = matchingLibraryItem(metadata: metadata)
        let ownedEpisodes = libraryItem?.episodes ?? [:]
        let total = counts.reduce(0) { $0 + $1.value }
        let owned = counts.reduce(0) { result, season in
            result + Set(ownedEpisodes[season.key] ?? []).filter { (1...season.value).contains($0) }.count
        }

        let heading = Theme.label("Completeness", style: .sectionHeader)
        let summary = Theme.label(
            libraryItem == nil
                ? "No matching show in your library"
                : "\(owned) of \(total) episodes on disk",
            style: .detail,
            color: .secondaryLabelColor
        )
        let legend = Theme.label("● On disk    ○ Missing", style: .caption, color: .secondaryLabelColor)
        let grid = EpisodeCompletenessGrid(seasonCounts: counts, ownedEpisodes: ownedEpisodes)

        let stack = NSStackView(views: [heading, summary, legend, grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(8, after: legend)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func matchingLibraryItem(metadata: TMDBMetadata?) -> LibraryItem? {
        let state = coordinator.dashboardState
        let kind: LibraryItem.Kind = isSeries ? .show : .movie
        let items = state.libraryItems.filter { $0.kind == kind }
        if let id = seed.libraryItemID ?? seed.bookmarkHit?.libraryItemID,
           let item = items.first(where: { $0.id == id }) {
            return item
        }
        let tmdbID = imdbLiteTitle?.tmdbID ?? seed.bookmarkHit?.tmdbID ?? metadata?.tmdbID
        if let tmdbID {
            return items.first { state.metadata[$0.id]?.tmdbID == tmdbID }
        }
        let mediaType: CargoIMDbLiteMediaType = isSeries ? .tv : .movie
        let reference = CargoTitleReference(
            title: metadata?.title ?? seed.title, year: metadata?.year ?? seed.year, mediaType: mediaType
        )
        let matches = items.filter { reference.matches(title: $0.title, year: $0.year, mediaType: mediaType) }
        return matches.count == 1 ? matches.first : nil
    }

    private func loadPoster(_ url: URL?, into imageView: NSImageView) {
        guard let url else {
            imageView.image = Theme.symbol("film", pointSize: 32, weight: .light)
            return
        }
        Task { @MainActor [weak imageView] in
            let image = await PosterCache.shared.image(for: url)
            guard let imageView else { return }
            imageView.image = image ?? Theme.symbol("film", pointSize: 32, weight: .light)
        }
    }

    private var resolvedIMDbID: String? {
        if let id = tmdbMetadata?.imdbID ?? imdbLiteTitle?.imdbID ?? seed.imdbID, id.hasPrefix("tt") { return id }
        guard let value = seed.externalURL?.absoluteString,
              let range = value.range(of: "tt[0-9]+", options: .regularExpression)
        else { return nil }
        return String(value[range])
    }

    @objc private func back() {
        if openSubpage != nil {
            closeSubpage()
        } else {
            onBack()
        }
    }

    /// Opens Find Releases in its own window. The page stays open, so its primary button follows the
    /// release through Put.io and the copy, and turns into Play.
    @objc private func searchReleases() { openReleaseSearch(better: nil) }

    /// Find Better Release is the same window, narrowed to releases that beat the file in the Library.
    private func openReleaseSearch(better: CargoBetterRelease?) {
        let query = imdbLiteTitle.map { title in
            title.year.map { "\(title.title) \($0)" } ?? title.title
        } ?? seed.searchQuery
        coordinator.requestChillSearch(query: query, better: better)
    }

    @objc private func sendToPutIO() { onSend?() }

    @objc private func shareInTheater() { onShareInTheater?() }

    @objc private func shareEpisodeInTheater() { onShareEpisodeInTheater?() }

    private var resolvedBookmarkHit: CargoIMDbLiteSearchHit? {
        if let hit = seed.bookmarkHit { return hit }
        if let metadata = tmdbMetadata {
            let mediaType: CargoIMDbLiteMediaType = metadata.mediaType == .movie ? .movie : .tv
            return CargoIMDbLiteSearchHit(
                tmdbID: metadata.tmdbID,
                imdbID: metadata.imdbID ?? resolvedIMDbID,
                mediaType: mediaType,
                title: metadata.title.isEmpty ? seed.title : metadata.title,
                year: metadata.year ?? seed.year,
                overview: metadata.overview ?? seed.overview,
                posterURL: metadata.posterURL?.absoluteString ?? seed.posterURL?.absoluteString,
                tmdbRating: metadata.voteAverage ?? seed.rating,
                libraryItemID: nil,
                isWatchlisted: false
            )
        }
        if let loaded = imdbLiteTitle, loaded.tmdbID > 0,
           let mediaType = CargoIMDbLiteMediaType(rawValue: loaded.mediaType),
           mediaType == .movie || mediaType == .tv {
            return CargoIMDbLiteSearchHit(
                tmdbID: loaded.tmdbID,
                imdbID: loaded.imdbID,
                mediaType: mediaType,
                title: loaded.title,
                year: loaded.year,
                overview: loaded.overview,
                posterURL: loaded.posterURL,
                tmdbRating: loaded.tmdbRating,
                libraryItemID: nil,
                isWatchlisted: false
            )
        }
        return nil
    }

    /// "From The New York Times, 3 Dec 2026", a link to the page the title was imported from.
    private func refreshProvenance() {
        guard let hit = resolvedBookmarkHit, let provenance = coordinator.listProvenance(forKey: hit.id) else {
            provenanceLabel.isHidden = true
            return
        }
        let text = NSMutableAttributedString(string: provenance.line, attributes: [
            .font: Theme.LabelStyle.detail.font, .foregroundColor: NSColor.secondaryLabelColor
        ])
        if let url = provenance.url { text.addAttribute(.link, value: url, range: NSRange(location: 0, length: text.length)) }
        provenanceLabel.attributedStringValue = text
        provenanceLabel.toolTip = provenance.blurb
        provenanceLabel.isHidden = false
    }

    /// The subscription that follows this title, matched through the merged `CargoTitleRef` of its state.
    private var seriesSubscription: Subscription? {
        guard let title = personalTitle, let ref = coordinator.titleState(for: title)?.ref ?? title.ref else { return nil }
        return coordinator.dashboardSeriesSubscription(matching: ref)
    }

    /// A subscription needs TMDB's ID, so Follow waits for the TMDB lookup.
    private var subscriptionIsAvailable: Bool {
        seriesSubscription != nil
            || ((tmdbMetadata != nil || imdbLiteTitle != nil) && resolvedIMDbID != nil)
    }

    @objc private func toggleSubscription() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let existing = seriesSubscription {
                    try await coordinator.unsubscribe(id: existing.id)
                } else if let tmdbID = imdbLiteTitle?.tmdbID ?? tmdbMetadata?.tmdbID, let imdbID = resolvedIMDbID {
                    try await coordinator.subscribeSeries(
                        imdbID: imdbID, tmdbID: tmdbID, title: imdbLiteTitle?.title ?? tmdbMetadata?.title ?? seed.title,
                        year: imdbLiteTitle?.year ?? tmdbMetadata?.year ?? seed.year
                    )
                }
            } catch {
                NSAlert(error: error).runModal()
            }
            refreshPersonalActions()
        }
    }

    @objc private func openTrailer() {
        guard let url = imdbLiteTitle?.trailerURL else { return }
        guard let request = CargoTrailerEmbed.playbackRequest(for: url, bundleID: Bundle.main.bundleIdentifier) else { return }
        let trailer = CargoTrailerWindowController(request: request)
        presentAsSheet(trailer)
    }

}

/// The scroll pane and aspect constraint size the backdrop. Image pixels
/// must never contribute a minimum size to the dashboard window.
private final class DiscoverBackdropView: NSImageView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

private final class TitleDetailSkeleton: NSView {
    private let widths: [CGFloat]
    private let vertical: Bool

    init(height: CGFloat, widths: [CGFloat], vertical: Bool = false) {
        self.widths = widths
        self.vertical = vertical
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        var offset: CGFloat = 0
        for width in widths {
            let rect = vertical
                ? NSRect(x: 0, y: bounds.maxY - offset - 12, width: width == 0 ? bounds.width : min(bounds.width, width), height: 12)
                : NSRect(x: offset, y: 0, width: width, height: bounds.height)
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            offset += vertical ? 20 : width + 8
        }
    }
}

@MainActor
private final class CargoTrailerWindowController: NSViewController {
    private let request: URLRequest

    init(request: URLRequest) {
        self.request = request
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.bezelStyle = .rounded
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 450))
        for child in [webView, done] {
            child.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(child)
        }
        NSLayoutConstraint.activate([
            done.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            done.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            webView.topAnchor.constraint(equalTo: done.bottomAnchor, constant: 8),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        preferredContentSize = container.frame.size
        view = container
        webView.load(request)
    }

    @objc private func close() { dismiss(self) }
}

@MainActor
private final class ChipView: NSView {
    init(text: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor

        let label = Theme.label(text, style: .detail, color: .labelColor)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
}

@MainActor
private final class RecommendationStripView: NSView {
    private static let stripHeight: CGFloat = 196

    private let scrollView = CargoStripScrollView()
    private let cardsStack = NSStackView()

    init(
        recommendations: [CargoIMDbLiteSearchHit], marks: (CargoIMDbLiteSearchHit) -> [CargoTitleMark],
        onSelect: ((CargoIMDbLiteSearchHit) -> Void)?
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        let heading = Theme.label("More Like This", style: .sectionHeader)
        heading.setContentCompressionResistancePriority(.required, for: .vertical)
        addSubview(heading)

        cardsStack.orientation = .horizontal
        cardsStack.alignment = .top
        cardsStack.distribution = .fill
        cardsStack.spacing = 12
        cardsStack.translatesAutoresizingMaskIntoConstraints = false
        cardsStack.setHuggingPriority(.required, for: .horizontal)
        cardsStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        for hit in recommendations {
            cardsStack.addArrangedSubview(RecommendationCardView(hit: hit, marks: marks(hit), onSelect: onSelect))
        }

        scrollView.documentView = cardsStack
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: topAnchor),
            heading.leadingAnchor.constraint(equalTo: leadingAnchor),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.heightAnchor.constraint(equalToConstant: Self.stripHeight),

            cardsStack.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            cardsStack.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            cardsStack.heightAnchor.constraint(equalTo: scrollView.contentView.heightAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
private final class RecommendationCardView: NSView, CargoStripCard {
    private static let cardWidth: CGFloat = 92
    private static let posterHeight: CGFloat = 138

    private let hit: CargoIMDbLiteSearchHit
    private let onSelect: ((CargoIMDbLiteSearchHit) -> Void)?
    private let posterView = CargoPosterArtworkView(cornerRadius: 8, placeholderSize: 24)

    private var isInteractive: Bool { onSelect != nil }

    init(hit: CargoIMDbLiteSearchHit, marks: [CargoTitleMark], onSelect: ((CargoIMDbLiteSearchHit) -> Void)?) {
        self.hit = hit
        self.onSelect = onSelect
        super.init(frame: .zero)
        // No hover tooltip (mz): the card shows the title and year. VoiceOver reads them.
        let accessibilityText: String
        translatesAutoresizingMaskIntoConstraints = false

        posterView.load(hit.posterURL.flatMap(URL.init(string:)))
        posterView.marks = marks
        addSubview(posterView)

        let titleLabel = Theme.label(hit.title, style: .rowTitle, lineBreak: .byTruncatingTail, wraps: false)
        titleLabel.font = .systemFont(ofSize: 12, weight: .bold)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        titleLabel.preferredMaxLayoutWidth = Self.cardWidth
        addSubview(titleLabel)

        var constraints: [NSLayoutConstraint] = [
            widthAnchor.constraint(equalToConstant: Self.cardWidth),
            posterView.topAnchor.constraint(equalTo: topAnchor),
            posterView.leadingAnchor.constraint(equalTo: leadingAnchor),
            posterView.trailingAnchor.constraint(equalTo: trailingAnchor),
            posterView.heightAnchor.constraint(equalToConstant: Self.posterHeight),

            titleLabel.topAnchor.constraint(equalTo: posterView.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor)
        ]

        if let year = hit.year {
            let yearLabel = Theme.label(String(year), style: .detail, color: .secondaryLabelColor, lineBreak: .byTruncatingTail, wraps: false)
            yearLabel.setContentCompressionResistancePriority(.required, for: .vertical)
            yearLabel.preferredMaxLayoutWidth = Self.cardWidth
            addSubview(yearLabel)

            constraints.append(contentsOf: [
                yearLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
                yearLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
                yearLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
                yearLabel.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            accessibilityText = "\(hit.title) (\(year))"
        } else {
            constraints.append(titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor))
            accessibilityText = hit.title
        }

        NSLayoutConstraint.activate(constraints)

        if isInteractive {
            let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick))
            addGestureRecognizer(click)
            setAccessibilityRole(.button)
            setAccessibilityLabel(accessibilityText)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isInteractive }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isInteractive {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    @objc private func handleClick() {
        guard isInteractive else { return }
        onSelect?(hit)
    }

    var isActivatable: Bool { isInteractive }

    func activate() { handleClick() }
}

@MainActor
private final class ActionButton: NSButton {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        self.target = self
        self.action = #selector(run)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

@MainActor
private final class EpisodeCompletenessGrid: NSStackView {
    init(seasonCounts: [(key: Int, value: Int)], ownedEpisodes: [Int: [Int]]) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false

        for (season, count) in seasonCounts where count > 0 {
            let owned = Set(ownedEpisodes[season] ?? [])
            let cells = (1...count).map { episode in
                EpisodeCompletenessCell(season: season, episode: episode, isOwned: owned.contains(episode))
            }
            let row = CargoWrappingView(views: cells, horizontalSpacing: 4, verticalSpacing: 4)
            if seasonCounts.count > 1 || season == 0 {
                let name = season == 0 ? "Specials" : "Season \(season)"
                addArrangedSubview(Theme.label(name, style: .detail))
            }
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
private final class EpisodeCompletenessCell: NSView {
    private let episode: Int
    private let isOwned: Bool

    init(season: Int, episode: Int, isOwned: Bool) {
        self.episode = episode
        self.isOwned = isOwned
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 26),
            heightAnchor.constraint(equalToConstant: 26)
        ])
        toolTip = "Season \(season), episode \(episode) · \(isOwned ? "On disk" : "Missing")"
        setAccessibilityLabel(toolTip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        let accent = Theme.accentColor
        let fill = isOwned
            ? accent.withAlphaComponent(0.78)
            : NSColor.controlBackgroundColor.withAlphaComponent(0.72)
        let stroke = isOwned
            ? accent.withAlphaComponent(0.95)
            : NSColor.separatorColor.withAlphaComponent(0.65)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = 1
        path.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: isOwned ? NSColor.white : NSColor.secondaryLabelColor
        ]
        let number = String(episode)
        let size = number.size(withAttributes: attributes)
        number.draw(
            at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2 + 1),
            withAttributes: attributes
        )
    }
}
