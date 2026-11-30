import CargoRemoteKit
import SwiftUI
import UIKit

actor CargoPosterImageCache {
    static let shared = CargoPosterImageCache()

    private let memory = NSCache<NSURL, NSData>()

    func data(for urlString: String?) async -> Data? {
        guard let urlString,
              let url = URL(string: urlString),
              url.scheme == "https" || url.scheme == "http" else {
            return nil
        }
        return await data(for: url)
    }

    func data(for url: URL) async -> Data? {
        let key = url as NSURL
        if let cached = memory.object(forKey: key) {
            return cached as Data
        }

        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let response = response as? HTTPURLResponse,
              200..<300 ~= response.statusCode else {
            return nil
        }

        memory.setObject(data as NSData, forKey: key)
        return data
    }
}

struct CargoPosterImage: View {
    let urlString: String?
    var cornerRadius: CGFloat = 12

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(.quaternary)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "film.stack")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.tertiary)
            }
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: urlString) {
            image = nil
            guard let data = await CargoPosterImageCache.shared.data(for: urlString) else { return }
            image = UIImage(data: data)
        }
    }
}

struct CargoBackdropImage: View {
    let urlString: String?
    var cornerRadius: CGFloat = 14

    @State private var image: UIImage?

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.quaternary)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .frame(maxHeight: 190)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                }
            }
            .overlay {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.35)],
                    startPoint: .center,
                    endPoint: .bottom
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .task(id: urlString) {
                image = nil
                guard let data = await CargoPosterImageCache.shared.data(for: urlString) else { return }
                image = UIImage(data: data)
            }
    }
}

struct CargoPosterCard: View {
    let title: String
    let subtitle: String?
    let posterURL: String?
    let badge: String?

    init(title: String, subtitle: String? = nil, posterURL: String?, badge: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.posterURL = posterURL
        self.badge = badge
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                CargoPosterImage(urlString: posterURL)
                if let badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.72), in: Capsule())
                        .padding(8)
                }
            }

            Text(title)
                .font(.headline)
                .lineLimit(2)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .contentShape(Rectangle())
    }
}

enum CargoMediaViewMode: String, CaseIterable, Identifiable {
    case list
    case posters

    var id: String { rawValue }

    var title: String {
        switch self {
        case .list: "List"
        case .posters: "Posters"
        }
    }

    var symbolName: String {
        switch self {
        case .list: "list.bullet"
        case .posters: "square.grid.2x2"
        }
    }
}

/// The compact iOS equivalent of macOS's always-available List | Posters control.
struct CargoMediaViewModeMenu: View {
    @Binding var selection: CargoMediaViewMode

    var body: some View {
        Menu {
            Picker("View", selection: $selection) {
                ForEach(CargoMediaViewMode.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            Image(systemName: selection.symbolName)
        }
        .accessibilityLabel("View")
        .accessibilityValue(selection.title)
        .accessibilityHint("Choose List or Posters")
    }
}

struct CargoPosterGrid<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 128), spacing: 16)],
            alignment: .leading,
            spacing: 20,
            content: content
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The shared media row used by every media list. Keeping artwork, title,
/// status, progress and errors in one component makes Transfers, Inbox,
/// Put.io files, Library, Watchlist and Discover read as one product.
struct CargoMediaLine: View {
    let title: String
    let subtitle: String?
    let posterURL: String?
    let badge: String?
    let progress: Double?
    let error: String?

    init(
        title: String,
        subtitle: String? = nil,
        posterURL: String? = nil,
        badge: String? = nil,
        progress: Double? = nil,
        error: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.posterURL = posterURL
        self.badge = badge
        self.progress = progress
        self.error = error
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CargoPosterImage(urlString: posterURL, cornerRadius: 8)
                .frame(width: 56, height: 84)
                .clipped()

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.headline)
                    .lineLimit(2)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if let badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(badgeColor)
                        .lineLimit(1)
                }

                if let progress {
                    ProgressView(value: progress)
                        .tint(.cargoAccent)
                }

                if let error, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private var badgeColor: Color {
        let lower = badge?.lowercased() ?? ""
        if lower.contains("fail") || lower.contains("error") { return .cargoAccent }
        if lower.contains("complete") || lower.contains("organized") { return .cargoAccent }
        if lower.contains("download") || lower.contains("queued") || lower.contains("inbox") { return .cargoAccent }
        return .secondary
    }
}

