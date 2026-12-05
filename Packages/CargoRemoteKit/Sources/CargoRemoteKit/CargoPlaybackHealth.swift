import Foundation

/// What a screen's player sees while it plays: its buffer, the rate it
/// measures and its stalls. The resident logs it next to its own numbers,
/// so a stall shows whether the network, the Mac or the file caused it.
public struct CargoPlaybackHealthReport: Codable, Equatable, Sendable {
    public enum Event: String, Codable, Sendable {
        /// A periodic sample while the player plays.
        case sample
        /// The player ran out of media and stopped.
        case stallStart
        /// The player plays again after a stall.
        case stallEnd
    }

    public let playbackSessionID: String
    public let platform: String
    public let event: Event
    public let positionSeconds: Double?
    /// Seconds of media loaded ahead of the play head.
    public let bufferedSeconds: Double?
    /// The download rate the player measured (AVPlayerItemAccessLog observedBitrate).
    public let observedBitsPerSecond: Double?
    /// The rate the media needs (AVPlayerItemAccessLog indicatedBitrate), when known.
    public let indicatedBitsPerSecond: Double?
    /// Stalls in this playback so far.
    public let stallCount: Int
    /// The length of the stall that ended, for `stallEnd`.
    public let stallSeconds: Double?

    public init(
        playbackSessionID: String,
        platform: String,
        event: Event,
        positionSeconds: Double?,
        bufferedSeconds: Double?,
        observedBitsPerSecond: Double?,
        indicatedBitsPerSecond: Double?,
        stallCount: Int,
        stallSeconds: Double? = nil
    ) {
        self.playbackSessionID = playbackSessionID
        self.platform = platform
        self.event = event
        self.positionSeconds = positionSeconds
        self.bufferedSeconds = bufferedSeconds
        self.observedBitsPerSecond = observedBitsPerSecond
        self.indicatedBitsPerSecond = indicatedBitsPerSecond
        self.stallCount = stallCount
        self.stallSeconds = stallSeconds
    }
}
