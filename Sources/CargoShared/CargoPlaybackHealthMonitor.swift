import AVFoundation
import CargoRemoteKit
import Foundation

/// Watches one AVPlayer and reports its buffer, the rate it gets and its
/// stalls to the resident. It also asks the player to load further ahead,
/// so a short slow spell on the network or the Mac does not empty the buffer.
///
/// A stall is `AVPlayerItem.playbackStalledNotification`: media did not
/// arrive in time. A seek does not post it. The stall ends when the player
/// plays again or pauses.
@MainActor
final class CargoPlaybackHealthMonitor {
    /// AVPlayer picks its own read-ahead when this is 0, often well under a
    /// minute. Five minutes rides out a busy Mac or a Wi-Fi dip. It is a hint:
    /// AVPlayer still caps the buffer by memory, so a 4K file gets less.
    static let forwardBufferSeconds: TimeInterval = 300
    static let sampleInterval: Duration = .seconds(10)

    private let sessionID: String
    private let platform: String
    private let send: (CargoPlaybackHealthReport) -> Void
    private weak var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var stallObserver: NSObjectProtocol?
    private var sampleTask: Task<Void, Never>?
    private var stallStartedAt: Date?
    private(set) var stallCount = 0

    init(sessionID: String, platform: String, send: @escaping (CargoPlaybackHealthReport) -> Void) {
        self.sessionID = sessionID
        self.platform = platform
        self.send = send
    }

    func attach(_ player: AVPlayer) {
        stop()
        self.player = player
        player.currentItem?.preferredForwardBufferDuration = Self.forwardBufferSeconds
        stallObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let item = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let current = self.player?.currentItem, item == ObjectIdentifier(current) else { return }
                self.stallStarted()
            }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.statusChanged() }
        }
        sampleTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.sampleInterval)
                guard !Task.isCancelled, let self, let player = self.player else { return }
                if player.timeControlStatus == .playing { self.report(.sample) }
            }
        }
    }

    /// Stops watching. A stall still open ends here.
    func stop() {
        if stallStartedAt != nil { endStall() }
        sampleTask?.cancel()
        sampleTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        stallObserver = nil
    }

    private func stallStarted() {
        guard stallStartedAt == nil else { return }
        stallStartedAt = Date()
        stallCount += 1
        report(.stallStart)
    }

    private func statusChanged() {
        guard stallStartedAt != nil, let status = player?.timeControlStatus,
              status == .playing || status == .paused else { return }
        endStall()
    }

    private func endStall() {
        guard let started = stallStartedAt else { return }
        stallStartedAt = nil
        report(.stallEnd, stallSeconds: Date().timeIntervalSince(started))
    }

    private func report(_ event: CargoPlaybackHealthReport.Event, stallSeconds: Double? = nil) {
        let item = player?.currentItem
        let now = item?.currentTime().seconds
        let position = now.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let access = item?.accessLog()?.events.last
        send(CargoPlaybackHealthReport(
            playbackSessionID: sessionID,
            platform: platform,
            event: event,
            positionSeconds: position,
            bufferedSeconds: item.flatMap { Self.bufferedAhead(of: $0, at: position) },
            observedBitsPerSecond: access.flatMap { $0.observedBitrate > 0 ? $0.observedBitrate : nil },
            indicatedBitsPerSecond: access.flatMap { $0.indicatedBitrate > 0 ? $0.indicatedBitrate : nil },
            stallCount: stallCount,
            stallSeconds: stallSeconds
        ))
    }

    /// Seconds loaded from the play head to the end of its loaded range.
    private static func bufferedAhead(of item: AVPlayerItem, at position: Double?) -> Double? {
        guard let position else { return nil }
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = range.end.seconds
            guard start.isFinite, end.isFinite else { continue }
            if position >= start - 0.5, position <= end { return max(0, end - position) }
        }
        return 0
    }
}
