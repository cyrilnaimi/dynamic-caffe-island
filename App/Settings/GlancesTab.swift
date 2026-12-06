import SwiftUI

/// Settings ▸ Glances (feature 002): one grouped form, one section per
/// glance. This is the Claude usage part (T043); GitHub notifications
/// (T060) and the requirement rows (T071) follow.
struct GlancesTab: View {
    @ObservedObject var settings: AppSettings
    @State private var confirmGH = false

    var body: some View {
        Form {
            Section {
                Toggle("Show Claude usage", isOn: $settings.usageGlanceEnabled)
                    .help(Text("Activity rings for your Claude plan usage, next to the notch"))
                Picker("Refresh every", selection: $settings.usageIntervalMinutes) {
                    ForEach(AppSettings.glanceIntervalChoices, id: \.self) { m in
                        Text("\(m) min").tag(m)
                    }
                }
                .disabled(!settings.usageGlanceEnabled)
                if settings.usageIntervalMinutes == 5 {
                    Text("Uses more energy: each refresh briefly runs Claude Code.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Toggle("Warn at 80 % and 100 %", isOn: $settings.usageNudges)
                    .disabled(!settings.usageGlanceEnabled)
                    .help(Text("One short message the first time a ring passes 80 % or 100 % in each period"))
            } header: {
                Text("Claude usage")
            } footer: {
                // FR-033: exactly what is read and who is contacted.
                Text("Every \(settings.usageIntervalMinutes) minutes Caffe Island runs your installed Claude Code's own usage report (/usage). Claude Code contacts Anthropic to produce it; Caffe Island itself contacts nothing, reads no credentials and changes no Claude Code setting. The report spends no tokens. Claude Code creates one empty folder for it under ~/.claude/projects/.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            githubSection
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .alert("Use the GitHub CLI's sign-in?", isPresented: $confirmGH) {
            Button("Use GitHub CLI") {
                settings.confirmedUseOfGH = true
                settings.inboxGlanceEnabled = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Caffe Island will ask the GitHub CLI (gh) for its github.com token at each refresh to read your unread notification counts. The token is never stored, and nothing on GitHub is changed or marked as read.")
        }
    }

    /// GitHub notifications (T060). Turning it on the first time asks for
    /// explicit consent to use the GitHub CLI's sign-in (FR-021).
    @ViewBuilder
    private var githubSection: some View {
        let on = settings.inboxGlanceEnabled && settings.confirmedUseOfGH
        Section {
            Toggle("Show GitHub notifications", isOn: Binding(
                get: { on },
                set: { want in
                    if want, !settings.confirmedUseOfGH {
                        confirmGH = true
                    } else {
                        settings.inboxGlanceEnabled = want
                    }
                }
            ))
            .help(Text("Unread GitHub notifications, by type, next to the notch"))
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
