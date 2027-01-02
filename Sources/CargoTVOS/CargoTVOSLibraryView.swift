import CargoRemoteKit
import SwiftUI

// MARK: Home

/// Home: what to watch now. Continue Watching, Leaving Soon, Watchlist titles that are in the
/// Library, and Recently Added. The sidebar reaches Movies, TV Shows and the custom shelves.
struct CargoTVOSShelvesView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    var onSeeAllWatchlist: () -> Void = {}
    var onSeeAllMovies: () -> Void = {}
    var onSeeAllShows: () -> Void = {}
    @State private var path = NavigationPath()
    @AppStorage(CargoHomeLayout.storageKey) private var homeLayoutRaw = ""

    var body: some View {
        let layout = CargoHomeLayout(storageValue: homeLayoutRaw)
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: CargoTVOSTheme.shelfSpacing) {
                    if model.libraryItems.isEmpty {
                        CargoTVOSEmptyLibrary()
                    }
                    ForEach(layout.visibleSections) { section in
                        homeSection(section)
                    }
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoTitleDestination()
        }
        // A Top Shelf item opens its title page here.
        .onChange(of: model.pendingTitleID, initial: true) { _, id in
            guard let id else { return }
            model.pendingTitleID = nil
            path = NavigationPath()
            path.append(CargoTVOSTitleRoute(itemID: id))
        }
    }

    @ViewBuilder
    private func homeSection(_ section: CargoHomeSection) -> some View {
        switch section {
        case .continueWatching:
            let continueItems = model.continueWatching
            if !continueItems.isEmpty {
                CargoTVOSShelf(title: "Continue Watching", firstID: continueItems.first?.id) {
                    ForEach(continueItems) { entry in
                        CargoTVOSContinueCard(entry: entry)
                    }
                }
            }
        case .upcomingTV:
            let following = CargoHomeFollowing.titles(
                subscriptions: model.snapshot?.subscriptions ?? [],
                schedule: model.snapshot?.subscriptionSchedule ?? []
            )
            if !following.isEmpty {
                CargoTVOSShelf(title: "Upcoming TV", firstID: following.first?.hit.rowKey) {
                    ForEach(following) { title in
                        CargoTVOSHitPoster(hit: title.hit, caption: title.line)
                    }
                }
            }
        case .watchlist:
            let watchlistItems = model.watchlistLibraryItems.filter { model.showsInHome($0) }
            if !watchlistItems.isEmpty {
                let shown = Array(watchlistItems.prefix(12))
                CargoTVOSShelf(title: "On Your Watchlist", firstID: shown.first?.id) {
                    ForEach(shown) { item in
                        CargoTVOSPosterButton(item: item)
                    }
                    if model.watchlistHits.count > shown.count {
                        seeAllTile(focusID: "watchlist-see-all", label: "See all on your Watchlist", action: onSeeAllWatchlist)
                    }
                }
            }
        case .leavingSoon:
            shelf("Leaving Soon", items: model.leavingSoon)
        case .recentMovies:
            let recentMovies = model.recentlyAddedForHome(kind: .movie, limit: 12)
            if !recentMovies.isEmpty {
                CargoTVOSShelf(title: "Recent Movies", firstID: recentMovies.first?.id) {
                    ForEach(recentMovies) { item in
                        CargoTVOSPosterButton(item: item)
                    }
                    seeAllTile(focusID: "recent-movies-see-all", label: "See all Movies", action: onSeeAllMovies)
                }
            }
        case .recentShows:
            let recentShows = model.recentlyAddedForHome(kind: .show, limit: 12)
            if !recentShows.isEmpty {
                CargoTVOSShelf(title: "Recent TV Shows", firstID: recentShows.first?.id) {
                    ForEach(recentShows) { item in
                        CargoTVOSPosterButton(item: item, showsSeriesYear: true)
                    }
                    seeAllTile(focusID: "recent-shows-see-all", label: "See all TV Shows", action: onSeeAllShows)
                }
            }
        case .unwatchedCriterion, .unwatchedLetterboxd, .unwatchedIMDb:
            // Films of the list that the Library holds and the person has not watched, in list order.
            if let list = section.filmList {
                shelf(list.unwatchedTitle, items: Array((model.snapshot?.unwatchedFilms(list) ?? []).prefix(20)))
            }
        case .pinnedDiscover:
            ForEach(model.savedDiscoverViews.filter(\.pinnedOnHome)) { view in
                CargoTVOSDiscoverRow(
                    title: view.name,
                    kind: view.query.kind,
                    source: view.query.source,
                    filters: view.query.filters,
                    searchText: view.query.searchText,
                    seeAllTitle: view.name
                )
                .id("home-saved|\(view.id)|\(view.query)")
            }
        case .youtube:
            let videos = model.recentVideos()
            if !videos.isEmpty {
                let describe = model.snapshot?.videoShelfDescriber()
                CargoTVOSShelf(title: "YouTube", firstID: videos.first?.id) {
                    ForEach(videos) { item in
                        CargoTVOSVideoCard(item: item, video: describe?(item))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func shelf(
        _ title: String, items: [CargoRemoteLibraryItem], showsSeriesYear: Bool = false
    ) -> some View {
        if !items.isEmpty {
            CargoTVOSShelf(title: title, firstID: items.first?.id) {
                ForEach(items) { item in
                    CargoTVOSPosterButton(item: item, showsSeriesYear: showsSeriesYear)
                }
            }
        }
    }

    private func seeAllTile(focusID: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 12) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.title.weight(.light))
                Text("See All")
                    .font(.cargoTileTitle)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(16)
            .cargoColumnWidth(.poster)
            .aspectRatio(CargoTVOSTheme.posterAspect, contentMode: .fit)
            .background(Color.white.opacity(0.06), in: CargoTVOSTheme.artworkShape)
            .cargoFocusedArtwork()
        }
        .buttonStyle(.borderless)
        .cargoFocusItem(focusID)
        .accessibilityLabel(label)
    }
}

/// A titled row. Its first item lines up with the safe-area edge, and the
/// row scrolls to the screen edge. The row remembers its last focused item.
/// `firstID` is the item that takes focus first.
struct CargoTVOSShelf<Content: View>: View {
    let title: String
    var firstID: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.cargoSection)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                    content
                }
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
        .cargoFocusMemory(firstID: firstID)
    }
}

