import XCTest
@testable import CAMCore

final class NestingTests: XCTestCase {

    func circle(_ c: Vec2, _ r: Double) -> Polyline {
        Polyline(vertices: [Vertex(c + Vec2(r, 0), 1), Vertex(c - Vec2(r, 0), 1)], closed: true)
    }

    func triangle() -> Drawing {
        let t = Polyline(points: [Vec2(0, 0), Vec2(100, 0), Vec2(0, 100)], closed: true)
        return Drawing(name: "tri", contours: [Contour(polyline: t, layer: "0")], quantity: 24)
    }

    func triangleProject(_ method: NestMethod) -> Project {
        var p = Project()
        p.sheet.width = 340; p.sheet.height = 340
        p.nest.margin = 10; p.nest.spacing = 2
        p.nest.method = method
        p.drawings = [triangle()]
        return p
    }

    /// Placed contours of every placement, in sheet coordinates.
    func placedContours(_ p: Project, _ placements: [Placement]) -> [[Polyline]] {
        placements.map { pl in
            let d = p.drawing(pl.drawingID)!
            let m = pl.transform(for: d.bounds)
            return d.contours.map { $0.polyline.transformed(m) }
        }
    }

    /// True if `pt` lies in the material of a part made of these contours (even-odd).
    func inMaterial(_ pt: Vec2, _ contours: [Polyline]) -> Bool {
        contours.filter { $0.closed && $0.contains(pt) }.count % 2 == 1
    }

    /// Points along a polyline at most `step` apart.
    func samples(_ pl: Polyline, step: Double = 0.5) -> [Vec2] {
        var pts: [Vec2] = []
        let n = max(1, Int(pl.length / step))
        for i in 0..<n { pts.append(pl.point(atDistance: pl.length * Double(i) / Double(n))) }
        return pts
    }

    /// Checks sheet bounds, spacing and overlap of a nest result geometrically.
    func assertValidNest(_ p: Project, _ res: Nester.Result, file: StaticString = #filePath, line: UInt = #line) {
        let parts = placedContours(p, res.placements)
        let lo = p.nest.margin - 1e-6, hiX = p.sheet.width - p.nest.margin + 1e-6, hiY = p.sheet.height - p.nest.margin + 1e-6
        for c in parts.flatMap({ $0 }) {
            let b = c.bounds
            XCTAssertTrue(b.minX >= lo && b.minY >= lo && b.maxX <= hiX && b.maxY <= hiY,
                          "part outside the usable sheet: \(b)", file: file, line: line)
        }
        let boxes = parts.map { $0.reduce(Rect.empty) { $0.union($1.bounds) } }
        let gapTol = 0.05   // arc flattening in the raster
        for i in parts.indices {
            for j in parts.indices where j > i {
                guard boxes[i].expanded(by: p.nest.spacing).intersects(boxes[j]) else { continue }
                var minGap = Double.infinity
                for a in parts[i] {
                    for pt in samples(a) {
                        for b in parts[j] { minGap = min(minGap, b.distance(to: pt)) }
                    }
                }
                XCTAssertGreaterThanOrEqual(minGap, p.nest.spacing - gapTol,
                                            "parts \(i) and \(j) are \(minGap) mm apart", file: file, line: line)
                // neither lies inside the other's material
                XCTAssertFalse(inMaterial(parts[i][0].startPoint, parts[j]), "part \(i) is inside part \(j)", file: file, line: line)
                XCTAssertFalse(inMaterial(parts[j][0].startPoint, parts[i]), "part \(j) is inside part \(i)", file: file, line: line)
            }
        }
    }

    func testTrueShapeBeatsRectangularOnTriangles() {
        let rect = Nester.nest(triangleProject(.rectangular))
        let p = triangleProject(.trueShape)
        let ts = Nester.nest(p)
        XCTAssertEqual(rect.placements.count, 9)            // 3 × 3 bounding boxes
        // Pairs of triangles share their long edge: 2 pairs + 1 single fit per 100 mm column.
        XCTAssertGreaterThanOrEqual(ts.placements.count, 14, "true shape placed \(ts.placements.count)")
        XCTAssertEqual(ts.unplaced, 24 - ts.placements.count)
        XCTAssertGreaterThan(ts.utilization, rect.utilization)
        assertValidNest(p, ts)
    }

    func testSpacingAndBoundsMixedParts() {
        var p = Project()
        p.sheet.width = 500; p.sheet.height = 400
        p.nest.spacing = 5; p.nest.margin = 8; p.nest.rotationStep = 45
        let ell = Polyline(points: [Vec2(0, 0), Vec2(120, 0), Vec2(120, 30), Vec2(30, 30), Vec2(30, 90), Vec2(0, 90)], closed: true)
        p.drawings = [
            Drawing(name: "ell", contours: [Contour(polyline: ell, layer: "0"), Contour(polyline: circle(Vec2(15, 15), 5), layer: "0")], quantity: 6),
            Drawing(name: "disc", contours: [Contour(polyline: circle(.zero, 12), layer: "0")], quantity: 12),
        ]
        let res = Nester.nest(p)
        XCTAssertEqual(res.placements.count, 18)
        XCTAssertEqual(res.unplaced, 0)
        assertValidNest(p, res)
    }

