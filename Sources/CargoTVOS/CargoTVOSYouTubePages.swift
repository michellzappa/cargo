import CargoRemoteKit
import SwiftUI

struct CargoTVOSYouTubeVideoRoute: Hashable {
    let videoID: String
}

struct CargoTVOSYouTubeChannelRoute: Hashable {
    /// A channel ID or a @handle.
    let channel: String
}

/// The video page on Apple TV. `CargoYouTubeVideoDetail` in CargoRemoteKit owns the text. One primary
/// action (Play or Play now), Get beside it, and a More menu with Keep Forever and Trash for a
/// downloaded video. Apple TV has no browser, so it has no Open in YouTube.
struct CargoTVOSYouTubeVideoPage: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let videoID: String
    @State private var detail: CargoYouTubeVideoDetail?
    @State private var error: String?
    @State private var showDescription = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let detail {
                    content(detail)
                } else if let error {
                    ContentUnavailableView(CargoErrorCopy.couldntLoad("video"), systemImage: "exclamationmark.triangle", description: Text(error))
                    Button(CargoErrorCopy.retry) { Task { await load() } }
                        .cargoSecondaryButtonStyle()
                } else {
                    CargoTVOSLoadingState(title: "Loading video…", holdsFocus: true)
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .cargoScreenBackground()
        .sheet(isPresented: $showDescription) {
            ScrollView {
                Text(detail?.description ?? "")
                    .font(.cargoBody)
                    .padding(60)
            }
        }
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
        HStack(alignment: .top, spacing: 56) {
            CargoTVOSArtwork(url: detail.thumbnail, symbol: "play.rectangle")
                .aspectRatio(CargoTVOSTheme.landscapeAspect, contentMode: .fit)
                .frame(width: 760)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 20) {
                Text(detail.title)
                    .font(.cargoHero)
                    .lineLimit(3)
                if let channel = detail.channelTitle {
                    if let channelID = detail.channelID {
                        NavigationLink(value: CargoTVOSYouTubeChannelRoute(channel: channelID)) {
                            Label(channel, systemImage: "person.crop.circle")
                        }
                        .cargoSecondaryButtonStyle()
                    } else {
                        Text(channel).font(.cargoMetadata).foregroundStyle(.secondary)
                    }
                }
                if detail.isLive == true { CargoLiveBadge() }
                if !detail.metaLine.isEmpty {
                    Text(detail.metaLine)
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                actions(detail)
                if let progress = model.snapshot?.youtubeGetState(videoID: videoID).progress {
                    ProgressView(value: progress).frame(maxWidth: 520)
                }
                if let fileName = model.libraryVideo(videoID: videoID).flatMap(CargoLibraryFiles.titleFileName(of:)) {
                    Text(CargoLibraryFiles.line(fileName))
                        .font(.cargoMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusSection()
        if !detail.description.isEmpty {
            Button {
                showDescription = true
            } label: {
                Text(detail.description)
                    .font(.cargoBody)
                    .foregroundStyle(.secondary)
                    .lineLimit(CargoYouTubeDescription.collapsedLines)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: 1400, alignment: .leading)
            }
            .buttonStyle(.card)
            .accessibilityHint("Shows the full description")
        }
    }

    @ViewBuilder
    private func actions(_ detail: CargoYouTubeVideoDetail) -> some View {
        // A video in the undo queue for Trash counts as not downloaded, so Trash cannot queue twice.
        let item = model.libraryVideo(videoID: videoID).flatMap { model.isTrashQueued($0.id) ? nil : $0 }
        let state = item.flatMap { model.snapshot?.videoMenuState(for: $0) }
        HStack(spacing: 24) {
            if let item, let state {
                let primary = CargoTitleMenu.videoSections(for: state, supported: [.play]).first?.items.first
                Button(primary?.title ?? "Play", systemImage: primary?.symbolName ?? "play.fill") {
                    Task { await model.play(item) }
                }
                .cargoPrimaryButtonStyle()
            } else if model.isYouTubeReady, let row = detail.resultRow {
                Button(CargoTitleMenu.playNow.title, systemImage: CargoTitleMenu.playNow.symbolName) {
                    Task { await model.playYouTube(row) }
                }
                .cargoPrimaryButtonStyle()
            }
            if detail.isLive != true { CargoTVOSYouTubeGetButton(videoID: videoID) }
            if let item, let state, !CargoTitleMenu.videoSections(for: state, supported: [.watched, .keep, .trash]).isEmpty {
                Menu {
                    CargoTVOSVideoActions(item: item, supported: [.watched, .keep, .trash])
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .cargoSecondaryButtonStyle()
            }
        }
        .padding(.top, 8)
    }
}

/// The channel page on Apple TV: the avatar, the name, the subscriber count and the uploads, 25 a page.
struct CargoTVOSYouTubeChannelPage: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let channel: String
    @State private var page: CargoYouTubeChannelPage?
    @State private var error: String?
    @State private var isLoadingMore = false
    @State private var seedAdded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                if let page {
                    header(page)
                    if model.isYouTubeReady {
                        Button(seedAdded ? "Added to Discover" : "Add to Discover", systemImage: "plus.circle") {
                            Task { seedAdded = await model.addDiscoverSeed(page.channelID) }
                        }
                        .cargoSecondaryButtonStyle()
                        .disabled(seedAdded)
                    }
                    if page.uploads.isEmpty {
                        Text("No uploads.").font(.cargoMetadata).foregroundStyle(.secondary)
                    }
                    CargoTVOSYouTubeResults(rows: page.uploadRows)
                    if page.nextPageToken != nil {
                        Button(isLoadingMore ? "Loading" : "Load more") { Task { await loadMore() } }
                            .cargoSecondaryButtonStyle()
                            .disabled(isLoadingMore)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.cargoMetadata)
                            .foregroundStyle(.red)
                    }
                } else if let error {
                    ContentUnavailableView(CargoErrorCopy.couldntLoad("channel"), systemImage: "exclamationmark.triangle", description: Text(error))
                    Button(CargoErrorCopy.retry) { Task { await load() } }
                        .cargoSecondaryButtonStyle()
                } else {
                    CargoTVOSLoadingState(title: "Loading channel…", holdsFocus: true)
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .cargoScreenBackground()
        .task { await load() }
    }

    private func header(_ page: CargoYouTubeChannelPage) -> some View {
        HStack(spacing: 32) {
            CargoTVOSArtwork(url: page.avatar, symbol: "person.crop.circle")
                .frame(width: 140, height: 140)
                .clipShape(Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(page.title).font(.cargoHero).lineLimit(2)
                if !page.metaLine.isEmpty {
                    Text(page.metaLine).font(.cargoMetadata).foregroundStyle(.secondary)
                }
                if model.isYouTubeReady {
                    let following = model.snapshot?.isFollowingYouTube(channelID: page.channelID) == true
                    Button(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus") {
                        Task { await model.setYouTubeFollow(channelID: page.channelID, follow: !following) }
                    }
                    .cargoSecondaryButtonStyle()
                }
            }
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
