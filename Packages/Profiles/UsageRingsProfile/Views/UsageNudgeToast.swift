import SwiftUI

/// Threshold toast (T038): "Session at 80 % · resets 14:30" or
/// "Session limit reached · resets 14:30", next to 22 pt rings.
struct UsageNudgeToast: View {
    let state: UsageRingsState

    var body: some View {
        if let nudge = state.nudge, let snapshot = state.snapshot {
            let text = Self.text(for: nudge, now: Date())
            HStack(spacing: 10) {
                ActivityRings(windows: snapshot.rings, size: 22)
                Text(verbatim: text)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
            .accessibilityAddTraits(.isStaticText)
        }
    }

    static func text(for nudge: UsageNudge, now: Date) -> String {
        let name = UsageText.name(nudge.window.kind)
        let resets = nudge.window.resetsAt.map { UsageText.reset($0, now: now) }
        switch (nudge.threshold, resets) {
        case let (.reached, r?): return String(localized: "\(name) limit reached · resets \(r)")
        case (.reached, nil): return String(localized: "\(name) limit reached")
        case let (_, r?): return String(localized: "\(name) at \(nudge.window.usedPercent ?? 80)% · resets \(r)")
        case (_, nil): return String(localized: "\(name) at \(nudge.window.usedPercent ?? 80)%")
        }
    }
}
