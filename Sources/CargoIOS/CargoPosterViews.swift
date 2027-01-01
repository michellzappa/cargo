import CargoRemoteKit
import SwiftUI
import WebKit
import UIKit

struct CargoPosterImage: View {
    let urlString: String?
    var cornerRadius: CGFloat = 12
    /// Width over height. A poster is 2:3. A video thumbnail is 16:9.
    var aspect: CGFloat = 2.0 / 3.0
    var placeholderSymbol = "film.stack"
    var placeholderSize: CGFloat = 28
    var tmdbWidth: String = "w342"
    var maxPixelSize: Int? = 540

    var body: some View {
        let resolvedURL = CargoArtworkStore.tmdbURL(urlString, width: tmdbWidth)
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.quaternary)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                CargoArtworkImage(url: resolvedURL, maxPixelSize: maxPixelSize) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .empty where urlString != nil:
                        LinearGradient(colors: [.clear, .white.opacity(0.06), .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    default:
                        Image(systemName: placeholderSymbol)
                            .font(.system(size: placeholderSize, weight: .light))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    }
}

struct CargoBackdropImage: View {
    let urlString: String?
    var cornerRadius: CGFloat = 14

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.quaternary)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .frame(maxHeight: 190)
            .overlay {
                CargoArtworkImage(url: urlString.flatMap(URL.init(string:))) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill() }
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
    }
}

struct CargoPosterCard: View {
    let title: String
    let subtitle: String?
    let posterURL: String?
    let badge: String?
    let marks: [CargoTitleMark]
    /// True only where the marks are the point of the list: the Add Series picker.
    let showsMarks: Bool
    let onOpen: (() -> Void)?

    init(title: String, subtitle: String? = nil, posterURL: String?, badge: String? = nil,
         marks: [CargoTitleMark] = [], showsMarks: Bool = false, onOpen: (() -> Void)? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.posterURL = posterURL
        self.badge = badge
        self.marks = marks
        self.showsMarks = showsMarks
        self.onOpen = onOpen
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
        // A poster carries no icons. VoiceOver still says the marks.
        .accessibilityValue(marks.map(\.label).joined(separator: ", "))
        .overlay(alignment: .topTrailing) {
            if showsMarks {
                CargoTitleMarks(marks: marks).padding(6)
            }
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

            Text(CargoNeutralizer.shown(title))
                .font(.headline)
                .lineLimit(2)

            if let subtitle, !subtitle.isEmpty {
                Text(CargoNeutralizer.shown(subtitle))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .contentShape(Rectangle())
    }
}

/// One poster-shaped placeholder in the size of a `CargoPosterCard` (#269): the artwork, a title
/// line and a detail line. `CargoPosterPlaceholders` decides when a view shows it.
struct CargoPosterPlaceholderCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 12)
                .fill(.quaternary)
                .aspectRatio(CargoPosterPlaceholders.posterAspect, contentMode: .fit)
            Capsule().fill(.quaternary).frame(height: 14)
            Capsule().fill(.quaternary).frame(width: 56, height: 10)
        }
        .accessibilityHidden(true)
    }
}

/// Poster placeholders in the same adaptive grid as the posters.
struct CargoPosterPlaceholderGrid: View {
    var count = CargoPosterPlaceholders.gridCount

    var body: some View {
        CargoPosterGrid {
            ForEach(0..<count, id: \.self) { _ in CargoPosterPlaceholderCard() }
        }
        .accessibilityElement()
        .accessibilityLabel(CargoPosterPlaceholders.accessibilityLabel)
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

/// The one poster grid on iPhone and iPad. Cells align to the top of their row, so a poster
/// starts at the same height whether its title has one line or two (#290).
struct CargoPosterGrid<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 128), spacing: 16, alignment: .top)],
            alignment: .leading,
            spacing: 20,
            content: content
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension CargoStatusTone {
    /// The one tone to colour map of the iPhone. Words and tones come from the status registry in CargoRemoteKit.
    var color: Color {
        switch self {
        case .neutral: .secondary
        case .info, .success, .warning, .failure, .highlight: .cargoAccent
        }
    }
}

