import CargoRemoteKit
import Foundation

// Follow a YouTube channel (#248). A follow keeps the channel's uploads playlist ID and a ledger of the
// videos that it already queued. A check runs every 3 hours from the background cycle. It reads the 5 newest
// uploads with one `playlistItems.list` call, and queues the ones that the ledger has not seen through the
// normal YouTube download queue. Watched clean-up removes them like any YouTube video. The ledger keeps a
// removed video from coming back. A check never calls `search.list`.
extension CargoCoordinator {
    /// Follows a channel by ID or @handle. The first check runs at once.
    func followYouTubeChannel(_ channel: String) async throws {
        guard !isRemoteClientMode else { return }
        let info = try await youtubeClient.followChannelInfo(channel: channel)
        guard !state.youtubeFollows.contains(where: { $0.channelID == info.id }) else { return }
        state.youtubeFollows.append(CargoYouTubeFollow(
            channelID: info.id, title: info.title, handle: info.handle, avatarURL: info.avatarURL,
            uploadsPlaylistID: info.uploadsPlaylistID, followedAt: Date()
        ))
        persistQuietly()
        youtubeDiscover.noteChannel(.follow, channelID: info.id, channelTitle: info.title)
        recordHistory(kind: .info, title: "Following \(info.title) on YouTube", detail: "The \(CargoYouTubeFollowRules.keepNewest) newest uploads, checked every 3 hours")
        await checkYouTubeFollows(only: info.id)
    }

    /// Stops following. Videos in the library stay.
    func unfollowYouTubeChannel(channelID: String) throws {
        guard let index = state.youtubeFollows.firstIndex(where: { $0.channelID == channelID }) else { return }
        let title = state.youtubeFollows[index].title
        state.youtubeFollows.remove(at: index)
        persistQuietly()
        youtubeDiscover.noteChannel(.unfollow, channelID: channelID, channelTitle: title)
        recordHistory(kind: .info, title: "Stopped following \(title) on YouTube", detail: "Downloaded videos stay in the library")
    }

    /// Follow state for the screens. A Mac that connects to a resident reads the resident's list.
    var dashboardYouTubeFollows: [CargoYouTubeFollow] { dashboardState.youtubeFollows }

    func isFollowingYouTubeChannel(_ channelID: String) -> Bool {
        dashboardYouTubeFollows.contains { $0.channelID == channelID }
    }

    /// Follows or unfollows from a screen. A paired resident gets the command.
    func setYouTubeFollow(channelID: String, follow: Bool) async throws {
        let command: CargoRemoteCommand = follow ? .youtubeFollow(channel: channelID) : .youtubeUnfollow(channelID: channelID)
        if try await executeRemoteIfNeeded(command) { return }
        if follow { try await followYouTubeChannel(channelID) } else { try unfollowYouTubeChannel(channelID: channelID) }
    }

    /// Runs the checks that are due. `only` forces one channel. A quota error stops the run.
    func checkYouTubeFollows(only channelID: String? = nil, now: Date = Date()) async {
        guard !isRemoteClientMode, !state.youtubeFollows.isEmpty, youtubeKeySet else { return }
        let due = state.youtubeFollows.filter { follow in
            channelID.map { $0 == follow.channelID } ?? CargoYouTubeFollowRules.isDue(follow, now: now)
        }
        for follow in due {
            let outcome = await checkYouTubeFollow(follow)
            guard let index = state.youtubeFollows.firstIndex(where: { $0.channelID == follow.channelID }) else { continue }
            state.youtubeFollows[index].lastCheckedAt = now
            state.youtubeFollows[index].lastError = outcome.error
            state.youtubeFollows[index].seenVideoIDs = CargoYouTubeFollowRules.ledger(
                adding: outcome.handled, to: state.youtubeFollows[index].seenVideoIDs
            )
            persistQuietly()
            if outcome.stopsRun { break }
        }
    }

    private struct FollowOutcome {
        var handled: [String] = []
        var error: String?
        var stopsRun = false
    }

    private func checkYouTubeFollow(_ follow: CargoYouTubeFollow) async -> FollowOutcome {
        var outcome = FollowOutcome()
        guard let playlist = follow.uploadsPlaylistID else {
            outcome.error = "This channel has no uploads."
            return outcome
        }
        do {
            let latest = try await youtubeClient.latestUploadIDs(playlist: playlist, count: CargoYouTubeFollowRules.keepNewest)
            let fresh = CargoYouTubeFollowRules.newVideoIDs(latest: latest, follow: follow)
            guard !fresh.isEmpty else { return outcome }
            // A live or upcoming video stays unseen, so a later check takes it once it is a normal video.
            let titles = try await youtubeClient.downloadableUploads(ids: fresh)
            for id in fresh {
                guard let title = titles[id] else { continue }
                do {
                    try getYouTubeVideo(id: id, title: title)
                    outcome.handled.append(id)
                } catch YouTubeDownloadError.alreadyInLibrary, YouTubeDownloadError.alreadyRunning {
                    outcome.handled.append(id)
                } catch {
                    // Missing tools, shelf or library folder: keep the video unseen and say why.
                    outcome.error = error.localizedDescription
                    return outcome
                }
            }
            if !outcome.handled.isEmpty {
                recordHistory(
                    kind: .info, title: "New from \(follow.title) on YouTube",
                    detail: "\(outcome.handled.count) video\(outcome.handled.count == 1 ? "" : "s") queued"
                )
            }
        } catch let error as YouTubeClient.ClientError {
            outcome.error = error.localizedDescription
            outcome.stopsRun = error == .quotaExceeded || error == .noKey
        } catch {
            outcome.error = error.localizedDescription
        }
        return outcome
    }
}
