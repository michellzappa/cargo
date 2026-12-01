import CargoRemoteKit
import SwiftUI

struct CargoTVOSTitleDetailView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    @State private var selectedSeason: Int?
    @State private var loadedSeasons: [Int: CargoIMDbLiteSeason] = [:]
    @State private var loadingSeason: Int?
    @State private var loadError: String?

    private var seasonNumbers: [Int] {
        var numbers = Set(item.episodes.keys)
        if let counts = item.metadata?.episodeCounts { numbers.formUnion(counts.keys) }
        return numbers.filter { $0 > 0 }.sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 38) {
                HStack(alignment: .top, spacing: 42) {
                    CargoTVOSPosterView(url: item.metadata?.posterURL, fallback: item.kind == .movie ? "film" : "tv")
                        .frame(width: 290, height: 430)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .overlay(alignment: .topTrailing) {
                            CargoTVOSTitleMarks(item: item)
                        }

                    VStack(alignment: .leading, spacing: 18) {
                        Text(item.title)
                            .font(.largeTitle.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 14) {
                            Text(item.year.map(String.init) ?? "")
                            Text(item.kind == .movie ? "Movie" : "Series")
                            if item.kind == .show {
                                Text("\(item.seasonCount) seasons · \(item.episodeCount) episodes")
                            }
                            if let rating = item.metadata?.rating {
                                Label(String(format: "%.1f", rating), systemImage: "star.fill")
                                    .foregroundStyle(Color.cargoTVOSAccent)
                            }
                        }
                        .font(.title3)
                        .foregroundStyle(.secondary)

                        if let overview = item.metadata?.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .lineLimit(5)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: 850, alignment: .leading)
                        }

                        if item.kind == .movie {
                            moviePlaybackButton
                                .padding(.top, 8)
                        } else {
                            Text("Choose a season and episode")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 430, alignment: .leading)
                }

                if item.kind == .show {
                    seriesEpisodesSection
                }
            }
            .padding(.horizontal, 72)
            .padding(.vertical, 48)
        }
        .scrollIndicators(.hidden)
        .navigationTitle(item.title)
        .task(id: "\(item.id)-\(selectedSeason ?? 0)") {
            if selectedSeason == nil {
                selectedSeason = seasonNumbers.first(where: { !(item.episodes[$0] ?? []).isEmpty })
                    ?? seasonNumbers.first
            } else if let selectedSeason {
                await load(season: selectedSeason)
            }
        }
    }

    private var moviePlaybackButton: some View {
        let resumePosition = model.playbackPosition(itemID: item.id)
        return Button {
            Task { await model.startPlayback(itemID: item.id) }
        } label: {
            Label(
                resumePosition.map { "Resume at \(Self.timeLabel($0))" } ?? "Play Movie",
                systemImage: "play.fill"
            )
        }
        .buttonStyle(.borderedProminent)
    }

    @ViewBuilder
    private var seriesEpisodesSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Seasons & Episodes")
                .font(.title2.weight(.semibold))

            if seasonNumbers.isEmpty {
                Text("No season information is available for this show.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 18) {
                        ForEach(seasonNumbers, id: \.self) { season in
                            Button {
                                selectedSeason = season
                            } label: {
                                Text("Season \(season)")
                                    .font(.headline)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .background(
                                        selectedSeason == season ? Color.cargoTVOSAccent.opacity(0.20) : Color.white.opacity(0.07),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.card)
                        }
                    }
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)

                if let selectedSeason, let season = loadedSeasons[selectedSeason] {
                    Text(season.name)
                        .font(.title3.weight(.semibold))
                        .padding(.top, 6)
                    if season.episodes.isEmpty {
                        Text("No episodes are listed for this season.")
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(season.episodes) { episode in
                                episodeRow(episode)
                            }
                        }
                    }
                } else if loadingSeason != nil {
                    HStack(spacing: 14) {
                        ProgressView()
                        Text("Loading episodes…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 16)
                } else if let loadError {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(loadError)
                            .foregroundStyle(.red)
                        if let selectedSeason {
                            Button("Try Again") { Task { await load(season: selectedSeason, force: true) } }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private func episodeRow(_ episode: CargoIMDbLiteEpisode) -> some View {
        let available = episode.libraryItemID == item.id
            || (item.episodes[episode.seasonNumber] ?? []).contains(episode.episodeNumber)
        let resume = model.playbackPosition(
            itemID: item.id,
            season: episode.seasonNumber,
            episode: episode.episodeNumber
        )
        return Button {
            Task {
                await model.startPlayback(
                    itemID: item.id,
                    season: episode.seasonNumber,
                    episode: episode.episodeNumber
                )
            }
        } label: {
            HStack(spacing: 24) {
                AsyncImage(url: episode.stillURL.flatMap { URL(string: $0) }) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        ZStack {
                            Color.white.opacity(0.08)
                            Image(systemName: "tv.fill").foregroundStyle(.secondary)
                        }
                    case .empty:
                        Color.white.opacity(0.035)
                    @unknown default:
                        Color.white.opacity(0.035)
                    }
                }
                .frame(width: 220, height: 124)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 9) {
                    Text(String(format: "S%02d E%02d  ·  %@", episode.seasonNumber, episode.episodeNumber, episode.title))
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                    if let overview = episode.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Text(available ? (resume.map { "Resume at \(Self.timeLabel($0))" } ?? "Play Episode") : "Not in Library")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(available ? Color.cargoTVOSAccent : Color.secondary)
                }
                .frame(maxWidth: 800, alignment: .leading)
                Spacer(minLength: 0)
                if available {
                    Image(systemName: "play.fill")
                        .font(.title3)
                        .foregroundStyle(Color.cargoTVOSAccent)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .opacity(available ? 1 : 0.55)
        }
        .buttonStyle(.card)
        .disabled(!available)
    }

    private func load(season: Int, force: Bool = false) async {
        guard let tmdbID = item.metadata?.tmdbID, tmdbID > 0 else {
            loadError = "Season metadata is not available for this show."
            return
        }
        if !force, loadedSeasons[season] != nil { return }
        loadingSeason = season
        loadError = nil
        defer { if loadingSeason == season { loadingSeason = nil } }
        do {
            let result = try await model.imdbLiteSeason(tmdbID: tmdbID, season: season)
            guard !Task.isCancelled, result.seasonNumber == selectedSeason else { return }
            loadedSeasons[season] = result
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    private static func timeLabel(_ value: Double) -> String {
        let seconds = max(Int(value), 0)
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
            : String(format: "%d:%02d", minutes, seconds % 60)
    }
}
