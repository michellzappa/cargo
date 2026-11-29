import CargoRemoteKit
import SwiftUI
import UIKit

actor CargoPosterImageCache {
    static let shared = CargoPosterImageCache()

    private let memory = NSCache<NSURL, NSData>()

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
            guard let urlString,
                  let url = URL(string: urlString),
                  url.scheme == "https" || url.scheme == "http" else { return }
            guard let data = await CargoPosterImageCache.shared.data(for: url) else { return }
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
        bookmarkHit: CargoIMDbLiteSearchHit? = nil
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
    }
}

struct CargoTitleDetailView: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var enrichment: CargoIMDbLiteTitle?

    let detail: CargoTitleDetail
    var dismissesAfterSearch = true
    var embedsNavigationStack = true
    var onCompanySelected: ((CargoIMDbLiteCompany) -> Void)? = nil
    let onAction: (CargoTitleDetailAction) -> Void

    private var enrichmentTaskID: String {
        "\(detail.id)|\(detail.enrichmentKey ?? "")|\(model.isConnected)"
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
            guard model.isConnected, let key = detail.enrichmentKey else { return }
            guard let loaded = try? await model.imdbLiteTitle(key: key), !Task.isCancelled else { return }
            enrichment = loaded
        }
    }

    private var detailContent: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 16) {
                        CargoPosterImage(urlString: enrichment?.posterURL ?? detail.posterURL)
                            .frame(width: 128)

                        VStack(alignment: .leading, spacing: 8) {
                            Text(detail.title)
                                .font(.title2.weight(.bold))
                            Text(detail.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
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
                            if let metadataLine = detail.metadataLine, !metadataLine.isEmpty {
                                Text(metadataLine)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let overview = enrichment?.overview ?? detail.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }

                    if let genres = enrichment?.genres, !genres.isEmpty {
                        Text(genres.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    let mediaFacts = [
                        enrichment?.runtimeMinutes.map { "\($0) min" },
                        enrichment?.seasons.map { "\($0) season\($0 == 1 ? "" : "s")" }
                    ].compactMap { $0 }
                    if !mediaFacts.isEmpty {
                        Label(mediaFacts.joined(separator: " · "), systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let enrichment, !enrichment.cast.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Cast")
                                    .font(.headline)
                                Spacer()
                                NavigationLink("See All") {
                                    CargoIMDbLiteCastListView(title: detail.title, members: enrichment.cast)
                                }
                                .font(.subheadline)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 12) {
                                    ForEach(Array(enrichment.cast.prefix(8))) { member in
                                        castLink(member, width: 88)
                                    }
                                }
                            }
                        }
                    }

                    if !detail.episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Episodes")
                                .font(.headline)
                            ForEach(detail.episodes) { episode in
                                Button {
                                    onAction(.playLibraryEpisode(
                                        id: episode.libraryItemID,
                                        season: episode.season,
                                        episode: episode.episode
                                    ))
                                    dismiss()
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
                                onAction(action)
                                if case .searchReleases = action {
                                    if dismissesAfterSearch { dismiss() }
                                } else {
                                    dismiss()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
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

                    }

                    if let enrichment,
                       !enrichment.directorOrCreator.isEmpty || !(enrichment.directorOrCreatorCredits ?? []).isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Director / Creator")
                                .font(.headline)
                            if let credits = enrichment.directorOrCreatorCredits, !credits.isEmpty {
                                ForEach(credits) { member in
                                    castLink(member, width: 60)
                                }
                            } else {
                                Text(enrichment.directorOrCreator.joined(separator: ", "))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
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

                }
                .padding()
            }
            .navigationTitle(detail.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if embedsNavigationStack {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
    }

    @ViewBuilder
    private func castLink(_ member: CargoIMDbLiteCastMember, width: CGFloat) -> some View {
        if member.id > 0 {
            NavigationLink {
                CargoIMDbLitePersonView(id: member.id, name: member.name, profileURL: member.profileURL)
            } label: {
                CargoIMDbLitePersonPortrait(name: member.name, profileURL: member.profileURL, role: member.role, width: width)
            }
            .buttonStyle(.plain)
        } else {
            CargoIMDbLitePersonPortrait(name: member.name, profileURL: member.profileURL, role: member.role, width: width)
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
