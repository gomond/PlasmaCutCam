import XCTest
@testable import CAMCore

final class SketchTests: XCTestCase {

    let square = Sketch.rectangle(Vec2(0, 0), Vec2(100, 50))

    func sketch(_ segs: [Segment], layer: String = "0") -> Sketch {
        var s = Sketch()
        s.add(segs, layer: layer)
        return s
    }

    /// 100 × 50 plate with an r10 hole at (50, 25), placed at (200, 300).
    func plateProject(rotation: Double = 0, mirrored: Bool = false) -> Project {
        var p = Project()
        let outer = Polyline(segments: square, closed: true)
        let hole = Polyline(segments: Sketch.circle(center: Vec2(50, 25), radius: 10), closed: true)
        let d = Drawing(name: "plate", contours: [Contour(polyline: outer, layer: "0"), Contour(polyline: hole, layer: "0")])
        p.drawings = [d]
        var pl = Placement(drawingID: d.id, position: Vec2(200, 300))
        pl.rotation = rotation
        pl.mirrored = mirrored
        p.placements = [pl]
        return p
    }

    func sheetPoint(_ p: Project, _ local: Vec2) -> Vec2 {
        p.placements[0].transform(for: p.drawings[0].bounds).apply(local)
    }

    // MARK: Round trip and saving

    func testRoundTripKeepsContours() {
        let p = plateProject()
        let s = Sketch(drawing: p.drawings[0])
        XCTAssertEqual(s.items.count, 4 + 2)
        let c = s.contours()
        XCTAssertEqual(c.count, 2)
        XCTAssertTrue(c.allSatisfy { $0.polyline.closed })
    }

    func testAddingGeometryKeepsPartsInPlace() {
        for (rot, mir) in [(0.0, false), (90.0, false), (270.0, true), (45.0, false)] {
            var p = plateProject(rotation: rot, mirrored: mir)
            let holeCentreBefore = sheetPoint(p, Vec2(50, 25))
            let cornerBefore = sheetPoint(p, Vec2(100, 50))
            // add a tab sticking out to the lower left: the drawing's origin moves
            var s = Sketch(drawing: p.drawings[0])
            s.add(Sketch.rectangle(Vec2(-30, -20), Vec2(0, 10)), layer: "0")
            let shift = p.replaceGeometry(of: p.drawings[0].id, with: s.contours())
            XCTAssertEqual(shift.x, -30, accuracy: 1e-9)
            XCTAssertEqual(shift.y, -20, accuracy: 1e-9)
            XCTAssertEqual(p.drawings[0].bounds.width, 130, accuracy: 1e-9)
            let holeCentreAfter = sheetPoint(p, Vec2(50, 25) - shift)
            let cornerAfter = sheetPoint(p, Vec2(100, 50) - shift)
            XCTAssertEqual(holeCentreAfter.distance(to: holeCentreBefore), 0, accuracy: 1e-6, "rotation \(rot) mirrored \(mir)")
            XCTAssertEqual(cornerAfter.distance(to: cornerBefore), 0, accuracy: 1e-6, "rotation \(rot) mirrored \(mir)")
        }
    }

    func testLeadEditsOnUntouchedContoursSurvive() throws {
        var p = plateProject(rotation: 90)
        p.drawings[0].setLeadStart(1, near: Vec2(50, 35))              // top of the hole
        p.drawings[0].setLeadPierce(1, at: Vec2(50, 28))
        p.drawings[0].setCutAsHole(0, false)                            // (outline already; just an edit to keep)
        let before = ToolpathGenerator.generate(p).cuts.first { $0.isHole }!
        var s = Sketch(drawing: p.drawings[0])
        s.add(Sketch.rectangle(Vec2(-30, -20), Vec2(0, 10)), layer: "0")   // changes the outline, not the hole
        p.replaceGeometry(of: p.drawings[0].id, with: s.contours())
        let d = p.drawings[0]
        let holeIndex = try XCTUnwrap(d.contours.firstIndex { $0.polyline.isCircle })
        XCTAssertNotNil(d.leadEdit(holeIndex)?.pierce, "hole's moved pierce point kept")
        let after = try XCTUnwrap(ToolpathGenerator.generate(p).cuts.first { $0.isHole })
        XCTAssertEqual(after.pierce.distance(to: before.pierce), 0, accuracy: 1e-6)
        XCTAssertEqual(after.contourStart.distance(to: before.contourStart), 0, accuracy: 1e-6)
    }

