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

    /// True when the details loaded or failed. Until then the page does not know if there is a backdrop.
    @State private var detailsSettled = false
    @State private var chosenSeason: Int?
    @State private var loadedSeasons: [Int: CargoIMDbLiteSeason] = [:]
    @State private var loadingSeason: Int?
    @State private var seasonRetry = 0
    @State private var failedSeasons: Set<Int> = []
    @State private var availability: CargoTitleAvailability?
    @State private var notInLibrary: CargoIMDbLiteEpisode?
    @State private var releaseRequest: CargoTVOSReleaseRequest?
    /// True from a trailer start until its player closes, so focus can go back to the artwork.
    @State private var trailerStarted = false
    /// The files of this Library title (#275): the file names and their format lines (#531).
    @State private var libraryFiles: CargoLibraryFiles?
    @FocusState private var focus: Focus?
    @FocusState private var seasonFocus: Int?

    private enum Focus: Hashable { case primary, trailer }

    /// Plays the trailer through the resident. Nil when the title has no playable trailer.
    private var playTrailer: (() -> Void)? {
        guard let playID = model.trailerPlayID(details) else { return nil }
        return {
            Task {
                trailerStarted = true
                await model.playTrailer(playID: playID)
                if model.playbackSession == nil { trailerStarted = false }
            }
        }
    }

    /// The hit the release list needs. Nil when Cargo does not know the TMDB ID.
    private var releaseHit: CargoIMDbLiteSearchHit? { item.personalTitle?.watchlistHit }

    private func getRequest(season: Int, episode: Int? = nil) -> CargoTVOSReleaseRequest {
        CargoTVOSReleaseRequest(
            query: CargoReleaseRanking.query(title: item.title, season: season, episode: episode)
        )
    }

    private var details: CargoIMDbLiteTitle? { model.details(for: item) }

    /// The rating chips. Before the details load, only the TMDB score of the item is known.
    private var ratings: [CargoRating] {
        if let details {
            let loaded = CargoTitleRatings.ratings(for: details)
            if !loaded.isEmpty { return loaded }
        }
        return CargoTitleRatings.ratings(
            imdb: nil, rottenTomatoes: nil, metacritic: nil, tmdb: item.metadata?.rating, tmdbVotes: nil
        )
    }
    private var overview: String? {
        let text = details?.overview ?? item.metadata?.overview
        return text?.isEmpty == false ? text : nil
    }

    private var seasonNumbers: [Int] {
        var numbers = Set(item.episodes.keys)
        if let counts = item.metadata?.episodeCounts { numbers.formUnion(counts.keys) }
        numbers.formUnion(details?.seasonSummaries?.map(\.seasonNumber) ?? [])
        return numbers.sorted()
    }

    private var selectedSeason: Int? {
        if let chosenSeason, seasonNumbers.contains(chosenSeason) { return chosenSeason }
        if let next = model.nextUp(for: item).episode?.season, seasonNumbers.contains(next) { return next }
        let ownedSeasons = item.episodes.keys.filter { !(item.episodes[$0] ?? []).isEmpty }
        return ownedSeasons.filter { $0 > 0 }.min()
            ?? ownedSeasons.min()
            ?? seasonNumbers.first(where: { $0 > 0 })
            ?? seasonNumbers.first
    }

    private struct SeasonLoad: Equatable {
        let tmdbID: Int?
        let season: Int?
        let isConnected: Bool
        let retry: Int
    }

    private var seasonYears: [Int: String] {
        CargoIMDbLiteSeasonSummary.seasonYears(from: details?.seasonSummaries)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                hero
                    .frame(maxWidth: .infinity, minHeight: 680, alignment: .bottomLeading)
                if item.kind == .show {
                    seasonsSection
                }
                if let cast = details?.cast, !cast.isEmpty {
                    castSection(cast)
                }
                detailsSection
                CargoTVOSTitleSubpageRows(
                    imdbID: item.personalTitle?.ref?.imdbID ?? details?.imdbID,
                    companies: details?.productionCompanies ?? [],
                    kind: item.kind == .show ? .tv : .movie
                )
                if let recommendations = details?.recommendations, !recommendations.isEmpty {
                    CargoTVOSShelf(title: "More Like This", firstID: recommendations.first?.id) {
                        ForEach(recommendations) { rec in
                            CargoTVOSHitPoster(hit: rec)
                        }
                    }
                }
            }
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .background { backdrop }
        .defaultFocus($focus, .primary)
        .onChange(of: model.playbackSession == nil) { _, closed in
            // After the trailer, focus goes back to the artwork that started it.
            guard closed, trailerStarted else { return }
            trailerStarted = false
            focus = .trailer
        }
        .task(id: item.personalTitle?.key) {
            await model.loadDetails(for: item)
            guard !Task.isCancelled else { return }
            detailsSettled = true
        }
        .task(id: item.personalTitle?.key) {
            if let key = item.personalTitle?.key {
                availability = try? await model.availability(key: key)
            }
        }
        .task(id: "\(item.id)#\(item.episodeCount)#\(model.isConnected)") {
            // The file of a movie and of each episode on the SSD (#275), with its format (#531). The resident sends
            // file names, never paths. A video has no format.
            guard item.kind != .video, model.isConnected,
                  let files = try? await model.libraryFiles(libraryItemID: item.id), !Task.isCancelled else { return }
            libraryFiles = files
        }
        .task(id: SeasonLoad(
            tmdbID: item.metadata?.tmdbID,
            season: selectedSeason,
            isConnected: model.isConnected,
            retry: seasonRetry
        )) {
            if let selectedSeason, model.isConnected {
                await load(season: selectedSeason)
            }
        }
        .navigationDestination(item: $releaseRequest) { request in
            if let releaseHit { CargoTVOSReleaseListView(hit: releaseHit, request: request) }
        }
        .alert(
            "Not in Your Library",
            isPresented: Binding(get: { notInLibrary != nil }, set: { if !$0 { notInLibrary = nil } })
        ) {
            if let episode = notInLibrary, releaseHit != nil {
                Button("Search \(CargoEpisodeCode.text(season: episode.seasonNumber, episode: episode.episodeNumber))") {
                    releaseRequest = getRequest(season: episode.seasonNumber, episode: episode.episodeNumber)
                    notInLibrary = nil
                }
                Button("Search Season \(episode.seasonNumber)") {
                    releaseRequest = getRequest(season: episode.seasonNumber)
                    notInLibrary = nil
                }
                Button("Cancel", role: .cancel) { notInLibrary = nil }
            } else {
                Button("OK") { notInLibrary = nil }
            }
        } message: {
            if let episode = notInLibrary {
                Text("\(CargoEpisodeCode.text(season: episode.seasonNumber, episode: episode.episodeNumber)) is not on \(model.residentName ?? "your Mac"). Cargo plays only episodes that are in your Library.")
            }
        }
    }

    // MARK: Backdrop

    private var backdrop: some View {
        ZStack {
            CargoTVOSTheme.background
            if let url = CargoTVOSTheme.imageURL(details?.backdropURL, width: "w1280") {
                CargoArtworkImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    }
                }
            } else if let poster = CargoArtworkStore.tmdbURL(item.metadata?.posterURL, width: "w185") ?? item.posterImageURL {
                CargoArtworkImage(url: poster, maxPixelSize: 280) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill().blur(radius: 60).opacity(0.5).drawingGroup()
                    }
                }
            }
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: CargoTVOSTheme.background.opacity(0.42), location: 0.44),
                    .init(color: CargoTVOSTheme.background, location: 0.84)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                colors: [CargoTVOSTheme.background.opacity(0.76), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .ignoresSafeArea()
    }

    // MARK: Hero

    private var hero: some View {
        // The poster stands in for a missing backdrop, so it waits until the details say there is none.
        let showsPoster = detailsSettled && CargoTVOSTheme.imageURL(details?.backdropURL, width: "w1280") == nil
        return HStack(alignment: .bottom, spacing: 56) {
            if showsPoster {
                CargoTVOSArtwork(url: item.posterImageURL, symbol: item.fallbackSymbol)
                    .frame(width: CargoTVOSTheme.posterWidth, height: CargoTVOSTheme.posterHeight)
            }

            VStack(alignment: .leading, spacing: 20) {
                CargoTitleHeading(
                    logoURL: details?.logoURL,
                    title: item.title,
                    maxWidth: 720,
                    maxHeight: 150,
                    onDarkBackground: true
                ) {
                    Text(item.title)
                        .font(.cargoHero)
                        .lineLimit(2)
                }
                HStack(spacing: 18) {
                    Text(metadataLine)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if item.kind == .movie {
                        CargoFormatTagsView(format: libraryFiles?.titleFormat, style: .tv)
                    }
                }
                if !ratings.isEmpty || details?.enrichment?.isEmpty == false {
                    CargoRatingChipsView(
                        ratings: ratings,
                        histogram: details?.enrichment?.histogram,
                        assessments: details?.enrichment?.assessments ?? [],
                        awards: details?.enrichment?.awards ?? [],
                        contentAdvisory: details?.enrichment?.contentAdvisory,
                        postCreditsScene: details?.enrichment?.postCreditsScene,
                        style: .tv
                    )
                }
                ForEach(model.snapshot?.filmListMemberships(of: item.personalTitle) ?? []) { membership in
                    Label(membership.line, systemImage: "film.stack")
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                // An owned Library title that Cargo can play skips availability.
                if let availability, CargoTitleAvailability.showsOnTitlePage(state: model.titleState(for: item)) {
                    CargoProviderChipsView(chips: availability.chips(), style: .tv, opensLinks: false)
                }
                if let overview {
                    Text(overview)
                        .font(.cargoBody)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                        .frame(maxWidth: 880, alignment: .leading)
                }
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
                }
                if let warning = model.snapshot?.fileHealth?.unreadableLine(forLibraryItem: item.id) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.cargoMetadata)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                HStack(spacing: 20) {
                    actions
                    if let playTrailer {
                        let busy = model.trailerPlayID(details).map { model.pendingPlaybackKey == $0 } ?? false
                        Button(action: playTrailer) {
                            Label("Trailer", systemImage: "play.rectangle")
                                .cargoBusyLabel(busy)
                        }
                        .cargoSecondaryButtonStyle()
                        .focused($focus, equals: .trailer)
                    }
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: 1020, alignment: .leading)

            Spacer(minLength: 20)

            if item.kind == .show, let heatmap = details?.enrichment?.episodeHeatmap {
                CargoHeroEpisodeHeatmapView(heatmap: heatmap, seasonYears: seasonYears, style: .tv)
            }
        }
    }

    private var metadataLine: String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        if item.kind != .show {
            if let minutes = details?.runtimeMinutes, minutes > 0 {
                parts.append(CargoTitleFacts.runtime(minutes: minutes))
                let remaining = model.nextUp(for: item).progress.flatMap { prog -> Double? in
                    guard let duration = prog.durationSeconds, duration > prog.positionSeconds else { return nil }
                    return duration - prog.positionSeconds
                }
                if let ends = CargoTitleFacts.endsAt(minutes: minutes, remainingSeconds: remaining) {
                    parts.append(ends)
                }
            }
        } else {
            let seasons = seasonNumbers.filter { $0 > 0 }.count
            if seasons > 1 { parts.append("\(seasons) seasons") }
            if let status = model.titleState(for: item)?.series?.status ?? CargoSeriesStatus(tmdbStatus: details?.status) {
                parts.append(status.label)
            }
        }
        if let certification = details?.certification, !certification.isEmpty { parts.append(certification) }
        if let language = details?.originalLanguage, !language.isEmpty { parts.append(CargoTitleFacts.languageName(language)) }
        if let genres = details?.genres, !genres.isEmpty { parts.append(genres.prefix(2).joined(separator: ", ")) }
        return parts.joined(separator: "  ·  ")
    }

    /// The title is in the Library, so the row offers Play even before the served state lists the file.
    private var libraryState: CargoTitleState? {
        guard var state = model.titleState(for: item) else { return nil }
        if state.libraryItemIDs.isEmpty { state.libraryItemIDs = [item.id] }
        return state
    }

    private var actions: some View {
        let next = model.nextUp(for: item)
        // While another screen plays the title, the main button plays its episode here from its live point.
        let playing = libraryState.flatMap { model.playingScreen(for: $0) }
        let episode = playing.flatMap { screen in
            screen.season.flatMap { season in screen.episode.map { CargoEpisodeKey(season: season, episode: $0) } }
        } ?? next.episode
        let key = CargoTVOSClientModel.playbackKey(itemID: item.id, episode: episode)
        let canPlay = item.kind != .show || episode != nil
        // `CargoTitleMenu.pageRow` decides when the Watchlist button and menu item show.
        let watchlist: ((Bool) -> Void)? = item.personalTitle?.watchlistHit == nil ? nil : { saved in
            Task { await model.setOnWatchlist(item, saved: saved) }
        }
        let startOver: (() -> Void)? = next.progress == nil ? nil : {
            Task { await model.play(item, episode: next.episode, startAt: 0) }
        }
        // Find Better Release: a movie whose file the resident has measured, and a TMDB ID for the list.
        let findBetter: (() -> Void)? = {
            guard item.kind == .movie, releaseHit != nil, let better = CargoBetterRelease(files: libraryFiles) else { return nil }
            return {
                releaseRequest = CargoTVOSReleaseRequest(
                    query: CargoReleaseRanking.query(title: item.title, year: item.year), better: better
                )
            }
        }()
        return CargoTVOSTitleActionRow(
            personal: item.personalTitle,
            state: libraryState,
            watchlist: watchlist,
            playTitle: primaryLabel(next),
            playingOn: playing,
            fallbackPrimary: CargoTitleMenu.play,
            startOver: startOver,
            findBetter: findBetter,
            // The title hides in every list at once, so its page closes too.
            trash: (item: item, dismissesPage: true)
        ) { primary in
            Button {
                let startAt = playing.map { CargoHandoff.estimatedPosition(of: $0, at: Date()) }
                Task { await model.play(item, episode: episode, startAt: startAt) }
            } label: {
                Label(primary.title, systemImage: primary.symbolName)
                    .cargoBusyLabel(model.pendingPlaybackKey == key)
            }
            .cargoPrimaryButtonStyle()
            .focused($focus, equals: .primary)
            .disabled(!canPlay)
        }
    }

    /// "Resume at 1:02:13", "Play", "Resume S2 E4 at 12:30", "Play S1 E1".
    private func primaryLabel(_ next: CargoNextUp) -> String {
        let base = next.playTitle(isSeries: item.kind == .show)
        guard let position = next.resumePosition else { return base }
        return "\(base) at \(CargoTVOSFormat.clock(position))"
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
                        seasonPicker
                    }
                    HStack(spacing: 28) {
                        Text(seasonSummary)
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                        if let season = selectedSeason, (item.episodes[season] ?? []).isEmpty, releaseHit != nil {
                            Button("Search Season \(season)", systemImage: "magnifyingglass") {
                                releaseRequest = getRequest(season: season)
                            }
                            .cargoSecondaryButtonStyle()
                        }
                    }
                }
                .focusSection()

                episodesRow
                    .id(selectedSeason)
            }
        }
    }

    private func seasonName(_ season: Int) -> String {
        let base = CargoEpisodeCode.seasonName(season)
        if let year = seasonYears[season] {
            return "\(base) · \(year)"
        }
        return base
    }

    /// Text tabs, so the seasons do not look like actions. The season follows the focus, as on the
    /// tab bar: the episodes below change without a press.
    private var seasonPicker: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(seasonNumbers, id: \.self) { season in
                        let selected = season == selectedSeason
                        Button(CargoEpisodeCode.seasonName(season)) {
                            chosenSeason = season
                        }
                        .cargoTabButtonStyle(isSelected: selected)
                        .focused($seasonFocus, equals: season)
                        .accessibilityLabel(seasonName(season))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(season)
                    }
                }
                // The text of the first tab starts where the line below it starts.
                .padding(.leading, -CargoTVOSTheme.tabPadding)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .onChange(of: selectedSeason, initial: true) { _, season in
                if let season { reader.scrollTo(season, anchor: .center) }
            }
            .onChange(of: seasonFocus) { old, new in
                guard let new, new != selectedSeason else { return }
                if old == nil {
                    // The focus came from another row and took the nearest tab. That is not a choice.
                    seasonFocus = selectedSeason
                } else {
                    chosenSeason = new
                }
            }
        }
    }

    private var seasonSummary: String {
        guard let season = selectedSeason else { return "" }
        let owned = (item.episodes[season] ?? []).count
        let total = loadedSeasons[season]?.episodes.count
            ?? details?.seasonSummaries?.first { $0.seasonNumber == season }?.episodeCount
            ?? item.metadata?.episodeCounts[season]
        var parts: [String] = []
        if seasonNumbers.count > 1 || season == 0 {
            parts.append(seasonName(season))
        } else if let year = seasonYears[season] {
            parts.append(year)
        }
        if let total, total >= owned {
            parts.append(total == 1 ? "1 episode" : "\(total) episodes")
        }
        parts.append("\(owned) in Library")
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var episodesRow: some View {
        if let season = selectedSeason {
            let episodes = CargoIMDbLiteEpisode.seasonEpisodes(
                season: season,
                metadata: loadedSeasons[season]?.episodes ?? [],
                libraryNumbers: item.episodes[season] ?? []
            )
            if !episodes.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                        ForEach(episodes) { episode in
                            episodeCard(episode)
                        }
                    }
                }
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .focusSection()
            } else if loadingSeason == season {
                CargoTVOSLoadingState(title: "Loading episodes…")
            } else if failedSeasons.contains(season) {
                Button("Retry Episode Details", systemImage: "arrow.clockwise") {
                    seasonRetry += 1
                }
                .cargoSecondaryButtonStyle()
            } else if loadedSeasons[season] != nil {
                Text(CargoEmptyState.make(.seasonEpisodes, CargoEmptyContext(season: season)).title)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func episodeCard(_ episode: CargoIMDbLiteEpisode) -> some View {
        let key = CargoEpisodeKey(season: episode.seasonNumber, episode: episode.episodeNumber)
        let available = (item.episodes[episode.seasonNumber] ?? []).contains(episode.episodeNumber)
        let progress = model.snapshot?.playbackProgress.first {
            $0.libraryItemID == item.id && $0.season == key.season && $0.episode == key.episode && $0.positionSeconds > 0
        }
        let watched = model.isWatched(item, episode: key)
        let pending = model.pendingPlaybackKey == CargoTVOSClientModel.playbackKey(itemID: item.id, episode: key)
        let formatLine = available ? libraryFiles?.formatLine(season: key.season, episode: key.episode) : nil
        // The season line counts what the Library holds, so an episode names only what a press does.
        // The Watched icon on the still replaces a "Watched" line.
        let detail: String = {
            if !available { return "Not in Library" }
            var parts = [(progress == nil ? CargoTitleMenu.play : CargoTitleMenu.resume).title]
            if let progress, let left = CargoTVOSFormat.remaining(progress) {
                parts.append(left)
            } else if let minutes = episode.runtimeMinutes, minutes > 0 {
                parts.append(CargoTitleFacts.runtime(minutes: minutes))
            }
            return parts.joined(separator: " · ")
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
                    .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        if available { CargoTVOSProgressBar(fraction: CargoTVOSFormat.fraction(progress)) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if watched {
                            CargoTVOSMarkIcons(marks: [.watched])
                        }
                    }
                    .overlay {
                        if pending {
                            ProgressView()
                        } else {
                            CargoTVOSEpisodeGlyph(available: available)
                        }
                    }
                    .opacity(available ? 1 : 0.45)
                    .cargoFocusedArtwork()
                VStack(alignment: .leading, spacing: 4) {
                    Text(episode.title == "Episode \(episode.episodeNumber)" ? episode.title : "\(episode.episodeNumber). \(episode.title)")
                        .font(.cargoTileTitle)
                        .cargoTitleLines()
                    Text(detail)
                        .font(.cargoTileMeta)
                        .foregroundStyle(.secondary)
                        .cargoTitleLines()
                    if let formatLine {
                        Text(formatLine)
                            .font(.cargoTileMeta)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cargoColumnWidth(.still)
        }
        .buttonStyle(.borderless)
        .onPlayPauseCommand { play() }
        .contextMenu {
            if available {
                let main = progress == nil ? CargoTitleMenu.play : CargoTitleMenu.resume
                Button(main.title, systemImage: main.symbolName) { play() }
                if progress != nil {
                    Button(CargoTitleMenu.startOver.title, systemImage: CargoTitleMenu.startOver.symbolName) {
                        Task { await model.play(item, episode: key, startAt: 0) }
                    }
                }
            }
            if !available, releaseHit != nil {
                Button(
                    "Search \(CargoEpisodeCode.text(season: episode.seasonNumber, episode: episode.episodeNumber))",
                    systemImage: "arrow.down.circle"
                ) {
                    releaseRequest = getRequest(season: episode.seasonNumber, episode: episode.episodeNumber)
                }
                Button("Search Season \(episode.seasonNumber)", systemImage: "magnifyingglass") {
                    releaseRequest = getRequest(season: episode.seasonNumber)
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
                + (watched ? ", Watched" : "")
        )
    }

    private func load(season: Int) async {
        guard let tmdbID = item.metadata?.tmdbID, tmdbID > 0,
              loadedSeasons[season]?.tmdbID != tmdbID else { return }
        failedSeasons.remove(season)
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

    // MARK: Cast and Details

    private func castSection(_ cast: [CargoIMDbLiteCastMember]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Cast").font(.cargoSection)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 32) {
                    ForEach(cast.prefix(20)) { member in
                        Button {} label: {
                            VStack(spacing: 8) {
                                CargoTVOSArtwork(url: CargoTVOSTheme.imageURL(member.profileURL, width: "w185"), symbol: "person.fill")
                                    .frame(width: 130, height: 130)
                                    .clipShape(Circle())
                                    .cargoFocusedCircle()
                                Text(member.name).font(.caption.weight(.semibold)).lineLimit(1)
                                if let role = member.role, !role.isEmpty {
                                    Text(role).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .frame(width: 160)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.vertical, 12)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
    }

    @ViewBuilder
    private var detailsSection: some View {
        let rows = detailFacts
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 24) {
                Text("Details").font(.cargoSection)
                Button {} label: {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 60, alignment: .topLeading),
                                  GridItem(.flexible(), spacing: 60, alignment: .topLeading)],
                        alignment: .leading, spacing: 18
                    ) {
                        ForEach(rows) { row in
                            HStack(alignment: .firstTextBaseline, spacing: 16) {
                                Text(row.label)
                                    .font(.cargoMetadata)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 190, alignment: .leading)
                                Text(row.value)
                                    .font(.cargoMetadata)
                                    .lineLimit(3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(28)
                }
                .cargoFocusTileButtonStyle()
                .accessibilityElement(children: .combine)
            }
            .focusSection()
        }
    }

    private var detailFacts: [CargoTitleFacts.Fact] {
        var rows: [CargoTitleFacts.Fact] = []
        if let details {
            rows.append(contentsOf: CargoTitleFacts.facts(details))
            if let tagline = details.tagline, !tagline.isEmpty {
                rows.append(CargoTitleFacts.Fact(label: "Tagline", value: tagline))
            }
            if let assessments = details.enrichment?.assessments, !assessments.isEmpty {
                let text = assessments.map { "\($0.kind.name): \($0.outcome.word)" }.joined(separator: " · ")
                rows.append(CargoTitleFacts.Fact(label: "Tests", value: text))
            }
            if let advisory = details.enrichment?.contentAdvisory {
                let text = advisory.items.map { "\($0.kind.shortName): \($0.severity.label)" }.joined(separator: " · ")
                rows.append(CargoTitleFacts.Fact(label: "Parents Guide", value: text))
            }
        }
        if let fileName = CargoLibraryFiles.titleFileName(of: item) {
            rows.append(CargoTitleFacts.Fact(label: "File", value: fileName))
        }
        if let format = libraryFiles?.titleFormat, !format.badges.isEmpty {
            rows.append(CargoTitleFacts.Fact(label: "Format", value: format.badges.joined(separator: " · ")))
        }
        if let metadata = item.metadata,
           let provenance = model.snapshot?.provenance(forKey: "tmdb:\(metadata.mediaType):\(metadata.tmdbID)") {
            rows.append(CargoTitleFacts.Fact(label: "Source", value: provenance.line))
        }
        return rows
    }
}

/// The glyph in the middle of an episode still: Play for an episode in the Library, a download
/// arrow for a missing one. The missing state also dims the still and says "Not in Library".
private struct CargoTVOSEpisodeGlyph: View {
    let available: Bool
    @ScaledMetric(relativeTo: .title3) private var side: CGFloat = 64

    var body: some View {
        Image(systemName: available ? "play.fill" : "arrow.down")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(.black.opacity(available ? 0.55 : 0.72), in: Circle())
            .accessibilityHidden(true)
    }
}

/// A horizontal row of circular actor portraits and names for the Apple TV title hero.
struct CargoTVOSCastStrip: View {
    let members: [CargoIMDbLiteCastMember]

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            ForEach(members) { member in
                VStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(Color.secondary.opacity(0.22))
                        Text(initials(for: member.name))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if let raw = member.profileURL,
                           let url = CargoTVOSTheme.imageURL(raw, width: "w185") ?? URL(string: raw) {
                            CargoArtworkImage(url: url) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().scaledToFill()
                                }
                            }
                        }
                    }
                    .frame(width: 76, height: 76)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))

                    Text(member.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(width: 96)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(member.role.map { "\(member.name) as \($0)" } ?? member.name)
            }
        }
    }

    private func initials(for name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        return parts.compactMap(\.first).map(String.init).joined().uppercased()
    }
}
