import CargoRemoteKit
import Foundation

// Sends playback.started, playback.paused and playback.stopped to extensions (ADR 0004, #428).
// The resident opens a session when a screen gets a playback session ("stream opened" in the
// playback-health log). The screen's player state then says pause and stop.

enum CargoPlaybackHookKind: Equatable, Sendable {
    case started, paused, stopped

    var event: CargoExtensionHookEvent {
        switch self {
        case .started: .playbackStarted
        case .paused: .playbackPaused
        case .stopped: .playbackStopped
        }
    }
}

struct CargoPlaybackHookSubject: Equatable, Sendable {
    let libraryItemID: String
    let season: Int?
    let episode: Int?
}

struct CargoPlaybackHookEvent: Equatable, Sendable {
    let kind: CargoPlaybackHookKind
    let subject: CargoPlaybackHookSubject
}

/// The Mac resident side that turns a hook event into an extension hook.
@MainActor
protocol CargoRemotePlaybackHookEmitting: AnyObject {
    func emitPlaybackHook(_ event: CargoExtensionHookEvent, libraryItemID: String, season: Int?, episode: Int?)
}

/// The pure state of the playback hooks, one open session per screen. The caller passes the clock.
/// - `started` once per session, when the resident opens it. A range request does not open one.
/// - `paused` and `stopped` wait `debounceSeconds` and cancel when the player plays again, so a
///   seek (the player reports paused or idle for a moment) sends nothing.
/// - A resume sends nothing: there is no `playback.resumed` hook.
/// - A state about another item (a late report of the last episode) is ignored.
struct CargoPlaybackHookTracker: Sendable {
    static let debounceSeconds: TimeInterval = 3
    /// A session whose screen never posts a player state ends after this long.
    static let silenceSeconds: TimeInterval = 60

    private struct Open {
        let subject: CargoPlaybackHookSubject
        var lastSeen: Date
        var sawState = false
        var pausedSent = false
        var pauseDue: Date?
        var stopDue: Date?
    }

    private var open: [UUID: Open] = [:]

    var hasOpenSessions: Bool { !open.isEmpty }

    /// A screen got a playback session. A session that was still open on the screen ends first.
    mutating func sessionOpened(screen: UUID, subject: CargoPlaybackHookSubject, now: Date) -> [CargoPlaybackHookEvent] {
        var events: [CargoPlaybackHookEvent] = []
        if let old = open[screen] { events.append(CargoPlaybackHookEvent(kind: .stopped, subject: old.subject)) }
        open[screen] = Open(subject: subject, lastSeen: now)
        events.append(CargoPlaybackHookEvent(kind: .started, subject: subject))
        return events
    }

    /// The screen posted its player state.
    mutating func observe(
        screen: UUID, status: CargoRemotePlayerStatus, libraryItemID: String?, now: Date
    ) {
        guard var entry = open[screen] else { return }
        if let libraryItemID, libraryItemID != entry.subject.libraryItemID { return }
        entry.sawState = true
        entry.lastSeen = now
        switch status {
        case .playing, .loading:
            entry.pauseDue = nil
            entry.stopDue = nil
            entry.pausedSent = false
        case .paused:
            entry.stopDue = nil
            if !entry.pausedSent, entry.pauseDue == nil { entry.pauseDue = now.addingTimeInterval(Self.debounceSeconds) }
        case .idle, .ended, .failed:
            entry.pauseDue = nil
            if entry.stopDue == nil { entry.stopDue = now.addingTimeInterval(Self.debounceSeconds) }
        }
        open[screen] = entry
    }

    /// The screen left (withdrew its state or lost its connection).
    mutating func screenGone(_ screen: UUID) -> [CargoPlaybackHookEvent] {
        guard let entry = open.removeValue(forKey: screen) else { return [] }
        return [CargoPlaybackHookEvent(kind: .stopped, subject: entry.subject)]
    }

    /// Ends the sessions of screens that posted state and are no longer connected.
    mutating func reconcile(connected: Set<UUID>) -> [CargoPlaybackHookEvent] {
        let gone = open.filter { $0.value.sawState && !connected.contains($0.key) }.map(\.key)
        return gone.flatMap { screenGone($0) }
    }

    /// The events whose debounce ended.
    mutating func due(now: Date) -> [CargoPlaybackHookEvent] {
        var events: [CargoPlaybackHookEvent] = []
        for (screen, var entry) in open {
            if let stopDue = entry.stopDue, stopDue <= now {
                open[screen] = nil
                events.append(CargoPlaybackHookEvent(kind: .stopped, subject: entry.subject))
            } else if let pauseDue = entry.pauseDue, pauseDue <= now {
                entry.pauseDue = nil
                entry.pausedSent = true
                open[screen] = entry
                events.append(CargoPlaybackHookEvent(kind: .paused, subject: entry.subject))
            } else if !entry.sawState, now.timeIntervalSince(entry.lastSeen) >= Self.silenceSeconds {
                open[screen] = nil
                events.append(CargoPlaybackHookEvent(kind: .stopped, subject: entry.subject))
            }
        }
        return events
    }
}

/// Holds the tracker on the main actor and runs a one-second timer while a session is open.
@MainActor
final class CargoPlaybackHookEmitter {
    private var tracker = CargoPlaybackHookTracker()
    private var timer: Task<Void, Never>?
    /// Sends one event. The router sets it.
    var emit: @MainActor (CargoPlaybackHookEvent) -> Void = { _ in }
    /// The screens that are connected now. The router sets it.
    var connectedScreens: @MainActor () -> Set<UUID> = { [] }

    func sessionOpened(screen: UUID, subject: CargoPlaybackHookSubject) {
        deliver(tracker.sessionOpened(screen: screen, subject: subject, now: Date()))
        startTimer()
    }

    func observe(screen: UUID, status: CargoRemotePlayerStatus, libraryItemID: String?) {
        tracker.observe(screen: screen, status: status, libraryItemID: libraryItemID, now: Date())
    }

    func screenWithdrawn(_ screen: UUID) {
        deliver(tracker.screenGone(screen))
    }

    private func deliver(_ events: [CargoPlaybackHookEvent]) {
        for event in events { emit(event) }
    }

    private func startTimer() {
        guard timer == nil, tracker.hasOpenSessions else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                if !self.tick() {
                    self.timer = nil
                    return
                }
            }
        }
    }

    /// Returns false when no session is open any more.
    private func tick() -> Bool {
        deliver(tracker.reconcile(connected: connectedScreens()))
        deliver(tracker.due(now: Date()))
        return tracker.hasOpenSessions
    }
}
