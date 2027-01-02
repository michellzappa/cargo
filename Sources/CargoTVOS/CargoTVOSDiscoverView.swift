import CargoRemoteKit
import SwiftUI

enum CargoTVOSDiscoverError: LocalizedError {
    case offline(String)

    var errorDescription: String? {
        switch self {
        case .offline(let name): CargoErrorCopy.cantReachWithHint(name)
        }
    }
}

/// A full poster grid of one Discover source: a row's See All, a genre or a streaming service.
struct CargoTVOSBrowseRoute: Hashable {
    let title: String
    let kind: CargoDiscoverKind
    let source: CargoDiscoverQuerySource
    var filters: CargoDiscoverFilters = .init()
    var searchText: String = ""
}

// MARK: Discover tab

/// Discover: Movies or TV, rows of vertical posters, then genres and streaming services.
struct CargoTVOSDiscoverView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @AppStorage("discoverKind") private var kind: CargoDiscoverKind = .movie
    @AppStorage("discoverShowWatched") private var showWatched = false
    @State private var genres: [CargoIMDbLiteGenre] = []
    @State private var streamers: [CargoDiscoverKind: [CargoDiscoverStreamer]] = [:]
    @State private var recommendations: [CargoDiscoverKind: CargoDiscoverRecommendationsResponse] = [:]

    private var rows: [(title: String, source: CargoDiscoverQuerySource)] {
        var candidates: [(String, CargoDiscoverQuerySource)] = [
            ("Trending", .trending),
            ("For You", .forYou)
        ]
        if !model.myServices.isEmpty {
            candidates.append(("On My Services", .myServices))
        }
        candidates += [
            ("Free to Watch", .free),
            ("New", .new),
            ("Top Rated", .topRated),
            ("IMDb Top 250", .chart(.imdbTop250)),
            ("Returning from your library", .returning),
            ("Premieres", .premieres),
            ("On the air", .onTheAir)
        ]
        // Extension catalogs follow the built-in rows. With no extension there are none.
        let catalogs = (model.snapshot?.extensionCatalogSources(for: kind) ?? []).map { source in
            (CargoDiscoverBrowser.sourceTitle(source), source)
        }
        // The film lists show once the resident has fetched them.
        let filmLists = (model.snapshot?.filmLists ?? []).map { ($0.list.title, CargoDiscoverQuerySource.filmList($0.list)) }
        return (candidates + filmLists).filter { $0.1.isOffered(for: kind) } + catalogs
    }

    private var kindGenres: [CargoIMDbLiteGenre] {
        genres.filter { $0.mediaTypes.isEmpty || $0.mediaTypes.contains(kind.mediaType) }
    }

    private var recommendationSections: [CargoPersonalRecommendationSection] {
        (recommendations[kind]?.sections ?? []).compactMap { section in
            let visible = section.items.filter { model.isVisibleInDiscover($0, showWatched: showWatched) }
            guard !visible.isEmpty else { return nil }
            return CargoPersonalRecommendationSection(
                id: section.id, title: section.title, reason: section.reason, items: visible
            )
        }
    }

    private var savedViewsForKind: [CargoSavedDiscoverView] {
        model.savedDiscoverViews.filter { $0.query.kind == kind }
    }

    private var orderedStreamers: [CargoDiscoverStreamer] {
        guard let list = streamers[kind] else { return [] }
        let split = CargoServicesConfig.split(list, mine: model.myServices)
        return split.mine + split.others.prefix(24)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: CargoTVOSTheme.shelfSpacing) {
                    HStack(spacing: 40) {
                        Picker("Show", selection: $kind) {
                            ForEach(CargoDiscoverKind.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 560)
                        Spacer()
                        Menu {
                            Toggle("Show Watched", isOn: $showWatched)
                        } label: {
                            Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    .focusSection()

                    if !model.destinations.isEmpty {
                        CargoTVOSShelf(title: "Destinations") {
                            ForEach(model.destinations) { destination in
                                NavigationLink(value: CargoTVOSDestinationRoute(id: destination.id, summary: destination)) {
                                    VStack(spacing: 12) {
                                        if let logo = destination.logoURL.flatMap(URL.init(string:)) {
                                            CargoArtworkImage(url: logo) { phase in
                                                if case .success(let image) = phase {
                                                    image.resizable().scaledToFit().frame(width: 64, height: 64)
                                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                                } else {
                                                    Image(systemName: destination.symbol).font(.title.weight(.light))
                                                }
                                            }
                                        } else {
                                            Image(systemName: destination.symbol).font(.title.weight(.light))
                                        }
                                        Text(destination.name)
                                            .font(.cargoTileTitle)
                                            .multilineTextAlignment(.center)
                                            .lineLimit(2)
                                        if let source = destination.sourceLabel {
                                            Text(source)
                                                .font(.cargoTileMeta)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(16)
                                    .cargoColumnWidth(.tile)
                                    .frame(minHeight: 140)
                                    .cargoFocusGlow(CargoTVOSTheme.artworkShape)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }

                    ForEach(rows, id: \.title) { row in
                        CargoTVOSDiscoverRow(
                            title: row.title, kind: kind, source: row.source,
                            seeAllTitle: [
                                .forYou, .myServices, .free, .returning, .premieres, .onTheAir
                            ].contains(row.source) || row.source.isFilmList ? row.title : nil
                        )
                            .id("\(kind.rawValue)|\(row.title)")
                    }
                    ForEach(recommendationSections) { section in
                        CargoTVOSShelf(title: section.title, firstID: section.items.first?.id) {
                            ForEach(section.items.prefix(20)) { hit in
                                CargoTVOSHitPoster(hit: hit)
                            }
                        }
                    }
                    ForEach(savedViewsForKind) { view in
                        CargoTVOSDiscoverRow(
                            title: view.name,
                            kind: view.query.kind,
                            source: view.query.source,
                            filters: view.query.filters,
                            searchText: view.query.searchText,
                            seeAllTitle: view.name
                        )
                        .id("\(kind.rawValue)|saved|\(view.id)|\(view.query)")
                    }
                    if !kindGenres.isEmpty {
                        CargoTVOSShelf(title: "Genres") {
                            ForEach(kindGenres) { genre in
                                CargoTVOSTile(
                                    title: genre.name,
                                    route: CargoTVOSBrowseRoute(
                                        title: "\(genre.name) \(kind.title)", kind: kind,
                                        source: .genre(id: genre.id, name: genre.name)
                                    )
                                )
                            }
                        }
                    }
                    let displayedStreamers = orderedStreamers
                    if !displayedStreamers.isEmpty {
                        CargoTVOSShelf(title: "Streaming Services") {
                            ForEach(displayedStreamers) { service in
                                CargoTVOSTile(
                                    title: service.name,
                                    logoURL: service.logoURL.flatMap { URL(string: $0) },
                                    route: CargoTVOSBrowseRoute(
                                        title: "\(kind.title) on \(service.name)", kind: kind,
                                        source: .streamer(providerID: service.providerID, name: service.name)
                                    )
                                )
                            }
                        }
                    }
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoTitleDestination()
            .task(id: model.isConnected) {
                guard model.isConnected else { return }
                if genres.isEmpty, let list = try? await model.discoverGenres() { genres = list }
            }
            .task(id: "\(kind)-\(model.isConnected)") {
                guard model.isConnected else { return }
                if streamers[kind] == nil, let list = try? await model.discoverStreamers(kind: kind) {
                    streamers[kind] = list
                }
            }
            .task(id: "\(kind.rawValue)-\(showWatched)-\(model.isConnected)") {
                guard model.isConnected else { return }
                if let response = try? await model.discoverRecommendations(kind: kind, showWatched: showWatched) {
                    recommendations[kind] = response
                }
            }
        }
    }
}

/// One row of posters from one source, with a See All tile at the end.
struct CargoTVOSDiscoverRow: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let title: String
    let kind: CargoDiscoverKind
    let source: CargoDiscoverQuerySource
    var filters: CargoDiscoverFilters = .init()
    var searchText: String = ""
    /// The heading of the See All grid. Nil means the row title and the kind, for example "Trending Movies".
    var seeAllTitle: String?

    @AppStorage("discoverShowWatched") private var showWatched = false
    @State private var loaded: [CargoIMDbLiteSearchHit] = []
    @State private var error: String?
    @State private var isLoading = true
    @State private var hasLoaded = false
    /// Whether the resident answer included watched titles.
    @State private var loadedWatched = false

    /// The shared visibility rule on the loaded list. The state is live, so a title leaves at once.
    private var hits: [CargoIMDbLiteSearchHit] {
        loaded.filter { model.isVisibleInDiscover($0, showWatched: showWatched) }
    }

    /// The shared first-load rule (#269): placeholders, the cards, nothing, or the error.
    private var phase: CargoPosterLoadPhase {
        CargoPosterPlaceholders.phase(
            itemCount: hits.count, isLoading: isLoading, hasLoaded: hasLoaded, error: error,
            count: CargoPosterPlaceholders.rowCount
        )
    }

    var body: some View {
        Group {
            switch phase {
            case .failed(let message):
                VStack(alignment: .leading, spacing: 28) {
                    Text(title).font(.cargoSection)
                    HStack(spacing: 32) {
                        Text(message).font(.cargoMetadata).foregroundStyle(.secondary)
                        Button(CargoErrorCopy.retry) { Task { await load() } }
                            .cargoSecondaryButtonStyle()
                    }
                }
                .focusSection()
            case .placeholders(let count):
                VStack(alignment: .leading, spacing: 28) {
                    Text(title).font(.cargoSection)
                    CargoTVOSPosterPlaceholderRow(count: count)
                }
            case .empty:
                // An empty row shows nothing.
                EmptyView()
            case .content:
                CargoTVOSShelf(title: title, firstID: hits.first?.id) {
                    ForEach(hits.prefix(20)) { hit in
                        CargoTVOSHitPoster(hit: hit)
                    }
                    CargoTVOSTile(
                        title: "See All", symbol: "square.grid.2x2.fill",
                        route: CargoTVOSBrowseRoute(
                            title: seeAllTitle ?? "\(title) \(kind.title)",
                            kind: kind,
                            source: source,
                            filters: filters,
                            searchText: searchText
                        ),
                        matchesPoster: true
                    )
                }
            }
        }
        // Show Watched off filters the loaded rows. Show Watched on loads again, because the
        // resident left the watched titles out of the first answer. The row also loads again
        // when the TV connects: opened on the saved snapshot, the first load failed (#364).
        .task(id: [showWatched, model.isConnected]) {
            guard model.isConnected else { return }
            if !hasLoaded || (showWatched && !loadedWatched) { await load() }
        }
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            loaded = try await model.discover(
                CargoDiscoverQuery(
                    kind: kind, source: source, filters: filters, searchText: searchText, showWatched: showWatched
                )
            ).results
            hasLoaded = true
            loadedWatched = showWatched
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

/// A genre, a streaming service or See All. It opens a poster grid.
struct CargoTVOSTile: View {
    let title: String
    var symbol: String?
    var logoURL: URL?
    let route: CargoTVOSBrowseRoute
    /// A tile in a poster row has the shape of a poster. Any other tile is a short card.
    var matchesPoster = false

    var body: some View {
        NavigationLink(value: route) {
            VStack(spacing: 12) {
                if let logoURL {
                    CargoArtworkImage(url: logoURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFit().frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                } else if let symbol {
                    Image(systemName: symbol).font(.title.weight(.light))
                }
                Text(CargoNeutralizer.shown(title))
                    .font(.cargoTileTitle)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(16)
            .cargoColumnWidth(matchesPoster ? .poster : .tile)
            .frame(minHeight: matchesPoster ? nil : 130)
            .aspectRatio(matchesPoster ? CargoTVOSTheme.posterAspect : nil, contentMode: .fit)
            .cargoFocusGlow(CargoTVOSTheme.artworkShape)
        }
        .buttonStyle(.card)
        .accessibilityLabel(title)
    }
}

// MARK: Grid with endless paging

struct CargoTVOSBrowseView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let route: CargoTVOSBrowseRoute

    @AppStorage("discoverShowWatched") private var showWatched = false
    /// The film list controls change these. Every other source keeps the route's values.
    @State private var filters: CargoDiscoverFilters
    @State private var searchText: String
    @State private var searchDraft: String
    @State private var genres: [CargoIMDbLiteGenre] = []
    @State private var loaded: [CargoIMDbLiteSearchHit] = []
    @State private var nextPage: Int? = 1
    /// The query that `loaded` answers, and the one being fetched.
    @State private var loadedQuery: CargoDiscoverQuery?
    @State private var loadingQuery: CargoDiscoverQuery?
    @State private var error: String?
    /// Set when TMDB failed and the resident answered with a list it fetched earlier.
    @State private var cachedAt: Date?

    init(route: CargoTVOSBrowseRoute) {
        self.route = route
        _filters = State(initialValue: route.filters)
        _searchText = State(initialValue: route.searchText)
        _searchDraft = State(initialValue: route.searchText)
    }

    /// The first page of what the page shows now.
    private var query: CargoDiscoverQuery {
        CargoDiscoverQuery(
            kind: route.kind, source: route.source, filters: filters, searchText: searchText,
            showWatched: route.source.isFilmList ? false : showWatched
        )
    }

    private var isLoading: Bool { loadingQuery == query }

    private var hits: [CargoIMDbLiteSearchHit] {
        loaded.filter { hit in
            // Live, so a film marked watched leaves at once.
            if route.source.isFilmList, filters.hideWatched,
               model.snapshot?.titleState(for: hit.personalTitle)?.isWatched == true { return false }
            return model.isVisibleInDiscover(hit, showWatched: showWatched)
        }
    }

    var body: some View {
        // The filter runs over every loaded title, so it runs once per pass.
        let hits = self.hits
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Text(route.title).font(.cargoHero)
                if case .filmList(let list) = route.source {
                    if let progress = model.snapshot?.filmListProgress(list) {
                        Text(progress.line)
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                    }
                    filmListControls(list)
                }
                if let cachedAt {
                    Text("Cached results from \(cachedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                // The first page shows poster placeholders in the grid (#269). The page holds focus, so Back works.
                if hits.isEmpty, loaded.isEmpty, nextPage == 1, error == nil {
                    CargoTVOSPosterPlaceholderGrid()
                        .cargoHoldsFocus()
                } else if hits.isEmpty, let error {
                    ContentUnavailableView {
                        Label(CargoErrorCopy.couldntLoad("titles"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button(CargoErrorCopy.retry) { Task { await loadNext() } }
                    }
                } else if hits.isEmpty, !isLoading, nextPage == nil {
                    CargoEmptyStateView(.discover)
                        .cargoHoldsFocus()
                } else {
                    CargoTVOSHitGrid(hits: hits, onLastAppear: { Task { await loadNext() } })
                    if isLoading {
                        CargoTVOSLoadingState(title: "Loading titles…", minHeight: hits.isEmpty ? 300 : 96, holdsFocus: hits.isEmpty)
                    }
                    if error != nil, !hits.isEmpty {
                        Button("\(CargoErrorCopy.couldntLoadMore). \(CargoErrorCopy.retry)") { Task { await loadNext() } }
                            .cargoSecondaryButtonStyle()
                    }
                }
            }
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .cargoScreenBackground()
        .cargoFocusMemory(firstID: hits.first?.id)
        .task(id: query) {
            if loadedQuery != query {
                loaded = []
                nextPage = 1
                cachedAt = nil
                error = nil
                loadedQuery = query
            }
            if loaded.isEmpty { await loadNext() }
        }
        .task(id: model.isConnected) {
            guard route.source.isFilmList, genres.isEmpty, model.isConnected else { return }
            genres = (try? await model.discoverGenres()) ?? []
        }
    }

    private func filmListControls(_ list: CargoFilmList) -> some View {
        let year = Calendar.current.component(.year, from: Date())
        return ScrollView(.horizontal) {
            HStack(spacing: 24) {
                Menu {
                    Picker("Sort", selection: $filters.sortBy) {
                        Text(list.orderTitle).tag(CargoDiscoverSort?.none)
                        ForEach(CargoDiscoverSort.allCases) { Text($0.title).tag(CargoDiscoverSort?.some($0)) }
                    }
                } label: {
                    Label(filters.sortBy?.title ?? list.orderTitle, systemImage: "arrow.up.arrow.down")
                }
                Menu {
                    Picker("Genre", selection: $filters.genreID) {
                        Text("Any genre").tag(Int?.none)
                        ForEach(genres.filter { $0.mediaTypes.isEmpty || $0.mediaTypes.contains(route.kind.mediaType) }) {
                            Text($0.name).tag(Int?.some($0.id))
                        }
                    }
                } label: {
                    Label(genres.first { $0.id == filters.genreID }?.name ?? "Genre", systemImage: "theatermasks")
                }
                Menu {
                    Picker("Year", selection: Binding(
                        get: { CargoDiscoverYearPreset.matching(filters, currentYear: year) },
                        set: { preset in
                            guard let preset else { return }
                            let range = preset.range(currentYear: year)
                            var changed = filters
                            changed.yearFrom = range.from
                            changed.yearTo = range.to
                            filters = changed
                        }
                    )) {
                        ForEach(CargoDiscoverYearPreset.allCases, id: \.self) {
                            Text($0.title).tag(CargoDiscoverYearPreset?.some($0))
                        }
                    }
                } label: {
                    let preset = CargoDiscoverYearPreset.matching(filters, currentYear: year)
                    Label(preset.flatMap { $0 == .any ? nil : $0.title } ?? "Year", systemImage: "calendar")
                }
                Menu {
                    Picker("Minimum rating", selection: $filters.minRating) {
                        ForEach(CargoDiscoverBrowser.ratingChoices, id: \.self) { rating in
                            Text(rating.map { "\(Int($0))+" } ?? "Any rating").tag(rating)
                        }
                    }
                } label: {
                    Label(filters.minRating.map { "Rating \(Int($0))+" } ?? "Rating", systemImage: "star")
                }
                Menu {
                    Toggle("Hide titles in Library", isOn: $filters.hideInLibrary)
                    Toggle("Hide titles on Watchlist", isOn: $filters.hideOnWatchlist)
                    Toggle("Hide Watched", isOn: $filters.hideWatched)
                } label: {
                    Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                }
                TextField("Search titles", text: $searchDraft)
                    .onSubmit { searchText = searchDraft }
                    .frame(width: 420)
                if !filters.isEmpty || !searchText.isEmpty {
                    Button("Clear") {
                        filters = .init()
                        searchDraft = ""
                        searchText = ""
                    }
                }
            }
            .cargoSecondaryButtonStyle()
            .padding(.vertical, 12)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func loadNext() async {
        let asked = query
        guard loadingQuery != asked, let page = nextPage else { return }
        loadingQuery = asked
        error = nil
        defer { if loadingQuery == asked { loadingQuery = nil } }
        do {
            var request = asked
            request.page = page
            let result = try await model.discover(request)
            // An answer for filters the person has since changed is dropped.
            guard asked == query else { return }
            cachedAt = [cachedAt, result.cachedAt].compactMap { $0 }.min()
            var seen = Set(loaded.map(\.id))
            loaded.append(contentsOf: result.results.filter { seen.insert($0.id).inserted })
            nextPage = result.nextPage.flatMap { $0 > page ? $0 : nil }
        } catch {
            guard !Task.isCancelled, asked == query else { return }
            self.error = error.localizedDescription
        }
    }
}

/// Posters of titles in the same grid as the Library.
struct CargoTVOSHitGrid: View {
    let hits: [CargoIMDbLiteSearchHit]
    var onLastAppear: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: CargoTVOSTheme.itemSpacing, alignment: .top),
            count: CargoTVOSTheme.columns(.poster, for: typeSize)
        )
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
            ForEach(hits, id: \.rowKey) { hit in
                CargoTVOSHitPoster(hit: hit)
                    .onAppear {
                        // Two rows before the end, so the next page is there when the focus is.
                        if hits.suffix(12).contains(where: { $0.rowKey == hit.rowKey }) { onLastAppear?() }
                    }
            }
        }
        .focusSection()
    }
}

// MARK: Poster

/// A poster of a title from Discover or Search. It opens the one title page of the title:
/// the Library page for a title in the Library, the Get page for any other title. A badge shows
/// the pipeline step of the title (`CargoTitleStage.badge`): In Library, or the step of a title on its way.
struct CargoTVOSHitPoster: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let hit: CargoIMDbLiteSearchHit
    /// Replaces the year and episode line, for a row that says something else under the title.
    var caption: String?

    private var stage: CargoTitleStage { model.stage(for: hit) }

    var body: some View {
        NavigationLink(value: CargoTVOSTitleRoute(hit: hit)) {
            CargoTVOSHitTile(hit: hit, caption: caption)
        }
        .buttonStyle(.borderless)
        .cargoFocusItem(hit.rowKey)
        .contextMenu { CargoTVOSHitActions(hit: hit) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [hit.title]
        if let year = hit.year { parts.append(String(year)) }
        parts.append(hit.mediaType.noun)
        if let label = hit.episodeLabel { parts.append(label) }
        if let label = hit.newSeasonLabel { parts.append(label) }
        if let badge = stage.badge { parts.append(badge.text) }
        return parts.joined(separator: ", ")
    }
}

/// The label of a hit poster.
private struct CargoTVOSHitTile: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let hit: CargoIMDbLiteSearchHit
    let caption: String?

    private var stage: CargoTitleStage { model.stage(for: hit) }

    /// The title and the caption under the poster.
    private var posterText: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(CargoNeutralizer.shown(hit.title))
                .font(.cargoTileTitle)
                .cargoTitleLines()
            let line = caption
                ?? [hit.year.map(String.init), hit.episodeLabel, hit.newSeasonLabel].compactMap { $0 }.joined(separator: " · ")
            if !line.isEmpty {
                Text(line)
                    .font(.cargoTileMeta)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CargoTVOSArtwork(
                url: CargoTVOSTheme.imageURL(hit.stillURL ?? hit.posterURL, width: "w500"),
                symbol: hit.mediaType == .movie ? "film" : "tv"
            )
            .aspectRatio(CargoTVOSTheme.posterAspect, contentMode: .fit)
            .overlay(alignment: .bottomLeading) { badge }
            .cargoFocusedArtwork()
            posterText
        }
        .cargoColumnWidth(.poster)
    }

    @ViewBuilder
    private var badge: some View {
        // A title that is here needs no label. A title on its way keeps its step.
        if let label = stage.badge, !stage.isReady {
            Text(label.text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(label.tone.color)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.78), in: Capsule())
                .padding(12)
        }
    }
}

/// The long-press menu of a title that is not in the Library. Names and order come from `CargoTitleMenu`.
struct CargoTVOSHitActions: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let hit: CargoIMDbLiteSearchHit

    private static let supported: Set<CargoTitleAction> = [.watchlist, .follow, .dismiss, .watched, .notInterested, .extensionAction]

    var body: some View {
        if let state = model.snapshot?.titleState(for: hit.personalTitle) {
            let personal = hit.personalTitle
            let sections = CargoTitleMenu.sections(
                for: state, supported: Self.supported,
                extensionActions: model.snapshot?.titleExtensionActions(for: state) ?? []
            )
            CargoTVOSMenuSections(sections: sections) { entry in
                switch entry.action {
                case .watchlist:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setOnWatchlist(hit, saved: !state.savedInCargo) }
                    }
                case .follow:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.toggleFollow(personal) }
                    }
                case .dismiss:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setDismissed(personal) }
                    }
                case .watched:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setWatched(personal, watched: !state.isWatched) }
                    }
                case .notInterested:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setNotInterested(personal, !state.isNotInterested) }
                    }
                case .extensionAction:
                    if let action = entry.extensionAction {
                        Button(entry.title, systemImage: entry.symbolName) {
                            model.presentExtensionAction(action, title: personal)
                        }
                    }
                default: EmptyView()
                }
            }
        }
    }
}