/// The shared media row used by every media list. Keeping artwork, title,
/// status, progress and errors in one component makes Transfers, Inbox,
/// Put.io files, Library, Watchlist and Discover read as one product.
struct CargoMediaLine: View {
    let title: String
    let subtitle: String?
    let posterURL: String?
    let badge: CargoStatusLabel?
    let progress: Double?
    let error: String?
    let marks: [CargoTitleMark]
    /// A video thumbnail is 16:9. Poster rows keep 2:3.
    let isVideo: Bool
    /// Extra lines in the text column, under the subtitle (for example a person's role and a
    /// short synopsis), so they sit beside the poster and not under it.
    let details: [String]

    init(
        title: String,
        subtitle: String? = nil,
        details: [String] = [],
        posterURL: String? = nil,
        badge: CargoStatusLabel? = nil,
        progress: Double? = nil,
        error: String? = nil,
        marks: [CargoTitleMark] = [],
        isVideo: Bool = false
    ) {
        self.isVideo = isVideo
        self.title = title
        self.subtitle = subtitle
        self.details = details.filter { !$0.isEmpty }
        self.posterURL = posterURL
        self.badge = badge
        self.progress = progress
        self.error = error
        self.marks = marks
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CargoPosterImage(
                urlString: posterURL, cornerRadius: 8, aspect: isVideo ? 16.0 / 9.0 : 2.0 / 3.0,
                placeholderSymbol: isVideo ? "play.rectangle" : "film.stack"
            )
                .frame(width: isVideo ? 112 : 56, height: isVideo ? 63 : 84)
                .clipped()
                .overlay(alignment: .topTrailing) {
                    // A video thumbnail keeps its watched check. A poster carries no icons.
                    if isVideo {
                        CargoTitleMarks(marks: marks, size: 18).padding(2)
                    }
                }
                .accessibilityValue(marks.map(\.label).joined(separator: ", "))

            VStack(alignment: .leading, spacing: 5) {
                Text(CargoNeutralizer.shown(title))
                    .font(.headline)
                    .lineLimit(2)

                if let subtitle, !subtitle.isEmpty {
                    Text(CargoNeutralizer.shown(subtitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                ForEach(Array(details.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let badge {
                    Text(badge.text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(badge.tone.color)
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
    var label: String { CargoEpisodeCode.text(season: season, episode: episode) }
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
    /// Set by Find Better Release: the release list then shows only releases that beat the file.
    @State private var releaseSearchBetter: CargoBetterRelease?
    /// The measured movie file of this page. Nil until the resident has read its format.
    @State private var betterRelease: CargoBetterRelease?
    @State private var showingTrailer = false
    @State private var openingPlayback: CargoPlaybackRequest?
    @State private var theaterSelection: CargoTheaterShareSelection?
    /// The screen whose remote this page shows. The page presents it, because the page is often a sheet.
    @State private var remoteScreen: CargoRemotePlayerState?
    /// File names of the episodes on the SSD, keyed by `CargoLibraryFiles.episodeKey`.
    @State private var episodeFileNames: [String: String] = [:]
    /// Format lines of the episodes (#531), keyed by `CargoLibraryFiles.episodeKey`.
    @State private var episodeFormatLines: [String: String] = [:]
    /// The format line of a movie file (#531).
    @State private var titleFormat: CargoMediaFormat?
    @State private var overviewExpanded = false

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

    /// Opens the Discover list of a company and closes the title page. Nil when the page cannot open one.
    private var companySelection: ((CargoIMDbLiteCompany) -> Void)? {
        guard let onCompanySelected else { return nil }
        let dismiss = dismiss
        return { company in
            onCompanySelected(company)
            dismiss()
        }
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

    private func fileHealthSection(findings: [CargoHealthFinding]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(findings.prefix(5))) { finding in
                Label("\(finding.line) \(finding.action.label).", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if findings.count > 5 {
                Text("\(findings.count - 5) more").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var iosDetailsSection: some View {
        let rows = iosDetailRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Details")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows, id: \.0) { label, value in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 92, alignment: .leading)
                            Text(value)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private var iosDetailRows: [(String, String)] {
        var rows: [(String, String)] = []
        if let originalTitle = presentation?.displayOriginalTitle,
           originalTitle.caseInsensitiveCompare(detail.title) != .orderedSame {
            rows.append(("Original Title", originalTitle))
        }
        if let tagline = presentation?.tagline {
            rows.append(("Tagline", CargoNeutralizer.shown(tagline)))
        }
        if let assessments = presentation?.assessments, !assessments.isEmpty {
            rows.append(("Tests", assessments.map { "\($0.kind.name): \($0.outcome.word)" }.joined(separator: " · ")))
        }
        if let advisory = presentation?.contentAdvisory {
            rows.append(("Parents Guide", advisory.items.map { "\($0.kind.shortName): \($0.severity.label)" }.joined(separator: " · ")))
        }
        if let awards = presentation?.awards, presentation?.majorAwards.isEmpty ?? true {
            rows.append(("Awards", awards))
        }
        if let fileName = resolvedLibraryItem.flatMap(CargoLibraryFiles.titleFileName(of:)) {
            rows.append(("File", fileName))
        }
        if let format = titleFormat, !format.badges.isEmpty {
            rows.append(("Format", format.badges.joined(separator: " · ")))
        }
        if let provenance = resolvedBookmarkHit.flatMap({ model.snapshot?.provenance(forKey: $0.id) }) {
            rows.append(("Source", provenance.line))
        }
        return rows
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
        let primary = resolvedLibraryItem
        let libraryIDs = Set(model.titleState(for: personalTitle)?.libraryItemIDs ?? [])
        var items = (model.snapshot?.library ?? []).filter {
            $0.kind == .show && $0.id != primary?.id && libraryIDs.contains($0.id)
        }
        if let primary, primary.kind == .show { items.insert(primary, at: 0) }
        guard !items.isEmpty else { return detail.episodes }
        var episodes: [CargoEpisodeKey: CargoTitleDetailEpisode] = [:]
        for item in items {
            for (season, numbers) in item.episodes {
                for number in numbers {
                    let key = CargoEpisodeKey(season: season, episode: number)
                    if episodes[key] == nil {
                        episodes[key] = CargoTitleDetailEpisode(libraryItemID: item.id, season: season, episode: number)
                    }
                }
            }
        }
        return episodes.keys.sorted().compactMap { episodes[$0] }
    }

    /// The rating chips. Before the title loads, only the TMDB score of the row is known.
    private var ratingChips: [CargoRating] {
        if let ratings = presentation?.ratings, !ratings.isEmpty { return ratings }
        let tmdb = enrichment?.tmdbRating ?? (detail.ratingSource == "TMDB" ? detail.rating : nil)
        return CargoTitleRatings.ratings(
            imdb: enrichment?.imdbRating, rottenTomatoes: nil, metacritic: nil, tmdb: tmdb, tmdbVotes: nil
        )
    }

    /// An owned Library title that Cargo can play skips availability.
    private var showsAvailability: Bool {
        if let state = model.titleState(for: personalTitle) {
            return CargoTitleAvailability.showsOnTitlePage(state: state)
        }
        return resolvedLibraryItem == nil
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
        if let hit = resolvedBookmarkHit { return hit.personalTitle }
        if let title = resolvedLibraryItem?.personalTitle { return title }
        if case .subscribeSeries(let imdbID, let tmdbID, let title, let year)? = seriesSubscriptionAction {
            return .init(mediaType: .tv, tmdbID: tmdbID, imdbID: imdbID, title: title, year: year)
        }
        return nil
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
        .task(id: episodeFilesTaskID) {
            // The file name of each episode on the SSD (#275). The resident sends file names, never paths.
            guard model.isConnected else { return }
            var names: [String: String] = [:]
            var formats: [String: String] = [:]
            for id in episodeFileItemIDs {
                guard let files = try? await model.libraryFiles(libraryItemID: id), !Task.isCancelled else { continue }
                names.merge(files.episodeFileNames) { current, _ in current }
                formats.merge(files.formatLines) { current, _ in current }
            }
            guard !Task.isCancelled else { return }
            episodeFileNames = names
            episodeFormatLines = formats
        }
        .task(id: movieFormatTaskID) {
            // The format of a movie file (#531), from the resident's file health probe. A video has none.
            guard model.isConnected, let item = resolvedLibraryItem, item.kind == .movie,
                  let files = try? await model.libraryFiles(libraryItemID: item.id), !Task.isCancelled else { return }
            titleFormat = files.titleFormat
            betterRelease = CargoBetterRelease(files: files)
        }
        .cargoPlayback($openingPlayback)
        .sheet(item: $theaterSelection) { CargoTheaterShareSheet(selection: $0) }
        .sheet(item: $remoteScreen) { screen in
            CargoRemoteSheet(initialScreenID: screen.screenID)
                .presentationDetents([.large])
        }
    }

    /// The Library series items whose episodes this page lists, primary first.
    private var episodeFileItemIDs: [String] {
        var seen = Set<String>()
        return libraryEpisodes.map(\.libraryItemID).filter { seen.insert($0).inserted }
    }

    private var movieFormatTaskID: String {
        let movieID = resolvedLibraryItem.flatMap { $0.kind == .movie ? $0.id : nil } ?? ""
        return "\(movieID)#\(model.isConnected)"
    }

    private var episodeFilesTaskID: String {
        "\(episodeFileItemIDs.joined(separator: "|"))#\(libraryEpisodes.count)#\(model.isConnected)"
    }

    private var detailContent: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let backdropURL = enrichment?.backdropURL, !backdropURL.isEmpty {
                        if trailerRequest != nil {
                            trailerArtworkButton { CargoBackdropImage(urlString: backdropURL) }
                        } else {
                            CargoBackdropImage(urlString: backdropURL)
                        }
                    } else if trailerRequest != nil {
                        trailerArtworkButton {
                            CargoPosterImage(urlString: enrichment?.posterURL ?? detail.posterURL)
                                .frame(width: 126)
                                .frame(maxWidth: .infinity)
                        }
                    } else if isLoadingDetails {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(.quaternary)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 190)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        CargoTitleHeading(
                            logoURL: enrichment?.logoURL,
                            title: enrichment?.title ?? detail.title,
                            maxWidth: 280,
                            maxHeight: 64
                        ) {
                            Text(CargoNeutralizer.shown(enrichment?.title ?? detail.title))
                                .font(.title2.weight(.bold))
                        }

                        if let factPills = presentation?.factPills, !factPills.isEmpty {
                            let isMovie = enrichment?.mediaType.caseInsensitiveCompare("tv") != .orderedSame
                            let ends = isMovie ? CargoTitleFacts.endsAt(minutes: enrichment?.runtimeMinutes) : nil
                            let facts = (ends.map { factPills + [$0] } ?? factPills).joined(separator: " · ")
                            HStack(spacing: 8) {
                                Text(facts)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                if let titleFormat {
                                    CargoFormatTagsView(format: titleFormat)
                                }
                            }
                        } else if isLoadingDetails {
                            HStack(spacing: 8) {
                                detailSkeleton(width: 56, height: 16)
                                detailSkeleton(width: 64, height: 16)
                                detailSkeleton(width: 47, height: 16)
                            }
                            .accessibilityHidden(true)
                        } else {
                            HStack(spacing: 8) {
                                Text(CargoNeutralizer.shown(detail.subtitle))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                if let titleFormat {
                                    CargoFormatTagsView(format: titleFormat)
                                }
                            }
                        }
                    }

                    if !ratingChips.isEmpty || presentation?.histogram != nil
                        || presentation?.assessments.isEmpty == false
                        || presentation?.majorAwards.isEmpty == false
                        || presentation?.contentAdvisory?.pillLabel != nil
                        || presentation?.postCreditsScene != nil {
                        CargoRatingChipsView(
                            ratings: ratingChips,
                            histogram: presentation?.histogram,
                            assessments: presentation?.assessments ?? [],
                            awards: presentation?.majorAwards ?? [],
                            contentAdvisory: presentation?.contentAdvisory,
                            postCreditsScene: presentation?.postCreditsScene
                        )
                    }

                    titleActions
                    if let item = resolvedLibraryItem,
                       let findings = model.snapshot?.fileHealth?.findings(forLibraryItem: item.id)
                           .filter({ $0.kind != .noSubtitles }),
                       !findings.isEmpty {
                        fileHealthSection(findings: findings)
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

                    ForEach(model.snapshot?.filmListMemberships(of: personalTitle) ?? []) { membership in
                        Label(membership.line, systemImage: "film.stack")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if let availability, showsAvailability {
                        CargoProviderChipsView(chips: availability.chips())
                    }

                    if let overview = enrichment?.overview ?? detail.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .lineLimit(overviewExpanded ? nil : 4)
                            .onTapGesture { overviewExpanded.toggle() }
                    } else if isLoadingDetails {
                        VStack(alignment: .leading, spacing: 8) {
                            detailSkeleton(height: 12)
                            detailSkeleton(height: 12)
                            detailSkeleton(width: 144, height: 12)
                        }
                        .accessibilityHidden(true)
                    }

                    if let heatmap = presentation?.episodeHeatmap {
                        CargoEpisodeHeatmapView(
                            heatmap: heatmap,
                            seasonYears: CargoIMDbLiteSeasonSummary.seasonYears(from: enrichment?.seasonSummaries)
                        )
                    }

                    let localEpisodes = libraryEpisodes
                    if !localEpisodes.isEmpty || enrichment?.seasonSummaries?.isEmpty == false || enrichment?.nextEpisodeToAir != nil {
                        CargoSeasonsEpisodesView(
                            tmdbID: enrichment?.tmdbID ?? resolvedLibraryItem?.metadata?.tmdbID ?? resolvedBookmarkHit?.tmdbID,
                            showTitle: detail.title,
                            seasons: enrichment?.seasonSummaries ?? [],
                            nextEpisode: enrichment?.nextEpisodeToAir,
                            libraryEpisodes: localEpisodes,
                            episodeFileNames: episodeFileNames,
                            episodeFormatLines: episodeFormatLines,
                            preferredSeason: resolvedLibraryItem.flatMap { model.snapshot?.nextUp(for: $0).episode?.season },
                            personalTitle: personalTitle,
                            isOpeningPlayback: openingPlayback != nil,
                            onPlay: { openingPlayback = $0 },
                            onAction: { action in
                                // Episode release search opens inside the title page, like Find Releases in the header,
                                // so sheets whose caller ignores `.searchReleases` (Library, Transfers, Diary) do not dismiss.
                                if case .searchReleases(let query) = action, model.isConnected {
                                    releaseSearchQuery = query
                                } else {
                                    performAction(action)
                                }
                            }
                        )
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

                    if availability == nil || !showsAvailability,
                       let presentation,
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

                    iosDetailsSection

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

                    CargoTitleSubpageRows(
                        imdbID: personalTitle?.ref?.imdbID ?? enrichment?.imdbID,
                        companies: enrichment?.productionCompanies ?? [],
                        onCompanySelected: companySelection
                    ) { hit in
                        CargoTitleDetailView(
                            detail: detail(for: hit),
                            embedsNavigationStack: false,
                            onCompanySelected: onCompanySelected,
                            onAction: onAction
                        )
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
                                                subtitle: CargoTitleLine.metadata(noun: hit.mediaType.noun, year: hit.year),
                                                posterURL: hit.posterURL,
                                                badge: hit.tmdbRating.flatMap {
                                                    $0 > 0 ? $0.formatted(.number.precision(.fractionLength(1))) : nil
                                                },
                                                marks: model.titleMarks(for: hit.personalTitle, inLibrary: hit.libraryItemID != nil)
                                            )
                                            .frame(width: 112)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu { recommendationMenu(hit) }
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
                    // After a send the page comes back, and its primary button shows the transfer.
                    CargoIMDbLiteChillSearchResultsView(
                        query: query, returnTitle: nil, betterThan: releaseSearchBetter,
                        onReturn: { releaseSearchQuery = nil; releaseSearchBetter = nil },
                        onSent: { releaseSearchQuery = nil; releaseSearchBetter = nil }
                    )
                }
                .cargoReleaseSendFailureHost()
                .navigationTitle(releaseSearchBetter == nil ? CargoTitleMenu.findReleases.title : CargoTitleMenu.findBetter.title)
            }
            .toolbar {
                if embedsNavigationStack {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
    }

    /// The state the action row reads: the served state, with the transfer stage and the Library item
    /// this page found. The page stays open from Get to Play, so the row follows the title live.
    private var pageState: CargoTitleState? {
        guard let personalTitle, let ref = personalTitle.ref, let snapshot = model.snapshot else { return nil }
        let hit = resolvedBookmarkHit
        var state = snapshot.pageState(
            for: ref, title: hit?.title ?? personalTitle.title, year: hit?.year ?? personalTitle.year,
            libraryItemID: resolvedLibraryItem?.id ?? hit?.libraryItemID
        )
        if state.libraryItemIDs.isEmpty, let id = resolvedLibraryItem?.id { state.libraryItemIDs = [id] }
        return state
    }

    /// The Library item that Play starts, and the movie or episode it starts.
    private var playTarget: (item: CargoRemoteLibraryItem, next: CargoNextUp)? {
        guard model.isConnected, let snapshot = model.snapshot else { return nil }
        let item = resolvedLibraryItem
            ?? pageState?.libraryItemIDs.first.flatMap { id in snapshot.library.first { $0.id == id } }
        guard let item else { return nil }
        let next = snapshot.nextUp(for: item)
        // A series with no episode on the SSD has nothing to play.
        guard item.kind != .show || next.episode != nil else { return nil }
        return (item, next)
    }

    /// Primary, Watch Status, More: the same row and order as on Mac and Apple TV (`CargoTitleMenu.pageRow`).
    @ViewBuilder
    private var titleActions: some View {
        let canFindReleases = model.isConnected || hasReleaseAction
        let state = pageState
        let target = playTarget
        let theaterItem = resolvedLibraryItem
        let hasLibraryTitle = resolvedLibraryItem != nil || state?.isInLibrary == true
        let watchlistHit = resolvedBookmarkHit ?? personalTitle?.watchlistHit
        let row = state.map { state -> CargoTitlePageRow in
            var supported: Set<CargoTitleAction> = [.play, .dismiss, .watched, .notInterested, .logAnotherWatch]
            if canFindReleases { supported.insert(.get) }
            if watchlistHit != nil { supported.insert(.watchlist) }
            let playTitle = target.map { $0.next.playTitle(isSeries: $0.item.kind == .show) }
            return CargoTitleMenu.pageRow(
                for: state, supported: supported, playTitle: playTitle, playingOn: model.playingScreen(for: state)
            )
        }
        let showGet = canFindReleases && !hasLibraryTitle
        // The More button shows only when its menu has an item.
        let showMore: Bool = state.map { state in
            let supported = CargoTitleMenuView.supported(
                handled: Set(pageHandlers(canFindReleases: canFindReleases).keys), hasWatchlistHit: watchlistHit != nil,
                canFollow: seriesSubscriptionAction != nil, showsRewatch: true, canShare: theaterItem != nil
            )
            return !CargoTitleMenu.pageRow(
                for: state, supported: supported,
                extensionActions: model.snapshot?.titleExtensionActions(for: state) ?? [],
                cleanup: model.snapshot?.libraryCleanup
            ).more.isEmpty
        } ?? (hasLibraryTitle && canFindReleases)

        if target != nil || showGet || row?.watchStatus != nil || showMore {
            HStack(spacing: 8) {
                if let screen = row?.playingOn, let primary = row?.primary {
                    Button { remoteScreen = screen } label: {
                        Label(primary.title, systemImage: primary.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .accessibilityHint("Opens the remote for \(screen.screenName)")
                } else if let target {
                    CargoPlayButton(
                        itemID: target.item.id, season: target.next.episode?.season, episode: target.next.episode?.episode,
                        style: .card, busy: openingPlayback != nil,
                        menuItem: row?.primary?.action == .play ? row?.primary : nil,
                        onLocal: { openingPlayback = $0 }
                    )
                } else if let primary = row?.primary, row?.isWorking == true {
                    // The release is on its way. The button names the stage until Play replaces it.
                    Label(primary.title, systemImage: primary.symbolName)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Play appears here when the title is in your Library")
                } else if showGet {
                    let get = row?.primary?.action == .get ? row?.primary ?? CargoTitleMenu.search : CargoTitleMenu.search
                    Button(action: findReleases) {
                        Label(get.title, systemImage: get.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .accessibilityHint("Finds releases for this title")
                }

                if let watchStatus = row?.watchStatus {
                    Menu {
                        CargoTitleMenuView(
                            title: personalTitle, hit: resolvedBookmarkHit,
                            showsRewatch: true, isWatchStatus: true, pageState: state
                        )
                    } label: {
                        Image(systemName: watchStatus.symbolName ?? "bookmark")
                            .frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .tint(.primary)
                    .accessibilityLabel(CargoTitleMenu.watchStatusTitle)
                }

                if showMore {
                    Menu {
                        CargoTitleMenuView(
                            title: personalTitle, hit: resolvedBookmarkHit,
                            handlers: pageHandlers(canFindReleases: canFindReleases),
                            follow: seriesSubscriptionAction,
                            theaterItem: theaterItem, onShare: { theaterSelection = $0 },
                            showsRewatch: true, isPage: true, pageState: state
                        )
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .tint(.primary)
                    .accessibilityLabel("More Title Actions")
                }
            }
        }
    }

    /// The page extras this page runs. `CargoTitleMenu.pageActions` decides when each one shows.
    private func pageHandlers(canFindReleases: Bool) -> [CargoTitleAction: () -> Void] {
        var handlers: [CargoTitleAction: () -> Void] = [:]
        if canFindReleases { handlers[.findReleases] = findReleases }
        if canFindReleases, model.isConnected, let betterRelease {
            handlers[.findBetter] = {
                releaseSearchBetter = betterRelease
                releaseSearchQuery = releaseQuery
            }
        }
        // The artwork button plays the trailer. No menu lists it.
        return handlers
    }

    /// Find Releases opens inside the page. After a send the page stays, and its primary button follows
    /// the title from the transfer to Play. Offline, the page hands the search to its caller.
    private func findReleases() {
        if !model.isConnected, let action = detail.action, hasReleaseAction {
            performAction(action)
        } else {
            releaseSearchBetter = nil
            releaseSearchQuery = releaseQuery
        }
    }

    private func recommendationMenu(_ hit: CargoIMDbLiteSearchHit) -> some View {
        let title = hit.personalTitle
        let libraryID = model.titleState(for: title)?.libraryItemIDs.first ?? hit.libraryItemID
        let libraryItem = model.snapshot?.library.first { $0.id == libraryID }
        return CargoTitleMenuView(
            title: title, hit: hit,
            handlers: [
                .get: { releaseSearchQuery = CargoReleaseRanking.query(title: hit.title, year: hit.year) }
            ],
            custom: libraryItem.map { item in
                [.play: AnyView(CargoPlayMenuItem(item: item, busy: openingPlayback != nil) { openingPlayback = $0 })]
            } ?? [:]
        )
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

    private func trailerArtworkButton<Artwork: View>(@ViewBuilder artwork: () -> Artwork) -> some View {
        Button {
            showingTrailer = true
        } label: {
            artwork()
                .overlay {
                    Label(CargoTrailerPlay.item.title, systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CargoTrailerPlay.accessibilityLabel)
    }

    private func capsuleChip(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1))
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
        let subtitle = CargoTitleLine.metadata(noun: hit.mediaType.noun, year: hit.year)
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

    private func performAction(_ action: CargoTitleDetailAction) {
        onAction(action)
        switch action {
        case .searchReleases:
            if dismissesAfterSearch { dismiss() }
        case .subscribeSeries:
            dismiss()
        }
    }
}

/// Mark Watched, or the Watched menu. It looks like the Play button beside
/// it: `.card` on the title page, `.row` on an episode row.
struct CargoWatchedControl: View {
    @Environment(CargoClientModel.self) private var model
    @State private var watchedFeedback = CargoHapticPulse()

    let title: CargoPersonalTitle
    let episode: CargoPersonalEpisode?
    var style: CargoPlayButton.Style = .card

    var body: some View {
        let watched = episode == nil
            ? model.isWatched(title)
            : model.snapshot?.personalCatalog.entry(for: title, episode: episode)?.isWatched == true
        Group {
            if watched {
                Menu {
                    Button("Mark Unwatched") { setWatched(false) }
                    // A whole series has no single watch to log again.
                    if episode != nil || title.mediaType == .movie {
                        CargoLogAnotherWatchButton(title: title, episode: episode)
                    }
                } label: {
                    label("Watched", systemImage: "checkmark.circle.fill")
                }
            } else {
                Button { setWatched(true) } label: {
                    label("Mark Watched", systemImage: "checkmark.circle")
                }
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(style == .card ? .roundedRectangle(radius: 12) : .automatic)
        .tint(.primary)
        .controlSize(style == .row ? .small : .regular)
        .disabled(!model.isConnected)
        .cargoHaptics(watchedFeedback)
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
                title: title, episode: episode, watched: watched, requestID: UUID()
            )))
            if model.actionError == nil,
               model.snapshot?.personalCatalog.entry(for: title, episode: episode)?.isWatched == watched {
                watchedFeedback.play(watched ? .on : .off)
            }
        }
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
