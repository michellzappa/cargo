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
    let overview: String?
    let metadataLine: String?
    let externalURL: URL?
    let externalLabel: String?
    let action: CargoTitleDetailAction?
    let subscribeSeries: CargoTitleDetailAction?
    let episodes: [CargoTitleDetailEpisode]
}

struct CargoTitleDetailView: View {
    @Environment(\.dismiss) private var dismiss

    let detail: CargoTitleDetail
    let onAction: (CargoTitleDetailAction) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 16) {
                        CargoPosterImage(urlString: detail.posterURL)
                            .frame(width: 128)

                        VStack(alignment: .leading, spacing: 8) {
                            Text(detail.title)
                                .font(.title2.weight(.bold))
                            Text(detail.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if let rating = detail.rating, rating > 0 {
                                Label(String(format: "%.1f", rating), systemImage: "star.fill")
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

                    if let overview = detail.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.body)
                            .foregroundStyle(.secondary)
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
                                dismiss()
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

                        if let externalURL = detail.externalURL,
                           let externalLabel = detail.externalLabel {
                            Link(externalLabel, destination: externalURL)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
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
