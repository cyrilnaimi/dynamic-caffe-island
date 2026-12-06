import Foundation

/// A one-shot toast a glance asks the island to show (arrival, threshold
/// nudge). The island shows each `id` at most once.
public struct GlanceToastRequest: Sendable, Equatable {
    public let id: UUID
    /// Allowed through the full-screen "alerts only" setting (GA-4).
    public let isAlert: Bool

    public init(id: UUID = UUID(), isAlert: Bool) {
        self.id = id
        self.isAlert = isAlert
    }
}

/// What the island core reads from a glance profile's state (glance-contract
/// GL-3). Everything else in the state is for the profile's own renderers.
public protocol GlanceRuntimeState: ProfileRuntimeState {
    /// Draw the compact indicator (fresh or stale data to show).
    var isVisibleCompact: Bool { get }
    /// Worth showing even when the island hides while idle (FR-003a).
    var isNoteworthy: Bool { get }
    /// A toast to show once, if any.
    var pendingToast: GlanceToastRequest? { get }
}

public extension AnyProfileState {
    /// The glance view of this state, when it wraps a glance state.
    var glance: (any GlanceRuntimeState)? {
        guard case let .typed(box) = self else { return nil }
        return box.value as? any GlanceRuntimeState
    }
}