    func testScaledDrawingStaysScaled() {
        var p = plateProject()
        p.drawings[0].setScale(25.4)                                      // drawn in inches
        let w = p.drawings[0].bounds.width
        let s = Sketch(drawing: p.drawings[0])                            // edited in mm, as shown
        p.replaceGeometry(of: p.drawings[0].id, with: s.contours())
        XCTAssertEqual(p.drawings[0].bounds.width, w, accuracy: 1e-6)
        XCTAssertEqual(p.drawings[0].scale, 25.4)
    }

    // MARK: Queries

    func testComponentsAndOpenEnds() {
        var s = sketch(square)
        s.add(Sketch.circle(center: Vec2(200, 0), radius: 5), layer: "0")
        s.add([Segment(Vec2(300, 0), Vec2(310, 0)), Segment(Vec2(310, 0), Vec2(310, 10))], layer: "0")
        XCTAssertEqual(s.components().count, 3)
        XCTAssertEqual(s.connected(to: 1), [0, 1, 2, 3])
        let ends = s.openEnds()
        XCTAssertEqual(ends.count, 2)
        XCTAssertTrue(ends.contains { $0.distance(to: Vec2(300, 0)) < 1e-9 })
    }

    func testWindowSelection() {
        var s = sketch(square)                                            // 0 bottom, 1 right, 2 top, 3 left
        s.add(Sketch.circle(center: Vec2(50, 25), radius: 10), layer: "0")
        let r = Rect(minX: 30, minY: -10, maxX: 120, maxY: 40)
        XCTAssertEqual(s.indices(inWindow: r, crossing: false), [4, 5])  // only the circle is fully inside
        XCTAssertEqual(s.indices(inWindow: Rect(minX: 35, minY: 10, maxX: 65, maxY: 40), crossing: false), [4, 5])
        XCTAssertEqual(s.indices(inWindow: r, crossing: true), [0, 1, 4, 5])
    }

    func testHitPicksNearest() {
        let s = sketch(square)
        XCTAssertEqual(s.hit(Vec2(50, 1), tolerance: 2), 0)
        XCTAssertEqual(s.hit(Vec2(99, 25), tolerance: 2), 1)
        XCTAssertNil(s.hit(Vec2(50, 25), tolerance: 2))
    }

    // MARK: Snapping

    func testSnapping() {
        var s = sketch(square)
        s.add([Segment(Vec2(50, -20), Vec2(50, 80))], layer: "0")        // crosses bottom and top
        s.add(Sketch.circle(center: Vec2(200, 200), radius: 20), layer: "0")
        var o = Sketch.SnapOptions()
        o.grid = 5
        XCTAssertEqual(s.snap(Vec2(1, 1.5), radius: 3, options: o).kind, .end)
        XCTAssertEqual(s.snap(Vec2(1, 1.5), radius: 3, options: o).point, Vec2(0, 0))
        let x = s.snap(Vec2(51, 0.5), radius: 3, options: o)
        XCTAssertEqual(x.kind, .intersection)
        XCTAssertEqual(x.point.distance(to: Vec2(50, 0)), 0, accuracy: 1e-9)
        XCTAssertEqual(s.snap(Vec2(100.5, 24), radius: 3, options: o).kind, .mid)
        XCTAssertEqual(s.snap(Vec2(201, 199), radius: 3, options: o).kind, .center)
        let g = s.snap(Vec2(152, 63), radius: 3, options: o)
        XCTAssertEqual(g.kind, .grid)
        XCTAssertEqual(g.point, Vec2(150, 65))
        o.grid = nil
        XCTAssertEqual(s.snap(Vec2(152, 63), radius: 3, options: o).kind, .none)
    }

    // MARK: Edits

    func testTrimRemovesThePieceBetweenCrossings() {
        var s = sketch(square)
        s.add([Segment(Vec2(50, -20), Vec2(50, 80))], layer: "0")
        XCTAssertTrue(s.trim(at: Vec2(50, 70), tolerance: 1))             // the bit sticking out at the top
        XCTAssertTrue(s.trim(at: Vec2(50, -10), tolerance: 1))            // and at the bottom
        let vertical = s.items.filter { abs($0.seg.p0.x - 50) < 1e-9 && abs($0.seg.p1.x - 50) < 1e-9 }
        XCTAssertEqual(vertical.count, 1)
        XCTAssertEqual(vertical[0].seg.length, 50, accuracy: 1e-9)
        // trimming the top edge between the corner and the divider leaves the rest
        XCTAssertTrue(s.trim(at: Vec2(80, 50), tolerance: 1))
        XCTAssertFalse(s.items.contains { $0.seg.bounds.contains(Vec2(80, 50)) && $0.seg.distance(to: Vec2(80, 50)) < 1e-6 })
        XCTAssertTrue(s.items.contains { $0.seg.distance(to: Vec2(20, 50)) < 1e-6 })
        XCTAssertFalse(s.trim(at: Vec2(500, 500), tolerance: 1))
    }

