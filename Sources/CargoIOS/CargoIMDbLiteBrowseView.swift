import CargoRemoteKit
import SwiftUI

struct CargoIMDbLiteBrowseView: View {
    // TMDB also has a UK company named A24.
    private static let a24 = CargoIMDbLiteCompany(id: 41077, name: "A24", logoURL: nil, originCountry: "US")

    @Environment(CargoClientModel.self) private var model

    @State private var query = ""
    @State private var mediaType: CargoIMDbLiteMediaType = .all
    @State private var submittedMediaType: CargoIMDbLiteMediaType = .all
    @State private var submittedQuery = ""
    @State private var selectedCompany: CargoIMDbLiteCompany?
    @State private var hits: [CargoIMDbLiteSearchHit] = []
    @State private var nextPage: Int?
    @State private var loadedTrending = false
    @State private var hasSearched = false
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var activeSearchID = UUID()

    @State private var companyQuery = ""
    @State private var companies: [CargoIMDbLiteCompany] = []
    @State private var isSearchingCompanies = false
    @State private var hasSearchedCompanies = false
    @State private var companyError: String?
    @State private var activeCompanySearchID = UUID()
    @State private var isCompanyPickerExpanded = false

    @State private var selectedDetail: CargoTitleDetail?
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var releaseSearchQuery: String?

