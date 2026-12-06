import SwiftUI
import XCTest
@testable import BuiltInProfiles
import GlanceKit
import ProfileKit

/// Renders the glance views to PNG for visual review. Skipped unless
/// `GLANCE_SNAPSHOT_DIR` points at a folder:
///
///     GLANCE_SNAPSHOT_DIR=/tmp/snaps swift test --filter GlanceSnapshotRenderTests
@MainActor
final class GlanceSnapshotRenderTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        let path = ProcessInfo.processInfo.environment["GLANCE_SNAPSHOT_DIR"]
        try XCTSkipIf(path == nil, "set GLANCE_SNAPSHOT_DIR to render snapshots")
        dir = URL(fileURLWithPath: path!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func render<V: View>(_ view: V, _ name: String, width: CGFloat) throws {
        let framed = view
            .padding(14)
            .frame(width: width, alignment: .leading)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func snapshot(_ fixture: String) throws -> UsageSnapshot {
        let text = try UsageReportParserTests.fixtureResult(fixture)
        guard case let .ok(s) = UsageReportParser.parse(result: text, observedAt: Date(), timeZone: .current) else {
            throw XCTSkip("fixture did not parse")
        }
        return s
    }

    func testRenderUsageViews() throws {
        let real = try snapshot("2026-12-06-a")
        let hot = UsageSnapshot(
            session: UsageWindow(kind: .session, usedPercent: 62, resetsAt: Date().addingTimeInterval(3 * 3600)),
            weekAll: UsageWindow(kind: .weekAll, usedPercent: 84, resetsAt: Date().addingTimeInterval(3 * 86_400)),
            weekModel: UsageWindow(kind: .weekModel("Fable"), usedPercent: 48, resetsAt: Date().addingTimeInterval(3 * 86_400)),
            observedAt: Date()
        )
        let twoRings = UsageSnapshot(session: hot.session, weekAll: hot.weekAll, weekModel: nil, observedAt: Date())
        func state(_ s: UsageSnapshot, nudge: UsageNudge? = nil) -> UsageRingsState {
            UsageRingsState(phase: .ready, snapshot: s, lastSuccess: Date().addingTimeInterval(-240), nudge: nudge)
        }

        try render(ActivityRings(windows: hot.rings, size: 128), "rings-large", width: 160)
        try render(UsageGlance(state: state(real)), "compact-real", width: 120)
        try render(UsageGlance(state: state(hot)), "compact-hot", width: 120)
        try render(UsageGlance(state: state(hot), compressed: true), "compact-compressed", width: 60)
        try render(UsageExpandedSection(state: state(real), actions: UsageActions()), "expanded-real", width: 480)
        try render(UsageExpandedSection(state: state(hot), actions: UsageActions()), "expanded-hot", width: 480)
        try render(UsageExpandedSection(state: state(twoRings), actions: UsageActions()), "expanded-two-rings", width: 480)
        try render(UsageExpandedSection(state: UsageRingsState(phase: .blocked(.signInClaude)), actions: UsageActions()), "expanded-blocked", width: 480)
        try render(
            UsageNudgeToast(state: state(hot, nudge: UsageNudge(window: hot.weekAll!, threshold: .warning))),
            "toast-warning", width: 360
        )
    }

    func testRenderInboxViews() throws {
        let snap = InboxClassifier.classify(try InboxClassifierTests.mixed(), truncated: false, observedAt: Date())
        let arrival = ArrivalEvent(
            newCount: 3,
            topRows: [.init(row: .pullRequests, count: 2), .init(row: .issues, count: 1)],
            includesNeedYou: true
        )
        let ready = InboxState(phase: .ready, snapshot: snap, lastSuccess: Date().addingTimeInterval(-360))
        try render(InboxGlance(state: ready), "inbox-compact", width: 90)
        try render(InboxExpandedSection(state: ready, actions: InboxActions()), "inbox-expanded", width: 480)
        try render(InboxExpandedSection(state: InboxState(phase: .blocked(.reconnectGitHub)), actions: InboxActions()), "inbox-blocked", width: 480)
        try render(InboxArrivalToast(arrival: arrival), "inbox-toast", width: 360)
    }
}
