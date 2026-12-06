import SwiftUI

/// Ring colours (island-glance-ui §1, research R10): each ring has its own
/// hue, drawn as a gradient from `start` to `end` along the arc.
public enum UsageRingPalette {
    public struct Hue: Sendable {
        public let start: Color
        public let end: Color
    }

    public static let session = Hue(start: Color(hex: 0xFF5F8F), end: Color(hex: 0xE8264A))
    public static let weekAll = Hue(start: Color(hex: 0xE6FF4A), end: Color(hex: 0x9CF02E))
    public static let weekModel = Hue(start: Color(hex: 0x7BF5C8), end: Color(hex: 0x4FD2FF))

    public static func hue(for kind: UsageWindowKind) -> Hue {
        switch kind {
        case .session: return session
        case .weekAll: return weekAll
        case .weekModel: return weekModel
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// One activity ring: a full dim track in its own hue, and a clockwise arc
/// from 12 o'clock with round caps and an angular gradient. Past half way,
/// on large rings, a soft shadow under the rounded head separates the end
/// of the arc from its start.
struct ActivityRing: View {
    let fraction: Double
    let hue: UsageRingPalette.Hue
    let lineWidth: CGFloat
    let showsHeadShadow: Bool
    let trackOpacity: Double

    var body: some View {
        let p = min(max(fraction, 0), 1)
        ZStack {
            Circle()
                .stroke(hue.start.opacity(trackOpacity), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: p)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: [hue.start, hue.end]),
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(max(1, 360 * p))
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            if showsHeadShadow, p > 0.5 {
                // The arc's rounded head, redrawn on top with a shadow.
                GeometryReader { geo in
                    Circle()
                        .fill(hue.end)
                        .frame(width: lineWidth, height: lineWidth)
                        .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 0)
                        .position(x: geo.size.width / 2, y: 0)
                        .rotationEffect(.degrees(360 * p))
                }
            }
        }
        .padding(lineWidth / 2)
    }
}

/// Two or three concentric rings, outer → inner, sized from one diameter
/// (island-glance-ui §1: 18 pt compact, 64 pt expanded, 22 pt toast).
public struct ActivityRings: View {
    public let windows: [UsageWindow]
    public let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public init(windows: [UsageWindow], size: CGFloat) {
        self.windows = windows
        self.size = size
    }

    /// Stroke ≈ 14 % of the diameter: 2.5 pt at 18, 9 pt at 64.
    var lineWidth: CGFloat { (size * 0.14).rounded(toPlaces: 1) }
    var gap: CGFloat { max(0.75, size * 0.023) }

    public var body: some View {
        let increased = contrast == .increased
        ZStack {
            ForEach(Array(windows.prefix(3).enumerated()), id: \.offset) { index, window in
                let inset = CGFloat(index) * (lineWidth + gap)
                ActivityRing(
                    fraction: window.fraction,
                    hue: UsageRingPalette.hue(for: window.kind),
                    lineWidth: lineWidth,
                    showsHeadShadow: size >= 24,
                    trackOpacity: increased ? 0.35 : 0.20
                )
                .frame(width: size - 2 * inset, height: size - 2 * inset)
                .overlay {
                    if increased {
                        // Increase Contrast: a thin separator around each ring.
                        Circle()
                            .stroke(Color.white.opacity(0.5), lineWidth: 1)
                            .frame(width: size - 2 * inset, height: size - 2 * inset)
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.78), value: window.fraction)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true) // the enclosing view carries the label
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let m = pow(10, CGFloat(places))
        return (self * m).rounded() / m
    }
}
