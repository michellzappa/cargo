import CargoRemoteKit
import Foundation
import os

/// Holds a Sparkle install relaunch while a screen plays. The rule is `CargoUpdateRelaunch`; this class
/// reads the same sources as `cargoctl players` and `cargoctl streams`, and runs Sparkle's resume block.
@MainActor
final class CargoUpdateRelaunchHold {
    private let isPlaying: @MainActor () -> Bool
    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "remote-api")
    private var task: Task<Void, Never>?

    init(isPlaying: @escaping @MainActor () -> Bool) {
        self.isPlaying = isPlaying
    }

    /// The gate for `SparkleUpdater.relaunchGate`. True holds the relaunch. `resume` runs it later.
    func gate(version: String?, resume: @escaping @MainActor () -> Void) -> Bool {
        let heldSince = Date()
        var lastActiveAt: Date?
        var playing = isPlaying()
        if playing { lastActiveAt = heldSince }
        guard case .postpone(var checkAt) = CargoUpdateRelaunch.decide(
            playing: playing, heldSince: heldSince, lastActiveAt: lastActiveAt, now: heldSince
        ) else { return false }
        logger.notice("\(CargoUpdateRelaunch.logLine(version: version, playing: playing, checkAt: checkAt, now: heldSince), privacy: .public)")
        task?.cancel()
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(max(1, checkAt.timeIntervalSinceNow)))
                guard !Task.isCancelled, let self else { return }
                let now = Date()
                playing = self.isPlaying()
                if playing { lastActiveAt = now }
                switch CargoUpdateRelaunch.decide(playing: playing, heldSince: heldSince, lastActiveAt: lastActiveAt, now: now) {
                case .relaunch:
                    self.logger.notice("Relaunching to install the update: nothing plays")
                    self.task = nil
                    resume()
                    return
                case .postpone(let next):
                    checkAt = next
                }
            }
        }
        return true
    }
}
