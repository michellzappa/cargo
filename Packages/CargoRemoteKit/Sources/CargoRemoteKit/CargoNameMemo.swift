import Foundation
import os

/// Remembers the result of a pure function of one name. The snapshot cleans and normalizes the same
/// release names and titles on every rebuild, and each of those rules runs several regular expressions.
/// The function must depend on the name only. A full memo starts again, so it never grows without a limit.
public final class CargoNameMemo<Value: Sendable>: Sendable {
    /// A longer text is a description, not a name. It is computed each time.
    private static var longestName: Int { 400 }

    private let capacity: Int
    private let values = OSAllocatedUnfairLock<[String: Value]>(initialState: [:])

    public init(capacity: Int = 20_000) {
        self.capacity = capacity
    }

    public func value(for name: String, compute: (String) -> Value) -> Value {
        guard name.utf8.count <= Self.longestName else { return compute(name) }
        if let known = values.withLock({ $0[name] }) { return known }
        let value = compute(name)
        values.withLock { values in
            if values.count >= capacity { values.removeAll(keepingCapacity: true) }
            values[name] = value
        }
        return value
    }
}
