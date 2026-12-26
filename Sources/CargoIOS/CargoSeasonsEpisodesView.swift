import CargoRemoteKit
import SwiftUI
import UIKit

struct CargoEpisodeStillImage: View {
    let urlString: String?
    var cornerRadius: CGFloat = 8

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(.quaternary)

            CargoArtworkImage(url: urlString.flatMap(URL.init(string:))) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "tv")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(width: 112, height: 63)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

struct CargoSeasonsEpisodesView: View {
    @Environment(CargoClientModel.self) private var model

    let tmdbID: Int?
    let showTitle: String
    let seasons: [CargoIMDbLiteSeasonSummary]
    let nextEpisode: CargoIMDbLiteEpisodeStub?
    let libraryEpisodes: [CargoTitleDetailEpisode]
    /// File names of the episodes on the SSD, keyed by `CargoLibraryFiles.episodeKey`.
    var episodeFileNames: [String: String] = [:]
    /// Format lines of the episodes (#531), keyed by `CargoLibraryFiles.episodeKey`.
    var episodeFormatLines: [String: String] = [:]
    let preferredSeason: Int?
    let personalTitle: CargoPersonalTitle?
    let isOpeningPlayback: Bool
    let onPlay: (CargoPlaybackRequest) -> Void
    let onAction: (CargoTitleDetailAction) -> Void

    @State private var chosenSeason: Int?
    @State private var loadedSeasons: [Int: CargoIMDbLiteSeason] = [:]
    @State private var loadingSeason: Int?
    @State private var loadError: String?
    @State private var retryTask: Task<Void, Never>?

    private var seasonNumbers: [Int] {
        Set(seasons.map(\.seasonNumber)).union(libraryEpisodes.map(\.season)).sorted()
    }

    private var selectedSeasonNumber: Int? {
        if let chosenSeason, seasonNumbers.contains(chosenSeason) { return chosenSeason }
        if let preferredSeason, seasonNumbers.contains(preferredSeason) { return preferredSeason }
        let ownedSeasons = Set(libraryEpisodes.map(\.season))
        return ownedSeasons.filter { $0 > 0 }.min()
            ?? ownedSeasons.min()
            ?? seasonNumbers.first(where: { $0 > 0 })
            ?? seasonNumbers.first
    }

    private struct SeasonLoad: Equatable {
        let tmdbID: Int?
        let season: Int?
        let isConnected: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(seasonNumbers.count > 1 ? "Seasons & Episodes" : "Episodes")
                .font(.headline)

            if let nextEpisode {
                nextEpisodeBanner(nextEpisode)
            }

            if seasonNumbers.count > 1 {
                seasonPickerPills
            } else if let season = selectedSeasonNumber {
                let year = seasons.first(where: { $0.seasonNumber == season })?.airYear
                let ownership = episodeOwnership(for: season).map { "\($0) in Library" }
                let subtitle = [season == 0 ? "Specials" : nil, year, ownership].compactMap { $0 }.joined(separator: " · ")
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            seasonContent
        }
        .task(id: SeasonLoad(tmdbID: tmdbID, season: selectedSeasonNumber, isConnected: model.isConnected)) {
            retryTask?.cancel()
            retryTask = nil
            loadingSeason = nil
            loadError = nil
            if let selectedSeasonNumber, model.isConnected {
                await performSeasonLoad(for: selectedSeasonNumber, force: false)
            }
        }
        .onDisappear {
            retryTask?.cancel()
            retryTask = nil
        }
    }

