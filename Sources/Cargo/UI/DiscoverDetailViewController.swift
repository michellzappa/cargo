import AppKit
import WebKit
import struct CargoRemoteKit.CargoPersonalTitle
import struct CargoRemoteKit.CargoRemotePlayerState
import enum CargoRemoteKit.CargoPersonalCatalogChange
import struct CargoRemoteKit.CargoIMDbLiteCompany
import struct CargoRemoteKit.CargoIMDbLiteSearchHit
import struct CargoRemoteKit.CargoIMDbLiteTitle
import struct CargoRemoteKit.CargoIMDbLiteWatchProvider
import enum CargoRemoteKit.CargoIMDbLiteMediaType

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
    private let backdropView = NSImageView()
    private let factsSkeleton = TitleDetailSkeleton(height: 20, widths: [56, 64, 47])
    private let synopsisSkeleton = TitleDetailSkeleton(height: 52, widths: [0, 0, 144], vertical: true)
    private let castSkeleton = TitleDetailSkeleton(height: 86, widths: [58, 58, 58])
    private let titleLabel = Theme.label(style: .pageTitle, wraps: true)
    private let originalTitleLabel = Theme.label(style: .caption, color: .secondaryLabelColor, wraps: true)
    private let taglineLabel = Theme.label(style: .body, color: .secondaryLabelColor, wraps: true)
    private let metadataLabel = Theme.label(style: .body, color: .secondaryLabelColor, wraps: true)
    private let ratingsLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private let genreLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private let overviewLabel = Theme.label(style: .body, wraps: true)
    private let awardsLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private lazy var primaryActions = CargoWrappingView(views: [searchButton, bookmarkButton, watchTrailerButton])
    private lazy var actionStack = CargoWrappingView(views: [
        playButton, playMenuButton, sendButton, subscribeButton, shareTheaterButton, shareEpisodeTheaterButton
    ])
    private lazy var personalActions = CargoWrappingView(views: [ratingButton, watchedButton])
    private let ratingButton = NSButton(title: "Your Rating", target: nil, action: nil)
    private let watchedButton = CargoWatchedButton()
    private let sectionsStack = NSStackView()
    private let shareTheaterButton = NSButton(title: "Share in Theater…", target: nil, action: nil)
    private let shareEpisodeTheaterButton = NSButton(title: "Share Episode…", target: nil, action: nil)
    private let watchTrailerButton = NSButton(title: "Watch Trailer", target: nil, action: nil)
    private let searchButton = NSButton(title: "Search Releases", target: nil, action: nil)
    private let sendButton = NSButton(title: "Send to Put.io", target: nil, action: nil)
    private let subscribeButton = NSButton(title: "Subscribe", target: nil, action: nil)
    private let bookmarkButton = NSButton(title: "Save to Watchlist", target: nil, action: nil)
    private let playButton = NSButton(title: "Play in Infuse on Apple TV", target: nil, action: nil)
    private let playMenuButton = NSButton(title: "", target: nil, action: nil)
    private let contextLabel = Theme.label(style: .caption, color: .secondaryLabelColor)
    private let statusLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private var tmdbMetadata: TMDBMetadata?
    private var imdbLiteTitle: CargoIMDbLiteTitle?
    private var requestTask: Task<Void, Never>?
    private var ratingsTask: Task<Void, Never>?
    private var enrichmentTask: Task<Void, Never>?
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
    }

    override func loadView() {
        view = NSView()

        let topBar = NSStackView()
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 8
        topBar.translatesAutoresizingMaskIntoConstraints = false

        let backButton = NSButton(title: backButtonTitle, target: self, action: #selector(back))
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
        contentStack.addArrangedSubview(actionStack)
        contentStack.addArrangedSubview(personalActions)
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
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            heroCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32),
            primaryActions.widthAnchor.constraint(equalTo: heroCard.widthAnchor),
            actionStack.widthAnchor.constraint(equalTo: heroCard.widthAnchor),
            personalActions.widthAnchor.constraint(equalTo: heroCard.widthAnchor),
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

        titleLabel.font = .systemFont(ofSize: 26, weight: .bold)
        originalTitleLabel.isHidden = true
        originalTitleLabel.preferredMaxLayoutWidth = 520

        let baseTaglineFont = Theme.LabelStyle.body.font
        taglineLabel.font = NSFontManager.shared.convert(baseTaglineFont, toHaveTrait: .italicFontMask)
        taglineLabel.isHidden = true
        taglineLabel.preferredMaxLayoutWidth = 520

        ratingsLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        ratingsLabel.isHidden = true
        ratingsLabel.preferredMaxLayoutWidth = 520
        metadataLabel.preferredMaxLayoutWidth = 520
        genreLabel.preferredMaxLayoutWidth = 520
        overviewLabel.preferredMaxLayoutWidth = 520
        overviewLabel.setContentHuggingPriority(.defaultLow, for: .vertical)
        overviewLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        awardsLabel.isHidden = true
        awardsLabel.preferredMaxLayoutWidth = 520

        let copyStack = NSStackView(views: [
            titleLabel,
            originalTitleLabel,
            taglineLabel,
            metadataLabel,
            ratingsLabel,
            genreLabel,
            factsSkeleton,
            overviewLabel,
            synopsisSkeleton,
            awardsLabel
        ])
        copyStack.orientation = .vertical
        copyStack.alignment = .leading
        copyStack.spacing = 5
        copyStack.setCustomSpacing(9, after: genreLabel)
        copyStack.translatesAutoresizingMaskIntoConstraints = false
        factsSkeleton.widthAnchor.constraint(equalTo: copyStack.widthAnchor).isActive = true
        synopsisSkeleton.widthAnchor.constraint(equalTo: copyStack.widthAnchor).isActive = true

        heroCard.addSubview(copyStack)
        NSLayoutConstraint.activate([
            copyStack.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor, constant: 16),
            copyStack.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor, constant: -16),
            copyStack.topAnchor.constraint(equalTo: heroCard.topAnchor, constant: 14),
            copyStack.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor, constant: -14)
        ])
    }

    private func configureActions() {
        for button in [
            shareTheaterButton,
            shareEpisodeTheaterButton,
            watchTrailerButton,
            searchButton,
            sendButton,
            bookmarkButton,
            subscribeButton,
            ratingButton
        ] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        shareTheaterButton.image = Theme.symbol("popcorn", pointSize: 12, weight: .medium)
        shareTheaterButton.imagePosition = .imageLeading
        shareTheaterButton.target = self
        shareTheaterButton.action = #selector(shareInTheater)
        shareEpisodeTheaterButton.target = self
        shareEpisodeTheaterButton.action = #selector(shareEpisodeInTheater)
        watchTrailerButton.image = Theme.symbol("play.fill", pointSize: 11, weight: .medium)
        watchTrailerButton.imagePosition = .imageLeading
        watchTrailerButton.target = self
        watchTrailerButton.action = #selector(openTrailer)
        watchTrailerButton.isHidden = true
        playButton.bezelStyle = .rounded
        playButton.controlSize = .small
        playButton.target = self
        playButton.action = #selector(playMovieOnAppleTV)
        playMenuButton.image = Theme.symbol("chevron.down", pointSize: 10, weight: .semibold)
        playMenuButton.imagePosition = .imageOnly
        playMenuButton.bezelStyle = .rounded
        playMenuButton.controlSize = .small
        playMenuButton.target = self
        playMenuButton.action = #selector(showPlayMenu(_:))
        playMenuButton.setAccessibilityLabel("Choose screen")
        searchButton.target = self
        searchButton.action = #selector(searchReleases)
        sendButton.target = self
        sendButton.action = #selector(sendToPutIO)
        bookmarkButton.target = self
        bookmarkButton.action = #selector(toggleBookmark)
        subscribeButton.target = self
        subscribeButton.action = #selector(toggleSubscription)
        for (button, icon) in [(searchButton, "magnifyingglass"), (ratingButton, "star")] {
            button.image = Theme.symbol(icon, pointSize: 12)
            button.imagePosition = .imageLeading
        }
        for button in [searchButton, bookmarkButton, watchTrailerButton] {
            button.controlSize = .regular
            button.bezelStyle = .rounded
        }
        ratingButton.target = self
        ratingButton.action = #selector(showRatingMenu(_:))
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
                statusLabel.stringValue = "Metadata provided by TMDB."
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
        titleLabel.stringValue = title
        contextLabel.stringValue = seed.releaseReference != nil && seed.releaseReference?.mediaType == nil
            ? "Title" : seed.kind == .series ? "Series" : "Movie"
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

        shareTheaterButton.title = seed.kind == .series ? "Share Series in Theater…" : "Share in Theater…"
        shareTheaterButton.isHidden = onShareInTheater == nil
        shareEpisodeTheaterButton.isHidden = onShareEpisodeInTheater == nil
        sendButton.isHidden = onSend == nil
        refreshBookmarkButton()
        refreshSubscribeButton()
        refreshPlaybackButton()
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
        if let loaded = imdbLiteTitle {
            let presentation = CargoTitlePresentation(title: loaded)
            if !presentation.ratings.isEmpty {
                let values = presentation.ratings.map { badge in
                    if let detail = badge.detail, !detail.isEmpty {
                        return "\(badge.source) \(badge.value) (\(detail))"
                    }
                    return "\(badge.source) \(badge.value)"
                }
                ratingsLabel.stringValue = values.joined(separator: "  ·  ")
                ratingsLabel.isHidden = false
                return
            }
        }

        var values: [String] = []
        if let rating = tmdbMetadata?.voteAverage ?? seed.rating, rating > 0 {
            values.append(String(format: "TMDB %.1f/10", rating))
        }
        if let rating = omdbRatings?.imdbRating { values.append(String(format: "IMDb %.1f/10", rating)) }
        if let rating = omdbRatings?.rottenTomatoes { values.append("Rotten Tomatoes \(rating)%") }
        if let rating = omdbRatings?.metacritic { values.append("Metacritic \(rating)/100") }
        ratingsLabel.stringValue = values.joined(separator: "  ·  ")
        ratingsLabel.isHidden = values.isEmpty
    }

    private func rebuildDetailSections(metadata: TMDBMetadata?) {
        sectionsStack.arrangedSubviews.forEach {
            sectionsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        if isSeries {
            if let loaded = imdbLiteTitle,
               let summaries = loaded.seasonSummaries,
               !summaries.isEmpty {
                let ownedEpisodesBySeason = (matchingLibraryItem(metadata: metadata)?.episodes ?? [:])
                    .mapValues(Set.init)
                let resolvedTMDBID = loaded.tmdbID > 0 ? loaded.tmdbID : (metadata?.tmdbID ?? 0)
                let showTitle = loaded.title.isEmpty ? seed.title : loaded.title
                let seasonsView = CargoSeasonsEpisodesView(
                    tmdbID: resolvedTMDBID,
                    showTitle: showTitle,
                    seasons: summaries,
                    nextEpisode: loaded.nextEpisodeToAir,
                    ownedEpisodesBySeason: ownedEpisodesBySeason,
                    coordinator: coordinator,
                    personalTitle: personalTitle,
                    onSearchEpisode: { [weak self] query in
                        guard let self else { return }
                        self.onBack()
                        self.coordinator.requestChillSearch(query: query)
                    },
                    onPlayEpisode: { [weak self] id, season, episode in
                        guard let self else { return }
                        Task { @MainActor [weak self] in
                            await self?.playLibraryEpisodeOnAppleTV(id: id, season: season, episode: episode)
                        }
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

            if !presentation.streamingProviders.isEmpty || !presentation.rentOrBuyProviders.isEmpty {
                let watchSection = makeWhereToWatchSection(
                    streaming: presentation.streamingProviders,
                    rentOrBuy: presentation.rentOrBuyProviders
                )
                sectionsStack.addArrangedSubview(watchSection)
                watchSection.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }

            if let networks = imdbLiteTitle.networks, !networks.isEmpty {
                let networksSection = makeNetworksSection(networks: networks)
                sectionsStack.addArrangedSubview(networksSection)
                networksSection.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }

            if let companies = imdbLiteTitle.productionCompanies, !companies.isEmpty {
                let companiesSection = makeCompaniesSection(companies: companies)
                sectionsStack.addArrangedSubview(companiesSection)
                companiesSection.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }

            if let recs = imdbLiteTitle.recommendations, !recs.isEmpty {
                let strip = RecommendationStripView(recommendations: recs, onSelect: onTitleSelected)
                sectionsStack.addArrangedSubview(strip)
                strip.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            }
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
            self.applyIMDbLitePresentation(loaded)
            self.rebuildDetailSections(metadata: self.tmdbMetadata)
            self.refreshBookmarkButton()
            self.refreshSubscribeButton()
            self.refreshPlaybackButton()
            self.refreshPersonalActions()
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
        backdropView.isHidden = !isLoading && imdbLiteTitle?.backdropURL.flatMap(URL.init(string:)) == nil
        factsSkeleton.isHidden = !isLoading
        synopsisSkeleton.isHidden = !isLoading || hasSynopsis
        overviewLabel.isHidden = isLoading && !hasSynopsis
        castSkeleton.isHidden = !isLoading
    }

    private var isSeries: Bool {
        imdbLiteTitle.map { $0.mediaType == "tv" } ?? (seed.kind == .series)
    }

    private func applyIMDbLitePresentation(_ loaded: CargoIMDbLiteTitle) {
        let presentation = CargoTitlePresentation(title: loaded)
        titleLabel.stringValue = loaded.title
        contextLabel.stringValue = isSeries ? "Series" : "Movie"

        if let url = loaded.backdropURL.flatMap(URL.init(string:)) {
            loadPoster(url, into: backdropView)
            backdropView.isHidden = false
        }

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
            metadataLabel.stringValue = (presentation.factPills + [seed.context].compactMap { $0 })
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

        if let awards = presentation.awards {
            awardsLabel.stringValue = awards
            awardsLabel.isHidden = false
        } else {
            awardsLabel.stringValue = ""
            awardsLabel.isHidden = true
        }

        watchTrailerButton.isHidden = loaded.trailerURL == nil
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
        refreshPlaybackButton()
        guard let title = personalTitle else {
            personalActions.isHidden = true
            return
        }
        personalActions.isHidden = false
        let entry = coordinator.dashboardState.personalCatalog.entry(for: title)
        ratingButton.title = entry?.rating.map { "Your Rating · \($0) / 5" } ?? "Your Rating"
        watchedButton.isHidden = title.mediaType != .movie
        if title.mediaType == .movie { watchedButton.configure(title: title, episode: nil, coordinator: coordinator) }
        personalActions.refreshLayout()
    }

    @objc private func showRatingMenu(_ sender: NSButton) {
        guard let title = personalTitle else { return }
        let rating = coordinator.dashboardState.personalCatalog.entry(for: title)?.rating
        let menu = NSMenu()
        for value in (1...5).reversed() {
            let item = NSMenuItem(title: value == 1 ? "1 star" : "\(value) stars", action: #selector(setRating(_:)), keyEquivalent: "")
            item.target = self
            item.tag = value
            item.state = rating == value ? .on : .off
            menu.addItem(item)
        }
        if rating != nil {
            menu.addItem(.separator())
            let clear = NSMenuItem(title: "Clear Rating", action: #selector(setRating(_:)), keyEquivalent: "")
            clear.target = self
            menu.addItem(clear)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    @objc private func setRating(_ sender: NSMenuItem) {
        guard let title = personalTitle else { return }
        Task { @MainActor in
            do {
                try await coordinator.editPersonalCatalog(.setRating(title: title, rating: sender.tag == 0 ? nil : sender.tag))
            } catch {
                NSAlert(error: error).runModal()
            }
        }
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

    private func makeCompaniesSection(companies: [CargoIMDbLiteCompany]) -> NSView {
        let heading = Theme.label("Production Companies", style: .sectionHeader)
        let itemViews: [NSView] = companies.prefix(10).map { company in
            if let onCompanySelected {
                let button = ActionButton(title: company.name) { onCompanySelected(company) }
                button.bezelStyle = .rounded
                button.controlSize = .small
                return button
            }
            return ChipView(text: company.name)
        }
        let flow = CargoWrappingView(views: itemViews)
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

    private func refreshPlaybackButton() {
        let item = matchingLibraryItem(metadata: tmdbMetadata)
        let hasMetadata = item.flatMap { coordinator.dashboardState.metadata[$0.id] } != nil
        let screens = coordinator.playScreens
        if isSeries || item == nil {
            playButton.isHidden = true
            playMenuButton.isHidden = true
        } else if let target = coordinator.currentPlayScreen {
            playButton.title = "Play on \(target.screenName)"
            playButton.isHidden = false
            playMenuButton.isHidden = screens.count < 2 && !(hasMetadata && coordinator.infuseAvailable)
        } else {
            // No screen is online. Keep the Infuse action as before.
            playButton.title = "Play in Infuse on Apple TV"
            playButton.isHidden = !hasMetadata
            playMenuButton.isHidden = true
        }
        updateActionLayout()
    }

    @objc private func playMovieOnAppleTV() {
        guard !isSeries, let item = matchingLibraryItem(metadata: tmdbMetadata) else { return }
        if let target = coordinator.currentPlayScreen {
            playMovie(item, on: target)
        } else {
            playMovieInInfuse(item)
        }
    }

    @objc private func showPlayMenu(_ sender: NSButton) {
        guard let item = matchingLibraryItem(metadata: tmdbMetadata) else { return }
        let menu = NSMenu()
        let current = coordinator.currentPlayScreen
        for screen in coordinator.playScreens where screen.screenID != current?.screenID {
            let entry = NSMenuItem(title: "Play on \(screen.screenName)", action: #selector(playOnScreen(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = screen
            menu.addItem(entry)
        }
        if coordinator.dashboardState.metadata[item.id] != nil, coordinator.infuseAvailable {
            let entry = NSMenuItem(title: "Infuse on Apple TV", action: #selector(playInInfuse(_:)), keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func playOnScreen(_ sender: NSMenuItem) {
        guard let screen = sender.representedObject as? CargoRemotePlayerState,
              let item = matchingLibraryItem(metadata: tmdbMetadata) else { return }
        playMovie(item, on: screen)
    }

    @objc private func playInInfuse(_ sender: NSMenuItem) {
        guard let item = matchingLibraryItem(metadata: tmdbMetadata) else { return }
        playMovieInInfuse(item)
    }

    private func playMovie(_ item: LibraryItem, on screen: CargoRemotePlayerState) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await coordinator.sendPlayerAction(
                    .play(libraryItemID: item.id, season: nil, episode: nil, startAt: nil), to: screen
                )
                refreshPlaybackButton()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func playMovieInInfuse(_ item: LibraryItem) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let command = CargoRemoteCommand.playLibraryItem(id: item.id)
                if try await coordinator.executeRemoteIfNeeded(command) == false {
                    _ = try await CargoRemoteController(coordinator: coordinator).execute(command, clientID: nil)
                }
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func playLibraryEpisodeOnAppleTV(id: String, season: Int, episode: Int) async {
        if coordinator.isRemoteClientMode {
            do {
                try await coordinator.executeRemoteCommand(.playLibraryEpisode(id: id, season: season, episode: episode))
            } catch {
                NSAlert(error: error).runModal()
            }
            return
        }

        if let meta = coordinator.state.metadata[id] ?? tmdbMetadata {
            switch coordinator.appleTVPlayback.play(metadata: meta, season: season, episode: episode) {
            case .sent:
                break
            case .needsSetup:
                let alert = NSAlert()
                alert.messageText = "Pair an Apple TV first"
                alert.informativeText = "Open Settings → Apple TV, pair the TV running Infuse, then try again."
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        } else {
            do {
                _ = try await CargoRemoteController(coordinator: coordinator).execute(
                    .playLibraryEpisode(id: id, season: season, episode: episode),
                    clientID: nil
                )
            } catch {
                NSAlert(error: error).runModal()
            }
        }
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

    @objc private func back() { onBack() }

    @objc private func searchReleases() {
        onBack()
        let query = imdbLiteTitle.map { title in
            title.year.map { "\(title.title) \($0)" } ?? title.title
        } ?? seed.searchQuery
        coordinator.requestChillSearch(query: query)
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

    private func refreshBookmarkButton() {
        defer { primaryActions.refreshLayout() }
        guard let hit = resolvedBookmarkHit else {
            bookmarkButton.isHidden = true
            return
        }
        bookmarkButton.isHidden = false
        let isSaved = coordinator.isIMDbLiteBookmarked(hit)
        bookmarkButton.title = isSaved ? "Remove from Watchlist" : "Save to Watchlist"
        bookmarkButton.toolTip = isSaved ? "Remove this title from your watchlist" : "Add this title to your watchlist"
        bookmarkButton.image = Theme.symbol(isSaved ? "bookmark.slash" : "bookmark", pointSize: 12, weight: .medium)
        bookmarkButton.imagePosition = .imageLeading
    }

    @objc private func toggleBookmark() {
        guard let hit = resolvedBookmarkHit else { return }
        let nextSaved = !coordinator.isIMDbLiteBookmarked(hit)
        bookmarkButton.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.bookmarkButton.isEnabled = true
                self.refreshBookmarkButton()
            }
            do {
                try await coordinator.setIMDbLiteBookmark(hit, isSaved: nextSaved)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// Series only. A subscription needs TMDB's ID, so the button waits for the TMDB lookup.
    private func refreshSubscribeButton() {
        defer { actionStack.refreshLayout() }
        subscribeButton.isHidden = !isSeries
        let subscribed = coordinator.dashboardSeriesSubscription(imdbID: resolvedIMDbID) != nil
        subscribeButton.title = subscribed ? "Unsubscribe" : "Subscribe"
        subscribeButton.isEnabled = subscribed || ((tmdbMetadata != nil || imdbLiteTitle != nil) && resolvedIMDbID != nil)
    }

    @objc private func toggleSubscription() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let existing = coordinator.dashboardSeriesSubscription(imdbID: resolvedIMDbID) {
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
            refreshSubscribeButton()
        }
    }

    @objc private func openTrailer() {
        guard let url = imdbLiteTitle?.trailerURL else { return }
        guard let request = CargoTrailerEmbed.playbackRequest(for: url, bundleID: Bundle.main.bundleIdentifier) else { return }
        let trailer = CargoTrailerWindowController(request: request)
        presentAsSheet(trailer)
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

    private let scrollView = NSScrollView()
    private let cardsStack = NSStackView()

    init(recommendations: [CargoIMDbLiteSearchHit], onSelect: ((CargoIMDbLiteSearchHit) -> Void)?) {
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
            cardsStack.addArrangedSubview(RecommendationCardView(hit: hit, onSelect: onSelect))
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
private final class RecommendationCardView: NSView {
    private static let cardWidth: CGFloat = 92
    private static let posterHeight: CGFloat = 138

    private let hit: CargoIMDbLiteSearchHit
    private let onSelect: ((CargoIMDbLiteSearchHit) -> Void)?
    private let posterView = CargoPosterArtworkView(cornerRadius: 8, placeholderSize: 24)

    private var isInteractive: Bool { onSelect != nil }

    init(hit: CargoIMDbLiteSearchHit, onSelect: ((CargoIMDbLiteSearchHit) -> Void)?) {
        self.hit = hit
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        posterView.load(hit.posterURL.flatMap(URL.init(string:)))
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
            toolTip = "\(hit.title) (\(year))"
        } else {
            constraints.append(titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor))
            toolTip = hit.title
        }

        NSLayoutConstraint.activate(constraints)

        if isInteractive {
            let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick))
            addGestureRecognizer(click)
            setAccessibilityRole(.button)
            setAccessibilityLabel(toolTip)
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
            let label = Theme.label("Season \(season)", style: .detail)
            let owned = Set(ownedEpisodes[season] ?? [])
            let cells = (1...count).map { episode in
                EpisodeCompletenessCell(season: season, episode: episode, isOwned: owned.contains(episode))
            }
            let row = CargoWrappingView(views: cells, horizontalSpacing: 4, verticalSpacing: 4)
            addArrangedSubview(label)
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
