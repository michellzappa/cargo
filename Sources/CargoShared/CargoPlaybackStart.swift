import AVFoundation
import CargoRemoteKit
import CoreMedia

@MainActor
enum CargoPlaybackStart {
    /// Every player seek is exact (cargo#519). With the I-frame stream of the
    /// seek previews in the master playlist, a paused AVPlayer that seeks with
    /// a finite tolerance, such as 0.5 s, jumps to the next preview frame,
    /// loads no segment and never completes the seek. The resume start then
    /// hung in loading. A zero tolerance completes at once.
    static let seekTolerance = CMTime.zero
    static let seekTimeout: Duration = .seconds(20)

    static func seek(
        player: AVPlayer,
        item: AVPlayerItem,
        position: Double,
        mode: CargoRemotePlaybackMode
    ) async -> Bool {
        guard position.isFinite, position >= 0, !Task.isCancelled else { return false }
        let target = CMTime(seconds: position, preferredTimescale: 600)
        guard target.isNumeric else { return false }
        if mode == .hls, position > 0 {
            // Event playlists expand as the resident generates segments.
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(15))
            while !item.seekableTimeRanges.contains(where: {
                let range = $0.timeRangeValue
                return target >= range.start && target < range.end
            }) {
                guard clock.now < deadline, item.status != .failed, !Task.isCancelled else { return false }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        guard !Task.isCancelled, player.currentItem === item else { return false }
        // A seek that never completes ends as a failed resume, not an endless "loading".
        let watchdog = Task { @MainActor in
            try? await Task.sleep(for: seekTimeout)
            if !Task.isCancelled { item.cancelPendingSeeks() }
        }
        defer { watchdog.cancel() }
        return await player.seek(to: target, toleranceBefore: seekTolerance, toleranceAfter: seekTolerance)
    }
}
