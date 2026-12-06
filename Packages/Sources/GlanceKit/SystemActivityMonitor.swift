import AppKit
import Foundation

/// What background refreshes need to know about the Mac right now.
public struct ActivityState: Sendable, Equatable {
    /// Asleep, displays asleep, screen locked, or the user session is in the
    /// background (fast user switching). No refresh may run (FR-006).
    public var isPaused: Bool
    /// Low Power Mode: refresh half as often (research R8).
    public var isLowPower: Bool

    public init(isPaused: Bool = false, isLowPower: Bool = false) {
        self.isPaused = isPaused
        self.isLowPower = isLowPower
    }
}

/// Cancels an observation when cancelled or deallocated.
public final class ObservationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var onCancel: (() -> Void)?

    public init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }

    public func cancel() {
        lock.lock()
        let c = onCancel
        onCancel = nil
        lock.unlock()
        c?()
    }

    deinit { cancel() }
}

public protocol ActivityProviding: AnyObject, Sendable {
    var current: ActivityState { get }
    /// `handler` is called on every change, on an arbitrary queue.
    func observe(_ handler: @escaping @Sendable (ActivityState) -> Void) -> ObservationToken
}

/// Watches sleep/wake, display sleep, screen lock, session switching and
/// Low Power Mode (contract S-2, research R8). One instance can serve every
/// glance.
public final class SystemActivityMonitor: ActivityProviding, @unchecked Sendable {
    public enum PauseReason: Hashable, Sendable {
        case systemSleep, displaySleep, screenLocked, sessionInactive
    }

    public static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    public static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    private let lock = NSLock()
    private var reasons: Set<PauseReason> = []
    private var lowPower: Bool
    private var handlers: [UUID: @Sendable (ActivityState) -> Void] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// - Parameters are injectable so tests can post the notifications.
    public init(
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributedCenter: NotificationCenter = DistributedNotificationCenter.default(),
        localCenter: NotificationCenter = .default,
        lowPowerProvider: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    ) {
        lowPower = lowPowerProvider()
        let pairs: [(NotificationCenter, Notification.Name, PauseReason, Bool)] = [
            (workspaceCenter, NSWorkspace.willSleepNotification, .systemSleep, true),
            (workspaceCenter, NSWorkspace.didWakeNotification, .systemSleep, false),
            (workspaceCenter, NSWorkspace.screensDidSleepNotification, .displaySleep, true),
            (workspaceCenter, NSWorkspace.screensDidWakeNotification, .displaySleep, false),
            (workspaceCenter, NSWorkspace.sessionDidResignActiveNotification, .sessionInactive, true),
            (workspaceCenter, NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive, false),
            (distributedCenter, Self.screenLocked, .screenLocked, true),
            (distributedCenter, Self.screenUnlocked, .screenLocked, false),
        ]
        for (center, name, reason, paused) in pairs {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.update(reason: reason, paused: paused)
            }
            observers.append((center, token))
        }
        let power = localCenter.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
            self?.updateLowPower(lowPowerProvider())
        }
        observers.append((localCenter, power))
    }

    deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }

    public var current: ActivityState {
        lock.lock(); defer { lock.unlock() }
        return ActivityState(isPaused: !reasons.isEmpty, isLowPower: lowPower)
    }

    public func observe(_ handler: @escaping @Sendable (ActivityState) -> Void) -> ObservationToken {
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

    private func update(reason: PauseReason, paused: Bool) {
        lock.lock()
        let before = ActivityState(isPaused: !reasons.isEmpty, isLowPower: lowPower)
        if paused { reasons.insert(reason) } else { reasons.remove(reason) }
        // Waking the system also wakes the displays.
        if !paused, reason == .systemSleep { reasons.remove(.displaySleep) }
        let after = ActivityState(isPaused: !reasons.isEmpty, isLowPower: lowPower)
        let toNotify = before == after ? [] : Array(handlers.values)
        lock.unlock()
        toNotify.forEach { $0(after) }
    }

    private func updateLowPower(_ value: Bool) {
        lock.lock()
        let changed = value != lowPower
        lowPower = value
        let state = ActivityState(isPaused: !reasons.isEmpty, isLowPower: lowPower)
        let toNotify = changed ? Array(handlers.values) : []
        lock.unlock()
        toNotify.forEach { $0(state) }
    }
}
