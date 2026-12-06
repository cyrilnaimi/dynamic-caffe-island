import SwiftUI
import XCTest
@testable import IslandCore
import ProfileKit

/// T011: glance-contract GA-1…GA-3 and GL-2 (feature 002). Every change to
/// the profile contract for glances is additive: inputs without a glance
/// must arbitrate exactly as before.
final class GlanceContractTests: XCTestCase {
    private struct S: ProfileRuntimeState { let v: Int }

    private func slot(_ id: String, tier: Int, active: Bool = true, caps: ProfileCapabilities = [], arrival: UInt64 = 0)
        -> Arbitrator.ProfileStateSnapshot
    {
        .init(
            profileID: ProfileID(raw: id),
            state: active ? .wrap(S(v: tier)) : .empty,
            priority: ProfilePriority(tier: tier),
            capabilities: caps,
            isEnabled: true,
            tiebreakArrival: arrival
        )
    }

    private func glance(_ id: String, v: Int = 1, active: Bool = true, enabled: Bool = true, noteworthy: Bool = false)
        -> Arbitrator.ProfileStateSnapshot
    {
        .init(
            profileID: ProfileID(raw: id),
            state: active ? .wrap(S(v: v)) : .empty,
            priority: ProfilePriority(tier: 100), // highest tier on purpose: must still never win a slot
            capabilities: [.glance, .userConfigurable],
            isEnabled: enabled,
            tiebreakArrival: 0,
            isNoteworthy: noteworthy
        )
    }

    private let now = Date(timeIntervalSince1970: 1_000_000)

    // MARK: GA-1

    func testGA1_GlancesNeverTakePrimaryOrSecondary() {
        let out = Arbitrator.arbitrate(
            events: [glance("usage"), glance("inbox")],
            preferences: .init(secondarySlotProfileID: ProfileID(raw: "usage")),
            now: now
        )
        XCTAssertTrue(out.primary.isEmpty)
        XCTAssertTrue(out.secondary.isEmpty)
        XCTAssertEqual(out.glances.map(\.profileID.raw), ["usage", "inbox"])
    }

    func testGA1_SlotOutputUnchangedByGlances() {
        let slots = [
            slot("caffeine", tier: 100, caps: [.halfPillRenderer], arrival: 1),
            slot("sleep", tier: 10, caps: [.halfPillRenderer], arrival: 2),
        ]
        let prefs = Arbitrator.Preferences(secondarySlotProfileID: ProfileID(raw: "sleep"))
        let without = Arbitrator.arbitrate(events: slots, preferences: prefs, now: now)
        let with = Arbitrator.arbitrate(events: slots + [glance("usage"), glance("inbox")], preferences: prefs, now: now)
        XCTAssertEqual(with.primary, without.primary)
        XCTAssertEqual(with.secondary, without.secondary)
        XCTAssertTrue(without.glances.isEmpty)
    }

    func testGA1_EmptyInputStillEmpty() {
        XCTAssertEqual(Arbitrator.arbitrate(events: [], preferences: .init(), now: now), .empty)
    }

    // MARK: GA-2

    func testGA2_OrderCapAndFiltering() {
        let out = Arbitrator.arbitrate(
            events: [
                glance("a"),
                glance("off", enabled: false),
                glance("idle", active: false),
                glance("b", noteworthy: true),
                glance("c"),
            ],
            preferences: .init(),
            now: now
        )
        XCTAssertEqual(out.glances.map(\.profileID.raw), ["a", "b"], "registration order, enabled + active only, capped at 2")
        XCTAssertEqual(out.glances.map(\.isNoteworthy), [false, true])
        XCTAssertEqual(SlotState.maxGlances, 2)
    }

    // MARK: GA-3

