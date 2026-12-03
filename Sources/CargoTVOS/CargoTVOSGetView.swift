import CargoRemoteKit
import SwiftUI

/// What the release list searches for: a title, or one season of a series.
struct CargoTVOSReleaseRequest: Hashable {
    let query: String
}

/// The title page of a title that is not in the Library. The main button is
/// Get. It follows the title through Put.io and the copy to the SSD, and turns
/// into Play when the title reaches the Library.
struct CargoTVOSGetTitleView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let hit: CargoIMDbLiteSearchHit

    @State private var detail: CargoIMDbLiteTitle?
    @State private var releaseRequest: CargoTVOSReleaseRequest?
    @State private var showOverview = false
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case primary }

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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                hero
                    .frame(maxWidth: .infinity, minHeight: 700, alignment: .bottomLeading)
                if !seasonNumbers.isEmpty {
                    seasonsRow
                }
            }
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .background { backdrop }
        .defaultFocus($focus, .primary)
        .navigationDestination(item: $releaseRequest) { request in
            CargoTVOSReleaseListView(hit: hit, request: request)
        }
        .sheet(isPresented: $showOverview) { overviewSheet }
        .task(id: hit.id) {
            if let loaded = try? await model.titleDetail(key: hit.id), loaded.tmdbID == hit.tmdbID {
                detail = loaded
            }
        }
        .task(id: stage) { await model.followStage(of: hit) }
    }

    // MARK: Backdrop and hero

    private var backdrop: some View {
        ZStack {
            CargoTVOSTheme.background
            if let url = CargoTVOSTheme.imageURL(detail?.backdropURL, width: "w1280") {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill() }
                }
            } else if let poster = CargoTVOSTheme.imageURL(hit.posterURL, width: "w500") {
                AsyncImage(url: poster) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill().blur(radius: 60).opacity(0.5) }
                }
            }
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: CargoTVOSTheme.background.opacity(0.55), location: 0.35),
                    .init(color: CargoTVOSTheme.background, location: 0.75)
                ],
                startPoint: .top, endPoint: .bottom
            )
            LinearGradient(
                colors: [CargoTVOSTheme.background.opacity(0.85), .clear],
                startPoint: .leading, endPoint: .trailing
            )
        }
        .ignoresSafeArea()
    }

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 56) {
            CargoTVOSArtwork(
                url: CargoTVOSTheme.imageURL(hit.posterURL, width: "w500"),
                symbol: hit.mediaType == .movie ? "film" : "tv"
            )
            .frame(width: CargoTVOSTheme.posterWidth, height: CargoTVOSTheme.posterHeight)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 22) {
                Text(hit.title)
                    .font(.cargoHero)
                    .lineLimit(2)
                Text(metadataLine)
                    .font(.cargoMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let overview {
                    Button { showOverview = true } label: {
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
                if let provenance = model.snapshot?.provenance(forKey: hit.id) {
                    Text(provenance.line)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let cast = detail?.cast, !cast.isEmpty {
                    Text("With " + cast.prefix(5).map(\.name).joined(separator: ", "))
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                actions
                    .padding(.top, 10)
                if let line = stageLine {
                    Text(line)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var metadataLine: String {
        var parts: [String] = [hit.mediaType == .movie ? "Movie" : "Series"]
        if let year = hit.year { parts.append(String(year)) }
        if hit.mediaType == .movie {
            if let minutes = detail?.runtimeMinutes, minutes > 0 { parts.append(CargoTVOSFormat.runtime(minutes: minutes)) }
        } else if let seasons = detail?.seasons, seasons > 0 {
            parts.append(seasons == 1 ? "1 season" : "\(seasons) seasons")
        }
        if let certification = detail?.certification, !certification.isEmpty { parts.append(certification) }
        if let rating = detail?.tmdbRating ?? hit.tmdbRating, rating > 0 {
            parts.append("★ " + String(format: "%.1f", rating))
        }
        if let genres = detail?.genres, !genres.isEmpty { parts.append(genres.prefix(2).joined(separator: ", ")) }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 28) {
            primaryButton
                .focused($focus, equals: .primary)
            if case .ready(let id) = stage {
                NavigationLink(value: CargoTVOSTitleRoute(itemID: id)) {
                    Label("Open in Library", systemImage: "rectangle.stack")
                }
                .cargoSecondaryButtonStyle()
            }
            let saved = model.snapshot?.isBookmarked(hit) == true
            Button(saved ? "Remove from Watchlist" : "Add to Watchlist", systemImage: saved ? "bookmark.fill" : "bookmark") {
                Task { await model.setBookmark(hit, saved: !saved) }
            }
            .cargoSecondaryButtonStyle()
            .labelStyle(.iconOnly)
        }
        .focusSection()
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch stage {
        case .ready(let id):
            Button {
                if let item = model.libraryItem(id: id) { Task { await model.playNextUp(item) } }
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .cargoPrimaryButtonStyle()
        case .none, .failed:
            Button {
                releaseRequest = CargoTVOSReleaseRequest(query: CargoReleaseRanking.query(title: hit.title, year: hit.year))
            } label: {
                Label("Get", systemImage: "arrow.down.circle.fill")
            }
            .cargoPrimaryButtonStyle()
        case .unconfirmed, .sentToPutIO, .downloading, .copying, .needsReview:
            Button {
                Task { await model.refresh() }
            } label: {
                Label(stage.label ?? "Working", systemImage: stageSymbol)
            }
            .cargoPrimaryButtonStyle()
        }
    }

    private var stageSymbol: String {
        switch stage {
        case .needsReview: "exclamationmark.circle"
        case .copying: "externaldrive.fill"
        default: "arrow.down.circle"
        }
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
        case .sentToPutIO, .downloading, .copying:
            return "Play appears here when the title is in your Library."
        case .none, .ready:
            return nil
        }
    }

    // MARK: Seasons

    private var seasonsRow: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Get a Season").font(.cargoSection)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 28) {
                    ForEach(seasonNumbers, id: \.self) { season in
                        Button("Season \(season)", systemImage: "arrow.down.circle") {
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

    private var overviewSheet: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text(hit.title).font(.cargoSection)
            if let tagline = detail?.tagline, !tagline.isEmpty {
                Text(tagline).font(.cargoBody.italic()).foregroundStyle(.secondary)
            }
            if let overview { Text(overview).font(.cargoBody) }
        }
        .frame(maxWidth: 1200, alignment: .leading)
        .padding(60)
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
    @State private var error: String?
    @State private var sendingID: String?
    @State private var requestIDs: [String: UUID] = [:]
    @FocusState private var focusedID: String?

    private var servicesProblem: String? {
        guard let snapshot = model.snapshot else { return nil }
        let name = model.residentName ?? "your Mac"
        if !snapshot.chill.connected { return "Chill is not connected on \(name). Open Cargo there and check Settings." }
        if !snapshot.putIO.connected { return "Put.io is not connected on \(name). Open Cargo there and check Settings." }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                Text("Releases for \(request.query)").font(.cargoHero)
                if let servicesProblem {
                    Label(servicesProblem, systemImage: "exclamationmark.triangle").font(.cargoBody)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.cargoBody)
                }
                if let releases {
                    if releases.isEmpty, error == nil {
                        VStack(alignment: .leading, spacing: 20) {
                            Text("No releases found for \(request.query).").font(.cargoSection)
                            Text("Try again later, or ask Cargo on \(model.residentName ?? "your Mac") to search for it.")
                                .font(.cargoBody)
                                .foregroundStyle(.secondary)
                            Button("Search Again") { Task { await load() } }
                                .cargoSecondaryButtonStyle()
                        }
                    }
                    ForEach(releases) { release in
                        releaseButton(release)
                    }
                } else if error == nil {
                    ProgressView("Searching Chill…").frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    Button("Try Again") { Task { await load() } }
                        .cargoSecondaryButtonStyle()
                }
            }
            .padding(.horizontal, 80)
            .padding(.bottom, 60)
        }
        .scrollIndicators(.hidden)
        .cargoScreenBackground()
        .task(id: request) { await load() }
    }

    private func releaseButton(_ release: CargoRemoteSearchResult) -> some View {
        Button {
            Task { await send(release) }
        } label: {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(release.title).font(.cargoCardTitle).lineLimit(2)
                    Text(CargoReleaseRanking.summary(release))
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 24)
                if sendingID == release.id { ProgressView() }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.card)
        .focused($focusedID, equals: release.id)
        .disabled(sendingID != nil || release.link.isEmpty || servicesProblem != nil)
        .accessibilityHint("Sends this release to Put.io")
    }

    private func load() async {
        releases = nil
        error = nil
        do {
            let state = try await model.releaseSearch(query: request.query)
            guard !Task.isCancelled else { return }
            let ranked = CargoReleaseRanking.ranked(state.results, imdbID: hit.imdbID)
            releases = ranked
            focusedID = ranked.first?.id
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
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
            dismiss()
        } catch {
            self.error = "Cargo could not send this release. \(error.localizedDescription)"
            await model.refresh()
        }
    }
}
