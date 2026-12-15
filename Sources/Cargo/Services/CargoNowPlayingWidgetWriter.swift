import CargoRemoteKit
import Foundation
import OSLog
import WidgetKit

/// Writes what plays on each screen to `now-playing.json` in the App Group container, for the Mac widget (#125).
///
/// The widget extension is sandboxed. It has no token and no network, so it reads this file. The rules for
/// which rows show, how often the file changes and when it counts as stale are `CargoNowPlayingWidgetSnapshot`
/// in CargoRemoteKit.
@MainActor
final class CargoNowPlayingWidgetWriter {
    private let players: () -> [CargoRemotePlayerState]
    private let directory: URL?
    private let reload: () -> Void
    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "widget")
    private var lastSnapshot: CargoNowPlayingWidgetSnapshot?
    private var lastWriteAt: Date?
    private var deferred: Task<Void, Never>?
    /// How many files this writer wrote. A test reads it.
    private(set) var writeCount = 0

    init(
        directory: URL? = CargoNowPlayingWidgetWriter.groupContainer(),
        reload: @escaping () -> Void = { WidgetCenter.shared.reloadAllTimelines() },
        players: @escaping () -> [CargoRemotePlayerState]
    ) {
        self.directory = directory
        self.reload = reload
        self.players = players
    }

    /// The App Group container. The identifier comes from the `CargoAppGroup` Info.plist key, which holds
    /// the `CARGO_APP_GROUP` setting of `project.yml`, so the entitlement and the code name one group.
    static func groupContainer(bundle: Bundle = .main) -> URL? {
        guard let group = bundle.object(forInfoDictionaryKey: CargoNowPlayingWidgetSnapshot.appGroupInfoKey) as? String,
              !group.isEmpty, !group.contains("$(") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    /// Call after each change of the screens. Writes the file when the rules say so, else waits.
    func playersChanged(now: Date = Date()) {
        guard directory != nil else { return }
        let next = CargoNowPlayingWidgetSnapshot.make(players: players(), now: now)
        if CargoNowPlayingWidgetSnapshot.shouldWrite(previous: lastSnapshot, next: next, lastWriteAt: lastWriteAt, now: now) {
            deferred?.cancel()
            deferred = nil
            write(next, now: now)
            return
        }
        // A change inside the minimum gap is not lost: look again when the gap ends.
        guard let lastSnapshot, let lastWriteAt, !next.hasSameRows(as: lastSnapshot), deferred == nil else { return }
        let wait = max(0.5, CargoNowPlayingWidgetSnapshot.minimumWriteSeconds - now.timeIntervalSince(lastWriteAt))
        deferred = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.deferred = nil
            self?.playersChanged()
        }
    }

    private func write(_ snapshot: CargoNowPlayingWidgetSnapshot, now: Date) {
        guard let directory else { return }
        do {
            let url = directory.appendingPathComponent(CargoNowPlayingWidgetSnapshot.fileName)
            try snapshot.encoded().write(to: url, options: .atomic)
            lastSnapshot = snapshot
            lastWriteAt = now
            writeCount += 1
            reload()
        } catch {
            logger.error("could not write the widget file: \(error.localizedDescription, privacy: .public)")
        }
    }
}
