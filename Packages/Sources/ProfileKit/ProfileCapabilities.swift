public struct ProfileCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let halfPillRenderer = ProfileCapabilities(rawValue: 1 << 0)
    public static let keyboardActivation = ProfileCapabilities(rawValue: 1 << 1)
    public static let userConfigurable = ProfileCapabilities(rawValue: 1 << 2)
    /// A small, always-available indicator (feature 002 "glance"). Glance
    /// profiles never take the primary or secondary slot; they render in the
    /// island's glance cluster instead (glance-contract GL-1…GL-3).
    public static let glance = ProfileCapabilities(rawValue: 1 << 3)
}
