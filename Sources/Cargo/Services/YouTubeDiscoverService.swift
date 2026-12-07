import CargoRemoteKit
import Foundation

/// What the resident keeps for YouTube Discover: the signals, the candidates of the last refresh and the
/// budget of the day. Plain JSON in Application Support. It holds no key and no path. Nothing leaves the resident.
struct YouTubeDiscoverData: Codable, Equatable {
    var log = CargoDiscoverSignalLog()
    var candidates: [CargoDiscoverCandidate] = []
    var refreshedAt: Date?
    var budget = CargoYouTubeDiscoverBudget()
    var note: String?
    var seeds: [CargoYouTubeSeed] = []
    /// When each topic seed last ran `search.list` (100 units), and the video IDs it found, by seed ID.
    var topicRuns: [String: Date] = [:]
    var topicResults: [String: [String]] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey { case log, candidates, refreshedAt, budget, note, seeds, topicRuns, topicResults }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        log = try c.decodeIfPresent(CargoDiscoverSignalLog.self, forKey: .log) ?? CargoDiscoverSignalLog()
        candidates = try c.decodeIfPresent([CargoDiscoverCandidate].self, forKey: .candidates) ?? []
        refreshedAt = try c.decodeIfPresent(Date.self, forKey: .refreshedAt)
        budget = try c.decodeIfPresent(CargoYouTubeDiscoverBudget.self, forKey: .budget) ?? CargoYouTubeDiscoverBudget()
        note = try c.decodeIfPresent(String.self, forKey: .note)
        seeds = try c.decodeIfPresent([CargoYouTubeSeed].self, forKey: .seeds) ?? []
        topicRuns = try c.decodeIfPresent([String: Date].self, forKey: .topicRuns) ?? [:]
        topicResults = try c.decodeIfPresent([String: [String]].self, forKey: .topicResults) ?? [:]
    }
}

@MainActor
final class YouTubeDiscoverStore {
    let url: URL
    private(set) var data: YouTubeDiscoverData

    static var defaultURL: URL {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("CargoDiscoverTest-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("youtube-discover.json")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cargo", isDirectory: true)
            .appendingPathComponent("youtube-discover.json")
    }

    init(url: URL = YouTubeDiscoverStore.defaultURL) {
        self.url = url
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        data = (try? Data(contentsOf: url)).flatMap { try? decoder.decode(YouTubeDiscoverData.self, from: $0) }
            ?? YouTubeDiscoverData()
    }

    func update(_ change: (inout YouTubeDiscoverData) -> Void) {
        change(&data)
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(data) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? bytes.write(to: url, options: .atomic)
    }
}

/// The Discover job and the mix (ADR 0003). The ranker lives in CargoRemoteKit. This type reads the feeds,
/// keeps the signals and spends the budget. It asks YouTube only through `YouTubeClient`.
@MainActor
final class YouTubeDiscoverService {
    struct Inputs {
        /// The channel IDs that mz follows (#248). Empty until the follow store exists.
        var followedChannelIDs: () -> [String] = { [] }
        /// Videos that mz watched or has in the Library. Discover never offers them.
        var excludedVideoIDs: () -> Set<String> = { [] }
        /// Signals that the Library and the play history imply. They carry a video ID and no channel yet.
        var derivedSignals: () -> [CargoDiscoverSignal] = { [] }
        var extensionVideoCandidates: () async -> [CargoDiscoverCandidate] = { [] }
        var extraTrendingCategoryIDs: () -> Set<String> = { [] }
        var region: () -> String = { "US" }
        var now: () -> Date = { Date() }
        var random: (Int) -> Int = { Int.random(in: 0..<max($0, 1)) }
    }

    let client: YouTubeClient
    let store: YouTubeDiscoverStore
    var inputs: Inputs
    private var refreshTask: Task<Void, Never>?
    private var loop: Task<Void, Never>?

