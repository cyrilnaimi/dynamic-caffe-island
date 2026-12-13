import XCTest
@testable import BuiltInProfiles

/// T028: golden fixtures + grammar of contract claude-usage-report §3.
final class UsageReportParserTests: XCTestCase {
    static let zurich = TimeZone(identifier: "Europe/Zurich")!
    /// 2026-12-06 11:48 in Zurich, when the fixtures were captured.
    static let observed = date(2026, 12, 6, 11, 48)

    static func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, tz: TimeZone = zurich) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    static func fixtureResult(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent("Fixtures/claude-usage/\(name).json"))
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try XCTUnwrap(obj?["result"] as? String)
    }

    private func parse(_ fixture: String, at now: Date = observed) throws -> UsageParseOutcome {
        UsageReportParser.parse(result: try Self.fixtureResult(fixture), observedAt: now, timeZone: Self.zurich)
    }

    private func snapshot(_ outcome: UsageParseOutcome, file: StaticString = #filePath, line: UInt = #line) -> UsageSnapshot? {
        if case let .ok(s) = outcome { return s }
        XCTFail("expected .ok, got \(outcome)", file: file, line: line)
        return nil
    }

    // MARK: Captured fixtures

    func testCapturedMinutePrecision() throws {
        let s = try XCTUnwrap(snapshot(try parse("2026-12-06-a")))
        XCTAssertEqual(s.session, UsageWindow(kind: .session, usedPercent: 2, resetsAt: Self.date(2026, 12, 6, 15, 39)))
        XCTAssertEqual(s.weekAll, UsageWindow(kind: .weekAll, usedPercent: 23, resetsAt: Self.date(2026, 12, 9, 14, 59)))
        XCTAssertEqual(s.weekModel, UsageWindow(kind: .weekModel("Fable"), usedPercent: 18, resetsAt: Self.date(2026, 12, 9, 14, 59)))
        XCTAssertEqual(s.ringCount, 3)
        XCTAssertEqual(s.fullest?.usedPercent, 23)
        XCTAssertFalse(s.isNoteworthy)
    }

    func testCapturedHourOnlyForm() throws {
        let s = try XCTUnwrap(snapshot(try parse("2026-12-06-b")))
        XCTAssertEqual(s.session?.resetsAt, Self.date(2026, 12, 6, 15, 40))
        XCTAssertEqual(s.weekAll?.resetsAt, Self.date(2026, 12, 9, 15, 0))
        XCTAssertEqual(s.weekModel?.usedPercent, 18)
    }

    /// Claude Code 2.1.346 adds a progress segment before "resets".
    func testCapturedProgressSegment() throws {
        let observed = Self.date(2026, 12, 13, 12, 19)
        let s = try XCTUnwrap(snapshot(try parse("2026-12-13-progress", at: observed)))
        XCTAssertEqual(s.session, UsageWindow(kind: .session, usedPercent: 4, resetsAt: Self.date(2026, 12, 13, 16, 0)))
        XCTAssertEqual(s.weekAll, UsageWindow(kind: .weekAll, usedPercent: 24, resetsAt: Self.date(2026, 12, 16, 15, 0)))
        XCTAssertEqual(s.weekModel, UsageWindow(kind: .weekModel("Fable"), usedPercent: 31, resetsAt: Self.date(2026, 12, 16, 15, 0)))
        XCTAssertEqual(s.ringCount, 3)
    }

    func testProgressSegmentWithoutReset() {
        let out = UsageReportParser.parse(
            result: "Current session: 7% used · 1h 2m of 5h\nCurrent week (all models): 9% used · day 1 of 7",
            observedAt: Self.observed, timeZone: Self.zurich
        )
        guard case let .ok(s) = out else { return XCTFail("\(out)") }
        XCTAssertEqual(s.session?.usedPercent, 7)
        XCTAssertNil(s.session?.resetsAt)
        XCTAssertEqual(s.weekAll?.usedPercent, 9)
    }

    // MARK: Synthetic fixtures

    func testNoModelLineGivesTwoRings() throws {
        let s = try XCTUnwrap(snapshot(try parse("no-model-line")))
        XCTAssertNil(s.weekModel)
        XCTAssertEqual(s.ringCount, 2)
        // "9:15am" with no date, observed at 11:48 → tomorrow 9:15.
        XCTAssertEqual(s.session?.resetsAt, Self.date(2026, 12, 7, 9, 15))
    }

    func testFirstModelLineWins() throws {
        let s = try XCTUnwrap(snapshot(try parse("two-model-lines")))
        XCTAssertEqual(s.weekModel?.kind, .weekModel("Fable"))
        XCTAssertEqual(s.weekModel?.threshold, .reached)
        XCTAssertEqual(s.weekAll?.threshold, .warning)
        XCTAssertTrue(s.isNoteworthy)
        XCTAssertEqual(s.fullest?.kind, .weekModel("Fable"))
        // "11pm" observed at 11:48 → today 23:00.
        XCTAssertEqual(s.session?.resetsAt, Self.date(2026, 12, 6, 23, 0))
    }

    func testExtraLinesIgnored() throws {
        let s = try XCTUnwrap(snapshot(try parse("extra-lines")))
        XCTAssertEqual([s.session?.usedPercent, s.weekAll?.usedPercent, s.weekModel?.usedPercent], [2, 23, 18])
        XCTAssertEqual(s.session?.resetsAt, Self.date(2026, 12, 6, 15, 40), "time-only form resolves to today")
    }

    func testSignedOutAndNoPlanAndGarbage() throws {
        XCTAssertEqual(try parse("signed-out"), .signedOut)
        XCTAssertEqual(try parse("api-key"), .noPlan)
        XCTAssertEqual(try parse("garbage"), .unrecognised)
    }

    // MARK: Grammar details

    func testClampAndCase() {
        let out = UsageReportParser.parse(
            result: "current SESSION: 140% used · resets 1am\nCurrent week (all models): 0% used",
            observedAt: Self.observed, timeZone: Self.zurich
        )
        guard case let .ok(s) = out else { return XCTFail("\(out)") }
        XCTAssertEqual(s.session?.usedPercent, 100)
        XCTAssertEqual(s.session?.resetsAt, Self.date(2026, 12, 7, 1, 0))
        XCTAssertEqual(s.weekAll?.usedPercent, 0)
        XCTAssertNil(s.weekAll?.resetsAt, "no reset clause is fine")
    }

    func testTwelveOClockEdges() {
        let noon = UsageReportParser.parseWhen("Dec 9 at 12pm", observedAt: Self.observed, timeZone: Self.zurich)
        let midnight = UsageReportParser.parseWhen("Dec 9 at 12am", observedAt: Self.observed, timeZone: Self.zurich)
        XCTAssertEqual(noon, Self.date(2026, 12, 9, 12, 0))
        XCTAssertEqual(midnight, Self.date(2026, 12, 9, 0, 0))
    }

    func testYearBoundary() {
        let lateDecember = Self.date(2026, 12, 30, 10, 0)
        XCTAssertEqual(
            UsageReportParser.parseWhen("Jan 2 at 3pm (Europe/Zurich)", observedAt: lateDecember, timeZone: Self.zurich),
            Self.date(2027, 1, 2, 15, 0)
        )
        // A reset that just passed stays in the current year (not +1 year).
        XCTAssertEqual(
            UsageReportParser.parseWhen("Dec 30 at 9am", observedAt: lateDecember, timeZone: Self.zurich),
            Self.date(2026, 12, 30, 9, 0)
        )
    }

    func testTimeZoneFromReportBeatsFallback() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let d = UsageReportParser.parseWhen("Dec 9 at 3pm (Asia/Tokyo)", observedAt: Self.observed, timeZone: Self.zurich)
        XCTAssertEqual(d, Self.date(2026, 12, 9, 15, 0, tz: tokyo))
        let unknown = UsageReportParser.parseWhen("Dec 9 at 3pm (Mars/Olympus)", observedAt: Self.observed, timeZone: Self.zurich)
        XCTAssertEqual(unknown, Self.date(2026, 12, 9, 15, 0), "unknown zone → fallback")
    }

    func testRejectsNonsenseTimes() {
        XCTAssertNil(UsageReportParser.parseWhen("13pm", observedAt: Self.observed, timeZone: Self.zurich))
        XCTAssertNil(UsageReportParser.parseWhen("tomorrow", observedAt: Self.observed, timeZone: Self.zurich))
    }

    // MARK: Display rule FR-015b

    func testPassedResetDisplaysAsZero() throws {
        let s = try XCTUnwrap(snapshot(try parse("2026-12-06-a")))
        let after = Self.date(2026, 12, 6, 16, 0)
        let shown = s.displayed(at: after)
        XCTAssertEqual(shown.session?.usedPercent, 0)
        XCTAssertEqual(shown.weekAll?.usedPercent, 23, "weekly window not reset yet")
    }
}
