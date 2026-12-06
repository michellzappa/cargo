import CargoRemoteKit
import SwiftUI

/// The sort and filter bar of a video grid: Newest, Oldest, Unwatched, Longest. The choice stays on this iPhone.
struct CargoVideoSortBar: View {
    @Binding var value: String

    var body: some View {
        Picker("Sort Videos", selection: $value) {
            ForEach(CargoVideoShelfSort.allCases) { Text($0.label).tag($0.rawValue) }
        }
        .pickerStyle(.segmented)
    }
}

/// One downloaded video in a list: thumbnail, channel and length, Play beside it. A watched video is dimmed
/// with a check. A YouTube video opens its video page.
struct CargoVideoLibraryRow: View {
    @Environment(CargoClientModel.self) private var model
    let item: CargoRemoteLibraryItem
    let video: CargoVideoShelfVideo?
    var badge: CargoStatusLabel?
    @Binding var openingPlayback: CargoPlaybackRequest?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            let line = CargoMediaLine(
                title: item.title, subtitle: CargoLibraryRowPresentation.detail(item), posterURL: item.videoThumbnailURL?.absoluteString,
                badge: badge, progress: video?.isStarted == true ? video?.progress : nil,
                marks: video?.isWatched == true ? [.watched] : [], isVideo: true
            )
            .opacity(video?.isWatched == true ? 0.55 : 1)
            if let videoID = item.videoID {
                NavigationLink {
                    CargoYouTubeVideoPage(videoID: videoID)
                } label: {
                    line
                }
                .buttonStyle(.plain)
            } else {
                line
            }
            CargoPlayButton(
                itemID: item.id, style: .row, busy: openingPlayback != nil,
                menuItem: model.snapshot.flatMap {
                    CargoTitleMenu.videoSections(for: $0.videoMenuState(for: item), supported: [.play]).first?.items.first
                }
            ) { openingPlayback = $0 }
        }
        .contextMenu {
            CargoVideoMenuView(
                item: item, busy: openingPlayback != nil,
                onLocal: { openingPlayback = $0 }, onTrash: { model.trashLibraryItemWithUndo(itemID: item.id) }
            )
            CargoCopyAction(title: "Copy Relative Path", value: item.relativePath)
        }
    }
}

/// A 16:9 card for a carousel or a grid of videos.
struct CargoVideoThumbCard: View {
    @Environment(CargoClientModel.self) private var model
    let item: CargoRemoteLibraryItem
    let video: CargoVideoShelfVideo?
    @Binding var openingPlayback: CargoPlaybackRequest?

    var body: some View {
        Group {
            if let videoID = item.videoID {
                NavigationLink { CargoYouTubeVideoPage(videoID: videoID) } label: { label }
            } else {
                Button { openingPlayback = CargoPlaybackRequest(itemID: item.id) } label: { label }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            CargoVideoMenuView(
                item: item, busy: openingPlayback != nil,
                onLocal: { openingPlayback = $0 }, onTrash: { model.trashLibraryItemWithUndo(itemID: item.id) }
            )
            CargoCopyAction(title: "Copy Relative Path", value: item.relativePath)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [item.title, item.videoDetailLine, video?.isWatched == true ? "Watched" : nil].compactMap { $0 }.joined(separator: ", ")
        )
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 6) {
            CargoPosterImage(
                urlString: item.videoThumbnailURL?.absoluteString, cornerRadius: 10, aspect: 16.0 / 9.0,
                placeholderSymbol: "play.rectangle"
            )
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .opacity(video?.isWatched == true ? 0.5 : 1)
            .overlay(alignment: .topTrailing) {
                if video?.isWatched == true {
                    CargoTitleMarks(marks: [.watched], size: 18).padding(4)
                }
            }
            .overlay(alignment: .bottom) {
                if video?.isStarted == true, let progress = video?.progress {
                    ProgressView(value: progress)
                        .tint(.cargoAccent)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
            }
            Text(item.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let line = item.videoDetailLine {
                Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

/// The Library channel page on iPhone: the channel name and its video count, Follow for a YouTube channel, a
/// link to the YouTube channel page, the sort bar and the downloaded videos.
struct CargoVideoChannelView: View {
    @Environment(CargoClientModel.self) private var model
    let shelfID: String?
    let channel: String
    @AppStorage("cargo.library.videoSort") private var sortValue = CargoVideoShelfSort.newest.rawValue
    @State private var openingPlayback: CargoPlaybackRequest?

    private var shelfVideos: [CargoRemoteLibraryItem] {
        (model.snapshot?.visibleLibrary ?? []).filter {
            $0.kind == .video && $0.shelfID == shelfID && !model.undoQueue.hides(.libraryTrash($0.id))
        }
    }

    var body: some View {
        let describe = model.snapshot?.videoShelfDescriber()
        let all = shelfVideos.filter { $0.channel == channel }
        let videos = CargoVideoShelfLayout.videos(shelfVideos, inChannel: channel, sort: CargoVideoShelfSort(stored: sortValue)) {
            describe?($0) ?? CargoVideoShelfVideo(id: $0.id, title: $0.title, channel: $0.channel, addedAt: $0.addedAt)
        }
        let channelID = all.lazy.compactMap(\.channelID).first
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel).font(.title2.weight(.bold))
                    Text(CargoVideoShelfLayout.countText(all.count)).font(.subheadline).foregroundStyle(.secondary)
                }
                if let channelID, model.isYouTubeReady {
                    let following = model.snapshot?.isFollowingYouTube(channelID: channelID) == true
                    Button(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus") {
                        Task { await model.setYouTubeFollow(channelID: channelID, follow: !following) }
                    }
                    .disabled(!model.isConnected)
                    NavigationLink {
                        CargoYouTubeChannelPageView(channel: channelID)
                    } label: {
                        Label("All Uploads", systemImage: "person.crop.circle")
                    }
                }
            }
            Section {
                CargoVideoSortBar(value: $sortValue)
                    .listRowSeparator(.hidden)
                if videos.isEmpty {
                    Text("No videos.").foregroundStyle(.secondary)
                }
                ForEach(videos) { item in
                    CargoVideoLibraryRow(item: item, video: describe?(item), openingPlayback: $openingPlayback)
                }
            } header: {
                Text("Downloaded")
            }
        }
        .navigationTitle(channel)
        .navigationBarTitleDisplayMode(.inline)
        .cargoPlayback($openingPlayback)
    }
}