    func testTrimArcBetweenLines() {
        var s = sketch(Sketch.circle(center: .zero, radius: 10))
        s.add([Segment(Vec2(-20, 5), Vec2(20, 5))], layer: "0")
        XCTAssertTrue(s.trim(at: Vec2(0, 10), tolerance: 1))              // cap of the circle above the line
        let arcs = s.items.filter { $0.seg.isArc }
        XCTAssertFalse(arcs.contains { $0.seg.distance(to: Vec2(0, 10)) < 1e-6 })
        XCTAssertTrue(arcs.contains { $0.seg.distance(to: Vec2(0, -10)) < 1e-6 })
    }

    func testJoinGapsClosesNearlyClosedOutline() {
        var segs = square
        segs[3] = Segment(Vec2(0, 50), Vec2(0, 0.4))                     // 0.4 mm gap at the origin
        var s = sketch(segs)
        XCTAssertEqual(s.openEnds().count, 2)
        XCTAssertEqual(s.joinGaps(maxGap: 0.2).total, 0, "gap bigger than the limit is left")
        XCTAssertEqual(s.joinGaps(maxGap: 0.5), Sketch.JoinResult(gaps: 1, toLines: 0))
        XCTAssertTrue(s.openEnds().isEmpty)
        let c = s.contours()
        XCTAssertEqual(c.count, 1)
        XCTAssertTrue(c[0].polyline.closed)
    }

    /// A flange outline like a bearing drawing's: a line that ends on a circle partway along one of its
    /// arcs has no second end to pair with, so Join splits the circle there.
    func testJoinConnectsEndsThatStopOnACircle() {
        let circle = Sketch.circle(center: .zero, radius: 20)
        let onCircle = Vec2.polar(20, .pi / 3)
        var s = sketch(circle + [Segment(onCircle, onCircle + Vec2(30, 0))])
        XCTAssertEqual(s.openEnds().count, 2, "the end on the circle and the far end")
        let r = s.joinGaps(maxGap: 0.5)
        XCTAssertEqual(r, Sketch.JoinResult(gaps: 0, toLines: 1))
        XCTAssertEqual(s.openEnds().count, 1, "only the far end is left loose")
        XCTAssertEqual(s.items.filter { $0.seg.isArc }.count, 3, "the arc it stopped on is split in two")
        XCTAssertTrue(s.items.contains { $0.seg.p0.distance(to: onCircle) < 1e-9 && $0.seg.isArc })
        let arcSweep = s.items.filter { $0.seg.isArc }.reduce(0) { $0 + abs($1.seg.arcGeom.sweep) }
        XCTAssertEqual(arcSweep, 2 * .pi, accuracy: 1e-9, "the circle keeps its shape")
    }

    func testJoinStaysOnOneLayer() {
        var s = Sketch()
        s.add(Sketch.circle(center: .zero, radius: 20), layer: "cut")
        s.add([Segment(Vec2(0, 0), Vec2(0, 20.3))], layer: "centre")         // centre line just short of the circle
        s.add([Segment(Vec2(30, 0), Vec2(30, 10))], layer: "cut")
        s.add([Segment(Vec2(30.3, 10), Vec2(40, 10))], layer: "centre")      // 0.3 mm from an end on another layer
        XCTAssertEqual(s.joinGaps(maxGap: 1).total, 0)
    }

    func testJoinSelectedOnlyJoinsTheSelectedLines() {
        // two outlines, each with a 0.4 mm gap
        var a = square
        a[3] = Segment(Vec2(0, 50), Vec2(0, 0.4))
        let b = square.map { Segment($0.p0 + Vec2(200, 0), $0.p1 + Vec2(200, 0)) }
        var bb = b
        bb[3] = Segment(Vec2(200, 50), Vec2(200, 0.4))
        var s = sketch(a + bb)
        let first = Set(0..<4)
        XCTAssertEqual(s.looseEndCount(among: first), 2)
        XCTAssertEqual(s.joinGaps(maxGap: 0.5, only: first), Sketch.JoinResult(gaps: 1, toLines: 0))
        XCTAssertEqual(s.openEnds().count, 2, "the other outline's gap is left alone")
        XCTAssertTrue(s.openEnds().allSatisfy { $0.x > 150 })
    }

