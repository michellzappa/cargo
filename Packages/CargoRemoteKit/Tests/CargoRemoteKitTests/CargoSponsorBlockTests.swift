import Foundation
import Testing
@testable import CargoRemoteKit

@Suite struct CargoSponsorBlockTests {
    @Test func hashPrefixIsFourHexCharacters() {
        let prefix = CargoSponsorBlock.hashPrefix(videoID: "dQw4w9WgXcQ")
        #expect(prefix.count == 4)
        #expect(prefix.allSatisfy { $0.isHexDigit })
        #expect(CargoSponsorBlock.requestURL(videoID: "dQw4w9WgXcQ")?.path == "/api/skipSegments/" + prefix)
    }

    @Test func picksOneVideoFromAPrefixAnswer() {
        let json = """
        [{"videoID":"other","segments":[{"category":"sponsor","actionType":"skip","segment":[1,20]}]},
         {"videoID":"mine","segments":[
           {"category":"sponsor","actionType":"skip","segment":[30,60]},
           {"category":"selfpromo","actionType":"skip","segment":[50,80]},
           {"category":"sponsor","actionType":"mute","segment":[100,110]},
           {"category":"music_offtopic","actionType":"skip","segment":[120,140]},
           {"category":"interaction","actionType":"skip","segment":[200,200.2]}]}]
        """
        let segments = CargoSponsorBlock.segments(from: Data(json.utf8), videoID: "mine")
        #expect(segments == [CargoSkipSegment(start: 30, end: 80, category: "sponsor")])
        #expect(CargoSponsorBlock.segments(from: Data("nope".utf8), videoID: "mine").isEmpty)
    }

    @Test func skipperSkipsOnEntryAndBackStopsSkipping() {
        var skipper = CargoSponsorSkipper(segments: [CargoSkipSegment(start: 10, end: 20, category: "sponsor")])
        #expect(skipper.skip(at: 5) == nil)
        let skip = skipper.skip(at: 10.2)
        #expect(skip?.target == 20)
        #expect(skipper.back() == 10)
        #expect(skipper.skip(at: 12) == nil)
        #expect(skipper.back() == nil)
    }

    @Test func rewindingIntoASkippedSegmentDeclinesIt() {
        var skipper = CargoSponsorSkipper(segments: [CargoSkipSegment(start: 10, end: 40, category: "sponsor")])
        #expect(skipper.skip(at: 9) == nil)
        #expect(skipper.skip(at: 10.1) != nil)
        #expect(skipper.skip(at: 41) == nil)
        #expect(skipper.skip(at: 31) == nil)
        #expect(skipper.skip(at: 32) == nil)
    }

    @Test func sessionWireKeepsOldShape() throws {
        let plain = CargoRemotePlaybackSession(
            id: "s", title: "t", playbackURL: "/x", expiresAt: Date(timeIntervalSince1970: 0), durationSeconds: 1,
            mode: .hls, containerFormat: "mp4", videoCodec: nil, audioCodec: nil, subtitleTracks: [],
            skipSegments: []
        )
        #expect(plain.skipSegments == nil)
        let withSegments = CargoRemotePlaybackSession(
            id: "s", title: "t", playbackURL: "/x", expiresAt: Date(timeIntervalSince1970: 0), durationSeconds: 1,
            mode: .hls, containerFormat: "mp4", videoCodec: nil, audioCodec: nil, subtitleTracks: [],
            skipSegments: [CargoSkipSegment(start: 1, end: 2, category: "sponsor")]
        )
        let decoded = try JSONDecoder().decode(CargoRemotePlaybackSession.self, from: JSONEncoder().encode(withSegments))
        #expect(decoded.skipSegments?.first?.category == "sponsor")
    }
}
