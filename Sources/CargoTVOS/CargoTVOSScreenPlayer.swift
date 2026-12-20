import CargoRemoteKit

/// The Apple TV player is the TV's Cargo screen: remote commands run on its core.
extension CargoPlayerCore: CargoScreenPlayer {
    /// The resident presses the TV's own volume button, so no step reaches this screen.
    func stepVolume(_ step: Int) {}

    func useSubtitle(language: String) {
        onUseSubtitle?(language)
    }
}
