import AppKit
import GlanceKit
import SwiftUI

// MARK: - Icons

/// An Octicon (or the GitHub mark) from the bundled asset catalog, drawn as
/// a template so it takes the foreground colour (island-glance-ui §2). The
/// mark is never recoloured: callers keep it white.
struct Octicon: View {
    let name: String
    let fallback: String
    let size: CGFloat

    static let mark = "mark-github-16"

    var body: some View {
        if let image = Self.load(name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallback)
                .font(.system(size: size * 0.85, weight: .semibold))
                .frame(width: size, height: size)
        }
    }

    private static let cache = NSCache<NSString, NSImage>()

    static func load(_ name: String) -> NSImage? {
        if let hit = cache.object(forKey: name as NSString) { return hit }
        guard let image = Bundle.module.image(forResource: name) else { return nil }
        image.isTemplate = true
        cache.setObject(image, forKey: name as NSString)
        return image
    }
}

/// Shared text and labels.
enum InboxText {
    static func unread(_ n: String) -> String { String(localized: "\(n) unread") }

    static func spokenCompact(_ s: InboxSnapshot) -> String {
        s.needYou > 0
            ? String(localized: "\(s.unreadTotal) unread GitHub notifications, \(s.needYou) need you")
            : String(localized: "\(s.unreadTotal) unread GitHub notifications")
    }

    static func spokenRow(_ row: InboxRow, _ s: InboxSnapshot) -> String {
        if row == .checks, s.checksFailed > 0 {
            return String(localized: "\(row.title), \(s.count(row)), \(s.checksFailed) failed")
        }
        return "\(row.title), \(s.count(row))"
    }

    static func spokenArrival(_ e: ArrivalEvent) -> String {
        let parts = e.topRows.map { "\($0.count) \($0.row.title.lowercased())" }.joined(separator: ", ")
        return String(localized: "\(e.newCount) new GitHub notifications: \(parts)")
    }

    static func updated(_ last: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(last) / 60)
        if minutes < 1 { return String(localized: "Updated just now") }
        return String(localized: "Updated \(minutes) min ago")
    }

    static func message(for block: GlanceBlock) -> String {
        switch block {
        case .toolMissing: return String(localized: "GitHub CLI (gh) not found")
        case .reconnectGitHub: return String(localized: "Reconnect GitHub: sign in with the GitHub CLI")
        default: return String(localized: "GitHub notifications unavailable")
        }
    }
}

// MARK: - Compact (T055)

/// GitHub mark + unread count, with an accent dot when something needs you.
/// Pulses once when new notifications arrive (`pulse`, Reduce Motion:
/// opacity dip only).
struct InboxGlance: View {
    let state: InboxState
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            if let s = state.snapshot {
                content(s, stale: state.isStale(at: ctx.date))
            }
        }
        .onChange(of: state.arrivalID) { id in
            guard id != nil else { return }
            withAnimation(.easeInOut(duration: 0.15)) { pulse = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                withAnimation(.easeInOut(duration: 0.15)) { pulse = false }
            }
        }
    }

    private func content(_ s: InboxSnapshot, stale: Bool) -> some View {
        HStack(spacing: 4) {
            Octicon(name: Octicon.mark, fallback: "bell.fill", size: 14)
                .foregroundStyle(.white)
                .overlay(alignment: .topTrailing) {
                    if s.needYou > 0 {
                        Circle()
                            .fill(Color(red: 1, green: 0.62, blue: 0.04))
                            .frame(width: 5, height: 5)
                            .overlay(Circle().stroke(Color.white, lineWidth: contrast == .increased ? 1 : 0))
                            .offset(x: 2, y: -2)
                    }
                }
                .scaleEffect(pulse && !reduceMotion ? 1.18 : 1)
                .opacity(pulse ? 0.8 : 1)
            Text(verbatim: s.displayCount)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .opacity(stale ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: InboxText.spokenCompact(s)))
        .help(Text("GitHub notifications"))
    }
}

// MARK: - Expanded (T056)

public struct InboxActions: Sendable {
    public var refresh: @Sendable () -> Void
    public var openSettings: @Sendable () -> Void

    public init(refresh: @escaping @Sendable () -> Void = {}, openSettings: @escaping @Sendable () -> Void = {}) {
        self.refresh = refresh
        self.openSettings = openSettings
    }
}

