import Foundation
import Testing
@testable import CargoRemoteKit

@Suite struct CargoIntroMarkersTests {
    // Real answers, 2026-12-06.
    static let tidbEpisode = #"{"tvdb_id":81189,"type":"tv","season":1,"episode":2,"intro":[{"start_ms":314499,"end_ms":331115}],"credits":[{"start_ms":2848491,"end_ms":null}]}"#
    static let idbEpisode = #"{"imdb_id":"tt0903747","media_type":"tv","is_movie":false,"season":1,"episode":2,"intro":{"start_sec":314.5,"end_sec":331,"start_ms":314500,"end_ms":331000,"confidence":1,"submission_count":5,"updated_at":"2026-08-23T05:11:33.337Z"},"recap":null,"outro":{"start_sec":2843,"end_sec":2901,"start_ms":2843000,"end_ms":2901000,"confidence":1,"submission_count":1,"updated_at":"x"},"post_credits":null,"no_intro":false,"no_recap":false,"no_outro":false}"#

    @Test func buildsTheRequests() {
        let tidb = CargoIntroMarkers.theIntroDBURL(tmdbID: 1396, imdbID: "tt0903747", season: 1, episode: 2, durationSeconds: 2880)
        #expect(tidb?.absoluteString == "https://api.theintrodb.org/v4/media?tmdb_id=1396&season=1&episode=2&duration_ms=2880000")
        let movie = CargoIntroMarkers.theIntroDBURL(tmdbID: nil, imdbID: "tt0468569", season: nil, episode: nil, durationSeconds: nil)
        #expect(movie?.absoluteString == "https://api.theintrodb.org/v4/media?imdb_id=tt0468569")
        #expect(CargoIntroMarkers.theIntroDBURL(tmdbID: nil, imdbID: "bad", season: nil, episode: nil, durationSeconds: nil) == nil)
        #expect(CargoIntroMarkers.introDBURL(imdbID: "tt0903747", season: 1, episode: 2)?.absoluteString
            == "https://api.introdb.app/segments?imdb_id=tt0903747&season=1&episode=2")
        #expect(CargoIntroMarkers.introDBURL(imdbID: "tt0468569", season: nil, episode: nil)?.absoluteString
            == "https://api.introdb.app/segments?imdb_id=tt0468569&is_movie=true")
        #expect(CargoIntroMarkers.introDBURL(imdbID: nil, season: 1, episode: 1) == nil)
    }

    @Test func parsesTheIntroDBAndFillsNullEnds() {
        let segments = CargoIntroMarkers.parseTheIntroDB(Data(Self.tidbEpisode.utf8), duration: 2900)
        #expect(segments.map(\.category) == ["intro", "credits"])
        #expect(segments[1].end == 2900)
        #expect(segments.allSatisfy { $0.source == "theintrodb" })
        // A credits segment with no end and no file length cannot be placed.
        #expect(CargoIntroMarkers.parseTheIntroDB(Data(Self.tidbEpisode.utf8), duration: nil).map(\.category) == ["intro"])
    }

    @Test func nullStartMeansStartOfFile() {
        let json = #"{"type":"tv","intro":[{"start_ms":null,"end_ms":23000}]}"#
        #expect(CargoIntroMarkers.parseTheIntroDB(Data(json.utf8), duration: 1400).first?.start == 0)
    }

    @Test func parsesIntroDBOutroAsCredits() {
        let segments = CargoIntroMarkers.parseIntroDB(Data(Self.idbEpisode.utf8), duration: 2950)
        #expect(segments.map(\.category) == ["intro", "credits"])
        #expect(segments[1].start == 2843)
        #expect(CargoIntroMarkers.parseIntroDB(Data(#"{"error":"x"}"#.utf8), duration: 100).isEmpty)
    }

    @Test func dropsASegmentThatEndsAfterTheFile() {
        // The credits end at 2901, but this file is 2700 s long: another cut.
        #expect(CargoIntroMarkers.parseIntroDB(Data(Self.idbEpisode.utf8), duration: 2700).map(\.category) == ["intro"])
    }

    @Test func oneSourcePerKind() {
        let entry = CargoMarkerCacheEntry(key: "k", fetchedAt: Date(), theIntroDB: Self.tidbEpisode, introDB: Self.idbEpisode)
        let segments = entry.segments(duration: 2900)
        #expect(segments.count == 2)
        #expect(segments.allSatisfy { $0.source == "theintrodb" })
        let onlyIDB = CargoMarkerCacheEntry(key: "k", fetchedAt: Date(), theIntroDB: #"{"type":"tv"}"#, introDB: Self.idbEpisode)
        #expect(onlyIDB.segments(duration: 2950).allSatisfy { $0.source == "introdb" })
        #expect(!CargoMarkerCacheEntry(key: "k", fetchedAt: Date(), theIntroDB: #"{"type":"tv"}"#, introDB: nil).hasMarkers)
        #expect(entry.hasMarkers)
    }

    @Test func cacheLivesThirtyDays() {
        let now = Date()
        let entry = CargoMarkerCacheEntry(key: "k", fetchedAt: now.addingTimeInterval(-29 * 86_400))
        #expect(entry.isFresh(now: now))
        #expect(!CargoMarkerCacheEntry(key: "k", fetchedAt: now.addingTimeInterval(-31 * 86_400)).isFresh(now: now))
    }

    @Test func cacheKeyPerTitleOrEpisode() {
        #expect(CargoIntroMarkers.cacheKey(tmdbID: 1396, imdbID: nil, season: 1, episode: 2) == "tmdb:1396:s1e2")
        #expect(CargoIntroMarkers.cacheKey(tmdbID: nil, imdbID: "tt0468569", season: nil, episode: nil) == "imdb:tt0468569:movie")
        #expect(CargoIntroMarkers.cacheKey(tmdbID: nil, imdbID: nil, season: nil, episode: nil) == nil)
    }

    @Test func chapterTitlesNameMarkers() {
        #expect(CargoIntroMarkers.kind(ofChapterTitle: "Opening") == "intro")
        #expect(CargoIntroMarkers.kind(ofChapterTitle: "OP") == "intro")
        #expect(CargoIntroMarkers.kind(ofChapterTitle: "Opening Credits") == "intro")
        #expect(CargoIntroMarkers.kind(ofChapterTitle: "End Credits") == "credits")
        #expect(CargoIntroMarkers.kind(ofChapterTitle: "Ending") == "credits")
        #expect(CargoIntroMarkers.kind(ofChapterTitle: "ED") == "credits")
        #expect(CargoIntroMarkers.kind(ofChapterTitle: "Chapter 3") == nil)
        #expect(CargoIntroMarkers.kind(ofChapterTitle: "Introduction") == nil)
        let ffprobe = #"{"chapters":[{"start_time":"0.000000","end_time":"90.000000","tags":{"title":"Intro"}},{"start_time":"90.0","end_time":"1300.0","tags":{"title":"Chapter 2"}}]}"#
        let chapters = CargoIntroMarkers.chapters(fromFFProbe: Data(ffprobe.utf8))
        let segments = CargoIntroMarkers.chapterSegments(chapters, duration: 1400)
        #expect(segments == [CargoSkipSegment(start: 0, end: 90, category: "intro", source: "chapters")])
    }

    @Test func chaptersWinPerKind() {
        let chapters = [CargoSkipSegment(start: 5, end: 80, category: "intro", source: "chapters")]
        let database = CargoMarkerCacheEntry(key: "k", fetchedAt: Date(), theIntroDB: Self.tidbEpisode).segments(duration: 2900)
        let merged = CargoIntroMarkers.preferring(chapters, over: database)
        #expect(merged.map(\.source) == ["chapters", "theintrodb"])
        #expect(merged.map(\.category) == ["intro", "credits"])
    }

    @Test func buttonByModeAndNextEpisode() {
        let segments = [
            CargoSkipSegment(start: 10, end: 60, category: "intro", source: "theintrodb"),
            CargoSkipSegment(start: 1000, end: 1100, category: "credits", source: "theintrodb")
        ]
        func button(_ at: Double, _ intro: CargoSkipMode = .button, _ credits: CargoSkipMode = .button, next: Bool = false) -> CargoSkipButton? {
            CargoSkipButton.current(at: at, segments: segments, introMode: intro, creditsMode: credits, hasNextEpisode: next)
        }
        #expect(button(5) == nil)
        #expect(button(15)?.label == "Skip Intro")
        #expect(button(15, .off) == nil)
        #expect(button(15, .auto) == nil)
        #expect(button(10 + CargoSkipButton.displayDuration) == nil)
        #expect(button(1005)?.label == "Skip Credits")
        #expect(button(1005, next: true)?.label == "Next Episode")
        #expect(button(1005, next: true)?.playsNextEpisode == true)
        #expect(button(1000 + CargoSkipButton.displayDuration) == nil)
        #expect(button(60) == nil)
    }

    @Test func autoSegmentsFollowModes() {
        let segments = [
            CargoSkipSegment(start: 10, end: 60, category: "intro"),
            CargoSkipSegment(start: 100, end: 200, category: "sponsor"),
            CargoSkipSegment(start: 1000, end: 1100, category: "credits")
        ]
        #expect(CargoIntroMarkers.autoSegments(segments, intro: .button, credits: .button).map(\.category) == ["sponsor"])
        #expect(CargoIntroMarkers.autoSegments(segments, intro: .auto, credits: .off).map(\.category) == ["intro", "sponsor"])
    }

    @Test func skipModeDefaultsToButton() {
        #expect(CargoSkipMode(storageValue: nil) == .button)
        #expect(CargoSkipMode(storageValue: "auto") == .auto)
        #expect(CargoSkipMode(storageValue: "junk") == .button)
    }

    @Test func sessionCarriesTheSource() throws {
        let segment = CargoSkipSegment(start: 1, end: 9, category: "intro", source: "introdb")
        let decoded = try JSONDecoder().decode(CargoSkipSegment.self, from: JSONEncoder().encode(segment))
        #expect(decoded == segment)
        // An older answer with no source still decodes.
        let old = try JSONDecoder().decode(CargoSkipSegment.self, from: Data(#"{"start":1,"end":9,"category":"sponsor"}"#.utf8))
        #expect(old.source == nil)
    }
}