// MARK: Library

private enum CargoTVOSLibrarySort: String, CaseIterable, Identifiable {
    case added, title, rating, year
    var id: String { rawValue }
    var label: String {
        switch self {
        case .added: "Date Added"
        case .title: "Title"
        case .rating: "IMDb Rating"
        case .year: "Year"
        }
    }

    func ordered(_ items: [CargoRemoteLibraryItem], recentlyAdded: [CargoRemoteLibraryItem]) -> [CargoRemoteLibraryItem] {
        switch self {
        case .added:
            return recentlyAdded
        case .title:
            return items
        case .rating:
            return items.sorted { a, b in
                let ra = a.metadata?.enrichment?.histogram?.rating ?? a.metadata?.rating ?? -1
                let rb = b.metadata?.enrichment?.histogram?.rating ?? b.metadata?.rating ?? -1
                if ra != rb { return ra > rb }
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        case .year:
            return items.sorted { a, b in
                let ya = a.year ?? a.metadata?.year ?? 0
                let yb = b.year ?? b.metadata?.year ?? 0
                if ya != yb { return ya > yb }
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        }
    }
}

private enum CargoTVOSLibraryViewMode: String, CaseIterable, Identifiable {
    case grid, list
    var id: String { rawValue }
    var label: String { self == .grid ? "Grid" : "List" }
}

/// Which part of the Library a tab shows. Movies and TV Shows are the built-in shelves.
enum CargoTVOSLibraryScope: Hashable {
    case movies, shows
    case shelf(String)
}

/// One Library tab: the titles of one scope in a poster grid, sorted by title or date added.
struct CargoTVOSLibraryGridView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let scope: CargoTVOSLibraryScope
    @AppStorage("librarySort") private var sort: CargoTVOSLibrarySort = .added
    @AppStorage("libraryViewMode") private var viewMode: CargoTVOSLibraryViewMode = .grid
    /// Only the films of one film list.
    @State private var filmList: CargoFilmList?
    /// The film list's own order. A sort choice turns it off, a new film list turns it on again.
    @State private var listOrder = true

    private var items: [CargoRemoteLibraryItem] {
        guard let filmList else { return scopedItems }
        let ranks = model.snapshot?.filmListRankByItemID(filmList) ?? [:]
        return CargoLibraryFilter(list: filmList, listOrder: listOrder)
            .ordered(scopedItems.filter { ranks[$0.id] != nil }, id: \.id, leavingSoon: [], listRank: ranks)
    }

    private var offeredFilmLists: [CargoFilmList] {
        if case .shows = scope { return [] }
        return isVideoShelf ? [] : (model.snapshot?.filmLists ?? []).map(\.list)
    }

    private var scopedItems: [CargoRemoteLibraryItem] {
        let source = sort.ordered(model.libraryItems, recentlyAdded: model.recentlyAdded)
        switch scope {
        case .movies: return source.filter { $0.kind == .movie && $0.shelfID == nil }
        case .shows: return source.filter { $0.kind == .show && $0.shelfID == nil }
        case .shelf(let id):
            let items = source.filter { $0.shelfID == id }
            guard let shelfSort else { return items }
            return shelfSort.ordered(items, added: \.addedAt, title: \.title, year: { $0.year ?? $0.metadata?.year })
        }
    }

    /// The shelf's own sort, set on the Mac or the iPhone (#118). It replaces the sort picker on this tab.
    private var shelfSort: CargoShelfSort? {
        guard case .shelf(let id) = scope else { return nil }
        return CargoShelf.sort(shelfID: id, shelves: model.shelves)
    }

    /// A shelf that holds only videos, such as YouTube or Practice.
    private var isVideoShelf: Bool {
        guard case .shelf(let id) = scope else { return false }
        let items = model.libraryItems.filter { $0.shelfID == id }
        return !items.isEmpty && items.allSatisfy { $0.kind == .video }
    }

    private var heading: String {
        switch scope {
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .shelf(let id): model.shelves.first { $0.id == id }?.name ?? "Library"
        }
    }

    /// With a film list the list's order is one more sort. A shelf with its own sort offers only that one.
    private func filmSortMenu(_ list: CargoFilmList) -> some View {
        Menu {
            Picker("Sort By", selection: Binding(
                get: { listOrder ? nil : sort },
                set: { next in
                    if let next { sort = next }
                    listOrder = next == nil
                }
            )) {
                Text(list.orderTitle).tag(CargoTVOSLibrarySort?.none)
                if let shelfSort {
                    Text(shelfSort.label).tag(Optional(sort))
                } else {
                    ForEach(CargoTVOSLibrarySort.allCases) { Text($0.label).tag(Optional($0)) }
                }
            }
        } label: {
            Label(listOrder ? list.orderTitle : shelfSort?.label ?? sort.label, systemImage: "arrow.up.arrow.down")
        }
        .cargoSecondaryButtonStyle()
    }

    var body: some View {
        let gridItems = items
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 56) {
                    HStack(spacing: 40) {
                        Text(heading).font(.cargoHero)
                        Spacer()
                        CargoTVOSRefreshButton()
                            .cargoSecondaryButtonStyle()
                        if !isVideoShelf {
                            Picker("View", selection: $viewMode) {
                                ForEach(CargoTVOSLibraryViewMode.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 280)
                        }
                        if !offeredFilmLists.isEmpty {
                            Menu {
                                Picker(CargoLibraryFilter.filmListTitle, selection: $filmList) {
                                    Text(CargoLibraryFilter.everythingTitle).tag(CargoFilmList?.none)
                                    ForEach(offeredFilmLists) { Text($0.title).tag(Optional($0)) }
                                }
                            } label: {
                                Label(filmList?.title ?? CargoLibraryFilter.filmListTitle, systemImage: "film.stack")
                            }
                            .cargoSecondaryButtonStyle()
                        }
                        if let filmList, let progress = model.snapshot?.filmListProgress(filmList) {
                            Text(progress.line)
                                .font(.cargoMetadata)
                                .foregroundStyle(.secondary)
                        }
                        if let filmList, !isVideoShelf {
                            filmSortMenu(filmList)
                        } else if isVideoShelf {
                            // A video shelf has its own sort bar above the video grid.
                            EmptyView()
                        } else if let shelfSort {
                            Text("Sorted by \(shelfSort.label)")
                                .font(.cargoMetadata)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Sort By", selection: $sort) {
                                ForEach(CargoTVOSLibrarySort.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 440)
                        }
                    }
                    .focusSection()
                    .onChange(of: filmList) { _, _ in listOrder = true }

                    if model.libraryItems.isEmpty {
                        CargoTVOSEmptyLibrary()
                    } else if gridItems.isEmpty {
                        CargoEmptyStateView(.library, CargoEmptyContext(isFiltered: true, isRemote: true))
                            .frame(maxWidth: .infinity, minHeight: 400)
                    } else if case .shelf(let id) = scope, let shelf = model.shelves.first(where: { $0.id == id }),
                              filmList == nil, CargoShelfFolders.browses(shelf) {
                        // A shelf shows its real folders (#210). A folder opens its own page.
                        let level = CargoShelfFolders.listing(gridItems, at: "") { $0.shelfFolders }
                        CargoTVOSFolderGrid(shelfID: id, folders: level.folders)
                        if !level.items.isEmpty {
                            if viewMode == .list {
                                CargoTVOSLibraryList(items: level.items)
                            } else {
                                CargoTVOSPosterGrid(items: level.items)
                            }
                        }
                    } else if viewMode == .list && !isVideoShelf {
                        CargoTVOSLibraryList(items: gridItems)
                    } else {
                        CargoTVOSPosterGrid(items: gridItems)
                    }
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoFocusMemory(firstID: gridItems.first?.id)
            .cargoTitleDestination()
        }
    }
}

// MARK: Library list view

/// Columned Library list view on Apple TV: mini poster + Title, Year, Language, IMDb distribution, and Bechdel.
struct CargoTVOSLibraryList: View {
    let items: [CargoRemoteLibraryItem]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 24) {
                Color.clear.frame(width: 48, height: 1)
                Text("Title")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Year")
                    .frame(width: 84, alignment: .trailing)
                Text("Language")
                    .frame(width: 150, alignment: .leading)
                Text("IMDb")
                    .frame(width: 210, alignment: .leading)
                Text("Bechdel")
                    .frame(width: 110, alignment: .center)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)

