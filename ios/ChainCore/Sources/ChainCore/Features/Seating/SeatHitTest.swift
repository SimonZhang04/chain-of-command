import CoreGraphics
import Foundation

/// Hit-testing for the seating circle's gestures (#18), in the circle's own
/// coordinate space (the same one `SeatingGeometry` lays out in).
public struct SeatHitTest: Equatable, Sendable {
    public let geometry: SeatingGeometry
    public let count: Int
    public let rotationDegrees: Double
    /// How far from a seat's centre still counts as "on" it. A little larger
    /// than the dot so it's easy to grab and to drop onto.
    public let hitRadius: Double

    public init(geometry: SeatingGeometry, count: Int, rotationDegrees: Double, hitRadius: Double? = nil) {
        self.geometry = geometry
        self.count = count
        self.rotationDegrees = rotationDegrees
        self.hitRadius = hitRadius ?? geometry.dotDiameter
    }

    /// The slot whose dot is under `point`, if any. A rotate drag must not
    /// start on a dot.
    public func slot(at point: CGPoint) -> Int? {
        guard count > 0 else { return nil }
        let slot = SeatLayout.nearestSlot(to: point, count: count, rotationDegrees: rotationDegrees, center: geometry.center)
        return distance(point, geometry.seatPoint(slot: slot, count: count, rotationDegrees: rotationDegrees)) <= hitRadius ? slot : nil
    }

    /// Where a dot dragged from `draggedSlot` and dropped at `point` should
    /// go: another slot under the finger, or `nil` (off the ring, or back on
    /// its own slot) to snap back and send nothing.
    public func dropTarget(for point: CGPoint, draggedSlot: Int) -> Int? {
        guard let slot = slot(at: point), slot != draggedSlot else { return nil }
        return slot
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }
}
