import CargoRemoteKit
import SwiftUI

/// The YouTube scope of Search. `CargoYouTubeResultRow` in CargoRemoteKit owns the text.
/// This view draws the thumbnail, the lines, Play now and Get.
struct CargoTVOSYouTubeResults: View {
    let rows: [CargoYouTubeResultRow]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 48) {
            ForEach(rows) { row in
                CargoTVOSYouTubeRow(row: row)
            }
        }
        .padding(.bottom, 60)
    }
}

private struct CargoTVOSYouTubeRow: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let row: CargoYouTubeResultRow

    private var getState: CargoYouTubeGetState {
        model.snapshot?.youtubeGetState(videoID: row.videoID) ?? .available
    }

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            CargoTVOSArtwork(url: row.thumbnailURL, symbol: "play.rectangle")
                .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                .frame(width: 520)
            VStack(alignment: .leading, spacing: 14) {
                Text(row.title)
                    .font(.cargoCardTitle)
                    .lineLimit(2)
                if !row.detailLine.isEmpty {
                    Text(row.detailLine)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if case .inProgress(let job) = getState {
                    Text(job.statusLine)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 24) {
                    if model.isYouTubeReady {
                        Button(CargoTitleMenu.playNow.title, systemImage: CargoTitleMenu.playNow.symbolName) {
                            Task { await model.playYouTube(row) }
                        }
                        .cargoPrimaryButtonStyle()
                    }
                    Button(getState.label, systemImage: getState.canGet ? "arrow.down.circle" : "checkmark.circle") {
                        Task { await model.getYouTube(videoID: row.videoID) }
                    }
                    .cargoSecondaryButtonStyle()
                    .disabled(!getState.canGet)
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusSection()
        // A running job moves the state. Read the snapshot every 5 seconds until it ends.
        .task(id: getState) {
            guard case .inProgress = getState else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                await model.refresh()
                if case .inProgress = getState { continue }
                return
            }
        }
    }
}

/// A downloaded video on the Apple TV: a 16:9 thumbnail, the channel and the length. No poster, no TMDB data.
struct CargoTVOSVideoCard: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    var body: some View {
        Button {
            Task { await model.play(item) }
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                CargoTVOSArtwork(url: item.videoThumbnailURL, symbol: "play.rectangle")
                    .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                    .overlay {
                        if model.pendingPlaybackKey == CargoTVOSClientModel.playbackKey(itemID: item.id, episode: nil) {
                            ProgressView()
                        }
                    }
                    .hoverEffect(.highlight)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.cargoCardTitle)
                        .cargoTitleLines()
                    if let line = item.videoDetailLine {
                        Text(line)
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cargoColumnWidth(.card)
        }
        .buttonStyle(.borderless)
        .cargoFocusItem(item.id)
        .onPlayPauseCommand { Task { await model.play(item) } }
        .contextMenu { CargoTVOSVideoActions(item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([item.title, item.videoDetailLine].compactMap { $0 }.joined(separator: ", "))
    }
}

/// The long-press menu of a downloaded video: Play or Resume, and Keep Forever. Apple TV has no Trash.
/// `CargoTitleMenu.videoSections` decides the list.
struct CargoTVOSVideoActions: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem

    var body: some View {
        if let snapshot = model.snapshot {
            let state = snapshot.videoMenuState(for: item)
            let sections = CargoTitleMenu.videoSections(for: state, supported: [.play, .keep])
            CargoTVOSMenuSections(sections: sections) { entry in
                switch entry.action {
                case .play:
                    Button(entry.title, systemImage: entry.symbolName) { Task { await model.play(item) } }
                case .keep:
                    if let title = item.personalTitle {
                        Button(entry.title, systemImage: entry.symbolName) {
                            Task { await model.setKeepForever(title, !state.isKept) }
                        }
                    }
                default:
                    EmptyView()
                }
            }
        }
    }
}