    func testShortestJoinSaysHowBigTheGapIs() {
        // a cross of two centre lines: their ends are 10 mm from the other line, 14.1 mm from each other
        let s = sketch([Segment(Vec2(-10, 0), Vec2(10, 0)), Segment(Vec2(0, -10), Vec2(0, 10))])
        XCTAssertEqual(s.looseEndCount(), 4)
        XCTAssertEqual(s.shortestJoin() ?? 0, 10, accuracy: 1e-9)
        var t = s
        XCTAssertEqual(t.joinGaps(maxGap: 0.5).total, 0)
        XCTAssertNil(sketch(square).shortestJoin(), "a closed outline has nothing to join")
        XCTAssertNil(sketch([Segment(Vec2(0, 0), Vec2(10, 0))]).shortestJoin(), "a lone line has nothing to join to")
    }

    func testJoinReachesALineOrArcJustShortOfIt() {
        let circle = Sketch.circle(center: .zero, radius: 20)
        // a line stopping 0.3 mm short of the circle, and one stopping 0.3 mm short of the far line's middle
        var s = sketch(circle + [Segment(Vec2(-50, 0), Vec2(-20.3, 0)), Segment(Vec2(40, -10), Vec2(40, 10)),
                                 Segment(Vec2(60, 0), Vec2(40.3, 0))])
        XCTAssertEqual(s.joinGaps(maxGap: 0.2).total, 0, "too far for the limit")
        let r = s.joinGaps(maxGap: 0.5)
        XCTAssertEqual(r.toLines, 2)
        let ends = s.openEnds()
        XCTAssertFalse(ends.contains { $0.distance(to: Vec2(-20.3, 0)) < 0.01 })
        XCTAssertFalse(ends.contains { $0.distance(to: Vec2(40.3, 0)) < 0.01 })
        XCTAssertTrue(s.items.contains { !$0.seg.isArc && $0.seg.p1.distance(to: Vec2(-20, 0)) < 1e-6 && $0.seg.length < 0.31 },
                      "a 0.3 mm bridge to the circle")
        XCTAssertEqual(s.items.filter { !$0.seg.isArc && $0.seg.p0.x == 40 }.count, 2, "the vertical line is split at y = 0")
    }

    func testDeleteTinyPieces() {
        var s = sketch(square)
        s.add(Sketch.circle(center: Vec2(20, 20), radius: 0.3), layer: "0")
        s.add([Segment(Vec2(60, 20), Vec2(60.5, 20))], layer: "0")
        s.add(Sketch.circle(center: Vec2(50, 25), radius: 5), layer: "0")
        XCTAssertEqual(s.deleteTiny(maxSize: 1), 3)
        XCTAssertEqual(s.components().count, 2)
    }

    func testTransformAndCopy() {
        var s = sketch(square)
        s.add(Sketch.circle(center: Vec2(50, 25), radius: 10), layer: "0")
        let circle: Set<Int> = [4, 5]
        s.transform(circle, by: .translation(Vec2(10, 0)))
        XCTAssertEqual(s.items[4].seg.arcGeom.center.distance(to: Vec2(60, 25)), 0, accuracy: 1e-9)
        let copies = s.copy(circle, by: .translation(Vec2(0, 100)))
        XCTAssertEqual(copies, [6, 7])
        XCTAssertEqual(s.items[6].seg.arcGeom.center.distance(to: Vec2(60, 125)), 0, accuracy: 1e-9)
        // rotate the square 90° about its centre: becomes 50 wide, 100 tall
        let c = Vec2(50, 25)
        s.transform([0, 1, 2, 3], by: Affine.translation(-c).then(.rotation(.pi / 2)).then(.translation(c)))
        let b = s.bounds(of: [0, 1, 2, 3])
        XCTAssertEqual(b.width, 50, accuracy: 1e-9)
        XCTAssertEqual(b.height, 100, accuracy: 1e-9)
        // mirroring keeps arcs as arcs
        s.transform(circle, by: .scale(-1, 1))
        XCTAssertTrue(s.items[4].seg.isArc)
        XCTAssertEqual(s.items[4].seg.arcGeom.center.distance(to: Vec2(-60, 25)), 0, accuracy: 1e-9)
        s.delete(copies)
        XCTAssertEqual(s.items.count, 6)
    }

