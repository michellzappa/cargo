import CargoRemoteKit
import SwiftUI

/// Dedicated Search tab for Cargo on iOS: one unified scope model (Titles, People, Companies, YouTube),
/// instant offline Library & Watchlist matches, preserved query across scope switches, live debounced
/// search, and recent searches — with zero side effects on the Discover tab.
struct CargoSearchView: View {
    @Environment(CargoClientModel.self) private var model

    private enum Scope: String, CaseIterable, Identifiable {
        case titles, people, companies, youtube
        var id: String { rawValue }
        var title: String {
            switch self {
            case .titles: "Titles"
            case .people: "People"
            case .companies: "Companies"
            case .youtube: "YouTube"
            }
        }
        var prompt: String {
            switch self {
            case .titles: "Movies, shows, or your library"
            case .people: "Actors, directors, writers"
            case .companies: "Studios and networks"
            case .youtube: "Search YouTube"
            }
        }
    }

    @State private var query = ""
    @State private var scope: Scope = .titles
    @State private var titleHits: [CargoIMDbLiteSearchHit] = []
    @State private var peopleHits: [CargoIMDbLitePersonHit] = []
    @State private var companyHits: [CargoIMDbLiteCompany] = []
    @State private var youtubeHits: [CargoYouTubeResultRow] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedDetail: CargoTitleDetail?
    @State private var selectedVideo: CargoYouTubeResultRow?
    @State private var searchTask: Task<Void, Never>?
    @State private var recentQueries: [String] = UserDefaults.standard.stringArray(forKey: "cargo.ios.recentSearches") ?? []

