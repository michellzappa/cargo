import CargoRemoteKit
import Foundation

/// The Mac is a controller. It lists screens and sends player commands.
/// On the resident it reads the local player registry. In client mode it
/// reads the snapshot and posts to the resident.
extension CargoCoordinator {
    private static let lastScreenKey = "lastPlayScreenID"

    /// Apple TVs that are online, sorted by name.
    var playScreens: [CargoRemotePlayerState] {
        let players = isRemoteClientMode
            ? (remoteClientSession.snapshot?.players ?? [])
            : (playerRegistry?.players() ?? [])
        return players.filter { $0.platform == "tvOS" }
    }

    /// The last screen used if it is online, else the first online screen.
    var currentPlayScreen: CargoRemotePlayerState? {
        let screens = playScreens
        let last = UserDefaults.standard.string(forKey: Self.lastScreenKey).flatMap(UUID.init)
        return screens.first { $0.screenID == last } ?? screens.first
    }

    /// The screen that shows Now Playing in the menu bar menu.
    var nowPlayingScreen: CargoRemotePlayerState? {
        let active = playScreens.filter { [.playing, .paused, .loading].contains($0.status) }
        return active.first { $0.screenID == currentPlayScreen?.screenID } ?? active.first
    }

    var infuseAvailable: Bool {
        isRemoteClientMode
            ? remoteClientSession.snapshot?.appleTV?.connected == true
            : appleTVPlayback.isConnected
    }

    func sendPlayerAction(_ action: CargoRemotePlayerAction, to screen: CargoRemotePlayerState) async throws {
        if case .play = action {
            UserDefaults.standard.set(screen.screenID.uuidString, forKey: Self.lastScreenKey)
        }
        if isRemoteClientMode {
            guard let client = remoteClientSession.client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
            _ = try await client.sendPlayerCommand(
                target: screen.screenID, action: action, issuedByName: remoteClientSession.defaultClientName
            )
        } else if let playerRegistry {
            let command = CargoRemotePlayerCommand(
                targetScreenID: screen.screenID,
                issuedByName: Host.current().localizedName ?? "Cargo",
                issuedAt: Date(),
                action: action
            )
            try playerRegistry.enqueue(command)
        }
    }
}
