import CargoRemoteKit
import SwiftUI

/// What the release list searches for: a title, or one season of a series.
struct CargoTVOSReleaseRequest: Hashable {
    let query: String
    /// Find Better Release: only releases that beat the movie file on disk.
    var better: CargoBetterRelease?
}

/// The title page of a title that is not in the Library. The main button is
/// Get. It follows the title through Put.io and the copy to the SSD. When the
/// title reaches the Library, `CargoTVOSTitleRoute` shows the Library page in
/// its place, with Play as the main button.
struct CargoTVOSGetTitleView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let hit: CargoIMDbLiteSearchHit

    @State private var detail: CargoIMDbLiteTitle?
    /// True when the details loaded or failed. Until then the page does not know if there is a backdrop.
    @State private var detailSettled = false
    @State private var availability: CargoTitleAvailability?
    @State private var releaseRequest: CargoTVOSReleaseRequest?
    /// True from a trailer start until its player closes, so focus can go back to the artwork.
    @State private var trailerStarted = false
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case primary, trailer }

    /// Plays the trailer through the resident. Nil when the title has no playable trailer.
    private var playTrailer: (() -> Void)? {
        guard let playID = model.trailerPlayID(detail) else { return nil }
        return {
            Task {
                trailerStarted = true
                await model.playTrailer(playID: playID)
                if model.playbackSession == nil { trailerStarted = false }
            }
        }
    }

    private var stage: CargoTitleStage { model.stage(for: hit) }
    private var overview: String? {
        let text = detail?.overview ?? hit.overview
        return text?.isEmpty == false ? text : nil
    }

    private var seasonNumbers: [Int] {
        guard hit.mediaType == .tv else { return [] }
        if let summaries = detail?.seasonSummaries, !summaries.isEmpty {
            return summaries.map(\.seasonNumber).filter { $0 > 0 }.sorted()
        }
        guard let count = detail?.seasons, count > 0 else { return [] }
        return Array(1...count)
    }

    private var seasonYears: [Int: String] {
        CargoIMDbLiteSeasonSummary.seasonYears(from: detail?.seasonSummaries)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                hero
                    .frame(maxWidth: .infinity, minHeight: 680, alignment: .bottomLeading)
                if !seasonNumbers.isEmpty {
                    seasonsRow
                }
                if let detail {
                    detailSections(detail)
                }
                CargoTVOSTitleSubpageRows(
                    imdbID: hit.personalTitle.ref?.imdbID ?? detail?.imdbID,
                    companies: detail?.productionCompanies ?? [],
                    kind: hit.mediaType == .tv ? .tv : .movie
                )
                if let recommendations = detail?.recommendations, !recommendations.isEmpty {
                    recommendationsRow(recommendations)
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
        .navigationDestination(item: $releaseRequest) { request in
            CargoTVOSReleaseListView(hit: hit, request: request)
        }
        .task(id: hit.id) {
            if let loaded = try? await model.titleDetail(key: hit.id), loaded.tmdbID == hit.tmdbID {
                detail = loaded
            }
            guard !Task.isCancelled else { return }
            detailSettled = true
        }
        .task(id: hit.id) {
            guard hit.mediaType == .movie || hit.mediaType == .tv else { return }
            availability = try? await model.availability(key: hit.id)
        }
        .task(id: stage) { await model.followStage(of: hit) }
    }

    // MARK: Backdrop and hero

    private var backdrop: some View {
        ZStack {
            CargoTVOSTheme.background
            if let url = CargoTVOSTheme.imageURL(detail?.backdropURL, width: "w1280") {
                CargoArtworkImage(url: url) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill() }
                }
            } else if let poster = CargoTVOSTheme.imageURL(hit.posterURL, width: "w185") {
                CargoArtworkImage(url: poster, maxPixelSize: 280) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill().blur(radius: 60).opacity(0.5).drawingGroup() }
                }
            }
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: CargoTVOSTheme.background.opacity(0.42), location: 0.44),
                    .init(color: CargoTVOSTheme.background, location: 0.84)
                ],
                startPoint: .top, endPoint: .bottom
            )
            LinearGradient(
                colors: [CargoTVOSTheme.background.opacity(0.76), .clear],
                startPoint: .leading, endPoint: .trailing
            )
        }
        .ignoresSafeArea()
    }

    private var hero: some View {
        // The poster stands in for a missing backdrop, so it waits until the details say there is none.
        let showsPoster = detailSettled && CargoTVOSTheme.imageURL(detail?.backdropURL, width: "w1280") == nil
        return HStack(alignment: .bottom, spacing: 56) {
            if showsPoster {
                CargoTVOSArtwork(
                    url: CargoTVOSTheme.imageURL(hit.posterURL, width: "w500"),
                    symbol: hit.mediaType == .movie ? "film" : "tv"
                )
                .frame(width: CargoTVOSTheme.posterWidth, height: CargoTVOSTheme.posterHeight)
            }

            VStack(alignment: .leading, spacing: 20) {
                CargoTitleHeading(
                    logoURL: detail?.logoURL,
                    title: hit.title,
                    maxWidth: 720,
                    maxHeight: 150,
                    onDarkBackground: true
                ) {
                    Text(CargoNeutralizer.shown(hit.title))
                        .font(.cargoHero)
                        .lineLimit(2)
                }
                Text(metadataLine)
                    .font(.cargoMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !ratings.isEmpty || detail?.enrichment?.isEmpty == false {
                    CargoRatingChipsView(
                        ratings: ratings,
                        histogram: detail?.enrichment?.histogram,
                        assessments: detail?.enrichment?.assessments ?? [],
                        awards: detail?.enrichment?.awards ?? [],
                        contentAdvisory: detail?.enrichment?.contentAdvisory,
                        postCreditsScene: detail?.enrichment?.postCreditsScene,
                        style: .tv
                    )
                }
                ForEach(model.snapshot?.filmListMemberships(of: hit.personalTitle) ?? []) { membership in
                    Label(membership.line, systemImage: "film.stack")
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                if let availability,
                   CargoTitleAvailability.showsOnTitlePage(state: model.snapshot?.titleState(for: hit.personalTitle)) {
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
                HStack(spacing: 20) {
                    actions
                    if let playTrailer {
                        let busy = model.trailerPlayID(detail).map { model.pendingPlaybackKey == $0 } ?? false
                        Button(action: playTrailer) {
                            Label("Trailer", systemImage: "play.rectangle")
                                .cargoBusyLabel(busy)
                        }
                        .cargoSecondaryButtonStyle()
                        .focused($focus, equals: .trailer)
                    }
                }
                .padding(.top, 8)
                if let line = stageLine {
                    Text(line)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 1020, alignment: .leading)

            Spacer(minLength: 20)

            if hit.mediaType == .tv, let heatmap = detail?.enrichment?.episodeHeatmap {
                CargoHeroEpisodeHeatmapView(heatmap: heatmap, seasonYears: seasonYears, style: .tv)
            }
        }
    }

    private var metadataLine: String {
        var parts: [String] = [hit.mediaType.noun]
        if let year = hit.year { parts.append(String(year)) }
        if hit.mediaType == .movie {
            if let minutes = detail?.runtimeMinutes, minutes > 0 {
                parts.append(CargoTitleFacts.runtime(minutes: minutes))
                if let ends = CargoTitleFacts.endsAt(minutes: minutes) { parts.append(ends) }
            }
        } else {
            if let seasons = detail?.seasons, seasons > 1 { parts.append("\(seasons) seasons") }
            if let status = CargoSeriesStatus(tmdbStatus: detail?.status) { parts.append(status.label) }
        }
        if let certification = detail?.certification, !certification.isEmpty { parts.append(certification) }
        if let language = detail?.originalLanguage, !language.isEmpty { parts.append(CargoTitleFacts.languageName(language)) }
        if let genres = detail?.genres, !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Actions

    private var actions: some View {
        return Group {
            CargoTVOSTitleActionRow(
                personal: hit.personalTitle,
                state: model.pageState(for: hit),
                watchlist: { saved in Task { await model.setOnWatchlist(hit, saved: saved) } },
                fallbackPrimary: CargoTitleMenu.search
            ) { item in
                primaryButton(item)
                    .focused($focus, equals: .primary)
            }
        }
    }

    /// What the button does follows the item `CargoTitleMenu.pageRow` names, so the label and the tap agree.
    @ViewBuilder
    private func primaryButton(_ primary: CargoTitleMenuItem) -> some View {
        let state = model.pageState(for: hit)
        Button {
            if primary.action == .play {
                var id = state?.libraryItemIDs.first
                if id == nil, case .ready(let readyID) = stage { id = readyID }
                if let id, let item = model.libraryItem(id: id) { Task { await model.playNextUp(item) } }
            } else if state?.stage.isInProgress ?? stage.isInProgress {
                Task { await model.refresh() }
            } else {
                releaseRequest = CargoTVOSReleaseRequest(query: CargoReleaseRanking.query(title: hit.title, year: hit.year))
            }
        } label: {
            Label(primary.title, systemImage: primary.symbolName)
        }
        .cargoPrimaryButtonStyle()
    }

    /// One line under the buttons that says what happens next.
    private var stageLine: String? {
        switch stage {
        case .failed(let message):
            return "The last try failed" + (message.map { ": \($0)" } ?? "") + ". Press Get to pick another release."
        case .needsReview:
            return "Cargo could not file this title alone. Open Cargo on \(model.residentName ?? "your Mac") and organize it from the Inbox."
        case .unconfirmed:
            return "Cargo did not get a confirmation. Check the Inbox on \(model.residentName ?? "your Mac") before you press Get again."
        case .sentToPutIO, .downloading, .copying, .externalJob:
            return "Play appears here when the title is in your Library."
        case .none, .ready:
            return nil
        }
    }

    // MARK: Ratings and details

    /// The rating chips. Before the title loads, only the TMDB score of the hit is known.
    private var ratings: [CargoRating] {
        if let detail {
            let loaded = CargoTitleRatings.ratings(for: detail)
            if !loaded.isEmpty { return loaded }
        }
        return CargoTitleRatings.ratings(
            imdb: nil, rottenTomatoes: nil, metacritic: nil, tmdb: hit.tmdbRating, tmdbVotes: nil
        )
    }

    private func seasonLabel(_ season: Int) -> String {
        var text = season == 0 ? "Specials" : "\(season)"
        if let summary = detail?.seasonSummaries?.first(where: { $0.seasonNumber == season }) {
            var parts: [String] = []
            if let year = summary.airYear { parts.append(year) }
            if summary.episodeCount > 0 { parts.append(summary.episodeCount == 1 ? "1 ep" : "\(summary.episodeCount) eps") }
            if !parts.isEmpty { text += " · " + parts.joined(separator: " · ") }
        }
        return text
    }

    /// Crew grouped by job, for example "Writer: A, B". Directors and
    /// creators show in the facts, so they are skipped here.
    private func crewFacts(_ detail: CargoIMDbLiteTitle) -> [CargoTitleFacts.Fact] {
        var order: [String] = []
        var names: [String: [String]] = [:]
        for member in detail.crew ?? [] {
            guard let role = member.role, !role.isEmpty else { continue }
            if role == "Director" || role == "Creator" { continue }
            if names[role] == nil { order.append(role) }
            if names[role, default: []].contains(member.name) == false { names[role, default: []].append(member.name) }
        }
        return order.prefix(6).map { CargoTitleFacts.Fact(label: $0, value: names[$0, default: []].prefix(3).joined(separator: ", ")) }
    }

    private func detailRows(for detail: CargoIMDbLiteTitle) -> [CargoTitleFacts.Fact] {
        var rows = CargoTitleFacts.facts(detail) + crewFacts(detail)
        if let next = CargoTitleFacts.episodeText(detail.nextEpisodeToAir) {
            rows.append(CargoTitleFacts.Fact(label: "Next episode", value: next))
        }
        if let last = CargoTitleFacts.episodeText(detail.lastEpisodeToAir) {
            rows.append(CargoTitleFacts.Fact(label: "Last episode", value: last))
        }
        if let tagline = detail.tagline, !tagline.isEmpty {
            rows.append(CargoTitleFacts.Fact(label: "Tagline", value: tagline))
        }
        if let assessments = detail.enrichment?.assessments, !assessments.isEmpty {
            let text = assessments.map { "\($0.kind.name): \($0.outcome.word)" }.joined(separator: " · ")
            rows.append(CargoTitleFacts.Fact(label: "Tests", value: text))
        }
        if let advisory = detail.enrichment?.contentAdvisory {
            let text = advisory.items.map { "\($0.kind.shortName): \($0.severity.label)" }.joined(separator: " · ")
            rows.append(CargoTitleFacts.Fact(label: "Parents Guide", value: text))
        }
        if let provenance = model.snapshot?.provenance(forKey: hit.id) {
            rows.append(CargoTitleFacts.Fact(label: "Source", value: provenance.line))
        }
        return rows
    }

    @ViewBuilder
    private func detailSections(_ detail: CargoIMDbLiteTitle) -> some View {
        if !detail.cast.isEmpty {
            castRow(detail.cast)
        }
        let rows = detailRows(for: detail)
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

    private func castRow(_ cast: [CargoIMDbLiteCastMember]) -> some View {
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

    private func providersRow(_ providers: [CargoIMDbLiteWatchProvider]) -> some View {
        let groups: [(String, String)] = [("stream", "Stream"), ("rent", "Rent"), ("buy", "Buy")]
        return VStack(alignment: .leading, spacing: 20) {
            Text("Where to Watch").font(.cargoSection)
            ForEach(groups, id: \.0) { key, label in
                let items = providers.filter { $0.category == key }
                if !items.isEmpty {
                    HStack(alignment: .center, spacing: 16) {
                        Text(label)
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                            .frame(width: 90, alignment: .leading)
                        ForEach(items.prefix(8)) { provider in
                            Button {} label: {
                                HStack(spacing: 8) {
                                    if let url = CargoTVOSTheme.imageURL(provider.logoURL, width: "w92") {
                                        CargoArtworkImage(url: url) { phase in
                                            if case .success(let image) = phase { image.resizable().scaledToFit() }
                                        }
                                        .frame(width: 36, height: 36)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                    Text(provider.name).font(.cargoMetadata)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.card)
                            .accessibilityLabel("\(provider.name), \(label)")
                        }
                    }
                }
            }
        }
        .focusSection()
    }

    private func recommendationsRow(_ hits: [CargoIMDbLiteSearchHit]) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("More Like This").font(.cargoSection)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                    ForEach(hits) { hit in
                        CargoTVOSHitPoster(hit: hit)
                    }
                }
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
    }

    // MARK: Seasons

    private var seasonsRow: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Get a Season").font(.cargoSection)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 28) {
                    ForEach(seasonNumbers, id: \.self) { season in
                        Button(seasonLabel(season), systemImage: "arrow.down.circle") {
                            releaseRequest = CargoTVOSReleaseRequest(
                                query: CargoReleaseRanking.query(title: hit.title, season: season)
                            )
                        }
                        .cargoSecondaryButtonStyle()
                    }
                }
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
        }
        .focusSection()
    }
}

// MARK: Release list

/// The releases for one title, best first. The first one has the focus. One
/// click sends the focused release to Put.io. Cargo never picks for you.
struct CargoTVOSReleaseListView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let hit: CargoIMDbLiteSearchHit
    let request: CargoTVOSReleaseRequest

    @State private var releases: [CargoRemoteSearchResult]?
    /// The number of releases Chill returned, before Cargo removed the ones that do not fit.
    @State private var found = 0
    @State private var error: String?
    @State private var sendingID: String?
    @State private var sentID: String?
    @State private var requestIDs: [String: UUID] = [:]
    @State private var releaseFilter = CargoReleaseFilter.all
    @State private var releaseSort = CargoReleaseSort.best
    @FocusState private var focusedID: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var servicesProblem: String? {
        guard let snapshot = model.snapshot else { return nil }
        let name = model.residentName ?? "your Mac"
        if !snapshot.chill.connected { return "Chill is not connected on \(name). Open Cargo there and check Settings." }
        if !snapshot.putIO.connected { return "Put.io is not connected on \(name). Open Cargo there and check Settings." }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if let servicesProblem {
                    Label(servicesProblem, systemImage: "exclamationmark.triangle").font(.cargoBody)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.cargoBody)
                }
                if let releases {
                    if releases.isEmpty, error == nil {
                        VStack(alignment: .leading, spacing: 20) {
                            let empty = CargoEmptyState.releases(query: request.query, found: found, better: request.better)
                            Text(empty.title).font(.cargoSection)
                            if let detail = empty.detail {
                                Text(detail)
                                    .font(.cargoBody)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Search Again") { Task { await load() } }
                                .cargoSecondaryButtonStyle()
                        }
                    } else if !releases.isEmpty {
                        filterRow(for: releases)
                        // The stacked rows at accessibility sizes have no columns.
                        if !typeSize.isAccessibilitySize {
                            CargoTVOSReleaseColumnHeader()
                                .padding(.horizontal, 24)
                        }
                    }
                    ForEach(shown(releases)) { release in
                        releaseButton(release)
                    }
                } else if error == nil {
                    CargoTVOSLoadingState(title: "Searching Chill…", holdsFocus: true)
                } else {
                    Button(CargoErrorCopy.retry) { Task { await load() } }
                        .cargoSecondaryButtonStyle()
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .cargoScreenBackground()
        .task(id: request) { await load() }
    }

    private func resolution(_ release: CargoRemoteSearchResult) -> String { release.releaseInfo?.resolution ?? "" }

    /// The filter, then the sort, over the ranked list. A resolution the list lacks falls back to All.
    private func shown(_ releases: [CargoRemoteSearchResult]) -> [CargoRemoteSearchResult] {
        let available = CargoReleaseFilter.available(in: releases, resolution: resolution)
        let active = available.contains(releaseFilter) ? releaseFilter : .all
        return releaseSort.ordered(
            active.filtered(releases, resolution: resolution),
            seeders: { $0.seeders }, size: { $0.size }, uploadedAt: { $0.uploadedAt }
        )
    }

    /// One pill per resolution in the list, and the sort menu.
    private func filterRow(for releases: [CargoRemoteSearchResult]) -> some View {
        let available = CargoReleaseFilter.available(in: releases, resolution: resolution)
        let active = available.contains(releaseFilter) ? releaseFilter : .all
        return HStack(spacing: 20) {
            if available.count > 1 {
                ForEach(available) { option in
                    Button {
                        releaseFilter = option
                    } label: {
                        if option == active {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                    .cargoSecondaryButtonStyle()
                    .accessibilityAddTraits(option == active ? .isSelected : [])
                }
            }
            Spacer()
            Menu {
                Picker("Sort by", selection: $releaseSort) {
                    ForEach(CargoReleaseSort.allCases) { option in Text(option.title).tag(option) }
                }
            } label: {
                Label("Sort: \(releaseSort.title)", systemImage: "arrow.up.arrow.down")
            }
        }
        .focusSection()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(request.better?.headline ?? "Releases for \(request.query)").font(.cargoHero)
        }
    }

    private func sendState(_ release: CargoRemoteSearchResult) -> CargoReleaseSendState {
        CargoReleaseSendState.state(
            releaseID: release.id, link: release.link, sendingID: sendingID, sentID: sentID,
            canSend: servicesProblem == nil
        )
    }

    private func releaseButton(_ release: CargoRemoteSearchResult) -> some View {
        let state = sendState(release)
        return Button {
            guard state == .ready else { return }
            Task { await send(release) }
        } label: {
            CargoTVOSReleaseRow(release: release, state: state)
        }
        .buttonStyle(.card)
        .focused($focusedID, equals: release.id)
        // Only a release that can never be sent is disabled. A row that waits or sends stays
        // enabled, so the focus stays on it while Cargo sends.
        .disabled(state == .unavailable)
        .accessibilityValue(state.accessibilityValue)
        .accessibilityHint(state == .ready ? "Sends this release to Put.io" : "")
    }

    private func load() async {
        releases = nil
        error = nil
        do {
            let state = try await model.releaseSearch(query: request.query)
            guard !Task.isCancelled else { return }
            found = state.results.count
            let ranked = CargoReleaseRanking.ranked(
                state.results, imdbID: hit.imdbID, hardwareProfile: model.snapshot?.hardwareQualityProfile
            )
            releases = request.better.map { $0.filter(ranked, profile: model.snapshot?.hardwareQualityProfile) } ?? ranked
            focusedID = releases?.first?.id
        } catch {
            guard !Task.isCancelled else { return }
            let reason = CargoErrorCopy.reason(error, residentName: model.residentName)
            self.error = "\(CargoErrorCopy.chillSearchFailed). \(reason)"
        }
    }

    private func send(_ release: CargoRemoteSearchResult) async {
        guard sendingID == nil else { return }
        let requestID = requestIDs[release.id] ?? UUID()
        requestIDs[release.id] = requestID
        sendingID = release.id
        error = nil
        defer { sendingID = nil }
        do {
            try await model.sendRelease(release, imdbID: hit.imdbID, requestID: requestID)
            sentID = release.id
            try? await Task.sleep(for: .milliseconds(600))
            dismiss()
        } catch {
            self.error = CargoReleaseSendState.failureMessage(error.localizedDescription)
            await model.refresh()
        }
    }
}

// MARK: Release row

/// Column widths shared by the header and every row, so the numbers line up.
private enum CargoTVOSReleaseColumns {
    static let seeders: CGFloat = 90
    static let peers: CGFloat = 90
    static let size: CGFloat = 130
    static let age: CGFloat = 80
    /// Room for the widest action capsule, "Unavailable".
    static let action: CGFloat = 240
    static let chips: CGFloat = 400
    static let spacing: CGFloat = 20
}

private struct CargoTVOSReleaseColumnHeader: View {
    var body: some View {
        HStack(spacing: CargoTVOSReleaseColumns.spacing) {
            Text("Release").frame(maxWidth: .infinity, alignment: .leading)
            Text("Details").frame(width: CargoTVOSReleaseColumns.chips, alignment: .leading)
            Text("Seeds").frame(width: CargoTVOSReleaseColumns.seeders, alignment: .trailing)
            Text("Peers").frame(width: CargoTVOSReleaseColumns.peers, alignment: .trailing)
            Text("Size").frame(width: CargoTVOSReleaseColumns.size, alignment: .trailing)
            Text("Age").frame(width: CargoTVOSReleaseColumns.age, alignment: .trailing)
            Color.clear.frame(width: CargoTVOSReleaseColumns.action, height: 1)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .textCase(.uppercase)
        .accessibilityHidden(true)
    }
}

private struct CargoTVOSReleaseRow: View {
    let release: CargoRemoteSearchResult
    /// The words and symbols come from `CargoReleaseSendState`, as on the iPhone.
    let state: CargoReleaseSendState
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            stackedRow
        } else {
            columnRow
        }
    }

    /// At accessibility text sizes the columns do not fit. The row stacks:
    /// the title, the chips, one line of numbers, then the action.
    private var stackedRow: some View {
        VStack(alignment: .leading, spacing: 14) {
            titleBlock
            CargoFlowLayout(spacing: 8) {
                ForEach(CargoReleaseDisplay.chips(release)) { chip in
                    CargoTVOSReleaseChip(chip: chip)
                }
            }
            Text(numbersLine)
                .font(.cargoMetadata)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // Its own line, so the large Get capsule never squeezes the numbers.
            action
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var numbersLine: String { CargoReleaseDisplay.numbersLine(release) }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(release.title)
                .font(.cargoCardTitle)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if !sourceLine.isEmpty {
                Text(sourceLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var columnRow: some View {
        HStack(spacing: CargoTVOSReleaseColumns.spacing) {
            titleBlock
                .frame(maxWidth: .infinity, alignment: .leading)

            CargoFlowLayout(spacing: 8) {
                ForEach(CargoReleaseDisplay.chips(release)) { chip in
                    CargoTVOSReleaseChip(chip: chip)
                }
            }
            .frame(width: CargoTVOSReleaseColumns.chips, alignment: .leading)

            number(String(release.seeders), width: CargoTVOSReleaseColumns.seeders, strong: true)
            number(release.peers > 0 ? String(release.peers) : nil, width: CargoTVOSReleaseColumns.peers)
            number(CargoReleaseDisplay.sizeText(release), width: CargoTVOSReleaseColumns.size)
            number(CargoReleaseDisplay.ageText(release.uploadedAt), width: CargoTVOSReleaseColumns.age)

            action.frame(width: CargoTVOSReleaseColumns.action, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sourceLine: String { CargoReleaseDisplay.sourceLine(release) }

    private func number(_ text: String?, width: CGFloat, strong: Bool = false) -> some View {
        Text(text ?? "")
            .font(strong ? .cargoCardTitle : .cargoMetadata)
            .monospacedDigit()
            .foregroundStyle(strong ? .primary : .secondary)
            .frame(width: width, alignment: .trailing)
    }

    /// The action capsule. Only Get uses the Cargo accent. Every other state is neutral and keeps
    /// its label at full contrast, also while the row is disabled.
    @ViewBuilder
    private var action: some View {
        switch state {
        case .ready:
            CargoTVOSReleaseAction(title: state.title, symbol: state.symbolName, style: .accent)
        case .sent:
            CargoTVOSReleaseAction(title: state.title, symbol: state.symbolName, style: .neutral, symbolColor: .green)
        case .waiting, .sending, .unavailable:
            CargoTVOSReleaseAction(title: state.title, symbol: state.symbolName, style: .neutral)
        }
    }
}

/// The action capsule at the end of a release row. It is a label: the whole row is the button.
/// The capsule is at least 66 points high, the height of a tvOS button.
private struct CargoTVOSReleaseAction: View {
    enum Style { case accent, neutral }

    let title: String
    let symbol: String?
    let style: Style
    var symbolColor: Color?
    @ScaledMetric(relativeTo: .body) private var minHeight: CGFloat = 66

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(symbolColor ?? foreground)
            } else {
                ProgressView()
                    .tint(foreground)
            }
            Text(title)
                .lineLimit(1)
                .fixedSize()
        }
        .font(.cargoCardTitle)
        .foregroundStyle(foreground)
        .padding(.horizontal, 28)
        .frame(minHeight: minHeight)
        .background(background, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private var foreground: Color { style == .accent ? CargoTVOSTheme.background : .primary }
    private var background: Color { style == .accent ? CargoTVOSTheme.accent : .white.opacity(0.16) }
}

private struct CargoTVOSReleaseChip: View {
    let chip: CargoReleaseDisplay.Chip

    var body: some View {
        Text(chip.text)
            .font(chip.kind == .plain ? .caption.weight(.medium) : .caption.weight(.bold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
    }

    /// The resolution pill is neutral: the Cargo accent belongs to Get alone.
    private var foreground: Color {
        switch chip.kind {
        case .resolution: .primary
        case .highlight: CargoTVOSTheme.background
        case .plain: .secondary
        }
    }

    private var background: Color {
        switch chip.kind {
        case .resolution: .white.opacity(0.24)
        case .highlight: .orange
        case .plain: .white.opacity(0.12)
        }
    }
}
