import SwiftUI

/// One thing the island can show. Every feature that draws in the island
/// adds one entry to `IslandContentCatalog.items`; Settings builds the
/// "Show in the island" list from it, so new features need no Settings
/// changes beyond their own options.
struct IslandContentItem: Identifiable {
    let id: String
    let title: LocalizedStringKey
    /// The same title as a plain string, for AppKit menus.
    let menuTitle: String
    let systemImage: String
    let help: LocalizedStringKey
    let isOn: @MainActor (AppSettings) -> Bool
    let setOn: @MainActor (AppSettings, Bool) -> Void
    /// Turning it on first needs the user's consent (GitHub CLI sign-in).
    var needsConsent: @MainActor (AppSettings) -> Bool = { _ in false }
}

enum IslandContentCatalog {
    static let keepAwake = IslandContentItem(
        id: "keep-awake",
        title: "Keep awake & sleep countdown",
        menuTitle: String(localized: "Keep awake & sleep countdown"),
        systemImage: "cup.and.saucer",
        help: "The coffee cup, the keep-awake countdown and its controls, and the time until the Mac sleeps",
        isOn: { $0.islandShowsKeepAwake },
        setOn: { $0.islandShowsKeepAwake = $1 }
    )

    static let claudeUsage = IslandContentItem(
        id: "claude-usage",
        title: "Claude usage",
        menuTitle: String(localized: "Claude usage"),
        systemImage: "circle.circle",
        help: "Activity rings for your Claude plan usage",
        isOn: { $0.usageGlanceEnabled },
        setOn: { $0.usageGlanceEnabled = $1 }
    )

    static let githubNotifications = IslandContentItem(
        id: "github-notifications",
        title: "GitHub notifications",
        menuTitle: String(localized: "GitHub notifications"),
        systemImage: "bell",
        help: "Unread GitHub notifications, by type",
        isOn: { $0.inboxGlanceEnabled && $0.confirmedUseOfGH },
        setOn: { $0.inboxGlanceEnabled = $1 },
        needsConsent: { !$0.confirmedUseOfGH }
    )

    /// In display order. Add future island features here.
    static let items = [keepAwake, claudeUsage, githubNotifications]

    /// At least one item must stay on, or the island would have nothing to show.
    @MainActor
    static func isLastOn(_ item: IslandContentItem, in settings: AppSettings) -> Bool {
        item.isOn(settings) && items.filter { $0.isOn(settings) }.count == 1
    }
}
