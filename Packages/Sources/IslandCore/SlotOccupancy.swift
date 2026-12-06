import Foundation
import ProfileKit

public enum SlotOccupancy: Sendable, Equatable {
    case empty
    case occupied(
        profileID: ProfileID,
        state: AnyProfileState,
        enteredAt: Date,
        variant: RenderVariant
    )

    public var profileID: ProfileID? {
        if case let .occupied(id, _, _, _) = self { return id }
        return nil
    }

    public var isEmpty: Bool {
        if case .empty = self { return true }
        return false
    }

    public var enteredAt: Date? {
        if case let .occupied(_, _, enteredAt, _) = self { return enteredAt }
        return nil
    }
}

/// A glance profile currently shown in the island's glance cluster
/// (glance-contract GA-2).
public struct GlanceOccupancy: Sendable, Equatable {
    public let profileID: ProfileID
    public let state: AnyProfileState
    /// Worth showing even when the island hides while idle (FR-003a).
    public let isNoteworthy: Bool

    public init(profileID: ProfileID, state: AnyProfileState, isNoteworthy: Bool = false) {
        self.profileID = profileID
        self.state = state
        self.isNoteworthy = isNoteworthy
    }
}

public struct SlotState: Sendable, Equatable {
    public var primary: SlotOccupancy
    public var secondary: SlotOccupancy
    /// Glance cluster, in registration order, at most `maxGlances`.
    public var glances: [GlanceOccupancy]

    public static let maxGlances = 2

    public init(
        primary: SlotOccupancy = .empty,
        secondary: SlotOccupancy = .empty,
        glances: [GlanceOccupancy] = []
    ) {
        self.primary = primary
        self.secondary = secondary
        self.glances = glances
    }

    public static let empty = SlotState(primary: .empty, secondary: .empty)

    /// Both slots empty. Glances are deliberately not counted, so callers
    /// written before glances existed keep their meaning.
    public var isAllEmpty: Bool { primary.isEmpty && secondary.isEmpty }
}
