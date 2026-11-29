import CargoRemoteKit
import SwiftUI

struct CargoIMDbLiteBrowseView: View {
    @Environment(CargoClientModel.self) private var model

    @State private var query = ""
    @State private var mediaType: CargoIMDbLiteMediaType = .all
    @State private var submittedMediaType: CargoIMDbLiteMediaType = .all
    @State private var submittedQuery = ""
    @State private var selectedCompany: CargoIMDbLiteCompany?
    @State private var hits: [CargoIMDbLiteSearchHit] = []
    @State private var nextPage: Int?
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
    @State private var releaseSearchResults: CargoRemoteSearchState?
    @State private var releaseSearchError: String?
    @State private var confirmation: CargoRowConfirmation?

    private var navigationTitle: String {
        if releaseSearchQuery != nil { return "Chill Releases" }
        return selectedCompany?.name ?? "Titles"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let releaseSearchQuery {
                    releaseResults(for: releaseSearchQuery)
                } else {
                    searchControls
                    companyBrowser
                    titleResults
                }
            }
            .padding()
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if releaseSearchQuery != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back to Titles") {
                        self.releaseSearchQuery = nil
                        releaseSearchResults = nil
                        releaseSearchError = nil
                    }
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    CargoMediaViewModeMenu(selection: $viewMode)
                }
            }
        }
        .onChange(of: mediaType) { _, newValue in
            guard hasSearched, releaseSearchQuery == nil else { return }
            submittedMediaType = newValue
            invalidateTitleSearch(clearResults: true)
            Task { await loadTitlePage(1) }
        }
        .task(id: releaseSearchQuery) {
            guard let releaseSearchQuery else { return }
            await loadReleaseSearch(releaseSearchQuery)
        }
        .sheet(item: $selectedDetail) { detail in
            CargoTitleDetailView(
                detail: detail,
                showsProviderLinks: false,
                onCompanySelected: browse(company:)
            ) { action in
                switch action {
                case .searchReleases(let query):
                    startReleaseSearch(query)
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
        .cargoConfirm($confirmation)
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
                Button(action: browseA24) {
                    Label("Browse A24", systemImage: "building.2")
                }
                .buttonStyle(.bordered)
                .disabled(!model.isConnected || isSearchingCompanies)
                if isSearchingCompanies {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
            }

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
                        Button("Clear") { clearCompanyFilter() }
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
        } else if hasSearched {
            Text("Search results")
                .font(.title3.weight(.semibold))
        } else {
            ContentUnavailableView(
                "Search for a title",
                systemImage: "text.magnifyingglass",
                description: Text("Search by title, IMDb ID, or IMDb URL, or browse a production company.")
            )
            .frame(maxWidth: .infinity, minHeight: 170)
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
            ProgressView(selectedCompany.map { "Loading \($0.name) titles…" } ?? "Searching titles…")
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if hits.isEmpty, hasSearched {
            ContentUnavailableView(
                "No titles found",
                systemImage: "film",
                description: Text(selectedCompany?.name ?? submittedQuery)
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
                    badge: hit.libraryItemID != nil ? "In Library" : (hit.isWatchlisted ? "Watchlist" : nil)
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
    }

    private func posterTile(_ hit: CargoIMDbLiteSearchHit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { selectedDetail = detail(for: hit) } label: {
                CargoPosterCard(
                    title: hit.title,
                    subtitle: subtitle(for: hit),
                    posterURL: hit.posterURL,
                    badge: hit.isWatchlisted ? "Watchlist" : (hit.libraryItemID == nil ? nil : "In Library")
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
    }

    @ViewBuilder
    private func releaseResults(for request: String) -> some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            Text("Releases for \(request)")
                .font(.title3.weight(.semibold))

            if let releaseSearchError {
                ContentUnavailableView {
                    Label("Couldn’t search Chill", systemImage: "magnifyingglass")
                } description: {
                    Text(releaseSearchError)
                } actions: {
                    Button("Retry") { Task { await loadReleaseSearch(request) } }
                }
            } else if let releaseSearchResults {
                if releaseSearchResults.results.isEmpty {
                    ContentUnavailableView("No releases found", systemImage: "magnifyingglass", description: Text(request))
                } else {
                    Text(releaseSearchResults.status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(releaseSearchResults.results) { result in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(result.title)
                                .font(.headline)
                            if let release = result.releaseInfo {
                                Text([release.resolution, release.quality, release.source].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Send to Put.io") {
                                confirmSend(result)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canSend(result.link))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        Divider()
                    }
                }
            } else {
                ProgressView("Searching Chill…")
                    .frame(maxWidth: .infinity, minHeight: 140)
            }
        }
    }

    private func startTitleSearch() {
        selectedCompany = nil
        submittedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private func clearCompanyFilter() {
        selectedCompany = nil
        submittedQuery = ""
        invalidateTitleSearch(clearResults: true)
    }

    private func browseA24() {
        lookupCompanies(query: "A24", exactName: "A24")
    }

    private func searchCompanies() {
        lookupCompanies(query: companyQuery, exactName: nil)
    }

    private func lookupCompanies(query value: String, exactName: String?) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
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
                if let exactName {
                    guard let company = matches.first(where: { $0.name.caseInsensitiveCompare(exactName) == .orderedSame }) else {
                        companyError = "Cargo couldn’t find an exact company match for \(exactName)."
                        isSearchingCompanies = false
                        return
                    }
                    browse(company: company)
                }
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
        guard company != nil || !searchQuery.isEmpty else {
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
        do {
            let response = try await model.searchIMDbLite(
                query: searchQuery,
                mediaType: submittedMediaType,
                companyID: company?.id,
                page: page
            )
            guard activeSearchID == requestID else { return }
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
            guard activeSearchID == requestID else { return }
            searchError = error.localizedDescription
        }
        if activeSearchID == requestID { isSearching = false }
    }

    private func startReleaseSearch(_ value: String) {
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        releaseSearchResults = nil
        releaseSearchError = nil
        releaseSearchQuery = query
    }

    private func loadReleaseSearch(_ query: String) async {
        do {
            let results = try await model.releaseSearch(query: query)
            guard !Task.isCancelled else { return }
            releaseSearchResults = results
        } catch {
            guard !Task.isCancelled else { return }
            releaseSearchError = error.localizedDescription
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

    private func confirmSend(_ result: CargoRemoteSearchResult) {
        confirmation = CargoRowConfirmation(
            title: "Send “\(result.title)” to Put.io?",
            detail: "Cargo will use its normal Put.io and library workflow.",
            button: "Send",
            destructive: false
        ) {
            Task { await model.execute(.sendChillRelease(url: result.link, title: result.title)) }
        }
    }

    private func canSend(_ link: String) -> Bool {
        model.isConnected
            && model.snapshot?.chill.connected == true
            && model.snapshot?.putIO.connected == true
            && !link.isEmpty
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
            externalURL: nil,
            externalLabel: nil,
            action: .searchReleases(query: titleQuery),
            subscribeSeries: hit.mediaType == .tv
                ? model.seriesSubscribeAction(imdbID: hit.imdbID, tmdbID: hit.tmdbID, title: hit.title, year: hit.year)
                : nil,
            episodes: [],
            imdbLiteKey: hit.id
        )
    }
}
