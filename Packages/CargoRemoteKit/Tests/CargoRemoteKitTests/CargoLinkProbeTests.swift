import Foundation
import Testing
@testable import CargoRemoteKit

private actor Counter {
    var calls = 0
    func next() -> Int { calls += 1; return calls }
}

@Suite struct CargoLinkProbeTests {
    @Test func oneFailureThenSuccessIsUp() async {
        let counter = Counter()
        let down = await CargoLinkProbe.confirmUnreachable(delay: .milliseconds(1)) { await counter.next() >= 2 }
        #expect(down == false)
        #expect(await counter.calls == 2)
    }

    @Test func allFailuresIsDown() async {
        let counter = Counter()
        let down = await CargoLinkProbe.confirmUnreachable(retries: 2, delay: .milliseconds(1)) { _ = await counter.next(); return false }
        #expect(down)
        #expect(await counter.calls == 3)
    }

    @Test func firstSuccessStopsProbing() async {
        let counter = Counter()
        let down = await CargoLinkProbe.confirmUnreachable(delay: .milliseconds(1)) { _ = await counter.next(); return true }
        #expect(down == false)
        #expect(await counter.calls == 1)
    }

    @Test func apiErrorIsNotAnOutage() async {
        let counter = Counter()
        let error = CargoRemoteAPIClient.ClientError.api(CargoAPIError(code: "bad", message: "no"))
        let outage = await CargoLinkProbe.confirmOutage(after: error, delay: .milliseconds(1)) { _ = await counter.next(); return false }
        #expect(outage == false)
        #expect(await counter.calls == 0)
    }

    @Test func networkErrorWithFailingProbesIsAnOutage() async {
        let outage = await CargoLinkProbe.confirmOutage(after: URLError(.timedOut), delay: .milliseconds(1)) { false }
        #expect(outage)
    }

    @Test func networkErrorWithAnsweringProbeIsNotAnOutage() async {
        let outage = await CargoLinkProbe.confirmOutage(after: URLError(.timedOut), delay: .milliseconds(1)) { true }
        #expect(outage == false)
    }
}
