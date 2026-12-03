import XCTest
@testable import CargoRemoteKit

final class CargoLibraryDiskTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000
    private let now = Date(timeIntervalSince1970: 200 * 86_400 + 3_600)

    private func sample(_ daysAgo: Int, _ gigabytes: Int64) -> CargoDiskSample {
        CargoDiskSample(day: 200 - daysAgo, usedBytes: gigabytes * gb)
    }

    func testHistoryKeepsOneSamplePerDay() {
        var history = CargoDiskHistory.record([], usedBytes: 10, at: now)
        history = CargoDiskHistory.record(history, usedBytes: 12, at: now.addingTimeInterval(60))
        XCTAssertEqual(history, [CargoDiskSample(day: 200, usedBytes: 12)])
    }

    func testHistoryIsCapped() {
        var history: [CargoDiskSample] = []
        for day in 0..<250 {
            history = CargoDiskHistory.record(history, usedBytes: Int64(day), at: Date(timeIntervalSince1970: Double(day) * 86_400))
        }
        XCTAssertEqual(history.count, 180)
        XCTAssertEqual(history.last?.day, 249)
        XCTAssertEqual(history.first?.day, 70)
    }

    func testHistoryDropsSamplesFromTheFuture() {
        let history = CargoDiskHistory.record([sample(-3, 50), sample(1, 40)], usedBytes: 41 * gb, at: now)
        XCTAssertEqual(history.map(\.day), [199, 200])
    }

    func testForecastNeedsHistory() {
        XCTAssertEqual(CargoDiskForecast.make(history: [], freeBytes: 100 * gb, now: now).outlook, .collecting)
        XCTAssertEqual(CargoDiskForecast.make(history: [sample(1, 10), sample(0, 20)], freeBytes: 100 * gb, now: now).outlook, .collecting)
    }

    func testForecastFromImportRate() {
        // 10 GB per day for 10 days, 700 GB free: 70 days, 10 weeks.
        let history = (0...10).map { sample(10 - $0, 100 + Int64($0) * 10) }
        let forecast = CargoDiskForecast.make(history: history, freeBytes: 700 * gb, now: now)
        XCTAssertEqual(forecast.outlook, .filling)
        XCTAssertEqual(forecast.bytesPerDay, 10 * gb)
        XCTAssertEqual(forecast.daysToFull, 70)
        XCTAssertEqual(forecast.weeksToFull, 10)
        XCTAssertEqual(forecast.line, "Full in about 10 weeks")
    }

    func testDeletesDoNotLowerTheRate() {
        // +30 GB, then a 50 GB delete, then +30 GB over 3 days: rate counts 60 GB.
        let history = [sample(3, 100), sample(2, 130), sample(1, 80), sample(0, 110)]
        let forecast = CargoDiskForecast.make(history: history, freeBytes: 400 * gb, now: now)
        XCTAssertEqual(forecast.bytesPerDay, 20 * gb)
        XCTAssertEqual(forecast.daysToFull, 20)
    }

    func testSamplesOutsideTheWindowAreIgnored() {
        let history = [sample(100, 0), sample(31, 500), sample(5, 500), sample(0, 500)]
        let forecast = CargoDiskForecast.make(history: history, freeBytes: 100 * gb, now: now)
        XCTAssertEqual(forecast.outlook, .steady)
    }

    func testNearZeroRateIsSteady() {
        let history = (0...20).map { sample(20 - $0, 500 + Int64($0 / 10)) }
        let forecast = CargoDiskForecast.make(history: history, freeBytes: 100 * gb, now: now)
        XCTAssertEqual(forecast.outlook, .steady)
        XCTAssertEqual(forecast.line, "Not filling up")
        XCTAssertNil(forecast.daysToFull)
    }

    func testFullDisk() {
        XCTAssertEqual(CargoDiskForecast.make(history: [], freeBytes: 0, now: now).outlook, .full)
    }

    func testWeekWording() {
        XCTAssertEqual(CargoDiskForecast(outlook: .filling, daysToFull: 3).line, "Full in about 1 week")
        XCTAssertEqual(CargoDiskForecast(outlook: .filling, daysToFull: 8).line, "Full in about 2 weeks")
        XCTAssertEqual(CargoDiskForecast(outlook: .filling, daysToFull: 900).line, "Full in more than 2 years")
    }

    func testShelfSizes() {
        let docs = CargoShelf.documentaries
        let titles = [
            CargoLibraryDiskSummary.Title(shelfID: nil, kind: .movie, bytes: 10),
            CargoLibraryDiskSummary.Title(shelfID: nil, kind: .show, bytes: 20),
            CargoLibraryDiskSummary.Title(shelfID: "documentaries", kind: .movie, bytes: 5),
            CargoLibraryDiskSummary.Title(shelfID: "gone", kind: .movie, bytes: 1)
        ]
        let sizes = CargoLibraryDiskSummary.shelfSizes(titles: titles, shelves: [docs])
        XCTAssertEqual(sizes.map(\.name), ["Movies", "TV Shows", "Documentaries"])
        XCTAssertEqual(sizes.map(\.bytes), [11, 20, 5])
        XCTAssertEqual(sizes.map(\.titles), [2, 1, 1])
    }

    func testSummaryHoldsNoPath() throws {
        let summary = CargoLibraryDiskSummary.make(
            now: now, totalBytes: 1000 * gb, freeBytes: 400 * gb, titles: [], shelves: [], history: []
        )
        let json = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self)
        XCTAssertFalse(json.contains("/"))
        XCTAssertEqual(summary.usedBytes, 600 * gb)
        XCTAssertEqual(summary.freeFraction, 0.4, accuracy: 0.0001)
    }

    private func summary(free: Int64, forecast: CargoDiskForecast) -> CargoLibraryDiskSummary {
        CargoLibraryDiskSummary(
            measuredAt: now, totalBytes: 1000 * gb, freeBytes: free * gb, libraryBytes: 0, shelves: [], forecast: forecast
        )
    }

    func testWarningReasons() {
        let steady = CargoDiskForecast(outlook: .steady)
        XCTAssertNil(CargoDiskWarning.reason(for: summary(free: 500, forecast: steady)))
        XCTAssertEqual(CargoDiskWarning.reason(for: summary(free: 99, forecast: steady)), .lowSpace)
        XCTAssertNil(CargoDiskWarning.reason(for: summary(free: 100, forecast: steady)))
        XCTAssertEqual(CargoDiskWarning.reason(for: summary(free: 500, forecast: CargoDiskForecast(outlook: .filling, daysToFull: 27))), .fillingSoon)
        XCTAssertNil(CargoDiskWarning.reason(for: summary(free: 500, forecast: CargoDiskForecast(outlook: .filling, daysToFull: 28))))
        XCTAssertEqual(CargoDiskWarning.reason(for: summary(free: 500, forecast: CargoDiskForecast(outlook: .full))), .lowSpace)
    }

    func testWarningPostsOncePerEpisode() {
        var step = CargoDiskWarning.step(reason: .fillingSoon, wasActive: false)
        XCTAssertEqual(step.post, .fillingSoon)
        XCTAssertTrue(step.active)
        step = CargoDiskWarning.step(reason: .fillingSoon, wasActive: step.active)
        XCTAssertNil(step.post)
        XCTAssertTrue(step.active)
        step = CargoDiskWarning.step(reason: nil, wasActive: step.active)
        XCTAssertNil(step.post)
        XCTAssertFalse(step.active)
        XCTAssertEqual(CargoDiskWarning.step(reason: .lowSpace, wasActive: step.active).post, .lowSpace)
    }
}
