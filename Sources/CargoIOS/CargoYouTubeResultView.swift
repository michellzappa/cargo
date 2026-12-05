import CargoRemoteKit
import SwiftUI

/// One YouTube search result on iPhone and iPad. `CargoYouTubeResultRow` in CargoRemoteKit owns the text.
/// This view draws the thumbnail, the lines, Get and Play now.
struct CargoYouTubeResultView: View {
    @Environment(CargoClientModel.self) private var model
    let row: CargoYouTubeResultRow
    var busy = false
    let onLocal: (CargoPlaybackRequest) -> Void

    private var getState: CargoYouTubeGetState {
        model.snapshot?.youtubeGetState(videoID: row.videoID) ?? .available
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                CargoPosterImage(
                    urlString: row.thumbnailURL?.absoluteString, cornerRadius: 8, aspect: 16.0 / 9.0,
                    placeholderSymbol: "play.rectangle"
                )
                .frame(width: 128, height: 72)
                .clipped()
                VStack(alignment: .leading, spacing: 4) {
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
            HStack(spacing: 8) {
                getButton
                if model.isYouTubeReady {
                    CargoPlayButton(
                        itemID: row.playID, style: .row, busy: busy, menuItem: CargoTitleMenu.playNow, onLocal: onLocal
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 8)
        .contextMenu { menu }
    }

    @ViewBuilder
    private var getButton: some View {
        let state = getState
        Button {
            Task { await model.getYouTube(videoID: row.videoID) }
        } label: {
            Label(state.label, systemImage: state.canGet ? "arrow.down.circle" : "checkmark.circle")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .disabled(!state.canGet || !model.isConnected)
    }

    @ViewBuilder
    private var menu: some View {
        if getState.canGet {
            Button(CargoTitleMenu.get.title, systemImage: CargoTitleMenu.get.symbolName) {
                Task { await model.getYouTube(videoID: row.videoID) }
            }
            .disabled(!model.isConnected)
        }
        if model.isYouTubeReady {
            CargoPlayButton(
                itemID: row.playID, style: .menu, busy: busy, menuItem: CargoTitleMenu.playNow, onLocal: onLocal
            )
        }
    }
}

/// The long-press menu of a downloaded video. `CargoTitleMenu.videoSections` decides the list:
/// Play or Resume, Keep Forever and Trash. A video has no Open page and no Watchlist.
struct CargoVideoMenuView: View {
    @Environment(CargoClientModel.self) private var model
    let item: CargoRemoteLibraryItem
    var busy = false
    let onLocal: (CargoPlaybackRequest) -> Void
    let onTrash: () -> Void

    var body: some View {
        if let snapshot = model.snapshot {
            let state = snapshot.videoMenuState(for: item)
            let sections = CargoTitleMenu.videoSections(for: state, supported: [.play, .keep, .trash])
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
