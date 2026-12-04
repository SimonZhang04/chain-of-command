import CoreGraphics
import Foundation
import Testing
@testable import ChainCore

@Suite("SeatLayout")
struct SeatLayoutTests {
    let center = CGPoint(x: 100, y: 100)

    private func close(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9
    }

    @Test("Slot 0 with rotation 0 is directly above the centre")
    func slotZeroAtTop() {
        let p = SeatLayout.point(slot: 0, count: 6, rotationDegrees: 0, center: center, radius: 50)
        #expect(close(p, CGPoint(x: 100, y: 50)))
    }

    @Test("Slot 1 is clockwise (to the right) of slot 0", arguments: Array(2...10))
    func clockwise(count: Int) {
        let p0 = SeatLayout.point(slot: 0, count: count, rotationDegrees: 0, center: center, radius: 50)
        let p1 = SeatLayout.point(slot: 1, count: count, rotationDegrees: 0, center: center, radius: 50)
        #expect(p1.x > p0.x || (count == 2 && p1.y > p0.y), "n=\(count): slot 1 at \(p1), slot 0 at \(p0)")
        #expect(SeatLayout.angle(slot: 1, count: count, rotationDegrees: 0) == 360 / Double(count))
    }

    @Test("Rotation 90 moves slot 0 to 3 o'clock; 180 to 6 o'clock")
    func rotation() {
        #expect(close(SeatLayout.point(slot: 0, count: 4, rotationDegrees: 90, center: center, radius: 50),
                      CGPoint(x: 150, y: 100)))
        #expect(close(SeatLayout.point(slot: 0, count: 4, rotationDegrees: 180, center: center, radius: 50),
                      CGPoint(x: 100, y: 150)))
        #expect(SeatLayout.angle(slot: 3, count: 4, rotationDegrees: 180) == 90) // wraps past 360
    }

    @Test("The default rotation puts the local player's seat at 6 o'clock", arguments: [2, 5, 7, 10])
    func defaultRotation(count: Int) {
        for local in 0..<count {
            let r = SeatLayout.defaultRotation(localSlot: local, count: count)
            let p = SeatLayout.point(slot: local, count: count, rotationDegrees: r, center: center, radius: 50)
            #expect(close(p, CGPoint(x: 100, y: 150)), "n=\(count) local=\(local)")
        }
    }

    @Test("nearestSlot finds each seat from points near it, across the 0/360 wrap", arguments: [2, 3, 6, 10])
    func nearestSlot(count: Int) {
        for rotation in [0.0, 37, 90, 300] {
            for slot in 0..<count {
                let step = 360 / Double(count)
                for jitter in [-0.4 * step, 0, 0.4 * step] {
                    let deg = SeatLayout.angle(slot: slot, count: count, rotationDegrees: rotation) + jitter
                    let p = SeatLayout.point(atDegrees: deg, center: center, radius: 40)
                    #expect(SeatLayout.nearestSlot(to: p, count: count, rotationDegrees: rotation, center: center) == slot,
                            "n=\(count) rot=\(rotation) slot=\(slot) jitter=\(jitter)")
                }
            }
        }
        // Just counter-clockwise of slot 0 (e.g. 359°) is still slot 0.
        let p = SeatLayout.point(atDegrees: 359, center: center, radius: 40)
        #expect(SeatLayout.nearestSlot(to: p, count: count, rotationDegrees: 0, center: center) == 0)
    }
}

@Suite("SeatingGeometry")
struct SeatingGeometryTests {
    /// iPhone SE (2nd/3rd gen) is 375 pt wide, the smallest supported width.
    static let seSizes = [CGSize(width: 375, height: 420), CGSize(width: 375, height: 667)]

    @Test("Labels never overlap and stay on screen for 2–10 players on an iPhone SE-size screen",
          arguments: Array(2...10))
    func noOverlap(count: Int) {
        for size in Self.seSizes {
            let g = SeatingGeometry(size: size, count: count)
            for rotation in stride(from: 0.0, to: 360, by: 7.5) {
                let frames = (0..<count).map { g.labelFrame(slot: $0, count: count, rotationDegrees: rotation) }
                for i in 0..<count {
                    #expect(frames[i].minX >= 0 && frames[i].maxX <= size.width,
                            "n=\(count) rot=\(rotation) slot \(i) off screen: \(frames[i])")
                    for j in (i + 1)..<count {
                        #expect(!frames[i].intersects(frames[j]),
                                "n=\(count) rot=\(rotation): labels \(i) and \(j) overlap")
                    }
                }
            }
        }
    }

    @Test("Labels sit outside the table and are wide enough to read")
    func sizes() {
        let g = SeatingGeometry(size: CGSize(width: 375, height: 500), count: 10)
        #expect(g.labelRadius > g.seatRadius + g.dotDiameter / 2)
        #expect(g.labelSize.width >= 70, "10 players on an SE: label width \(g.labelSize.width)")
        let twoPlayers = SeatingGeometry(size: CGSize(width: 375, height: 500), count: 2)
        #expect(abs(Double(twoPlayers.labelSize.width) - SeatingGeometry.maxLabelWidth) < 1e-9, "few players: labels use the cap")
    }
}
