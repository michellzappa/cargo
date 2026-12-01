import CargoRemoteKit
import SwiftUI
import UIKit

struct CargoEpisodeStillImage: View {
    let urlString: String?
    var cornerRadius: CGFloat = 8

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
                Image(systemName: "tv")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 112, height: 63)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: urlString) {
            image = nil
            guard let data = await CargoPosterImageCache.shared.data(for: urlString) else { return }
            guard !Task.isCancelled else { return }
            image = UIImage(data: data)
        }
    }
}

struct CargoSeasonsEpisodesView: View {
    @Environment(CargoClientModel.self) private var model

    let tmdbID: Int
    let showTitle: String
    let seasons: [CargoIMDbLiteSeasonSummary]
    let nextEpisode: CargoIMDbLiteEpisodeStub?
    let ownedEpisodesBySeason: [Int: Set<Int>]
    let libraryShow: CargoRemoteLibraryItem?
    let personalTitle: CargoPersonalTitle?
    let onPlay: (CargoPlaybackRequest) -> Void
    let onAction: (CargoTitleDetailAction) -> Void

    @State private var selectedSeasonNumber: Int
    @State private var loadedSeasons: [Int: CargoIMDbLiteSeason] = [:]
    @State private var loadingSeason: Int?
    @State private var loadError: String?
    @State private var retryTask: Task<Void, Never>?

    init(
        tmdbID: Int,
        showTitle: String,
        seasons: [CargoIMDbLiteSeasonSummary],
        nextEpisode: CargoIMDbLiteEpisodeStub?,
        ownedEpisodesBySeason: [Int: Set<Int>],
        libraryShow: CargoRemoteLibraryItem?,
        personalTitle: CargoPersonalTitle?,
        onPlay: @escaping (CargoPlaybackRequest) -> Void,
        onAction: @escaping (CargoTitleDetailAction) -> Void
    ) {
        let sortedSeasons = seasons.sorted { $0.seasonNumber < $1.seasonNumber }
        self.tmdbID = tmdbID
        self.showTitle = showTitle
        self.seasons = sortedSeasons
        self.nextEpisode = nextEpisode
        self.ownedEpisodesBySeason = ownedEpisodesBySeason
        self.libraryShow = libraryShow
        self.personalTitle = personalTitle
        self.onPlay = onPlay
        self.onAction = onAction
        self._selectedSeasonNumber = State(
            initialValue: Self.initialSeasonNumber(
                seasons: sortedSeasons,
                ownedEpisodesBySeason: ownedEpisodesBySeason
            )
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Seasons & Episodes")
                .font(.headline)

            if let nextEpisode {
                nextEpisodeBanner(nextEpisode)
            }

            seasonPickerPills

            seasonContent
        }
        .task(id: "\(tmdbID)-\(selectedSeasonNumber)-\(model.isConnected)") {
            retryTask?.cancel()
            retryTask = nil
            await performSeasonLoad(for: selectedSeasonNumber, force: false)
        }
        .onDisappear {
            retryTask?.cancel()
            retryTask = nil
        }
    }