            ForEach(items) { item in
                NavigationLink(value: CargoTVOSTitleRoute(itemID: item.id)) {
                    HStack(spacing: 24) {
                        CargoTVOSArtwork(
                            url: CargoArtworkStore.tmdbURL(item.metadata?.posterURL, width: "w185") ?? item.posterImageURL,
                            symbol: item.fallbackSymbol
                        )
                            .frame(width: 48, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)
                            if item.kind == .show, item.seasonCount > 0 {
                                Text(item.seasonCount == 1 ? "1 season" : "\(item.seasonCount) seasons")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text((item.year ?? item.metadata?.year).map(String.init) ?? "-")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .trailing)

                        Text(item.metadata?.originalLanguage.map(CargoTitleFacts.languageName) ?? "-")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: 150, alignment: .leading)

                        imdbCell(item)
                            .frame(width: 210, alignment: .leading)

                        bechdelCell(item)
                            .frame(width: 110, alignment: .center)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.card)
            }
        }
    }

    @ViewBuilder
    private func imdbCell(_ item: CargoRemoteLibraryItem) -> some View {
        let histogram = item.metadata?.enrichment?.histogram
        let heatmap = item.metadata?.enrichment?.episodeHeatmap
        let score = histogram?.rating ?? item.metadata?.rating
        if score != nil || histogram != nil || heatmap != nil {
            HStack(spacing: 12) {
                if let score, score > 0 {
                    Text(String(format: "%.1f", score))
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .frame(width: 48, alignment: .leading)
                }
                if item.kind == .show, let heatmap {
                    CargoEpisodeMicroHeatmap(heatmap: heatmap, style: .tv)
                } else if item.kind != .show, let histogram {
                    CargoHistogramBars(histogram: histogram, style: .tv)
                }
            }
        } else {
            Text("-")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func bechdelCell(_ item: CargoRemoteLibraryItem) -> some View {
        if let bechdel = item.metadata?.enrichment?.assessments?.first(where: { $0.kind == .bechdel }) {
            Image(systemName: bechdel.outcome.symbol)
                .font(.callout.weight(.bold))
                .foregroundStyle(bechdel.outcome == .passes ? .green : .secondary)
                .accessibilityLabel(bechdel.accessibilityLabel)
        } else {
            Text("-")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Shelf folders

/// One folder inside a shelf, by its path inside the shelf folder.
struct CargoTVOSShelfFolderRoute: Hashable {
    let shelfID: String
    let path: String
}

/// The subfolders of one shelf level, as 16:9 tiles. A tile pushes the folder page. Nothing moves on disk.
struct CargoTVOSFolderGrid: View {
    let shelfID: String
    let folders: [CargoShelfFolders.Folder]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !folders.isEmpty {
            let columns = Array(
                repeating: GridItem(.flexible(), spacing: CargoTVOSTheme.itemSpacing, alignment: .top),
                count: CargoTVOSTheme.columns(.card, for: typeSize)
            )
            LazyVGrid(columns: columns, alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
                ForEach(folders) { folder in
                    NavigationLink(value: CargoTVOSShelfFolderRoute(shelfID: shelfID, path: folder.path)) {
                        VStack(alignment: .leading, spacing: 16) {
                            CargoTVOSArtwork(url: nil, symbol: "folder.fill")
                                .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                                .cargoFocusedArtwork()
                            VStack(alignment: .leading, spacing: 4) {
                                Text(folder.name)
                                    .font(.cargoTileTitle)
                                    .cargoTitleLines()
                                Text(folder.titleCount == 1 ? "1 title" : "\(folder.titleCount) titles")
                                    .font(.cargoTileMeta)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .cargoFocusItem("folder:" + folder.path)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(folder.name), folder, \(folder.titleCount) titles")
                }
            }
            .focusSection()
        }
    }
}

/// One folder of a shelf: its subfolders, then its titles. Back returns to the level above.
struct CargoTVOSShelfFolderView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let route: CargoTVOSShelfFolderRoute
    @AppStorage("librarySort") private var sort: CargoTVOSLibrarySort = .added

    private var listing: CargoShelfFolders.Listing<CargoRemoteLibraryItem> {
        let source = sort.ordered(model.libraryItems, recentlyAdded: model.recentlyAdded)
        var items = source.filter { $0.shelfID == route.shelfID }
        if let shelfSort = CargoShelf.sort(shelfID: route.shelfID, shelves: model.shelves) {
            items = shelfSort.ordered(items, added: \.addedAt, title: \.title, year: { $0.year ?? $0.metadata?.year })
        }
        return CargoShelfFolders.listing(items, at: route.path) { $0.shelfFolders }
    }

    var body: some View {
        let level = listing
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(route.path.split(separator: "/").last.map(String.init) ?? route.path).font(.cargoHero)
                    let shelfName = model.shelves.first { $0.id == route.shelfID }?.name ?? "Shelf"
                    Text([shelfName, CargoShelfFolders.trail(CargoShelfFolders.parent(of: route.path))]
                        .compactMap { $0 }.joined(separator: " › "))
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                if level.folders.isEmpty, level.items.isEmpty {
                    CargoEmptyStateView(.library, CargoEmptyContext(isFiltered: true, isRemote: true))
                        .frame(maxWidth: .infinity, minHeight: 400)
                }
                CargoTVOSFolderGrid(shelfID: route.shelfID, folders: level.folders)
                if !level.items.isEmpty {
                    CargoTVOSPosterGrid(items: level.items)
                }
            }
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .cargoScreenBackground()
        .cargoFocusMemory(firstID: level.folders.first.map { "folder:" + $0.path } ?? level.items.first?.id)
    }
}

// MARK: Watchlist

extension CargoTVOSClientModel {
    /// The full Watchlist: Cargo-saved titles plus the imported IMDb watchlist, deduplicated and
    /// newest first. Hides watched titles and titles the shared visibility rule hides.
    var watchlistHits: [CargoIMDbLiteSearchHit] {
        guard let snapshot else { return [] }
        let bookmarks = snapshot.imdbLiteBookmarks
        let watchlist = snapshot.watchlist
        let catalog = snapshot.personalCatalog
        if let cached = watchlistCache,
           cached.bookmarks == bookmarks,
           cached.watchlist == watchlist,
           cached.catalog == catalog {
            return cached.hits
        }

        var entries: [(hit: CargoIMDbLiteSearchHit, date: Date)] = []
        var seen: Set<String> = []

        for bookmark in bookmarks.sorted(by: { $0.savedAt > $1.savedAt }) {
            let hit = bookmark.title
            let key = hit.personalTitle.listKey
            guard seen.insert(key).inserted else { continue }
            if let state = snapshot.titleState(for: hit.personalTitle),
               state.isWatched || !CargoTitleVisibility.isVisible(state, in: .watchlist) {
                continue
            }
            entries.append((hit, bookmark.savedAt))
        }

        for item in watchlist.sorted(by: { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }) {
            let ref = item.ref
            let mediaType: CargoIMDbLiteMediaType = ref?.mediaType == .tv ? .tv : .movie
            let hit = CargoIMDbLiteSearchHit(
                tmdbID: item.metadata?.tmdbID ?? 0,
                imdbID: item.id,
                mediaType: mediaType,
                title: item.title,
                year: item.year ?? item.metadata?.year,
                overview: item.metadata?.overview,
                posterURL: item.metadata?.posterURL,
                tmdbRating: item.metadata?.rating,
                libraryItemID: nil,
                isWatchlisted: true
            )
            let key = hit.personalTitle.listKey
            guard seen.insert(key).inserted else { continue }
            if let state = snapshot.titleState(for: hit.personalTitle),
               state.isWatched || !CargoTitleVisibility.isVisible(state, in: .watchlist) {
                continue
            }
            entries.append((hit, item.addedAt ?? .distantPast))
        }

        let hits = entries.sorted { $0.date > $1.date }.map(\.hit)
        watchlistCache = (bookmarks, watchlist, catalog, hits)
        return hits
    }

    /// Watchlist titles that are in the Library.
    var watchlistLibraryItems: [CargoRemoteLibraryItem] {
        let pending = snapshot?.pendingLibraryTrash ?? []
        return watchlistHits.compactMap { hit in
            if case .ready(let id) = stage(for: hit),
               !isTrashQueued(id),
               CargoTitleVisibility.isVisibleInLibrary(itemID: id, pendingLibraryTrash: pending) {
                return libraryItem(id: id)
            }
            return nil
        }
    }

    /// Watchlist titles that are not in the Library yet.
    var watchlistOtherHits: [CargoIMDbLiteSearchHit] {
        watchlistHits.filter { hit in
            if case .ready(let id) = stage(for: hit), libraryItem(id: id) != nil { return false }
            return true
        }
    }
}

/// Watchlist: saved titles. Titles in the Library first, then the others, then Not Interested.
struct CargoTVOSWatchlistView: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        let inLibrary = model.watchlistLibraryItems
        let others = model.watchlistOtherHits
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 56) {
                    HStack(spacing: 40) {
                        Text("Watchlist").font(.cargoHero)
                        Spacer()
                        CargoTVOSRefreshButton()
                            .cargoSecondaryButtonStyle()
                    }
                    .focusSection()
                    if inLibrary.isEmpty, others.isEmpty {
                        CargoEmptyStateView(.watchlist)
                        .frame(maxWidth: .infinity, minHeight: 400)
                    }
                    if !inLibrary.isEmpty {
                        VStack(alignment: .leading, spacing: 28) {
                            Text("In Your Library").font(.cargoSection)
                            CargoTVOSPosterGrid(items: inLibrary)
                        }
                    }
                    if !others.isEmpty {
                        VStack(alignment: .leading, spacing: 28) {
                            Text("Not in Your Library").font(.cargoSection)
                            CargoTVOSHitGrid(hits: others)
                        }
                    }
                    notInterested
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .cargoScreenBackground()
            .cargoFocusMemory(firstID: inLibrary.first?.id ?? others.first?.id)
            .cargoTitleDestination()
        }
    }

    /// Titles marked Not Interested stay out of Discover. A button here undoes one.
    @ViewBuilder
    private var notInterested: some View {
        let entries = model.snapshot?.personalCatalog.notInterestedTitles ?? []
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 28) {
                Text("Not Interested").font(.cargoSection)
                Text("These titles stay out of Discover.")
                    .font(.cargoMetadata)
                    .foregroundStyle(.secondary)
                ForEach(entries, id: \.title.listKey) { entry in
                    Button {
                        Task { await model.setNotInterested(entry.title, false) }
                    } label: {
                        Label("\(entry.title.displayTitle) · Undo", systemImage: "arrow.uturn.backward")
                    }
                    .cargoSecondaryButtonStyle()
                }
            }
            .focusSection()
        }
    }
}

