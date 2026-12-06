import BuiltInProfiles
import IslandCore
import ProfileKit
import SwiftUI

/// The glance cluster in the island's strip (feature 002, T040): up to two
/// compact glance indicators, side by side. It sits in the wing that does
/// not carry the caffeine countdown, so it never displaces it (FR-002).
struct GlanceCluster: View {
    @ObservedObject var state: AppState
    let glances: [GlanceOccupancy]
    /// Width overflow: drop the Usage percentage first, keep its rings;
    /// the Inbox count is never dropped (island-glance-ui §3).
    let compressUsage: Bool

    var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach(glances, id: \.profileID) { glance in
                view(for: glance)
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func view(for glance: GlanceOccupancy) -> some View {
        if compressUsage, glance.profileID == UsageRingsProfile.id,
           let usage = state.glanceProfile(glance.profileID) as? UsageRingsProfile,
           let compressed = usage.makeCompressedGlanceView(state: glance.state)
        {
            compressed
        } else if let v = state.glanceView(id: glance.profileID, state: glance.state) {
            v
        }
    }

    // MARK: Layout estimates (used to size the island body)

    static let spacing: CGFloat = 8

    /// Typical width of one compact glance, in points.
    static func width(of id: ProfileID, compressed: Bool) -> CGFloat {
        if id == UsageRingsProfile.id { return compressed ? 18 : 64 }
        return 46 // GitHub mark + count
    }

    static func width(of glances: [GlanceOccupancy], compressUsage: Bool) -> CGFloat {
        guard !glances.isEmpty else { return 0 }
        let items = glances.map { width(of: $0.profileID, compressed: compressUsage) }
        return items.reduce(0, +) + spacing * CGFloat(items.count - 1)
    }

    /// Height a glance adds to the expanded panel (separator included),
    /// from its current content so the panel never has empty space.
    static func expandedHeight(of id: ProfileID, state: AnyProfileState?) -> CGFloat {
        if id == UsageRingsProfile.id {
            guard let s = state?.unwrap(as: UsageRingsState.self), s.snapshot != nil else { return 56 }
            if case .blocked = s.phase { return 56 }
            return 122
        }
        let inbox = state?.unwrap(as: InboxState.self)
        if case .blocked = inbox?.phase { return 56 }
        guard let snap = inbox?.snapshot else { return 56 }
        let rows = max(1, snap.visibleRows.count) // "No unread notifications" takes one row
        return 32 + CGFloat(rows) * 22 + 26
    }
}
