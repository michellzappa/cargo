import XCTest
@testable import CargoRemoteKit

final class CargoYouTubeDiscoverTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func make(
        _ id: String, channel: String = "UCaaaaaaaaaaaaaaaaaaaaaa", source: CargoDiscoverSource = .following,
        ageDays: Double = 1, seconds: Int? = 600, views: Int? = 1_000, boosted: Bool = false, live: Bool = false
    ) -> CargoDiscoverCandidate {
        CargoDiscoverCandidate(
            videoID: id, title: "Video \(id)", channelID: channel, channelTitle: "Channel \(channel.suffix(2))",
            publishedAt: now.addingTimeInterval(-ageDays * 86_400), durationSeconds: seconds, viewCount: views,
            thumbnailURL: nil, isLive: live, source: source, boosted: boosted, fetchedAt: now
        )
    }

    private func vid(_ n: Int) -> String { String(format: "vid%08d", n) }
    private func chan(_ n: Int) -> String { "UC" + String(format: "%022d", n) }

    func testEligibilityDropsShortsLiveOldAndExcluded() {
        XCTAssertFalse(CargoDiscoverRanker.isEligible(make("a", seconds: 60), now: now, excluded: []))
        XCTAssertTrue(CargoDiscoverRanker.isEligible(make("a", seconds: 61), now: now, excluded: []))
        XCTAssertFalse(CargoDiscoverRanker.isEligible(make("a", live: true), now: now, excluded: []))
        XCTAssertFalse(CargoDiscoverRanker.isEligible(make("a", ageDays: 61), now: now, excluded: []))
        XCTAssertTrue(CargoDiscoverRanker.isEligible(make("a", ageDays: 59), now: now, excluded: []))
        XCTAssertFalse(CargoDiscoverRanker.isEligible(make("a", source: .trending, ageDays: 8), now: now, excluded: []))
        XCTAssertTrue(CargoDiscoverRanker.isEligible(make("a", source: .trending, ageDays: 6), now: now, excluded: []))
        XCTAssertFalse(CargoDiscoverRanker.isEligible(make("a"), now: now, excluded: ["a"]))
    }

    func testAffinityDecaysWithAThirtyDayHalfLife() {
        let fresh = CargoDiscoverSignal(kind: .finished, videoID: "a", channelID: "c", at: now)
        let old = CargoDiscoverSignal(kind: .finished, videoID: "b", channelID: "c", at: now.addingTimeInterval(-30 * 86_400))
        let affinity = CargoDiscoverRanker.affinities([fresh, old], now: now)
        XCTAssertEqual(affinity["c"] ?? 0, 1.5, accuracy: 0.0001)
    }

    func testSignalWeights() {
        let signals = [
            CargoDiscoverSignal(kind: .played30, channelID: "c", at: now),
            CargoDiscoverSignal(kind: .stoppedEarly, videoID: "x", channelID: "d", at: now),
            CargoDiscoverSignal(kind: .unfollow, channelID: "e", at: now)
        ]
        let affinity = CargoDiscoverRanker.affinities(signals, now: now)
        XCTAssertEqual(affinity["c"] ?? 0, 0.3, accuracy: 0.0001)
        XCTAssertEqual(affinity["d"] ?? 0, -0.5, accuracy: 0.0001)
        XCTAssertEqual(affinity["e"] ?? 0, -1.0, accuracy: 0.0001)
    }

    func testFewerFromChannelHalvesEachTime() {
        let fewer = CargoDiscoverSignal(kind: .fewerFromChannel, videoID: "a", channelID: "c", at: now)
        XCTAssertEqual(CargoDiscoverRanker.channelFactors([fewer])["c"], 0.5)
        XCTAssertEqual(CargoDiscoverRanker.channelFactors([fewer, fewer])["c"], 0.25)
        let video = make("a", channel: "c")
        let plain = CargoDiscoverRanker.score(video, affinity: [:], factors: [:], now: now)
        let halved = CargoDiscoverRanker.score(video, affinity: [:], factors: ["c": 0.5], now: now)
        XCTAssertEqual(halved, plain / 2, accuracy: 0.0001)
    }

    func testFreshnessAndBoost() {
        let young = make("a", ageDays: 0)
        let week = make("b", ageDays: 7)
        let youngScore = CargoDiscoverRanker.score(young, affinity: [:], factors: [:], now: now)
        let weekScore = CargoDiscoverRanker.score(week, affinity: [:], factors: [:], now: now)
        XCTAssertGreaterThan(youngScore, weekScore)
        let seed = make("c", source: .seed)
        let boosted = make("c", source: .seed, boosted: true)
        let difference = CargoDiscoverRanker.score(boosted, affinity: [:], factors: [:], now: now)
            - CargoDiscoverRanker.score(seed, affinity: [:], factors: [:], now: now)
        XCTAssertEqual(difference, CargoDiscoverSource.seed.weight, accuracy: 0.0001)
    }

    func testNotInterestedHidesTheVideoForGood() {
        let signals = [CargoDiscoverSignal(kind: .notInterested, videoID: "a", channelID: "c", at: now.addingTimeInterval(-400 * 86_400))]
        let picks = CargoDiscoverRanker.forYou(
            candidates: [make("a", channel: "c"), make("b", channel: "d")], signals: signals, excluded: [], now: now,
            random: { _ in 0 }
        )
        XCTAssertEqual(picks.map(\.videoID), ["b"])
    }

    private func mixCandidates() -> [CargoDiscoverCandidate] {
        var list: [CargoDiscoverCandidate] = []
        for n in 0..<40 { list.append(make(vid(n), channel: chan(n), source: n % 2 == 0 ? .following : .watched, ageDays: Double(n % 5))) }
        for n in 40..<70 { list.append(make(vid(n), channel: chan(n), source: .featured, ageDays: Double(n % 5))) }
        for n in 70..<120 { list.append(make(vid(n), channel: chan(n), source: n % 2 == 0 ? .trending : .seed, ageDays: Double(n % 5))) }
        return list
    }

    func testForYouFollowsTheShares() {
        // 30 slots: 3 exploration slots, 27 shared. 60/25/15 of 27 is 16, 7 and 4.
        let picks = CargoDiscoverRanker.forYou(
            candidates: mixCandidates(), signals: [], excluded: [], now: now, random: { _ in 0 }
        )
        XCTAssertEqual(picks.count, 30)
        let groups = Dictionary(grouping: picks, by: { $0.source.group })
        XCTAssertEqual(groups[.known]?.count, 16)
        XCTAssertEqual(groups[.adjacent]?.count, 7)
        // 4 from the share plus 3 exploration slots.
        XCTAssertEqual(groups[.new]?.count, 7)
    }

    func testUnusedShareFlowsToTheNextGroup() {
        var list: [CargoDiscoverCandidate] = []
        for n in 0..<3 { list.append(make(vid(n), channel: chan(n), source: .following)) }
        for n in 10..<50 { list.append(make(vid(n), channel: chan(n), source: .featured)) }
        for n in 60..<90 { list.append(make(vid(n), channel: chan(n), source: .trending)) }
        let picks = CargoDiscoverRanker.forYou(candidates: list, signals: [], excluded: [], now: now, random: { _ in 0 })
        let groups = Dictionary(grouping: picks, by: { $0.source.group })
        XCTAssertEqual(groups[.known]?.count, 3)
        XCTAssertEqual(groups[.adjacent]?.count, 20)
    }

    func testDiversityCapsChannelsAndRuns() {
        var list = mixCandidates()
        for n in 200..<210 { list.append(make(vid(n), channel: chan(1), source: .following, ageDays: 0)) }
        let picks = CargoDiscoverRanker.forYou(candidates: list, signals: [], excluded: [], now: now, random: { _ in 0 })
        let first20 = picks.prefix(20)
        XCTAssertLessThanOrEqual(first20.filter { $0.channelID == chan(1) }.count, 2)
        var run = 1
        for (previous, next) in zip(picks, picks.dropFirst()) {
            run = previous.source == next.source ? run + 1 : 1
            XCTAssertLessThanOrEqual(run, 3)
        }
    }

    func testEveryTenthSlotIsExploration() {
        let candidates = mixCandidates()
        let picks = CargoDiscoverRanker.forYou(candidates: candidates, signals: [], excluded: [], now: now, random: { $0 - 1 })
        for slot in [9, 19, 29] {
            XCTAssertEqual(picks[slot].source.group, .new, "slot \(slot)")
        }
        let again = CargoDiscoverRanker.forYou(candidates: candidates, signals: [], excluded: [], now: now, random: { _ in 0 })
        XCTAssertNotEqual(picks[9].videoID, again[9].videoID)
    }

    func testRankingIsDeterministic() {
        let one = CargoDiscoverRanker.forYou(candidates: mixCandidates(), signals: [], excluded: [], now: now, random: { _ in 1 })
        let two = CargoDiscoverRanker.forYou(candidates: mixCandidates().reversed(), signals: [], excluded: [], now: now, random: { _ in 1 })
        XCTAssertEqual(one.map(\.videoID), two.map(\.videoID))
    }

    func testAffinityLiftsAChannel() {
        let loved = chan(7)
        let list = [make("loved000001", channel: loved, ageDays: 5), make("other000001", channel: chan(8), ageDays: 1)]
        let signals = [CargoDiscoverSignal(kind: .finished, videoID: "w", channelID: loved, at: now)]
        let picks = CargoDiscoverRanker.forYou(candidates: list, signals: signals, excluded: [], now: now, random: { _ in 0 })
        XCTAssertEqual(picks.first?.videoID, "loved000001")
    }

    func testRows() {
        let loved = chan(1)
        var list = mixCandidates()
        list.append(CargoDiscoverCandidate(
            videoID: "feat0000001", title: "F", channelID: chan(500), channelTitle: "Near", publishedAt: now.addingTimeInterval(-86_400),
            durationSeconds: 600, viewCount: 10, thumbnailURL: nil, source: .featured, viaChannelID: loved, fetchedAt: now
        ))
        let signals = [CargoDiscoverSignal(kind: .finished, videoID: "w", channelID: loved, at: now)]
        let rows = CargoDiscoverRanker.rows(
            candidates: list, signals: signals, excluded: [], channelTitles: [loved: "Loved"], now: now, random: { _ in 0 }
        )
        XCTAssertEqual(rows.map(\.id), ["for-you", "following", "because-\(loved)", "trending", "picked"])
        XCTAssertEqual(rows.first { $0.id == "because-\(loved)" }?.title, "Because you watched Loved")
        let following = rows.first { $0.id == "following" }?.items.compactMap { $0.hit.publishedAt } ?? []
        XCTAssertEqual(following, following.sorted(by: >))
        XCTAssertTrue(rows.allSatisfy { $0.items.count <= 20 })
    }

    func testHiddenVideoLeavesEveryRow() {
        let signals = [CargoDiscoverSignal(kind: .notInterested, videoID: vid(0), channelID: chan(0), at: now)]
        let rows = CargoDiscoverRanker.rows(
            candidates: mixCandidates(), signals: signals, excluded: [], channelTitles: [:], now: now, random: { _ in 0 }
        )
        XCTAssertFalse(rows.contains { $0.items.contains { $0.videoID == vid(0) } })
    }

    func testBudgetRollsAtPacificMidnight() {
        var budget = CargoYouTubeDiscoverBudget()
        budget.roll(now: now)
        XCTAssertTrue(budget.canSpend(1_500))
        budget.spend(1_450)
        XCTAssertFalse(budget.canSpend(100))
        XCTAssertTrue(budget.canSpend(50))
        budget.roll(now: now.addingTimeInterval(3_600))
        XCTAssertEqual(budget.used, 1_450)
        budget.roll(now: CargoYouTubeQuota.nextReset(after: now).addingTimeInterval(1))
        XCTAssertEqual(budget.used, 0)
        XCTAssertEqual(CargoYouTubeDiscoverPlan.dailyBudgetUnits, 1_500)
    }

    func testSignalLogDedupesAndPrunes() {
        var log = CargoDiscoverSignalLog()
        XCTAssertTrue(log.record(CargoDiscoverSignal(kind: .finished, videoID: "a", channelID: "c", at: now)))
        XCTAssertFalse(log.record(CargoDiscoverSignal(kind: .finished, videoID: "a", channelID: "c", at: now)))
        XCTAssertTrue(log.record(CargoDiscoverSignal(kind: .fewerFromChannel, videoID: "a", channelID: "c", at: now)))
        XCTAssertTrue(log.record(CargoDiscoverSignal(kind: .fewerFromChannel, videoID: "a", channelID: "c", at: now)))
        log.record(CargoDiscoverSignal(kind: .played30, videoID: "old", channelID: "c", at: now.addingTimeInterval(-200 * 86_400)))
        log.prune(now: now)
        XCTAssertFalse(log.signals.contains { $0.videoID == "old" })
        XCTAssertEqual(log.signals.count, 3)
    }

    func testFeedbackActionNames() {
        XCTAssertEqual(CargoYouTubeFeedbackAction(cliName: "not-interested"), .notInterested)
        XCTAssertEqual(CargoYouTubeFeedbackAction(cliName: "fewer-channel"), .fewerFromChannel)
        XCTAssertEqual(CargoYouTubeFeedbackAction(cliName: "more"), .moreLikeThis)
        XCTAssertNil(CargoYouTubeFeedbackAction(cliName: "x"))
        XCTAssertEqual(CargoYouTubeFeedbackAction.fewerFromChannel.title, "Fewer from This Channel")
    }

    func testFeedParser() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
         <title>A channel</title>
         <author><name>A channel</name></author>
         <entry>
          <id>yt:video:dQw4w9WgXcQ</id>
          <yt:videoId>dQw4w9WgXcQ</yt:videoId>
          <yt:channelId>UCuAXFkgsw1L7xaCfnd5JJOw</yt:channelId>
          <title>First &amp; best</title>
          <author><name>A channel</name></author>
          <published>2026-12-01T10:00:00+00:00</published>
          <media:group><media:thumbnail url="https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg" width="480" height="360"/>
           <media:community><media:statistics views="4200"/></media:community></media:group>
         </entry>
         <entry><yt:videoId>bad</yt:videoId><title>Bad</title><published>2026-12-01T10:00:00+00:00</published></entry>
        </feed>
        """
        let entries = CargoYouTubeFeed.parse(Data(xml.utf8))
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].videoID, "dQw4w9WgXcQ")
        XCTAssertEqual(entries[0].title, "First & best")
        XCTAssertEqual(entries[0].channelID, "UCuAXFkgsw1L7xaCfnd5JJOw")
        XCTAssertEqual(entries[0].channelTitle, "A channel")
        XCTAssertEqual(entries[0].viewCount, 4200)
        XCTAssertEqual(entries[0].thumbnailURL, "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
        XCTAssertTrue(CargoYouTubeFeed.parse(Data("nope".utf8)).isEmpty)
    }

    func testUploadsPlaylistFollowsFromChannelID() {
        XCTAssertEqual(CargoYouTubeFeed.uploadsPlaylistID(channelID: "UCuAXFkgsw1L7xaCfnd5JJOw"), "UUuAXFkgsw1L7xaCfnd5JJOw")
        XCTAssertNil(CargoYouTubeFeed.uploadsPlaylistID(channelID: "nope"))
        XCTAssertNil(CargoYouTubeFeed.url(channelID: "nope"))
    }
}
