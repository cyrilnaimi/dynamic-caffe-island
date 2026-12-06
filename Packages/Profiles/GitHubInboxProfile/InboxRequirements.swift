import Foundation
import GlanceKit

/// Requirement rows for GitHub notifications (FR-037, data-model §3.5, T069).
/// Read-only (FR-040): finds gh, reads its sign-in status, and makes one
/// GET of unread notifications.
public enum InboxRequirements {
    public static let installed: RequirementID = "gh.installed"
    public static let signedIn: RequirementID = "gh.signedIn"
    public static let scope: RequirementID = "gh.scope"
    public static let testRead: RequirementID = "gh.testRead"

    public static let installPage = URL(string: "https://cli.github.com")!
    public static let loginCommand = "gh auth login --hostname github.com"
    public static let scopeCommand = "gh auth refresh -h github.com -s notifications"

    public static func row(for block: GlanceBlock) -> RequirementID? {
        switch block {
        case .toolMissing(.gh): return installed
        case .reconnectGitHub: return signedIn
        default: return nil
        }
    }

    public static func probes(gh: GHCLI, client: NotificationsClient) -> [RequirementProbe] {
        let status = Once { await gh.status(allowShellProbe: true) }
        let read = Once { () -> NotificationsClient.FetchResult? in
            guard case let .success(token) = await gh.token() else { return nil }
            return await client.fetch(token: token, cache: ConditionalCache(), participatingOnly: false)
        }

        return [
            RequirementProbe(id: installed, title: String(localized: "GitHub CLI installed")) {
                guard let exe = await gh.executable(allowShellProbe: true) else {
                    return .blocking(detail: String(localized: "GitHub CLI (gh) not found"), fix: .openURL(installPage))
                }
                let v = await gh.version().map { "gh \($0) · " } ?? ""
                return .met(detail: v + abbreviateInbox(exe.path))
            },
            RequirementProbe(id: signedIn, title: String(localized: "Signed in to github.com")) {
                switch await status.value() {
                case let .success(st?):
                    return .met(detail: "@\(st.login)")
                case .success(nil):
                    // Older gh without --json: a token means signed in.
                    if case .success = await gh.token() { return .met(detail: String(localized: "Signed in")) }
                    return .needsAction(detail: String(localized: "Signed out"), fix: .copyCommand(loginCommand))
                case .failure(.notSignedIn):
                    return .needsAction(detail: String(localized: "Signed out: run gh auth login"), fix: .copyCommand(loginCommand))
                case .failure(.toolMissing):
                    return .waiting(detail: String(localized: "Needs the GitHub CLI"))
                case .failure:
                    return .blocking(detail: String(localized: "The GitHub CLI didn't answer"), fix: .recheck)
                }
            },
            RequirementProbe(id: scope, title: String(localized: "Permission to read notifications")) {
                switch await status.value() {
                case let .success(st?):
                    if st.canReadNotifications {
                        let s = st.scopes.contains("notifications") ? "notifications" : "repo"
                        return .met(detail: String(localized: "scope: \(s)"))
                    }
                    return .blocking(detail: String(localized: "Needs the notifications or repo scope"), fix: .copyCommand(scopeCommand))
                case .success(nil):
                    // Older gh: judge from the test read.
                    if case .unauthorized? = await read.value() {
                        return .blocking(detail: String(localized: "Needs the notifications or repo scope"), fix: .copyCommand(scopeCommand))
                    }
                    return .met(detail: String(localized: "accepted by GitHub"))
                default:
                    return .waiting(detail: "—")
                }
            },
            RequirementProbe(id: testRead, title: String(localized: "Test read")) {
                switch await read.value() {
                case let .fetched(items, truncated, _)?:
                    let n = InboxClassifier.classify(items, truncated: truncated, observedAt: Date())
                    return .met(detail: String(localized: "OK · \(n.displayCount) unread"))
                case .notModified?:
                    return .met(detail: String(localized: "OK"))
                case .unauthorized?:
                    return .blocking(detail: String(localized: "GitHub refused the sign-in"), fix: .copyCommand(loginCommand))
                case .rateLimited?:
                    return .blocking(detail: String(localized: "Rate-limited by GitHub, try again later"), fix: .recheck)
                case .failed?:
                    return .blocking(detail: String(localized: "Couldn't reach GitHub"), fix: .recheck)
                case nil:
                    return .waiting(detail: String(localized: "Needs a GitHub CLI sign-in"))
                }
            },
        ]
    }
}

func abbreviateInbox(_ path: String, home: String = NSHomeDirectory()) -> String {
    path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}