    private func nextEpisodeBanner(_ episode: CargoIMDbLiteEpisodeStub) -> some View {
        let code = CargoEpisodeCode.text(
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
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasonNumbers, id: \.self) { season in
                        let isSelected = season == selectedSeasonNumber
                        Button {
                            chosenSeason = season
                        } label: {
                            Text(pillTitle(for: season, isSelected: isSelected))
                                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Color.cargoAccent : Color.secondary)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .background(
                                    isSelected ? Color.cargoAccent.opacity(0.18) : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(seasonName(season))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .id(season)
                    }
                }
            }
            .onChange(of: selectedSeasonNumber, initial: true) { _, season in
                if let season { reader.scrollTo(season, anchor: .center) }
            }
        }
    }

    @ViewBuilder
    private var seasonContent: some View {
        if let season = selectedSeasonNumber {
            let local = libraryEpisodes.filter { $0.season == season }
            let metadata = loadedSeasons[season].flatMap { $0.tmdbID == tmdbID ? $0 : nil }
            let episodes = CargoIMDbLiteEpisode.seasonEpisodes(
                season: season,
                metadata: metadata?.episodes ?? [],
                libraryNumbers: local.map(\.episode)
            )
            if !episodes.isEmpty {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(episodes) { episode in
                        let libraryID = local.first { $0.episode == episode.episodeNumber }?.libraryItemID
                            ?? episode.libraryItemID
                        let fileKey = CargoLibraryFiles.episodeKey(season: episode.seasonNumber, episode: episode.episodeNumber)
                        CargoEpisodeRow(
                            showTitle: showTitle,
                            episode: episode,
                            isConnected: model.isConnected,
                            localLibraryID: libraryID,
                            fileName: libraryID == nil ? nil : episodeFileNames[fileKey],
                            formatLine: libraryID == nil ? nil : episodeFormatLines[fileKey],
                            personalTitle: personalTitle,
                            isOpeningPlayback: isOpeningPlayback,
                            onPlay: onPlay,
                            onAction: onAction
                        )
                    }
                }
            } else if loadingSeason == season {
                ProgressView("Loading \(seasonName(season))…")
                    .padding(.vertical, 12)
            } else if let loadError {
                VStack(alignment: .leading, spacing: 10) {
                    Label(CargoErrorCopy.couldntLoad(seasonName(season)), systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.medium))
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(CargoErrorCopy.retry) {
                        retryTask?.cancel()
                        retryTask = Task { await performSeasonLoad(for: season, force: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!model.isConnected)
                }
                .padding(12)
            } else if metadata != nil {
                infoCard(message: CargoEmptyState.make(.seasonEpisodes, CargoEmptyContext(season: season)).title)
            } else if !model.isConnected {
                infoCard(message: "Connect to Cargo to load episode details.")
            }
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

    private func seasonName(_ season: Int) -> String {
        CargoEpisodeCode.seasonName(season)
    }

    private func pillTitle(for season: Int, isSelected: Bool) -> String {
        var title = season == 0 ? "Specials" : "\(season)"
        if isSelected, let year = seasons.first(where: { $0.seasonNumber == season })?.airYear {
            title += " · \(year)"
        }
        if let ownership = episodeOwnership(for: season) {
            return "\(title) (\(ownership))"
        }
        return title
    }

    private func episodeOwnership(for season: Int) -> String? {
        let owned = Set(libraryEpisodes.filter { $0.season == season }.map(\.episode)).count
        guard owned > 0 else { return nil }
        if let count = seasons.first(where: { $0.seasonNumber == season })?.episodeCount, count >= owned {
            return "\(owned)/\(count)"
        }
        return "\(owned)"
    }

    private func performSeasonLoad(for targetSeason: Int, force: Bool) async {
        guard let tmdbID, tmdbID > 0 else { return }
        if !force, loadedSeasons[targetSeason]?.tmdbID == tmdbID {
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
}

private struct CargoEpisodeRow: View {
    let showTitle: String
    let episode: CargoIMDbLiteEpisode
    let isConnected: Bool
    let localLibraryID: String?
    let fileName: String?
    let formatLine: String?
    let personalTitle: CargoPersonalTitle?
    let isOpeningPlayback: Bool
    let onPlay: (CargoPlaybackRequest) -> Void
    let onAction: (CargoTitleDetailAction) -> Void

    @State private var isOverviewExpanded = false

    private var episodeTitle: String {
        episode.title == "Episode \(episode.episodeNumber)"
            ? episode.title : "\(CargoEpisodeCode.episode(episode.episodeNumber)) · \(episode.title)"
    }

    private var metadataLine: String {
        let airDate = episode.airDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyAirDate = (airDate?.isEmpty == false) ? airDate : nil
        let runtime = episode.runtimeMinutes.flatMap { $0 > 0 ? CargoTitleFacts.runtime(minutes: $0) : nil }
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

    /// The episode status from the shared rule in CargoRemoteKit.
    private var statusBadge: CargoStatusLabel {
        CargoEpisodeStatus(episode: episode, isOwnedInLibrary: localLibraryID != nil).badge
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

                    if let fileName {
                        Text(CargoLibraryFiles.line(fileName))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    if let formatLine {
                        Text(formatLine)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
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
                ), style: .row)
            }

            if let libraryID = localLibraryID {
                CargoPlayButton(
                    itemID: libraryID,
                    season: episode.seasonNumber,
                    episode: episode.episodeNumber,
                    style: .row,
                    busy: isOpeningPlayback,
                    onLocal: onPlay
                )
            } else if episode.isAired {
                let code = CargoEpisodeCode.text(
                    season: episode.seasonNumber,
                    episode: episode.episodeNumber
                )
                Button(CargoTitleMenu.findReleases.title, systemImage: CargoTitleMenu.findReleases.symbolName) {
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
        let color = badge.tone.color
        return Text(badge.text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                color.opacity(badge.tone == .neutral ? 0.12 : 0.16),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        color.opacity(badge.tone == .neutral ? 0.25 : 0.45),
                        lineWidth: 1
                    )
            )
    }
}
