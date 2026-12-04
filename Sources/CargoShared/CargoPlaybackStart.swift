import AVFoundation
import CargoRemoteKit
import CoreMedia

@MainActor
enum CargoPlaybackStart {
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
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        return await player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
    }
}
