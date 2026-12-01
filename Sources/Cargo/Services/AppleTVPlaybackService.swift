import Foundation
import ItsytvCore
import Observation

/// The small Apple TV surface Cargo needs: discover/pair a TV, wake it and
/// open Cargo on it. `play(metadata:)` sends an Infuse library deep link. No
/// UI calls it. Only the `playLibraryItem` and `playLibraryEpisode` commands
/// do, until #54 removes them. The Companion protocol calls its URL field
/// `_bundleID`; ItsytvCore exposes that wire value as `launchApp(bundleID:)`,
/// and tvOS accepts both bundle identifiers and app URLs there.
@MainActor
final class AppleTVPlaybackService {
    enum PlayResult {
        case sent
        case needsSetup
    }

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

    func play(metadata: TMDBMetadata) -> PlayResult {
        play(metadata: metadata, season: nil, episode: nil)
    }

    func play(metadata: TMDBMetadata, season: Int?, episode: Int?) -> PlayResult {
        start()
        // A saved device ID is not proof that the current Companion session is
        // alive. Returning `.sent` here used to make the phone button appear
        // to work while the command was merely queued or dropped.
        guard isConnected else {
            return .needsSetup
        }

        let kind = metadata.mediaType == .movie ? "movie" : "series"
        // Firecore documents `?play` as the autoplay flag for TMDB deep links.
        let suffix: String
        if let season, let episode, metadata.mediaType == .tv {
            suffix = "-\(season)-\(episode)"
        } else {
            suffix = ""
        }
        let deepLink = "infuse://\(kind)/\(metadata.tmdbID)\(suffix)?play"
        manager.launchURL(deepLink)
        return .sent
    }

    /// The bundle ID of the Cargo tvOS app.
    static let cargoTVBundleID = "app.cargo.CargoTVOS"

    /// Wakes one Apple TV and opens Cargo on it over Companion. It connects to
    /// the device when the manager has another one (the manager holds one
    /// Companion session), presses the wake button, then launches the app.
    /// Launching an app also wakes a sleeping TV, so the button is a second path.
    func wakeAndLaunchCargo(deviceID: String, deviceName: String) async -> CargoWakeOutcome {
        start()
        guard let device = manager.discoveredDevices.first(where: { $0.id == deviceID }) else {
            return .deviceNotFound(deviceName)
        }
        if !(isConnected && manager.connectedDeviceID == device.id) {
            manager.connect(to: device)
            notifyChange()
        }
        let deadline = Date().addingTimeInterval(20)
        while true {
            switch manager.connectionStatus {
            case .connected:
                manager.pressButton(.wake)
                try? await Task.sleep(for: .seconds(1))
                manager.launchApp(bundleID: Self.cargoTVBundleID)
                return .launched(deviceName: device.name)
            case .pairing:
                return .needsPairing(device.name)
            case .error(let message):
                return .failed("Companion could not connect to \(device.name): \(message)")
            default:
                guard Date() < deadline else {
                    return .failed("Companion did not connect to \(device.name) within 20 s.")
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