/// Header with the total and the "need you" count, then one row per
/// non-zero type. No titles, repositories or avatars (FR-026).
struct InboxExpandedSection: View {
    let state: InboxState
    let actions: InboxActions
    @Environment(\.colorSchemeContrast) private var contrast

    static let notificationsPage = URL(string: "https://github.com/notifications")!
    private var dim: Color { Color.white.opacity(contrast == .increased ? 0.8 : 0.55) }
    private static let failRed = Color(red: 1.0, green: 0.42, blue: 0.38)

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            VStack(alignment: .leading, spacing: 7) {
                header(state.snapshot)
                if case let .blocked(block) = state.phase {
                    blocked(block)
                } else if let s = state.snapshot {
                    if s.unreadTotal == 0 {
                        Text("No unread notifications")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(dim)
                    } else {
                        ForEach(s.visibleRows, id: \.self) { row($0, s) }
                    }
                    footer(now: ctx.date)
                } else {
                    Text("Reading GitHub notifications…")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(dim)
                }
            }
        }
    }

    private func header(_ s: InboxSnapshot?) -> some View {
        HStack(spacing: 6) {
            Octicon(name: Octicon.mark, fallback: "bell.fill", size: 16)
                .foregroundStyle(.white)
                .accessibilityHidden(true)
            Text(verbatim: s.map { InboxText.unread($0.displayCount) } ?? String(localized: "GitHub notifications"))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            if let s, s.needYou > 0 {
                HStack(spacing: 3) {
                    Octicon(name: "eye-16", fallback: "eye", size: 12)
                    Text("\(s.needYou) need you")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(Color(red: 1, green: 0.62, blue: 0.04))
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            Button(action: actions.refresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(dim)
            }
            .buttonStyle(.plain)
            .help(Text("Refresh now"))
            .accessibilityLabel(Text("Refresh GitHub notifications"))
            Button {
                NSWorkspace.shared.open(Self.notificationsPage)
            } label: {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(dim)
            }
            .buttonStyle(.plain)
            .help(Text("Open your GitHub notifications"))
            .accessibilityLabel(Text("Open GitHub notifications in the browser"))
        }
    }

    private func row(_ row: InboxRow, _ s: InboxSnapshot) -> some View {
        let failed = row == .checks && s.checksFailed > 0
        return HStack(spacing: 8) {
            Octicon(name: failed ? "x-circle-16" : row.octicon, fallback: failed ? "xmark.circle" : row.fallbackSymbol, size: 14)
                .foregroundStyle(failed ? Self.failRed : .white)
            Text(verbatim: row.title)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .frame(minWidth: 120, alignment: .leading)
            Text(verbatim: "\(s.count(row))")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
            if failed {
                Text("\(s.checksFailed) failed")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Self.failRed)
            }
        }
        .padding(.leading, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: InboxText.spokenRow(row, s)))
    }

    private func footer(now: Date) -> some View {
        Group {
            if let last = state.lastSuccess {
                Text(verbatim: InboxText.updated(last, now: now))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(state.isStale(at: now) ? Color.orange : dim)
            }
        }
    }

    private func blocked(_ block: GlanceBlock) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.white)
                .accessibilityHidden(true)
            Text(verbatim: InboxText.message(for: block))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: actions.openSettings) {
                Text("Open Settings")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .help(Text("Open the GitHub notifications settings"))
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Arrival toast (T057)

/// "[mark] 3 new  ⑂ 2  ⊙ 1", announced to VoiceOver.
struct InboxArrivalToast: View {
    let arrival: ArrivalEvent

    var body: some View {
        HStack(spacing: 10) {
            Octicon(name: Octicon.mark, fallback: "bell.fill", size: 18)
                .foregroundStyle(.white)
            Text("\(arrival.newCount) new")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            ForEach(arrival.topRows, id: \.row) { rc in
                HStack(spacing: 3) {
                    Octicon(name: rc.row.octicon, fallback: rc.row.fallbackSymbol, size: 13)
                    Text(verbatim: "\(rc.count)")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(.white.opacity(0.85))
            }
            if arrival.includesNeedYou {
                Octicon(name: "eye-16", fallback: "eye", size: 13)
                    .foregroundStyle(Color(red: 1, green: 0.62, blue: 0.04))
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: InboxText.spokenArrival(arrival)))
        .onAppear {
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: InboxText.spokenArrival(arrival),
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ]
            )
        }
    }
}