struct CargoTVOSPosterGrid: View {
    let items: [CargoRemoteLibraryItem]
    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: CargoTVOSTheme.itemSpacing, alignment: .top),
            count: CargoTVOSTheme.columns(.poster, for: typeSize)
        )
    }

    var body: some View {
        // A downloaded video has a 16:9 thumbnail, not a poster. Videos sit below the posters.
        let posters = items.filter { $0.kind != .video }
        let videos = items.filter { $0.kind == .video }
        VStack(alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
            if !posters.isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
                    ForEach(posters) { item in
                        CargoTVOSPosterButton(item: item)
                    }
                }
            }
            // Videos follow the one video shelf layout (cargo#346): a grid for a few, rows for many.
            if !videos.isEmpty {
                CargoTVOSVideoShelf(items: videos)
            }
        }
        .focusSection()
    }
}

// MARK: Search

/// The searches of this Apple TV: at most 10, newest first, kept on the device.
enum CargoTVOSRecentSearches {
    private static let key = "recentSearches"
    static let limit = 10

    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ text: String) -> [String] {
        var list = load().filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        list.insert(text, at: 0)
        list = Array(list.prefix(limit))
        UserDefaults.standard.set(list, forKey: key)
        return list
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// Search: titles in the Library first, then every other title from IMDb Lite. An empty query shows
/// Recent Searches and Trending.
struct CargoTVOSSearchView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var path = NavigationPath()
    @State private var query = ""
    @State private var remote: [CargoIMDbLiteSearchHit] = []
    @State private var isSearching = false
    @State private var remoteError: String?
    @State private var recent = CargoTVOSRecentSearches.load()
    @State private var trending: [CargoIMDbLiteSearchHit] = []
    @State private var scope = CargoDiscoverScope.titles
    @State private var videos: [CargoYouTubeResultRow] = []
    @State private var isSearchingVideos = false
    @State private var videoError: String?
    @State private var videoQuery = ""
    @State private var seedAdded = false

    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var results: [CargoRemoteLibraryItem] {
        guard !text.isEmpty else { return [] }
        return model.libraryItems.filter { item in
            item.title.localizedCaseInsensitiveContains(text)
                || item.year.map { String($0).contains(text) } == true
        }
    }

    /// Remote titles that are not already shown as Library posters.
    private var otherTitles: [CargoIMDbLiteSearchHit] {
        let shown = Set(results.map(\.id))
        return remote.filter { hit in
            if case .ready(let id) = model.stage(for: hit) { return !shown.contains(id) }
            return true
        }
    }

    /// Title completions: Library titles first, then IMDb Lite hits.
    private var suggestions: [String] {
        guard !text.isEmpty else { return [] }
        var seen = Set<String>()
        let names = results.map(\.title) + remote.map(\.title)
        return names.filter { seen.insert($0.lowercased()).inserted && $0.caseInsensitiveCompare(text) != .orderedSame }
            .prefix(8).map { $0 }
    }

    private var showsYouTube: Bool { scope == .youtube && model.hasVideoDiscover }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if showsYouTube {
                    youtubeContent
                } else if text.isEmpty {
                    idle
                } else if results.isEmpty, otherTitles.isEmpty, !isSearching {
                    if let remoteError {
                        ContentUnavailableView(CargoErrorCopy.searchUnavailable, systemImage: "wifi.exclamationmark", description: Text(remoteError))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 56) {
                        if !results.isEmpty {
                            VStack(alignment: .leading, spacing: 28) {
                                Text("In Your Library").font(.cargoSection)
                                CargoTVOSPosterGrid(items: results)
                            }
                        }
                        if !otherTitles.isEmpty {
                            VStack(alignment: .leading, spacing: 28) {
                                Text("More Titles").font(.cargoSection)
                                CargoTVOSHitGrid(hits: otherTitles)
                            }
                        }
                        if isSearching {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.bottom, 60)
                }
            }
            .scrollIndicators(.hidden)
            .searchable(text: $query, prompt: showsYouTube ? "Search Video or paste a link" : "Movies and shows")
            .modifier(CargoTVOSSearchScopes(scope: $scope, enabled: model.hasVideoDiscover))
            .searchSuggestions {
                if !showsYouTube {
                    ForEach(suggestions, id: \.self) { name in
                        Text(name).searchCompletion(name)
                    }
                }
            }
            .onSubmit(of: .search) {
                if showsYouTube {
                    Task { await searchYouTube() }
                } else {
                    remember()
                }
            }
            .onChange(of: model.hasVideoDiscover) { _, ready in
                if !ready { scope = .titles }
            }
            // The query stays when the scope changes (#482). The switch to YouTube counts as a submit.
            .onChange(of: scope) { _, newScope in
                if newScope == .youtube, model.hasVideoDiscover, !text.isEmpty, text != videoQuery {
                    Task { await searchYouTube() }
                }
            }
            // Clearing the field clears every scope.
            .onChange(of: text) { _, value in
                if value.isEmpty { clearYouTubeResults() }
            }
            .cargoScreenBackground()
            .cargoTitleDestination()
            .task(id: "\(text)|\(scope.rawValue)") { await searchRemote() }
            .task { await loadTrending() }
        }
        // Opening a result from a query stores the query.
        .onChange(of: path.count) { old, new in
            if new > old { remember() }
        }
    }

    /// YouTube results. A search runs when the person submits it or switches to YouTube with text in the field,
    /// never while they type: each one costs API quota.
    @ViewBuilder
    private var youtubeContent: some View {
        if isSearchingVideos {
            CargoTVOSLoadingState(title: "Searching YouTube…")
        } else if let videoError {
            ContentUnavailableView(CargoErrorCopy.youtubeSearchFailed, systemImage: "exclamationmark.triangle", description: Text(videoError))
        } else if videos.isEmpty, videoQuery.isEmpty {
            CargoTVOSDiscoverRows()
        } else if videos.isEmpty {
            ContentUnavailableView(
                videoQuery.isEmpty ? CargoDiscoverScope.youtube.emptyPrompt
                    : CargoEmptyState.make(.search, CargoEmptyContext(query: videoQuery)).title,
                systemImage: CargoDiscoverScope.youtube.symbol
            )
        } else {
            VStack(alignment: .leading, spacing: 32) {
                Button(seedAdded ? "Added to Discover" : "Add This Search to Discover", systemImage: "plus.circle") {
                    Task { seedAdded = await model.addDiscoverSeed(videoQuery) }
                }
                .cargoSecondaryButtonStyle()
                .disabled(seedAdded)
                CargoTVOSYouTubeResults(rows: videos)
            }
        }
    }

    private func clearYouTubeResults() {
        videos = []
        videoQuery = ""
        videoError = nil
        seedAdded = false
    }

    private func searchYouTube() async {
        let search = text
        guard !search.isEmpty else { return }
        videoQuery = search
        seedAdded = false
        videoError = nil
        isSearchingVideos = true
        defer { isSearchingVideos = false }
        do {
            let found = try await model.searchYouTube(search)
            guard videoQuery == search else { return }
            videos = found
        } catch {
            guard videoQuery == search else { return }
            videos = []
            videoError = error.localizedDescription
        }
    }

    /// Recent Searches, then Trending, while the query is empty.
    @ViewBuilder
    private var idle: some View {
        VStack(alignment: .leading, spacing: 56) {
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(spacing: 40) {
                        Text("Recent Searches").font(.cargoSection)
                        Spacer()
                        Button("Clear", systemImage: "xmark.circle") {
                            CargoTVOSRecentSearches.clear()
                            recent = []
                        }
                        .cargoSecondaryButtonStyle()
                    }
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: CargoTVOSTheme.itemSpacing) {
                            ForEach(recent, id: \.self) { entry in
                                Button(entry, systemImage: "clock.arrow.circlepath") { query = entry }
                                    .cargoSecondaryButtonStyle()
                            }
                        }
                    }
                    .scrollClipDisabled()
                    .scrollIndicators(.hidden)
                }
                .focusSection()
            }
            if !trending.isEmpty {
                CargoTVOSShelf(title: "Trending") {
                    ForEach(trending.filter { model.isVisibleInDiscover($0, showWatched: false) }.prefix(20)) { hit in
                        CargoTVOSHitPoster(hit: hit)
                    }
                }
            }
        }
        .padding(.bottom, 60)
    }

    private func remember() {
        guard !text.isEmpty else { return }
        recent = CargoTVOSRecentSearches.add(text)
    }

    private func loadTrending() async {
        guard trending.isEmpty,
              let page = try? await model.discover(CargoDiscoverQuery(kind: .movie, source: .trending)) else { return }
        trending = page.results
    }

    private func searchRemote() async {
        remoteError = nil
        guard scope == .titles else { return }
        guard !text.isEmpty else {
            remote = []
            isSearching = false
            return
        }
        isSearching = true
        defer { isSearching = false }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        do {
            let hits = try await model.searchTitles(text)
            guard !Task.isCancelled else { return }
            remote = hits
        } catch {
            guard !Task.isCancelled else { return }
            remote = []
            remoteError = error.localizedDescription
        }
    }
}

