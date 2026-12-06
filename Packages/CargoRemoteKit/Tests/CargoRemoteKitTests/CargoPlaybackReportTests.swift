import XCTest
@testable import CargoRemoteKit

final class CargoPlaybackReportTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_000_000)

    private func record(
        _ id: String, minutes: Double, start: Double?, stalls: Int = 0, errors: Int = 0,
        mode: String = "direct", client: String = "TV", error: String? = nil, endOffset: Double = 0
    ) -> CargoPlaybackRun {
        let end = base.addingTimeInterval(endOffset)
        return CargoPlaybackRun(
            id: id, title: id, client: client, mode: mode, startedAt: end.addingTimeInterval(-minutes * 60), endedAt: end,
            startSeconds: start, bytes: 1, stalls: stalls, stallSeconds: Double(stalls) * 2, errors: errors, lastError: error
        )
    }

    func testSumsStartTimesStallsAndErrors() {
        let records = [
            record("a", minutes: 60, start: 1),
            record("b", minutes: 30, start: 2, stalls: 3, mode: "remux"),
            record("c", minutes: 30, start: 10, errors: 1, client: "Air", error: "CoreMediaErrorDomain -12971"),
            record("old", minutes: 600, start: 99, stalls: 50, endOffset: -86_400 * 10)
        ]
        let report = CargoPlaybackReport.make(records: records, since: base.addingTimeInterval(-86_400 * 7))
        XCTAssertEqual(report.sessions, 3)
        XCTAssertEqual(report.hours, 2, accuracy: 0.001)
        XCTAssertEqual(report.medianStartSeconds, 2)
        XCTAssertEqual(report.p95StartSeconds, 10)
        XCTAssertEqual(report.stalls, 3)
        XCTAssertEqual(report.stallsPerHour ?? -1, 1.5, accuracy: 0.001)
        XCTAssertEqual(report.errors, 1)
        XCTAssertEqual(report.sessionsWithProblems, 2)
        XCTAssertEqual(report.worst.map(\.id), ["c", "b"])
        XCTAssertEqual(report.byMode.first?.name, "direct")
        XCTAssertEqual(report.commonErrors.map(\.name), ["CoreMediaErrorDomain -12971"])
    }

    func testEmptyReportHasNoRates() {
        let report = CargoPlaybackReport.make(records: [], since: base)
        XCTAssertEqual(report.sessions, 0)
        XCTAssertNil(report.medianStartSeconds)
        XCTAssertNil(report.stallsPerHour)
    }

    func testPercentileIsNearestRank() {
        XCTAssertEqual(CargoPlaybackReport.percentile([1, 2, 3, 4], 0.5), 2)
        XCTAssertEqual(CargoPlaybackReport.percentile([1, 2, 3, 4], 0.95), 4)
        XCTAssertEqual(CargoPlaybackReport.percentile([5], 0.5), 5)
    }
}