    init(client: YouTubeClient, store: YouTubeDiscoverStore = YouTubeDiscoverStore(), inputs: Inputs = Inputs()) {
        self.client = client
        self.store = store
        self.inputs = inputs
    }

    // MARK: - Answer

    /// The rows. It reads the saved candidates and the current signals, so a feedback shows at once.
    /// `refresh` rebuilds the feeds first. The first call with no saved mix refreshes too.
    func state(row: String? = nil, refresh: Bool = false) async -> CargoYouTubeDiscoverState {
        let now = inputs.now()
        let last = store.data.refreshedAt
        let neverRan = last == nil
        let stale = last.map { now.timeIntervalSince($0) >= CargoYouTubeDiscoverPlan.minimumRefreshGap } ?? true
        if neverRan || (refresh && stale) { await runRefresh() }
        syncDerivedSignals()
        let data = store.data
        var rows = CargoDiscoverRanker.rows(
            candidates: data.candidates, signals: data.log.signals, excluded: inputs.excludedVideoIDs(),
            channelTitles: data.log.channelTitles, now: now, random: inputs.random
        )
        if let row { rows = rows.filter { $0.id == row } }
        var budget = data.budget
        budget.roll(now: now)
        return CargoYouTubeDiscoverState(
            rows: rows, refreshedAt: data.refreshedAt, unitsUsed: budget.used, unitsBudget: budget.limit,
            note: data.note
        )
    }

    // MARK: - Signals

    /// Turns the play history and the Library into signals, once each.
    func syncDerivedSignals() {
        let now = inputs.now()
        store.update { data in
            for derived in inputs.derivedSignals() {
                guard let video = derived.videoID, let channel = data.log.videoChannels[video] else { continue }
                data.log.record(CargoDiscoverSignal(kind: derived.kind, videoID: video, channelID: channel, at: derived.at))
            }
            data.log.prune(now: now)
        }
    }

    /// Records Not Interested, Fewer from This Channel or More Like This. The resident finds the channel.
    func feedback(videoID: String, action: CargoYouTubeFeedbackAction) async throws {
        let isExtension = CargoExtensionVideoPlayID.target(from: videoID) != nil
        guard isExtension || CargoYouTubeLink.isValidID(videoID) else { throw YouTubeClient.ClientError.videoNotFound }
        var channel = store.data.log.videoChannels[videoID]
        if channel == nil, isExtension {
            channel = store.data.candidates.first { $0.trackingID == videoID }?.channelID
        } else if channel == nil {
            let detail = try await client.videoDetail(videoID: videoID)
            noteVideo(videoID: videoID, channelID: detail.channelID, channelTitle: detail.channelTitle)
            channel = detail.channelID
        }
        let at = inputs.now()
        store.update { $0.log.record(CargoDiscoverSignal(kind: action.signalKind, videoID: videoID, channelID: channel, at: at)) }
    }

    /// The person opened a video page: a weak positive signal.
    func noteOpened(videoID: String, channelID: String?, channelTitle: String?) {
        noteVideo(videoID: videoID, channelID: channelID, channelTitle: channelTitle)
        let at = inputs.now()
        store.update { $0.log.record(CargoDiscoverSignal(kind: .openedPage, videoID: videoID, channelID: channelID, at: at)) }
    }

    /// A signal for a channel with no video: Follow and Unfollow.
    func noteChannel(_ kind: CargoDiscoverSignalKind, channelID: String, channelTitle: String?) {
        let at = inputs.now()
        store.update { data in
            if let channelTitle, !channelTitle.isEmpty { data.log.channelTitles[channelID] = channelTitle }
            data.log.record(CargoDiscoverSignal(kind: kind, channelID: channelID, at: at))
        }
    }

    private func noteVideo(videoID: String, channelID: String?, channelTitle: String?) {
        store.update { $0.log.learn(videoID: videoID, channelID: channelID, channelTitle: channelTitle) }
    }

    // MARK: - Refresh

