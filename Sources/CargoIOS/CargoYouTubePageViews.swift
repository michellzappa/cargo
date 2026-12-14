import CargoRemoteKit
import SwiftUI

/// The video page on iPhone and iPad. `CargoYouTubeVideoDetail` in CargoRemoteKit owns the text.
/// One primary action (Play or Play now), Get beside it, and one More menu, like a title page.
struct CargoYouTubeVideoPage: View {
    @Environment(CargoClientModel.self) private var model
    @Environment(\.openURL) private var openURL
    let videoID: String
    @State private var detail: CargoYouTubeVideoDetail?
    @State private var error: String?
    @State private var expanded = false
    @State private var openingPlayback: CargoPlaybackRequest?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let detail {
                    content(detail)
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                    Button(CargoErrorCopy.retry) { Task { await load() } }
                        .buttonStyle(.bordered)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding()
        }
        .navigationTitle("Video")
        .navigationBarTitleDisplayMode(.inline)
        .cargoPlayback($openingPlayback)
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            detail = try await model.youtubeVideo(videoID: videoID)
        } catch {
            self.error = error.localizedDescription
        }
    }

    @ViewBuilder
    private func content(_ detail: CargoYouTubeVideoDetail) -> some View {
        CargoPosterImage(
            urlString: detail.thumbnailURL, cornerRadius: 12, aspect: 16.0 / 9.0, placeholderSymbol: "play.rectangle"
        )
        .frame(maxWidth: .infinity)
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipped()
        Text(detail.title)
            .font(.title3.weight(.semibold))
            .lineLimit(2)
            .textSelection(.enabled)
        if let channel = detail.channelTitle {
            if let channelID = detail.channelID {
                NavigationLink {
                    CargoYouTubeChannelPageView(channel: channelID)
                } label: {
                    Label(channel, systemImage: "person.crop.circle")
                        .font(.subheadline.weight(.medium))
                }
            } else {
                Text(channel).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        if detail.isLive == true { CargoLiveBadge() }
        if !detail.metaLine.isEmpty {
            Text(detail.metaLine).font(.footnote).foregroundStyle(.secondary)
        }
        actions(detail)
        if let progress = model.snapshot?.youtubeGetState(videoID: videoID).progress {
            ProgressView(value: progress)
                .tint(.accentColor)
                .accessibilityLabel("Download progress")
        }
        if let fileName = model.libraryVideo(videoID: videoID).flatMap(CargoLibraryFiles.titleFileName(of:)) {
            Text(CargoLibraryFiles.line(fileName))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        if !detail.description.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(detail.description)
                    .font(.body)
                    .lineLimit(expanded ? nil : CargoYouTubeDescription.collapsedLines)
                    .textSelection(.enabled)
                Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    @ViewBuilder
    private func actions(_ detail: CargoYouTubeVideoDetail) -> some View {
        let item = model.libraryVideo(videoID: videoID)
        let state = item.flatMap { model.snapshot?.videoMenuState(for: $0) }
        HStack(spacing: 10) {
            if let item {
                CargoPlayButton(
                    itemID: item.id, style: .card, busy: openingPlayback != nil,
                    menuItem: state.flatMap { CargoTitleMenu.videoSections(for: $0, supported: [.play]).first?.items.first },
                    onLocal: { openingPlayback = $0 }
                )
            } else if model.isYouTubeReady {
                CargoPlayButton(
                    itemID: detail.playID, style: .card, busy: openingPlayback != nil,
                    menuItem: CargoTitleMenu.playNow, onLocal: { openingPlayback = $0 }
                )
            }
            if detail.isLive != true { CargoYouTubeGetButton(videoID: videoID) }
            moreMenu(detail, item: item, state: state)
        }
    }

    /// One More menu: Mark Watched, Keep Forever and Trash from the shared video menu, then Open in YouTube.
    private func moreMenu(
        _ detail: CargoYouTubeVideoDetail, item: CargoRemoteLibraryItem?, state: CargoVideoMenuState?
    ) -> some View {
        Menu {
            if let item, let state {
                let entries = CargoTitleMenu.videoSections(for: state, supported: [.watched, .keep, .trash]).flatMap(\.items)
                ForEach(entries) { entry in
                    switch entry.action {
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
                        Button(entry.title, systemImage: entry.symbolName, role: .destructive) {
                            model.trashLibraryItemWithUndo(itemID: item.id)
                        }
                        .disabled(!model.isConnected)
                    default:
                        EmptyView()
                    }
                }
            }
            if let url = detail.watchURL {
                Button("Open in YouTube", systemImage: "arrow.up.right.square") { openURL(url) }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .frame(minWidth: 34, minHeight: 34)
        }
        .buttonStyle(.glass)
        .tint(.primary)
        .accessibilityLabel("More")
    }
}

/// The channel page on iPhone and iPad: the avatar, the name, the subscriber count and the uploads, 25 a page.
struct CargoYouTubeChannelPageView: View {
    @Environment(CargoClientModel.self) private var model
    let channel: String
    @State private var page: CargoYouTubeChannelPage?
    @State private var error: String?
    @State private var isLoadingMore = false
    @State private var openingPlayback: CargoPlaybackRequest?
    @State private var seedAdded = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if let page {
                    header(page)
                    Divider()
                    if page.uploads.isEmpty {
                        Text("No uploads.").foregroundStyle(.secondary)
                    }
                    ForEach(page.uploadRows) { row in
                        CargoYouTubeResultView(row: row, busy: openingPlayback != nil) { openingPlayback = $0 }
                        Divider()
                    }
                    if page.nextPageToken != nil {
                        Button(isLoadingMore ? "Loading" : "Load more") { Task { await loadMore() } }
                            .buttonStyle(.bordered)
                            .disabled(isLoadingMore || !model.isConnected)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                    Button(CargoErrorCopy.retry) { Task { await load() } }
                        .buttonStyle(.bordered)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding()
        }
        .navigationTitle(page?.title ?? "Channel")
        .navigationBarTitleDisplayMode(.inline)
        .cargoPlayback($openingPlayback)
        .task { await load() }
    }

    private func header(_ page: CargoYouTubeChannelPage) -> some View {
        HStack(spacing: 14) {
            CargoPosterImage(urlString: page.avatarURL, cornerRadius: 36, aspect: 1, placeholderSymbol: "person.crop.circle")
                .frame(width: 72, height: 72)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(page.title).font(.title3.weight(.semibold))
                if !page.metaLine.isEmpty {
                    Text(page.metaLine).font(.footnote).foregroundStyle(.secondary)
                }
                if model.isYouTubeReady {
                    let following = model.snapshot?.isFollowingYouTube(channelID: page.channelID) == true
                    Button(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus") {
                        Task { await model.setYouTubeFollow(channelID: page.channelID, follow: !following) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.isConnected)
                    Button(seedAdded ? "Added to Discover" : "Add to Discover") { Task { await addSeed(page) } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(seedAdded || !model.isConnected)
                }
            }
        }
    }

    private func addSeed(_ page: CargoYouTubeChannelPage) async {
        do {
            _ = try await model.youtubeSeeds(CargoYouTubeSeedRequest(action: .add, text: page.channelID))
            seedAdded = true
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load() async {
        error = nil
        do {
            page = try await model.youtubeChannel(channel)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard let current = page, let token = current.nextPageToken, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            page = current.appending(try await model.youtubeChannel(current.channelID, pageToken: token))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