    func testPartsNestInsideHolesAndAreCutFirst() {
        var p = Project()
        p.sheet.width = 260; p.sheet.height = 260
        p.nest.spacing = 4; p.nest.margin = 5
        let ring = Drawing(name: "ring", contours: [Contour(polyline: circle(.zero, 100), layer: "0"),
                                                    Contour(polyline: circle(.zero, 80), layer: "0")])
        let disc = Drawing(name: "disc", contours: [Contour(polyline: circle(.zero, 20), layer: "0")], quantity: 6)
        p.drawings = [ring, disc]
        let res = Nester.nest(p)
        XCTAssertEqual(res.placements.count, 7, "the discs only fit inside the ring")
        assertValidNest(p, res)

        p.placements = res.placements
        let ringPl = res.placements.first { $0.drawingID == ring.id }!
        let ringCentre = ringPl.placedBounds(for: ring.bounds).center
        let inside = res.placements.filter {
            $0.drawingID == disc.id && $0.placedBounds(for: disc.bounds).center.distance(to: ringCentre) < 80
        }
        XCTAssertGreaterThanOrEqual(inside.count, 1)

        // Every disc in the ring is cut before the ring's outer contour.
        let tp = ToolpathGenerator.generate(p)
        let ringOuter = tp.cuts.lastIndex { $0.placementID == ringPl.id && !$0.isHole }!
        for d in inside {
            let lastDiscCut = tp.cuts.lastIndex { $0.placementID == d.id }!
            XCTAssertLessThan(lastDiscCut, ringOuter)
        }
        // ...and before the ring's hole, which frees the slug the disc sits in.
        let ringHole = tp.cuts.firstIndex { $0.placementID == ringPl.id && $0.isHole }!
        for d in inside { XCTAssertLessThan(tp.cuts.lastIndex { $0.placementID == d.id }!, ringHole) }
    }

    func testPartsInHolesCanBeTurnedOff() {
        var p = Project()
        p.sheet.width = 600; p.sheet.height = 260
        p.nest.spacing = 4; p.nest.margin = 5; p.nest.partsInHoles = false
        let ring = Drawing(name: "ring", contours: [Contour(polyline: circle(.zero, 100), layer: "0"),
                                                    Contour(polyline: circle(.zero, 80), layer: "0")])
        let disc = Drawing(name: "disc", contours: [Contour(polyline: circle(.zero, 20), layer: "0")], quantity: 4)
        p.drawings = [ring, disc]
        let res = Nester.nest(p)
        XCTAssertEqual(res.placements.count, 5)
        let ringCentre = res.placements.first { $0.drawingID == ring.id }!.placedBounds(for: ring.bounds).center
        for d in res.placements where d.drawingID == disc.id {
            XCTAssertGreaterThan(d.placedBounds(for: disc.bounds).center.distance(to: ringCentre), 100 + 20)
        }
    }

    func testMarkingContoursAreNotHoles() {
        var p = Project()
        p.sheet.width = 200; p.sheet.height = 130
        p.nest.spacing = 4; p.nest.margin = 5
        let plate = Polyline(points: [Vec2(0, 0), Vec2(120, 0), Vec2(120, 120), Vec2(0, 120)], closed: true)
        let plateD = Drawing(name: "plate", contours: [Contour(polyline: plate, layer: "0"),
                                                       Contour(polyline: circle(Vec2(60, 60), 50), layer: "ETCH")])
        let disc = Drawing(name: "disc", contours: [Contour(polyline: circle(.zero, 10), layer: "0")], quantity: 3)
        p.add(plateD)        // adds the marking operation for the ETCH layer
        p.add(disc)
        let res = Nester.nest(p)
        let plateBox = res.placements.first { $0.drawingID == plateD.id }!.placedBounds(for: plateD.bounds)
        for d in res.placements where d.drawingID == disc.id {
            XCTAssertFalse(plateBox.intersects(d.placedBounds(for: disc.bounds)), "disc nested inside an etched circle")
        }
    }

    func testNoRotationKeepsOrientation() {
        var p = triangleProject(.trueShape)
        p.nest.rotationStep = 0
        let res = Nester.nest(p)
        XCTAssertFalse(res.placements.isEmpty)
        XCTAssertTrue(res.placements.allSatisfy { $0.rotation == 0 })
        assertValidNest(p, res)
    }

    func testCancel() {
        let res = Nester.nest(triangleProject(.trueShape)) { _ in false }
        XCTAssertTrue(res.cancelled)
    }

    func testLegacyNestSettingsDecode() throws {
        let off = try JSONDecoder().decode(NestSettings.self, from: Data(#"{"spacing":5,"margin":8,"allowRotation":false}"#.utf8))
        XCTAssertEqual(off.spacing, 5)
        XCTAssertEqual(off.margin, 8)
        XCTAssertEqual(off.rotationStep, 0)
        XCTAssertEqual(off.method, .trueShape)
        let on = try JSONDecoder().decode(NestSettings.self, from: Data(#"{"allowRotation":true}"#.utf8))
        XCTAssertEqual(on.rotationStep, 90)
        XCTAssertTrue(on.partsInHoles)

        var s = NestSettings()
        s.method = .rectangular; s.rotationStep = 45; s.gravity = .bottom; s.partsInHoles = false
        let back = try JSONDecoder().decode(NestSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }
}
