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

    private var canPlay: Bool {
        row.isExtensionVideo ? model.hasVideoDiscover : model.isYouTubeReady
    }

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            Group {
                if row.isExtensionVideo {
                    Button {
                        Task { await model.playYouTube(row) }
                    } label: {
                        thumbnail
                    }
                } else {
                    NavigationLink(value: CargoTVOSYouTubeVideoRoute(videoID: row.videoID)) {
                        thumbnail
                    }
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Open \(row.title)")
            VStack(alignment: .leading, spacing: 14) {
                if row.isLive { CargoLiveBadge() }
                Text(row.title)
                    .font(.cargoCardTitle)
                    .lineLimit(2)
                if !row.detailLine.isEmpty {
                    Text(row.detailLine)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !row.isExtensionVideo, case .inProgress(let job) = getState {
                    Text(job.statusLine)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                    if let progress = getState.progress {
                        ProgressView(value: progress)
                            .frame(maxWidth: 520)
                    }
                }
                HStack(spacing: 24) {
                    if canPlay {
                        Button(CargoTitleMenu.playNow.title, systemImage: CargoTitleMenu.playNow.symbolName) {
                            Task { await model.playYouTube(row) }
                        }
                        .cargoPrimaryButtonStyle()
                    }
                    if !row.isLive && !row.isExtensionVideo { CargoTVOSYouTubeGetButton(videoID: row.videoID) }
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusSection()
    }

    private var thumbnail: some View {
        CargoTVOSArtwork(url: row.thumbnailURL, symbol: "play.rectangle")
            .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
            .frame(width: 520)
    }
}

/// Get for one video: a spinner at the press, then the live percent. A running job moves the state, so the
/// button reads the snapshot every 2 seconds until the job ends.
struct CargoTVOSYouTubeGetButton: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let videoID: String
    /// True from the press on Get until the resident answers. The button shows a spinner at once.
    @State private var isStarting = false

    private var getState: CargoYouTubeGetState {
        model.snapshot?.youtubeGetState(videoID: videoID) ?? .available
    }

    private var isInLibrary: Bool {
        if case .inLibrary = getState { return true }
        return false
    }

    var body: some View {
        Button {
            guard !isStarting else { return }
            isStarting = true
            Task {
                await model.getYouTube(videoID: videoID)
                isStarting = false
            }
        } label: {
            HStack(spacing: 12) {
                if isStarting || getState.progress != nil || !getState.canGet && !isInLibrary {
                    ProgressView()
                } else {
                    Image(systemName: getState.canGet ? "arrow.down.circle" : "checkmark.circle")
                }
                Text(isStarting && getState.canGet ? "Starting" : getState.label)
                    .monospacedDigit()
            }
        }
        .cargoSecondaryButtonStyle()
        .disabled(!getState.canGet || isStarting)
        .task(id: getState) {
            guard case .inProgress = getState else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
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
    /// The watched state and play position from `CargoVideoShelfLayout`. Nil draws a plain card.
    var video: CargoVideoShelfVideo?

    var body: some View {
        // A YouTube video opens its video page. A local video (the Practice shelf) has no page and plays.
        Group {
            if let videoID = item.videoID {
                NavigationLink(value: CargoTVOSYouTubeVideoRoute(videoID: videoID)) { label }
            } else {
                Button { Task { await model.play(item) } } label: { label }
            }
        }
        .buttonStyle(.borderless)
        .cargoFocusItem(item.id)
        .onPlayPauseCommand { Task { await model.play(item) } }
        .contextMenu { CargoTVOSVideoActions(item: item) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [item.title, item.videoDetailLine, video?.isWatched == true ? "Watched" : nil].compactMap { $0 }.joined(separator: ", ")
        )
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 16) {
            CargoTVOSArtwork(url: item.videoThumbnailURL, symbol: "play.rectangle")
                .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                // A watched video is dimmed and carries a check.
                .opacity(video?.isWatched == true ? 0.45 : 1)
                .overlay(alignment: .topTrailing) {
                    if video?.isWatched == true {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, CargoTVOSTheme.accent)
                            .padding(14)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottom) {
                    CargoTVOSProgressBar(fraction: video?.isStarted == true ? video?.progress : nil)
                }
                .overlay {
                    if model.pendingPlaybackKey == CargoTVOSClientModel.playbackKey(itemID: item.id, episode: nil) {
                        ProgressView()
                    }
                }
                .cargoFocusedArtwork()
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
}

/// The long-press menu of a downloaded video: Play or Resume, Mark Watched, Keep Forever and Trash.
/// `CargoTitleMenu.videoSections` decides the list.
struct CargoTVOSVideoActions: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoRemoteLibraryItem
    var supported: Set<CargoTitleAction> = [.play, .watched, .keep, .trash]

    var body: some View {
        if let snapshot = model.snapshot {
            let state = snapshot.videoMenuState(for: item)
            let sections = CargoTitleMenu.videoSections(for: state, supported: supported)
            CargoTVOSMenuSections(sections: sections) { entry in
                switch entry.action {
                case .play:
                    Button(entry.title, systemImage: entry.symbolName) { Task { await model.play(item) } }
                case .watched:
                    Button(entry.title, systemImage: entry.symbolName) {
                        Task { await model.setWatched(item, watched: !state.isWatched) }
                    }
                case .keep:
                    if let title = item.personalTitle {
                        Button(entry.title, systemImage: entry.symbolName) {
                            Task { await model.setKeepForever(title, !state.isKept) }
                        }
                    }
                case .trash:
                    CargoTVOSTrashButton(item: item, entry: entry)
                default:
                    EmptyView()
                }
            }
        }
    }
}
