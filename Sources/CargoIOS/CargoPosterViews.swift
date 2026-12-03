import CargoRemoteKit
import SwiftUI
import WebKit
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
    @State private var loadedURL: String?

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.quaternary)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if loadedURL == urlString, let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if urlString != nil, loadedURL != urlString {
                    LinearGradient(colors: [.clear, .white.opacity(0.06), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    Image(systemName: "film.stack")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
            .task(id: urlString) {
                guard loadedURL != urlString else { return }
                let data = await CargoPosterImageCache.shared.data(for: urlString)
                guard !Task.isCancelled else { return }
                image = data.flatMap { UIImage(data: $0) }
                loadedURL = urlString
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
    let marks: [CargoTitleMark]
    let onOpen: (() -> Void)?
    let onOpenLibrary: (() -> Void)?

    init(title: String, subtitle: String? = nil, posterURL: String?, badge: String? = nil,
         marks: [CargoTitleMark] = [], onOpen: (() -> Void)? = nil, onOpenLibrary: (() -> Void)? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.posterURL = posterURL
        self.badge = badge
        self.marks = marks
        self.onOpen = onOpen
        self.onOpenLibrary = onOpenLibrary
    }

    var body: some View {
        Group {
            if let onOpen {
                Button(action: onOpen) { content }
                    .buttonStyle(.plain)
            } else {
                content
            }
        }
        .overlay(alignment: .topTrailing) {
            VStack(spacing: 6) {
                // The Library button replaces the Library icon.
                CargoTitleMarks(marks: onOpenLibrary == nil ? marks : marks.filter { $0 != .inLibrary })
                if let onOpenLibrary {
                    Button(action: onOpenLibrary) {
                        Image(systemName: "film.stack")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .frame(width: 44, height: 44)
                            .background(Color.cargoAccent, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open in Library")
                }
            }
            .padding(6)
        }
    }

    private var content: some View {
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
                .lineLimit(2, reservesSpace: true)

            Text(subtitle ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
                .accessibilityHidden(subtitle?.isEmpty != false)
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
        .sensoryFeedback(.selection, trigger: selection)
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
    let marks: [CargoTitleMark]

    init(
        title: String,
        subtitle: String? = nil,
        posterURL: String? = nil,
        badge: String? = nil,
        progress: Double? = nil,
        error: String? = nil,
        marks: [CargoTitleMark] = []
    ) {
        self.title = title
        self.subtitle = subtitle
        self.posterURL = posterURL
        self.badge = badge
        self.progress = progress
        self.error = error
        self.marks = marks
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CargoPosterImage(urlString: posterURL, cornerRadius: 8)
                .frame(width: 56, height: 84)
                .clipped()
                .overlay(alignment: .topTrailing) {
                    CargoTitleMarks(marks: marks, size: 18).padding(2)
                }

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
    case searchReleases(query: String)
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

/// "From The New York Times, 3 Dec 2026". Opens the source page.
struct CargoProvenanceLine: View {
    let provenance: CargoListProvenance

    var body: some View {
        Group {
            if let url = provenance.url {
                Link(destination: url) {
                    Label(provenance.line, systemImage: "link")
                }
            } else {
                Label(provenance.line, systemImage: "link")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityHint(provenance.blurb ?? "")
    }
}

struct CargoTitleDetailView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var enrichment: CargoIMDbLiteTitle?
    @State private var availability: CargoTitleAvailability?
    @State private var finishedEnrichmentID: String?
    @State private var releaseSearchQuery: String?
    @State private var showingTrailer = false
    @State private var bookmarkFeedback = 0
    @State private var changingSubscription = false
    @State private var openingPlayback: CargoPlaybackRequest?
    @State private var theaterSelection: CargoTheaterShareSelection?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let detail: CargoTitleDetail
    var dismissesAfterSearch = true
    var embedsNavigationStack = true
    var onCompanySelected: ((CargoIMDbLiteCompany) -> Void)? = nil
    let onAction: (CargoTitleDetailAction) -> Void

    private var enrichmentTaskID: String {
        "\(detail.id)|\(detail.enrichmentKey ?? "")|\(model.isConnected)"
    }

    private var isLoadingDetails: Bool {
        model.isConnected && enrichment == nil && finishedEnrichmentID != enrichmentTaskID
            && (detail.enrichmentKey != nil || detail.releaseReference != nil)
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

    /// The file problems of the title (#104). Fetch Subtitles runs on the resident. Get another release is the Get button above.
    @ViewBuilder
    private func fileHealthSection(item: CargoRemoteLibraryItem, findings: [CargoHealthFinding]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(findings.prefix(5))) { finding in
                Label("\(finding.line) \(finding.action.label).", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if findings.count > 5 {
                Text("\(findings.count - 5) more").font(.footnote).foregroundStyle(.secondary)
            }
            if findings.contains(where: { $0.action == .fetchSubtitles }) {
                Button("Fetch Subtitles", systemImage: "captions.bubble") {
                    Task { await model.execute(.fetchLibrarySubtitles(id: item.id)) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.isConnected)
            }
        }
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

    private var libraryEpisodes: [CargoTitleDetailEpisode] {
        guard let item = resolvedLibraryItem, item.kind == .show else { return detail.episodes }
        return item.episodes.keys.sorted().flatMap { season in
            item.episodes[season, default: []].sorted().map {
                CargoTitleDetailEpisode(libraryItemID: item.id, season: season, episode: $0)
            }
        }
    }

    private var hasReleaseAction: Bool {
        if case .searchReleases? = detail.action { return true }
        return false
    }

    private var releaseQuery: String {
        if let enrichment {
            return CargoReleaseRanking.query(title: enrichment.title, year: enrichment.year)
        }
        return detail.releaseReference?.releaseQuery ?? detail.title
    }

    private var personalTitle: CargoPersonalTitle? {
        guard let hit = resolvedBookmarkHit else { return nil }
        return .init(mediaType: hit.mediaType, tmdbID: hit.tmdbID, imdbID: hit.imdbID, title: hit.title, year: hit.year)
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
            let requestID = enrichmentTaskID
            enrichment = nil
            availability = nil
            defer {
                if !Task.isCancelled { finishedEnrichmentID = requestID }
            }
            guard model.isConnected else { return }
            var key = detail.enrichmentKey
            if key == nil, let reference = detail.releaseReference,
               let page = try? await model.searchIMDbLite(reference.searchRequest) {
                key = reference.uniqueHit(in: page)?.id
            }
            guard let key, !Task.isCancelled,
                  let loaded = try? await model.imdbLiteTitle(key: key), !Task.isCancelled else { return }
            enrichment = loaded
            guard loaded.tmdbID > 0, loaded.mediaType == "movie" || loaded.mediaType == "tv" else { return }
            availability = try? await model.availability(key: "tmdb:\(loaded.mediaType):\(loaded.tmdbID)")
        }
        .cargoPlayback($openingPlayback)
        .sheet(item: $theaterSelection) { CargoTheaterShareSheet(selection: $0) }
    }

    private var detailContent: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let backdropURL = enrichment?.backdropURL, !backdropURL.isEmpty {
                        CargoBackdropImage(urlString: backdropURL)
                    } else if isLoadingDetails {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(.quaternary)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 190)
                            .accessibilityHidden(true)
                    }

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

                    if let factPills = presentation?.factPills, !factPills.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(factPills, id: \.self) { pill in
                                    capsuleChip(pill)
                                }
                            }
                        }
                    } else if isLoadingDetails {
                        HStack(spacing: 8) {
                            detailSkeleton(width: 56, height: 22)
                            detailSkeleton(width: 64, height: 22)
                            detailSkeleton(width: 47, height: 22)
                        }
                        .accessibilityHidden(true)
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

                    titleActions
                    if let item = resolvedLibraryItem, let lines = model.snapshot?.progressLines(for: item), !lines.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(lines, id: \.self) { Text($0) }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    if let item = resolvedLibraryItem, let findings = model.snapshot?.fileHealth?.findings(forLibraryItem: item.id), !findings.isEmpty {
                        fileHealthSection(item: item, findings: findings)
                    }
                    if let item = resolvedLibraryItem, let line = model.snapshot?.libraryCleanup?.pageLine(forLibraryItem: item.id) {
                        HStack {
                            Label(line, systemImage: "clock.arrow.circlepath")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if model.snapshot?.libraryCleanup?.canKeep(forLibraryItem: item.id) == true,
                               let title = item.personalTitle {
                                Button("Keep") { Task { await model.setKeepForever(title, true) } }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(!model.isConnected)
                            }
                        }
                    }

                    if let awards = presentation?.awards {
                        Label(awards, systemImage: "trophy")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let provenance = resolvedBookmarkHit.flatMap({ model.snapshot?.provenance(forKey: $0.id) }) {
                        CargoProvenanceLine(provenance: provenance)
                    }

                    if let availability {
                        Label(availability.summary, systemImage: "tv")
                            .font(.subheadline)
                            .foregroundStyle(availability.isOnMyServices ? Color.green : Color.secondary)
                    }

                    if let overview = enrichment?.overview ?? detail.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    } else if isLoadingDetails {
                        VStack(alignment: .leading, spacing: 8) {
                            detailSkeleton(height: 12)
                            detailSkeleton(height: 12)
                            detailSkeleton(width: 144, height: 12)
                        }
                        .accessibilityHidden(true)
                    }

                    if isLoadingDetails {
                        VStack(alignment: .leading, spacing: 8) {
                            detailSkeleton(width: 80, height: 14)
                            HStack(spacing: 12) {
                                ForEach(0..<3) { _ in
                                    VStack(alignment: .leading, spacing: 6) {
                                        detailSkeleton(width: 58, height: 77)
                                        detailSkeleton(width: 48, height: 8)
                                    }
                                }
                            }
                        }
                        .accessibilityHidden(true)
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
                            libraryShow: resolvedLibraryItem,
                            personalTitle: personalTitle,
                            onPlay: { openingPlayback = $0 },
                            onAction: performAction
                        )
                    } else if !libraryEpisodes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Episodes")
                                .font(.headline)
                            ForEach(libraryEpisodes) { episode in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(episode.label)
                                        .font(.subheadline.weight(.semibold))
                                    CargoPlayButton(
                                        itemID: episode.libraryItemID,
                                        season: episode.season,
                                        episode: episode.episode,
                                        style: .row,
                                        busy: openingPlayback != nil,
                                        onLocal: { openingPlayback = $0 }
                                    )
                                }
                            }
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
                                                },
                                                marks: model.titleMarks(for: hit.personalTitle, inLibrary: hit.libraryItemID != nil)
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
            .sheet(isPresented: $showingTrailer) {
                if let request = trailerRequest {
                    NavigationStack {
                        CargoTrailerWebView(request: request)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.black)
                            .navigationTitle("Trailer")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { showingTrailer = false }
                                }
                            }
                    }
                }
            }
            .navigationDestination(item: $releaseSearchQuery) { query in
                ScrollView {
                    CargoIMDbLiteChillSearchResultsView(query: query, returnTitle: nil) { releaseSearchQuery = nil }
                }
                .navigationTitle("Find Releases")
            }
            .toolbar {
                if embedsNavigationStack {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
    }

    private var titleActions: some View {
        let columns = dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 150, maximum: 224), spacing: 8, alignment: .leading)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            if model.isConnected, let item = resolvedLibraryItem, item.kind == .movie {
                CargoPlayButton(
                    itemID: item.id, style: .card, busy: openingPlayback != nil,
                    onLocal: { openingPlayback = $0 }
                )
            }
            if model.snapshot?.theaterSharingEnabled == true, let item = resolvedLibraryItem {
                ForEach(CargoTheaterShareSelection.choices(for: item), id: \.selection.id) { choice in
                    titleAction(choice.label, icon: "play.rectangle") { theaterSelection = choice.selection }
                        .disabled(!model.isConnected)
                }
            }
            if let action = detail.action, !hasReleaseAction {
                titleAction(actionLabel(for: action), icon: actionSymbol(for: action)) {
                    performAction(action)
                }
            }
            if model.isConnected || hasReleaseAction {
                titleAction("Find Releases", icon: "magnifyingglass") {
                    if let action = detail.action, hasReleaseAction {
                        performAction(action)
                    } else {
                        releaseSearchQuery = releaseQuery
                    }
                }
            }
            if let hit = resolvedBookmarkHit {
                let saved = model.isIMDbLiteBookmarked(hit)
                let listed = model.isOnWatchlist(hit.personalTitle)
                titleAction(saved || listed ? "On Watchlist" : "Add to Watchlist",
                            icon: saved || listed ? "bookmark.fill" : "bookmark") {
                    Task {
                        await model.setIMDbLiteBookmark(hit, isSaved: !saved)
                        if model.isIMDbLiteBookmarked(hit) != saved {
                            bookmarkFeedback += 1
                        }
                    }
                }
                .accessibilityHint(saved ? "Removes this title from your Watchlist" : "Adds this title to your Watchlist")
                .disabled(!model.isConnected || (listed && !saved))
            }
            if let title = personalTitle {
                CargoWatchedControl(title: title, episode: nil)
                if !model.isWatched(title) {
                    let notInterested = model.isNotInterested(title)
                    titleAction(notInterested ? "Undo Not Interested" : "Not Interested",
                                icon: notInterested ? "eye" : "eye.slash") {
                        Task { await model.setNotInterested(title, !notInterested) }
                    }
                    .disabled(!model.isConnected)
                }
                CargoTogetherToggle(title: title)
            }
            if trailerRequest != nil {
                titleAction("Watch Trailer", icon: "play.rectangle") { showingTrailer = true }
            }
            if case .subscribeSeries(let imdbID, let tmdbID, let title, let year)? = seriesSubscriptionAction {
                let subscribed = model.seriesSubscription(imdbID: imdbID, tmdbID: tmdbID) != nil
                titleAction(subscribed ? "Unfollow" : "Follow", icon: subscribed ? "bell.slash" : "bell") {
                    changingSubscription = true
                    Task {
                        await model.toggleSeriesSubscription(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year)
                        changingSubscription = false
                    }
                }
                .disabled(changingSubscription || !model.isConnected)
                .accessibilityHint(subscribed ? "Stops following this series" : "Follows new episodes only")
            }
        }
        .controlSize(.regular)
        .sensoryFeedback(.success, trigger: bookmarkFeedback)
    }

    private func detailSkeleton(width: CGFloat? = nil, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: min(height / 2, 8))
            .fill(.quaternary)
            .frame(width: width, height: height)
    }

    private var seriesSubscriptionAction: CargoTitleDetailAction? {
        if let enrichment, enrichment.mediaType == "tv" {
            if let action = model.seriesSubscribeAction(
                imdbID: enrichment.imdbID, tmdbID: enrichment.tmdbID,
                title: enrichment.title, year: enrichment.year
            ) {
                return action
            }
        }
        return detail.subscribeSeries
    }

    private var trailerRequest: URLRequest? {
        guard let url = enrichment?.trailerURL else { return nil }
        return CargoTrailerEmbed.playbackRequest(for: url, bundleID: Bundle.main.bundleIdentifier)
    }

    private func titleAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        }
        .buttonBorderShape(.roundedRectangle(radius: 12))
        .buttonStyle(.glass)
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
        let titleQuery = CargoReleaseRanking.query(title: hit.title, year: hit.year)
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
        for episode in libraryEpisodes {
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
        case .subscribeSeries:
            dismiss()
        }
    }

    private func actionLabel(for action: CargoTitleDetailAction) -> String {
        switch action {
        case .searchReleases:
            "Find Releases"
        case .subscribeSeries:
            "Subscribe"
        }
    }

    private func actionSymbol(for action: CargoTitleDetailAction) -> String {
        switch action {
        case .searchReleases: "magnifyingglass"
        case .subscribeSeries: "dot.radiowaves.left.and.right"
        }
    }
}

