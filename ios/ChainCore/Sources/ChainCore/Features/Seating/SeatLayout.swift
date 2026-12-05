import CoreGraphics
import Foundation

/// Geometry of the seating circle (docs/architecture.md §6).
///
/// `seating.order` is clockwise and each index is a stable **seat slot**. Slot
/// `i` of `n` sits at `rotation + i·360/n` degrees, measured **clockwise from
/// 12 o'clock**, so `rotation` (each phone's local rotation) means "where slot
/// 0 is drawn". Screen coordinates have y pointing down:
/// `x = cx + r·sin θ`, `y = cy − r·cos θ`.
///
/// Angles are plain degrees here (not SwiftUI's `Angle`) so this stays free of
/// UI frameworks and testable with `swift test`.
public enum SeatLayout {
    /// Angle of a slot in degrees, clockwise from 12 o'clock, in [0, 360).
    public static func angle(slot: Int, count: Int, rotationDegrees: Double) -> Double {
        normalized(rotationDegrees + Double(slot) * 360 / Double(max(count, 1)))
    }

    /// Screen position of a slot on a circle of `radius` around `center`.
    public static func point(slot: Int, count: Int, rotationDegrees: Double, center: CGPoint, radius: Double) -> CGPoint {
        point(atDegrees: angle(slot: slot, count: count, rotationDegrees: rotationDegrees), center: center, radius: radius)
    }

    /// Screen position at a clockwise-from-12 angle.
    public static func point(atDegrees degrees: Double, center: CGPoint, radius: Double) -> CGPoint {
        let theta = degrees * .pi / 180
        return CGPoint(x: center.x + radius * sin(theta), y: center.y - radius * cos(theta))
    }

    /// The slot whose position is angularly closest to `point` (for #18's
    /// drag-to-swap). Handles the 0°/360° wrap.
    public static func nearestSlot(to point: CGPoint, count: Int, rotationDegrees: Double, center: CGPoint) -> Int {
        guard count > 0 else { return 0 }
        // Clockwise from 12 o'clock, with y pointing down.
        let degrees = atan2(point.x - center.x, center.y - point.y) * 180 / .pi
        let step = 360 / Double(count)
        let slot = Int((normalized(degrees - rotationDegrees) / step).rounded()) % count
        return slot
    }

    /// The initial local rotation: the local player's own seat at 6 o'clock,
    /// like looking across the table from their chair (`180 − k·360/n`).
    public static func defaultRotation(localSlot: Int, count: Int) -> Double {
        normalized(180 - Double(localSlot) * 360 / Double(max(count, 1)))
    }

    static func normalized(_ degrees: Double) -> Double {
        let r = degrees.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }
}

/// Sizes for the seating circle in a given space: the table circle, where the
/// player dots sit, and where (and how wide) their name labels go. Labels sit
/// outside the circle and are sized so neighbours never overlap.
public struct SeatingGeometry: Equatable, Sendable {
    public let center: CGPoint
    /// Radius the player dots sit on (the table's edge).
    public let seatRadius: Double
    /// Radius of the label centres, outside the table.
    public let labelRadius: Double
    /// Each label's box; names longer than this truncate with an ellipsis.
    public let labelSize: CGSize
    public let dotDiameter: Double

    /// Label box height: two caption lines (name and "You"/status).
    public static let labelHeight = 32.0
    public static let maxLabelWidth = 120.0
    public static let dotDiameter = 28.0

    public init(size: CGSize, count: Int) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        let half = min(size.width, size.height) / 2
        let n = Double(max(count, 2))
        // Leave room outside the table for the labels on every side.
        let outer = half - 4 // margin
        // Labels at the sides extend horizontally by half their width; solve
        // for a seat radius that keeps them on screen.
        var seat = outer * 0.6
        var labelR = seat + Self.dotDiameter / 2 + Self.labelHeight / 2 + 6
        var width = Self.labelWidth(labelRadius: labelR, count: n)
        // Shrink the table until the widest label fits horizontally.
        while labelR + width / 2 > outer, seat > 40 {
            seat -= 2
            labelR = seat + Self.dotDiameter / 2 + Self.labelHeight / 2 + 6
            width = Self.labelWidth(labelRadius: labelR, count: n)
        }
        seatRadius = seat
        labelRadius = labelR
        labelSize = CGSize(width: width, height: Self.labelHeight)
        dotDiameter = Self.dotDiameter
    }

    /// A label width that keeps neighbouring labels apart: 90% of the chord
    /// between adjacent label centres, capped.
    static func labelWidth(labelRadius: Double, count: Double) -> Double {
        min(maxLabelWidth, 0.9 * 2 * labelRadius * sin(.pi / count))
    }

    /// Where slot `slot`'s label box goes.
    public func labelFrame(slot: Int, count: Int, rotationDegrees: Double) -> CGRect {
        let c = SeatLayout.point(slot: slot, count: count, rotationDegrees: rotationDegrees, center: center, radius: labelRadius)
        return CGRect(x: c.x - labelSize.width / 2, y: c.y - labelSize.height / 2, width: labelSize.width, height: labelSize.height)
    }

    public func seatPoint(slot: Int, count: Int, rotationDegrees: Double) -> CGPoint {
        SeatLayout.point(slot: slot, count: count, rotationDegrees: rotationDegrees, center: center, radius: seatRadius)
    }
}
