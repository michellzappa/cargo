import Foundation
import Observation

enum CargoUndoAction: Hashable {
    case libraryTrash(String)
    case transfer(Int)
    case putIOFile(Int)
    case viewingEntry(UUID)

    var pendingMessage: String {
        switch self {
        case .libraryTrash: "Moving to Trash…"
        case .transfer: "Removing transfer…"
        case .putIOFile: "Deleting from Put.io…"
        case .viewingEntry: "Removing viewing entry…"
        }
    }
}

@MainActor
@Observable
final class CargoUndoQueue {
    private let delay: Duration
    @ObservationIgnored private var tasks: [CargoUndoAction: Task<Void, Never>] = [:]
    @ObservationIgnored var onChange: (() -> Void)?
    private(set) var pending: Set<CargoUndoAction> = []

    init(delay: Duration = .seconds(6)) {
        self.delay = delay
    }

    var message: String? {
        if pending.count == 1 { return pending.first?.pendingMessage }
        return pending.isEmpty ? nil : "\(pending.count) actions pending"
    }

    var undoLabel: String { pending.count > 1 ? "Undo All" : "Undo" }

    func enqueue(_ action: CargoUndoAction, perform: @escaping @MainActor () async -> Void) {
        guard tasks[action] == nil else { return }
        tasks[action] = Task { [weak self, delay] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.tasks[action] = nil
            self.pending.remove(action)
            self.onChange?()
            await perform()
        }
        pending.insert(action)
        onChange?()
    }

    func undoAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        pending.removeAll()
        onChange?()
    }
}