/// Reads the titles again from the resident. The lists keep their items and focus while it runs.
/// The button stays enabled, so it keeps the focus. A failure shows in the toast stack.
struct CargoTVOSRefreshButton: View {
    @Environment(CargoTVOSClientModel.self) private var model
    var title = "Refresh"

    var body: some View {
        Button {
            Task { await model.refreshFromUser() }
        } label: {
            Label(model.isRefreshing ? "Refreshing…" : title, systemImage: "arrow.clockwise")
        }
        .accessibilityHint("Reads the titles again from \(model.residentName ?? "your Mac")")
    }
}

private struct CargoTVOSEmptyLibrary: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        CargoEmptyStateView(.library, CargoEmptyContext(isRemote: true, residentName: model.residentName))
        .frame(maxWidth: .infinity, minHeight: 400)
    }
}

extension View {
    /// Posters push the title page by Library ID.
    func cargoTitleDestination() -> some View {
        navigationDestination(for: CargoTVOSTitleRoute.self) { route in
            CargoTVOSTitleRouteView(route: route)
        }
        .navigationDestination(for: CargoTVOSBrowseRoute.self) { route in
            CargoTVOSBrowseView(route: route)
        }
        .navigationDestination(for: CargoTVOSYouTubeVideoRoute.self) { route in
            CargoTVOSYouTubeVideoPage(videoID: route.videoID)
        }
        .navigationDestination(for: CargoTVOSYouTubeChannelRoute.self) { route in
            CargoTVOSYouTubeChannelPage(channel: route.channel)
        }
        .navigationDestination(for: CargoTVOSShelfFolderRoute.self) { route in
            CargoTVOSShelfFolderView(route: route)
        }
        .navigationDestination(for: CargoTVOSVideoChannelRoute.self) { route in
            CargoTVOSVideoChannelPage(route: route)
        }
        .navigationDestination(for: CargoTVOSDestinationRoute.self) { route in
            CargoTVOSDestinationPageView(destinationID: route.id, initialSummary: route.summary)
        }
    }
}

