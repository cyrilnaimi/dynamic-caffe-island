import Foundation
import Network

public protocol NetworkGating: AnyObject, Sendable {
    var isSatisfied: Bool { get }
    /// Called with the new value whenever reachability changes.
    func observe(_ handler: @escaping @Sendable (Bool) -> Void) -> ObservationToken
}

/// Network reachability for glances that talk to a server (contract N-1).
/// Used by GitHub Inbox only; Usage Rings makes no request of its own.
public final class NetworkGate: NetworkGating, @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "ch.dynamic-caffe-island.glance.network", qos: .utility)
    private let lock = NSLock()
    private var satisfied = true
    private var handlers: [UUID: @Sendable (Bool) -> Void] = [:]

    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.update(path.status == .satisfied)
        }
        monitor.start(queue: queue)
    }

    deinit { monitor.cancel() }

    public var isSatisfied: Bool {
        lock.lock(); defer { lock.unlock() }
        return satisfied
    }

    public func observe(_ handler: @escaping @Sendable (Bool) -> Void) -> ObservationToken {
        let id = UUID()
        lock.lock()
        handlers[id] = handler
        lock.unlock()
        return ObservationToken { [weak self] in
            self?.lock.lock()
            self?.handlers[id] = nil
            self?.lock.unlock()
        }
    }

    private func update(_ value: Bool) {
        lock.lock()
        let changed = value != satisfied
        satisfied = value
        let toNotify = changed ? Array(handlers.values) : []
        lock.unlock()
        toNotify.forEach { $0(value) }
    }
}
