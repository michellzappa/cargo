import CargoRemoteKit
import SwiftUI

/// The YouTube scope of Discover while the search field is empty: For You, New from Following, Because you
/// watched, Trending, Picked for You. The resident builds the rows. This view draws them.
/// Pull to refresh sends `refresh: true`. A hidden item leaves its row at once and shows the Undo toast.
struct CargoYouTubeDiscoverRows: View {
    @Environment(CargoClientModel.self) private var model
    @Binding var playback: CargoPlaybackRequest?
    @State private var state: CargoYouTubeDiscoverState?
    @State private var error: String?
    @State private var isLoading = false

    private var visible: CargoYouTubeDiscoverState? {
        guard var state else { return nil }
        for action in model.undoQueue.hidden {
            switch action {
            case .discoverVideo(let id): state = state.hiding(videoID: id)
            case .discoverChannel(let id): state = state.hiding(channelID: id)
            default: break
            }
        }
        return state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let visible {
                ForEach(visible.rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.title).font(.title3.weight(.semibold))
                        ForEach(row.items) { item in
                            if let result = item.row {
                                let feedbackID = result.isExtensionVideo ? result.playID : result.videoID
                                CargoYouTubeResultView(row: result, busy: playback != nil) { playback = $0 } feedback: { action in
                                    model.discoverFeedback(videoID: feedbackID, channelID: item.channelID, action: action)
                                }
                                Divider()
                            }
                        }
                    }
                }
                if let note = visible.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                Button(isLoading ? "Refreshing" : "Refresh Discover", systemImage: "arrow.clockwise") {
                    Task { await load(refresh: true) }
                }
                .buttonStyle(.bordered)
                .disabled(isLoading || !model.isConnected)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                Button(CargoErrorCopy.retry) { Task { await load(refresh: false) } }.buttonStyle(.bordered)
            } else if isLoading, state == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else if let visible, visible.rows.isEmpty {
                ContentUnavailableView(CargoDiscoverScope.youtube.emptyPrompt, systemImage: CargoDiscoverScope.youtube.symbol)
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
        .task(id: model.isConnected) {
            guard model.isConnected, state == nil else { return }
            await load(refresh: false)
        }
    }

    private func load(refresh: Bool) async {
        isLoading = true
        defer { isLoading = false }
        do {
            state = try await model.youtubeDiscover(refresh: refresh)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