/// The one route to a title page. A poster names the title by its Library item or by its Discover hit.
/// The page is the same for both: the Library page while the Library has the title, else the Get page.
struct CargoTVOSTitleRoute: Hashable {
    let itemID: String?
    let hit: CargoIMDbLiteSearchHit?

    init(itemID: String) {
        self.itemID = itemID
        hit = nil
    }

    init(hit: CargoIMDbLiteSearchHit) {
        itemID = hit.libraryItemID
        self.hit = hit
    }

    /// The title key: the ref of the hit, else the Library item.
    private var key: String { hit?.ref?.key ?? hit?.id ?? itemID ?? "" }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

/// Picks the page of a route from the live snapshot. A title that reaches the Library while its Get page
/// is open turns into the Library page, where Play is the main button.
struct CargoTVOSTitleRouteView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let route: CargoTVOSTitleRoute

    init(route: CargoTVOSTitleRoute) {
        self.route = route
    }

    private var libraryItem: CargoRemoteLibraryItem? {
        if let id = route.itemID, let item = model.libraryItem(id: id) { return item }
        guard let hit = route.hit else { return nil }
        if let ref = hit.ref, let id = model.snapshot?.titleState(for: ref).libraryItemIDs.first,
           let item = model.libraryItem(id: id) {
            return item
        }
        if case .ready(let id) = model.stage(for: hit) { return model.libraryItem(id: id) }
        return nil
    }

