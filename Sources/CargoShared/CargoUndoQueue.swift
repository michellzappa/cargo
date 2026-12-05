import Foundation
import Observation

enum CargoUndoAction: Hashable {
    case libraryTrash(String)
    case transfer(Int)
    case putIOFile(Int)
    case viewingEntry(UUID)
    case subscription(UUID)
    case theaterRecord(String)
    case inboxFile(String)
    /// A title that leaves To Watch or Watched. These run at once, with no undo.
    case leaveToWatch(String)
    case leaveWatched(String)
    /// A Discover seed that the person removes.
    case discoverSeed(String)
    /// A Discover video or a whole channel that the person hides. The feedback goes out after the undo delay.
    case discoverVideo(String)
    case discoverChannel(String)

    var pendingMessage: String {
        switch self {
        case .libraryTrash: "Moving to Trash…"
        case .transfer: "Removing transfer…"
        case .putIOFile: "Deleting from Put.io…"
        case .viewingEntry: "Removing viewing entry…"
        case .subscription: "Unsubscribing…"
        case .theaterRecord: "Deleting Theater record…"
        case .inboxFile: "Moving to Trash…"
        case .leaveToWatch, .leaveWatched: "Updating Watchlist…"
        case .discoverSeed: "Removing Discover seed…"
        case .discoverVideo, .discoverChannel: "Saving feedback…"
        }
    }
}

@MainActor
@Observable
final class CargoUndoQueue {
    private let delay: Duration
    @ObservationIgnored private var tasks: [CargoUndoAction: Task<Void, Never>] = [:]
    /// A message that names the item, for example the title that moves to the Trash.
    private var messages: [CargoUndoAction: String] = [:]
    @ObservationIgnored var onChange: (() -> Void)?
    private(set) var pending: Set<CargoUndoAction> = []
    private(set) var running: Set<CargoUndoAction> = []

    /// Lists hide these items before the action finishes. An item comes back
    /// after Undo, or when the action fails and the data still holds it.
    var hidden: Set<CargoUndoAction> { pending.union(running) }

    func hides(_ action: CargoUndoAction) -> Bool { pending.contains(action) || running.contains(action) }

    init(delay: Duration = .seconds(6)) {
        self.delay = delay
    }

    var message: String? {
        if pending.count == 1, let action = pending.first { return messages[action] ?? action.pendingMessage }
        return pending.isEmpty ? nil : "\(pending.count) actions pending"
    }

    var undoLabel: String { pending.count > 1 ? "Undo All" : "Undo" }

    /// `message` replaces the generic pending message while this action is the only one.
    func enqueue(_ action: CargoUndoAction, message: String? = nil, perform: @escaping @MainActor () async -> Void) {
        guard tasks[action] == nil, !running.contains(action) else { return }
        messages[action] = message
        tasks[action] = Task { [weak self, delay] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.tasks[action] = nil
            self.running.insert(action)
            self.pending.remove(action)
            self.messages[action] = nil
            self.onChange?()
            await perform()
            self.finish(action)
        }
        pending.insert(action)
        onChange?()
    }

    /// Hides the item and runs the action with no undo delay.
    func runNow(_ action: CargoUndoAction, perform: @escaping @MainActor () async -> Void) {
        guard !hides(action) else { return }
        running.insert(action)
        onChange?()
        Task { [weak self] in
            await perform()
            self?.finish(action)
        }
    }

    private func finish(_ action: CargoUndoAction) {
        running.remove(action)
        onChange?()
    }

    func undoAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        pending.removeAll()
        messages.removeAll()
        onChange?()
    }
}
