import AVFoundation
import CargoRemoteKit
import Foundation
import Observation

/// Skips the segments of one playback session. iPhone and Apple TV share it.
///
/// - SponsorBlock segments (#308) and intro markers whose mode is Auto: the player seeks past the segment
///   when playback enters it and shows a "Skipped ..." toast with a Back action.
/// - Intro markers (#334) whose mode is Button: `button` holds the Skip Intro, Skip Recap, Skip Preview,
///   Next Episode or Skip Credits button for the length of the segment. The player view draws it.
/// - Mode Off: the marker does nothing.
///
/// The player view draws `toast` through the shared toast stack.
@MainActor
@Observable
final class CargoSkipPlayback {
    private(set) var toast: CargoToast?
    private(set) var button: CargoSkipButton?

    @ObservationIgnored private var skipper = CargoSponsorSkipper(segments: [])
    @ObservationIgnored private var segments: [CargoSkipSegment] = []
    @ObservationIgnored private var introMode = CargoSkipMode.button
    @ObservationIgnored private var creditsMode = CargoSkipMode.button
    @ObservationIgnored private var onNextEpisode: (() -> Void)?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private weak var observedPlayer: AVPlayer?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    /// The mode of Skip Intro on this device.
    static var storedIntroMode: CargoSkipMode {
        CargoSkipMode(storageValue: UserDefaults.standard.string(forKey: CargoSkipMode.introStorageKey))
    }

    /// The mode of Skip Credits on this device.
    static var storedCreditsMode: CargoSkipMode {
        CargoSkipMode(storageValue: UserDefaults.standard.string(forKey: CargoSkipMode.creditsStorageKey))
    }

    /// Starts watching `player`. A session without segments adds no observer. `onNextEpisode` is set when the
    /// title has a next episode that this screen can play: the credits button then reads Next Episode.
    func attach(to player: AVPlayer, segments: [CargoSkipSegment]?, onNextEpisode: (() -> Void)? = nil) {
        detach()
        self.segments = segments ?? []
        self.onNextEpisode = onNextEpisode
        introMode = Self.storedIntroMode
        creditsMode = Self.storedCreditsMode
        skipper = CargoSponsorSkipper(
            segments: CargoIntroMarkers.autoSegments(self.segments, intro: introMode, credits: creditsMode)
        )
        let hasButtons = self.segments.contains {
            $0.isMarker && CargoIntroMarkers.mode(for: $0.category, intro: introMode, credits: creditsMode) == .button
        }
        guard !skipper.isEmpty || hasButtons else { return }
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
        button = nil
    }

    /// Runs the button: Next Episode plays the next episode, the others seek to the end of the segment.
    func pressButton() {
        guard let button else { return }
        self.button = nil
        if button.playsNextEpisode, let onNextEpisode {
            onNextEpisode()
        } else if let player = observedPlayer {
            seek(player, to: button.segment.end)
        }
    }

    /// Seeks back to the start of the segment that the last skip passed. The segment plays from now on.
    func back() {
        guard let start = skipper.back(), let player = observedPlayer else { return }
        seek(player, to: start)
        clearToast()
    }

    private func check(position: Double, player: AVPlayer) {
        let next = CargoSkipButton.current(
            at: position, segments: segments, introMode: introMode, creditsMode: creditsMode,
            hasNextEpisode: onNextEpisode != nil
        )
        if next != button { button = next }
        guard let skip = skipper.skip(at: position) else { return }
        seek(player, to: skip.target)
        toast = CargoToast.skipped(skip.segment)
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.clearToast()
        }
    }

    private func seek(_ player: AVPlayer, to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func clearToast() {
        dismissTask?.cancel()
        toast = nil
    }
}