    var body: some View {
        if let item = libraryItem {
            CargoTVOSTitleDetailView(item: item)
        } else if let hit = route.hit {
            CargoTVOSGetTitleView(hit: hit)
        } else {
            CargoEmptyStateView(.titleNotInLibrary)
                .cargoHoldsFocus()
                .cargoScreenBackground()
        }
    }
}

// MARK: Posters and cards

/// A poster that opens the title page. Only the artwork takes the focus
/// effect; the title below stays still. Play/Pause plays, a long press opens
/// the title actions.
struct CargoTVOSPosterButton: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem
    var showsSeriesYear = false

    private var displayYear: Int? {
        if item.kind != .show { return item.year }
        return showsSeriesYear ? item.metadata?.year : nil
    }

    var body: some View {
        NavigationLink(value: CargoTVOSTitleRoute(itemID: item.id)) {
            CargoTVOSPosterTile(item: item, displayYear: displayYear)
        }
        .buttonStyle(.borderless)
        .cargoFocusItem(item.id)
        .onPlayPauseCommand { Task { await model.playNextUp(item) } }
        .contextMenu { CargoTVOSTitleActions(item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [item.title]
        if let year = displayYear { parts.append(String(year)) }
        parts.append(item.kind.noun)
        parts += (model.snapshot?.titleMarks(for: item.personalTitle) ?? []).map(\.label)
        return parts.joined(separator: ", ")
    }
}

/// The long-press menu of a title. Names, groups and order come from `CargoTitleMenu`, the one menu on Mac,
/// iPhone and Apple TV. The remote runs Play, Watchlist, Watched, Not Interested and Keep Forever.
struct CargoTVOSTitleActions: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    private static let supported: Set<CargoTitleAction> = [.play, .watchlist, .follow, .dismiss, .watched, .notInterested, .keep, .trash]

    /// The title is in the Library, so the menu offers Play even before the state lists the file.
    private var state: CargoTitleState? {
        guard var state = model.titleState(for: item) else { return nil }
        if state.libraryItemIDs.isEmpty { state.libraryItemIDs = [item.id] }
        return state
    }

    var body: some View {
        if item.kind == .video {
            CargoTVOSVideoActions(item: item)
        } else if let personal = item.personalTitle, let state {
            let sections = CargoTitleMenu.sections(for: state, supported: Self.supported, cleanup: model.snapshot?.libraryCleanup)
            CargoTVOSMenuSections(sections: sections) { entry in
                switch entry.action {
                case .play: playButtons
                case .watchlist:
                    if item.personalTitle?.watchlistHit != nil {
                        Button(entry.title, systemImage: entry.symbolName) {
                            Task { await model.setOnWatchlist(item, saved: !state.savedInCargo) }
                        }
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
                        Task { await model.setWatched(item, watched: !state.isWatched) }
                    }
                case .notInterested:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setNotInterested(personal, !state.isNotInterested) }
                    }
                case .keep:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setKeepForever(personal, !state.isKept) }
                    }
                case .trash: CargoTVOSTrashButton(item: item, entry: entry)
                default: EmptyView()
                }
            }
        } else {
            playButtons
        }
    }

    @ViewBuilder
    private var playButtons: some View {
        let next = model.nextUp(for: item)
        Button(next.playTitle(isSeries: item.kind == .show), systemImage: "play.fill") {
            Task { await model.playNextUp(item) }
        }
        if next.progress != nil {
            Button(CargoTitleMenu.startOver.title, systemImage: CargoTitleMenu.startOver.symbolName) {
                Task { await model.play(item, episode: next.episode, startAt: 0) }
            }
        }
    }
}