    private func nextEpisodeBanner(_ episode: CargoIMDbLiteEpisodeStub) -> some View {
        let code = CargoTitlePresentation.formatEpisodeCode(
            season: episode.seasonNumber,
            episode: episode.episodeNumber
        )
        var parts = ["Next Episode", code]
        if let name = episode.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            parts.append(name)
        }
        if let airDate = episode.airDate?.trimmingCharacters(in: .whitespacesAndNewlines), !airDate.isEmpty {
            parts.append(airDate)
        }

        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "calendar.badge.clock")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.cargoAccent)

            Text(parts.joined(separator: " · "))
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
        )
    }

    private var seasonPickerPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(seasons) { summary in
                    let isSelected = summary.seasonNumber == selectedSeasonNumber
                    Button {
                        selectedSeasonNumber = summary.seasonNumber
                    } label: {
                        Text(pillTitle(for: summary))
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.cargoAccent : Color.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Color.cargoAccent.opacity(0.18) : Color.secondary.opacity(0.12),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        isSelected ? Color.cargoAccent.opacity(0.55) : Color.secondary.opacity(0.25),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var seasonContent: some View {
        if let season = loadedSeasons[selectedSeasonNumber] {
            if season.episodes.isEmpty {
                infoCard(message: "No episodes listed for Season \(selectedSeasonNumber).")
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(season.episodes) { episode in
                        CargoEpisodeRow(
                            showTitle: showTitle,
                            episode: episode,
                            isOwnedInLibrary: ownedEpisodesBySeason[episode.seasonNumber]?.contains(episode.episodeNumber) ?? false,
                            isConnected: model.isConnected,
                            localLibraryID: episode.libraryItemID ?? libraryItemID(for: episode),
                            personalTitle: personalTitle,
                            onPlay: onPlay,
                            onAction: onAction
                        )
                    }
                }
            }
        } else if loadingSeason == selectedSeasonNumber {
            HStack(spacing: 10) {
                ProgressView()
                Text("Loading Season \(selectedSeasonNumber)…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
        } else if let loadError {
            VStack(alignment: .leading, spacing: 10) {
                Label("Could not load Season \(selectedSeasonNumber)", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.red)

                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("Retry") {
                    let targetSeason = selectedSeasonNumber
                    retryTask?.cancel()
                    retryTask = Task {
                        await performSeasonLoad(for: targetSeason, force: true)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
            )
        }
    }

    private func infoCard(message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
            )
    }

    private func pillTitle(for summary: CargoIMDbLiteSeasonSummary) -> String {
        let base = "Season \(summary.seasonNumber)"
        guard let ownedEpisodes = ownedEpisodesBySeason[summary.seasonNumber], !ownedEpisodes.isEmpty else {
            return base
        }
        let owned: Int
        if summary.episodeCount > 0 {
            owned = ownedEpisodes.filter { (1...summary.episodeCount).contains($0) }.count
        } else {
            owned = ownedEpisodes.count
        }
        guard owned > 0 else { return base }
        if summary.episodeCount > 0 {
            return "\(base) (\(owned)/\(summary.episodeCount))"
        }
        return "\(base) (\(owned))"
    }

    private func libraryItemID(for episode: CargoIMDbLiteEpisode) -> String? {
        guard let libraryShow, libraryShow.kind == .show,
              libraryShow.episodes[episode.seasonNumber, default: []].contains(episode.episodeNumber) else { return nil }
        return libraryShow.id
    }

    private func performSeasonLoad(for targetSeason: Int, force: Bool) async {
        if !force, loadedSeasons[targetSeason] != nil {
            if selectedSeasonNumber == targetSeason {
                loadingSeason = nil
                loadError = nil
            }
            return
        }

        if selectedSeasonNumber == targetSeason {
            loadingSeason = targetSeason
            loadError = nil
        }

        do {
            let loaded = try await model.imdbLiteSeason(tmdbID: tmdbID, season: targetSeason)
            guard !Task.isCancelled, selectedSeasonNumber == targetSeason else { return }
            loadedSeasons[targetSeason] = loaded
            loadingSeason = nil
            loadError = nil
        } catch {
            guard !Task.isCancelled, selectedSeasonNumber == targetSeason else { return }
            loadingSeason = nil
            loadError = error.localizedDescription
        }
    }

    private static func initialSeasonNumber(
        seasons: [CargoIMDbLiteSeasonSummary],
        ownedEpisodesBySeason: [Int: Set<Int>]
    ) -> Int {
        guard !seasons.isEmpty else { return 1 }

        let seasonsWithOwned = seasons.filter { summary in
            let owned = ownedEpisodesBySeason[summary.seasonNumber] ?? []
            if summary.episodeCount > 0 {
                return owned.contains { (1...summary.episodeCount).contains($0) }
            }
            return !owned.isEmpty
        }

        let totalEpisodes = seasons.reduce(0) { $0 + max(0, $1.episodeCount) }
        let totalOwned = seasons.reduce(0) { sum, summary in
            let owned = ownedEpisodesBySeason[summary.seasonNumber] ?? []
            if summary.episodeCount > 0 {
                return sum + owned.filter { (1...summary.episodeCount).contains($0) }.count
            }
            return sum + owned.count
        }

        if totalOwned > 0,
           (totalEpisodes == 0 || totalOwned < totalEpisodes),
           let latestOwned = seasonsWithOwned.map(\.seasonNumber).max() {
            return latestOwned
        }

        return seasons.first(where: { $0.seasonNumber == 1 })?.seasonNumber
            ?? seasons.first?.seasonNumber
            ?? 1
    }
}

private struct CargoEpisodeRow: View {
    let showTitle: String
    let episode: CargoIMDbLiteEpisode
    let isOwnedInLibrary: Bool
    let isConnected: Bool
    let localLibraryID: String?
    let personalTitle: CargoPersonalTitle?
    let onPlay: (CargoPlaybackRequest) -> Void
    let onAction: (CargoTitleDetailAction) -> Void

    @State private var isOverviewExpanded = false

    private var episodeTitle: String {
        let number = String(
            format: "%02d",
            locale: Locale(identifier: "en_US_POSIX"),
            max(0, episode.episodeNumber)
        )
        return "E\(number) · \(episode.title)"
    }

    private var metadataLine: String {
        let airDate = episode.airDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyAirDate = (airDate?.isEmpty == false) ? airDate : nil
        let runtime = episode.runtimeMinutes.flatMap { $0 > 0 ? CargoTitlePresentation.formatRuntime($0) : nil }
        let rating = episode.tmdbRating.flatMap {
            $0 > 0 ? String(format: "TMDB %.1f", locale: Locale(identifier: "en_US_POSIX"), $0) : nil
        }
        return [nonEmptyAirDate, runtime, rating]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var trimmedOverview: String? {
        guard let text = episode.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private var statusBadge: (label: String, isAccent: Bool) {
        if episode.libraryItemID != nil || isOwnedInLibrary {
            return ("In Library", true)
        }
        if !episode.isAired {
            return ("Upcoming", false)
        }
        if episode.ledgerState == "skipped" {
            return ("Skipped", false)
        }
        return ("Missing", false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                CargoEpisodeStillImage(urlString: episode.stillURL)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(episodeTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        Spacer(minLength: 4)

                        statusBadgePill
                    }

                    if !metadataLine.isEmpty {
                        Text(metadataLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }

            if let overview = trimmedOverview {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isOverviewExpanded.toggle()
                    }
                } label: {
                    Text(overview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(isOverviewExpanded ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }

            if episode.isAired, let personalTitle {
                CargoWatchedControl(title: personalTitle, episode: .init(
                    season: episode.seasonNumber, episode: episode.episodeNumber, name: episode.title
                ))
                .controlSize(.small)
            }

            if let libraryID = localLibraryID {
                CargoEpisodePlaybackButtons(
                    itemID: libraryID,
                    season: episode.seasonNumber,
                    episode: episode.episodeNumber,
                    onPlay: onPlay
                )
                Button("Play in Infuse on Apple TV", systemImage: "play.fill") {
                    onAction(.playLibraryEpisode(
                        id: libraryID,
                        season: episode.seasonNumber,
                        episode: episode.episodeNumber
                    ))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if episode.isAired {
                let code = CargoTitlePresentation.formatEpisodeCode(
                    season: episode.seasonNumber,
                    episode: episode.episodeNumber
                )
                Button("Search Release", systemImage: "magnifyingglass") {
                    onAction(.searchReleases(query: "\(showTitle) \(code)"))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!isConnected)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }

    private var statusBadgePill: some View {
        let badge = statusBadge
        return Text(badge.label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(badge.isAccent ? Color.cargoAccent : Color.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                badge.isAccent ? Color.cargoAccent.opacity(0.16) : Color.secondary.opacity(0.12),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        badge.isAccent ? Color.cargoAccent.opacity(0.45) : Color.secondary.opacity(0.25),
                        lineWidth: 1
                    )
            )
    }
}
