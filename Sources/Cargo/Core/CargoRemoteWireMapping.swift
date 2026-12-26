import CargoRemoteKit
import Foundation

// The wire types live in CargoRemoteKit. This file maps the resident's
// domain models to them and back. Local paths, bookmarks and credentials stay
// here: no mapping below copies one into a wire type.

extension RawRepresentable where RawValue == String {
    /// The twin of this value in the other model. The domain enum and the wire
    /// enum share their raw values, so the lookup cannot fail for a value that
    /// decoded.
    func twin<Twin: RawRepresentable>() -> Twin where Twin.RawValue == String {
        guard let twin = Twin(rawValue: rawValue) else {
            preconditionFailure("No twin for \(Self.self).\(rawValue) in \(Twin.self)")
        }
        return twin
    }
}

extension CargoRemoteTransfer {
    init(_ transfer: RemoteTransfer, displayName: String? = nil, posterURL: String? = nil) {
        self.init(
            id: transfer.id,
            name: transfer.name,
            displayName: displayName,
            posterURL: posterURL,
            status: transfer.status.twin(),
            statusLabel: transfer.status.badge.text,
            progress: transfer.progress,
            sizeBytes: transfer.sizeBytes,
            updatedAt: transfer.updatedAt,
            problem: transfer.problem
        )
    }
}

extension CargoRemoteFile {
    init(_ file: RemoteFile, posterURL: String? = nil) {
        self.init(
            id: file.id,
            name: file.name,
            posterURL: posterURL,
            remotePath: file.displayPath,
            type: file.type.twin(),
            typeLabel: file.type.displayName,
            parentID: file.parentID,
            sizeBytes: file.sizeBytes,
            createdAt: file.createdAt
        )
    }
}

extension CargoRemoteSyncJob {
    init(_ job: LocalSyncJob, displayName: String? = nil, posterURL: String? = nil) {
        self.init(
            id: job.id,
            remoteFileID: job.remoteFileID,
            name: job.name,
            displayName: displayName,
            posterURL: posterURL,
            status: job.status.twin(),
            statusLabel: job.status.badge.text,
            progress: job.progress,
            hasError: job.errorMessage != nil,
            errorMessage: job.errorMessage,
            updatedAt: job.updatedAt
        )
    }
}

extension CargoRemoteDiskUsage {
    init(_ disk: PutIODiskUsage) {
        self.init(availableBytes: disk.availableBytes, usedBytes: disk.usedBytes, totalBytes: disk.totalBytes)
    }
}

extension CargoRemoteTitleMetadata {
    init(_ metadata: TMDBMetadata) {
        self.init(metadata, enrichment: nil)
    }

    init(_ metadata: TMDBMetadata, enrichment: CargoTitleEnrichment?) {
        self.init(
            tmdbID: metadata.tmdbID,
            imdbID: metadata.imdbID,
            mediaType: metadata.mediaType.rawValue,
            year: metadata.year,
            posterURL: metadata.posterURL?.absoluteString,
            overview: metadata.overview,
            rating: metadata.voteAverage,
            externalURL: metadata.pageURL.absoluteString,
            episodeCounts: metadata.episodeCounts,
            showStatus: metadata.mediaType == .tv ? metadata.showStatus : nil,
            originalLanguage: metadata.originalLanguage,
            enrichment: enrichment
        )
    }
}

extension CargoRemoteLibraryItem {
    /// `manualMatch`: the person picked the match with Fix Match.
    init(
        _ item: LibraryItem,
        metadata: TMDBMetadata? = nil,
        enrichment: CargoTitleEnrichment? = nil,
        manualMatch: Bool = false
    ) {
        let localArt = item.kind == .video && item.videoID == nil
            ? CargoLocalVideoArt.shared.entry(forPath: item.relativePath) : nil
        self.init(
            id: item.id,
            kind: item.kind.twin(),
            title: item.title,
            year: item.year,
            relativePath: item.relativePath,
            sizeBytes: item.sizeBytes,
            addedAt: item.addedAt,
            seasonCount: item.seasonCount,
            episodeCount: item.episodeCount,
            episodes: item.episodes,
            metadata: metadata.map { CargoRemoteTitleMetadata($0, enrichment: enrichment) },
            shelfID: item.shelfID,
            videoID: item.videoID,
            channel: item.channel,
            durationSeconds: item.durationSeconds ?? localArt?.durationSeconds,
            // A local video has a frame the resident made. The path names no file, only an HMAC.
            thumbnailURL: item.videoID.map(CargoVideoNaming.thumbnailURL(videoID:))
                ?? localArt?.thumbnail.map { CargoLocalVideoArt.apiPrefix + $0 },
            uploadDate: item.uploadDate,
            channelID: item.channelID,
            manualMatch: manualMatch
        )
    }
}

extension CargoRemoteWatchlistItem {
    init(_ item: IMDbWatchlistItem, metadata: TMDBMetadata? = nil, progress: CargoWatchlistProgress? = nil) {
        self.init(
            id: item.id,
            title: item.title,
            year: item.year,
            titleType: item.titleType,
            addedAt: item.addedAt,
            metadata: metadata.map(CargoRemoteTitleMetadata.init),
            progress: progress
        )
    }
}

