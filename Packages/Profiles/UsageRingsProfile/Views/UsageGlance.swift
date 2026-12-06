import SwiftUI

/// Shared text for the Usage Rings views.
enum UsageText {
    static func name(_ kind: UsageWindowKind) -> String {
        switch kind {
        case .session: return String(localized: "Session")
        case .weekAll: return String(localized: "Week · all models")
        case let .weekModel(model): return String(localized: "Week · \(model)")
        }
    }

    /// "14:30" for today, "Thu 09:00" otherwise (localized).
    static func reset(_ date: Date, now: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour().minute())
        }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// Spoken form used by VoiceOver (island-glance-ui §5).
    static func spokenRing(_ w: UsageWindow, now: Date) -> String {
        let name = name(w.kind)
        guard let pct = w.usedPercent else { return String(localized: "\(name), not available") }
        let resets = w.resetsAt.map { reset($0, now: now) }
        switch (w.threshold, resets) {
        case let (.reached, r?): return String(localized: "\(name), limit reached, resets at \(r)")
        case let (_, r?): return String(localized: "\(name), \(pct) percent used, resets at \(r)")
        default: return String(localized: "\(name), \(pct) percent used")
        }
    }

    static func spokenSummary(_ s: UsageSnapshot) -> String {
        let parts = s.rings.compactMap { w -> String? in
            w.usedPercent.map { String(localized: "\(name(w.kind)) \($0) percent") }
        }
        let highest = s.fullest?.usedPercent ?? 0
        return String(localized: "Claude usage: \(parts.joined(separator: ", ")). Highest \(highest) percent.")
    }
}

/// Compact indicator for the glance cluster (T036): mini rings and the
/// percentage of the fullest ring, tinted with that ring's colour.
struct UsageGlance: View {
    let state: UsageRingsState
    /// Width-constrained layout: rings only (the % is dropped first).
    var compressed = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            if let snapshot = state.snapshot?.displayed(at: ctx.date) {
                content(snapshot, stale: state.isStale(at: ctx.date))
            }
        }
    }

    @ViewBuilder
    private func content(_ s: UsageSnapshot, stale: Bool) -> some View {
        HStack(spacing: 5) {
            ActivityRings(windows: s.rings, size: 18)
            if !compressed, let fullest = s.fullest, let pct = fullest.usedPercent {
                HStack(spacing: 2) {
                    Text(verbatim: "\(pct)%")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(UsageRingPalette.hue(for: fullest.kind).end)
                        .modifier(NumericTransition())
                    if fullest.threshold >= .warning {
                        WarningBadge()
                    }
                }
            }
        }
        .opacity(stale ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: UsageText.spokenSummary(s) + (stale ? " " + String(localized: "Not updated recently.") : "")))
        .help(Text("Claude usage"))
    }
}

/// White "!" on a dark disc: never colour alone (FR-011).
struct WarningBadge: View {
    var body: some View {
        Text(verbatim: "!")
            .font(.system(size: 8, weight: .heavy, design: .rounded))
            .foregroundStyle(.black)
            .frame(width: 10, height: 10)
            .background(Circle().fill(Color.white))
            .accessibilityHidden(true)
    }
}

/// `.contentTransition(.numericText())` where available (macOS 14+).
struct NumericTransition: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.contentTransition(.numericText())
        } else {
            content
        }
    }
}
