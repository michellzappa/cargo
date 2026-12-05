import CargoRemoteKit
import Foundation

/// In-memory player state and command queues for the resident. State is
/// ephemeral: a screen's state and queue go away when its presence lease
/// expires. A queued command that nobody takes within its lifetime is dropped.
@MainActor
final class CargoRemotePlayerRegistry {
    static let maximumQueuedCommands = 32
    static let maximumWaitSeconds = 25

    private struct Waiter {
        let continuation: CheckedContinuation<CargoRemotePlayerCommand?, Never>
        let timeout: Task<Void, Never>
    }

    private let presence: CargoRemotePresenceRegistry
    private var states: [UUID: CargoRemotePlayerState] = [:]
    private var queues: [UUID: [CargoRemotePlayerCommand]] = [:]
    private var waiters: [UUID: [UUID: Waiter]] = [:]

    /// Called when player state changes, so the event revision can advance.
    var onChange: (() -> Void)?

    /// A screen stays suspended after this many seconds without a poll.
    static let suspendedAfterSeconds: TimeInterval = 30

    /// True for screens whose queue must survive a lapsed presence lease, so a
    /// woken screen can still take the command that woke it.
    var keepsQueue: @MainActor (UUID) -> Bool = { _ in false }
    private var lastPollAt: [UUID: Date] = [:]

    init(presence: CargoRemotePresenceRegistry) {
        self.presence = presence
    }

    // MARK: State

    /// Stores the state of one screen. The caller supplies the screen's
    /// presence peer; ID, name and platform come from it, not from the body.
    @discardableResult
    func update(_ state: CargoRemotePlayerState, peer: CargoRemotePeer, now: Date = Date()) -> CargoRemotePlayerState {
        let stored = CargoRemotePlayerState(
            screenID: peer.id,
            screenName: peer.name,
            platform: peer.platform,
            status: state.status,
            libraryItemID: state.libraryItemID,
            title: state.title,
            season: state.season,
            episode: state.episode,
            positionSeconds: state.positionSeconds,
            durationSeconds: state.durationSeconds,
            subtitleTrackID: state.subtitleTrackID,
            audioTrackID: state.audioTrackID,
            subtitleTracks: state.subtitleTracks,
            audioTracks: state.audioTracks,
            errorMessage: state.errorMessage,
            sleepTimerEndsAt: state.sleepTimerEndsAt,
            sleepAtEndOfItem: state.sleepAtEndOfItem,
            inFront: state.inFront,
            updatedAt: now
        )
        states[peer.id] = stored
        onChange?()
        return stored
    }

    /// All screen states, sorted by screen name. Drops states of screens that
    /// are no longer connected.
    func players(now: Date = Date()) -> [CargoRemotePlayerState] {
        prune(now: now)
        return states.values.sorted {
            ($0.screenName.lowercased(), $0.screenID.uuidString) < ($1.screenName.lowercased(), $1.screenID.uuidString)
        }
    }

    // MARK: Commands

    enum EnqueueError: Error, Equatable {
        case queueFull
    }

    /// Queues a command for its target screen and wakes a waiting long-poll.
    func enqueue(_ command: CargoRemotePlayerCommand, now: Date = Date()) throws {
        dropExpired(now: now)
        var queue = queues[command.targetScreenID] ?? []
        guard queue.count < Self.maximumQueuedCommands else { throw EnqueueError.queueFull }
        queue.append(command)
        queues[command.targetScreenID] = queue
        for id in Array((waiters[command.targetScreenID] ?? [:]).keys) {
            finishWaiter(screen: command.targetScreenID, waiter: id, with: command)
        }
        onChange?()
    }

    /// The commands queued for a screen that have not expired.
    func pending(for screenID: UUID, now: Date = Date()) -> [CargoRemotePlayerCommand] {
        dropExpired(now: now)
        return queues[screenID] ?? []
    }

    /// Returns the next command for a screen. `after` is the ID of the last
    /// command the screen handled: the registry removes it and everything
    /// queued before it. Without a queued command the call waits up to `wait`
    /// seconds (at most 25) and then returns nil. It suspends instead of
    /// blocking, and ends early when the calling task is cancelled.
    func next(
        for screenID: UUID,
        after: UUID?,
        wait: TimeInterval
    ) async -> CargoRemotePlayerCommand? {
        lastPollAt[screenID] = Date()
        let command = await waitForCommand(for: screenID, after: after, wait: wait)
        lastPollAt[screenID] = Date()
        return command
    }

    /// True when the screen holds no poll and its last poll (or, without one,
    /// its connect time) is older than 30 s.
    func isSuspended(_ screenID: UUID, connectedAt: Date, now: Date = Date()) -> Bool {
        if !(waiters[screenID] ?? [:]).isEmpty { return false }
        let last = lastPollAt[screenID] ?? connectedAt
        return now.timeIntervalSince(last) > Self.suspendedAfterSeconds
    }

    private func waitForCommand(
        for screenID: UUID,
        after: UUID?,
        wait: TimeInterval
    ) async -> CargoRemotePlayerCommand? {
        if let after, let queue = queues[screenID], let index = queue.firstIndex(where: { $0.id == after }) {
            queues[screenID] = Array(queue.dropFirst(index + 1))
        }
        if let command = pending(for: screenID).first { return command }
        let seconds = min(max(wait, 0), TimeInterval(Self.maximumWaitSeconds))
        guard seconds > 0, !Task.isCancelled else { return nil }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CargoRemotePlayerCommand?, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                // A newer poll from the same screen replaces an older one.
                for id in Array((waiters[screenID] ?? [:]).keys) {
                    finishWaiter(screen: screenID, waiter: id, with: nil)
                }
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled else { return }
                    self?.finishWaiter(screen: screenID, waiter: waiterID, with: nil)
                }
                waiters[screenID, default: [:]][waiterID] = Waiter(continuation: continuation, timeout: timeout)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishWaiter(screen: screenID, waiter: waiterID, with: nil)
            }
        }
    }

    var waiterCount: Int { waiters.values.reduce(0) { $0 + $1.count } }

    // MARK: Private

    private func finishWaiter(screen: UUID, waiter id: UUID, with command: CargoRemotePlayerCommand?) {
        guard let waiter = waiters[screen]?.removeValue(forKey: id) else { return }
        if waiters[screen]?.isEmpty == true { waiters.removeValue(forKey: screen) }
        waiter.timeout.cancel()
        waiter.continuation.resume(returning: command)
    }

    private func dropExpired(now: Date) {
        for (screen, queue) in queues {
            let live = queue.filter { $0.expiresAt > now }
            if live.isEmpty { queues.removeValue(forKey: screen) } else if live.count != queue.count { queues[screen] = live }
        }
    }

    private func prune(now: Date) {
        let connected = Set(presence.snapshot(now: now).clients.map(\.id))
        let gone = states.keys.filter { !connected.contains($0) }
        for id in gone { states.removeValue(forKey: id) }
        for id in queues.keys where !connected.contains(id) && !keepsQueue(id) { queues.removeValue(forKey: id) }
        for id in lastPollAt.keys where !connected.contains(id) { lastPollAt.removeValue(forKey: id) }
        if !gone.isEmpty { onChange?() }
    }
}
