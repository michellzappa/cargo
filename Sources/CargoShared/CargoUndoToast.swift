import struct CargoRemoteKit.CargoToast

extension CargoUndoQueue {
    /// The queue as a toast. The queue clears it, so it stays until then.
    var toast: CargoToast? {
        message.map { CargoToast.undo(message: $0, actionLabel: undoLabel) }
    }
}
