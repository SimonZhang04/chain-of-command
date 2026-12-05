import CoreGraphics
import Foundation

/// Maths for the rotate gesture (#18). Angles are degrees **clockwise from
/// 12 o'clock** with screen y pointing down, matching `SeatLayout`.
public enum RotationMath {
    /// The angle of `point` around `center`, clockwise from 12 o'clock, in
    /// (−180, 180].
    public static func angle(of point: CGPoint, around center: CGPoint) -> Double {
        atan2(point.x - center.x, center.y - point.y) * 180 / .pi
    }

    /// How far a finger moving from `from` to `to` turned around `center`, in
    /// degrees: positive is clockwise. Always the short way round, in
    /// (−180, 180], so crossing the 6 o'clock line (where `atan2` jumps from
    /// +180° to −180°) gives a small delta rather than about 360°.
    /// Returns 0 if either point is on the centre (no defined angle).
    public static func delta(from: CGPoint, to: CGPoint, center: CGPoint) -> Double {
        guard from != center, to != center else { return 0 }
        return wrapped(angle(of: to, around: center) - angle(of: from, around: center))
    }

    /// `degrees` wrapped into (−180, 180].
    public static func wrapped(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }
}