extension CargoRemoteHistoryEntry {
    init(_ entry: CargoHistoryEntry) {
        self.init(id: entry.id, date: entry.date, kind: entry.kind.twin(), title: entry.title, detail: entry.detail)
    }
}

extension CargoRemoteReleaseInfo {
    init(_ info: ChillReleaseInfo) {
        self.init(
            title: info.title, year: info.year, season: info.season, episode: info.episode,
            episodeEnd: info.episodeEnd, resolution: info.resolution, quality: info.quality,
            source: info.source, codec: info.codec, hdr: info.hdr, audio: info.audio, group: info.group,
            container: info.container, language: info.language, region: info.region, size: info.size,
            bitDepth: info.bitDepth, edition: info.edition, complete: info.complete
        )
    }
}

extension CargoRemoteSearchResult {
    init(_ result: ChillSearchResult) {
        self.init(
            id: result.id,
            title: result.title,
            indexer: result.indexer,
            link: CargoRemoteLinkSanitizer.sanitize(result.link),
            imdbID: result.imdbID,
            peers: result.peers,
            seeders: result.seeders,
            size: result.size,
            source: result.source,
            uploadedAt: result.uploadedAt,
            releaseInfo: result.releaseInfo.map(CargoRemoteReleaseInfo.init)
        )
    }
}

extension CargoRemoteQualityProfile {
    init(_ profile: QualityProfile) {
        self.init(
            preferredResolution: profile.preferredResolution,
            maxSizeBytes: profile.maxSizeBytes,
            preferredCodec: profile.preferredCodec,
            topSeedersPoolSize: profile.topSeedersPoolSize
        )
    }
}

extension QualityProfile {
    init(_ wire: CargoRemoteQualityProfile) {
        self.init(
            preferredResolution: wire.preferredResolution,
            maxSizeBytes: wire.maxSizeBytes,
            preferredCodec: wire.preferredCodec,
            topSeedersPoolSize: wire.topSeedersPoolSize
        )
    }
}

extension CargoRemoteSubscriptionKind {
    init(_ kind: SubscriptionKind) {
        switch kind {
        case .series(let imdbID, let tmdbID, let title, let year):
            self = .series(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year)
        case .feed(let url, let title, let keywords, let unwantedKeywords):
            self = .feed(
                url: CargoRemoteLinkSanitizer.sanitizeFeedURL(url),
                title: title,
                keywords: keywords,
                unwantedKeywords: unwantedKeywords
            )
        }
    }
}

extension SubscriptionKind {
    init(_ wire: CargoRemoteSubscriptionKind) {
        switch wire {
        case .series(let imdbID, let tmdbID, let title, let year):
            self = .series(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year)
        case .feed(let url, let title, let keywords, let unwantedKeywords):
            self = .feed(url: url, title: title, keywords: keywords, unwantedKeywords: unwantedKeywords)
        }
    }
}

extension CargoRemoteSubscription {
    init(_ subscription: Subscription) {
        self.init(
            id: subscription.id,
            kind: CargoRemoteSubscriptionKind(subscription.kind),
            quality: subscription.quality.map(CargoRemoteQualityProfile.init),
            backfill: subscription.backfill.twin(),
            paused: subscription.paused,
            createdAt: subscription.createdAt,
            lastCheckedAt: subscription.lastCheckedAt,
            lastError: subscription.lastError
        )
    }
}

extension CargoRemoteEpisodeLedgerEntry {
    init(_ entry: EpisodeLedgerEntry) {
        self.init(
            id: entry.id,
            imdbID: entry.imdbID,
            season: entry.season,
            episode: entry.episode,
            state: entry.state.twin(),
            stateLabel: entry.state.badge.text,
            subscriptionID: entry.subscriptionID,
            releaseTitle: entry.releaseTitle,
            putIOTransferID: entry.putIOTransferID,
            airedAt: entry.airedAt,
            updatedAt: entry.updatedAt,
            attempts: entry.attempts,
            nextAttemptAt: entry.nextAttemptAt
        )
    }
}

extension CargoRemoteTheaterShare {
    init(_ share: TheaterShare, shareURL: String, fileExists: Bool = true) {
        let currentStatus = share.status(fileExists: fileExists)
        self.init(
            id: share.id,
            token: share.token,
            shareURL: shareURL,
            title: share.title,
            subtitle: share.subtitle,
            posterURL: share.posterURL,
            status: currentStatus.twin(),
            statusLabel: currentStatus.badge.text,
            createdAt: share.createdAt,
            expiresAt: share.expiresAt,
            maxFullViews: share.maxFullViews,
            fullViews: share.fullViews,
            allowDownload: share.allowDownload,
            downloads: share.downloads,
            maxUniqueViewers: share.maxUniqueViewers,
            uniqueViewerCount: share.uniqueViewerHashes.count,
            blockedViewerAttempts: share.blockedViewerAttempts,
            lastAccessedAt: share.lastAccessedAt
        )
    }
}
