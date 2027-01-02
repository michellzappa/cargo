import CargoRemoteKit
import SwiftUI

/// One view for the Discover tab and the Search tab (#486). Discover browses: sources, filters and the
/// Movies, TV and YouTube pills, with no search field. Search is the iOS 26 search tab: the field sits in the
/// tab bar, with the Titles, People and Companies scopes and the same pills, so one query holds across Movies,
/// TV and YouTube (#482). Both modes share every search rule below.
struct CargoIMDbLiteBrowseView: View {
    enum Mode { case browse, search }

    @Environment(CargoClientModel.self) private var model
    @Environment(\.cargoOpenSettingsHub) private var openSettingsHub

    var mode: Mode = .browse

    @State private var query = ""
    @State private var scope = CargoDiscoverScope.titles
    @State private var lookup = CargoDiscoverLookup()
    @FocusState private var searchFocused: Bool
    @State private var searchPresented = false
    @State private var browser = CargoDiscoverBrowser()
    @State private var destinations: [CargoDestinationSummary] = []
    @Binding var requestedGenre: CargoIMDbLiteGenre?
    @State private var cachedAt: Date?
    @State private var hits: [CargoIMDbLiteSearchHit] = []
    @State private var nextPage: Int?
    @State private var hasSearched = false
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var activeSearchID = UUID()

    @State private var selectedDetail: CargoTitleDetail?
    @State private var openingPlayback: CargoPlaybackRequest?
    @State private var viewMode: CargoMediaViewMode = .posters
    @State private var selectionFeedback = CargoHapticPulse()
    @State private var releaseSearchQuery: String?
    @State private var seedNote: String?

