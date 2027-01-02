import Foundation
import ItsytvCore
import Observation

/// The small Apple TV surface Cargo needs: discover/pair a TV, wake it and
/// open Cargo on it. The Companion protocol calls its URL field
/// `_bundleID`; ItsytvCore exposes that wire value as `launchApp(bundleID:)`,
/// and tvOS accepts both bundle identifiers and app URLs there.
@MainActor
final class AppleTVPlaybackService {
    let manager = AppleTVManager()
    var onChange: (() -> Void)?
    private var hasStarted = false

    init() {
        observeManager()
    }

    var devices: [AppleTVDevice] {
        manager.discoveredDevices.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    var connectedDeviceName: String? { manager.connectedDeviceName }

    var isConnected: Bool {
        manager.connectionStatus == .connected
    }

    var statusText: String {
        switch manager.connectionStatus {
        case .disconnected:
            return hasStarted ? (devices.isEmpty ? "Looking for Apple TVs…" : "Not connected") : "Not configured"
        case .connecting:
            return connectedDeviceName.map { "Connecting to \($0)…" } ?? "Connecting…"
        case .pairing:
            return connectedDeviceName.map { "Enter the PIN shown on \($0)" } ?? "Enter the PIN shown on Apple TV"
        case .connected:
            return connectedDeviceName.map { "Connected to \($0) · Ready" } ?? "Connected · Ready"
        case .error(let message):
            return message
        }
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        // Unit tests must not scan the local network or read Apple TV Keychain credentials.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        manager.startScanning()
        if manager.lastConnectedDeviceID != nil {
            _ = manager.connectToLastConnectedDevice()
        }
        notifyChange()
    }

    func refresh() {
        start()
        manager.refreshScanning()
        notifyChange()
    }

    func connect(to device: AppleTVDevice) {
        manager.connect(to: device)
        notifyChange()
    }

    func submitPIN(_ pin: String) {
        let normalized = pin.filter(\.isNumber)
        guard normalized.count == 4 else {
            return
        }
        manager.submitPIN(normalized)
        notifyChange()
    }

    func disconnect() {
        manager.disconnect()
        notifyChange()
    }

    /// The bundle ID of the Cargo tvOS app.
    static let cargoTVBundleID = "app.cargo.CargoTVOS"

    /// Wakes one Apple TV and opens Cargo on it over Companion. It connects to
    /// the device when the manager has another one (the manager holds one
    /// Companion session), presses the wake button, then launches the app.
    /// Launching an app also wakes a sleeping TV, so the button is a second path.
    func wakeAndLaunchCargo(deviceID: String, deviceName: String) async -> CargoWakeOutcome {
        switch await connectedDevice(deviceID: deviceID, deviceName: deviceName) {
        case .failure(let outcome):
            return outcome.value
        case .success(let name):
            manager.pressButton(.wake)
            try? await Task.sleep(for: .seconds(1))
            manager.launchApp(bundleID: Self.cargoTVBundleID)
            return .launched(deviceName: name)
        }
    }

    /// One press of the Apple TV's volume button. The TV passes it to the TV or
    /// receiver, as a press on its own remote does.
    func pressVolume(up: Bool, deviceID: String, deviceName: String) async -> CargoWakeOutcome {
        switch await connectedDevice(deviceID: deviceID, deviceName: deviceName) {
        case .failure(let outcome):
            return outcome.value
        case .success(let name):
            manager.pressButton(up ? .volumeUp : .volumeDown)
            return .sent(deviceName: name)
        }
    }

    /// Puts the Apple TV to sleep. The TV turns off too when the Apple TV setting
    /// "Control TVs and Receivers" is on.
    func sleep(deviceID: String, deviceName: String) async -> CargoWakeOutcome {
        switch await connectedDevice(deviceID: deviceID, deviceName: deviceName) {
        case .failure(let outcome):
            return outcome.value
        case .success(let name):
            manager.pressButton(.sleep)
            return .sent(deviceName: name)
        }
    }

    private struct ConnectionFailure: Error {
        let value: CargoWakeOutcome
    }

    /// The name of the device once the Companion session is open to it.
    private func connectedDevice(deviceID: String, deviceName: String) async -> Result<String, ConnectionFailure> {
        start()
        guard let device = manager.discoveredDevices.first(where: { $0.id == deviceID }) else {
            return .failure(ConnectionFailure(value: .deviceNotFound(deviceName)))
        }
        if !(isConnected && manager.connectedDeviceID == device.id) {
            manager.connect(to: device)
            notifyChange()
        }
        let deadline = Date().addingTimeInterval(20)
        while true {
            switch manager.connectionStatus {
            case .connected:
                return .success(device.name)
            case .pairing:
                return .failure(ConnectionFailure(value: .needsPairing(device.name)))
            case .error(let message):
                return .failure(ConnectionFailure(value: .failed("Companion could not connect to \(device.name): \(message)")))
            default:
                guard Date() < deadline else {
                    return .failure(ConnectionFailure(value: .failed("Companion did not connect to \(device.name) within 20 s.")))
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func notifyChange() {
        onChange?()
    }

    private func observeManager() {
        withObservationTracking {
            _ = manager.connectionStatus
            _ = manager.discoveredDevices
            _ = manager.connectedDeviceName
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.notifyChange()
                self.observeManager()
            }
        }
    }
}
