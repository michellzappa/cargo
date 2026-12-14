import CargoRemoteKit
import SwiftUI

/// One YouTube search result on iPhone and iPad. `CargoYouTubeResultRow` in CargoRemoteKit owns the text.
/// This view draws the thumbnail, the lines, Get and Play now.
struct CargoYouTubeResultView: View {
    @Environment(CargoClientModel.self) private var model
    let row: CargoYouTubeResultRow
    var busy = false
    let onLocal: (CargoPlaybackRequest) -> Void
    /// Set on a Discover row: the feedback menu. A search result has none.
    var feedback: ((CargoYouTubeFeedbackAction) -> Void)?
    private var getState: CargoYouTubeGetState {
        model.snapshot?.youtubeGetState(videoID: row.videoID) ?? .available
    }

    private var canPlay: Bool {
        row.isExtensionVideo ? model.hasVideoDiscover : model.isYouTubeReady
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if row.isExtensionVideo {
                Button {
                    onLocal(CargoPlaybackRequest(itemID: row.playID))
                } label: {
                    cardContent
                }
                .buttonStyle(.plain)
                .disabled(!canPlay || busy || !model.isConnected)
            } else {
                NavigationLink {
                    CargoYouTubeVideoPage(videoID: row.videoID)
                } label: {
                    cardContent
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                if !row.isLive && !row.isExtensionVideo { CargoYouTubeGetButton(videoID: row.videoID) }
                if canPlay {
                    CargoPlayButton(
                        itemID: row.playID, style: .action, busy: busy, menuItem: CargoTitleMenu.playNow, onLocal: onLocal
                    )
                }
                Spacer(minLength: 0)
            }
            if !row.isExtensionVideo, let progress = getState.progress {
                ProgressView(value: progress)
                    .tint(.accentColor)
                    .accessibilityLabel("Download progress")
            }
        }
        .padding(.vertical, 8)
        .contextMenu { menu }
    }

    private var cardContent: some View {
        HStack(alignment: .top, spacing: 12) {
            CargoPosterImage(
                urlString: row.thumbnailURL?.absoluteString, cornerRadius: 8, aspect: 16.0 / 9.0,
                placeholderSymbol: "play.rectangle"
            )
            .frame(width: 128, height: 72)
            .clipped()
            VStack(alignment: .leading, spacing: 4) {
                if row.isLive { CargoLiveBadge() }
                Text(row.title)
                    .font(.headline)
                    .lineLimit(2)
                if !row.detailLine.isEmpty {
                    Text(row.detailLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var menu: some View {
        if getState.canGet, !row.isLive, !row.isExtensionVideo {
            Button(CargoTitleMenu.get.title, systemImage: CargoTitleMenu.get.symbolName) {
                Task { await model.getYouTube(videoID: row.videoID) }
            }
            .disabled(!model.isConnected)
        }
        if canPlay {
            CargoPlayButton(
                itemID: row.playID, style: .menu, busy: busy, menuItem: CargoTitleMenu.playNow, onLocal: onLocal
            )
        }
        if let feedback {
            Divider()
            ForEach(CargoYouTubeFeedbackAction.allCases, id: \.self) { action in
                Button(action.title, systemImage: action.symbolName) { feedback(action) }
            }
        }
    }
}

/// Get for one video: a spinner at the tap, then the live percent. The progress bar sits under it.
struct CargoYouTubeGetButton: View {
    @Environment(CargoClientModel.self) private var model
    let videoID: String
    /// True from the tap on Get until the resident answers. The button shows a spinner at once.
    @State private var isStarting = false

    private var getState: CargoYouTubeGetState {
        model.snapshot?.youtubeGetState(videoID: videoID) ?? .available
    }

    var body: some View {
        let state = getState
        let working = isStarting || { if case .inProgress = state { return true } else { return false } }()
        Button {
            guard !isStarting else { return }
            isStarting = true
            Task {
                await model.getYouTube(videoID: videoID)
                isStarting = false
            }
        } label: {
            HStack(spacing: 6) {
                if working {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: state.canGet ? "arrow.down.circle" : "checkmark.circle")
                }
                Text(isStarting && state.canGet ? "Starting" : state.label)
                    .monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .frame(minWidth: 96, minHeight: 34)
        }
        .buttonStyle(.glass)
        .tint(.primary)
        .controlSize(.regular)
        .disabled(!state.canGet || isStarting || !model.isConnected)
        .animation(.default, value: working)
    }
}

/// The long-press menu of a downloaded video. `CargoTitleMenu.videoSections` decides the list:
/// Play or Resume, Mark Watched, Keep Forever and Trash. A video has no Open page and no Watchlist.
struct CargoVideoMenuView: View {
    @Environment(CargoClientModel.self) private var model
    let item: CargoRemoteLibraryItem
    var busy = false
    let onLocal: (CargoPlaybackRequest) -> Void
    let onTrash: () -> Void

    var body: some View {
        if let snapshot = model.snapshot {
            let state = snapshot.videoMenuState(for: item)
            let sections = CargoTitleMenu.videoSections(for: state, supported: [.play, .watched, .keep, .trash])
            ForEach(sections) { section in
                ForEach(section.items) { entry in
                    row(entry, state: state)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ entry: CargoTitleMenuItem, state: CargoVideoMenuState) -> some View {
        switch entry.action {
        case .play:
            CargoPlayButton(itemID: item.id, style: .menu, busy: busy, menuItem: entry, onLocal: onLocal)
        case .watched:
            if let title = item.personalTitle {
                Button(entry.title, systemImage: entry.symbolName) {
                    Task { await model.setWatched(title, !state.isWatched) }
                }
                .disabled(!model.isConnected)
            }
        case .keep:
            if let title = item.personalTitle {
                Button(entry.title, systemImage: entry.symbolName) {
                    Task { await model.setKeepForever(title, !state.isKept) }
                }
                .disabled(!model.isConnected)
            }
        case .trash:
            Button(entry.title, systemImage: entry.symbolName, role: .destructive, action: onTrash)
                .disabled(!model.isConnected)
        default:
            EmptyView()
        }
    }
}
