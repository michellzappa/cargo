import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoAudienceTests: XCTestCase {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private let day = Date().addingTimeInterval(-86_400)

    private let show = CargoPersonalTitle(mediaType: .tv, tmdbID: 100, imdbID: nil, title: "Show", year: 2020)

    private func libraryShow() -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "show:fixture", kind: .show, title: "Show", year: 2020, relativePath: "TV Shows/Show",
            sizeBytes: 1, addedAt: day, seasonCount: 1, episodeCount: 4, episodes: [1: [1, 2, 3, 4]],
            metadata: CargoRemoteTitleMetadata(
                tmdbID: 100, mediaType: "tv", posterURL: nil, overview: nil, rating: nil, externalURL: "https://x.test",
                episodeCounts: [1: 4]
            )
        )
    }

    private func watched(_ episode: Int, by audiences: [CargoAudienceID]) -> CargoPersonalMediaEntry {
        var entry = CargoPersonalMediaEntry(
            title: show, episode: .init(season: 1, episode: episode), isWatched: true, updatedAt: day
                .addingTimeInterval(Double(episode))
        )
        for audience in audiences { entry.markWatched(by: audience) }
        if !audiences.contains(.me) { entry.clearWatched(by: .me) }
        return entry
    }

    private func snapshot(
        entries: [CargoPersonalMediaEntry] = [], progress: [CargoRemotePlaybackProgress] = [],
        titleAudiences: [String: CargoAudienceID] = [:]
    ) throws -> CargoRemoteSnapshot {
        let catalog = CargoPersonalCatalog(entries: entries, titleAudiences: titleAudiences)
        let parts = [
            #""generatedAt":"2026-12-01T10:00:00Z","lastUpdated":"2026-12-01T10:00:00Z""#,
            #""putIO":{"connected":true,"status":"ok"},"chill":{"connected":false,"status":"off""#
                + #"},"remoteFolderID":0,"remoteFolderName":"r","canGoBackRemoteFolder":false"#,
            #""transfers":[],"files":[],"mediaFiles":[],"syncJobs":[],"watchlist":[],"history":[]"#,
            #""chillSearch":{"query":"","status":"","results":[]},"watchlistStatus":"x""#,
            #""library":\#(String(decoding: try encoder.encode([libraryShow()]), as: UTF8.self))"#,
            #""personalCatalog":\#(String(decoding: try encoder.encode(catalog), as: UTF8.self))"#,
            #""playbackProgress":\#(String(decoding: try encoder.encode(progress), as: UTF8.self))"#
        ]
        return try decoder.decode(CargoRemoteSnapshot.self, from: Data("{\(parts.joined(separator: ","))}".utf8))
    }

    private func saved(_ episode: Int, _ position: Double, _ audience: CargoAudienceID) -> CargoRemotePlaybackProgress {
        CargoRemotePlaybackProgress(
            libraryItemID: "show:fixture", season: 1, episode: episode, positionSeconds: position,
            durationSeconds: 3_000, updatedAt: Date(), audience: audience
        )
    }

    // MARK: Migration

    func testOldCatalogDecodesAsMe() throws {
        let json = #"""
        {"entries":[{"title":{"mediaType":"tv","tmdbID":100,"title":"Show"},"episode":{"season":1,"episode":1},"isWatched":true,"updatedAt":"2026-11-01T10:00:00Z"},
                    {"title":{"mediaType":"tv","tmdbID":100,"title":"Show"},"episode":{"season":1,"episode":2},"isWatched":false,"updatedAt":"2026-11-01T10:00:00Z"}],
         "viewingHistory":[{"id":"00000000-0000-0000-0000-000000000001","title":{"mediaType":"tv","tmdbID":100,"title":"Show"},
                            "episode":{"season":1,"episode":1},"watchedAt":"2026-11-01T10:00:00Z","source":"playback"}]}
        """#
        let catalog = try decoder.decode(CargoPersonalCatalog.self, from: Data(json.utf8))
        XCTAssertEqual(catalog.entries[0].audiences, [.me])
        XCTAssertEqual(catalog.entries[0].isWatched, true)
        XCTAssertEqual(catalog.entries[1].audiences, [])
        XCTAssertEqual(catalog.viewingHistory[0].audience, .me)
        XCTAssertTrue(catalog.titleAudiences.isEmpty)
        XCTAssertTrue(catalog.people.isEmpty)
        XCTAssertEqual(catalog.household.map(\.id), [.me, .partner])
        XCTAssertTrue(catalog.isWatched(show, episode: .init(season: 1, episode: 1)))
        XCTAssertTrue(catalog.hasWatched(show, episode: .init(season: 1, episode: 1), by: .me))
        XCTAssertFalse(catalog.hasWatched(show, episode: .init(season: 1, episode: 1), by: .together))
        // Writing it back and reading it again loses nothing.
        XCTAssertEqual(try decoder.decode(CargoPersonalCatalog.self, from: try encoder.encode(catalog)), catalog)
    }

    func testOldProgressDecodesAsMeAndKeepsItsKey() throws {
        let json = #"{"libraryItemID":"show:fixture","season":1,"episode":2,"positionSeconds":10,"durationSeconds":100,"updatedAt":"2026-11-01T10:00:00Z"}"#
        let progress = try decoder.decode(CargoRemotePlaybackProgress.self, from: Data(json.utf8))
        XCTAssertEqual(progress.audience, .me)
        XCTAssertEqual(progress.id, "show:fixture:S01E02")
        XCTAssertFalse(String(decoding: try encoder.encode(progress), as: UTF8.self).contains("audience"))
        var together = saved(2, 10, .together)
        together = CargoRemotePlaybackProgress(libraryItemID: together.libraryItemID, season: 1, episode: 2, positionSeconds: 10, durationSeconds: 3_000, updatedAt: Date(timeIntervalSince1970: 1_800_000_000), audience: .together)
        XCTAssertEqual(together.id, "show:fixture:S01E02@me+partner")
        XCTAssertEqual(try decoder.decode(CargoRemotePlaybackProgress.self, from: try encoder.encode(together)), together)
        let movie = CargoRemotePlaybackProgress(libraryItemID: "movie:x", positionSeconds: 1, durationSeconds: nil, updatedAt: day, audience: .together)
        XCTAssertEqual(movie.id, "movie:x@me+partner")
    }

    func testOldSessionAndPlayerStateDecodeAsMe() throws {
        let session = #"{"id":"s","title":"T","playbackURL":"/x","expiresAt":"2026-11-01T10:00:00Z","mode":"direct","containerFormat":"mp4","subtitleTracks":[]}"#
        XCTAssertEqual(try decoder.decode(CargoRemotePlaybackSession.self, from: Data(session.utf8)).audience, .me)
        let request = try decoder.decode(CargoRemotePlaybackSessionRequest.self, from: Data(#"{"libraryItemID":"a"}"#.utf8))
        XCTAssertNil(request.audience)
    }

    func testAudienceIDValidation() throws {
        XCTAssertTrue(CargoAudienceID.together.isValid)
        XCTAssertFalse(CargoAudienceID(rawValue: "").isValid)
        XCTAssertFalse(CargoAudienceID(rawValue: "Bad Name").isValid)
        XCTAssertFalse(CargoAudienceID(rawValue: String(repeating: "a", count: 33)).isValid)
        XCTAssertFalse(CargoAudienceID(rawValue: "friends").isKnown)
        XCTAssertThrowsError(try decoder.decode([CargoAudienceID].self, from: Data(#"["BAD!"]"#.utf8)))
        XCTAssertEqual(CargoAudienceID(parsing: "Partner"), .partner)
        XCTAssertNil(CargoAudienceID(parsing: "x"))
        XCTAssertEqual([CargoAudienceID.together, .partner, .me].sorted(), [.me, .partner, .together])
    }

    // MARK: Entries

    func testEntryAudiencesFollowIsWatched() {
        var entry = CargoPersonalMediaEntry(title: show, episode: nil, isWatched: nil, updatedAt: day)
        XCTAssertEqual(entry.audiences, [])
        entry.markWatched(by: .together)
        XCTAssertEqual(entry.isWatched, true)
        XCTAssertEqual(entry.audiences, [.together])
        entry.markWatched(by: .me)
        XCTAssertEqual(entry.audiences, [.me, .together])
        entry.clearWatched(by: .me)
        XCTAssertEqual(entry.isWatched, true)
        entry.clearWatched(by: .together)
        XCTAssertEqual(entry.isWatched, false)
        XCTAssertEqual(entry.audiences, [])
        entry.markWatched(by: .me)
        entry.markWatched(by: .together)
        entry.clearWatched(by: nil)
        XCTAssertEqual(entry.isWatched, false)
        entry.isWatched = true
        XCTAssertEqual(entry.audiences, [.me])
    }

    // MARK: Up Next and resume

    func testSoloViewingNeverAdvancesTogether() throws {
        let both = try snapshot(entries: [watched(1, by: [.me, .together]), watched(2, by: [.me])])
        let item = libraryShow()
        XCTAssertEqual(both.nextUp(for: item, audience: .me).episode, .init(season: 1, episode: 3))
        XCTAssertEqual(both.nextUp(for: item, audience: .together).episode, .init(season: 1, episode: 2))
        XCTAssertTrue(both.isWatched(item, episode: .init(season: 1, episode: 2)))
        XCTAssertFalse(both.isWatched(item, episode: .init(season: 1, episode: 2), audience: .together))
    }

    func testTogetherViewingAdvancesMe() throws {
        let snap = try snapshot(entries: [watched(1, by: [.together]), watched(2, by: [.together])])
        let item = libraryShow()
        XCTAssertEqual(snap.nextUp(for: item, audience: .me).episode, .init(season: 1, episode: 3))
        XCTAssertEqual(snap.nextUp(for: item, audience: .together).episode, .init(season: 1, episode: 3))
    }

    func testUnseenShowStartsAtTheFirstEpisodeForEveryAudience() throws {
        let snap = try snapshot()
        XCTAssertEqual(snap.nextUp(for: libraryShow(), audience: .me).episode, .init(season: 1, episode: 1))
        XCTAssertEqual(snap.nextUp(for: libraryShow(), audience: .together).episode, .init(season: 1, episode: 1))
    }

    func testResumePositionIsPerAudience() throws {
        let snap = try snapshot(progress: [saved(2, 600, .together), saved(1, 100, .me)])
        let item = libraryShow()
        let me = snap.nextUp(for: item, audience: .me)
        let together = snap.nextUp(for: item, audience: .together)
        XCTAssertEqual(me.episode, .init(season: 1, episode: 1))
        XCTAssertEqual(me.resumePosition, 100)
        XCTAssertEqual(together.episode, .init(season: 1, episode: 2))
        XCTAssertEqual(together.resumePosition, 600)
    }

    func testContinueRowsListOnlyTitlesWithOwnActivity() throws {
        let togetherOnly = try snapshot(entries: [watched(1, by: [.together])])
        XCTAssertTrue(togetherOnly.continueWatching.isEmpty)
        XCTAssertEqual(togetherOnly.continueTogether.first?.nextUp.episode, .init(season: 1, episode: 2))
        XCTAssertEqual(togetherOnly.continueTogether.first?.audience, .together)

        let solo = try snapshot(entries: [watched(1, by: [.me])])
        XCTAssertEqual(solo.continueWatching.first?.nextUp.episode, .init(season: 1, episode: 2))
        XCTAssertTrue(solo.continueTogether.isEmpty)

        let resume = try snapshot(progress: [saved(1, 300, .together)])
        XCTAssertTrue(resume.continueWatching.isEmpty)
        XCTAssertEqual(resume.continueTogether.first?.progress?.positionSeconds, 300)
    }

    // MARK: Choice

    func testAudienceChoice() throws {
        let item = libraryShow()
        XCTAssertEqual(try snapshot().audienceChoice(for: item), .use(.me))
        XCTAssertEqual(try snapshot(entries: [watched(1, by: [.me])]).audienceChoice(for: item), .use(.me))
        XCTAssertEqual(try snapshot(entries: [watched(1, by: [.together])]).audienceChoice(for: item), .ask)
        XCTAssertEqual(try snapshot(progress: [saved(1, 60, .together)]).audienceChoice(for: item), .ask)
        let key = try XCTUnwrap(show.key)
        let remembered = try snapshot(entries: [watched(1, by: [.together])], titleAudiences: [key: .me])
        XCTAssertEqual(remembered.audienceChoice(for: item), .use(.me))
        XCTAssertEqual(remembered.defaultAudience(for: item), .me)
        let together = try snapshot(titleAudiences: [key: .together])
        XCTAssertEqual(together.defaultAudience(for: item), .together)
    }

    func testProgressLinesAppearOnlyWithTogetherActivity() throws {
        let item = libraryShow()
        XCTAssertEqual(try snapshot(entries: [watched(1, by: [.me])]).progressLines(for: item), [])
        let both = try snapshot(entries: [watched(1, by: [.me, .together]), watched(2, by: [.me])], progress: [saved(3, 754, .me)])
        XCTAssertEqual(both.progressLines(for: item), ["Me: Resume S1 E3 at 12:34", "Me & Partner: Next S1 E2"])
    }

    func testScreenAudienceIsTheTitlesChoiceElseTheCurrentOne() throws {
        let item = libraryShow()
        let key = try XCTUnwrap(show.key)
        XCTAssertEqual(try snapshot().playAudience(for: item, current: .together), .together)
        XCTAssertEqual(try snapshot().playAudience(for: item, current: .me), .me)
        XCTAssertEqual(try snapshot(titleAudiences: [key: .me]).playAudience(for: item, current: .together), .me)
        XCTAssertEqual(try snapshot(titleAudiences: [key: .together]).playAudience(for: item, current: .me), .together)
    }

    // MARK: Commands and words

    func testPlayerActionCarriesTheAudience() throws {
        let play = CargoRemotePlayerAction.play(libraryItemID: "a", season: 1, episode: 2, startAt: nil, audience: .together)
        let data = try encoder.encode(play)
        XCTAssertEqual(try decoder.decode(CargoRemotePlayerAction.self, from: data), play)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"audience":"me+partner","episode":2,"libraryItemID":"a","season":1,"type":"play"}"#)
        let old = try decoder.decode(CargoRemotePlayerAction.self, from: Data(#"{"type":"play","libraryItemID":"a"}"#.utf8))
        XCTAssertEqual(old, .play(libraryItemID: "a", season: nil, episode: nil, startAt: nil))
        let switching = CargoRemotePlayerAction.setAudience(.me)
        XCTAssertEqual(try decoder.decode(CargoRemotePlayerAction.self, from: try encoder.encode(switching)), switching)
    }

    func testCatalogChangesRoundTripAndOldChangesDecode() throws {
        let id = UUID()
        let change = CargoPersonalCatalogChange.setWatched(title: show, episode: nil, watched: true, requestID: id, audience: .together)
        XCTAssertEqual(try decoder.decode(CargoPersonalCatalogChange.self, from: try encoder.encode(change)), change)
        let old = try encoder.encode(CargoPersonalCatalogChange.setWatched(title: show, episode: nil, watched: false, requestID: id))
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("audience"))
        XCTAssertEqual(
            try decoder.decode(CargoPersonalCatalogChange.self, from: old),
            .setWatched(title: show, episode: nil, watched: false, requestID: id, audience: nil)
        )
        let remember = CargoPersonalCatalogChange.setDefaultAudience(title: show, audience: nil)
        XCTAssertEqual(try decoder.decode(CargoPersonalCatalogChange.self, from: try encoder.encode(remember)), remember)
    }

    func testNames() {
        let none = CargoAudienceNames()
        XCTAssertEqual(none.name(for: .together), "Me & Partner")
        XCTAssertEqual(none.continueRowTitle(for: .together), "Continue Together")
        XCTAssertEqual(none.continueRowTitle(for: .partner), "Continue as Partner")
        XCTAssertEqual(none.toggleTitle, "Watch together")
        XCTAssertEqual(none.initials(for: .together), "M+P")
        let anna = CargoAudienceNames(people: [.init(id: .me, name: "Mz"), .init(id: .partner, name: "Anna")])
        XCTAssertEqual(anna.name(for: .together), "Mz & Anna")
        XCTAssertEqual(anna.continueRowTitle(for: .partner), "Continue as Anna")
        XCTAssertEqual(anna.continueRowTitle(for: .me), "Continue Watching")
        XCTAssertEqual(CargoPerson.cleaned(String(repeating: "x", count: 99))?.count, 40)
        XCTAssertNil(CargoPerson.cleaned("  "))
    }

    func testAudienceIDsAreSetsOfPeople() throws {
        XCTAssertEqual(CargoAudienceID(people: [.partner, .me]), .together)
        XCTAssertEqual(CargoAudienceID.together.rawValue, "me+partner")
        XCTAssertEqual(CargoAudienceID.me.keySuffix, "")
        XCTAssertEqual(CargoAudienceID.partner.keySuffix, "@partner")
        XCTAssertTrue(CargoAudienceID.together.isSuperset(of: .partner))
        XCTAssertFalse(CargoAudienceID.me.isSuperset(of: .together))
        XCTAssertFalse(CargoAudienceID(rawValue: "partner+me").isValid)
        XCTAssertThrowsError(try decoder.decode(CargoAudienceID.self, from: Data(#""Bad ID""#.utf8)))
    }

    func testChipCycle() {
        XCTAssertEqual(CargoAudienceID.me.next(), .partner)
        XCTAssertEqual(CargoAudienceID.partner.next(), .together)
        XCTAssertEqual(CargoAudienceID.together.next(), .me)
        // An iPhone owned by the partner cycles the partner and both.
        XCTAssertEqual(CargoAudienceID.partner.next(owner: .partner), .together)
        XCTAssertEqual(CargoAudienceID.together.next(owner: .partner), .partner)
    }

    func testWatchedRulePerViewer() {
        var catalog = CargoPersonalCatalog()
        catalog.setWatchedTest(show, by: .together)
        XCTAssertTrue(catalog.isWatched(show, for: .me))
        XCTAssertTrue(catalog.isWatched(show, for: .partner))
        XCTAssertTrue(catalog.hasSeen(show, as: .me))
        XCTAssertTrue(catalog.hasSeen(show, as: .partner))
        var solo = CargoPersonalCatalog()
        solo.setWatchedTest(show, by: .me)
        XCTAssertFalse(solo.isWatched(show, for: .partner))
        XCTAssertFalse(solo.hasSeen(show, as: .together))
        XCTAssertFalse(solo.hasSeen(show, as: .partner))
        XCTAssertTrue(solo.isWatched(show, for: .together))
        XCTAssertTrue(solo.isWatched(show, for: nil))
    }
}

private extension CargoPersonalCatalog {
    mutating func setWatchedTest(_ title: CargoPersonalTitle, by audience: CargoAudienceID) {
        var entry = CargoPersonalMediaEntry(title: title, episode: nil, isWatched: false, updatedAt: Date())
        entry.markWatched(by: audience)
        entries.append(entry)
    }
}
