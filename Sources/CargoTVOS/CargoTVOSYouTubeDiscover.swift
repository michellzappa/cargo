import CargoRemoteKit
import SwiftUI

/// The Discover rows of the YouTube scope of Search while the field is empty. The resident builds the rows.
/// The long-press menu of every card has the feedback actions. Refresh reads the feeds again.
struct CargoTVOSDiscoverRows: View {
    @Environment(CargoTVOSClientModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 56) {
            if let state = model.visibleDiscoverState {
                ForEach(state.rows) { row in
                    CargoTVOSDiscoverShelf(row: row)
                }
                if let note = state.note {
                    Text(note).font(.cargoMetadata).foregroundStyle(.secondary)
                }
                if state.rows.isEmpty {
                    ContentUnavailableView(
                        CargoDiscoverScope.youtube.emptyPrompt, systemImage: CargoDiscoverScope.youtube.symbol
                    )
                }
            }
            if let error = model.youtubeDiscoverError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.cargoMetadata)
                    .foregroundStyle(.red)
            }
            if model.isLoadingDiscover, model.youtubeDiscoverState == nil {
                CargoTVOSLoadingState(title: "Building your mix…")
            } else {
                Button(model.isLoadingDiscover ? "Refreshing" : "Refresh Discover", systemImage: "arrow.clockwise") {
                    Task { await model.loadYouTubeDiscover(refresh: true) }
                }
                .cargoSecondaryButtonStyle()
                .disabled(model.isLoadingDiscover)
            }
        }
        .padding(.bottom, 60)
        .task {
            if model.youtubeDiscoverState == nil { await model.loadYouTubeDiscover(refresh: false) }
        }
    }
}

/// One Discover row as a shelf of video cards.
struct CargoTVOSDiscoverShelf: View {
    let row: CargoYouTubeDiscoverRow

    var body: some View {
        CargoTVOSShelf(title: row.title, firstID: row.items.first?.id) {
            ForEach(row.items) { item in
                CargoTVOSDiscoverCard(item: item)
            }
        }
    }
}

/// A video of the mix: a 16:9 thumbnail, the title and the channel line. It opens the video page.
private struct CargoTVOSDiscoverCard: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let item: CargoYouTubeDiscoverItem

    var body: some View {
        if let row = item.row {
            let feedbackID = row.isExtensionVideo ? row.playID : row.videoID
            Group {
                if row.isExtensionVideo {
                    Button {
                        Task { await model.playYouTube(row) }
                    } label: {
                        cardLabel(row)
                    }
                } else {
                    NavigationLink(value: CargoTVOSYouTubeVideoRoute(videoID: row.videoID)) {
                        cardLabel(row)
                    }
                }
            }
            .buttonStyle(.borderless)
            .cargoFocusItem(item.id)
            .contextMenu {
                if row.isExtensionVideo {
                    Button(CargoTitleMenu.playNow.title, systemImage: CargoTitleMenu.playNow.symbolName) {
                        Task { await model.playYouTube(row) }
                    }
                    Divider()
                }
                ForEach(CargoYouTubeFeedbackAction.allCases, id: \.self) { action in
                    Button(action.title, systemImage: action.symbolName) {
                        model.discoverFeedback(videoID: feedbackID, channelID: item.channelID, action: action)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel([row.title, row.detailLine].filter { !$0.isEmpty }.joined(separator: ", "))
        }
    }

    private func cardLabel(_ row: CargoYouTubeResultRow) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            CargoTVOSArtwork(url: row.thumbnailURL, symbol: "play.rectangle")
                .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                .cargoFocusedArtwork()
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(.cargoCardTitle).cargoTitleLines()
                if !row.detailLine.isEmpty {
                    Text(row.detailLine).font(.cargoMetadata).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cargoColumnWidth(.card)
    }
}