enum CargoTitleDetailAction: Equatable {
    case sendMovie(id: String)
    case searchReleases(query: String)
    case playLibraryItem(id: String)
    case playLibraryEpisode(id: String, season: Int, episode: Int)
    case subscribeSeries(imdbID: String?, tmdbID: Int?, title: String, year: Int?)
}

struct CargoTitleDetailEpisode: Identifiable, Equatable {
    let libraryItemID: String
    let season: Int
    let episode: Int

    var id: String { "\(libraryItemID)-S\(season)E\(episode)" }
    var label: String { String(format: "S%02dE%02d", season, episode) }
}

struct CargoTitleDetail: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let posterURL: String?
    let rating: Double?
    let ratingSource: String?
    let overview: String?
    let metadataLine: String?
    let action: CargoTitleDetailAction?
    let subscribeSeries: CargoTitleDetailAction?
    let episodes: [CargoTitleDetailEpisode]
    let imdbLiteKey: String?
    let bookmarkHit: CargoIMDbLiteSearchHit?
    let libraryItemID: String?
    let releaseReference: CargoTitleReference?

    var enrichmentKey: String? { CargoIMDbLiteKey.normalized(imdbLiteKey) }

    init(
        id: String,
        title: String,
        subtitle: String,
        posterURL: String?,
        rating: Double?,
        ratingSource: String? = nil,
        overview: String?,
        metadataLine: String?,
        action: CargoTitleDetailAction?,
        subscribeSeries: CargoTitleDetailAction?,
        episodes: [CargoTitleDetailEpisode],
        imdbLiteKey: String? = nil,
        bookmarkHit: CargoIMDbLiteSearchHit? = nil,
        libraryItemID: String? = nil,
        releaseReference: CargoTitleReference? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.posterURL = posterURL
        self.rating = rating
        self.ratingSource = ratingSource
        self.overview = overview
        self.metadataLine = metadataLine
        self.action = action
        self.subscribeSeries = subscribeSeries
        self.episodes = episodes
        self.imdbLiteKey = CargoIMDbLiteKey.normalized(imdbLiteKey)
        self.bookmarkHit = bookmarkHit
        self.libraryItemID = libraryItemID
        self.releaseReference = releaseReference
    }
}

