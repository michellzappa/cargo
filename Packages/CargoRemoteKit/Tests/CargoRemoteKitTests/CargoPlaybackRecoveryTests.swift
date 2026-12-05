import Foundation
import Testing
@testable import CargoRemoteKit

@Suite struct CargoPlaybackRecoveryTests {
    @Test func statusMapsToProbe() {
        #expect(CargoPlaybackRecovery.probe(statusCode: nil) == .unreachable)
        #expect(CargoPlaybackRecovery.probe(statusCode: 410) == .gone)
        #expect(CargoPlaybackRecovery.probe(statusCode: 503) == .unreachable)
        #expect(CargoPlaybackRecovery.probe(statusCode: 200) == .alive)
        #expect(CargoPlaybackRecovery.probe(statusCode: 206) == .alive)
    }

    @Test func goneRecreatesUntilTheLimit() {
        for trigger in [CargoPlaybackRecovery.Trigger.itemFailed, .sessionGone, .stalled] {
            #expect(CargoPlaybackRecovery.action(trigger: trigger, probe: .gone, elapsed: 0, recoveries: 0) == .recreate)
            #expect(CargoPlaybackRecovery.action(
                trigger: trigger, probe: .gone, elapsed: 0, recoveries: CargoPlaybackRecovery.maxRecoveries
            ) == .fail)
        }
    }

    @Test func unreachableWaitsThenFails() {
        #expect(CargoPlaybackRecovery.action(trigger: .itemFailed, probe: .unreachable, elapsed: 10, recoveries: 0) == .wait)
        #expect(CargoPlaybackRecovery.action(
            trigger: .stalled, probe: .unreachable, elapsed: CargoPlaybackRecovery.giveUpSeconds, recoveries: 0
        ) == .fail)
    }

    @Test func aliveSessionKeepsPlayingUnlessTheItemFailed() {
        #expect(CargoPlaybackRecovery.action(trigger: .stalled, probe: .alive, elapsed: 0, recoveries: 0) == .keepPlaying)
        #expect(CargoPlaybackRecovery.action(trigger: .sessionGone, probe: .alive, elapsed: 0, recoveries: 0) == .keepPlaying)
        #expect(CargoPlaybackRecovery.action(trigger: .itemFailed, probe: .alive, elapsed: 0, recoveries: 0) == .fail)
    }

    @Test func restartWindowWaitsThenRecreates() async {
        // The resident is down for two checks, then answers 410.
        let answers = Answers([.unreachable, .unreachable, .gone])
        let action = await CargoPlaybackRecovery.decide(
            trigger: .itemFailed, recoveries: 0, interval: 0, check: { await answers.next() }
        )
        #expect(action == .recreate)
        #expect(await answers.count == 3)
    }

    private actor Answers {
        private var queue: [CargoPlaybackRecovery.Probe]
        private(set) var count = 0
        init(_ queue: [CargoPlaybackRecovery.Probe]) { self.queue = queue }
        func next() -> CargoPlaybackRecovery.Probe {
            count += 1
            return queue.isEmpty ? .alive : queue.removeFirst()
        }
    }
}
