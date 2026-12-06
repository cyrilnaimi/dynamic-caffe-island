import Foundation

/// Exponential backoff for failed refreshes (FR-009, contract S-3).
///
/// Starts from the effective interval, doubles per consecutive failure and
/// never exceeds the cap. A failure therefore never makes a glance refresh
/// *more* often than its configured interval.
public enum Backoff {
    public static let cap: TimeInterval = 60 * 60

    public static func delay(interval: TimeInterval, failures: Int, cap: TimeInterval = cap) -> TimeInterval {
        guard failures > 0 else { return interval }
        let exponent = min(failures, 16) // 2^16 × any sane interval is far past the cap
        let raw = interval * pow(2, Double(exponent))
        return max(interval, min(raw, cap))
    }
}
