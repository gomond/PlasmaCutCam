import XCTest
@testable import CAMCore

final class GeometryTests: XCTestCase {

    func circle(_ c: Vec2, _ r: Double) -> Polyline {
        Polyline(vertices: [Vertex(c + Vec2(r, 0), 1), Vertex(c - Vec2(r, 0), 1)], closed: true)
    }

    func rect(_ w: Double, _ h: Double) -> Polyline {
        Polyline(points: [Vec2(0, 0), Vec2(w, 0), Vec2(w, h), Vec2(0, h)], closed: true)
    }

    func testBulgeArcGeometry() {
        let s = Segment(Vec2(1, 0), Vec2(-1, 0), 1)  // CCW half circle
        let g = s.arcGeom
        XCTAssertEqual(g.center.x, 0, accuracy: 1e-12)
        XCTAssertEqual(g.center.y, 0, accuracy: 1e-12)
        XCTAssertEqual(g.radius, 1, accuracy: 1e-12)
        XCTAssertEqual(s.point(at: 0.5).y, 1, accuracy: 1e-12)
        XCTAssertEqual(s.length, .pi, accuracy: 1e-12)
    }

    func testAreaOfCircleAndRect() {
        XCTAssertEqual(circle(.zero, 2).signedArea, .pi * 4, accuracy: 1e-9)
        XCTAssertEqual(rect(10, 5).signedArea, 50, accuracy: 1e-9)
        XCTAssertEqual(rect(10, 5).reversed().signedArea, -50, accuracy: 1e-9)
    }

    func testOffsetCircle() {
        let out = Offsetter.offset(circle(.zero, 10), by: -1)  // outward for CCW
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].signedArea, .pi * 121, accuracy: 1e-6)
        let inn = Offsetter.offset(circle(.zero, 10), by: 1)
        XCTAssertEqual(inn.count, 1)
        XCTAssertEqual(inn[0].signedArea, .pi * 81, accuracy: 1e-6)
        XCTAssertTrue(Offsetter.offset(circle(.zero, 1), by: 2).isEmpty)
    }

    func testOffsetRectOutwardHasRoundCorners() {
        let out = Offsetter.offset(rect(10, 10), by: -1)
        XCTAssertEqual(out.count, 1)
        // 12x12 square minus the 4 corner squares plus 4 quarter circles
        XCTAssertEqual(out[0].signedArea, 100 + 40 + .pi, accuracy: 1e-6)
    }

    func testOffsetRectInward() {
        let out = Offsetter.offset(rect(10, 10), by: 1)
        XCTAssertEqual(out.count, 1)
        guard out.count == 1 else { return }
        XCTAssertEqual(out[0].signedArea, 64, accuracy: 1e-6)
    }

    func testDumbbellSplitsIntoTwo() {
        // two 20x20 squares joined by a 2 mm wide neck; inward offset 1.5 should split into 2 loops
        let pts = [Vec2(0, 0), Vec2(20, 0), Vec2(20, 9), Vec2(30, 9), Vec2(30, 0), Vec2(50, 0),
                   Vec2(50, 20), Vec2(30, 20), Vec2(30, 11), Vec2(20, 11), Vec2(20, 20), Vec2(0, 20)]
        let pl = Polyline(points: pts, closed: true)
        let out = Offsetter.offset(pl, by: 1.5)
        XCTAssertEqual(out.count, 2)
        for o in out { XCTAssertEqual(o.signedArea, 17 * 17, accuracy: 0.5) }  // small rounded bump at the neck
    }

    func testOffsetFlattenedCurveHole() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="120mm" height="80mm" viewBox="0 0 120 80">
          <path d="M 60 25 C 80 10, 100 30, 95 45 S 70 70, 60 55 Z"/>
        </svg>
        """
        let res = try SVGImporter.importData(svg.data(using: .utf8)!, chainTolerance: 0.05)
        XCTAssertEqual(res.contours.count, 1)
        var pl = res.contours[0].polyline
        XCTAssertTrue(pl.closed)
        if !pl.isCCW { pl = pl.reversed() }
        let area = pl.signedArea
        let inner = Offsetter.offset(pl, by: 0.75)
        XCTAssertEqual(inner.count, 1, "inward offset of curve failed")
        guard inner.count == 1 else { return }
        if let i = inner.first { XCTAssertLessThan(i.signedArea, area) }
        let outer = Offsetter.offset(pl, by: -0.75)
        XCTAssertEqual(outer.count, 1)
    }

    func testChainingLooseLines() {
        let pieces = [
            Polyline(points: [Vec2(0, 0), Vec2(10, 0)], closed: false),
            Polyline(points: [Vec2(10, 10), Vec2(10, 0.01)], closed: false),   // reversed + small gap
            Polyline(points: [Vec2(10, 10), Vec2(0, 10)], closed: false),
            Polyline(points: [Vec2(0, 0), Vec2(0, 10)], closed: false),
        ]
        let out = Chainer.chain(pieces, tolerance: 0.05)
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(out[0].closed)
        XCTAssertEqual(abs(out[0].signedArea), 100, accuracy: 0.1)
    }

    func testNestingDepth() {
        let outer = rect(100, 100)
        let hole = circle(Vec2(50, 50), 20)
        let island = circle(Vec2(50, 50), 5)
        let (depth, _) = Chainer.nestingDepths([outer, hole, island])
        XCTAssertEqual(depth, [0, 1, 2])
    }

    func testIntersections() {
        let a = Segment(Vec2(-2, 0), Vec2(2, 0))
        let c = Segment(Vec2(1, -0.5), Vec2(-1, -0.5), 1) // upper half circle centred at (0,-0.5)
        let hits = Segment.intersections(a, c)
        XCTAssertEqual(hits.count, 2)
        let l1 = Segment(Vec2(0, 0), Vec2(2, 2)), l2 = Segment(Vec2(0, 2), Vec2(2, 0))
        let h = Segment.intersections(l1, l2)
        XCTAssertEqual(h.count, 1)
        XCTAssertEqual(h[0].0, 0.5, accuracy: 1e-12)
    }
}