/// Mark Watched, or the Watched menu. It looks like the Play button beside
/// it: `.card` on the title page, `.row` on an episode row.
struct CargoWatchedControl: View {
    @Environment(CargoClientModel.self) private var model
    @State private var watchedFeedback = 0

    let title: CargoPersonalTitle
    let episode: CargoPersonalEpisode?
    var style: CargoPlayButton.Style = .card

    var body: some View {
        let entry = model.snapshot?.personalCatalog.entry(for: title, episode: episode)
        let watched = episode == nil ? model.isWatched(title) : entry?.isWatched == true
        let names = model.audienceNames
        Group {
            if watched {
                Menu {
                    Button("Mark Unwatched") { setWatched(false) }
                    // A whole series has no single watch to log again.
                    if episode != nil || title.mediaType == .movie {
                        Button("Log Another Watch") {
                            Task {
                                await model.execute(.editPersonalCatalog(.recordRewatch(
                                    title: title, episode: episode, requestID: UUID(),
                                    audience: model.snapshot?.personalCatalog.defaultAudience(for: title)
                                )))
                            }
                        }
                    }
                    Divider()
                    ForEach(CargoAudienceID.known, id: \.self) { audience in
                        let has = entry?.audiences.contains(audience) == true
                        Button(has ? "Not Watched by \(names.name(for: audience))" : "Also Watched by \(names.name(for: audience))") {
                            Task {
                                await model.execute(.editPersonalCatalog(.setWatched(
                                    title: title, episode: episode, watched: !has, requestID: UUID(), audience: audience
                                )))
                            }
                        }
                    }
                } label: {
                    let extra = entry?.audiences == [.me] ? "" : " · " + (entry?.audiences ?? []).map(names.name(for:)).joined(separator: ", ")
                    label("Watched" + extra, systemImage: "checkmark.circle.fill")
                }
            } else {
                Button { setWatched(true) } label: {
                    label("Mark Watched", systemImage: "checkmark.circle")
                }
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(style == .card ? .roundedRectangle(radius: 12) : .automatic)
        .controlSize(style == .row ? .small : .regular)
        .disabled(!model.isConnected)
        .sensoryFeedback(.success, trigger: watchedFeedback)
    }

    @ViewBuilder
    private func label(_ text: String, systemImage: String) -> some View {
        if style == .card {
            Label(text, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        } else {
            Label(text, systemImage: systemImage)
        }
    }

    private func setWatched(_ watched: Bool) {
        Task {
            await model.execute(.editPersonalCatalog(.setWatched(
                title: title, episode: episode, watched: watched, requestID: UUID(),
                // Unmarking clears every audience. Marking counts for who watches the title.
                audience: watched ? model.snapshot?.personalCatalog.defaultAudience(for: title) : nil
            )))
            if model.actionError == nil,
               model.snapshot?.personalCatalog.entry(for: title, episode: episode)?.isWatched == watched {
                watchedFeedback += 1
            }
        }
    }
}

/// "Watch together": the audience this title plays for.
struct CargoTogetherToggle: View {
    @Environment(CargoClientModel.self) private var model
    let title: CargoPersonalTitle

    var body: some View {
        let catalog = model.snapshot?.personalCatalog
        let on = catalog?.defaultAudience(for: title) == .together
        Toggle(isOn: Binding(
            get: { on },
            set: { value in
                Task {
                    await model.execute(.editPersonalCatalog(.setDefaultAudience(title: title, audience: value ? .together : (model.ownerAudience ?? .me))))
                }
            }
        )) {
            Label(catalog?.audienceNames.toggleTitle ?? "Watch together", systemImage: "person.2")
                .font(.subheadline.weight(.semibold))
        }
        .toggleStyle(.button)
        .buttonStyle(.glass)
        .disabled(!model.isConnected)
    }
}

private struct CargoTrailerWebView: UIViewRepresentable {
    let request: URLRequest

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.load(request)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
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

/// State icons for the top right corner of a poster.
struct CargoTitleMarks: View {
    let marks: [CargoTitleMark]
    var size: CGFloat = 28

    var body: some View {
        VStack(spacing: 4) {
            ForEach(marks) { mark in
                Image(systemName: mark.symbolName)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(.black.opacity(0.72), in: Circle())
                    .accessibilityLabel(mark.label)
            }
        }
        .allowsHitTesting(false)
    }
}
