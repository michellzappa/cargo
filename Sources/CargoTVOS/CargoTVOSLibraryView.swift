import CargoRemoteKit
import SwiftUI

struct CargoTVOSLibraryView: View {
    @Environment(CargoTVOSClientModel.self) private var model
    @State private var searchText = ""
    @State private var openedTitleID: String?

    private let columns = [GridItem(.adaptive(minimum: 205, maximum: 255), spacing: 34)]

    private var filteredItems: [CargoRemoteLibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.libraryItems }
        return model.libraryItems.filter { item in
            item.title.localizedCaseInsensitiveContains(query)
                || item.year.map { String($0).contains(query) } == true
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 48) {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text("Library")
                            .font(.largeTitle.weight(.bold))
                        Text("\(model.libraryItems.count) titles")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            Task { await model.refresh() }
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                    }

                    if searchText.isEmpty, !model.continueWatching.isEmpty {
                        VStack(alignment: .leading, spacing: 22) {
                            Text("Continue Watching")
                                .font(.title2.weight(.semibold))
                            ScrollView(.horizontal) {
                                HStack(alignment: .top, spacing: 26) {
                                    ForEach(model.continueWatching) { entry in
                                        CargoTVOSContinueCard(entry: entry)
                                    }
                                }
                                .padding(.vertical, 8)
                                .padding(.horizontal, 4)
                            }
                            .scrollIndicators(.hidden)
                        }
                    }

                    VStack(alignment: .leading, spacing: 22) {
                        Text(searchText.isEmpty ? "All Titles" : "Search Results")
                            .font(.title2.weight(.semibold))

                        if filteredItems.isEmpty {
                            ContentUnavailableView(
                                searchText.isEmpty ? "Library Is Empty" : "No Matching Titles",
                                systemImage: searchText.isEmpty ? "rectangle.stack" : "magnifyingglass",
                                description: Text(searchText.isEmpty
                                    ? "Add movies and shows to the Cargo Library on your resident Mac."
                                    : "Try another title or year.")
                            )
                            .frame(maxWidth: .infinity, minHeight: 260)
                        } else {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 44) {
                                ForEach(filteredItems) { item in
                                    NavigationLink {
                                        CargoTVOSTitleDetailView(item: item)
                                    } label: {
                                        CargoTVOSTitleCard(item: item)
                                    }
                                    .buttonStyle(.card)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 66)
                .padding(.vertical, 44)
            }
            .scrollIndicators(.hidden)
            .searchable(text: $searchText, prompt: "Search movies and shows")
            .navigationTitle("Cargo")
            .navigationDestination(item: $openedTitleID) { id in
                if let item = model.libraryItems.first(where: { $0.id == id }) {
                    CargoTVOSTitleDetailView(item: item)
                }
            }
            .onChange(of: model.pendingTitleID, initial: true) { _, id in
                guard let id else { return }
                model.pendingTitleID = nil
                openedTitleID = id
            }
        }
    }
}

private struct CargoTVOSTitleCard: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            CargoTVOSPosterView(url: item.metadata?.posterURL, fallback: item.kind == .movie ? "film" : "tv")
                .frame(width: 220, height: 325)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .topTrailing) {
                    CargoTVOSTitleMarks(item: item)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(item.kind == .movie ? "MOVIE" : "SERIES")
                        .font(.caption2.weight(.bold))
                        .tracking(1.2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.black.opacity(0.7), in: Capsule())
                        .padding(14)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.headline.weight(.semibold))
                    .lineLimit(1)
                if let year = item.year {
                    Text(String(year))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 220, alignment: .leading)
        }
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

private struct CargoTVOSContinueCard: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let entry: CargoTVOSContinueWatchingItem

    private var detail: String {
        var parts: [String] = []
        if let season = entry.season, let episode = entry.episode {
            parts.append(String(format: "S%02d E%02d", season, episode))
        }
        parts.append("\(Self.timeLabel(entry.progress.positionSeconds)) watched")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button {
            Task {
                await model.startPlayback(
                    itemID: entry.libraryItem.id,
                    season: entry.season,
                    episode: entry.episode
                )
            }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    CargoTVOSPosterView(
                        url: entry.libraryItem.metadata?.posterURL,
                        fallback: entry.libraryItem.kind == .movie ? "film" : "tv"
                    )
                    .frame(width: 84, height: 126)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.libraryItem.title)
                            .font(.headline.weight(.semibold))
                            .lineLimit(2)
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Label("Continue", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.cargoTVOSAccent)
                    }
                    .frame(maxWidth: 250, alignment: .leading)
                }

                ProgressView(value: progressFraction)
                    .tint(Color.cargoTVOSAccent)
                    .frame(width: 340)
            }
            .padding(16)
            .frame(width: 372, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.card)
        .accessibilityLabel("Continue watching \(entry.libraryItem.title), \(detail)")
    }

    private var progressFraction: Double {
        guard let duration = entry.progress.durationSeconds, duration > 0 else { return 0.01 }
        return min(max(entry.progress.positionSeconds / duration, 0), 1)
    }

    private static func timeLabel(_ value: Double) -> String {
        let seconds = max(Int(value), 0)
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
            : String(format: "%d:%02d", minutes, seconds % 60)
    }
}

struct CargoTVOSPosterView: View {
    let url: String?
    let fallback: String

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.12), Color.white.opacity(0.035)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let url, let imageURL = URL(string: url) {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        Image(systemName: fallback)
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.secondary)
                    case .empty:
                        Color.white.opacity(0.035)
                    @unknown default:
                        Color.white.opacity(0.035)
                    }
                }
            } else {
                Image(systemName: fallback)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

/// Watched or On Watchlist, in the top right corner of a poster.
struct CargoTVOSTitleMarks: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    private var marks: [CargoTitleMark] {
        guard let snapshot = model.snapshot, let title = item.personalTitle else { return [] }
        let listed = snapshot.imdbLiteBookmarks.contains { $0.title.personalTitle.matches(title) }
            || title.imdbID.map { id in snapshot.watchlist.contains { $0.id == id } } == true
        return CargoTitleMark.marks(for: title, catalog: snapshot.personalCatalog, onWatchlist: listed)
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(marks) { mark in
                Image(systemName: mark.symbolName)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(.black.opacity(0.72), in: Circle())
                    .accessibilityLabel(mark.label)
            }
        }
        .padding(12)
    }
}