    /// Starts the refresh every 3 hours. A second call restarts the loop.
    func startLoop() {
        loop?.cancel()
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.runRefresh()
                try? await Task.sleep(for: .seconds(CargoYouTubeDiscoverPlan.refreshInterval))
            }
        }
    }

    func runRefresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { @MainActor in await self.refreshNow() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private struct Collected {
        var candidates: [CargoDiscoverCandidate] = []
        var completed: Set<CargoDiscoverSource> = []
        var note: String?
    }

    private struct Raw {
        let videoID: String
        let source: CargoDiscoverSource
        var boosted = false
        var via: String?
        var seedID: String?
        var minDurationSeconds: Int? = nil
        var allowBackCatalog = false
    }

    private func refreshNow() async {
        let now = inputs.now()
        var budget = store.data.budget
        budget.roll(now: now)
        let spend = YouTubeDiscoverSpend(budget: budget)
        syncDerivedSignals()
        let collected = await YouTubeClient.$discoverSpend.withValue(spend) { await self.collect(now: now) }
        store.update { data in
            data.budget = spend.budget
            let fresh = collected.candidates
            let freshIDs = Set(fresh.map(\.trackingID))
            let kept = data.candidates.filter { !collected.completed.contains($0.source) && !freshIDs.contains($0.trackingID) }
            let limit = CargoYouTubeDiscoverPlan.maxAgeDays
            data.candidates = Array((fresh + kept).filter {
                $0.evergreen || $0.allowBackCatalog || $0.isLive || CargoDiscoverRanker.ageDays($0.publishedAt, now: now) <= limit
            }.prefix(800))
            data.note = collected.note
            data.refreshedAt = now
        }
        syncDerivedSignals()
    }

    private func isStop(_ error: Error) -> String? {
        switch error as? YouTubeClient.ClientError {
        case .budgetUsed: "The Discover budget for today is used up. The mix shows what Cargo saved."
        case .quotaExceeded: "The YouTube quota is used up for today. The mix shows what Cargo saved."
        case .noKey: "Set the YouTube Data API key first: cargoctl youtube key set."
        case .network: "Cargo could not reach YouTube. The mix shows what Cargo saved."
        default: nil
        }
    }

    private func collect(now: Date) async -> Collected {
        var result = Collected()
        let extensionCandidates = await inputs.extensionVideoCandidates()
        if !extensionCandidates.isEmpty {
            store.update { data in
                for item in extensionCandidates {
                    data.log.learn(videoID: item.trackingID, channelID: item.channelID, channelTitle: item.channelTitle)
                }
            }
        }
        result.completed.insert(.extensionSource)
        if !client.hasKey, !extensionCandidates.isEmpty {
            result.candidates = extensionCandidates
            return result
        }

        var raws: [Raw] = []
        var feedEntries: [String: CargoYouTubeFeedEntry] = [:]
        var trending: [YouTubeDiscoverVideo] = []
        let plan = CargoYouTubeDiscoverPlan.self
        let signals = store.data.log.signals
        let affinity = CargoDiscoverRanker.affinities(signals, now: now)
        let followed = Array(inputs.followedChannelIDs().filter { CargoYouTubeChannelRef.isValidID($0) }.prefix(plan.followedChannelLimit))
        let followedSet = Set(followed)

        // Following: the RSS feeds cost no quota.
        for channel in followed {
            for entry in await client.feedEntries(channelID: channel).prefix(plan.uploadsPerChannel)
            where CargoDiscoverRanker.ageDays(entry.publishedAt, now: now) <= plan.maxAgeDays {
                raws.append(Raw(videoID: entry.videoID, source: .following))
                feedEntries[entry.videoID] = entry
            }
        }
        result.completed.insert(.following)

        func guarded(_ source: CargoDiscoverSource?, _ work: () async throws -> Void) async -> Bool {
            do { try await work(); return true } catch {
                if let note = isStop(error) { result.note = result.note ?? note; return false }
                return true
            }
        }

        // Watched: channels that mz watched in Cargo and does not follow. 1 unit each.
        let ranked = affinity.filter { $0.value > 0 && CargoYouTubeChannelRef.isValidID($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        let watched = Array(ranked.filter { !followedSet.contains($0) }.prefix(plan.watchedChannelLimit))
        var running = true
        for channel in watched where running {
            running = await guarded(.watched) {
                for id in try await client.uploadVideoIDs(channelID: channel, count: 8) { raws.append(Raw(videoID: id, source: .watched)) }
            }
        }
        if running { result.completed.insert(.watched) }

        // Featured: the channels that the top channels feature. 1 unit for each list and each upload read.
        let bases = Array((ranked.isEmpty ? followed : ranked).prefix(plan.featuredTopChannels))
        var featured: [(channel: String, via: String)] = []
        var known = followedSet.union(watched).union(bases)
        for base in bases where running && featured.count < plan.featuredChannelLimit {
            running = await guarded(.featured) {
                for channel in try await client.featuredChannelIDs(channelID: base)
                where known.insert(channel).inserted && featured.count < plan.featuredChannelLimit {
                    featured.append((channel, base))
                }
            }
        }
        for item in featured where running {
            running = await guarded(.featured) {
                for id in try await client.uploadVideoIDs(channelID: item.channel, count: plan.uploadsPerChannel) {
                    raws.append(Raw(videoID: id, source: .featured, via: item.via))
                }
            }
        }
        if running { result.completed.insert(.featured) }

        // Trending: the resident's region and the extra regions, per category. Statistics come with the answer.
        var regions = [inputs.region().uppercased()]
        for extra in plan.extraRegions where !regions.contains(extra) { regions.append(extra) }
        let categories = plan.trendingCategories(includingExtraIDs: inputs.extraTrendingCategoryIDs())
        trendingLoop: for region in regions {
            for category in categories {
                var videos: [YouTubeDiscoverVideo] = []
                let ok = await guarded(.trending) { videos = try await client.trendingVideos(region: region, categoryID: category.id) }
                trending += videos
                if !ok { running = false; break trendingLoop }
            }
        }
        if running { result.completed.insert(.trending) }

        // Seeds: what mz injects.
        let seedResult = await collectSeeds(now: now, running: running)
        raws += seedResult.raws
        result.completed.formUnion(seedResult.completed)
        result.note = result.note ?? seedResult.note
        running = running && seedResult.note == nil

        // Video data. Data younger than a day is reused. The rest goes in `videos.list` calls of 50.
        let old = Dictionary(store.data.candidates.map { ($0.trackingID, $0) }, uniquingKeysWith: { first, _ in first })
        let trendingIDs = Set(trending.map(\.videoID))
        var videos: [String: YouTubeDiscoverVideo] = Dictionary(trending.map { ($0.videoID, $0) }, uniquingKeysWith: { first, _ in first })
        let derivedUnknown = inputs.derivedSignals().compactMap(\.videoID).filter { store.data.log.videoChannels[$0] == nil }
        var need: [String] = []
        for raw in raws where !trendingIDs.contains(raw.videoID) {
            if let held = old[raw.videoID], now.timeIntervalSince(held.fetchedAt) < 86_400 { continue }
            if !need.contains(raw.videoID) { need.append(raw.videoID) }
        }
        let wanted = need + derivedUnknown.filter { !need.contains($0) }.prefix(50)
        if !wanted.isEmpty {
            do {
                for video in try await client.discoverVideos(ids: Array(wanted)) { videos[video.videoID] = video }
            } catch {
                if let note = isStop(error) { result.note = result.note ?? note }
            }
        }
        for video in videos.values {
            store.update { $0.log.learn(videoID: video.videoID, channelID: video.channelID, channelTitle: video.channelTitle) }
        }

        // Build the candidates. A video with no data is left out, and its source stays unfinished.
        var bySource: [String: CargoDiscoverCandidate] = [:]
        func add(_ candidate: CargoDiscoverCandidate) {
            let weight = candidate.source.weight * (candidate.boosted ? 2 : 1)
            if let held = bySource[candidate.trackingID], held.source.weight * (held.boosted ? 2 : 1) >= weight { return }
            bySource[candidate.trackingID] = candidate
        }
        for ext in extensionCandidates {
            add(ext)
        }
        for video in trending {
            add(Self.candidate(video, source: .trending, boosted: false, via: nil, seedID: nil, now: now))
        }
        for raw in raws {
            if let video = videos[raw.videoID] {
                add(Self.candidate(
                    video,
                    source: raw.source,
                    boosted: raw.boosted,
                    via: raw.via,
                    seedID: raw.seedID,
                    minDurationSeconds: raw.minDurationSeconds,
                    allowBackCatalog: raw.allowBackCatalog,
                    now: now
                ))
            } else if let held = old[raw.videoID], now.timeIntervalSince(held.fetchedAt) < 86_400 {
                var reused = held
                reused.source = raw.source
                reused.boosted = raw.boosted
                reused.viaChannelID = raw.via
                reused.seedID = raw.seedID
                reused.minDurationSeconds = raw.minDurationSeconds
                reused.allowBackCatalog = raw.allowBackCatalog
                add(reused)
            } else {
                result.completed.remove(raw.source)
            }
        }
        result.candidates = Array(bySource.values)
        return result
    }

    private static func candidate(
        _ video: YouTubeDiscoverVideo,
        source: CargoDiscoverSource,
        boosted: Bool,
        via: String?,
        seedID: String?,
        minDurationSeconds: Int? = nil,
        allowBackCatalog: Bool = false,
        now: Date
    ) -> CargoDiscoverCandidate {
        CargoDiscoverCandidate(
            videoID: video.videoID, title: video.title, channelID: video.channelID, channelTitle: video.channelTitle,
            publishedAt: video.publishedAt, durationSeconds: video.durationSeconds, viewCount: video.viewCount,
            thumbnailURL: video.thumbnailURL, isLive: video.isLive, source: source, boosted: boosted,
            viaChannelID: via, seedID: seedID, fetchedAt: now,
            allowBackCatalog: allowBackCatalog, minDurationSeconds: minDurationSeconds
        )
    }

    private struct SeedResult {
        var raws: [Raw] = []
        var completed: Set<CargoDiscoverSource> = []
        var note: String?
    }

    /// The active seeds. A topic runs `search.list` (100 units) at most once a day and keeps its video IDs.
    /// A channel reads its uploads, a playlist its items, at 1 unit each.
    private func collectSeeds(now: Date, running: Bool) async -> SeedResult {
        var result = SeedResult()
        guard running else { return result }
        let plan = CargoYouTubeDiscoverPlan.self
        for seed in store.data.seeds where seed.isActive(now: now) {
            var ids: [String] = []
            do {
                switch seed.kind {
                case .topic:
                    if let last = store.data.topicRuns[seed.id], now.timeIntervalSince(last) < plan.topicSeedGap {
                        ids = store.data.topicResults[seed.id] ?? []
                    } else {
                        let publishedAfter = seed.allowBackCatalog ? nil : now.addingTimeInterval(-plan.maxAgeDays * 86_400)
                        ids = try await client.searchVideoIDs(query: seed.value, publishedAfter: publishedAfter)
                        store.update { $0.topicRuns[seed.id] = now; $0.topicResults[seed.id] = ids }
                    }
                case .channel:
                    ids = try await client.uploadVideoIDs(channelID: seed.value, count: 8)
                case .playlist:
                    ids = try await client.playlistVideoIDs(playlist: seed.value, count: 15)
                }
            } catch {
                if let note = isStop(error) { result.note = note; return result }
                continue
            }
            result.raws += ids.map {
                Raw(
                    videoID: $0,
                    source: .seed,
                    boosted: seed.isBoosted,
                    seedID: seed.id,
                    minDurationSeconds: seed.minDurationSeconds,
                    allowBackCatalog: seed.allowBackCatalog
                )
            }
        }
        result.completed = [.seed]
        return result
    }

    // MARK: - Seeds

    nonisolated static let seedLimit = 50

    func seedList() -> CargoYouTubeSeedList {
        CargoYouTubeSeedList(seeds: store.data.seeds, now: inputs.now())
    }

    /// Adds a seed. The same topic, channel or playlist again edits the seed that exists.
    func addSeed(
        text: String,
        weight: CargoYouTubeSeedWeight,
        until: Date?,
        minDurationSeconds: Int? = nil,
        allowBackCatalog: Bool = false
    ) async throws -> CargoYouTubeSeedList {
        guard let parsed = CargoYouTubeSeedText.parse(text) else { throw SeedError.unreadable }
        let kind: CargoYouTubeSeedKind
        var value: String
        var title: String
        switch parsed {
        case .topic(let topic):
            kind = .topic
            value = topic
            title = topic
        case .playlist(let playlist):
            kind = .playlist
            value = playlist
            title = "Playlist"
        case .channel(let ref):
            kind = .channel
            let page = try await client.channelPage(channel: ref.text, pageToken: nil)
            value = page.channelID
            title = page.title
        }
        let cleanMinDuration = minDurationSeconds.flatMap { $0 > 0 ? $0 : nil }
        if let index = store.data.seeds.firstIndex(where: { $0.matches(kind: kind, value: value) }) {
            store.update {
                $0.seeds[index].weight = weight
                $0.seeds[index].until = until
                $0.seeds[index].minDurationSeconds = cleanMinDuration
                $0.seeds[index].allowBackCatalog = allowBackCatalog
            }
        } else {
            guard store.data.seeds.count < Self.seedLimit else { throw SeedError.tooMany }
            let seed = CargoYouTubeSeed(
                kind: kind,
                value: value,
                title: title,
                weight: weight,
                until: until,
                minDurationSeconds: cleanMinDuration,
                allowBackCatalog: allowBackCatalog,
                createdAt: inputs.now()
            )
            store.update { $0.seeds.append(seed) }
        }
        return seedList()
    }

    func editSeed(
        id: String,
        weight: CargoYouTubeSeedWeight?,
        until: Date?,
        clearUntil: Bool,
        minDurationSeconds: Int? = nil,
        clearMinDuration: Bool = false,
        allowBackCatalog: Bool? = nil
    ) throws -> CargoYouTubeSeedList {
        guard let index = store.data.seeds.firstIndex(where: { $0.id == id }) else { throw SeedError.notFound }
        store.update { data in
            if let weight { data.seeds[index].weight = weight }
            if clearUntil { data.seeds[index].until = nil } else if let until { data.seeds[index].until = until }
            if clearMinDuration {
                data.seeds[index].minDurationSeconds = nil
            } else if let minDurationSeconds {
                data.seeds[index].minDurationSeconds = minDurationSeconds > 0 ? minDurationSeconds : nil
            }
            if let allowBackCatalog { data.seeds[index].allowBackCatalog = allowBackCatalog }
        }
        return seedList()
    }

    func removeSeed(id: String) throws -> CargoYouTubeSeedList {
        guard store.data.seeds.contains(where: { $0.id == id }) else { throw SeedError.notFound }
        store.update { data in
            data.seeds.removeAll { $0.id == id }
            data.topicRuns[id] = nil
            data.topicResults[id] = nil
            data.candidates.removeAll { $0.seedID == id }
        }
        return seedList()
    }

    enum SeedError: LocalizedError {
        case unreadable, tooMany, notFound, badDay

        var errorDescription: String? {
            switch self {
            case .unreadable: "Give a topic, a @handle, a channel ID or link, or a playlist link."
            case .tooMany: "Discover keeps \(YouTubeDiscoverService.seedLimit) seeds at most. Remove one first."
            case .notFound: "Discover has no seed with that ID."
            case .badDay: "Give the end date as YYYY-MM-DD."
            }
        }
    }
}
