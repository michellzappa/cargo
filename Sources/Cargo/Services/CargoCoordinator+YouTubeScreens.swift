import AppKit
import CargoRemoteKit
import Foundation

// What the Mac screens need for YouTube: the search scope, Get, Play now and the job list. The Mac runs
// the same calls on its own resident or through the paired resident, like every other command here.
extension CargoCoordinator {
    /// The resident has the YouTube key and every tool. The Search scope, Get and Play now show only then.
    var dashboardYouTubeReady: Bool {
        if let snapshot = remoteClientSession.snapshot { return snapshot.isYouTubeReady }
        return youtubeQuickStatus().isReady
    }

    /// True when either YouTube or an extension video source is available.
    var dashboardHasVideoDiscover: Bool {
        if let snapshot = remoteClientSession.snapshot { return snapshot.hasVideoDiscover }
        return youtubeQuickStatus().isReady || !extensionRegistry.enabledVideoSources().isEmpty
    }

    /// Searches YouTube. A pasted YouTube link returns its one video.
    func searchYouTube(query: String) async throws -> [CargoYouTubeResultRow] {
        let hits: [CargoSearchHit]
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            hits = try await client.searchYouTube(query: query).hits
        } else {
            hits = try await youtubeSearch(query: query).hits
        }
        return CargoYouTubeResultRow.rows(from: hits)
    }

    /// The details of a video, from the resident (own or paired). `videos.list` only.
    func loadYouTubeVideo(videoID: String) async throws -> CargoYouTubeVideoDetail {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.youtubeVideo(videoID: videoID)
        }
        return try await youtubeVideoDetail(videoID: videoID)
    }

    /// A channel and one page of its uploads, from the resident (own or paired). No `search.list`.
    func loadYouTubeChannel(channel: String, pageToken: String?) async throws -> CargoYouTubeChannelPage {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.youtubeChannel(channel, pageToken: pageToken)
        }
        return try await youtubeChannelPage(channel: channel, pageToken: pageToken)
    }

    /// The Discover rows, from the resident (own or paired).
    func loadYouTubeDiscover(refresh: Bool) async throws -> CargoYouTubeDiscoverState {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.youtubeDiscover(refresh: refresh)
        }
        return await youtubeDiscoverState(row: nil, refresh: refresh)
    }

    /// Sends feedback on one Discover video to the resident.
    func sendYouTubeFeedback(videoID: String, action: CargoYouTubeFeedbackAction) async throws {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            try await client.youtubeFeedback(videoID: videoID, action: action)
        } else {
            try await youtubeDiscoverFeedback(videoID: videoID, action: action)
        }
    }

    /// The Discover seeds, from the resident (own or paired). A change goes to the same resident.
    func loadYouTubeSeeds(_ request: CargoYouTubeSeedRequest) async throws -> CargoYouTubeSeedList {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return try await client.youtubeSeeds(request)
        }
        return try await youtubeSeeds(request)
    }

    /// The Library item of a downloaded video, if the video is on the SSD.
    func libraryVideo(videoID: String) -> LibraryItem? {
        dashboardState.libraryItems.first { $0.kind == .video && $0.videoID == videoID }
    }

    /// Starts a YouTube download on the resident.
    func getYouTube(videoID: String, title: String? = nil) async throws {
        if try await executeRemoteIfNeeded(.youtubeGet(videoID: videoID)) { return }
        _ = try getYouTubeVideo(id: videoID, title: title)
    }

    /// Where a search result stands: in the Library, in a running job, or free to get.
    func youtubeGetState(videoID: String) -> CargoYouTubeGetState {
        let state = dashboardState
        if let item = state.libraryItems.first(where: { $0.kind == .video && $0.videoID == videoID }) {
            return .inLibrary(libraryItemID: item.id)
        }
        if let job = state.youtubeJobs.first(where: { $0.id == CargoDownloadJob.youtubeJobID(videoID) && $0.isInProgress }) {
            return .inProgress(job)
        }
        return .available
    }

    /// Where Play now can start. This Mac comes first, as it does for a title, then every online
    /// screen with the current one first. This Mac plays the resident's HLS session in its own window,
    /// because a stream has no file to open. It works on a resident Mac and on a Mac paired to one.
    func playNowChoices(_ row: CargoYouTubeResultRow) -> [CargoPlayChoice] {
        var choices = [CargoPlayChoice(title: "This Mac", isThisMac: true) { [weak self] in
            self?.playYouTubeOnThisMac(row)
        }]
        let current = currentPlayScreen?.screenID
        let screens = playScreens
        choices += (screens.filter { $0.screenID == current } + screens.filter { $0.screenID != current }).map { screen in
            CargoPlayChoice(title: screen.screenName, isThisMac: false) { [weak self] in
                Task { @MainActor [weak self] in
                    do {
                        try await self?.sendPlayerAction(
                            .play(libraryItemID: row.playID, season: nil, episode: nil, startAt: nil), to: screen
                        )
                    } catch {
                        NSAlert(error: error).runModal()
                    }
                }
            }
        }
        return choices
    }

    /// Asks the resident for the same HLS session that a paired screen gets, then plays it in a Mac
    /// window. The window revokes the session when it closes.
    func playYouTubeOnThisMac(_ row: CargoYouTubeResultRow) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let client = try youtubeStreamClient()
                let session = try await client.createPlaybackSession(itemID: row.playID)
                guard let url = URL(string: session.playbackURL) else {
                    throw CargoRemoteAPIClient.ClientError.malformedResponse
                }
                CargoStreamPlayerWindowController.show(title: session.title, url: url) {
                    Task { try? await client.revokePlaybackSession(id: session.id) }
                }
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// The client for the resident that streams: the paired one, or this Mac's own resident on
    /// loopback with the local CLI token (the way `cargoctl` signs in).
    private func youtubeStreamClient() throws -> CargoRemoteAPIClient {
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            return client
        }
        guard let token = keychain.readLocalCLIToken(), !token.isEmpty,
              let base = URL(string: "http://127.0.0.1:\(CargoHTTPServer.Configuration.defaultPort)") else {
            throw CargoRemoteAPIClient.ClientError.invalidResponse
        }
        return CargoRemoteAPIClient(baseURL: base, token: token)
    }

    /// The Play now row action. Nil when the resident lacks streaming support for this item.
    func playNowRowAction(_ row: CargoYouTubeResultRow) -> RowAction? {
        let ready = row.isExtensionVideo ? dashboardHasVideoDiscover : dashboardYouTubeReady
        guard ready else { return nil }
        return RowAction(title: CargoTitleMenu.playNow.title, choices: { [weak self] in self?.playNowChoices(row) ?? [] }) {}
    }

    // MARK: Downloaded videos

    /// The menu state of a downloaded video. The shared rules read it.
    func videoMenuState(for item: LibraryItem) -> CargoVideoMenuState {
        let state = dashboardState
        let title = item.videoID.map { CargoPersonalTitle.video(id: $0, title: item.title) }
        return CargoVideoMenuState(
            libraryItemID: item.id,
            canResume: state.playbackProgress.values.contains { $0.libraryItemID == item.id && $0.isResumable },
            isKept: title.map { state.personalCatalog.isKept($0) } ?? false,
            canKeep: dashboardLibraryCleanup?.canKeep(forLibraryItem: item.id) ?? false,
            isWatched: title.map { state.personalCatalog.isWatched($0) } ?? false,
            canMarkWatched: title != nil
        )
    }

    /// Describes Library videos for `CargoVideoShelfLayout`. It reads the play positions and the watched log
    /// once, so call it once per list.
    func videoShelfDescriber() -> (LibraryItem) -> CargoVideoShelfVideo {
        let state = dashboardState
        let describe = CargoVideoShelfLayout.describer(
            playbackProgress: Array(state.playbackProgress.values), personalCatalog: state.personalCatalog
        )
        return { describe(CargoRemoteLibraryItem($0)) }
    }

    /// The menu of a downloaded video as row actions. `CargoTitleMenu.videoSections` decides the list:
    /// Play or Resume, Mark Watched, Keep Forever and Trash. The page supplies Play and Trash. Mark Watched and
    /// Keep Forever run here.
    func videoMenu(for item: LibraryItem, supplied: [CargoTitleAction: [RowAction]]) -> [RowAction] {
        let state = videoMenuState(for: item)
        var actions: [RowAction] = []
        for section in CargoTitleMenu.videoSections(for: state, supported: [.play, .watched, .keep, .trash]) {
            var rows: [RowAction] = []
            for entry in section.items {
                if let given = supplied[entry.action] {
                    rows += given
                } else if entry.action == .watched, let videoID = item.videoID {
                    let title = CargoPersonalTitle.video(id: videoID, title: item.title)
                    rows.append(RowAction(title: entry.title) { [weak self] in
                        Task { @MainActor [weak self] in
                            do {
                                try await self?.editPersonalCatalog(.setWatched(
                                    title: title, episode: nil, watched: !state.isWatched, requestID: UUID()
                                ))
                            } catch {
                                NSAlert(error: error).runModal()
                            }
                        }
                    })
                } else if entry.action == .keep, let videoID = item.videoID {
                    let title = CargoPersonalTitle.video(id: videoID, title: item.title)
                    rows.append(RowAction(title: entry.title) { [weak self] in
                        Task { @MainActor [weak self] in
                            do {
                                try await self?.editPersonalCatalog(.setKeepForever(title: title, keep: !state.isKept))
                            } catch {
                                NSAlert(error: error).runModal()
                            }
                        }
                    })
                }
            }
            guard !rows.isEmpty else { continue }
            if !actions.isEmpty { rows[0].isSeparatorBefore = true }
            actions += rows
        }
        return actions
    }
}
