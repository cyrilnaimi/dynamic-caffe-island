import Foundation
import GlanceKit

/// Requirement rows for Claude usage (FR-038, data-model §2.4, T068).
/// Read-only (FR-040): finds Claude Code, reads its version, and runs one
/// usage report (0 tokens) that feeds rows 2–4.
public enum UsageRequirements {
    public static let installed: RequirementID = "claude.installed"
    public static let subscription: RequirementID = "claude.subscription"
    public static let reportReadable: RequirementID = "claude.reportReadable"
    public static let testRead: RequirementID = "claude.testRead"

    public static let installPage = URL(string: "https://code.claude.com/docs/en/setup")!

    /// The row a runtime block points at (FR-039).
    public static func row(for block: GlanceBlock) -> RequirementID? {
        switch block {
        case .toolMissing(.claude): return installed
        case .signInClaude, .noPlanUsage: return subscription
        case .usageFormatUnrecognised: return reportReadable
        case .disabledForSafety: return testRead
        default: return nil
        }
    }

    public static func probes(client: ClaudeUsageClient) -> [RequirementProbe] {
        let read = Once { await client.fetch(allowShellProbe: true) }
        let version = Once { await client.version() }

        return [
            RequirementProbe(id: installed, title: String(localized: "Claude Code installed")) {
                guard let exe = await client.executable(allowShellProbe: true) else {
                    return .blocking(detail: String(localized: "Claude Code not found"), fix: .openURL(installPage))
                }
                let v = await version.value().map { "v\($0) · " } ?? ""
                return .met(detail: v + abbreviate(exe.path))
            },
            RequirementProbe(id: subscription, title: String(localized: "Signed in with a subscription")) {
                switch await read.value() {
                case .success(.ok):
                    return .met(detail: String(localized: "Plan usage available"))
                case .success(.signedOut):
                    return .blocking(detail: String(localized: "Signed out: run claude and sign in"), fix: .copyCommand("claude"))
                case .success(.noPlan):
                    return .blocking(detail: String(localized: "No plan usage for API-key sign-ins"), fix: nil)
                case .failure(.toolMissing):
                    return .waiting(detail: String(localized: "Needs Claude Code"))
                default:
                    return .waiting(detail: String(localized: "See the test read"))
                }
            },
            RequirementProbe(id: reportReadable, title: String(localized: "Usage report readable")) {
                switch await read.value() {
                case let .success(.ok(s)):
                    return .met(detail: s.rings.map { ringName($0.kind) }.joined(separator: " · "))
                case .success(.unrecognised):
                    let v = await version.value().map { String(localized: " (Claude Code \($0))") } ?? ""
                    return .blocking(detail: String(localized: "Not recognised") + v, fix: .recheck)
                default:
                    return .waiting(detail: "—")
                }
            },
            RequirementProbe(id: testRead, title: String(localized: "Test read")) {
                switch await read.value() {
                case let .success(.ok(s)):
                    return .met(detail: s.rings.map { $0.usedPercent.map { "\($0) %" } ?? "n/a" }.joined(separator: " · "))
                case .success:
                    return .waiting(detail: "—")
                case .failure(.toolMissing):
                    return .waiting(detail: String(localized: "Needs Claude Code"))
                case .failure(.spentTokens):
                    return .blocking(detail: String(localized: "The report started a model turn"), fix: .recheck)
                case .failure(.timedOut):
                    return .blocking(detail: String(localized: "Claude Code didn't answer in 15 s"), fix: .recheck)
                case .failure:
                    return .blocking(detail: String(localized: "Claude Code failed to produce the report"), fix: .recheck)
                }
            },
        ]
    }

    static func ringName(_ kind: UsageWindowKind) -> String {
        switch kind {
        case .session: return String(localized: "Session")
        case .weekAll: return String(localized: "Week")
        case let .weekModel(name): return String(localized: "Week (\(name))")
        }
    }
}

/// `/Users/x/.local/bin/claude` → `~/.local/bin/claude`.
func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
    path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}