// MARK: First-load placeholders

/// One poster-shaped placeholder (#269): the artwork, a title line and a year line, in the size of a
/// poster card. It takes no focus. `CargoPosterPlaceholders` decides when a view shows it.
struct CargoTVOSPosterPlaceholder: View {
    private static let fill = Color.white.opacity(0.08)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CargoTVOSTheme.artworkShape
                .fill(Self.fill)
                .aspectRatio(CargoTVOSTheme.posterAspect, contentMode: .fit)
            VStack(alignment: .leading, spacing: 10) {
                Capsule().fill(Self.fill).frame(height: 22)
                Capsule().fill(Self.fill).frame(width: 80, height: 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cargoColumnWidth(.poster)
        .accessibilityHidden(true)
    }
}

/// A row of poster placeholders for a Discover or Home row that loads for the first time.
struct CargoTVOSPosterPlaceholderRow: View {
    var count = CargoPosterPlaceholders.rowCount

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                ForEach(0..<count, id: \.self) { _ in CargoTVOSPosterPlaceholder() }
            }
        }
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .scrollDisabled(true)
        .accessibilityElement()
        .accessibilityLabel(CargoPosterPlaceholders.accessibilityLabel)
    }
}

/// A grid of poster placeholders in the columns of the Library and Discover grids.
struct CargoTVOSPosterPlaceholderGrid: View {
    var count = CargoPosterPlaceholders.gridCount
    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: CargoTVOSTheme.itemSpacing, alignment: .top),
            count: CargoTVOSTheme.columns(.poster, for: typeSize)
        )
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
            ForEach(0..<count, id: \.self) { _ in CargoTVOSPosterPlaceholder() }
        }
        .accessibilityElement()
        .accessibilityLabel(CargoPosterPlaceholders.accessibilityLabel)
    }
}
