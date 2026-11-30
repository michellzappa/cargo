import CargoRemoteKit
import SwiftUI

struct CargoIMDbLiteBrowseView: View {
    @Environment(CargoClientModel.self) private var model

    @State private var query = ""
    @State private var scope = CargoDiscoverScope.titles
    @State private var lookup = CargoDiscoverLookup()
    @FocusState private var searchFocused: Bool
    @State private var mediaType: CargoIMDbLiteMediaType = .all
    @Binding var requestedGenre: CargoIMDbLiteGenre?
    @State private var source: CargoDiscoverSource = .trending
    @State private var cachedAt: Date?
    @State private var isGenrePickerPresented = false
    @State private var hits: [CargoIMDbLiteSearchHit] = []
    @State private var nextPage: Int?
    @State private var hasSearched = false
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var activeSearchID = UUID()

    @State private var selectedDetail: CargoTitleDetail?
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var selectionFeedback = 0
    @State private var releaseSearchQuery: String?

    private var activeGenre: CargoIMDbLiteGenre? {
        if case .genre(let genre) = source { return genre }
        return nil
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                searchControls
                if scope == .titles {
                    titleResults
                } else {
                    lookupResults
                }
            }
            .padding()
        }
        .navigationTitle("Discover")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if scope == .titles {
                ToolbarItem(placement: .topBarTrailing) {
                    let nextMode: CargoMediaViewMode = viewMode == .posters ? .list : .posters
                    Button("Show \(nextMode.title)", systemImage: nextMode.symbolName) {
                        viewMode = nextMode
                        selectionFeedback += 1
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityValue(viewMode.title)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: selectionFeedback)
        .onChange(of: requestedGenre, initial: true) { _, genre in
            guard let genre else { return }
            requestedGenre = nil
            selectedDetail = nil
            selectSource(.genre(genre))
        }
        .navigationDestination(item: $releaseSearchQuery) { query in
            ScrollView {
                CargoIMDbLiteChillSearchResultsView(query: query, returnTitle: nil) { releaseSearchQuery = nil }
            }
        }
        .task(id: model.isConnected) {
            guard model.isConnected else { return }
            if scope == .titles, !hasSearched, !isSearching {
                await loadTitlePage(1, searchID: activeSearchID)
            } else if scope != .titles {
                requestLookup(debounce: true)
            }
        }
        .onChange(of: query) { _, value in
            if scope == .titles {
                if value.isEmpty, case .search = source { selectSource(.trending) }
            } else {
                requestLookup(debounce: true)
            }
        }
        .popover(isPresented: $isGenrePickerPresented) {
            CargoIMDbLiteGenrePicker(selectedGenre: activeGenre) { genre in
                isGenrePickerPresented = false
                selectSource(.genre(genre))
            }
            .presentationCompactAdaptation(.sheet)
        }
        .sheet(item: $selectedDetail) { detail in
            CargoTitleDetailView(
                detail: detail,
                onCompanySelected: browse(company:)
            ) { action in
                switch action {
                case .searchReleases(let query):
                    releaseSearchQuery = query
                case .subscribeSeries(let imdbID, let tmdbID, let title, let year):
                    Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                case .sendMovie(let id):
                    Task { await model.execute(.sendChillMovie(id: id)) }
                case .playLibraryItem(let id):
                    Task { await model.execute(.playLibraryItem(id: id)) }
                case .playLibraryEpisode(let id, let season, let episode):
                    Task { await model.execute(.playLibraryEpisode(id: id, season: season, episode: episode)) }
                }
            }
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(CargoDiscoverScope.allCases) { choice in
                        Button { changeScope(choice) } label: {
                            Label(choice.label, systemImage: scope == choice ? "checkmark" : choice.symbol)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(scope.label)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                }
                .accessibilityLabel("Search scope")
                .accessibilityValue(scope.label)

                TextField(scope.prompt, text: $query)
                    .focused($searchFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(submitSearch)
                    .accessibilityLabel("Search \(scope.label)")

                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }

                Button(action: submitSearch) {
                    Image(systemName: "magnifyingglass")
                        .frame(minWidth: 30, minHeight: 34)
                }
                .buttonStyle(.bordered)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.isConnected)
                .accessibilityLabel("Search")

                if scope == .titles { filters }
            }

            if !model.isConnected {
                Label("Connect to your Cargo resident to search.", systemImage: "network.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var filters: some View {
        Menu {
            Section("Browse") {
                Button { selectSource(.trending) } label: {
                    Label("Trending Movies", systemImage: source == .trending ? "checkmark" : "chart.line.uptrend.xyaxis")
                }
                Button { selectSource(.recent) } label: {
                    Label("Recent", systemImage: source == .recent ? "checkmark" : "clock")
                }
                Button("Choose Genre…", systemImage: "tag") { isGenrePickerPresented = true }
            }
            if source.mediaTypes.count > 1 {
                Section("Media Type") {
                    ForEach(source.mediaTypes) { type in
                        Button {
                            guard mediaType != type else { return }
                            mediaType = type
                            selectionFeedback += 1
                            restartTitleSearch()
                        } label: {
                            Label(type.title, systemImage: mediaType == type ? "checkmark" : "film")
                        }
                    }
                }
            }
            if source.filterName != nil {
                Button("Clear Filter", systemImage: "xmark.circle") { selectSource(.trending) }
            }
        } label: {
            Image(systemName: source.filterName == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                .frame(minWidth: 30, minHeight: 34)
        }
        .buttonStyle(.bordered)
        .disabled(!model.isConnected)
        .accessibilityLabel("Filters")
        .accessibilityValue(source.filterName ?? "Trending Movies")
    }

    @ViewBuilder
    private var lookupResults: some View {
        ForEach(lookup.matches) { match in
            switch match {
            case .person(let person):
                NavigationLink {
                    CargoIMDbLitePersonView(id: person.id, name: person.name, profileURL: person.profileURL)
                } label: {
                    CargoMediaLine(title: person.name, subtitle: person.knownForDepartment, posterURL: person.profileURL)
                }
                .buttonStyle(.plain)
            case .company(let company):
                companyRow(company)
            }
        }
        if let error = lookup.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.red)
            Button("Retry") { lookup.retry() }
                .buttonStyle(.bordered)
                .disabled(!model.isConnected)
        } else if lookup.isLoading {
            ProgressView().frame(maxWidth: .infinity)
        } else if let page = lookup.nextPage {
            Color.clear.frame(height: 1)
                .accessibilityHidden(true)
                .id(page)
                .onAppear { if model.isConnected { lookup.loadMore() } }
        } else if lookup.matches.isEmpty {
            if scope == .companies, lookup.query.isEmpty, query.isEmpty {
                companyRow(CargoDiscoverLookupPage.featuredCompany)
            } else {
                ContentUnavailableView(
                    lookup.query.isEmpty ? scope.emptyPrompt : "No results for “\(lookup.query)”",
                    systemImage: scope.symbol
                )
            }
        }
    }

    private func companyRow(_ company: CargoIMDbLiteCompany) -> some View {
        Button { browse(company: company) } label: {
            HStack {
                CargoMediaLine(title: company.name, subtitle: company.originCountry, posterURL: company.logoURL)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.isConnected)
    }

    @ViewBuilder
    private var titleResults: some View {
        HStack {
            Text(source.heading)
                .font(.title3.weight(.semibold))
            if mediaType != .all, !source.mediaTypes.isEmpty {
                Text(mediaType.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        if let cachedAt {
            Label(CargoDiscoverSource.cacheLabel(fetchedAt: cachedAt), systemImage: "clock.arrow.circlepath")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if let searchError, hits.isEmpty {
            ContentUnavailableView {
                Label("Couldn’t load titles", systemImage: "exclamationmark.magnifyingglass")
            } description: {
                Text(searchError)
            } actions: {
                Button("Retry") { requestTitlePage(nextPage ?? 1) }
                    .disabled(!model.isConnected)
            }
        } else if hits.isEmpty, isSearching {
            ProgressView("Loading titles…")
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if hits.isEmpty, hasSearched, nextPage == nil {
            ContentUnavailableView(
                "No titles found",
                systemImage: "film",
                description: Text(source.heading)
            )
            .frame(maxWidth: .infinity, minHeight: 170)
        } else if !hits.isEmpty {
            if viewMode == .posters {
                CargoPosterGrid {
                    ForEach(hits) { hit in
                        posterTile(hit)
                    }
                }
            } else {
                ForEach(hits) { hit in
                    titleRow(hit)
                    Divider()
                }
            }
            if let searchError {
                Label(searchError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                Button("Retry") { requestTitlePage(nextPage ?? 1) }
                    .buttonStyle(.bordered)
            }
        }

        if isSearching, !hits.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
        }

        if let nextPage, searchError == nil, !isSearching, model.isConnected,
           selectedDetail == nil, releaseSearchQuery == nil {
            Color.clear
                .frame(height: 1)
                .accessibilityHidden(true)
                .id(nextPage)
                .onAppear { requestTitlePage(nextPage) }
        }
    }

    private func titleRow(_ hit: CargoIMDbLiteSearchHit) -> some View {
        let presentation = CargoDiscoverRowPresentation(
            hit: hit,
            isSaved: model.isIMDbLiteBookmarked(hit)
        )
        return VStack(alignment: .leading, spacing: 10) {
            Button { selectedDetail = detail(for: hit) } label: {
                HStack(alignment: .top, spacing: 10) {
                    CargoPosterImage(urlString: hit.posterURL, cornerRadius: 6)
                        .frame(width: 44, height: 66)
                        .clipped()

                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(presentation.metadata)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if let synopsis = presentation.synopsis {
                            Text(synopsis)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if let status = presentation.status {
                            Text(status.label)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            if let libraryItem = libraryItem(for: hit) {
                HStack(spacing: 8) {
                    Button {
                        model.requestedLibraryItem = libraryItem
                    } label: {
                        Label("Open in Library", systemImage: "film.stack")
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
        .padding(.vertical, 8)
        .contextMenu { titleMenu(hit) }
    }

    private func posterTile(_ hit: CargoIMDbLiteSearchHit) -> some View {
        let openLibrary: (() -> Void)? = libraryItem(for: hit).map { item in
            { model.requestedLibraryItem = item }
        }
        return CargoPosterCard(
            title: hit.title, subtitle: subtitle(for: hit), posterURL: hit.posterURL, badge: cardBadge(for: hit),
            onOpen: { selectedDetail = detail(for: hit) }, onOpenLibrary: openLibrary
        )
        .contextMenu { titleMenu(hit) }
    }

    @ViewBuilder
    private func titleMenu(_ hit: CargoIMDbLiteSearchHit) -> some View {
        Button("View Details", systemImage: "info.circle") {
            selectedDetail = detail(for: hit)
        }
        Button("Search Releases", systemImage: "magnifyingglass") {
            startReleaseSearch(for: hit)
        }
        .disabled(!model.isConnected)

        let isSaved = model.isIMDbLiteBookmarked(hit)
        Button(isSaved ? "Remove from Watchlist" : "Save to Watchlist", systemImage: isSaved ? "bookmark.slash" : "bookmark") {
            Task { await model.setIMDbLiteBookmark(hit, isSaved: !isSaved) }
        }
        .disabled(!model.isConnected)

        if let libraryItem = libraryItem(for: hit) {
            Button("Open in Library", systemImage: "film.stack") {
                model.requestedLibraryItem = libraryItem
            }
        }
    }

    private func cardBadge(for hit: CargoIMDbLiteSearchHit) -> String? {
        if hit.libraryItemID != nil { return "In Library" }
        if model.isIMDbLiteBookmarked(hit) { return "Saved in Cargo" }
        if hit.isWatchlisted { return "IMDb Watchlist" }
        return nil
    }

    private func startReleaseSearch(for hit: CargoIMDbLiteSearchHit) {
        let query = hit.year.map { "\(hit.title) \($0)" } ?? hit.title
        releaseSearchQuery = query
    }

    private func changeScope(_ choice: CargoDiscoverScope) {
        guard choice != scope else { return }
        selectionFeedback += 1
        lookup.clear()
        scope = choice
        if choice == .titles, case .search(let titleQuery) = source {
            query = titleQuery
        } else {
            query = ""
        }
        if choice != .titles { searchFocused = true }
        if choice == .titles, !hasSearched, !isSearching { requestTitlePage(1) }
    }

    private func submitSearch() {
        let searchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !searchQuery.isEmpty, model.isConnected else { return }
        searchFocused = false
        if scope == .titles {
            selectSource(.search(searchQuery))
        } else {
            requestLookup(debounce: false)
        }
    }

    private func requestLookup(debounce: Bool) {
        guard scope != .titles, model.isConnected else { return }
        lookup.search(scope: scope, text: query, debounce: debounce) { [model] scope, text, page in
            if scope == .people {
                return .init(people: try await model.searchIMDbLitePeople(query: text, page: page))
            }
            return .init(companies: try await model.searchIMDbLiteCompanies(query: text), query: text)
        }
    }

    private func browse(company: CargoIMDbLiteCompany) {
        selectSource(.company(company))
    }

    private func selectSource(_ newSource: CargoDiscoverSource) {
        if source != newSource, newSource.filterName != nil || source.filterName != nil {
            selectionFeedback += 1
        }
        lookup.clear()
        scope = .titles
        searchFocused = false
        source = newSource
        if newSource != .trending {
            mediaType = newSource.defaultMediaType(keeping: mediaType)
        }
        if case .search(let searchQuery) = newSource {
            query = searchQuery
        } else {
            query = ""
        }
        releaseSearchQuery = nil
        restartTitleSearch()
    }

    private func restartTitleSearch() {
        activeSearchID = UUID()
        isSearching = false
        searchError = nil
        cachedAt = nil
        hasSearched = false
        hits = []
        nextPage = nil
        requestTitlePage(1)
    }

    private func requestTitlePage(_ page: Int) {
        let searchID = activeSearchID
        Task { await loadTitlePage(page, searchID: searchID) }
    }

    private func loadTitlePage(_ page: Int, searchID: UUID) async {
        guard activeSearchID == searchID, !isSearching else { return }
        guard model.isConnected else {
            searchError = "Connect to your Cargo resident to search titles."
            hasSearched = true
            return
        }

        hasSearched = true
        isSearching = true
        searchError = nil
        defer {
            if activeSearchID == searchID {
                isSearching = false
                if Task.isCancelled, page == 1 { hasSearched = false }
            }
        }
        do {
            let response: CargoIMDbLiteSearchPage
            switch source.request(mediaType: mediaType, page: page) {
            case .trending(let number):
                response = try await model.imdbLiteTrending(page: number)
            case .recent(let recent):
                response = try await model.imdbLiteRecent(recent)
            case .search(let search):
                response = try await model.searchIMDbLite(search)
            }
            guard !Task.isCancelled, activeSearchID == searchID else { return }
            if page == 1 {
                hits = response.results
            } else {
                var seen = Set(hits.map(\.id))
                hits.append(contentsOf: response.results.filter { seen.insert($0.id).inserted })
            }
            nextPage = response.nextPage.flatMap { $0 > page ? $0 : nil }
            cachedAt = [cachedAt, response.cachedAt].compactMap { $0 }.min()
        } catch {
            guard !Task.isCancelled, activeSearchID == searchID else { return }
            searchError = error.localizedDescription
        }
    }

    private func libraryItem(for hit: CargoIMDbLiteSearchHit) -> CargoRemoteLibraryItem? {
        guard let libraryItemID = hit.libraryItemID else { return nil }
        return model.snapshot?.library.first(where: { $0.id == libraryItemID })
    }

    private func subtitle(for hit: CargoIMDbLiteSearchHit) -> String {
        [
            hit.mediaType == .movie ? "Movie" : "TV",
            hit.year.map { String($0) },
            hit.tmdbRating.map { "TMDB \($0.formatted(.number.precision(.fractionLength(1))))" }
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private func detail(for hit: CargoIMDbLiteSearchHit) -> CargoTitleDetail {
        let titleQuery = hit.year.map { "\(hit.title) \($0)" } ?? hit.title
        let subtitle = [hit.year.map { String($0) }, hit.mediaType == .movie ? "Movie" : "TV"]
            .compactMap { $0 }
            .joined(separator: " · ")
        return CargoTitleDetail(
            id: hit.id,
            title: hit.title,
            subtitle: subtitle,
            posterURL: hit.posterURL,
            rating: hit.tmdbRating,
            ratingSource: hit.tmdbRating == nil ? nil : "TMDB",
            overview: hit.overview,
            metadataLine: nil,
            action: .searchReleases(query: titleQuery),
            subscribeSeries: hit.mediaType == .tv
                ? model.seriesSubscribeAction(imdbID: hit.imdbID, tmdbID: hit.tmdbID, title: hit.title, year: hit.year)
                : nil,
            episodes: [],
            imdbLiteKey: hit.id,
            bookmarkHit: hit
        )
    }
}

private struct CargoIMDbLiteGenrePicker: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let selectedGenre: CargoIMDbLiteGenre?
    let onSelect: (CargoIMDbLiteGenre) -> Void
    @State private var genres: [CargoIMDbLiteGenre] = []
    @State private var error: String?
    @State private var isLoading = true
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    ProgressView("Loading genres…")
                } else if let error {
                    Text(error)
                    Button("Retry") { attempt += 1 }
                } else if genres.isEmpty {
                    Text("No genres found")
                }
                ForEach(genres) { genre in
                    Button {
                        onSelect(genre)
                    } label: {
                        HStack {
                            Text(genre.name)
                            Spacer()
                            if genre.mediaTypes.count == 1 {
                                Text(genre.mediaTypes[0].title).foregroundStyle(.secondary)
                            }
                            if selectedGenre?.id == genre.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Genres")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: attempt) {
            isLoading = true
            error = nil
            do {
                let options = try await model.imdbLiteGenres()
                guard !Task.isCancelled else { return }
                genres = options
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            isLoading = false
        }
    }
}