/// The Trash item of a title menu. It goes through the undo queue: the title hides at once and the
/// toast names what moves, with Undo for 6 seconds. A title whose Trash waits on the resident offers
/// Cancel Trash Request instead, like on Mac and iPhone.
struct CargoTVOSTrashButton: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem
    let entry: CargoTitleMenuItem
    /// Closes the enclosing title page after the title enters the undo queue.
    /// Reads `@Environment(\.dismiss)` in a leaf view rather than on `CargoTVOSTitleDetailView`:
    /// on tvOS 26 inside `TabView(.sidebarAdaptable)`, a view that reads `\.dismiss` and also
    /// presents a `.navigationDestination(item:)` enters an infinite SwiftUI render loop.
    var dismissesPage = false

    var body: some View {
        if let request = model.pendingTrash(for: item) {
            Button("Cancel Trash Request", systemImage: "xmark.circle") {
                Task { await model.cancelTrash(request) }
            }
        } else if dismissesPage {
            CargoTVOSDismissingTrashButton(item: item, entry: entry)
        } else {
            Button(entry.title, systemImage: entry.symbolName, role: .destructive) {
                _ = model.trashWithUndo(item)
            }
        }
    }
}

private struct CargoTVOSDismissingTrashButton: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: CargoRemoteLibraryItem
    let entry: CargoTitleMenuItem

    var body: some View {
        Button(entry.title, systemImage: entry.symbolName, role: .destructive) {
            if model.trashWithUndo(item) { dismiss() }
        }
    }
}

extension CargoTVOSClientModel {
    /// Plays what the primary button of the title plays.
    func playNextUp(_ item: CargoRemoteLibraryItem) async {
        let next = nextUp(for: item)
        if item.kind == .show, next.episode == nil { return }
        await play(item, episode: next.episode)
    }
}

/// The label of a poster button.
private struct CargoTVOSPosterTile: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem
    let displayYear: Int?

    /// The title and the year or the Leaving Soon line under the poster.
    private var posterText: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(CargoNeutralizer.shown(item.title))
                .font(.cargoTileTitle)
                .cargoTitleLines()
            if let leaving = model.leavingBadge(item) {
                Text(leaving.text)
                    .font(.cargoTileMeta)
                    .foregroundStyle(leaving.tone.color)
            } else if let year = displayYear {
                Text(String(year))
                    .font(.cargoTileMeta)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CargoTVOSArtwork(url: item.posterImageURL, symbol: item.fallbackSymbol)
                .aspectRatio(CargoTVOSTheme.posterAspect, contentMode: .fit)
                .overlay { if model.isStarting(item) { ProgressView() } }
                .cargoFocusedArtwork()
            posterText
        }
        .cargoColumnWidth(.poster)
    }
}

/// A landscape card in Continue Watching: backdrop, gold progress, and the
/// time left or the next episode below.
private struct CargoTVOSContinueCard: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let entry: CargoContinueWatchingEntry

    private var item: CargoRemoteLibraryItem { entry.libraryItem }

    private var detail: String {
        var parts: [String] = []
        if entry.isUpNext { parts.append("Up Next") }
        if let episode = entry.nextUp.episode { parts.append(episode.label) }
        if let progress = entry.progress, let left = CargoTVOSFormat.remaining(progress) { parts.append(left) }
        return parts.joined(separator: " · ")
    }

    private var imageURL: URL? {
        CargoTVOSTheme.imageURL(model.details(for: item)?.backdropURL, width: "w780") ?? item.posterImageURL
    }

    var body: some View {
        Button {
            Task { await model.play(item, episode: entry.nextUp.episode) }
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                CargoTVOSArtwork(url: imageURL, symbol: item.fallbackSymbol)
                    .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        CargoTVOSProgressBar(fraction: CargoTVOSFormat.fraction(entry.progress))
                    }
                    .overlay {
                        if model.pendingPlaybackKey == CargoTVOSClientModel.playbackKey(
                            itemID: item.id, episode: entry.nextUp.episode
                        ) {
                            ProgressView()
                        }
                    }
                    .cargoFocusedArtwork()
                VStack(alignment: .leading, spacing: 4) {
                    Text(CargoNeutralizer.shown(item.title))
                        .font(.cargoTileTitle)
                        .cargoTitleLines()
                    Text(detail)
                        .font(.cargoTileMeta)
                        .foregroundStyle(.secondary)
                        .cargoTitleLines()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cargoColumnWidth(.card)
        }
        .buttonStyle(.borderless)
        .cargoFocusItem(item.id)
        .onPlayPauseCommand { Task { await model.play(item, episode: entry.nextUp.episode) } }
        .contextMenu { CargoTVOSTitleActions(item: item) }
        .task(id: "\(item.id)|\(model.isConnected)") { await model.loadDetails(for: item) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Continue watching \(item.title), \(detail)")
    }
}

/// The Titles | YouTube scope control of Search. It shows only when the resident has the YouTube key and tools.
private struct CargoTVOSSearchScopes: ViewModifier {
    @Binding var scope: CargoDiscoverScope
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.searchScopes($scope) {
                Text(CargoDiscoverScope.titles.label).tag(CargoDiscoverScope.titles)
                Text(CargoDiscoverScope.youtube.label).tag(CargoDiscoverScope.youtube)
            }
        } else {
            content
        }
    }
}

