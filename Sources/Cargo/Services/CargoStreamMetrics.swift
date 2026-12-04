import Foundation
import os

/// The HTTP event loop records media writes. The Mac settings page reads a copy.
final class CargoStreamMetrics: Sendable {
    struct Delivery: Sendable {
        let bytes: Int64
        let duration: Duration
        let finishedAt: Date
    }

    struct Snapshot: Sendable {
        var activeTransfers = 0
        var completedTransfers = 0
        var interruptedTransfers = 0
        var failedRequests = 0
        var lastFailureStatus: Int?
        var lastDelivery: Delivery?
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    func snapshot() -> Snapshot {
        state.withLock { $0 }
    }

    func beginTransfer() {
        state.withLock { $0.activeTransfers += 1 }
    }

    func endTransfer(bytes: Int64, duration: Duration, completed: Bool) {
        state.withLock {
            $0.activeTransfers -= 1
            if completed {
                $0.completedTransfers += 1
                $0.lastDelivery = Delivery(bytes: bytes, duration: duration, finishedAt: .now)
            } else {
                $0.interruptedTransfers += 1
            }
        }
    }

    func recordFailure(status: Int? = nil) {
        state.withLock {
            $0.failedRequests += 1
            if let status { $0.lastFailureStatus = status }
        }
    }
}
