import AppKit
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
    private let posterView = NSImageView()
    private let titleLabel = Theme.label(style: .pageTitle, wraps: true)
    private let originalTitleLabel = Theme.label(style: .caption, color: .secondaryLabelColor, wraps: true)
    private let taglineLabel = Theme.label(style: .body, color: .secondaryLabelColor, wraps: true)
    private let metadataLabel = Theme.label(style: .body, color: .secondaryLabelColor, wraps: true)
    private let ratingsLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private let genreLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private let overviewLabel = Theme.label(style: .body, wraps: true)
    private let awardsLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private let actionStack = NSStackView()
    private let linksStack = NSStackView()
    private let sectionsStack = NSStackView()
    private let shareTheaterButton = NSButton(title: "Share in Theater…", target: nil, action: nil)
    private let shareEpisodeTheaterButton = NSButton(title: "Share Episode…", target: nil, action: nil)
    private let watchTrailerButton = NSButton(title: "Watch Trailer", target: nil, action: nil)
    private let triviaButton = NSButton(title: "Trivia", target: nil, action: nil)
    private let connectionsButton = NSButton(title: "Connections", target: nil, action: nil)
    private let tmdbLinkButton = NSButton(title: "Open on TMDB", target: nil, action: nil)
    private let imdbLinkButton = NSButton(title: "Open on IMDb", target: nil, action: nil)
    private let searchButton = NSButton(title: "Search Releases", target: nil, action: nil)
    private let sendButton = NSButton(title: "Send to Put.io", target: nil, action: nil)
    private let subscribeButton = NSButton(title: "Subscribe", target: nil, action: nil)
    private let bookmarkButton = NSButton(title: "Save to Watchlist", target: nil, action: nil)
    private let playButton = NSButton(title: "Play in Infuse on Apple TV", target: nil, action: nil)
    private let contextLabel = Theme.label(style: .caption, color: .secondaryLabelColor)
    private let statusLabel = Theme.label(style: .detail, color: .secondaryLabelColor, wraps: true)
    private var tmdbMetadata: TMDBMetadata?
    private var imdbLiteTitle: CargoIMDbLiteTitle?
    private var requestTask: Task<Void, Never>?
    private var ratingsTask: Task<Void, Never>?
    private var enrichmentTask: Task<Void, Never>?
    private var omdbRatings: OMDBRatings?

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
        contentStack.addArrangedSubview(heroCard)
        contentStack.addArrangedSubview(actionStack)
        contentStack.addArrangedSubview(linksStack)
        contentStack.addArrangedSubview(statusLabel)
        contentStack.addArrangedSubview(sectionsStack)

        NSLayoutConstraint.activate([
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
            actionStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32),
            statusLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32),
            sectionsStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32)
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        apply(seed: seed, metadata: nil)
        loadPoster(seed.posterURL, into: posterView)
        loadPoster(seed.posterURL, into: backdropView)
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

        backdropView.imageScaling = .scaleAxesIndependently
        backdropView.alphaValue = 0.16
        backdropView.wantsLayer = true
        backdropView.layer?.filters = [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 18])].compactMap { $0 }
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        heroCard.addSubview(backdropView)

        posterView.imageScaling = .scaleProportionallyUpOrDown
        posterView.image = Theme.symbol("film", pointSize: 32, weight: .light)
        posterView.contentTintColor = .tertiaryLabelColor
        posterView.wantsLayer = true
        posterView.layer?.cornerRadius = 8
        posterView.layer?.masksToBounds = true
        posterView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        posterView.translatesAutoresizingMaskIntoConstraints = false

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
            overviewLabel,
            awardsLabel
        ])
        copyStack.orientation = .vertical
        copyStack.alignment = .leading
        copyStack.spacing = 5
        copyStack.setCustomSpacing(9, after: genreLabel)
        copyStack.translatesAutoresizingMaskIntoConstraints = false

        let heroContent = NSStackView(views: [posterView, copyStack])
        heroContent.orientation = .horizontal
        heroContent.alignment = .top
        heroContent.spacing = 18
        heroContent.setContentHuggingPriority(.required, for: .vertical)
        heroContent.setContentCompressionResistancePriority(.required, for: .vertical)
        heroContent.translatesAutoresizingMaskIntoConstraints = false
        heroCard.addSubview(heroContent)

        let compactHeight = heroCard.heightAnchor.constraint(equalTo: posterView.heightAnchor, constant: 32)
        compactHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            backdropView.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: heroCard.trailingAnchor),
            backdropView.topAnchor.constraint(equalTo: heroCard.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor),
            heroContent.leadingAnchor.constraint(equalTo: heroCard.leadingAnchor, constant: 16),
            heroContent.trailingAnchor.constraint(lessThanOrEqualTo: heroCard.trailingAnchor, constant: -16),
            heroContent.topAnchor.constraint(equalTo: heroCard.topAnchor, constant: 16),
            heroContent.bottomAnchor.constraint(equalTo: heroCard.bottomAnchor, constant: -16),
            posterView.widthAnchor.constraint(equalToConstant: 144),
            posterView.heightAnchor.constraint(equalToConstant: 216),
            copyStack.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            copyStack.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            compactHeight
        ])
    }

    private func configureActions() {
        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 6
        actionStack.translatesAutoresizingMaskIntoConstraints = false

        for button in [
            shareTheaterButton,
            shareEpisodeTheaterButton,
            watchTrailerButton,
            searchButton,
            sendButton,
            bookmarkButton,
            subscribeButton,
            tmdbLinkButton,
            imdbLinkButton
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
        searchButton.target = self
        searchButton.action = #selector(searchReleases)
        sendButton.target = self
        sendButton.action = #selector(sendToPutIO)
        bookmarkButton.target = self
        bookmarkButton.action = #selector(toggleBookmark)
        subscribeButton.target = self
        subscribeButton.action = #selector(toggleSubscription)
        tmdbLinkButton.target = self
        tmdbLinkButton.action = #selector(openMetadataPage)
        imdbLinkButton.target = self
        imdbLinkButton.action = #selector(openIMDb)
        actionStack.addArrangedSubview(shareTheaterButton)
        actionStack.addArrangedSubview(shareEpisodeTheaterButton)
        actionStack.addArrangedSubview(playButton)
        actionStack.addArrangedSubview(searchButton)
        actionStack.addArrangedSubview(sendButton)
        actionStack.addArrangedSubview(bookmarkButton)
        actionStack.addArrangedSubview(subscribeButton)
        actionStack.addArrangedSubview(watchTrailerButton)

        linksStack.orientation = .horizontal
        linksStack.alignment = .centerY
        linksStack.spacing = 8
        linksStack.translatesAutoresizingMaskIntoConstraints = false
        linksStack.isHidden = true

        for button in [imdbLinkButton, tmdbLinkButton, triviaButton, connectionsButton] {
            button.bezelStyle = .inline
            button.controlSize = .small
            button.isHidden = true
            linksStack.addArrangedSubview(button)
        }
        triviaButton.target = self
        triviaButton.action = #selector(openTrivia)
        connectionsButton.target = self
        connectionsButton.action = #selector(openConnections)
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

        statusLabel.stringValue = "Loading details from TMDB…"
        requestTask = Task { @MainActor [weak self] in
            guard let self else { return }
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
        loadPoster(metadata?.posterURL ?? seed.posterURL, into: posterView)
        loadPoster(metadata?.posterURL ?? seed.posterURL, into: backdropView)

        shareTheaterButton.title = seed.kind == .series ? "Share Series in Theater…" : "Share in Theater…"
        shareTheaterButton.isHidden = onShareInTheater == nil
        shareEpisodeTheaterButton.isHidden = onShareEpisodeInTheater == nil
        sendButton.isHidden = onSend == nil
        refreshBookmarkButton()
        refreshSubscribeButton()
        refreshPlaybackButton()
        tmdbLinkButton.title = "Open on TMDB"
        tmdbLinkButton.isHidden = metadata == nil && seed.bookmarkHit == nil
        imdbLinkButton.isHidden = seed.externalURL == nil && resolvedIMDbID == nil
        updateLinksVisibility()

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
                sectionsStack.addArrangedSubview(makeCompletenessSection(metadata: metadata))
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
                let flow = FlowChipContainer(views: buttons)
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
        enrichmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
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
        }
    }

    private var isSeries: Bool {
        imdbLiteTitle.map { $0.mediaType == "tv" } ?? (seed.kind == .series)
    }

    private func applyIMDbLitePresentation(_ loaded: CargoIMDbLiteTitle) {
        let presentation = CargoTitlePresentation(title: loaded)
        titleLabel.stringValue = loaded.title
        contextLabel.stringValue = isSeries ? "Series" : "Movie"

        let posterTarget = tmdbMetadata?.posterURL
            ?? seed.posterURL
            ?? loaded.posterURL.flatMap(URL.init(string:))
        loadPoster(posterTarget, into: posterView)

        let backdropTarget = loaded.backdropURL.flatMap(URL.init(string:)) ?? posterTarget
        loadPoster(backdropTarget, into: backdropView)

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
        triviaButton.isHidden = loaded.triviaURL == nil
        connectionsButton.isHidden = loaded.connectionsURL == nil
        tmdbLinkButton.isHidden = tmdbMetadata == nil && seed.bookmarkHit == nil && loaded.tmdbID <= 0
        imdbLinkButton.isHidden = seed.externalURL == nil && resolvedIMDbID == nil
        updateLinksVisibility()
    }

    private func updateLinksVisibility() {
        linksStack.isHidden = linksStack.arrangedSubviews.allSatisfy(\.isHidden)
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
            let flow = FlowChipContainer(views: streaming.map { ChipView(text: $0.name) })
            stack.addArrangedSubview(subheading)
            stack.addArrangedSubview(flow)
            flow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        if !rentOrBuy.isEmpty {
            let subheading = Theme.label("Rent & Buy", style: .detail, color: .secondaryLabelColor)
            let flow = FlowChipContainer(views: rentOrBuy.map { ChipView(text: $0.name) })
            stack.addArrangedSubview(subheading)
            stack.addArrangedSubview(flow)
            flow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        return stack
    }

    private func makeNetworksSection(networks: [String]) -> NSView {
        let heading = Theme.label("Networks", style: .sectionHeader)
        let flow = FlowChipContainer(views: networks.map { ChipView(text: $0) })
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
        let flow = FlowChipContainer(views: itemViews)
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
        playButton.isHidden = isSeries || item.flatMap { coordinator.dashboardState.metadata[$0.id] } == nil
    }

    @objc private func playMovieOnAppleTV() {
        guard !isSeries, let item = matchingLibraryItem(metadata: tmdbMetadata) else { return }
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
        guard let hit = resolvedBookmarkHit else {
            bookmarkButton.isHidden = true
            return
        }
        bookmarkButton.isHidden = false
        let isSaved = coordinator.isIMDbLiteBookmarked(hit)
        bookmarkButton.title = isSaved ? "Remove from Watchlist" : "Save to Watchlist"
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

    @objc private func openMetadataPage() {
        if let url = tmdbMetadata?.pageURL {
            NSWorkspace.shared.open(url)
        } else if let hit = seed.bookmarkHit,
                  let url = URL(string: "https://www.themoviedb.org/\(hit.mediaType.rawValue)/\(hit.tmdbID)") {
            NSWorkspace.shared.open(url)
        } else if let loaded = imdbLiteTitle, loaded.tmdbID > 0,
                  let url = URL(string: "https://www.themoviedb.org/\(loaded.mediaType)/\(loaded.tmdbID)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openIMDb() {
        if let url = seed.externalURL {
            NSWorkspace.shared.open(url)
        } else if let imdbID = resolvedIMDbID, let url = URL(string: "https://www.imdb.com/title/\(imdbID)/") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openTrailer() {
        guard let url = imdbLiteTitle?.trailerURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openTrivia() {
        guard let url = imdbLiteTitle?.triviaURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openConnections() {
        guard let url = imdbLiteTitle?.connectionsURL else { return }
        NSWorkspace.shared.open(url)
    }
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
private final class FlowChipContainer: NSView {
    private let itemViews: [NSView]
    private let horizontalSpacing: CGFloat
    private let verticalSpacing: CGFloat
    private var lastLayoutWidth: CGFloat = 0

    init(views: [NSView], horizontalSpacing: CGFloat = 6, verticalSpacing: CGFloat = 6) {
        self.itemViews = views
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        for item in views {
            item.translatesAutoresizingMaskIntoConstraints = true
            addSubview(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = newSize.width
            invalidateIntrinsicContentSize()
        }
    }

    override func layout() {
        super.layout()
        let availableWidth = bounds.width > 0 ? bounds.width : 640
        for (item, frame) in computeFrames(for: availableWidth).frames {
            item.frame = frame
        }
    }

    override var intrinsicContentSize: NSSize {
        let width = bounds.width > 0 ? bounds.width : 640
        let height = computeFrames(for: width).totalHeight
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    private func computeFrames(for width: CGFloat) -> (frames: [(NSView, NSRect)], totalHeight: CGFloat) {
        var result: [(NSView, NSRect)] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for item in itemViews {
            let size = item.fittingSize
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            result.append((item, NSRect(origin: NSPoint(x: x, y: y), size: size)))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        let totalHeight = itemViews.isEmpty ? 0 : y + rowHeight
        return (result, totalHeight)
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
    private let posterView = RecommendationPosterView()

    private var isInteractive: Bool { onSelect != nil }

    init(hit: CargoIMDbLiteSearchHit, onSelect: ((CargoIMDbLiteSearchHit) -> Void)?) {
        self.hit = hit
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        posterView.load(hit.posterURL)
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
private final class RecommendationPosterView: NSImageView {
    private var targetURL: URL?
    private var loadTask: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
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
            showPoster(cached)
            return
        }

        showFallback()
        loadTask = Task { @MainActor [weak self] in
            let image = await PosterCache.shared.image(for: url)
            guard let self, !Task.isCancelled, self.targetURL == url else { return }
            if let image {
                self.showPoster(image)
            }
            self.loadTask = nil
        }
    }

    private func showFallback() {
        imageScaling = .scaleNone
        contentTintColor = .tertiaryLabelColor
        image = Theme.symbol("film", pointSize: 24, weight: .light)
    }

    private func showPoster(_ image: NSImage) {
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = nil
        self.image = image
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

private enum EpisodeCompletenessCellState: Equatable {
    case owned
    case missing
    case notApplicable
}

@MainActor
private final class EpisodeCompletenessGrid: NSView {

    init(seasonCounts: [(key: Int, value: Int)], ownedEpisodes: [Int: [Int]]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let maxEpisode = seasonCounts.map(\.value).max() ?? 0
        guard maxEpisode > 0 else { return }

        var rows: [[NSView]] = []
        let header = [makeHeader("Season")] + (1...maxEpisode).map { makeHeader(String($0)) }
        rows.append(header)

        for season in seasonCounts {
            let have = Set(ownedEpisodes[season.key] ?? [])
            let cells = (1...maxEpisode).map { episode -> NSView in
                let state: EpisodeCompletenessCellState
                if episode > season.value {
                    state = .notApplicable
                } else if have.contains(episode) {
                    state = .owned
                } else {
                    state = .missing
                }
                return EpisodeCompletenessCell(
                    season: season.key,
                    episode: episode,
                    state: state
                )
            }
            rows.append([makeSeasonLabel(season.key)] + cells)
        }

        let grid = NSGridView(views: rows)
        grid.rowSpacing = 4
        grid.columnSpacing = 4
        grid.xPlacement = .leading
        grid.yPlacement = .center
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)

        grid.column(at: 0).width = 76
        for column in 1...maxEpisode {
            grid.column(at: column).width = 26
        }

        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func makeHeader(_ title: String) -> NSTextField {
        let label = Theme.label(title, style: .caption, color: .secondaryLabelColor)
        label.alignment = title == "Season" ? .left : .center
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }

    private func makeSeasonLabel(_ season: Int) -> NSTextField {
        let label = Theme.label("Season \(season)", style: .detail)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }
}

@MainActor
private final class EpisodeCompletenessCell: NSView {
    private let season: Int
    private let episode: Int
    private let state: EpisodeCompletenessCellState

    init(season: Int, episode: Int, state: EpisodeCompletenessCellState) {
        self.season = season
        self.episode = episode
        self.state = state
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 26),
            heightAnchor.constraint(equalToConstant: 26)
        ])
        toolTip = state == .notApplicable ? nil : "Season \(season), episode \(episode) — \(state == .owned ? "On disk" : "Missing")"
        setAccessibilityLabel(toolTip ?? "Not applicable")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard state != .notApplicable else { return }

        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        let accent = Theme.accentColor
        let fill = state == .owned
            ? accent.withAlphaComponent(0.78)
            : NSColor.controlBackgroundColor.withAlphaComponent(0.72)
        let stroke = state == .owned
            ? accent.withAlphaComponent(0.95)
            : NSColor.separatorColor.withAlphaComponent(0.65)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = 1
        path.stroke()

        if state == .owned {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let mark = "✓"
            let size = mark.size(withAttributes: attributes)
            mark.draw(
                at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2 + 1),
                withAttributes: attributes
            )
        }
    }
}
