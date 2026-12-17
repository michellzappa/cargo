import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoRemotePlayerTests: XCTestCase {
    private let screenID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    private let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    func testPlayerStateFixtureDecodes() throws {
        let json = #"""
        {
          "screenID":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
          "screenName":"Living Room",
          "platform":"tvOS",
          "status":"playing",
          "libraryItemID":"show:fixture",
          "title":"Fixture",
          "season":1,
          "episode":2,
          "positionSeconds":61.5,
          "durationSeconds":3000,
          "subtitleTrackID":"sub-en",
          "audioTrackID":"aud-1",
          "subtitleTracks":[{"id":"sub-en","label":"English","language":"en","source":"sidecar"}],
          "audioTracks":[{"id":"aud-1","label":"English 5.1","language":"en"}],
          "inFront":false,
          "updatedAt":"2026-12-01T10:00:00Z"
        }
        """#
        let state = try decoder.decode(CargoRemotePlayerState.self, from: Data(json.utf8))
        XCTAssertEqual(state.screenID, screenID)
        XCTAssertEqual(state.status, .playing)
        XCTAssertFalse(state.inFront)
        XCTAssertEqual(state.season, 1)
        XCTAssertEqual(state.subtitleTracks.first?.source, .sidecar)
        XCTAssertEqual(state.audioTracks.first?.id, "aud-1")
        let roundTrip = try decoder.decode(CargoRemotePlayerState.self, from: encoder.encode(state))
        XCTAssertEqual(roundTrip, state)
    }

    func testPlayerStateDecodesMinimalIdleState() throws {
        let json = #"{"screenID":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE","screenName":"TV","platform":"tvOS","status":"idle","updatedAt":"2026-12-01T10:00:00Z"}"#
        let state = try decoder.decode(CargoRemotePlayerState.self, from: Data(json.utf8))
        XCTAssertEqual(state.status, .idle)
        XCTAssertNil(state.libraryItemID)
        XCTAssertEqual(state.positionSeconds, 0)
        XCTAssertTrue(state.inFront)
        XCTAssertTrue(state.subtitleTracks.isEmpty)
        XCTAssertTrue(state.audioTracks.isEmpty)
    }

    func testEveryStatusRawValueIsStable() {
        let raw = ["idle", "loading", "playing", "paused", "ended", "failed"]
        for value in raw {
            XCTAssertNotNil(CargoRemotePlayerStatus(rawValue: value), value)
        }
    }

    func testEveryActionEncodesStableKeysAndRoundTrips() throws {
        let fixtures: [(CargoRemotePlayerAction, String)] = [
            (.play(libraryItemID: "show:fixture", season: 1, episode: 2, startAt: 30), #"{"episode":2,"libraryItemID":"show:fixture","season":1,"startAt":30,"type":"play"}"#),
            (.play(libraryItemID: "movie:fixture", season: nil, episode: nil, startAt: nil), #"{"libraryItemID":"movie:fixture","type":"play"}"#),
            (.pause, #"{"type":"pause"}"#),
            (.resume, #"{"type":"resume"}"#),
            (.seek(seconds: 90.5), #"{"seconds":90.5,"type":"seek"}"#),
            (.skip(seconds: -10), #"{"seconds":-10,"type":"skip"}"#),
            (.setSubtitle(trackID: "sub-en"), #"{"trackID":"sub-en","type":"setSubtitle"}"#),
            (.setSubtitle(trackID: nil), #"{"type":"setSubtitle"}"#),
            (.setAudio(trackID: "aud-1"), #"{"trackID":"aud-1","type":"setAudio"}"#),
            (.nextEpisode, #"{"type":"nextEpisode"}"#),
            (.stop, #"{"type":"stop"}"#),
            (.sleepTimer(.minutes(30)), #"{"timer":{"minutes":30,"mode":"minutes"},"type":"sleepTimer"}"#),
            (.sleepTimer(.endOfItem), #"{"timer":{"mode":"endOfItem"},"type":"sleepTimer"}"#),
            (.sleepTimer(.off), #"{"timer":{"mode":"off"},"type":"sleepTimer"}"#),
            (.useSubtitle(language: "en"), #"{"language":"en","type":"useSubtitle"}"#),
            (.volume(step: -1), #"{"step":-1,"type":"volume"}"#),
            (.mute(true), #"{"muted":true,"type":"mute"}"#)
        ]
        for (action, expected) in fixtures {
            let data = try encoder.encode(action)
            XCTAssertEqual(String(decoding: data, as: UTF8.self), expected)
            XCTAssertEqual(try decoder.decode(CargoRemotePlayerAction.self, from: data), action)
        }
    }

    func testUseSubtitleEncodesTheLanguageAndRoundTrips() throws {
        let action = CargoRemotePlayerAction.useSubtitle(language: "en")
        let data = try encoder.encode(action)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"language":"en","type":"useSubtitle"}"#)
        XCTAssertEqual(try decoder.decode(CargoRemotePlayerAction.self, from: data), action)
        XCTAssertThrowsError(try decoder.decode(CargoRemotePlayerAction.self, from: Data(#"{"type":"useSubtitle"}"#.utf8)))
    }

    func testUnknownActionTypeFailsToDecode() {
        XCTAssertThrowsError(try decoder.decode(CargoRemotePlayerAction.self, from: Data(#"{"type":"explode"}"#.utf8)))
    }

    func testCommandExpiresSixtySecondsAfterIssueAndRoundTrips() throws {
        let command = CargoRemotePlayerCommand(
            targetScreenID: screenID,
            issuedByClientID: UUID(),
            issuedByName: "mz's iPhone",
            issuedAt: issuedAt,
            action: .seek(seconds: 12)
        )
        XCTAssertEqual(command.expiresAt.timeIntervalSince(issuedAt), 60)
        let data = try encoder.encode(command)
        XCTAssertEqual(try decoder.decode(CargoRemotePlayerCommand.self, from: data), command)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["id", "targetScreenID", "issuedByClientID", "issuedByName", "issuedAt", "expiresAt", "action"])
    }

    func testCommandRequestAndNextReplyDecode() throws {
        let request = CargoRemotePlayerCommandRequest(target: screenID, action: .pause, issuedByName: "cargoctl")
        let decoded = try decoder.decode(CargoRemotePlayerCommandRequest.self, from: encoder.encode(request))
        XCTAssertEqual(decoded, request)

        let empty = try decoder.decode(CargoRemotePlayerNextCommand.self, from: Data("{}".utf8))
        XCTAssertNil(empty.command)
    }

    func testSnapshotDecodesPlayers() throws {
        let json = #"""
        {
          "generatedAt":"2026-09-21T20:00:00Z","lastUpdated":"2026-09-21T19:59:00Z",
          "putIO":{"connected":true,"status":"ok"},"chill":{"connected":false,"status":"off"},
          "remoteFolderID":0,"remoteFolderName":"Put.io root","canGoBackRemoteFolder":false,
          "transfers":[],"files":[],"mediaFiles":[],"syncJobs":[],"library":[],"watchlist":[],"history":[],
          "chillSearch":{"query":"","status":"","results":[]},
          "chillCatalog":{"status":"","movies":[],"series":[]},
          "watchlistStatus":"x",
          "players":[{"screenID":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE","screenName":"TV","platform":"tvOS","status":"paused","updatedAt":"2026-12-01T10:00:00Z"}]
        }
        """#
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.players.count, 1)
        XCTAssertEqual(snapshot.players.first?.status, .paused)
    }
}