struct CargoTitleDetailView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var enrichment: CargoIMDbLiteTitle?
    @State private var releaseSearchQuery: String?

    let detail: CargoTitleDetail
    var dismissesAfterSearch = true
    var embedsNavigationStack = true
    var onCompanySelected: ((CargoIMDbLiteCompany) -> Void)? = nil
    let onAction: (CargoTitleDetailAction) -> Void

    private var enrichmentTaskID: String {
        "\(detail.id)|\(detail.enrichmentKey ?? "")|\(model.isConnected)"
    }

    private var presentation: CargoTitlePresentation? {
        enrichment.map(CargoTitlePresentation.init(title:))
    }

    private var resolvedBookmarkHit: CargoIMDbLiteSearchHit? {
        if let hit = detail.bookmarkHit { return hit }
        guard let enrichment, enrichment.tmdbID > 0,
              let mediaType = CargoIMDbLiteMediaType(rawValue: enrichment.mediaType),
              mediaType == .movie || mediaType == .tv else { return nil }
        return CargoIMDbLiteSearchHit(
            tmdbID: enrichment.tmdbID,
            imdbID: enrichment.imdbID,
            mediaType: mediaType,
            title: enrichment.title,
            year: enrichment.year,
            overview: enrichment.overview,
            posterURL: enrichment.posterURL,
            tmdbRating: enrichment.tmdbRating,
            libraryItemID: nil,
            isWatchlisted: false
        )
    }

    private var resolvedLibraryItem: CargoRemoteLibraryItem? {
        guard let items = model.snapshot?.library else { return nil }
        if let id = detail.libraryItemID ?? detail.bookmarkHit?.libraryItemID,
           let item = items.first(where: { $0.id == id }) {
            return item
        }
        guard let hit = resolvedBookmarkHit else { return nil }
        return items.first { $0.metadata?.tmdbID == hit.tmdbID && $0.metadata?.mediaType == hit.mediaType.rawValue }
    }

    private var hasReleaseAction: Bool {
        if case .searchReleases? = detail.action { return true }
        return false
    }

    private var hasPlaybackAction: Bool {
        if case .playLibraryItem? = detail.action { return true }
        return false
    }

    private var releaseQuery: String {
        if let enrichment {
            return enrichment.year.map { "\(enrichment.title) \($0)" } ?? enrichment.title
        }
        return detail.releaseReference?.releaseQuery ?? detail.title
    }

    private var imdbURL: URL? {
        guard let id = enrichment?.imdbID ?? detail.bookmarkHit?.imdbID ?? detail.enrichmentKey,
              id.hasPrefix("tt") else { return nil }
        return URL(string: "https://www.imdb.com/title/\(id)/")
    }

    private var tmdbURL: URL? {
        if let hit = resolvedBookmarkHit {
            return URL(string: "https://www.themoviedb.org/\(hit.mediaType.rawValue)/\(hit.tmdbID)")
        }
        return resolvedLibraryItem?.metadata.flatMap { URL(string: $0.externalURL) }
    }

    var body: some View {
        Group {
            if embedsNavigationStack {
                NavigationStack { detailContent }
            } else {
                detailContent
            }
        }
        .task(id: enrichmentTaskID) {
            enrichment = nil
            guard model.isConnected else { return }
            var key = detail.enrichmentKey
            if key == nil, let reference = detail.releaseReference,
               let page = try? await model.searchIMDbLite(reference.searchRequest) {
                key = reference.uniqueHit(in: page)?.id
            }
            guard let key, !Task.isCancelled,
                  let loaded = try? await model.imdbLiteTitle(key: key), !Task.isCancelled else { return }
            enrichment = loaded
        }
    }

    private var detailContent: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let backdropURL = enrichment?.backdropURL, !backdropURL.isEmpty {
                        CargoBackdropImage(urlString: backdropURL)
                    }

                    HStack(alignment: .top, spacing: 16) {
                        CargoPosterImage(urlString: enrichment?.posterURL ?? detail.posterURL)
                            .frame(width: 128)

                        VStack(alignment: .leading, spacing: 8) {
                            Text(enrichment?.title ?? detail.title)
                                .font(.title2.weight(.bold))
                            if let originalTitle = presentation?.displayOriginalTitle,
                               originalTitle.caseInsensitiveCompare(detail.title) != .orderedSame {
                                Text(originalTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let tagline = presentation?.tagline {
                                Text(tagline)
                                    .font(.subheadline.italic())
                                    .foregroundStyle(.secondary)
                            }
                            if presentation == nil || (presentation?.factPills.isEmpty ?? true) {
                                Text(detail.subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            if presentation?.ratings.isEmpty ?? true {
                                if let rating = enrichment?.tmdbRating ?? detail.rating, rating > 0 {
                                    let source = enrichment?.tmdbRating != nil ? "TMDB " : detail.ratingSource.map { "\($0) " } ?? ""
                                    Label("\(source)\(rating.formatted(.number.precision(.fractionLength(1))))", systemImage: "star.fill")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.orange)
                                }
                                if let rating = enrichment?.imdbRating, rating > 0 {
                                    Label("IMDb \(rating.formatted(.number.precision(.fractionLength(1))))", systemImage: "star.fill")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.orange)
                                }
                            }
                            if let metadataLine = detail.metadataLine, !metadataLine.isEmpty {
                                Text(metadataLine)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let factPills = presentation?.factPills, !factPills.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(factPills, id: \.self) { pill in
                                    capsuleChip(pill)
                                }
                            }
                        }
                    }

                    if let ratings = presentation?.ratings, !ratings.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(ratings) { badge in
                                    ratingChip(badge)
                                }
                            }
                        }
                    }

                    if let awards = presentation?.awards {
                        Label(awards, systemImage: "trophy")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let overview = enrichment?.overview ?? detail.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }

                    if let genres = presentation?.genreOptions, !genres.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(genres) { genre in
                                    Button(genre.name) {
                                        dismiss()
                                        model.requestedDiscoverGenre = genre
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    } else if let genres = enrichment?.genres, !genres.isEmpty {
                        Text(genres.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let enrichment, let presentation {
                        ForEach(presentation.creditSections) { section in
                            CargoPersonStrip(
                                title: section.title,
                                members: section.members,
                                seeAllTitle: detail.title,
                                allSections: presentation.creditSections
                            )
                        }

                        if (enrichment.directorOrCreatorCredits ?? []).isEmpty,
                           !enrichment.directorOrCreator.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Director / Creator")
                                    .font(.headline)
                                Text(enrichment.directorOrCreator.joined(separator: ", "))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let enrichment,
                       enrichment.mediaType == "tv",
                       let seasonSummaries = enrichment.seasonSummaries,
                       !seasonSummaries.isEmpty {
                        CargoSeasonsEpisodesView(
                            tmdbID: enrichment.tmdbID,
                            showTitle: enrichment.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? detail.title
                                : enrichment.title,
                            seasons: seasonSummaries,
                            nextEpisode: enrichment.nextEpisodeToAir,
                            ownedEpisodesBySeason: ownedEpisodesBySeason(for: enrichment),
                            onAction: performAction
                        )
                    } else if !detail.episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Episodes")
                                .font(.headline)
                            ForEach(detail.episodes) { episode in
                                Button {
                                    performAction(.playLibraryEpisode(
                                        id: episode.libraryItemID,
                                        season: episode.season,
                                        episode: episode.episode
                                    ))
                                } label: {
                                    Label("Play \(episode.label) in Infuse on Apple TV", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    VStack(spacing: 10) {
                        if let action = detail.action {
                            Button(actionLabel(for: action)) {
                                performAction(action)
                            }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                        }

                        if model.isConnected {
                            if !hasReleaseAction {
                                Button("Search Releases") { releaseSearchQuery = releaseQuery }
                                    .buttonStyle(.bordered)
                                    .frame(maxWidth: .infinity)
                            }
                            if !hasPlaybackAction, let item = resolvedLibraryItem, item.kind == .movie, item.metadata != nil {
                                Button("Play in Infuse on Apple TV") {
                                    Task { await model.execute(.playLibraryItem(id: item.id)) }
                                }
                                .buttonStyle(.bordered)
                                .frame(maxWidth: .infinity)
                            }
                        }

                        if let subscribeSeries = detail.subscribeSeries {
                            Button("Subscribe · New episodes only") {
                                onAction(subscribeSeries)
                                dismiss()
                            }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                        }

                        if let hit = resolvedBookmarkHit {
                            let isSaved = model.isIMDbLiteBookmarked(hit)
                            Button {
                                Task { await model.setIMDbLiteBookmark(hit, isSaved: !isSaved) }
                            } label: {
                                Label(
                                    isSaved ? "Remove from Watchlist" : "Save to Watchlist",
                                    systemImage: isSaved ? "bookmark.slash" : "bookmark"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!model.isConnected)
                        }

                        if let trailerURL = enrichment?.trailerURL {
                            Link(destination: trailerURL) {
                                Label("Watch Trailer", systemImage: "play.rectangle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if let presentation,
                       !presentation.streamingProviders.isEmpty || !presentation.rentOrBuyProviders.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Where to Watch")
                                .font(.headline)

                            if !presentation.streamingProviders.isEmpty {
                                providerRow(title: "Stream", providers: presentation.streamingProviders)
                            }

                            if !presentation.rentOrBuyProviders.isEmpty {
                                providerRow(title: "Rent / Buy", providers: presentation.rentOrBuyProviders)
                            }
                        }
                    }

                    if let networks = enrichment?.networks, !networks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Networks")
                                .font(.headline)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(networks, id: \.self) { network in
                                        capsuleChip(network)
                                    }
                                }
                            }
                        }
                    }

                    if let companies = enrichment?.productionCompanies, !companies.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Production Companies")
                                .font(.headline)
                            ForEach(companies) { company in
                                if let onCompanySelected {
                                    Button {
                                        onCompanySelected(company)
                                        dismiss()
                                    } label: {
                                        Label(company.name, systemImage: "building.2")
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Label(company.name, systemImage: "building.2")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    if imdbURL != nil || tmdbURL != nil || enrichment?.triviaURL != nil || enrichment?.connectionsURL != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Title Links")
                                .font(.headline)
                            HStack(spacing: 10) {
                                if let imdbURL {
                                    Link("IMDb", destination: imdbURL)
                                        .buttonStyle(.bordered)
                                }
                                if let tmdbURL {
                                    Link("TMDB", destination: tmdbURL)
                                        .buttonStyle(.bordered)
                                }
                                if let triviaURL = enrichment?.triviaURL {
                                    Link(destination: triviaURL) {
                                        Label("Trivia", systemImage: "arrow.up.right.square")
                                    }
                                    .buttonStyle(.bordered)
                                }
                                if let connectionsURL = enrichment?.connectionsURL {
                                    Link(destination: connectionsURL) {
                                        Label("Connections", systemImage: "arrow.up.right.square")
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }

                    if let recommendations = enrichment?.recommendations, !recommendations.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("More Like This")
                                .font(.headline)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 12) {
                                    ForEach(recommendations) { hit in
                                        NavigationLink {
                                            CargoTitleDetailView(
                                                detail: detail(for: hit),
                                                embedsNavigationStack: false,
                                                onCompanySelected: onCompanySelected,
                                                onAction: onAction
                                            )
                                        } label: {
                                            CargoPosterCard(
                                                title: hit.title,
                                                subtitle: [hit.year.map(String.init), hit.mediaType == .movie ? "Movie" : "TV"]
                                                    .compactMap { $0 }
                                                    .joined(separator: " · "),
                                                posterURL: hit.posterURL,
                                                badge: hit.tmdbRating.flatMap {
                                                    $0 > 0 ? $0.formatted(.number.precision(.fractionLength(1))) : nil
                                                }
                                            )
                                            .frame(width: 112)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                }
                .padding()
            }
            .navigationTitle(enrichment?.title ?? detail.title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $releaseSearchQuery) { query in
                ScrollView {
                    CargoIMDbLiteChillSearchResultsView(query: query, returnTitle: nil) { releaseSearchQuery = nil }
                }
                .navigationTitle("Search Releases")
            }
            .toolbar {
                if embedsNavigationStack {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
    }

    private func capsuleChip(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1))
    }

    private func ratingChip(_ badge: CargoTitleRatingBadge) -> some View {
        HStack(spacing: 4) {
            Text(badge.source)
                .foregroundStyle(.secondary)
            Text(badge.value)
                .fontWeight(.bold)
            if let detail = badge.detail, !detail.isEmpty {
                Text("· \(detail)")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.accessibilityLabel)
    }

    private func providerRow(title: String, providers: [CargoIMDbLiteWatchProvider]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(providers) { provider in
                        capsuleChip(provider.name)
                    }
                }
            }
        }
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

    private func ownedEpisodesBySeason(for enrichment: CargoIMDbLiteTitle) -> [Int: Set<Int>] {
        var result: [Int: Set<Int>] = [:]
        for episode in detail.episodes {
            result[episode.season, default: []].insert(episode.episode)
        }
        if enrichment.tmdbID > 0, let library = model.snapshot?.library {
            for item in library where item.kind == .show && item.metadata?.tmdbID == enrichment.tmdbID {
                for (season, episodes) in item.episodes {
                    result[season, default: []].formUnion(episodes)
                }
            }
        }
        return result
    }

    private func performAction(_ action: CargoTitleDetailAction) {
        onAction(action)
        switch action {
        case .searchReleases:
            if dismissesAfterSearch { dismiss() }
        case .playLibraryItem, .playLibraryEpisode:
            break
        case .sendMovie, .subscribeSeries:
            dismiss()
        }
    }

    private func actionLabel(for action: CargoTitleDetailAction) -> String {
        switch action {
        case .sendMovie:
            "Send to Put.io"
        case .searchReleases:
            "Search Releases"
        case .playLibraryItem:
            "Play in Infuse on Apple TV"
        case .playLibraryEpisode:
            "Play episode in Infuse on Apple TV"
        case .subscribeSeries:
            "Subscribe · New episodes only"
        }
    }
}

func cargoIMDbLiteKey(forExternalURL value: String?, expectedMediaType: String) -> String? {
    guard let value,
          let url = URL(string: value),
          url.scheme?.lowercased() == "https",
          let host = url.host?.lowercased() else { return nil }
    let parts = url.path.split(separator: "/").map(String.init)

    if ["imdb.com", "www.imdb.com"].contains(host),
       parts.count >= 2,
       parts[0] == "title",
       let key = CargoIMDbLiteKey.normalized(parts[1]),
       key.hasPrefix("tt") {
        return key
    }

    guard ["themoviedb.org", "www.themoviedb.org"].contains(host),
          parts.count >= 2,
          parts[0] == expectedMediaType,
          let id = Int(parts[1]), id > 0,
          expectedMediaType == "movie" || expectedMediaType == "tv" else { return nil }
    return "tmdb:\(expectedMediaType):\(id)"
}
