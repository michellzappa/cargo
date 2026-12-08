import CargoRemoteKit
import Foundation

// Clean-up of watched titles (#105). The rule lives in CargoRemoteKit (`CargoLibraryCleanup`). This file feeds it
// the resident's state and moves each due title to the Trash through the library trash queue, so Theater links
// still protect a file and the Watchlist rule applies when the trash completes.

extension CargoCoordinator {
    /// The clean-up report of the resident's own state.
    func libraryCleanupReport(now: Date = Date()) -> CargoCleanupReport {
        let shelves = state.settings.shelves
        let pendingIDs = Set(state.libraryTrashQueue.map(\.display.libraryItemID))
        let items = state.libraryItems
            .filter { !pendingIDs.contains($0.id) }
            .map { item in
                CargoCleanupLibraryItem(
                    id: item.id, title: item.displayTitle, personalTitle: item.personalTitle(metadata: state.metadata[item.id]),
                    episodes: item.episodes, isOnKeptShelf: CargoShelf.keepsTitles(shelfID: item.shelfID, shelves: shelves)
                )
            }
        return CargoLibraryCleanup.evaluate(
            items: items, catalog: state.personalCatalog, settings: state.settings.libraryCleanup, now: now,
            libraryAvailable: watchlistLibraryAvailable
        )
    }

    /// The report the Mac shows. A Mac that connects to a resident shows the resident's report.
    var dashboardLibraryCleanup: CargoCleanupReport? {
        if isRemoteClientMode { return remoteClientSession.snapshot?.libraryCleanup }
        return libraryCleanupReport()
    }

    /// Stores the date clean-up became active. The first run with the feature sets it. Turning clean-up off clears it.
    func ensureCleanupActiveSince(now: Date = Date()) {
        guard !isRemoteClientMode, state.settings.libraryCleanup.syncActiveSince(now: now) else { return }
        persistQuietly()
    }

    /// Runs the rule after a library scan: once a day, and when the scan changed the library.
    func runLibraryCleanupIfNeeded(libraryChanged: Bool, now: Date = Date()) {
        guard !isRemoteClientMode, state.settings.libraryCleanup.enabled else { return }
        ensureCleanupActiveSince(now: now)
        noticeLeavingSoon(now: now)
        let dayPassed = state.lastCleanupRunAt.map { now.timeIntervalSince($0) >= 86_400 } ?? true
        guard libraryChanged || dayPassed else { return }
        runLibraryCleanup(now: now)
    }

    /// Posts one notice a day that names the titles that entered the Leaving Soon window. A title is named once.
    /// It stays silent while the library is offline or Notifications is off.
    func noticeLeavingSoon(now: Date = Date()) {
        guard !isRemoteClientMode, state.settings.libraryCleanup.enabled, state.settings.notificationsEnabled else { return }
        let report = libraryCleanupReport(now: now)
        guard !report.libraryOffline else { return }
        // Forget titles that left the done list, so a title that comes back is named again.
        let doneIDs = Set(report.titles.map(\.id))
        let known = state.leavingNoticeIDs.filter(doneIDs.contains)
        if known != state.leavingNoticeIDs {
            state.leavingNoticeIDs = known
            persistQuietly()
        }
        if let last = state.lastLeavingNoticeAt, Calendar.current.isDate(last, inSameDayAs: now) { return }
        guard let notice = report.leavingSoonNotice(at: now, alreadyNoticed: Set(known)) else { return }
        state.leavingNoticeIDs = known + notice.titleIDs
        state.lastLeavingNoticeAt = now
        persistQuietly()
        onLeavingSoonNotice?(notice.title, notice.body)
    }

    /// Asks the library trash queue to take every title that is due. Never runs when clean-up is off or the library
    /// volume is offline. A title with no viewing events is never due. Returns the titles it queued or moved.
    @discardableResult
    func runLibraryCleanup(now: Date = Date()) -> [CargoCleanupTitle] {
        guard !isRemoteClientMode, state.settings.libraryCleanup.enabled else { return [] }
        ensureCleanupActiveSince(now: now)
        let report = libraryCleanupReport(now: now)
        guard !report.libraryOffline else { return [] }
        state.lastCleanupRunAt = now
        persistQuietly()
        var handled: [CargoCleanupTitle] = []
        for title in report.due(at: now) {
            guard state.libraryItems.contains(where: { $0.id == title.id }),
                  !state.libraryTrashQueue.contains(where: { $0.display.libraryItemID == title.id }) else { continue }
            let reason = "Everyone watched \(title.title) on \(Formatters.date.string(from: title.doneAt))."
            do {
                let plan = try prepareLocalLibraryTrash(itemID: title.id, clientID: nil, now: now)
                try confirmLocalLibraryTrash(planID: plan.id, clientID: nil, now: now)
                let waiting = state.libraryTrashQueue.contains { $0.display.libraryItemID == title.id }
                recordHistory(
                    kind: .success, title: waiting ? "Clean-up waits for Theater links" : "Clean-up moved a title to Trash",
                    detail: reason + (waiting ? " Cargo moves it when the last Theater link ends." : "")
                )
                handled.append(title)
            } catch {
                recordHistory(
                    kind: .failure, title: "Clean-up could not move a title",
                    detail: "\(title.title): \(error.localizedDescription)"
                )
            }
        }
        return handled
    }
}
