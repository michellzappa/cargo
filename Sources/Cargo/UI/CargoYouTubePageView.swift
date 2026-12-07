import AppKit
import CargoRemoteKit
import SwiftUI

/// The Mac video page and channel page. `CargoYouTubeVideoDetail` and `CargoYouTubeChannelPage` in
/// CargoRemoteKit own the text. One primary action and one More menu, like a title page.
@MainActor
final class CargoYouTubePageController: NSHostingController<CargoYouTubePageRoot> {
    init(
        coordinator: CargoCoordinator, start: CargoYouTubePageRoute, backTitle: String,
        onBack: @escaping () -> Void, trash: @escaping (LibraryItem) -> RowAction,
        run: @escaping (@escaping @MainActor () async throws -> Void) -> Void
    ) {
        super.init(rootView: CargoYouTubePageRoot(
            coordinator: coordinator, start: start, backTitle: backTitle, onBack: onBack, trash: trash, run: run
        ))
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError() }
}

/// Counts coordinator changes. A view that reads `value` in its body draws again when the coordinator changes,
/// so Get shows the live job progress.
@MainActor @Observable
final class CargoPageTick {
    var value = 0
}

enum CargoYouTubePageRoute: Hashable {
    case video(String)
    case channel(String)
}

struct CargoYouTubePageRoot: View {
    let coordinator: CargoCoordinator
    let start: CargoYouTubePageRoute
    let backTitle: String
    let onBack: () -> Void
    let trash: (LibraryItem) -> RowAction
    let run: (@escaping @MainActor () async throws -> Void) -> Void

    @State private var stack: [CargoYouTubePageRoute] = []
    @State private var tick = CargoPageTick()

