import XCTest
@testable import CargoRemoteKit

final class CargoTonightTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func movie(
        _ id: String, runtime: Int?, genres: [Int] = [], rating: Double? = nil, addedDaysAgo: Double = 100
    ) -> CargoTonightCandidate {
        CargoTonightCandidate(
            libraryItemID: "movie:\(id)", kind: .movie, title: id, genreIDs: genres, rating: rating,
            runtimeMinutes: runtime, addedAt: now.addingTimeInterval(-addedDaysAgo * day)
        )
    }

    private func series(
        _ id: String, runtime: Int?, unwatched: Int, inProgress: Bool = false, genres: [Int] = []
    ) -> CargoTonightCandidate {
        CargoTonightCandidate(
            libraryItemID: "show:\(id)", kind: .series, title: id, genreIDs: genres, runtimeMinutes: runtime,
            nextEpisode: CargoPersonalEpisode(season: 1, episode: 3), unwatchedEpisodes: unwatched,
            isInProgress: inProgress, addedAt: now.addingTimeInterval(-100 * day)
        )
    }

    func testTitlesLongerThanTheTimeAreLeftOut() {
        let result = CargoTonight.pick(
            [movie("Long", runtime: 170), movie("Short", runtime: 95)], minutes: 120, mood: nil, now: now
        )
        XCTAssertEqual(result.picks.map(\.title), ["Short"])
        XCTAssertEqual(result.tooLongCount, 1)
        XCTAssertEqual(result.consideredCount, 2)
    }

    func testMoodRanksMatchingGenresFirstAndAvoidedGenresLast() {
        let candidates = [
            movie("Horror", runtime: 90, genres: [27], rating: 8),
            movie("Comedy", runtime: 90, genres: [35], rating: 6),
            movie("Drama", runtime: 90, genres: [18], rating: 7)
        ]
        let result = CargoTonight.pick(candidates, minutes: 100, mood: .light, now: now)
        XCTAssertEqual(result.picks.map(\.title), ["Comedy", "Drama", "Horror"])
        XCTAssertTrue(result.picks[0].reasons.contains("Fits a light mood: Comedy"))
        XCTAssertEqual(result.picks[0].genres, ["Comedy"])
    }

    func testSeriesCountsTheEpisodesThatFit() throws {
        let result = CargoTonight.pick([series("Show", runtime: 25, unwatched: 6)], minutes: 60, mood: nil, now: now)
        let pick = try XCTUnwrap(result.picks.first)
        XCTAssertEqual(pick.episodesThatFit, 2)
        XCTAssertEqual(pick.episode, "S1 E3")
        XCTAssertTrue(pick.reasons.contains("2 episodes of 25 min fit"))
        let few = CargoTonight.pick([series("Show", runtime: 25, unwatched: 1)], minutes: 120, mood: nil, now: now)
        XCTAssertEqual(few.picks.first?.episodesThatFit, 1)
    }

    func testUnknownRuntimeStaysButRanksBelowAGoodFit() {
        let result = CargoTonight.pick(
            [movie("Unknown", runtime: nil), movie("Fits", runtime: 110)], minutes: 120, mood: nil, now: now
        )
        XCTAssertEqual(result.picks.map(\.title), ["Fits", "Unknown"])
        XCTAssertTrue(result.picks[1].reasons.contains("Runtime unknown"))
    }

    func testSeriesInProgressAndNewTitlesRankHigher() {
        let result = CargoTonight.pick(
            [series("Fresh", runtime: 30, unwatched: 4), series("Going", runtime: 30, unwatched: 4, inProgress: true)],
            minutes: 60, mood: nil, now: now
        )
        XCTAssertEqual(result.picks.first?.title, "Going")
        let new = CargoTonight.score(movie("New", runtime: 90, addedDaysAgo: 2), minutes: 90, mood: nil, now: now)
        XCTAssertEqual(new?.reasons.contains("New on the SSD"), true)
    }

    func testLimitAndSummary() {
        let candidates = (1...8).map { movie("M\($0)", runtime: 90) }
        let result = CargoTonight.pick(candidates, minutes: 100, mood: .tense, limit: 3, now: now)
        XCTAssertEqual(result.picks.count, 3)
        XCTAssertEqual(result.summary, "3 picks for 100 minutes for a tense mood, from 8 unwatched titles on the SSD.")
        XCTAssertEqual(
            CargoTonight.pick([], minutes: 60, mood: nil, now: now).summary, "Nothing unwatched waits on the SSD."
        )
        XCTAssertEqual(
            CargoTonight.pick([movie("Long", runtime: 200)], minutes: 60, mood: nil, now: now).summary,
            "Nothing unwatched on the SSD fits in 60 minutes."
        )
    }

    func testRequestDecodesTheMood() throws {
        let request = try JSONDecoder().decode(
            CargoTonightRequest.self, from: Data(#"{"minutes":90,"mood":"thoughtful"}"#.utf8)
        )
        XCTAssertEqual(request, CargoTonightRequest(minutes: 90, mood: .thoughtful))
        XCTAssertThrowsError(
            try JSONDecoder().decode(CargoTonightRequest.self, from: Data(#"{"minutes":90,"mood":"solo"}"#.utf8))
        )
    }
}

private final class TonightFixtureURLProtocol: URLProtocol {
    nonisolated(unsafe) static var lastBody: [String: Any]?
    nonisolated(unsafe) static var lastPath: String?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "tonight.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastPath = request.url?.path
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            var collected = Data()
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                collected.append(buffer, count: count)
            }
            stream.close()
            data = collected
        }
        Self.lastBody = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let json = """
        {"ok":true,"requestID":"r1","data":{"minutes":120,"mood":"light","picks":[{"libraryItemID":"movie:Paddington (2014)","kind":"movie",\
        "title":"Paddington","year":2014,"runtimeMinutes":95,"genres":["Comedy"],"rating":7.2,"score":3.5,\
        "reasons":["Fits the time"]}],"consideredCount":4,"tooLongCount":1,"summary":"One pick for 2 hr."}}
        """
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension CargoTonightTests {
    func testClientPostsTonightRequestAndDecodesThePicks() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TonightFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CargoRemoteAPIClient(
            baseURL: URL(string: "https://tonight.example")!, token: "fixture-token", clientID: UUID(), session: session
        )
        let result = try await client.tonight(CargoTonightRequest(minutes: 120, mood: .light, limit: 3))
        XCTAssertEqual(TonightFixtureURLProtocol.lastPath, "/v1/tonight")
        XCTAssertEqual(TonightFixtureURLProtocol.lastBody?["minutes"] as? Int, 120)
        XCTAssertEqual(TonightFixtureURLProtocol.lastBody?["mood"] as? String, "light")
        XCTAssertEqual(TonightFixtureURLProtocol.lastBody?["limit"] as? Int, 3)
        XCTAssertEqual(result.picks.map(\.title), ["Paddington"])
        XCTAssertEqual(result.picks.first?.libraryItemID, "movie:Paddington (2014)")
        XCTAssertEqual(result.summary, "One pick for 2 hr.")
    }
}
