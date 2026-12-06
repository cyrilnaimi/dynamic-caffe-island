import SwiftUI

/// Settings ▸ Glances: what the island shows, then each feature's options.
///
/// The "Show in the island" list comes from `IslandContentCatalog`, so a
/// future feature only adds a catalogue entry and its own options section.
/// At least one item always stays on.
struct GlancesTab: View {
    @ObservedObject var settings: AppSettings
    @State private var consentFor: IslandContentItem?

    var body: some View {
        Form {
            contentSection
            claudeSection
            githubSection
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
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

    // MARK: What the island shows

    private var contentSection: some View {
        Section {
            ForEach(IslandContentCatalog.items) { item in
                let last = IslandContentCatalog.isLastOn(item, in: settings)
                Toggle(isOn: Binding(
                    get: { item.isOn(settings) },
                    set: { want in
                        if want, item.needsConsent(settings) {
                            consentFor = item
                        } else {
                            item.setOn(settings, want)
                        }
                    }
                )) {
                    Label(item.title, systemImage: item.systemImage)
                }
                .disabled(last)
                .help(last ? Text("At least one item stays on") : Text(item.help))
            }
        } header: {
            Text("Show in the island")
        } footer: {
            Text("At least one item stays on. Hiding keep-awake only removes it from the island: it still works from the menu bar, the hotkey and Shortcuts.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Claude usage options

    private var claudeSection: some View {
        Section {
            Picker("Refresh every", selection: $settings.usageIntervalMinutes) {
                ForEach(AppSettings.glanceIntervalChoices, id: \.self) { m in
                    Text("\(m) min").tag(m)
                }
            }
            if settings.usageIntervalMinutes == 5 {
                Text("Uses more energy: each refresh briefly runs Claude Code.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Toggle("Warn at 80 % and 100 %", isOn: $settings.usageNudges)
                .help(Text("One short message the first time a ring passes 80 % or 100 % in each period"))
        } header: {
            Text("Claude usage")
        } footer: {
            // FR-033: exactly what is read and who is contacted.
            Text("Every \(settings.usageIntervalMinutes) minutes Caffe Island runs your installed Claude Code's own usage report (/usage). Claude Code contacts Anthropic to produce it; Caffe Island itself contacts nothing, reads no credentials and changes no Claude Code setting. The report spends no tokens. Claude Code creates one empty folder for it under ~/.claude/projects/.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(!settings.usageGlanceEnabled)
    }

    // MARK: GitHub notifications options

    private var githubSection: some View {
        let on = IslandContentCatalog.githubNotifications.isOn(settings)
        return Section {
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
            Text("GitHub notifications")
        } footer: {
            // FR-033: exactly what is read and who is contacted.
            Text("Requires the GitHub CLI (gh), signed in to github.com. Every \(settings.inboxIntervalMinutes) minutes (never more often than GitHub allows) Caffe Island reads your unread notification counts from api.github.com, by type. It never shows or stores titles, repositories or people, and never marks anything as read.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
