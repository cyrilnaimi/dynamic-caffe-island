import Foundation

/// Parses the text of Claude Code's `/usage` report (contract
/// claude-usage-report §3). Pure: same input → same output.
///
/// It reads only lines like
///   `Current session: 2% used · resets Dec 6 at 3:39pm (Europe/Zurich)`
///   `Current week (all models): 23% used · resets Dec 9 at 3pm (Europe/Zurich)`
///   `Current week (Fable): 18% used · resets Dec 9 at 3pm (Europe/Zurich)`
/// and ignores everything else, so added sections don't break it.
/// Since Claude Code 2.1.34x a progress segment can sit between the two
/// halves (`4% used · 3h 41m of 5h · resets …`, `· day 4 of 7 ·`): any
/// such segment is skipped.
public enum UsageReportParser {
    public static func parse(result: String, observedAt: Date, timeZone: TimeZone = .current) -> UsageParseOutcome {
        var session: UsageWindow?
        var weekAll: UsageWindow?
        var weekModel: UsageWindow?

        for rawLine in result.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let parsed = parseLine(line, observedAt: observedAt, timeZone: timeZone) else { continue }
            switch parsed.kind {
            case .session where session == nil:
                session = parsed
            case .weekAll where weekAll == nil:
                weekAll = parsed
            case .weekModel where weekModel == nil:
                weekModel = parsed // FR-014: the first model-specific line only
            default:
                continue
            }
        }

        if session != nil || weekAll != nil {
            return .ok(UsageSnapshot(session: session, weekAll: weekAll, weekModel: weekModel, observedAt: observedAt))
        }
        let lower = result.lowercased()
        if lower.contains("api key") || lower.contains("not available") {
            return .noPlan
        }
        if lower.contains("sign in") || lower.contains("log in") || lower.contains("login") || lower.contains("not logged") {
            return .signedOut
        }
        return .unrecognised
    }

    // MARK: Lines

    // "Current session: 2% used · resets …" / "Current week (X): 23% used …"
    // Segments between "used" and "resets" (e.g. "· 3h 41m of 5h") are
    // skipped; a line with no reset clause still matches.
    private static let lineRegex = try! NSRegularExpression(
        pattern: #"^Current (session|week \(([^)]+)\))\s*:\s*(\d{1,3})\s*%\s*used\b(?:.*?[·•|-]\s*resets\s+(.+?)\s*$|.*$)"#,
        options: [.caseInsensitive]
    )

    static func parseLine(_ line: String, observedAt: Date, timeZone: TimeZone) -> UsageWindow? {
        let ns = line as NSString
        guard let m = lineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        guard let label = group(1), let pctText = group(3), let pct = Int(pctText) else { return nil }

        let kind: UsageWindowKind
        if label.lowercased() == "session" {
            kind = .session
        } else if let model = group(2)?.trimmingCharacters(in: .whitespaces) {
            kind = model.lowercased() == "all models" ? .weekAll : .weekModel(model)
        } else {
            return nil
        }
        let resets = group(4).flatMap { parseWhen($0, observedAt: observedAt, timeZone: timeZone) }
        return UsageWindow(kind: kind, usedPercent: pct, resetsAt: resets)
    }

    // MARK: Reset times

    // "[Dec 9 at ]3[:40]pm[ (Europe/Zurich)]"
    private static let whenRegex = try! NSRegularExpression(
        pattern: #"^(?:([A-Za-z]{3})[a-z]*\.?\s+(\d{1,2})(?:,\s*\d{4})?\s+at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\s*(?:\(([^)]+)\))?$"#,
        options: [.caseInsensitive]
    )

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// Resolves a reset time to an absolute date (contract §3):
    /// time only → the next occurrence after `observedAt`;
    /// month + day → that day, rolling into next year only if the date is
    /// more than two days in the past (so a just-passed reset isn't pushed
    /// a year ahead).
    static func parseWhen(_ text: String, observedAt: Date, timeZone fallback: TimeZone) -> Date? {
        let s = text.trimmingCharacters(in: .whitespaces)
        let ns = s as NSString
        guard let m = whenRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        guard let hourText = group(3), var hour = Int(hourText), (1...12).contains(hour),
              let ampm = group(5)?.lowercased() else { return nil }
        let minute = group(4).flatMap(Int.init) ?? 0
        guard (0...59).contains(minute) else { return nil }
        if ampm == "am" { hour = hour == 12 ? 0 : hour } else { hour = hour == 12 ? 12 : hour + 12 }

        let tz = group(6).flatMap { TimeZone(identifier: $0.trimmingCharacters(in: .whitespaces)) } ?? fallback
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let today = cal.dateComponents([.year, .month, .day], from: observedAt)

        if let monText = group(1)?.lowercased(), let dayText = group(2), let day = Int(dayText),
           let monthIndex = months.firstIndex(of: String(monText.prefix(3)))
        {
            var comps = DateComponents(year: today.year, month: monthIndex + 1, day: day, hour: hour, minute: minute)
            guard var date = cal.date(from: comps) else { return nil }
            if date < observedAt.addingTimeInterval(-2 * 86_400) {
                comps.year = (today.year ?? 0) + 1
                guard let next = cal.date(from: comps) else { return nil }
                date = next
            }
            return date
        }

        let comps = DateComponents(year: today.year, month: today.month, day: today.day, hour: hour, minute: minute)
        guard let date = cal.date(from: comps) else { return nil }
        return date < observedAt ? cal.date(byAdding: .day, value: 1, to: date) : date
    }
}
