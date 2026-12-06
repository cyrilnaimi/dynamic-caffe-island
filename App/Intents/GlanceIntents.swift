import AppIntents
import BuiltInProfiles

/// Shortcuts / Spotlight for the glances (feature 002, FR-012, T065).

enum GlanceEntity: String, AppEnum {
    case usage, github

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Glance"
    static var caseDisplayRepresentations: [GlanceEntity: DisplayRepresentation] = [
        .usage: "Claude usage",
        .github: "GitHub notifications",
    ]

    var id: CaffeCommand.GlanceID { self == .usage ? .usage : .github }
}

struct SetGlanceEnabledIntent: AppIntent {
    static var title: LocalizedStringResource = "Show or Hide a Glance"
    static var description = IntentDescription("Shows or hides Claude usage or GitHub notifications in the island.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Glance")
    var glance: GlanceEntity

    @Parameter(title: "Show", default: true)
    var enabled: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$glance) in the island: \(\.$enabled)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await AppRuntime.shared.ensureStarted()
        let runtime = AppRuntime.shared.glances
        let item = runtime.item(for: glance.id)
        if enabled, item.needsConsent(AppRuntime.shared.settings) {
            runtime.openSettings()
            return .result(dialog: "Confirm the GitHub CLI sign-in in Settings first.")
        }
        guard runtime.setContent(item, enabled) else {
            return .result(dialog: "At least one item stays in the island.")
        }
        // Two literals, not a ternary: older compilers can't infer
        // IntentDialog through `?:` (CI's Xcode rejected it).
        if enabled { return .result(dialog: "Shown in the island.") }
        return .result(dialog: "Hidden from the island.")
    }
}

struct RefreshGlanceIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh a Glance"
    static var description = IntentDescription("Refreshes Claude usage or GitHub notifications now (at most once a minute).")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Glance")
    var glance: GlanceEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppRuntime.shared.ensureStarted()
        AppRuntime.shared.glances.refresh(glance.id)
        return .result()
    }
}

struct GetClaudeUsageIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Claude Usage"
    static var description = IntentDescription("Returns your Claude plan usage as shown in the island, e.g. \"Session 2 %, Week 23 %, Fable 18 %\".")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        await AppRuntime.shared.ensureStarted()
        guard let s = AppRuntime.shared.glances.usageSnapshot else {
            let text = String(localized: "Claude usage isn't available. Turn it on in Caffe Island's Settings.")
            return .result(value: text, dialog: "\(text)")
        }
        let parts = s.rings.compactMap { w -> String? in
            guard let pct = w.usedPercent else { return nil }
            switch w.kind {
            case .session: return String(localized: "Session \(pct) %")
            case .weekAll: return String(localized: "Week \(pct) %")
            case let .weekModel(name): return "\(name) \(pct) %"
            }
        }
        let text = parts.joined(separator: ", ")
        return .result(value: text, dialog: "\(text)")
    }
}

struct GetGitHubUnreadIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Unread GitHub Notifications"
    static var description = IntentDescription("Returns the number of unread GitHub notifications shown in the island.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        await AppRuntime.shared.ensureStarted()
        guard let n = AppRuntime.shared.glances.githubUnread else {
            return .result(value: 0, dialog: "GitHub notifications aren't available. Turn them on in Caffe Island's Settings.")
        }
        return .result(value: n, dialog: "\(n) unread GitHub notifications")
    }
}
