import XCTest
@testable import CargoRemoteKit

final class CargoStatusRegistryTests: XCTestCase {
    func testEveryLabelHasText() {
        for step in CargoPipelineStep.allSteps {
            XCTAssertFalse(step.label.text.isEmpty, "\(step)")
        }
        for label in CargoStatusLabel.fixed {
            XCTAssertFalse(label.text.isEmpty)
        }
    }

    func testOneWordPerStep() {
        let texts = CargoPipelineStep.allSteps.map(\.label.text)
        XCTAssertEqual(Set(texts).count, texts.count, "two steps share a word")
        let fixed = CargoStatusLabel.fixed.map(\.text)
        XCTAssertEqual(Set(fixed).count, fixed.count, "two fixed labels share a word")
        XCTAssertTrue(Set(texts).isDisjoint(with: fixed), "a fixed label repeats a pipeline word")
    }

    func testOneToneForOneWord() {
        var tones: [String: CargoStatusTone] = [:]
        for label in CargoPipelineStep.allSteps.map(\.label) + CargoStatusLabel.fixed {
            if let tone = tones[label.text] { XCTAssertEqual(tone, label.tone, label.text) }
            tones[label.text] = label.tone
        }
    }

    func testPercent() {
        XCTAssertEqual(CargoPipelineStep.downloading(percent: 42).label.text, "Downloading 42%")
        XCTAssertEqual(CargoPipelineStep.transferring(percent: 7).label.text, "Transferring 7%")
        XCTAssertEqual(CargoPipelineStep.downloading(percent: nil).label.text, "Downloading")
        XCTAssertEqual(CargoPipelineStep.percent(0.424), 42)
        XCTAssertEqual(CargoPipelineStep.percent(1.5), 100)
        XCTAssertNil(CargoPipelineStep.percent(nil))
        XCTAssertEqual(CargoPipelineStep.downloading(percent: 42).withoutPercent, .downloading(percent: nil))
        XCTAssertEqual(CargoPipelineStep.downloading(percent: 42).label.tone, .info)
    }

    func testJourneyOrder() {
        let order = CargoWatchlistProgress.journey.map(\.step.journeyOrder)
        XCTAssertEqual(order, order.sorted())
        XCTAssertLessThan(CargoPipelineStep.wanted.journeyOrder, CargoPipelineStep.inLibrary.journeyOrder)
    }

    func testTransferStatus() {
        XCTAssertEqual(CargoRemoteTransferStatus.waiting.badge.text, "Waiting")
        XCTAssertEqual(CargoRemoteTransferStatus.downloading.badge.text, "Transferring")
        XCTAssertEqual(CargoRemoteTransferStatus.seeding.badge.text, "Seeding")
        XCTAssertEqual(CargoRemoteTransferStatus.completed.badge, CargoPipelineStep.completed.label)
        XCTAssertEqual(CargoRemoteTransferStatus.failed.badge.tone, .failure)
        XCTAssertEqual(CargoRemoteTransferStatus.cancelled.badge.text, "Cancelled")
        XCTAssertEqual(CargoRemoteTransferStatus.unknown.badge.text, "Unknown")
    }

    func testLocalSyncStatus() {
        XCTAssertEqual(CargoRemoteLocalSyncStatus.queued.badge.text, "Waiting")
        XCTAssertEqual(CargoRemoteLocalSyncStatus.downloading.badge.text, "Downloading")
        XCTAssertEqual(CargoRemoteLocalSyncStatus.importing.badge.text, "Downloading")
        XCTAssertEqual(CargoRemoteLocalSyncStatus.needsReview.badge.text, "In Inbox")
        XCTAssertEqual(CargoRemoteLocalSyncStatus.needsReview.badge.tone, .highlight)
        XCTAssertEqual(CargoRemoteLocalSyncStatus.completed.badge.text, "Completed")
        XCTAssertEqual(CargoRemoteLocalSyncStatus.failed.badge.text, "Failed")
    }

    func testDownloadJob() {
        func job(_ state: CargoDownloadJobState, progress: Double? = nil) -> CargoDownloadJob {
            CargoDownloadJob(id: "j", sourceID: "youtube", title: "t", state: state, progress: progress)
        }
        XCTAssertEqual(job(.queued).badge.text, "Waiting")
        XCTAssertEqual(job(.running, progress: 0.5).badge.text, "Downloading")
        XCTAssertEqual(job(.running, progress: 0.5).step, .downloading(percent: 50))
        XCTAssertEqual(job(.done).badge.text, "Completed")
        XCTAssertEqual(job(.failed).badge.text, "Failed")
        XCTAssertEqual(job(.done).badge, CargoRemoteTransferStatus.completed.badge, "a job row and a Put.io row agree")
    }

    func testWatchlistProgress() {
        let words = Dictionary(uniqueKeysWithValues: CargoWatchlistProgress.journey.map { ($0, $0.badge.text) })
        XCTAssertEqual(words[.wanted], "Wanted")
        XCTAssertEqual(words[.submissionUncertain], "Unconfirmed")
        XCTAssertEqual(words[.transferring], "Transferring")
        XCTAssertEqual(words[.available], "Available")
        XCTAssertEqual(words[.syncing], "Downloading")
        XCTAssertEqual(words[.inInbox], "In Inbox")
        XCTAssertEqual(words[.inLibrary], "In Library")
        XCTAssertEqual(words[.libraryOffline], "Library Offline")
        XCTAssertEqual(words[.failed], "Failed")
        XCTAssertEqual(CargoWatchlistProgress.journey.count, 9)
        XCTAssertEqual(CargoWatchlistProgress.journey.filter(\.isOnItsWay), [.transferring, .available, .syncing, .inInbox])
    }

