import CargoRemoteKit
import Foundation

// YouTube Discover on the resident (ADR 0003). The service reads the feeds and keeps the signals.
// This file feeds it from the Library and the play history, and answers the route, the CLI and the MCP tools.
extension CargoCoordinator {
    func makeYouTubeDiscover() -> YouTubeDiscoverService {
        let service = YouTubeDiscoverService(client: youtubeClient)
        service.inputs.followedChannelIDs = { [weak self] in self?.state.youtubeFollows.map(\.channelID) ?? [] }
        service.inputs.region = { TMDBClient.watchRegion }
        service.inputs.excludedVideoIDs = { [weak self] in self?.youtubeDiscoverExcludedVideoIDs() ?? [] }
        service.inputs.derivedSignals = { [weak self] in self?.youtubeDiscoverDerivedSignals() ?? [] }
        service.inputs.extensionVideoCandidates = { [weak self] in await self?.collectExtensionVideoCandidates() ?? [] }
        service.inputs.extraTrendingCategoryIDs = { [weak self] in Set(self?.state.settings.youtubeTrendingCategories ?? []) }
        return service
    }

    func collectExtensionVideoCandidates(now: Date = Date()) async -> [CargoDiscoverCandidate] {
        let sources = extensionRegistry.enabledVideoSources()
        guard !sources.isEmpty else { return [] }
        return await Self.fetchExtensionVideoCandidates(
            registry: extensionRegistry,
            sources: sources,
            now: now
        )
    }

    private nonisolated static func fetchExtensionVideoCandidates(
        registry: CargoExtensionRegistry,
        sources: [CargoRemoteVideoSourceSummary],
        now: Date
    ) async -> [CargoDiscoverCandidate] {
        await withTaskGroup(of: [CargoDiscoverCandidate].self) { group in
            for summary in sources {
                group.addTask {
                    guard let response = try? await registry.fetchVideoFeed(
                        extensionID: summary.extensionID,
                        sourceID: summary.source.id,
                        request: CargoExtensionVideoFeedRequest()
                    ) else {
                        return []
                    }
                    return response.items.map { item in
                        CargoDiscoverCandidate(
                            videoID: item.id,
                            title: item.title,
                            channelID: item.channelID,
                            channelTitle: item.channelName ?? summary.source.name,
                            publishedAt: item.publishedAt ?? now,
                            durationSeconds: item.durationSeconds,
                            viewCount: item.viewCount,
                            thumbnailURL: item.thumbnailURL,
                            isLive: item.isLive,
                            source: .extensionSource,
                            boosted: false,
                            viaChannelID: nil,
                            seedID: nil,
                            fetchedAt: now,
                            extensionID: summary.extensionID,
                            videoSourceID: summary.source.id,
                            videoSourceName: summary.source.name,
                            evergreen: item.evergreen,
                            allowBackCatalog: summary.source.allowBackCatalog,
                            minDurationSeconds: summary.source.defaultMinDurationSeconds
                        )
                    }
                }
            }
            var collected: [CargoDiscoverCandidate] = []
            for await items in group {
                collected += items
            }
            return collected
        }
    }

    /// The videos that Discover never offers: watched, and in the Library.
    func youtubeDiscoverExcludedVideoIDs() -> Set<String> {
        var ids = Set(state.personalCatalog.viewingHistory.compactMap(\.title.youtubeID))
        for item in state.libraryItems where item.kind == .video {
            if let videoID = item.videoID { ids.insert(videoID) }
        }
        return ids
    }

    /// Signals from what mz did in Cargo: finished, Get, Keep Forever, and how far a video played.
    func youtubeDiscoverDerivedSignals() -> [CargoDiscoverSignal] {
        var signals: [CargoDiscoverSignal] = []
        var finished = Set<String>()
        for event in state.personalCatalog.viewingHistory {
            guard let videoID = event.title.youtubeID else { continue }
            finished.insert(videoID)
            signals.append(CargoDiscoverSignal(kind: .finished, videoID: videoID, at: event.watchedAt))
        }
        for item in state.libraryItems where item.kind == .video {
            guard let videoID = item.videoID else { continue }
            signals.append(CargoDiscoverSignal(kind: .getVideo, videoID: videoID, at: item.addedAt))
            guard !finished.contains(videoID), let progress = state.playbackProgress[item.id] else { continue }
            let kind: CargoDiscoverSignalKind = progress.positionSeconds >= 30 ? .played30 : .stoppedEarly
            signals.append(CargoDiscoverSignal(kind: kind, videoID: videoID, at: progress.updatedAt))
        }
        for key in state.personalCatalog.keepForever where key.hasPrefix("youtube:") {
            signals.append(CargoDiscoverSignal(kind: .keepForever, videoID: String(key.dropFirst(8)), at: Date()))
        }
        return signals
    }

    /// The Discover rows. `refresh` rebuilds the feeds first.
    func youtubeDiscoverState(row: String?, refresh: Bool) async -> CargoYouTubeDiscoverState {
        await youtubeDiscover.state(row: row, refresh: refresh)
    }

    func youtubeDiscoverFeedback(videoID: String, action: CargoYouTubeFeedbackAction) async throws {
        try await youtubeDiscover.feedback(videoID: videoID, action: action)
    }

    /// Runs one seed request: list, add, edit or remove. The Mac settings page, the route and the CLI use it.
    func youtubeSeeds(_ request: CargoYouTubeSeedRequest) async throws -> CargoYouTubeSeedList {
        let until = try request.until.map { text -> Date in
            guard let date = CargoYouTubeSeedText.day(from: text) else { throw YouTubeDiscoverService.SeedError.badDay }
            return date
        }
        switch request.action {
        case .list:
            return youtubeDiscover.seedList()
        case .add:
            return try await youtubeDiscover.addSeed(
                text: request.text ?? "",
                weight: request.weight ?? .normal,
                until: until,
                minDurationSeconds: request.minDurationSeconds,
                allowBackCatalog: request.allowBackCatalog == true
            )
        case .edit:
            return try youtubeDiscover.editSeed(
                id: request.id ?? "",
                weight: request.weight,
                until: until,
                clearUntil: request.clearUntil == true,
                minDurationSeconds: request.minDurationSeconds,
                clearMinDuration: request.clearMinDuration == true,
                allowBackCatalog: request.allowBackCatalog
            )
        case .remove:
            return try youtubeDiscover.removeSeed(id: request.id ?? "")
        }
    }
}
