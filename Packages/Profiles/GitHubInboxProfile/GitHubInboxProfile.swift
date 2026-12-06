import Foundation
import GlanceKit
import ProfileKit
import SwiftUI

/// GitHub notifications as a glance (feature 002, User Story 2): the GitHub
/// mark and the unread count, a per-type report, and a short arrival toast.
/// Reads through the user's GitHub CLI sign-in only (FR-021); GET only.
public final class GitHubInboxProfile: Profile, @unchecked Sendable {
    public static let id = ProfileID(raw: "github-inbox")
    public static let metadata = ProfileMetadata(
        displayName: "GitHub notifications",
        iconSystemName: "bell",
        summary: "Unread GitHub notifications, by type"
    )
    public static let capabilities: ProfileCapabilities = [.glance, .userConfigurable]
    public static let priority = ProfilePriority(tier: 0)

    public var configuration = GitHubInboxConfiguration()
    public var openSettings: @Sendable () -> Void = {}

    private let lock = NSLock()
    private weak var currentSource: InboxEventSource?
    private let locator = ToolLocator()

    public required init() {}

    public func makeGH() -> GHCLI {
        GHCLI(locator: locator, pathOverride: configuration.ghPath)
    }

    public func makeClient() -> NotificationsClient {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return NotificationsClient(userAgent: "CaffeIsland/\(version)")
    }

    public func makeEventSource() -> any EventSource {
        let source = InboxEventSource(gh: makeGH(), client: makeClient(), configuration: configuration)
        lock.lock()
        currentSource = source
        lock.unlock()
        return source
    }

    private var source: InboxEventSource? {
        lock.lock(); defer { lock.unlock() }
        return currentSource
    }

    public func refreshNow() {
        guard let source else { return }
        Task { await source.refreshNow() }
    }

    public func resumeAfterFix() {
        locator.invalidate(.gh)
        guard let source else { return }
        Task { await source.resumeAfterFix() }
    }

    // MARK: Profile

    public func makeFullPillView(state: AnyProfileState) -> AnyView { AnyView(EmptyView()) }
    public func makeHalfPillView(state: AnyProfileState) -> AnyView? { nil }

    /// Expanding the island never refreshes GitHub (15 min cadence; ⟳ is manual).
    public func performPrimaryInteraction(from state: AnyProfileState) {}

    public func makeGlanceView(state: AnyProfileState) -> AnyView? {
        guard let s = state.unwrap(as: InboxState.self) else { return AnyView(EmptyView()) }
        return AnyView(InboxGlance(state: s))
    }

    public func makeGlanceExpandedView(state: AnyProfileState) -> AnyView? {
        let s = state.unwrap(as: InboxState.self) ?? InboxState(phase: .loading)
        let actions = InboxActions(refresh: { [weak self] in self?.refreshNow() }, openSettings: openSettings)
        return AnyView(InboxExpandedSection(state: s, actions: actions))
    }

    public func makeGlanceToastView(state: AnyProfileState) -> AnyView? {
        guard let arrival = state.unwrap(as: InboxState.self)?.arrival else { return nil }
        return AnyView(InboxArrivalToast(arrival: arrival))
    }

    public func tearDown() {
        source?.tearDown()
    }
}
