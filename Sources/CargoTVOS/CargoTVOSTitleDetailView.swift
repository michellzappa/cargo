import CargoRemoteKit
import SwiftUI

/// The title page: full-bleed backdrop, title and actions at the bottom
/// left, then the seasons and a row of episode stills for a series.
///
/// Every episode is focusable, also an episode that is not in the Library,
/// so focus (and the scroll view) can reach each one. The season picker and
/// the episode row are separate focus sections.
struct CargoTVOSTitleDetailView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    @State private var selectedSeason: Int?
    @State private var loadedSeasons: [Int: CargoIMDbLiteSeason] = [:]
    @State private var loadingSeason: Int?
    @State private var failedSeasons: Set<Int> = []
    @State private var showOverview = false
    @State private var availability: CargoTitleAvailability?
    @State private var notInLibrary: CargoIMDbLiteEpisode?
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case primary }

    private var details: CargoIMDbLiteTitle? { model.details(for: item) }
    private var overview: String? {
        let text = details?.overview ?? item.metadata?.overview
        return text?.isEmpty == false ? text : nil
    }

    private var seasonNumbers: [Int] {
        var numbers = Set(item.episodes.keys)
        if let counts = item.metadata?.episodeCounts { numbers.formUnion(counts.keys) }
        return numbers.filter { $0 > 0 }.sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                hero
                    .frame(maxWidth: .infinity, minHeight: 700, alignment: .bottomLeading)
                if item.kind == .show {
                    seasonsSection
                }
            }
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .background { backdrop }
        .defaultFocus($focus, .primary)
        .task(id: item.id) {
            if selectedSeason == nil {
                selectedSeason = model.nextUp(for: item).episode?.season
                    ?? seasonNumbers.first(where: { !(item.episodes[$0] ?? []).isEmpty })
                    ?? seasonNumbers.first
            }
            await model.loadDetails(for: item)
            if let tmdbID = item.metadata?.tmdbID, let type = item.metadata?.mediaType, type == "movie" || type == "tv" {
                availability = try? await model.availability(key: "tmdb:\(type):\(tmdbID)")
            }
        }
        .task(id: selectedSeason) {
            if let selectedSeason { await load(season: selectedSeason) }
        }
        .sheet(isPresented: $showOverview) { overviewSheet }
        .alert(
            "Not in Your Library",
            isPresented: Binding(get: { notInLibrary != nil }, set: { if !$0 { notInLibrary = nil } })
        ) {
            Button("OK") { notInLibrary = nil }
        } message: {
            if let episode = notInLibrary {
                Text("\(CargoTVOSFormat.episode(season: episode.seasonNumber, episode: episode.episodeNumber)) is not on \(model.residentName ?? "your Mac"). Cargo can only play episodes that are in your Library.")
            }
        }
    }

    // MARK: Backdrop

    private var backdrop: some View {
        ZStack {
            CargoTVOSTheme.background
            if let url = CargoTVOSTheme.imageURL(details?.backdropURL, width: "w1280") {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    }
                }
            } else if let poster = item.posterImageURL {
                AsyncImage(url: poster) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill().blur(radius: 60).opacity(0.5)
                    }
                }
            }
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: CargoTVOSTheme.background.opacity(0.55), location: 0.35),
                    .init(color: CargoTVOSTheme.background, location: 0.75)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                colors: [CargoTVOSTheme.background.opacity(0.85), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .ignoresSafeArea()
    }

    // MARK: Hero

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 56) {
            CargoTVOSArtwork(url: item.posterImageURL, symbol: item.fallbackSymbol)
                .frame(width: CargoTVOSTheme.posterWidth, height: CargoTVOSTheme.posterHeight)
                .overlay(alignment: .topTrailing) { CargoTVOSTitleMarks(item: item) }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 22) {
                Text(item.title)
                    .font(.cargoHero)
                    .lineLimit(2)
                Text(metadataLine)
                    .font(.cargoMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let availability {
                    Text(availability.summary)
                        .font(.cargoMetadata)
                        .foregroundStyle(availability.isOnMyServices ? Color.green : Color.secondary)
                        .lineLimit(1)
                }
                if let overview {
                    Button {
                        showOverview = true
                    } label: {
                        Text(overview)
                            .font(.cargoBody)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: 1100, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the full description")
                }
                if let metadata = item.metadata,
                   let provenance = model.snapshot?.provenance(forKey: "tmdb:\(metadata.mediaType):\(metadata.tmdbID)") {
                    Text(provenance.line)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
<<<<<<< HEAD
                if let cleanup = model.cleanupLine(item) {
                    HStack(spacing: 28) {
                        Label(cleanup.text, systemImage: "clock.arrow.circlepath")
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                        if cleanup.canKeep, let personal = item.personalTitle {
                            Button("Keep", systemImage: "pin") {
                                Task { await model.setKeepForever(personal, true) }
                            }
                            .cargoSecondaryButtonStyle()
                        }
                    }
=======
                if let warning = model.snapshot?.fileHealth?.unreadableLine(forLibraryItem: item.id) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.cargoMetadata)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
>>>>>>> a361fda (Add file health checks (closes #104))
                }
                actions
                    .padding(.top, 10)
            }
        }
    }

    private var metadataLine: String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        if item.kind == .movie {
            if let minutes = details?.runtimeMinutes, minutes > 0 { parts.append(CargoTVOSFormat.runtime(minutes: minutes)) }
        } else {
            let seasons = max(item.metadata?.episodeCounts.count ?? 0, item.seasonCount)
            parts.append(seasons == 1 ? "1 season" : "\(seasons) seasons")
        }
        if let certification = details?.certification, !certification.isEmpty { parts.append(certification) }
        if let rating = details?.tmdbRating ?? item.metadata?.rating, rating > 0 {
            parts.append("★ " + String(format: "%.1f", rating))
        }
        if let genres = details?.genres, !genres.isEmpty { parts.append(genres.prefix(2).joined(separator: ", ")) }
        return parts.joined(separator: "  ·  ")
    }

    private var actions: some View {
        let next = model.nextUp(for: item)
        let key = CargoTVOSClientModel.playbackKey(itemID: item.id, episode: next.episode)
        let canPlay = item.kind == .movie || next.episode != nil
        return HStack(spacing: 28) {
            Button {
                Task { await model.play(item, episode: next.episode) }
            } label: {
                if model.pendingPlaybackKey == key {
                    ProgressView()
                } else {
                    Label(primaryLabel(next), systemImage: "play.fill")
                }
            }
            .cargoPrimaryButtonStyle()
            .focused($focus, equals: .primary)
            .disabled(!canPlay)

            if next.progress != nil {
                Button("Start Over", systemImage: "arrow.counterclockwise") {
                    Task { await model.play(item, episode: next.episode, startAt: 0) }
                }
                .cargoSecondaryButtonStyle()
            }

            // Who watches. One click switches it. The toggle pins the title to Together.
            CargoAudienceChip(audience: model.audience(for: item), names: model.audienceNames) { next in
                model.switchAudience(to: next, for: item)
            }
            .cargoSecondaryButtonStyle()
            if item.personalTitle != nil {
                let shared = model.isShared(item)
                Button(model.audienceNames.toggleTitle, systemImage: shared ? "person.2.fill" : "person.2") {
                    model.setShared(!shared, for: item)
                }
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)
            }

            if let action = model.watchlistAction(for: item) {
                Button(action.saved ? "Remove from Watchlist" : "Add to Watchlist",
                       systemImage: action.saved ? "bookmark.fill" : "bookmark") {
                    Task { await model.setOnWatchlist(item, saved: !action.saved) }
                }
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)
            }

            if item.personalTitle != nil {
                let watched = model.isWatched(item)
                Button(watched ? "Mark Unwatched" : "Mark Watched",
                       systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle") {
                    Task { await model.setWatched(item, watched: !watched) }
                }
                .cargoSecondaryButtonStyle()
                .labelStyle(.iconOnly)

                if !watched, let personal = item.personalTitle {
                    let notInterested = model.isNotInterested(item)
                    Button(notInterested ? "Undo Not Interested" : "Not Interested",
                           systemImage: notInterested ? "eye" : "eye.slash") {
                        Task { await model.setNotInterested(personal, !notInterested) }
                    }
                    .cargoSecondaryButtonStyle()
                    .labelStyle(.iconOnly)
                }
            }
        }
        .focusSection()
    }

    /// "Resume at 1:02:13", "Play", "Resume S2 E4 at 12:30", "Play S1 E1".
    private func primaryLabel(_ next: CargoNextUp) -> String {
        let base = CargoTVOSTitleActions.playLabel(next, kind: item.kind)
        guard let position = next.resumePosition else { return base }
        return "\(base) at \(CargoTVOSFormat.clock(position))"
    }

    private var overviewSheet: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text(item.title)
                .font(.cargoSection)
            if let tagline = details?.tagline, !tagline.isEmpty {
                Text(tagline)
                    .font(.cargoBody.italic())
                    .foregroundStyle(.secondary)
            }
            if let overview {
                Text(overview)
                    .font(.cargoBody)
            }
            if let cast = details?.cast, !cast.isEmpty {
                Text("With " + cast.prefix(5).map(\.name).joined(separator: ", "))
                    .font(.cargoMetadata)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 1200, alignment: .leading)
        .padding(60)
    }

    // MARK: Seasons and episodes

    @ViewBuilder
    private var seasonsSection: some View {
        if seasonNumbers.isEmpty {
            Text("Cargo has no season information for this show.")
                .font(.cargoBody)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 20) {
                    if seasonNumbers.count > 1 {
                        Picker("Season", selection: $selectedSeason) {
                            ForEach(seasonNumbers, id: \.self) { season in
                                Text(seasonNumbers.count > 7 ? "\(season)" : "Season \(season)")
                                    .tag(Optional(season))
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: min(CGFloat(seasonNumbers.count) * 220, 1760), alignment: .leading)
                    }
                    Text(seasonSummary)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                .focusSection()

                episodesRow
            }
        }
    }

    private var seasonSummary: String {
        guard let season = selectedSeason else { return "" }
        let owned = (item.episodes[season] ?? []).count
        let total = loadedSeasons[season]?.episodes.count ?? item.metadata?.episodeCounts[season] ?? owned
        var parts = ["Season \(season)"]
        parts.append(total == 1 ? "1 episode" : "\(total) episodes")
        parts.append("\(owned) in Library")
        if failedSeasons.contains(season) { parts.append("Episode details are not available") }
        return parts.joined(separator: " · ")
    }

    /// The loaded TMDB season, plus every SSD episode TMDB does not list.
    /// Without TMDB data the row lists the SSD episodes as "Episode N".
    private var episodes: [CargoIMDbLiteEpisode] {
        guard let season = selectedSeason else { return [] }
        var list = loadedSeasons[season]?.episodes ?? []
        let listed = Set(list.map(\.episodeNumber))
        for number in (item.episodes[season] ?? []).sorted() where !listed.contains(number) {
            list.append(CargoIMDbLiteEpisode(
                seasonNumber: season, episodeNumber: number, title: "Episode \(number)", isAired: true
            ))
        }
        return list.sorted { $0.episodeNumber < $1.episodeNumber }
    }

    @ViewBuilder
    private var episodesRow: some View {
        let isLoading = selectedSeason != nil && loadingSeason == selectedSeason
            && loadedSeasons[selectedSeason ?? 0] == nil
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                if isLoading, episodes.isEmpty {
                    ForEach(0..<4, id: \.self) { _ in
                        CargoTVOSArtwork(url: nil, symbol: "tv")
                            .frame(width: CargoTVOSTheme.stillSize.width, height: CargoTVOSTheme.stillSize.height)
                            .redacted(reason: .placeholder)
                    }
                } else {
                    ForEach(episodes) { episode in
                        episodeCard(episode)
                    }
                }
            }
        }
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .focusSection()
    }

    private func episodeCard(_ episode: CargoIMDbLiteEpisode) -> some View {
        let key = CargoEpisodeKey(season: episode.seasonNumber, episode: episode.episodeNumber)
        let available = (item.episodes[episode.seasonNumber] ?? []).contains(episode.episodeNumber)
        let progress = model.snapshot?.playbackProgress.first {
            $0.libraryItemID == item.id && $0.season == key.season && $0.episode == key.episode && $0.positionSeconds > 0
        }
        let watched = model.isWatched(item, episode: key)
        let pending = model.pendingPlaybackKey == CargoTVOSClientModel.playbackKey(itemID: item.id, episode: key)
        let detail: String = {
            if !available { return "Not in Library" }
            if let progress, let left = CargoTVOSFormat.remaining(progress) { return left }
            if let minutes = episode.runtimeMinutes, minutes > 0 { return CargoTVOSFormat.runtime(minutes: minutes) }
            return watched ? "Watched" : ""
        }()
        let play = {
            if available {
                Task { await model.play(item, episode: key) }
            } else {
                notInLibrary = episode
            }
        }
        return Button(action: play) {
            VStack(alignment: .leading, spacing: 14) {
                CargoTVOSArtwork(url: CargoTVOSTheme.imageURL(episode.stillURL, width: "w780"), symbol: "tv")
                    .frame(width: CargoTVOSTheme.stillSize.width, height: CargoTVOSTheme.stillSize.height)
                    .overlay(alignment: .bottom) {
                        if available { CargoTVOSProgressBar(fraction: CargoTVOSFormat.fraction(progress)) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if watched {
                            Image(systemName: CargoTitleMark.watched.symbolName)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .background(.black.opacity(0.72), in: Circle())
                                .padding(12)
                        }
                    }
                    .overlay { if pending { ProgressView() } }
                    .opacity(available ? 1 : 0.45)
                    .hoverEffect(.highlight)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(episode.episodeNumber). \(episode.title)")
                        .font(.cargoCardTitle)
                        .lineLimit(1)
                    Text(detail)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(width: CargoTVOSTheme.stillSize.width, alignment: .leading)
            }
        }
        .buttonStyle(.borderless)
        .onPlayPauseCommand { play() }
        .contextMenu {
            if available {
                Button(progress == nil ? "Play" : "Resume", systemImage: "play.fill") { play() }
                if progress != nil {
                    Button("Start Over", systemImage: "arrow.counterclockwise") {
                        Task { await model.play(item, episode: key, startAt: 0) }
                    }
                }
            }
            if item.personalTitle != nil {
                Button(watched ? "Mark Unwatched" : "Mark Watched",
                       systemImage: watched ? "arrow.uturn.backward.circle" : "checkmark.circle") {
                    Task { await model.setWatched(item, episode: key, watched: !watched) }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "Episode \(episode.episodeNumber), \(episode.title)"
                + (detail.isEmpty ? "" : ", \(detail)")
                + (watched && detail != "Watched" ? ", Watched" : "")
        )
    }

    private func load(season: Int) async {
        guard loadedSeasons[season] == nil, let tmdbID = item.metadata?.tmdbID, tmdbID > 0 else {
            if item.metadata?.tmdbID == nil { failedSeasons.insert(season) }
            return
        }
        loadingSeason = season
        defer { if loadingSeason == season { loadingSeason = nil } }
        do {
            let result = try await model.imdbLiteSeason(tmdbID: tmdbID, season: season)
            guard !Task.isCancelled else { return }
            loadedSeasons[season] = result
            failedSeasons.remove(season)
        } catch {
            guard !Task.isCancelled else { return }
            failedSeasons.insert(season)
        }
    }
}
