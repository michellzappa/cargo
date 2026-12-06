import AVFoundation
import CargoRemoteKit
import Foundation
import Observation

/// Skips the sponsor segments of one playback session (#308). iPhone and Apple TV share it. It watches the
/// player position, seeks past a segment when playback enters it, and publishes the "Skipped sponsor" toast
/// with a Back action. The player view draws `toast` through the shared toast stack.
@MainActor
@Observable
final class CargoSkipPlayback {
    private(set) var toast: CargoToast?

    @ObservationIgnored private var skipper = CargoSponsorSkipper(segments: [])
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private weak var observedPlayer: AVPlayer?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    /// Starts watching `player`. A session without segments adds no observer.
    func attach(to player: AVPlayer, segments: [CargoSkipSegment]?) {
        detach()
        skipper = CargoSponsorSkipper(segments: segments ?? [])
        guard !skipper.isEmpty else { return }
        observedPlayer = player
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self, weak player] time in
            MainActor.assumeIsolated {
                guard let self, let player, player.timeControlStatus == .playing else { return }
                self.check(position: time.seconds, player: player)
            }
        }
    }

    func detach() {
        if let observer, let observedPlayer { observedPlayer.removeTimeObserver(observer) }
        observer = nil
        observedPlayer = nil
        dismissTask?.cancel()
        toast = nil
    }

    /// Seeks back to the start of the segment that the last skip passed. The segment plays from now on.
    func back() {
        guard let start = skipper.back(), let player = observedPlayer else { return }
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        clearToast()
    }

    private func check(position: Double, player: AVPlayer) {
        guard let skip = skipper.skip(at: position) else { return }
        player.seek(to: CMTime(seconds: skip.target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        toast = CargoToast.skipped(skip.segment)
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.clearToast()
        }
    }

    private func clearToast() {
        dismissTask?.cancel()
        toast = nil
    }
}