    func testTitleStage() {
        XCTAssertNil(CargoTitleStage.none.badge)
        XCTAssertEqual(CargoTitleStage.unconfirmed.badge?.text, "Unconfirmed")
        XCTAssertEqual(CargoTitleStage.sentToPutIO.badge?.text, "Transferring")
        XCTAssertEqual(CargoTitleStage.downloading(progress: 0.4).badge?.text, "Transferring 40%")
        XCTAssertEqual(CargoTitleStage.copying(progress: 0.42).badge?.text, "Downloading 42%")
        XCTAssertEqual(CargoTitleStage.copying(progress: nil).badge?.text, "Downloading")
        XCTAssertEqual(CargoTitleStage.needsReview.badge?.text, "In Inbox")
        XCTAssertEqual(CargoTitleStage.failed(message: "x").badge?.text, "Failed")
        XCTAssertEqual(CargoTitleStage.ready(libraryItemID: "a").badge?.text, "In Library")
    }

    func testYouTubeGetState() {
        let queued = CargoDownloadJob(id: "youtube-x", sourceID: "youtube", title: "t", state: .queued)
        let running = CargoDownloadJob(id: "youtube-x", sourceID: "youtube", title: "t", state: .running, progress: 0.42)
        XCTAssertNil(CargoYouTubeGetState.available.badge)
        XCTAssertEqual(CargoYouTubeGetState.available.label, "Get")
        XCTAssertEqual(CargoYouTubeGetState.inProgress(queued).label, "Waiting")
        XCTAssertEqual(CargoYouTubeGetState.inProgress(running).label, "Downloading 42%")
        XCTAssertEqual(CargoYouTubeGetState.inLibrary(libraryItemID: "v").badge, CargoPipelineStep.inLibrary.label)
    }

    func testScheduleAndSubscription() {
        XCTAssertEqual(CargoRemoteScheduleStatus.scheduled.badge.text, "Scheduled")
        XCTAssertEqual(CargoRemoteScheduleStatus.waitingForRelease.badge.text, "Waiting for Release")
        XCTAssertEqual(CargoRemoteScheduleStatus.queued.badge.text, "Transferring")
        XCTAssertEqual(CargoRemoteScheduleStatus.downloaded.badge.text, "Completed")
        XCTAssertEqual(CargoRemoteScheduleStatus.inLibrary.badge.text, "In Library")
        XCTAssertEqual(CargoRemoteScheduleStatus.skipped.badge.text, "Skipped")
        XCTAssertEqual(CargoRemoteScheduleStatus.dateUnknown.badge.text, "Date Not Announced")
        XCTAssertEqual(CargoRemoteScheduleStatus.ended.badge.text, "Ended")
        XCTAssertEqual(CargoRemoteScheduleStatus.unavailable.badge.text, "Schedule Unavailable")
    }

    func testTheaterShareStatus() {
        XCTAssertEqual(CargoRemoteTheaterShareStatus.active.badge.text, "Active")
        XCTAssertEqual(CargoRemoteTheaterShareStatus.expired.badge.text, "Expired")
        XCTAssertEqual(CargoRemoteTheaterShareStatus.viewLimitReached.badge.text, "Views Used")
        XCTAssertEqual(CargoRemoteTheaterShareStatus.revoked.badge.tone, .failure)
        XCTAssertEqual(CargoRemoteTheaterShareStatus.fileMissing.badge.text, "File Missing")
    }

    func testEpisodeStatus() {
        func status(aired: Bool, ledger: String? = nil, libraryItemID: String? = nil, owned: Bool = false) -> CargoEpisodeStatus {
            CargoEpisodeStatus(
                episode: CargoIMDbLiteEpisode(
                    seasonNumber: 1, episodeNumber: 1, title: "E", libraryItemID: libraryItemID, ledgerState: ledger,
                    isAired: aired
                ),
                isOwnedInLibrary: owned
            )
        }
        XCTAssertEqual(status(aired: true, libraryItemID: "a"), .inLibrary)
        XCTAssertEqual(status(aired: false, owned: true), .inLibrary)
        XCTAssertEqual(status(aired: false), .upcoming)
        XCTAssertEqual(status(aired: true, ledger: "skipped"), .skipped)
        XCTAssertEqual(status(aired: true), .missing)
        XCTAssertEqual(CargoEpisodeStatus.inLibrary.badge, CargoPipelineStep.inLibrary.label)
        XCTAssertEqual(CargoEpisodeStatus.missing.badge.text, "Missing")
    }

    func testWatchlistPhrase() {
        XCTAssertEqual(CargoTitleBadge.onWatchlist.label, CargoStatusLabel.onWatchlist.text)
        XCTAssertEqual(CargoStatusLabel.onWatchlist.text, "On Watchlist")
        XCTAssertEqual(CargoTitleBadge.inLibrary.label, "In Library")
    }
}
