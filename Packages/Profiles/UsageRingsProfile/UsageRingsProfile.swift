import Foundation
import GlanceKit
import ProfileKit
import SwiftUI

/// Claude plan usage as activity rings (feature 002, User Story 1).
///
/// A glance profile: it never takes the primary or secondary slot; the
/// island draws it in the glance cluster. Data comes from the locally
/// installed Claude Code's own `/usage` report (FR-015).
public final class UsageRingsProfile: Profile, @unchecked Sendable {
    public static let id = ProfileID(raw: "usage-rings")
    public static let metadata = ProfileMetadata(
        displayName: "Claude usage",
        iconSystemName: "circle.circle",
        summary: "Claude plan usage as activity rings"
    )
    public static let capabilities: ProfileCapabilities = [.glance, .userConfigurable]
    public static let priority = ProfilePriority(tier: 0)

    /// Set by the app before the glance is enabled.
    public var configuration = UsageRingsConfiguration()
    /// "Open Settings" from a blocked state (FR-039).
    public var openSettings: @Sendable () -> Void = {}

    private let lock = NSLock()
    private weak var currentSource: UsageRingsEventSource?
    private let locator = ToolLocator()

    public required init() {}

    /// The client used by the event source and by the requirements check.
    public func makeClient() -> ClaudeUsageClient {
        let path = configuration.claudePath
        return ClaudeUsageClient(locator: locator, pathOverride: path)
    }

    public func makeEventSource() -> any EventSource {
        let source = UsageRingsEventSource(client: makeClient(), configuration: configuration)
        lock.lock()
        currentSource = source
        lock.unlock()
        return source
    }

    private var source: UsageRingsEventSource? {
        lock.lock(); defer { lock.unlock() }
        return currentSource
    }

    // MARK: Actions

    public func refreshNow() {
        guard let source else { return }
        Task { await source.refreshNow() }
    }

    public func refreshOnExpand() {
        guard let source else { return }
        Task { await source.refreshOnExpand() }
    }

    public func resumeAfterFix() {
        locator.invalidate(.claude)
        guard let source else { return }
        Task { await source.resumeAfterFix() }
    }

    // MARK: Profile

    /// Glances have no full pill (GL-2); this is never shown.
    public func makeFullPillView(state: AnyProfileState) -> AnyView { AnyView(EmptyView()) }
    public func makeHalfPillView(state: AnyProfileState) -> AnyView? { nil }

    public func performPrimaryInteraction(from state: AnyProfileState) {
        refreshOnExpand()
    }

    public func makeGlanceView(state: AnyProfileState) -> AnyView? {
        guard let s = state.unwrap(as: UsageRingsState.self) else { return AnyView(EmptyView()) }
        return AnyView(UsageGlance(state: s))
    }

    /// Rings only, for a crowded wing (drop the % first, island-glance-ui §3).
    public func makeCompressedGlanceView(state: AnyProfileState) -> AnyView? {
        guard let s = state.unwrap(as: UsageRingsState.self) else { return nil }
        return AnyView(UsageGlance(state: s, compressed: true))
    }

    public func makeGlanceExpandedView(state: AnyProfileState) -> AnyView? {
        let s = state.unwrap(as: UsageRingsState.self) ?? UsageRingsState(phase: .loading)
        let actions = UsageActions(
            refresh: { [weak self] in self?.refreshNow() },
            openSettings: openSettings
        )
        return AnyView(UsageExpandedSection(state: s, actions: actions))
    }

    public func makeGlanceToastView(state: AnyProfileState) -> AnyView? {
        guard let s = state.unwrap(as: UsageRingsState.self), s.nudge != nil else { return nil }
        return AnyView(UsageNudgeToast(state: s))
    }

    public func tearDown() {
        source?.tearDown()
    }
}
