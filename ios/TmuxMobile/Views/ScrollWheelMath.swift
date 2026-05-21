import CoreGraphics
import Foundation

/// Pure model for the right-edge scroll wheel (§ 2) — velocity-tier
/// classification, line-per-point mapping, and inertia decay. No
/// SwiftUI / UIKit dependencies; fully unit-testable.
struct ScrollWheelMath {

    enum VelocityTier {
        case slow      // ≤ 80 pt/s
        case medium    // 80 – 200 pt/s
        case fast      // > 200 pt/s
    }

    // MARK: Velocity tier thresholds

    static let slowMax: CGFloat = 80
    static let mediumMax: CGFloat = 200

    static func velocityTier(absVelocity: CGFloat) -> VelocityTier {
        if absVelocity <= slowMax { return .slow }
        if absVelocity <= mediumMax { return .medium }
        return .fast
    }

    // MARK: Line-per-point mapping (pt of finger movement per line)

    static func pointsPerLine(for tier: VelocityTier) -> CGFloat {
        switch tier {
        case .slow:   return 20
        case .medium: return 12
        case .fast:   return 6
        }
    }

    static func linesPerPoint(for tier: VelocityTier) -> CGFloat {
        1 / pointsPerLine(for: tier)
    }

    /// Number of lines scrolled for a given finger delta at the given
    /// instantaneous velocity. Sign of returned value matches sign of
    /// `fingerDelta` (positive delta → positive lines, i.e. scroll down).
    static func lines(forFingerDelta delta: CGFloat, velocity: CGFloat) -> CGFloat {
        let tier = velocityTier(absVelocity: abs(velocity))
        return delta * linesPerPoint(for: tier)
    }

    // MARK: Inertia decay

    /// Maximum scroll velocity during inertia in lines/sec — caps how
    /// fast inertia can throw the wheel.
    static let inertiaMaxLinesPerSec: CGFloat = 40

    /// Compute scaled initial velocity that respects the inertia cap.
    /// We cap in pt/sec terms using the "fast tier" pt-per-line (6pt),
    /// since that's the densest scroll mode the inertia would use.
    private static func cappedInitial(_ initial: CGFloat) -> CGFloat {
        let sign: CGFloat = initial >= 0 ? 1 : -1
        let cap = inertiaMaxLinesPerSec * pointsPerLine(for: .fast)  // 240 pt/s
        return sign * min(abs(initial), cap)
    }

    /// Log-decaying inertia: v(t) = v0 * exp(-decayRate * t).
    /// `decayRate = 3.0` gives a settling envelope of ~1.4s before v
    /// drops below ~1% of v0.
    static let inertiaDecayRate: CGFloat = 3.0

    static func inertiaVelocity(initial: CGFloat, elapsed: TimeInterval) -> CGFloat {
        let v0 = cappedInitial(initial)
        return v0 * CGFloat(exp(-Double(inertiaDecayRate) * elapsed))
    }
}
