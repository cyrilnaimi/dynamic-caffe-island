import AppKit
import BuiltInProfiles
import GlanceKit
import SwiftUI

/// Settings ▸ Glances: what the island shows, then each feature's
/// requirements and options.
///
/// The "Show in the island" list comes from `IslandContentCatalog`, so a
/// future feature only adds a catalogue entry and its own section. At least
/// one item always stays on; a glance can't be switched on while one of its
/// requirement rows is ❌ (FR-036).
struct GlancesTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var runtime = AppRuntime.shared.glances
    @StateObject private var usageRequirements = RequirementsModel(glance: .usage)
    @StateObject private var githubRequirements = RequirementsModel(glance: .github)
    @State private var consentFor: IslandContentItem?
    @State private var refused: String?

    var body: some View {
        Form {
            contentSection
            claudeSection
            githubSection
            Section {
                // Octicons licence and trademark notes (bundled with the app).
                Button("Acknowledgements…") {
                    if let url = Bundle.main.url(forResource: "ACKNOWLEDGEMENTS", withExtension: "md") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .help(Text("Third-party licences (Octicons) and trademark notes"))
            }
        }
        .formStyle(.grouped)
        // Taller than the other tabs: it scrolls, with a visible scroll bar,
        // inside a height that always fits the screen (small screens too).
        .scrollIndicators(.visible)
        .frame(height: Self.height)
        // FR-035: the checks run when this section opens.
        .task {
            async let a = usageRequirements.run()
            async let b = githubRequirements.run()
            _ = await (a, b)
        }
        // FR-039: opened again from a blocked glance → check that glance.
        .onChange(of: runtime.highlight) { id in
            guard let id else { return }
            Task {
                if id.rawValue.hasPrefix("claude.") { await usageRequirements.run() } else { await githubRequirements.run() }
            }
        }
        .alert(
            "Use the GitHub CLI's sign-in?",
            isPresented: Binding(get: { consentFor != nil }, set: { if !$0 { consentFor = nil } })
        ) {
            Button("Use GitHub CLI") {
                settings.confirmedUseOfGH = true
                consentFor?.setOn(settings, true)
                consentFor = nil
            }
            Button("Cancel", role: .cancel) { consentFor = nil }
        } message: {
            Text("Caffe Island will ask the GitHub CLI (gh) for its github.com token at each refresh to read your unread notification counts. The token is never stored, and nothing on GitHub is changed or marked as read.")
        }
    }

    /// At most 620 pt, and never taller than the screen minus the window's
    /// title bar, tab bar and a margin.
    static var height: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(280, min(620, screen - 160))
    }

    private func requirements(for item: IslandContentItem) -> RequirementsModel? {
        switch item.id {
        case IslandContentCatalog.claudeUsage.id: return usageRequirements
        case IslandContentCatalog.githubNotifications.id: return githubRequirements
        default: return nil
        }
    }

    /// Turning a glance on runs its check first (FR-035, FR-036).
    private func turnOn(_ item: IslandContentItem) {
        guard let model = requirements(for: item) else {
            item.setOn(settings, true)
            return
        }
        Task {
            let rows = await model.run()
            if rows.hasBlocking {
                refused = String(localized: "Fix the ❌ rows below first.")
                return
            }
            refused = nil
            if item.needsConsent(settings) {
                consentFor = item
            } else {
                item.setOn(settings, true)
            }
        }
    }

    // MARK: What the island shows

    private var contentSection: some View {
        Section {
            ForEach(IslandContentCatalog.items) { item in
                let last = IslandContentCatalog.isLastOn(item, in: settings)
                Toggle(isOn: Binding(
                    get: { item.isOn(settings) },
                    set: { want in want ? turnOn(item) : item.setOn(settings, false) }
                )) {
                    Label(item.title, systemImage: item.systemImage)
                }
                .disabled(last)
                .help(last ? Text("At least one item stays on") : Text(item.help))
            }
            if let refused {
                Text(verbatim: refused)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Show in the island")
        } footer: {
            Text("At least one item stays on. Hiding keep-awake only removes it from the island: it still works from the menu bar, the hotkey and Shortcuts.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Claude usage

    private var claudeSection: some View {
        let on = settings.usageGlanceEnabled
        return Section {
            RequirementRowsView(model: usageRequirements, runtime: runtime, tool: .claude) { settings.claudePath = $0 }
            Picker("Refresh every", selection: $settings.usageIntervalMinutes) {
                ForEach(AppSettings.glanceIntervalChoices, id: \.self) { m in
                    Text("\(m) min").tag(m)
                }
            }
            .disabled(!on)
            if settings.usageIntervalMinutes == 5 {
                Text("Uses more energy: each refresh briefly runs Claude Code.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Toggle("Warn at 80 % and 100 %", isOn: $settings.usageNudges)
                .disabled(!on)
                .help(Text("One short message the first time a ring passes 80 % or 100 % in each period"))
        } header: {
            header("Claude usage", model: usageRequirements)
        } footer: {
            // FR-033: exactly what is read and who is contacted.
            Text("Every \(settings.usageIntervalMinutes) minutes Caffe Island runs your installed Claude Code's own usage report (/usage). Claude Code contacts Anthropic to produce it; Caffe Island itself contacts nothing, reads no credentials and changes no Claude Code setting. The report spends no tokens. Claude Code creates one empty folder for it under ~/.claude/projects/.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: GitHub notifications

    private var githubSection: some View {
        let on = IslandContentCatalog.githubNotifications.isOn(settings)
        return Section {
            RequirementRowsView(model: githubRequirements, runtime: runtime, tool: .gh) { settings.ghPath = $0 }
            Picker("Refresh every", selection: $settings.inboxIntervalMinutes) {
                ForEach(AppSettings.glanceIntervalChoices, id: \.self) { m in
                    Text("\(m) min").tag(m)
                }
            }
            .disabled(!on)
            Toggle("Only notifications I'm participating in", isOn: $settings.inboxParticipatingOnly)
                .disabled(!on)
            Toggle("Show when there's nothing unread", isOn: $settings.inboxShowWhenEmpty)
                .disabled(!on)
            if settings.confirmedUseOfGH {
                HStack {
                    Text("Uses the GitHub CLI's sign-in for github.com.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    // FR-029: stops, clears counts, asks again next time; never signs out of gh.
                    Button("Disconnect GitHub") {
                        if IslandContentCatalog.isLastOn(IslandContentCatalog.githubNotifications, in: settings) {
                            settings.islandShowsKeepAwake = true // keep at least one item on
                        }
                        settings.inboxGlanceEnabled = false
                        settings.confirmedUseOfGH = false
                    }
                    .help(Text("Stop reading notifications. You stay signed in to the GitHub CLI."))
                }
            }
        } header: {
            header("GitHub notifications", model: githubRequirements)
        } footer: {
            // FR-033: exactly what is read and who is contacted.
            Text("Requires the GitHub CLI (gh), signed in to github.com. Every \(settings.inboxIntervalMinutes) minutes (never more often than GitHub allows) Caffe Island reads your unread notification counts from api.github.com, by type. It never shows or stores titles, repositories or people, and never marks anything as read.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func header(_ title: LocalizedStringKey, model: RequirementsModel) -> some View {
        HStack {
            Text(title)
            Spacer()
            if model.isChecking {
                ProgressView().controlSize(.mini)
            }
            Button("Check again") { Task { await model.run() } }
                .buttonStyle(.link)
                .disabled(model.isChecking)
                .help(Text("Run the requirements check again"))
        }
    }
}