    private var current: CargoYouTubePageRoute { stack.last ?? start }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    if stack.isEmpty { onBack() } else { stack.removeLast() }
                } label: {
                    Label(stack.isEmpty ? "Back to \(backTitle)" : "Back", systemImage: "chevron.left")
                }
                .buttonStyle(.link)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            ScrollView {
                Group {
                    switch current {
                    case .video(let id):
                        CargoYouTubeVideoPageView(
                            coordinator: coordinator, videoID: id, trash: trash, run: run,
                            openChannel: { stack.append(.channel($0)) }
                        )
                        .id(id)
                    case .channel(let channel):
                        CargoYouTubeChannelPageView(
                            coordinator: coordinator, channel: channel, run: run,
                            openVideo: { stack.append(.video($0)) }
                        )
                        .id(channel)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .environment(tick)
        .onReceive(NotificationCenter.default.publisher(for: CargoCoordinator.didChange, object: coordinator)) { _ in
            tick.value &+= 1
        }
    }
}

// MARK: - Video page

private struct CargoYouTubeVideoPageView: View {
    let coordinator: CargoCoordinator
    let videoID: String
    let trash: (LibraryItem) -> RowAction
    let run: (@escaping @MainActor () async throws -> Void) -> Void
    let openChannel: (String) -> Void

    @Environment(CargoPageTick.self) private var tick
    @State private var detail: CargoYouTubeVideoDetail?
    @State private var error: String?
    @State private var expanded = false

    var body: some View {
        let _ = tick.value
        VStack(alignment: .leading, spacing: 14) {
            if let detail {
                content(detail)
            } else if let error {
                ErrorBlock(message: error) { await load() }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            detail = try await coordinator.loadYouTubeVideo(videoID: videoID)
        } catch {
            self.error = error.localizedDescription
        }
    }

    @ViewBuilder
    private func content(_ detail: CargoYouTubeVideoDetail) -> some View {
        CargoYouTubeThumbnail(url: detail.thumbnail)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        Text(detail.title).font(.title2.weight(.semibold)).textSelection(.enabled)
        if let channel = detail.channelTitle {
            if let channelID = detail.channelID {
                Button(channel) { openChannel(channelID) }.buttonStyle(.link)
            } else {
                Text(channel).foregroundStyle(.secondary)
            }
        }
        if detail.isLive == true { CargoLiveBadge() }
        if !detail.metaLine.isEmpty {
            Text(detail.metaLine).font(.callout).foregroundStyle(.secondary)
        }
        actions(detail)
        if let item = coordinator.libraryVideo(videoID: videoID),
           let fileName = CargoLibraryFiles.fileName(ofPath: item.relativePath) {
            Text(CargoLibraryFiles.line(fileName))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        if !detail.description.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(detail.description)
                    .font(.body)
                    .lineLimit(expanded ? nil : CargoYouTubeDescription.collapsedLines)
                    .textSelection(.enabled)
                Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                    .buttonStyle(.link)
            }
        }
    }

    @ViewBuilder
    private func actions(_ detail: CargoYouTubeVideoDetail) -> some View {
        let item = coordinator.libraryVideo(videoID: videoID)
        HStack(spacing: 10) {
            if let item {
                let resume = coordinator.videoMenuState(for: item).canResume
                CargoPlayChoicesButton(
                    title: resume ? "Resume" : "Play", symbol: "play.fill", prominent: true,
                    choices: coordinator.playChoices(item)
                )
            } else if let row = detail.resultRow, coordinator.dashboardYouTubeReady {
                CargoPlayChoicesButton(
                    title: CargoTitleMenu.playNow.title, symbol: CargoTitleMenu.playNow.symbolName, prominent: true,
                    choices: coordinator.playNowChoices(row)
                )
            }
            if detail.isLive != true {
                CargoYouTubeGetButton(coordinator: coordinator, videoID: videoID, title: detail.title, run: run)
            }
            moreMenu(detail, item: item)
        }
        if case .inProgress = coordinator.youtubeGetState(videoID: videoID),
           let progress = coordinator.youtubeGetState(videoID: videoID).progress {
            ProgressView(value: progress).frame(maxWidth: 360)
        }
    }

    /// One More menu: Keep Forever and Trash from the shared video menu, then Open in YouTube.
    private func moreMenu(_ detail: CargoYouTubeVideoDetail, item: LibraryItem?) -> some View {
        let more = item.map { coordinator.videoMenu(for: $0, supplied: [.play: [], .trash: [trash($0)]]) } ?? []
        return Menu {
            ForEach(Array(more.enumerated()), id: \.offset) { _, action in
                if action.isSeparatorBefore { Divider() }
                Button(action.title, role: action.isDestructive ? .destructive : nil) { action.handler() }
                    .disabled(!action.isEnabled)
            }
            if !more.isEmpty { Divider() }
            Button("Open in YouTube") {
                if let url = detail.watchURL { NSWorkspace.shared.open(url) }
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuStyle(.button)
        .fixedSize()
    }
}

// MARK: - Channel page

private struct CargoYouTubeChannelPageView: View {
    let coordinator: CargoCoordinator
    let channel: String
    let run: (@escaping @MainActor () async throws -> Void) -> Void
    let openVideo: (String) -> Void

    @Environment(CargoPageTick.self) private var tick
    @State private var page: CargoYouTubeChannelPage?
    @State private var error: String?
    @State private var isLoadingMore = false
    @State private var seedState: SeedState = .idle

    private enum SeedState { case idle, adding, added }

    var body: some View {
        let _ = tick.value
        VStack(alignment: .leading, spacing: 14) {
            if let page {
                header(page)
                Divider()
                if page.uploads.isEmpty {
                    Text("No uploads.").foregroundStyle(.secondary)
                }
                ForEach(page.uploadRows) { row in
                    CargoYouTubeRowView(coordinator: coordinator, row: row, run: run, open: { openVideo(row.videoID) })
                    Divider()
                }
                if page.nextPageToken != nil {
                    Button(isLoadingMore ? "Loading" : "Load more") { Task { await loadMore() } }
                        .disabled(isLoadingMore)
                }
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            } else if let error {
                ErrorBlock(message: error) { await load() }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .task { await load() }
    }

    private func header(_ page: CargoYouTubeChannelPage) -> some View {
        HStack(spacing: 14) {
            CargoYouTubeThumbnail(url: page.avatar)
                .frame(width: 72, height: 72)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(page.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                if !page.metaLine.isEmpty {
                    Text(page.metaLine).font(.callout).foregroundStyle(.secondary)
                }
                if coordinator.dashboardYouTubeReady {
                    followButton(page)
                    Button(seedState == .added ? "Added to Discover" : "Add to Discover") { addToDiscover(page) }
                        .disabled(seedState != .idle)
                }
            }
        }
    }

    private func addToDiscover(_ page: CargoYouTubeChannelPage) {
        seedState = .adding
        run {
            do {
                _ = try await coordinator.loadYouTubeSeeds(CargoYouTubeSeedRequest(action: .add, text: page.channelID))
                seedState = .added
            } catch {
                seedState = .idle
                throw error
            }
        }
    }

    private func followButton(_ page: CargoYouTubeChannelPage) -> some View {
        let following = coordinator.isFollowingYouTubeChannel(page.channelID)
        return Button(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus") {
            run { try await coordinator.setYouTubeFollow(channelID: page.channelID, follow: !following) }
        }
        .help(following ? "Stop following this channel" : "Download the 5 newest uploads and check every 3 hours")
    }

    private func load() async {
        error = nil
        do {
            page = try await coordinator.loadYouTubeChannel(channel: channel, pageToken: nil)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard let current = page, let token = current.nextPageToken, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let next = try await coordinator.loadYouTubeChannel(channel: current.channelID, pageToken: token)
            page = current.appending(next)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Shared pieces

/// One upload: the same result row as a search result, with Get and Play now. The row opens the video page.
private struct CargoYouTubeRowView: View {
    let coordinator: CargoCoordinator
    let row: CargoYouTubeResultRow
    let run: (@escaping @MainActor () async throws -> Void) -> Void
    let open: () -> Void
    @Environment(CargoPageTick.self) private var tick

    var body: some View {
        let _ = tick.value
        HStack(alignment: .top, spacing: 12) {
            CargoYouTubeThumbnail(url: row.thumbnailURL)
                .frame(width: 160, height: 90)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if row.isLive { CargoLiveBadge() }
                    Button(row.title, action: open)
                        .buttonStyle(.link)
                        .multilineTextAlignment(.leading)
                }
                if !row.detailLine.isEmpty {
                    Text(row.detailLine).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    if coordinator.dashboardYouTubeReady {
                        CargoPlayChoicesButton(
                            title: CargoTitleMenu.playNow.title, symbol: CargoTitleMenu.playNow.symbolName,
                            prominent: false, choices: coordinator.playNowChoices(row)
                        )
                    }
                    if !row.isLive {
                        CargoYouTubeGetButton(coordinator: coordinator, videoID: row.videoID, title: row.title, run: run)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Get with the spinner at the click and the live percent from the job.
private struct CargoYouTubeGetButton: View {
    let coordinator: CargoCoordinator
    let videoID: String
    let title: String
    let run: (@escaping @MainActor () async throws -> Void) -> Void
    @State private var isStarting = false
    @Environment(CargoPageTick.self) private var tick

    var body: some View {
        let _ = tick.value
        let state = coordinator.youtubeGetState(videoID: videoID)
        let inProgress: Bool = { if case .inProgress = state { return true } else { return false } }()
        Button {
            guard !isStarting else { return }
            isStarting = true
            run {
                defer { isStarting = false }
                try await coordinator.getYouTube(videoID: videoID, title: title)
            }
        } label: {
            HStack(spacing: 6) {
                if isStarting || inProgress {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: state.canGet ? "arrow.down.circle" : "checkmark.circle")
                }
                Text(isStarting && state.canGet ? "Starting" : state.label).monospacedDigit()
            }
        }
        .disabled(!state.canGet || isStarting)
    }
}

/// A button that plays at once when one choice exists and asks where when there are several.
private struct CargoPlayChoicesButton: View {
    let title: String
    let symbol: String
    let prominent: Bool
    let choices: [CargoPlayChoice]

    var body: some View {
        if choices.count == 1, let only = choices.first {
            button { Button(action: { only.handler() }) { label } }
        } else {
            button {
                Menu {
                    ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                        Button(choice.title) { choice.handler() }
                    }
                } label: { label }
                .menuStyle(.button)
                .fixedSize()
            }
            .disabled(choices.isEmpty)
        }
    }

    private var label: some View { Label(title, systemImage: symbol) }

    @ViewBuilder
    private func button<Content: View>(_ content: () -> Content) -> some View {
        if prominent {
            content().buttonStyle(.borderedProminent)
        } else {
            content()
        }
    }
}

private struct CargoYouTubeThumbnail: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary).overlay {
                    Image(systemName: "play.rectangle").foregroundStyle(.secondary)
                }
            }
        }
        .clipped()
    }
}

private struct ErrorBlock: View {
    let message: String
    let retry: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            Button(CargoErrorCopy.retry) { Task { await retry() } }
        }
    }
}
