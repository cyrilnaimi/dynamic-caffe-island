import SwiftUI

/// Settings ▸ Glances (feature 002): one grouped form, one section per
/// glance. This is the Claude usage part (T043); GitHub notifications
/// (T060) and the requirement rows (T071) follow.
struct GlancesTab: View {
    @ObservedObject var settings: AppSettings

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
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}