    /// GA-3: a glance update must not restart the primary's 300 ms minimum
    /// render window. (The per-tick `enteredAt` stamp is 001 behaviour and
    /// unrelated; what matters is the session's window anchor.)
    func testGA3_GlanceChangeDoesNotRestartMinimumRenderWindow() {
        let session = ArbitratorSession()
        let sleep = slot("sleep", tier: 10)
        _ = session.tick(events: [sleep, glance("usage", v: 1)], preferences: .init(), now: now)
        // Glance changes at +200 ms…
        let mid = session.tick(events: [sleep, glance("usage", v: 2)], preferences: .init(), now: now.addingTimeInterval(0.2))
        XCTAssertEqual(mid.glances.first?.state, .wrap(S(v: 2)), "glance updates flow through immediately")
        // …so at +350 ms the window (anchored at 0, not at +200 ms) has
        // elapsed and a higher-priority primary takes over at once.
        let after = session.tick(
            events: [sleep, slot("caffeine", tier: 100), glance("usage", v: 2)],
            preferences: .init(),
            now: now.addingTimeInterval(0.35)
        )
        XCTAssertEqual(after.primary.profileID?.raw, "caffeine")
    }

    func testGA3_GlancesUpdateDuringMinimumRenderWindow() {
        let session = ArbitratorSession()
        _ = session.tick(events: [slot("sleep", tier: 10)], preferences: .init(), now: now)
        // A higher primary arrives inside the 300 ms window: primary is held,
        // but the glance cluster must still reflect the new input.
        let held = session.tick(
            events: [slot("sleep", tier: 10), slot("caffeine", tier: 100), glance("inbox")],
            preferences: .init(),
            now: now.addingTimeInterval(0.05)
        )
        XCTAssertEqual(held.primary.profileID?.raw, "sleep")
        XCTAssertEqual(held.glances.map(\.profileID.raw), ["inbox"])
    }

    // MARK: GL-2

    func testGL2_RegistryRejectsGlanceWithHalfPill() async {
        let registry = ProfileRegistry()
        do {
            try await registry.register(instance: BadGlanceProfile())
            XCTFail("a glance profile with a half-pill renderer must be rejected")
        } catch let error as RegistrationError {
            XCTAssertEqual(error, .invalidGlanceCapabilities(BadGlanceProfile.id))
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testGL2_RegistryAcceptsWellFormedGlance() async throws {
        let registry = ProfileRegistry()
        try await registry.register(instance: GoodGlanceProfile())
        let enabled = await registry.isEnabled(GoodGlanceProfile.id)
        XCTAssertTrue(enabled)
    }

    func testDefaultGlanceRenderersAreNilForSlotProfiles() {
        let profile = GoodGlanceProfile()
        XCTAssertNotNil(profile.makeGlanceView(state: .empty))
        XCTAssertNotNil(profile.makeGlanceExpandedView(state: .empty))
        XCTAssertNil(profile.makeGlanceToastView(state: .empty), "default implementation")
    }
}

// MARK: - Fixtures

private final class NoEventSource: EventSource {
    struct State: ProfileRuntimeState { let v: Int }
    func stream() -> AsyncStream<State> { AsyncStream { $0.finish() } }
    func tearDown() {}
}

private final class BadGlanceProfile: Profile {
    static let id = ProfileID(raw: "glance.contract.bad")
    static let metadata = ProfileMetadata(displayName: "Bad", iconSystemName: "circle", summary: "Fixture")
    static let capabilities: ProfileCapabilities = [.glance, .halfPillRenderer]
    static let priority = ProfilePriority(tier: 10)
    init() {}
    func makeEventSource() -> any EventSource { NoEventSource() }
    func makeFullPillView(state: AnyProfileState) -> AnyView { AnyView(EmptyView()) }
    func makeHalfPillView(state: AnyProfileState) -> AnyView? { AnyView(EmptyView()) }
    func performPrimaryInteraction(from state: AnyProfileState) {}
}

private final class GoodGlanceProfile: Profile {
    static let id = ProfileID(raw: "glance.contract.good")
    static let metadata = ProfileMetadata(displayName: "Good", iconSystemName: "circle", summary: "Fixture")
    static let capabilities: ProfileCapabilities = [.glance, .userConfigurable]
    static let priority = ProfilePriority(tier: 10)
    init() {}
    func makeEventSource() -> any EventSource { NoEventSource() }
    func makeFullPillView(state: AnyProfileState) -> AnyView { AnyView(EmptyView()) }
    func makeHalfPillView(state: AnyProfileState) -> AnyView? { nil }
    func performPrimaryInteraction(from state: AnyProfileState) {}
    func makeGlanceView(state: AnyProfileState) -> AnyView? { AnyView(EmptyView()) }
    func makeGlanceExpandedView(state: AnyProfileState) -> AnyView? { AnyView(EmptyView()) }
}