    private var showingTrending: Bool { selectedCompany == nil && submittedQuery.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                searchControls
                companyBrowser
                titleResults
            }
            .padding()
        }
        .navigationTitle(selectedCompany?.name ?? "Discover")
        .navigationBarTitleDisplayMode(selectedCompany == nil ? .large : .inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                CargoMediaViewModeMenu(selection: $viewMode)
            }
        }
        .onChange(of: mediaType) { _, newValue in
            guard !showingTrending, releaseSearchQuery == nil else { return }
            submittedMediaType = newValue
            invalidateTitleSearch(clearResults: true)
            Task { await loadTitlePage(1) }
        }
        .navigationDestination(item: $releaseSearchQuery) { query in
            ScrollView {
                CargoIMDbLiteChillSearchResultsView(query: query, returnTitle: nil) { releaseSearchQuery = nil }
            }
        }
        .task(id: model.isConnected) {
            guard model.isConnected, showingTrending, !loadedTrending, !isSearching else { return }
            await loadTitlePage(1)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField("Title, IMDb ID, or URL", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(startTitleSearch)
                Button(action: startTitleSearch) {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.borderedProminent)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.isConnected)
                .accessibilityLabel("Search titles")
            }

            Picker("Media type", selection: $mediaType) {
                ForEach(CargoIMDbLiteMediaType.allCases) { type in
                    Text(type.title).tag(type)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                Button { browse(company: Self.a24) } label: {
                    Label("Browse A24", systemImage: "building.2")
                }
                .disabled(!model.isConnected)
                NavigationLink {
                    CargoIMDbLitePeopleSearchView()
                } label: {
                    Label("People", systemImage: "person.crop.circle")
                }
                if !showingTrending {
                    Button("Trending", action: returnToTrending)
                        .disabled(!model.isConnected)
                }
            }
            .buttonStyle(.bordered)

            if !model.isConnected {
                Label("Connect to the Cargo resident to search titles and companies.", systemImage: "network.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var companyBrowser: some View {
        DisclosureGroup("Browse production companies", isExpanded: $isCompanyPickerExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    TextField("Company name", text: $companyQuery)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit(searchCompanies)
                    Button("Find") { searchCompanies() }
                        .buttonStyle(.bordered)
                        .disabled(companyQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.isConnected)
                }

                if let selectedCompany {
                    HStack {
                        Label("Filtering by \(selectedCompany.name)", systemImage: "line.3.horizontal.decrease.circle.fill")
                            .font(.subheadline)
                        Spacer()
                        Button("Clear", action: returnToTrending)
                            .font(.subheadline)
                    }
                }

                if let companyError {
                    Text(companyError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                ForEach(companies) { company in
                    Button { browse(company: company) } label: {
                        HStack(spacing: 10) {
                            if let logoURL = company.logoURL, let url = URL(string: logoURL) {
                                AsyncImage(url: url) { image in
                                    image.resizable().scaledToFit()
                                } placeholder: {
                                    Image(systemName: "building.2")
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 42, height: 30)
                            } else {
                                Image(systemName: "building.2")
                                    .frame(width: 42, height: 30)
                                    .foregroundStyle(.secondary)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(company.name)
                                    .font(.subheadline.weight(.medium))
                                if let country = company.originCountry, !country.isEmpty {
                                    Text(country)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if isSearchingCompanies && companies.isEmpty {
                    ProgressView("Finding companies…")
                        .font(.caption)
                } else if hasSearchedCompanies, companies.isEmpty, companyError == nil {
                    Label("No production companies found.", systemImage: "building.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 10)
        }
        .font(.headline)
        .padding(14)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var titleResults: some View {
        if let selectedCompany {
            Label("Titles from \(selectedCompany.name)", systemImage: "building.2")
                .font(.title3.weight(.semibold))
        } else {
            Text(showingTrending ? "Trending Movies" : "Search results")
                .font(.title3.weight(.semibold))
        }

        if let searchError, hits.isEmpty {
            ContentUnavailableView {
                Label("Couldn’t load titles", systemImage: "exclamationmark.magnifyingglass")
            } description: {
                Text(searchError)
            } actions: {
                Button("Retry") { Task { await loadTitlePage(nextPage ?? 1) } }
                    .disabled(!model.isConnected)
            }
        } else if hits.isEmpty, isSearching {
            ProgressView(showingTrending ? "Loading trending movies…" : "Loading titles…")
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if hits.isEmpty, hasSearched {
            ContentUnavailableView(
                "No titles found",
                systemImage: "film",
                description: selectedCompany.map { Text($0.name) } ?? (showingTrending ? nil : Text(submittedQuery))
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
                Button("Retry") { Task { await loadTitlePage(nextPage ?? 1) } }
                    .buttonStyle(.bordered)
            }
        }

        if isSearching, !hits.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
        }

        if let nextPage, searchError == nil {
            Button("Load more titles") { Task { await loadTitlePage(nextPage) } }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .disabled(isSearching || !model.isConnected)
        }
    }

    private func titleRow(_ hit: CargoIMDbLiteSearchHit) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { selectedDetail = detail(for: hit) } label: {
                CargoMediaLine(
                    title: hit.title,
                    subtitle: subtitle(for: hit),
                    posterURL: hit.posterURL,
                    badge: cardBadge(for: hit)
                )
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                if let libraryItem = libraryItem(for: hit) {
                    Button {
                        model.requestedLibraryItem = libraryItem
                    } label: {
                        Label("Open in Library", systemImage: "film.stack")
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if hit.libraryItemID != nil {
                    Label("In Library", systemImage: "film.stack")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(.vertical, 8)
        .contextMenu { titleMenu(hit) }
    }

    private func posterTile(_ hit: CargoIMDbLiteSearchHit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { selectedDetail = detail(for: hit) } label: {
                CargoPosterCard(
                    title: hit.title,
                    subtitle: subtitle(for: hit),
                    posterURL: hit.posterURL,
                    badge: cardBadge(for: hit)
                )
            }
            .buttonStyle(.plain)
            if let libraryItem = libraryItem(for: hit) {
                Button {
                    model.requestedLibraryItem = libraryItem
                } label: {
                    Label("Open in Library", systemImage: "film.stack")
                        .font(.caption2.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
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

    private func startTitleSearch() {
        let searchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !searchQuery.isEmpty else { return }
        selectedCompany = nil
        submittedQuery = searchQuery
        submittedMediaType = mediaType
        invalidateTitleSearch(clearResults: true)
        releaseSearchQuery = nil
        Task { await loadTitlePage(1) }
    }

    private func browse(company: CargoIMDbLiteCompany) {
        selectedCompany = company
        query = ""
        submittedQuery = ""
        submittedMediaType = mediaType
        invalidateTitleSearch(clearResults: true)
        releaseSearchQuery = nil
        isCompanyPickerExpanded = true
        Task { await loadTitlePage(1) }
    }

    private func returnToTrending() {
        selectedCompany = nil
        query = ""
        submittedQuery = ""
        loadedTrending = false
        invalidateTitleSearch(clearResults: true)
        Task { await loadTitlePage(1) }
    }

    private func searchCompanies() {
        let value = companyQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let requestID = UUID()
        activeCompanySearchID = requestID
        isSearchingCompanies = true
        hasSearchedCompanies = true
        companyError = nil
        companies = []
        isCompanyPickerExpanded = true
        Task {
            do {
                let matches = try await model.searchIMDbLiteCompanies(query: value)
                guard activeCompanySearchID == requestID else { return }
                companies = matches
            } catch {
                guard activeCompanySearchID == requestID else { return }
                companyError = error.localizedDescription
            }
            if activeCompanySearchID == requestID { isSearchingCompanies = false }
        }
    }

    private func loadTitlePage(_ page: Int) async {
        let company = selectedCompany
        let searchQuery = company == nil ? submittedQuery : ""
        if let company, company.id <= 0 {
            searchError = "Enter a title or choose a production company first."
            hasSearched = true
            return
        }
        guard model.isConnected else {
            searchError = "Connect to your Cargo resident to search titles."
            hasSearched = true
            return
        }

        let requestID = UUID()
        activeSearchID = requestID
        hasSearched = true
        isSearching = true
        searchError = nil
        defer { if activeSearchID == requestID { isSearching = false } }
        do {
            let response: CargoIMDbLiteSearchPage
            if showingTrending {
                response = try await model.imdbLiteTrending(page: page)
            } else {
                response = try await model.searchIMDbLite(
                    query: searchQuery, mediaType: submittedMediaType, companyID: company?.id, page: page
                )
            }
            guard !Task.isCancelled, activeSearchID == requestID else { return }
            if showingTrending, page == 1 { loadedTrending = true }
            if page == 1 {
                hits = response.results
            } else {
                var combined = hits
                for hit in response.results where !combined.contains(where: { $0.id == hit.id }) {
                    combined.append(hit)
                }
                hits = combined
            }
            nextPage = response.nextPage
        } catch {
            guard !Task.isCancelled, activeSearchID == requestID else { return }
            searchError = error.localizedDescription
        }
    }

    private func invalidateTitleSearch(clearResults: Bool) {
        activeSearchID = UUID()
        isSearching = false
        searchError = nil
        hasSearched = false
        if clearResults {
            hits = []
            nextPage = nil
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

private struct CargoIMDbLitePeopleSearchView: View {
    private struct Search: Identifiable {
        let id = UUID()
        let query: String
    }

    @Environment(CargoClientModel.self) private var model
    @State private var query = ""
    @State private var search: Search?
    @State private var results: [CargoIMDbLitePersonSummary] = []
    @State private var nextPage: Int?
    @State private var loading = false
    @State private var error: String?
    @State private var loadedFirstPage = false

    var body: some View {
        List {
            ForEach(results) { person in
                NavigationLink {
                    CargoIMDbLitePersonView(id: person.id, name: person.name, profileURL: person.profileURL)
                } label: {
                    CargoMediaLine(
                        title: person.name,
                        subtitle: person.knownForDepartment ?? "",
                        posterURL: person.profileURL
                    )
                }
            }
            if let error, let search {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Button("Retry") { Task { await load(search, page: nextPage ?? 1) } }
                }
            } else if loading {
                ProgressView("Finding people…")
            } else if let nextPage, let search {
                Button("Load more people") { Task { await load(search, page: nextPage) } }
            } else if results.isEmpty {
                ContentUnavailableView(
                    search == nil ? "Search for a person" : "No people found",
                    systemImage: "person.crop.circle",
                    description: Text(search?.query ?? "Enter an actor, director, or creator’s name.")
                )
            }
        }
        .navigationTitle("People")
        .searchable(text: $query, prompt: "Name")
        .onSubmit(of: .search, startSearch)
        .task(id: search?.id) {
            if let search, !loadedFirstPage { await load(search, page: 1) }
        }
    }

    private func startSearch() {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        results = []
        nextPage = nil
        loadedFirstPage = false
        error = nil
        loading = true
        search = Search(query: name)
    }

    private func load(_ request: Search, page: Int) async {
        loading = true
        error = nil
        defer { if search?.id == request.id { loading = false } }
        do {
            let response = try await model.searchIMDbLitePeople(query: request.query, page: page)
            guard search?.id == request.id, !Task.isCancelled else { return }
            var seen = Set(results.map(\.id))
            results.append(contentsOf: response.results.filter { seen.insert($0.id).inserted })
            nextPage = response.nextPage
            if page == 1 { loadedFirstPage = true }
        } catch {
            guard search?.id == request.id, !Task.isCancelled else { return }
            self.error = error.localizedDescription
            if page == 1 { loadedFirstPage = true }
        }
    }
}
