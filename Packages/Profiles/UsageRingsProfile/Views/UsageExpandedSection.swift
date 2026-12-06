import AppKit
import GlanceKit
import SwiftUI

/// What the expanded section can ask the app to do.
public struct UsageActions: Sendable {
    public var refresh: @Sendable () -> Void
    public var openSettings: @Sendable () -> Void

    public init(refresh: @escaping @Sendable () -> Void = {}, openSettings: @escaping @Sendable () -> Void = {}) {
        self.refresh = refresh
        self.openSettings = openSettings
    }
}

/// Usage section of the expanded island (T037): large rings, one row per
/// ring, "Updated N min ago" and ⟳. The header opens Claude's usage page
/// (FR-020).
struct UsageExpandedSection: View {
    let state: UsageRingsState
    let actions: UsageActions
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    static let usagePage = URL(string: "https://claude.ai/settings/usage")!

    private var dim: Color { Color.white.opacity(contrast == .increased ? 0.8 : 0.55) }

    var body: some View {
        // Minute resolution only: no per-second work (FR-031).
        TimelineView(.everyMinute) { ctx in
            VStack(alignment: .leading, spacing: 8) {
                header
                switch state.phase {
                case let .blocked(block):
                    blocked(block)
                default:
                    if let s = state.snapshot?.displayed(at: ctx.date) {
                        rings(s, now: ctx.date)
                        footer(now: ctx.date)
                    } else {
                        Text("Reading Claude usage…")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(dim)
                    }
                }
            }
        }
    }

    private var header: some View {
        Button {
            NSWorkspace.shared.open(Self.usagePage)
        } label: {
            HStack(spacing: 4) {
                Text("Claude usage")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(dim)
            }
        }
        .buttonStyle(.plain)
        .help(Text("Open your Claude usage page"))
    }

    private func rings(_ s: UsageSnapshot, now: Date) -> some View {
        HStack(alignment: .center, spacing: 14) {
            ActivityRings(
                windows: drawn || reduceMotion ? s.rings : s.rings.map { UsageWindow(kind: $0.kind, usedPercent: 0, resetsAt: $0.resetsAt) },
                size: 64
            )
            .onAppear { drawn = true } // arcs draw in once (island-glance-ui §4)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(s.rings.enumerated()), id: \.offset) { _, w in
                    row(w, now: now)
                }
            }
        }
    }

    private func row(_ w: UsageWindow, now: Date) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(UsageRingPalette.hue(for: w.kind).end)
                .frame(width: 7, height: 7)
            Text(verbatim: UsageText.name(w.kind))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .frame(minWidth: 110, alignment: .leading)
            if w.threshold == .reached {
                Text("Limit reached")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            } else {
                Text(verbatim: w.usedPercent.map { "\($0)%" } ?? "n/a")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .modifier(NumericTransition())
                    .frame(minWidth: 34, alignment: .trailing)
            }
            if w.threshold >= .warning { WarningBadge() }
            if let r = w.resetsAt {
                Text(verbatim: "↻ " + UsageText.reset(r, now: now))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(dim)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: UsageText.spokenRing(w, now: now)))
    }

    private func footer(now: Date) -> some View {
        HStack(spacing: 6) {
            if let last = state.lastSuccess {
                Text(verbatim: Self.updated(last, now: now))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(state.isStale(at: now) ? Color.orange : dim)
            }
            Spacer(minLength: 0)
            Button {
                actions.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(dim)
            }
            .buttonStyle(.plain)
            .help(Text("Refresh now"))
            .accessibilityLabel(Text("Refresh Claude usage"))
        }
    }

    static func updated(_ last: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(last) / 60)
        if minutes < 1 { return String(localized: "Updated just now") }
        return String(localized: "Updated \(minutes) min ago")
    }

    @ViewBuilder
    private func blocked(_ block: GlanceBlock) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.white)
                .accessibilityHidden(true)
            Text(verbatim: Self.message(for: block))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                actions.openSettings()
            } label: {
                Text("Open Settings")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help(Text("Open the Claude usage settings"))
        }
        .accessibilityElement(children: .combine)
    }

    static func message(for block: GlanceBlock) -> String {
        switch block {
        case .signInClaude: return String(localized: "Sign in to Claude Code")
        case .noPlanUsage: return String(localized: "Usage limits aren't available for this account")
        case let .usageFormatUnrecognised(version):
            if let version { return String(localized: "Usage format not recognised (Claude Code \(version))") }
            return String(localized: "Usage format not recognised")
        case .toolMissing: return String(localized: "Claude Code not found")
        case .disabledForSafety: return String(localized: "Disabled for safety: the usage report started a model turn")
        case .reconnectGitHub: return String(localized: "Reconnect GitHub")
        }
    }
}
