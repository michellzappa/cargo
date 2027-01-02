import Foundation

/// Wakes Apple TVs for the player channel. It runs one wake at a time, because
/// the Companion manager holds a single session, and logs each attempt.
@MainActor
final class CargoCompanionWaker: CargoScreenWaking {
    private let service: AppleTVPlaybackService
    private let log: (CargoHistoryKind, String, String) -> Void
    private var tail: Task<CargoWakeOutcome, Never>?

    init(service: AppleTVPlaybackService, log: @escaping (CargoHistoryKind, String, String) -> Void) {
        self.service = service
        self.log = log
    }

    var wakeDevices: [CargoWakeDevice] {
        service.start()
        return service.devices.map { CargoWakeDevice(id: $0.id, name: $0.name) }
    }

    func wake(_ target: CargoWakeTarget, screenName: String) async -> CargoWakeOutcome {
        log(.info, "Waking \(screenName)", "Companion: launching Cargo on \(target.deviceName).")
        let previous = tail
        let service = service
        let task = Task { @MainActor () -> CargoWakeOutcome in
            _ = await previous?.value
            return await service.wakeAndLaunchCargo(deviceID: target.deviceID, deviceName: target.deviceName)
        }
        tail = task
        let outcome = await task.value
        log(outcome.succeeded ? .info : .warning, "Wake of \(screenName) \(outcome.succeeded ? "sent" : "failed")", outcome.message)
        return outcome
    }

    /// In the same queue as a wake, so two presses never fight for the one session.
    /// A press is not logged to History: one hold of a button sends many.
    func pressVolume(up: Bool, target: CargoWakeTarget) async -> CargoWakeOutcome {
        let previous = tail
        let service = service
        let task = Task { @MainActor () -> CargoWakeOutcome in
            _ = await previous?.value
            return await service.pressVolume(up: up, deviceID: target.deviceID, deviceName: target.deviceName)
        }
        tail = task
        return await task.value
    }

    /// In the same queue as a wake.
    func sleep(_ target: CargoWakeTarget, screenName: String) async -> CargoWakeOutcome {
        let previous = tail
        let service = service
        let task = Task { @MainActor () -> CargoWakeOutcome in
            _ = await previous?.value
            return await service.sleep(deviceID: target.deviceID, deviceName: target.deviceName)
        }
        tail = task
        let outcome = await task.value
        log(outcome.succeeded ? .info : .warning, "Sleep of \(screenName) \(outcome.succeeded ? "sent" : "failed")", outcome.message)
        return outcome
    }
}