    @State private var showSaveViewPrompt = false
    @State private var saveViewName = ""
    @State private var showAddNetworkPrompt = false
    @State private var addNetworkIDInput = ""
    @State private var showKeywordPrompt = false
    @State private var keywordInput = ""
    @State private var keywordChoices: [CargoDiscoverKeyword] = []
    @State private var showKeywordPicker = false
    @State private var showCollectionPrompt = false
    @State private var collectionInput = ""
    @State private var collectionChoices: [CargoDiscoverCollection] = []
    @State private var showCollectionPicker = false
    @State private var promptErrorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if mode == .browse, scope == .titles, !destinations.isEmpty {
                    CargoIOSDestinationHubStrip(destinations: destinations)
                }
                searchControls
                if scope == .titles {
                    titleResults
                } else {
                    lookupResults
                }
            }
            .padding()
        }
        .navigationTitle(mode == .search ? "Search" : "Discover")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(CargoDiscoverSearchField(
            enabled: mode == .search,
            query: $query,
            isPresented: $searchPresented,
            focused: $searchFocused,
            prompt: scope.prompt,
            scope: Binding(get: { scope }, set: { changeScope($0) }),
            showsScopes: scope != .youtube,
            onSubmit: submitSearch
        ))
        .onChange(of: searchPresented) { _, _ in leaveDismissedSearch() }
        .onChange(of: model.hasVideoDiscover) { _, ready in
            if !ready, scope == .youtube { changeScope(.titles) }
        }
        .toolbar {
            if mode == .browse {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        openSettingsHub()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings and Activity")
                }
            }
            if scope == .titles {
                ToolbarItem(placement: .topBarTrailing) {
                    let nextMode: CargoMediaViewMode = viewMode == .posters ? .list : .posters
                    Button("Show \(nextMode.title)", systemImage: nextMode.symbolName) {
                        viewMode = nextMode
                        selectionFeedback.play(.tick)
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityValue(viewMode.title)
                }
            }
        }
        .cargoHaptics(selectionFeedback)
        .onChange(of: requestedGenre, initial: true) { _, genre in
            guard mode == .browse, let genre else { return }
            requestedGenre = nil
            selectedDetail = nil
            browse(genre: genre)
        }
        .onChange(of: model.requestedDiscoverSource, initial: true) { _, requested in
            // The Discover tab takes a requested source. The root view switches to it.
            guard mode == .browse, let requested else { return }
            model.requestedDiscoverSource = nil
            selectedDetail = nil
            selectSource(requested)
        }
        .navigationDestination(for: CargoDestinationSummary.self) { summary in
            CargoIOSDestinationPageView(summary: summary)
        }
        .navigationDestination(item: $releaseSearchQuery) { query in
            ScrollView {
                CargoIMDbLiteChillSearchResultsView(query: query, returnTitle: nil) { releaseSearchQuery = nil }
            }
            .cargoReleaseSendFailureHost()
        }
        .task(id: model.isConnected) {
            guard model.isConnected else { return }
            if scope == .titles, !hasSearched, !isSearching {
                await loadTitlePage(1, searchID: activeSearchID)
            } else if scope != .titles {
                requestLookup(debounce: true)
            }
        }
        .onChange(of: model.snapshot?.extensions, initial: true) { _, list in
            // The source menu lists the extension catalogs. A catalog that left falls back to Trending.
            guard model.snapshot != nil else { return }
            let before = browser.source
            browser.setExtensions(list ?? [])
            if browser.source != before { restartTitleSearch() }
            if model.isConnected {
                Task { if let updated = try? await model.discoverDestinations() { destinations = updated } }
            }
        }
        .onChange(of: model.snapshot?.savedDiscoverViews, initial: true) { _, list in
            guard model.snapshot != nil else { return }
            browser.setSavedViews(list ?? [])
            if model.isConnected {
                Task { if let updated = try? await model.discoverDestinations() { destinations = updated } }
            }
        }
        .onChange(of: model.snapshot?.customTVNetworks, initial: true) { _, list in
            guard model.snapshot != nil else { return }
            browser.setCustomNetworks(list ?? [])
        }
        .onChange(of: model.snapshot?.filmLists, initial: true) { _, list in
            guard model.snapshot != nil else { return }
            browser.setFilmLists(list)
        }
        .task(id: model.isConnected) {
            guard model.isConnected else { return }
            if browser.genres.isEmpty, let genres = try? await model.imdbLiteGenres(), !Task.isCancelled {
                browser.setGenres(genres)
            }
            if let list = try? await model.discoverDestinations(), !Task.isCancelled {
                destinations = list
            }
            if let config = try? await model.servicesConfig(), !Task.isCancelled {
                let before = browser.source
                browser.setRegion(config.region)
                browser.setMyServices(config.services)
                if browser.source != before { restartTitleSearch() }
            }
        }
        .onAppear {
            guard model.isConnected else { return }
            Task {
                if let config = try? await model.servicesConfig() {
                    let before = browser.source
                    browser.setRegion(config.region)
                    browser.setMyServices(config.services)
                    if browser.source != before { restartTitleSearch() }
                }
            }
        }
        .alert("Save Discover View", isPresented: $showSaveViewPrompt) {
            TextField("View name", text: $saveViewName)
            Button("Save") { saveCurrentView(pinOnHome: false) }
            Button("Save & Pin on Apple TV") { saveCurrentView(pinOnHome: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves this source, filters, and search so you can reopen it anytime.")
        }
        .alert("Add TV Network", isPresented: $showAddNetworkPrompt) {
            TextField("TMDB network ID", text: $addNetworkIDInput)
                .keyboardType(.numberPad)
            Button("Add") { submitAddNetwork() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a positive TMDB network ID (for example 14 for PBS).")
        }
        .alert("Filter by Keyword", isPresented: $showKeywordPrompt) {
            TextField("Keyword", text: $keywordInput)
            Button("Search") { searchKeywords() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Search TMDB keywords such as time travel or heist.")
        }
        .confirmationDialog("Choose Keyword", isPresented: $showKeywordPicker, titleVisibility: .visible) {
            ForEach(keywordChoices) { keyword in
                Button(keyword.name) {
                    browser.setKeyword(id: keyword.id, name: keyword.name)
                    filtersChanged()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Browse Collection", isPresented: $showCollectionPrompt) {
            TextField("Collection name", text: $collectionInput)
            Button("Search") { searchCollections() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Search TMDB movie collections and franchises.")
        }
        .confirmationDialog("Choose Collection", isPresented: $showCollectionPicker, titleVisibility: .visible) {
            ForEach(collectionChoices) { collection in
                Button(collection.name) {
                    selectSource(.collection(id: collection.id, name: collection.name))
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn't Update Discover", isPresented: Binding(
            get: { promptErrorMessage != nil },
            set: { if !$0 { promptErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(promptErrorMessage ?? "")
        }
        .task(id: "\(browser.kind.rawValue)|\(model.isConnected)") {
            let kind = browser.kind
            guard model.isConnected, browser.streamers[kind] == nil else { return }
            if let list = try? await model.discoverStreamers(kind: kind), !Task.isCancelled {
                let before = browser.source
                browser.setStreamers(list, for: kind)
                if browser.source != before { restartTitleSearch() }
            }
        }
        .onChange(of: query) { _, value in
            if scope == .titles {
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !browser.searchText.isEmpty {
                    browser.searchText = ""
                    restartTitleSearch()
                }
            } else {
                requestLookup(debounce: true)
                leaveDismissedSearch()
            }
        }
        .cargoPlayback($openingPlayback)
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
                }
            }
        }
    }

    @ViewBuilder
    private var searchControls: some View {
        if scope == .titles || scope == .youtube {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Kind", selection: Binding(
                    get: { CargoDiscoverPill.selected(scope: scope, kind: browser.kind) },
                    set: { changePill($0) }
                )) {
                    ForEach(CargoDiscoverPill.available(
                        youtubeReady: model.isYouTubeReady,
                        hasVideoSources: model.hasExtensionVideoSources
                    )) { pill in
                        Text(CargoDiscoverPill.label(
                            for: pill,
                            youtubeReady: model.isYouTubeReady,
                            hasVideoSources: model.hasExtensionVideoSources
                        )).tag(pill)
                    }
                }
                .pickerStyle(.segmented)

                if mode == .browse, scope == .titles {
                    HStack(spacing: 8) {
                        sourceMenu
                        filtersMenu
                        Spacer(minLength: 0)
                    }
                    chipsRow
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }

        if !model.isConnected {
            Label("Connect to your Cargo resident to search.", systemImage: "network.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var sourceMenu: some View {
        let myServiceIDs = Set(browser.myServices.map(\.providerID))
        return Menu {
            if !browser.savedViews.isEmpty {
                Section("Saved Views") {
                    ForEach(browser.savedViews) { view in
                        Button {
                            selectSavedView(view)
                        } label: {
                            if view.pinnedOnHome {
                                Label(view.name, systemImage: "pin")
                            } else {
                                Text(view.name)
                            }
                        }
                    }
                }
            }

            ForEach(browser.sourceGroups) { group in
                if group.title == "Streamers" {
                    let primary = group.items.filter { item in
                        if item.isSelected { return true }
                        if case .streamer(let id, _) = item.source, myServiceIDs.contains(id) { return true }
                        return false
                    }
                    let remaining = group.items.filter { item in
                        !primary.contains(where: { $0.id == item.id })
                    }
                    let featured = primary + remaining.prefix(12)
                    let overflow = Array(remaining.dropFirst(12))
                    Section("Streamers") {
                        ForEach(featured) { entry in
                            sourceButton(entry)
                        }
                        if !overflow.isEmpty {
                            Menu("More Services") {
                                ForEach(overflow) { entry in
                                    sourceButton(entry)
                                }
                            }
                        }
                    }
                } else if group.title == "Charts" {
                    Section(group.title) {
                        ForEach(group.items) { entry in
                            sourceButton(entry)
                        }
                        Button {
                            collectionInput = ""
                            showCollectionPrompt = true
                        } label: {
                            Label("Find Collection…", systemImage: "rectangle.stack")
                        }
                    }
                } else {
                    Section(group.title) {
                        ForEach(group.items) { entry in
                            sourceButton(entry)
                        }
                    }
                }
            }

            if browser.kind == .tv {
                Section("TV Networks") {
                    Menu("Browse TV Networks") {
                        ForEach(browser.networkCountries) { country in
                            Section(country.name) {
                                ForEach(country.networks) { network in
                                    CargoMenuChoice(title: network.name, isSelected: browser.source == network.source) {
                                        selectSource(network.source)
                                    }
                                }
                            }
                        }
                    }
                    Button("Add Network by TMDB ID…", systemImage: "plus") {
                        addNetworkIDInput = ""
                        showAddNetworkPrompt = true
                    }
                    if !browser.customNetworks.isEmpty {
                        Menu("Remove Custom Network") {
                            ForEach(browser.customNetworks) { network in
                                Button(network.name, role: .destructive) {
                                    removeCustomNetwork(id: network.id)
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            Label(CargoDiscoverBrowser.sourceTitle(browser.source), systemImage: "square.stack")
                .lineLimit(1)
                .frame(minHeight: 34)
        }
        .buttonStyle(.bordered)
        .disabled(!model.isConnected)
        .accessibilityLabel("Source")
        .accessibilityValue(CargoDiscoverBrowser.sourceTitle(browser.source))
    }

    @ViewBuilder
    private func sourceButton(_ item: CargoDiscoverSourceItem) -> some View {
        CargoMenuChoice(title: item.title, isSelected: item.isSelected) { selectSource(item.source) }
    }

    private var filtersMenu: some View {
        let activeCount = browser.chips.filter { $0.kind != .source }.count
        return Menu {
            Picker("Genre", selection: Binding(
                get: { browser.filters.genreID },
                set: { id in
                    browser.setGenre(id: id, name: browser.kindGenres.first { $0.id == id }?.name)
                    filtersChanged()
                }
            )) {
                Text("Any genre").tag(Int?.none)
                ForEach(browser.kindGenres) { genre in
                    Text(genre.name).tag(Int?.some(genre.id))
                }
            }
            if !browser.isFilmList {
                Menu("Keyword") {
                    if let keywordID = browser.filters.keywordID {
                        Text(browser.keywordName ?? "Keyword #\(keywordID)")
                    }
                    Button("Search Keyword…") {
                        keywordInput = browser.keywordName ?? ""
                        showKeywordPrompt = true
                    }
                    if browser.filters.keywordID != nil {
                        Button("Clear Keyword", role: .destructive) {
                            browser.setKeyword(id: nil, name: nil)
                            filtersChanged()
                        }
                    }
                }
            }
            Picker("Year", selection: Binding(
                get: { browser.yearPreset },
                set: { preset in
                    guard let preset else { return }
                    browser.setYear(preset)
                    filtersChanged()
                }
            )) {
                ForEach(CargoDiscoverYearPreset.allCases, id: \.self) { preset in
                    Text(preset.title).tag(CargoDiscoverYearPreset?.some(preset))
                }
            }
            if !browser.isFilmList {
                Picker("Runtime", selection: Binding(
                    get: { browser.runtimePreset },
                    set: { preset in
                        guard let preset else { return }
                        browser.setRuntime(preset)
                        filtersChanged()
                    }
                )) {
                    ForEach(CargoDiscoverRuntimePreset.allCases, id: \.self) { preset in
                        Text(preset.title).tag(CargoDiscoverRuntimePreset?.some(preset))
                    }
                }
            }
            Picker("Minimum rating", selection: Binding(
                get: { browser.filters.minRating },
                set: { rating in
                    browser.setMinRating(rating)
                    filtersChanged()
                }
            )) {
                ForEach(CargoDiscoverBrowser.ratingChoices, id: \.self) { rating in
                    Text(rating.map { "\(Int($0))+" } ?? "Any rating").tag(rating)
                }
            }
            if !browser.isFilmList {
                Picker("Language", selection: Binding(
                    get: { browser.filters.originalLanguage },
                    set: { code in
                        browser.setOriginalLanguage(code)
                        filtersChanged()
                    }
                )) {
                    Text("Any language").tag(String?.none)
                    ForEach(CargoDiscoverBrowser.languageChoices) { option in
                        Text(option.name).tag(String?.some(option.code))
                    }
                }
                Picker("Country", selection: Binding(
                    get: { browser.filters.originCountry },
                    set: { code in
                        browser.setOriginCountry(code)
                        filtersChanged()
                    }
                )) {
                    Text("Any country").tag(String?.none)
                    ForEach(CargoDiscoverBrowser.countryChoices) { option in
                        Text(option.name).tag(String?.some(option.code))
                    }
                }
            }
            Picker("Sort", selection: Binding(
                get: { browser.filters.sortBy },
                set: { sortBy in
                    browser.setSortBy(sortBy)
                    filtersChanged()
                }
            )) {
                Text(browser.defaultSortTitle).tag(CargoDiscoverSort?.none)
                ForEach(CargoDiscoverSort.allCases) { option in
                    Text(option.title).tag(CargoDiscoverSort?.some(option))
                }
            }
            if !browser.isFilmList {
                Toggle("Free to watch", isOn: Binding(
                    get: { browser.filters.freeOnly },
                    set: { browser.setFreeOnly($0); filtersChanged() }
                ))
            }
            Toggle("Hide titles in Library", isOn: Binding(
                get: { browser.filters.hideInLibrary },
                set: { browser.setHideInLibrary($0); filtersChanged() }
            ))
            Toggle("Hide titles on Watchlist", isOn: Binding(
                get: { browser.filters.hideOnWatchlist },
                set: { browser.setHideOnWatchlist($0); filtersChanged() }
            ))
            if browser.isFilmList {
                Toggle("Hide Watched", isOn: Binding(
                    get: { browser.filters.hideWatched },
                    set: { browser.setHideWatched($0); filtersChanged() }
                ))
            } else {
                Toggle("Show Watched", isOn: Binding(
                    get: { browser.showWatched },
                    set: { browser.setShowWatched($0); filtersChanged() }
                ))
            }
            Section {
                Button("Save Current View…", systemImage: "bookmark") {
                    saveViewName = browser.heading
                    showSaveViewPrompt = true
                }
                if !browser.savedViews.isEmpty {
                    Menu("Remove Saved View") {
                        ForEach(browser.savedViews) { view in
                            Button(view.name, role: .destructive) {
                                removeSavedView(id: view.id)
                            }
                        }
                    }
                }
            }
            if browser.hasActiveState {
                Button("Clear", systemImage: "xmark.circle", role: .destructive) {
                    browser.clear()
                    filtersChanged()
                }
            }
        } label: {
            Label(
                activeCount == 0 ? "Filters" : "Filters (\(activeCount))",
                systemImage: activeCount == 0 ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
            )
            .frame(minHeight: 34)
        }
        .buttonStyle(.bordered)
        .disabled(!model.isConnected)
        .accessibilityLabel("Filters")
    }

    @ViewBuilder
    private var chipsRow: some View {
        let chips = browser.chips
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(chips) { chip in
                        Button {
                            browser.remove(chip)
                            filtersChanged()
                        } label: {
                            HStack(spacing: 4) {
                                Text(chip.label)
                                Image(systemName: "xmark").font(.caption2.weight(.bold))
                            }
                            .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Remove \(chip.label)")
                    }
                    Button("Clear") {
                        browser.clear()
                        filtersChanged()
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder
    private var lookupResults: some View {
        if mode == .browse, scope == .youtube, model.hasVideoDiscover, lookup.query.isEmpty, query.isEmpty {
            CargoYouTubeDiscoverRows(playback: $openingPlayback)
        }
        if scope == .youtube, model.hasVideoDiscover, !lookup.query.isEmpty {
            HStack {
                Button("Add This Search to Discover") {
                    let text = lookup.query
                    Task {
                        do {
                            _ = try await model.youtubeSeeds(CargoYouTubeSeedRequest(action: .add, text: text))
                            seedNote = "Added to Discover"
                        } catch {
                            seedNote = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.isConnected)
                if let seedNote { Text(seedNote).font(.caption).foregroundStyle(.secondary) }
            }
        }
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
            case .video(let row):
                CargoYouTubeResultView(row: row, busy: openingPlayback != nil) { openingPlayback = $0 }
                Divider()
            }
        }
        if let error = lookup.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.red)
            Button(CargoErrorCopy.retry) { lookup.retry() }
                .buttonStyle(.bordered)
                .disabled(!model.isConnected)
        } else if lookup.isLoading {
            ProgressView().frame(maxWidth: .infinity)
        } else if let page = lookup.nextPage {
            Color.clear.frame(height: 1)
                .accessibilityHidden(true)
                .id(page)
                .onAppear { if model.isConnected { lookup.loadMore() } }
        } else if mode == .browse, lookup.matches.isEmpty, scope == .youtube, lookup.query.isEmpty, query.isEmpty {
            EmptyView()
        } else if lookup.matches.isEmpty {
            if scope == .companies, lookup.query.isEmpty, query.isEmpty {
                companyRow(CargoDiscoverLookupPage.featuredCompany)
            } else {
                ContentUnavailableView(
                    lookup.query.isEmpty ? scope.emptyPrompt : CargoEmptyState.make(.search, CargoEmptyContext(query: lookup.query)).title,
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
        if isIdleSearch {
            ContentUnavailableView(scope.emptyPrompt, systemImage: scope.symbol)
        } else {
            loadedTitleResults
        }
    }

    /// The Search tab lists no titles until the field has text: an empty search shows the prompt, not Trending.
    private var isIdleSearch: Bool {
        mode == .search && browser.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var loadedTitleResults: some View {
        Text(browser.heading)
            .font(.title3.weight(.semibold))
        if case .filmList(let list) = browser.source, let progress = model.snapshot?.filmListProgress(list) {
            Text(progress.line)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        if let cachedAt {
            Label(CargoDiscoverBrowser.cacheLabel(fetchedAt: cachedAt), systemImage: "clock.arrow.circlepath")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if let searchError, hits.isEmpty {
            ContentUnavailableView {
                Label(CargoErrorCopy.couldntLoad("titles"), systemImage: "exclamationmark.magnifyingglass")
            } description: {
                Text(searchError)
            } actions: {
                Button(CargoErrorCopy.retry) { requestTitlePage(nextPage ?? 1) }
                    .disabled(!model.isConnected)
            }
        } else if hits.isEmpty, isSearching || (!hasSearched && model.isConnected) {
            // The first load shows poster placeholders in the grid (#269).
            if viewMode == .posters {
                CargoPosterPlaceholderGrid()
            } else {
                ProgressView("Loading titles…")
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        } else if hits.isEmpty, hasSearched, nextPage == nil {
            ContentUnavailableView(
                CargoEmptyState.make(.discover).title,
                systemImage: CargoEmptyState.make(.discover).symbol,
                description: Text(browser.emptyDetail)
            )
            .frame(maxWidth: .infinity, minHeight: 170)
        } else if !hits.isEmpty {
            if viewMode == .posters {
                CargoPosterGrid {
                    ForEach(visibleHits, id: \.rowKey) { hit in
                        posterTile(hit)
                    }
                }
            } else {
                ForEach(visibleHits, id: \.rowKey) { hit in
                    titleRow(hit)
                    Divider()
                }
            }
            if let searchError {
                Label(searchError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                Button(CargoErrorCopy.retry) { requestTitlePage(nextPage ?? 1) }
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
            isSaved: model.isIMDbLiteBookmarked(hit),
            state: model.titleState(for: hit.personalTitle)
        )
        return VStack(alignment: .leading, spacing: 10) {
            Button { selectedDetail = detail(for: hit) } label: {
                HStack(alignment: .top, spacing: 10) {
                    CargoPosterImage(urlString: hit.stillURL ?? hit.posterURL, cornerRadius: 6)
                        .frame(width: 44, height: 66)
                        .clipped()
                        .accessibilityValue(marks(for: hit).map(\.label).joined(separator: ", "))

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
        return CargoPosterCard(
            title: hit.title, subtitle: subtitle(for: hit), posterURL: hit.stillURL ?? hit.posterURL, marks: marks(for: hit),
            onOpen: { selectedDetail = detail(for: hit) }
        )
        .contextMenu { titleMenu(hit) }
    }

    @ViewBuilder
    private func titleMenu(_ hit: CargoIMDbLiteSearchHit) -> some View {
        CargoTitleMenuView(
            title: hit.personalTitle, hit: hit,
            handlers: [
                .open: { selectedDetail = detail(for: hit) },
                .get: { startReleaseSearch(for: hit) }
            ],
            custom: libraryItem(for: hit).map { item in
                [.play: AnyView(CargoPlayMenuItem(item: item, busy: openingPlayback != nil) { openingPlayback = $0 })]
            } ?? [:]
        )
        // A series in the Library has no Get in its menu, so a Returning row names the season to get.
        if let season = hit.returningSeason {
            Button("Search Season \(season)", systemImage: "magnifyingglass") { startReleaseSearch(for: hit) }
        }
    }

    private func marks(for hit: CargoIMDbLiteSearchHit) -> [CargoTitleMark] {
        model.titleMarks(for: hit.personalTitle, inLibrary: hit.libraryItemID != nil)
    }

    private func startReleaseSearch(for hit: CargoIMDbLiteSearchHit) {
        let query = CargoReleaseRanking.query(title: hit.title, year: hit.year, season: hit.returningSeason)
        releaseSearchQuery = query
    }

    private func changeScope(_ choice: CargoDiscoverScope) {
        guard choice != scope else { return }
        selectionFeedback.play(.tick)
        lookup.clear()
        scope = choice
        query = choice == .titles ? browser.searchText : ""
        if choice == .titles, !hasSearched, !isSearching { requestTitlePage(1) }
    }

    /// The scope bar shows only while search is open. Cancel goes back to Titles,
    /// so a People or Companies scope cannot hide the title list.
    private func leaveDismissedSearch() {
        if !searchPresented, query.isEmpty, scope != .titles, scope != .youtube { changeScope(.titles) }
    }

    private func submitSearch() {
        let searchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !searchQuery.isEmpty, model.isConnected else { return }
        searchFocused = false
        if scope == .titles {
            browser.searchText = searchQuery
            restartTitleSearch()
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
            if scope == .youtube {
                return .init(videos: try await model.searchYouTube(query: text))
            }
            return .init(companies: try await model.searchIMDbLiteCompanies(query: text), query: text)
        }
    }

    private func browse(company: CargoIMDbLiteCompany) {
        guard mode == .browse else {
            // A company opens its titles in Discover, which owns sources.
            model.requestedDiscoverSource = .company(company)
            return
        }
        selectSource(.company(company))
    }

    private func browse(genre: CargoIMDbLiteGenre) {
        returnToTitles()
        let kinds = CargoDiscoverKind.allCases.filter { genre.mediaTypes.contains($0.mediaType) }
        if let first = kinds.first, !kinds.contains(browser.kind) { browser.setKind(first) }
        browser.setGenre(id: genre.id, name: genre.name)
        restartTitleSearch()
    }

    /// Movies and TV set the title kind; YouTube opens the YouTube scope. The search text stays, and the
    /// new pill searches it at once (#482). The switch to YouTube counts as a submit.
    private func changePill(_ pill: CargoDiscoverPill) {
        // Discover has no field: its text is the one a saved view brought.
        let text = (mode == .search ? query : browser.searchText).trimmingCharacters(in: .whitespacesAndNewlines)
        switch pill {
        case .youtube:
            guard scope != .youtube else { return }
            selectionFeedback.play(.tick)
            lookup.clear()
            scope = .youtube
            if !text.isEmpty { requestLookup(debounce: false) }
        case .kind(let kind):
            let kindChanged = kind != browser.kind
            let textChanged = text != browser.searchText
            guard scope != .titles || kindChanged || textChanged else { return }
            selectionFeedback.play(.tick)
            if scope != .titles {
                lookup.clear()
                scope = .titles
            }
            if kindChanged { browser.setKind(kind) }
            if textChanged { browser.searchText = text }
            if kindChanged || textChanged {
                restartTitleSearch()
            } else if !hasSearched, !isSearching {
                requestTitlePage(1)
            }
        }
    }

    private func selectSource(_ newSource: CargoDiscoverQuerySource) {
        if browser.source != newSource { selectionFeedback.play(.tick) }
        returnToTitles()
        browser.select(newSource)
        restartTitleSearch()
    }

    private func selectSavedView(_ view: CargoSavedDiscoverView) {
        selectionFeedback.play(.tick)
        returnToTitles()
        browser.applySavedView(view)
        query = browser.searchText
        restartTitleSearch()
    }

    private func saveCurrentView(pinOnHome: Bool) {
        let name = saveViewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let view = CargoSavedDiscoverView(name: name, query: browser.query(page: 1), pinnedOnHome: pinOnHome)
        Task {
            do {
                let updated = try await model.discoverSavedViews(.init(action: .save, view: view))
                browser.setSavedViews(updated)
            } catch {
                promptErrorMessage = error.localizedDescription
            }
        }
    }

    private func removeSavedView(id: String) {
        Task {
            do {
                let updated = try await model.discoverSavedViews(.init(action: .remove, id: id))
                browser.setSavedViews(updated)
            } catch {
                promptErrorMessage = error.localizedDescription
            }
        }
    }

    private func submitAddNetwork() {
        let trimmed = addNetworkIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = Int(trimmed), id > 0 else {
            promptErrorMessage = "Enter a positive TMDB network ID."
            return
        }
        Task {
            do {
                let updated = try await model.discoverCustomNetworks(
                    .init(action: .add, network: CargoTVNetwork(id: id, name: ""))
                )
                browser.setCustomNetworks(updated)
                if let added = updated.first(where: { $0.id == id }) {
                    selectSource(.network(id: added.id, name: added.name))
                }
            } catch {
                promptErrorMessage = error.localizedDescription
            }
        }
    }

    private func removeCustomNetwork(id: Int) {
        Task {
            do {
                let updated = try await model.discoverCustomNetworks(.init(action: .remove, id: id))
                browser.setCustomNetworks(updated)
            } catch {
                promptErrorMessage = error.localizedDescription
            }
        }
    }

    private func searchKeywords() {
        let trimmed = keywordInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            do {
                let matches = try await model.discoverKeywords(query: trimmed)
                guard !matches.isEmpty else {
                    promptErrorMessage = "No TMDB keywords matched \"\(trimmed)\"."
                    return
                }
                if matches.count == 1, let first = matches.first {
                    browser.setKeyword(id: first.id, name: first.name)
                    filtersChanged()
                } else {
                    keywordChoices = Array(matches.prefix(12))
                    showKeywordPicker = true
                }
            } catch {
                promptErrorMessage = error.localizedDescription
            }
        }
    }

    private func searchCollections() {
        let trimmed = collectionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            do {
                let matches = try await model.discoverCollections(query: trimmed)
                guard !matches.isEmpty else {
                    promptErrorMessage = "No TMDB collections matched \"\(trimmed)\"."
                    return
                }
                if matches.count == 1, let first = matches.first {
                    selectSource(.collection(id: first.id, name: first.name))
                } else {
                    collectionChoices = Array(matches.prefix(12))
                    showCollectionPicker = true
                }
            } catch {
                promptErrorMessage = error.localizedDescription
            }
        }
    }

    private func filtersChanged() {
        selectionFeedback.play(.tick)
        restartTitleSearch()
    }

    private func returnToTitles() {
        lookup.clear()
        scope = .titles
        searchFocused = false
        releaseSearchQuery = nil
        query = browser.searchText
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
        guard activeSearchID == searchID, !isSearching, !isIdleSearch else { return }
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
            let response = try await model.discover(browser.query(page: page))
            guard !Task.isCancelled, activeSearchID == searchID else { return }
            if page == 1 {
                hits = response.results
            } else {
                var seen = Set(hits.map(\.rowKey))
                hits.append(contentsOf: response.results.filter { seen.insert($0.rowKey).inserted })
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

    /// The shared visibility rule on the loaded list. A text search shows everything. The state is live,
    /// so a title that leaves Discover goes at once and returns after Undo.
    private var visibleHits: [CargoIMDbLiteSearchHit] {
        let results = hits.filter { !browser.hidesWatched(model.titleState(for: $0.personalTitle)) }
        guard browser.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return results }
        return results.filter { model.isVisibleInDiscover($0, showWatched: browser.showWatched) }
    }

    private func subtitle(for hit: CargoIMDbLiteSearchHit) -> String {
        CargoDiscoverRowPresentation(
            hit: hit, isSaved: model.isIMDbLiteBookmarked(hit), state: model.titleState(for: hit.personalTitle)
        ).metadata
    }

    private func detail(for hit: CargoIMDbLiteSearchHit) -> CargoTitleDetail {
        model.titleDetail(for: hit)
    }
}

/// The field of the Search tab. In the search-role tab, iOS 26 puts it in the tab bar (iPhone) or the
/// sidebar (iPad). Discover has no field.
private struct CargoDiscoverSearchField: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    @Binding var isPresented: Bool
    var focused: FocusState<Bool>.Binding
    let prompt: String
    @Binding var scope: CargoDiscoverScope
    let showsScopes: Bool
    let onSubmit: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .searchable(text: $query, isPresented: $isPresented, prompt: Text(prompt))
                .modifier(CargoTitleSearchScopes(scope: $scope, enabled: showsScopes))
                .searchFocused(focused)
                .onSubmit(of: .search, onSubmit)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } else {
            content
        }
    }
}

/// The Titles, People and Companies scopes of the title search. The YouTube scope has its own pill and no
/// search scopes, because its search field searches YouTube only.
private struct CargoTitleSearchScopes: ViewModifier {
    @Binding var scope: CargoDiscoverScope
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.searchScopes($scope, activation: .onSearchPresentation) {
                ForEach(CargoDiscoverScope.searchScopes) { choice in
                    Text(choice.label).tag(choice)
                }
            }
        } else {
            content
        }
    }
}
