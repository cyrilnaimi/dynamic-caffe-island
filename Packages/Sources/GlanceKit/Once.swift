import Foundation

/// Runs an async operation at most once and shares the result with every
/// caller, so several requirement rows can rely on one test read.
public actor Once<Value: Sendable> {
    private let operation: @Sendable () async -> Value
    private var task: Task<Value, Never>?

    public init(_ operation: @escaping @Sendable () async -> Value) {
        self.operation = operation
    }

    public func value() async -> Value {
        if let task { return await task.value }
        let t = Task { await operation() }
        task = t
        return await t.value
    }
}