    func testShapes() throws {
        let a = try XCTUnwrap(Sketch.arc(Vec2(10, 0), through: Vec2(0, 10), Vec2(-10, 0)))   // top half, CCW
        XCTAssertEqual(a.arcGeom.center.distance(to: .zero), 0, accuracy: 1e-9)
        XCTAssertEqual(a.arcGeom.sweep, .pi, accuracy: 1e-9)
        XCTAssertEqual(a.point(at: 0.5).distance(to: Vec2(0, 10)), 0, accuracy: 1e-9)
        let b = try XCTUnwrap(Sketch.arc(Vec2(10, 0), through: Vec2(0, -10), Vec2(-10, 0)))  // bottom half, CW
        XCTAssertEqual(b.arcGeom.sweep, -.pi, accuracy: 1e-9)
        let big = try XCTUnwrap(Sketch.arc(Vec2(10, 0), through: Vec2(-10, 0), Vec2(0, -10)))  // 270° CCW
        XCTAssertEqual(big.arcGeom.sweep, 1.5 * .pi, accuracy: 1e-9)
        XCTAssertNil(Sketch.arc(Vec2(0, 0), through: Vec2(1, 1), Vec2(2, 2)))
        let c = Polyline(segments: Sketch.circle(center: Vec2(5, 5), radius: 3), closed: true)
        XCTAssertTrue(c.isCircle)
        XCTAssertEqual(abs(c.signedArea), .pi * 9, accuracy: 1e-6)
    }

    func testLayersAndContoursPerLayer() {
        var s = sketch(square)
        s.add(Sketch.circle(center: Vec2(50, 25), radius: 10), layer: "ETCH")
        XCTAssertEqual(s.layers, ["0", "ETCH"])
        s.setLayer([4, 5], to: "0")
        XCTAssertEqual(s.layers, ["0"])
        XCTAssertEqual(s.contours().count, 2)
    }

    // MARK: Circles

    func testFindsFullCirclesOnly() {
        var segs = square
        segs += Sketch.circle(center: Vec2(20, 25), radius: 5)
        segs += Sketch.circle(center: Vec2(70, 25), radius: 8)
        // a half circle (a slot end) is not a circle
        segs.append(Segment.arc(center: Vec2(50, 40), radius: 3, startAngle: 0, sweep: .pi))
        let s = sketch(segs)
        let cs = s.circles()
        XCTAssertEqual(cs.count, 2)
        XCTAssertEqual(cs.map(\.diameter).sorted(), [10, 16])
        // clicking one arc of a circle finds the whole circle
        XCTAssertEqual(s.circles(touching: [5]).first?.items.sorted(), [4, 5])
        XCTAssertEqual(s.circles(touching: [0, 1]), [])
    }

    func testResizeKeepsCentreAndIndices() {
        var s = sketch(square + Sketch.circle(center: Vec2(20, 25), radius: 5) + Sketch.circle(center: Vec2(70, 25), radius: 5))
        let before = s.items.count
        s.resize(s.circles(touching: [4]), diameter: 8.5)
        XCTAssertEqual(s.items.count, before)
        let cs = s.circles()
        XCTAssertEqual(cs.count, 2)
        let resized = cs.first { $0.items.contains(4) }!
        XCTAssertEqual(resized.diameter, 8.5, accuracy: 1e-9)
        XCTAssertEqual(resized.center.x, 20, accuracy: 1e-9)
        XCTAssertEqual(resized.center.y, 25, accuracy: 1e-9)
        XCTAssertEqual(cs.first { !$0.items.contains(4) }!.diameter, 10, accuracy: 1e-9)   // the other one is unchanged
        XCTAssertEqual(Array(s.items[0..<4].map(\.seg)), square)                         // and so is the outline
        // still one closed contour that cuts as a hole of the new size
        let hole = s.contours().map(\.polyline).first { $0.isCircle && abs($0.bounds.center.x - 20) < 1e-6 }
        XCTAssertEqual(hole?.bounds.width ?? 0, 8.5, accuracy: 1e-9)
    }

    func testCircleFromImportedDrawingResizes() {
        // a DXF circle comes in as a closed polyline of arcs; the editor's sketch splits it into items
        let p = plateProject()
        var s = Sketch(drawing: p.drawings[0])
        let c = s.circles()
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].diameter, 20, accuracy: 1e-9)
        s.resize(c, diameter: 12)
        XCTAssertEqual(s.circles()[0].diameter, 12, accuracy: 1e-9)
    }
}