    private var availableScopes: [Scope] {
        model.hasVideoDiscover ? Scope.allCases : [.titles, .people, .companies]
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Instant client-side matches from the user's Library (works offline).
    private var localLibraryMatches: [CargoRemoteLibraryItem] {
        let needle = trimmedQuery
        guard needle.count >= 2, scope == .titles else { return [] }
        return (model.snapshot?.visibleLibrary ?? [])
            .filter { $0.title.localizedCaseInsensitiveContains(needle) }
            .prefix(6)
            .map { $0 }
    }

    /// Instant client-side matches from the user's Watchlist (works offline).
    private var localWatchlistMatches: [CargoIMDbLiteSearchHit] {
        let needle = trimmedQuery
        guard needle.count >= 2, scope == .titles else { return [] }
        let libraryIDs = Set(localLibraryMatches.map(\.id))
        return (model.snapshot?.imdbLiteBookmarks ?? [])
            .map(\.title)
            .filter { hit in
                hit.title.localizedCaseInsensitiveContains(needle)
                    && (hit.libraryItemID.map { !libraryIDs.contains($0) } ?? true)
            }
            .prefix(5)
            .map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            scopeBar
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if trimmedQuery.isEmpty {
                        idleContent
                    } else {
                        resultsContent
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: scope.prompt)
        .onSubmit(of: .search) {
            recordRecent(trimmedQuery)
            runSearch(immediate: true)
        }
        .onChange(of: query) { _, _ in
            if trimmedQuery.isEmpty {
                clearResults()
            } else if scope != .youtube {
                runSearch(immediate: false)
            }
        }
        .onChange(of: scope) { _, newScope in
            errorMessage = nil
            if !trimmedQuery.isEmpty {
                runSearch(immediate: newScope == .youtube)
            }
        }
        .onChange(of: model.hasVideoDiscover) { _, ready in
            if !ready, scope == .youtube { scope = .titles }
        }
        .sheet(item: $selectedDetail) { detail in
            CargoTitleDetailView(detail: detail) { action in
                if case .subscribeSeries(let imdbID, let tmdbID, let title, let year) = action {
                    Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                }
            }
        }
        .navigationDestination(for: CargoIMDbLitePersonHit.self) { person in
            CargoIMDbLitePersonView(personID: person.id, name: person.name)
        }
        .navigationDestination(for: CargoIMDbLiteCompany.self) { company in
            CargoSearchCompanyTitlesView(company: company)
        }
        .navigationDestination(item: $selectedVideo) { video in
            CargoYouTubeVideoPageView(
                videoID: video.videoID,
                title: video.title,
                channel: video.channel,
                channelID: video.channelID,
                durationSeconds: video.durationSeconds,
                publishedAt: video.publishedAt,
                thumbnailURL: video.thumbnailURL
            )
        }
    }

    private var scopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(availableScopes) { option in
                    let selected = option == scope
                    Button {
                        scope = option
                    } label: {
                        Text(option.title)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .foregroundStyle(selected ? Color.black : Color.primary)
                            .background(selected ? Color.cargoAccent : Color(.secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal)
        }
        .frame(height: 46)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    @ViewBuilder
    private var idleContent: some View {
        if !recentQueries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Recent Searches")
                        .font(.headline)
                    Spacer()
                    Button("Clear") {
                        recentQueries = []
                        UserDefaults.standard.removeObject(forKey: "cargo.ios.recentSearches")
                    }
                    .font(.subheadline)
                }
                ForEach(recentQueries, id: \.self) { recent in
                    Button {
                        query = recent
                        runSearch(immediate: true)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "clock")
                                .foregroundStyle(.secondary)
                            Text(recent)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "arrow.up.left")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            ContentUnavailableView(
                "Search Cargo",
                systemImage: "magnifyingglass",
                description: Text("Find movies, TV shows, people, studios, or titles in your Library.")
            )
            .frame(maxWidth: .infinity, minHeight: 260)
        }
    }

    @ViewBuilder
    private var resultsContent: some View {
        if !localLibraryMatches.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("In Your Library")
                    .font(.headline)
                ForEach(localLibraryMatches) { item in
                    Button {
                        selectedDetail = model.titleDetail(for: item)
                    } label: {
                        HStack(spacing: 12) {
                            CargoPosterImage(
                                urlString: item.metadata?.posterURL,
                                cornerRadius: 6,
                                placeholderSize: 14,
                                tmdbWidth: "w185",
                                maxPixelSize: 160
                            )
                            .frame(width: 36, height: 54)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text([item.kind == .show ? "TV Show" : "Movie", (item.year ?? item.metadata?.year).map(String.init)]
                                    .compactMap { $0 }
                                    .joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if !localWatchlistMatches.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("On Your Watchlist")
                    .font(.headline)
                ForEach(localWatchlistMatches) { hit in
                    Button {
                        selectedDetail = model.titleDetail(for: hit)
                    } label: {
                        hitRow(hit)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if scope == .youtube && youtubeHits.isEmpty && !isLoading && errorMessage == nil {
            Button {
                recordRecent(trimmedQuery)
                runSearch(immediate: true)
            } label: {
                Label("Search YouTube for \"\(trimmedQuery)\"", systemImage: "play.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 8)
        }

        if isLoading {
            HStack(spacing: 10) {
                ProgressView()
                Text("Searching…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 20)
        } else if let errorMessage {
            ContentUnavailableView(
                "Couldn't Search",
                systemImage: "wifi.exclamationmark",
                description: Text(errorMessage)
            )
        } else {
            remoteResultsSection
        }
    }

    @ViewBuilder
    private var remoteResultsSection: some View {
        switch scope {
        case .titles:
            if !titleHits.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if !localLibraryMatches.isEmpty || !localWatchlistMatches.isEmpty {
                        Text("All Movies & TV")
                            .font(.headline)
                    }
                    ForEach(titleHits) { hit in
                        Button {
                            recordRecent(trimmedQuery)
                            selectedDetail = model.titleDetail(for: hit)
                        } label: {
                            hitRow(hit)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if localLibraryMatches.isEmpty && localWatchlistMatches.isEmpty && trimmedQuery.count >= 2 {
                CargoEmptyStateView(.search, CargoEmptyContext(query: trimmedQuery, isRemote: true))
                    .frame(maxWidth: .infinity, minHeight: 220)
            }

        case .people:
            if !peopleHits.isEmpty {
                ForEach(peopleHits) { person in
                    NavigationLink(value: person) {
                        HStack(spacing: 12) {
                            CargoPosterImage(
                                urlString: person.profileURL,
                                cornerRadius: 22,
                                aspect: 1,
                                placeholderSymbol: "person.fill",
                                placeholderSize: 16,
                                tmdbWidth: "w185",
                                maxPixelSize: 160
                            )
                            .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(person.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                if let dept = person.knownForDepartment, !dept.isEmpty {
                                    Text(dept)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else if trimmedQuery.count >= 2 {
                CargoEmptyStateView(.search, CargoEmptyContext(query: trimmedQuery, isRemote: true))
                    .frame(maxWidth: .infinity, minHeight: 220)
            }

        case .companies:
            if !companyHits.isEmpty {
                ForEach(companyHits) { company in
                    NavigationLink(value: company) {
                        HStack(spacing: 12) {
                            Image(systemName: "building.2")
                                .foregroundStyle(.secondary)
                                .frame(width: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(company.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                if let country = company.originCountry, !country.isEmpty {
                                    Text(country)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else if trimmedQuery.count >= 2 {
                CargoEmptyStateView(.search, CargoEmptyContext(query: trimmedQuery, isRemote: true))
                    .frame(maxWidth: .infinity, minHeight: 220)
            }

        case .youtube:
            if !youtubeHits.isEmpty {
                ForEach(youtubeHits) { video in
                    Button {
                        selectedVideo = video
                    } label: {
                        HStack(spacing: 12) {
                            CargoPosterImage(
                                urlString: video.thumbnailURL,
                                cornerRadius: 8,
                                aspect: 16.0 / 9.0,
                                placeholderSymbol: "play.rectangle",
                                placeholderSize: 18,
                                tmdbWidth: "w342",
                                maxPixelSize: 320
                            )
                            .frame(width: 96, height: 54)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(video.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                if let channel = video.channel, !channel.isEmpty {
                                    Text(channel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func hitRow(_ hit: CargoIMDbLiteSearchHit) -> some View {
        HStack(spacing: 12) {
            CargoPosterImage(
                urlString: hit.posterURL,
                cornerRadius: 6,
                placeholderSize: 14,
                tmdbWidth: "w185",
                maxPixelSize: 160
            )
            .frame(width: 36, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text(hit.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                let meta = [
                    hit.mediaType == .tv ? "TV Show" : "Movie",
                    hit.year.map(String.init),
                    hit.tmdbRating.flatMap { $0 > 0 ? String(format: "★ %.1f", $0) : nil }
                ].compactMap { $0 }.joined(separator: " · ")
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if hit.libraryItemID != nil {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if hit.isWatchlisted {
                Image(systemName: "star.fill")
                    .foregroundStyle(.yellow)
            }
        }
        .contentShape(Rectangle())
    }

    private func clearResults() {
        searchTask?.cancel()
        isLoading = false
        errorMessage = nil
        titleHits = []
        peopleHits = []
        companyHits = []
        youtubeHits = []
    }

    private func recordRecent(_ term: String) {
        guard term.count >= 2 else { return }
        var updated = recentQueries.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        updated.insert(term, at: 0)
        recentQueries = Array(updated.prefix(8))
        UserDefaults.standard.set(recentQueries, forKey: "cargo.ios.recentSearches")
    }

    private func runSearch(immediate: Bool) {
        let needle = trimmedQuery
        let activeScope = scope
        guard needle.count >= 2 else { return }
        searchTask?.cancel()
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            }
            guard model.isConnected else {
                if localLibraryMatches.isEmpty && localWatchlistMatches.isEmpty {
                    errorMessage = "Connect to your Mac to search remote catalogs."
                }
                return
            }
            isLoading = true
            errorMessage = nil
            do {
                switch activeScope {
                case .titles:
                    let page = try await model.searchIMDbLite(CargoIMDbLiteSearchRequest(query: needle, mediaType: .all))
                    guard !Task.isCancelled else { return }
                    titleHits = page.results
                case .people:
                    let page = try await model.searchIMDbLitePeople(query: needle)
                    guard !Task.isCancelled else { return }
                    peopleHits = page.results
                case .companies:
                    let companies = try await model.searchIMDbLiteCompanies(query: needle)
                    guard !Task.isCancelled else { return }
                    companyHits = companies
                case .youtube:
                    let videos = try await model.searchYouTube(query: needle)
                    guard !Task.isCancelled else { return }
                    youtubeHits = videos
                }
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

/// Self-contained studio/company results pushed inside Search so tapping a company never hijacks Discover.
private struct CargoSearchCompanyTitlesView: View {
    @Environment(CargoClientModel.self) private var model
    let company: CargoIMDbLiteCompany
    @State private var hits: [CargoIMDbLiteSearchHit] = []
    @State private var isLoading = true
    @State private var selectedDetail: CargoTitleDetail?

    var body: some View {
        ScrollView {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else if hits.isEmpty {
                ContentUnavailableView("No Titles Found", systemImage: "film.stack")
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                CargoPosterGrid {
                    ForEach(hits) { hit in
                        Button {
                            selectedDetail = model.titleDetail(for: hit)
                        } label: {
                            CargoPosterCard(
                                title: hit.title,
                                subtitle: model.titleDetail(for: hit),
                                posterURL: hit.posterURL,
                                badge: nil,
                                marks: model.titleMarks(for: hit.personalTitle)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
        }
        .navigationTitle(company.name)
        .task {
            isLoading = true
            let page = try? await model.searchIMDbLite(
                CargoIMDbLiteSearchRequest(query: "", mediaType: .all, companyID: company.id)
            )
            hits = page?.results ?? []
            isLoading = false
        }
        .sheet(item: $selectedDetail) { detail in
            CargoTitleDetailView(detail: detail) { action in
                if case .subscribeSeries(let imdbID, let tmdbID, let title, let year) = action {
                    Task { await model.subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year) }
                }
            }
        }
    }
}
