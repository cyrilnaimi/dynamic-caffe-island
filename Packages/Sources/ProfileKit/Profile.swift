import Foundation
import SwiftUI

/// The single surface every island profile — built-in or future — implements.
/// See `contracts/profile-contract.md` for the behavioral contract (B-1..B-8).
public protocol Profile: AnyObject, Sendable {
    static var id: ProfileID { get }
    static var metadata: ProfileMetadata { get }
    static var capabilities: ProfileCapabilities { get }
    static var priority: ProfilePriority { get }

    init()

    func makeEventSource() -> any EventSource
    func makeFullPillView(state: AnyProfileState) -> AnyView
    func makeHalfPillView(state: AnyProfileState) -> AnyView?
    func performPrimaryInteraction(from state: AnyProfileState)
    func tearDown()

    // Glance renderers (feature 002, additive: defaults return nil).
    // A profile declaring `.glance` must return non-nil from the first two.

    /// Compact indicator for the glance cluster, at most 22 pt tall.
    func makeGlanceView(state: AnyProfileState) -> AnyView?
    /// Section shown inside the expanded island panel.
    func makeGlanceExpandedView(state: AnyProfileState) -> AnyView?
    /// Body of a one-shot toast (arrival, threshold nudge).
    func makeGlanceToastView(state: AnyProfileState) -> AnyView?
}

public extension Profile {
    /// Default no-op tearDown. Profiles with OS handles override.
    func tearDown() {}

    func makeGlanceView(state: AnyProfileState) -> AnyView? { nil }
    func makeGlanceExpandedView(state: AnyProfileState) -> AnyView? { nil }
    func makeGlanceToastView(state: AnyProfileState) -> AnyView? { nil }
}
