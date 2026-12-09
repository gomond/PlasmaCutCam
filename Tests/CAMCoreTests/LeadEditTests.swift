import XCTest
@testable import CAMCore

final class LeadEditTests: XCTestCase {

    /// 100 × 50 plate with an r10 hole at (50, 25); kerf 2, no overcut.
    func plate() -> Project {
        var p = Project()
        let outer = Polyline(points: [Vec2(0, 0), Vec2(100, 0), Vec2(100, 50), Vec2(0, 50)], closed: true)
        let hole = Polyline(vertices: [Vertex(Vec2(60, 25), 1), Vertex(Vec2(40, 25), 1)], closed: true)
        let d = Drawing(name: "plate", contours: [Contour(polyline: outer, layer: "0"), Contour(polyline: hole, layer: "0")])
        p.drawings = [d]
        p.placements = [Placement(drawingID: d.id, position: Vec2(10, 10))]
        let ti = p.tools.firstIndex { $0.id == p.operations[0].toolID }!
        p.tools[ti].kerf = 2
        p.operations[0].overcut = 0
        return p
    }

    func outerCut(_ tp: Toolpath) -> CutPath { tp.cuts.first { !$0.isHole && $0.kind == .cut }! }

    func testMovedStartPoint() {
        var p = plate()
        p.drawings[0].setLeadStart(0, near: Vec2(100, 40))          // right edge, 40 up
        let tp = ToolpathGenerator.generate(p)
        let c = outerCut(tp)
        XCTAssertEqual(c.contour, 0)
        XCTAssertTrue(c.leadEdited)
        // placement offset (10,10) + kerf/2 outside the right edge
        XCTAssertEqual(c.contourStart.x, 111, accuracy: 1e-6)
        XCTAssertEqual(c.contourStart.y, 50, accuracy: 1e-6)
        XCTAssertGreaterThan(c.pierce.x, 111, "lead-in stays in the waste outside the part")
        XCTAssertTrue(tp.warnings.isEmpty, "\(tp.warnings)")
    }

    func testMovedStartFollowsRotation() {
        var p = plate()
        p.drawings[0].setLeadStart(0, near: Vec2(100, 40))
        p.placements[0].rotation = 90
        let tp = ToolpathGenerator.generate(p)
        let c = outerCut(tp)
        // rotated 90° CCW the right edge becomes the top edge: point (100,40) -> x = 50-40, top
        let m = p.placements[0].transform(for: p.drawings[0].bounds)
        let expected = m.apply(Vec2(100, 40))
        XCTAssertEqual(c.contourStart.x, expected.x, accuracy: 1e-6)
        XCTAssertEqual(c.contourStart.y, expected.y + 1, accuracy: 1e-6)   // kerf/2 outward (up)
    }

    func testMovedPierceMakesStraightLeadIn() {
        var p = plate()
        p.drawings[0].setLeadStart(0, near: Vec2(0, 25))             // left edge
        p.drawings[0].setLeadPierce(0, at: Vec2(-8, 30))
        let tp = ToolpathGenerator.generate(p)
        let c = outerCut(tp)
        XCTAssertEqual(c.pierce.x, 2, accuracy: 1e-9)                // 10 - 8
        XCTAssertEqual(c.pierce.y, 40, accuracy: 1e-9)               // 10 + 30
        XCTAssertEqual(c.leadInSegments, 1)
        XCTAssertFalse(c.path.segment(0).isArc)
        XCTAssertEqual(c.contourStart.x, 9, accuracy: 1e-6)          // left edge, kerf/2 outside
        XCTAssertEqual(c.contourStart.y, 35, accuracy: 1e-6)
        XCTAssertFalse(c.leadProblem)
        XCTAssertTrue(tp.warnings.isEmpty, "\(tp.warnings)")
    }

    func testPierceInsideThePartIsFlagged() {
        var p = plate()
        p.drawings[0].setLeadStart(0, near: Vec2(0, 25))
        p.drawings[0].setLeadPierce(0, at: Vec2(20, 25))             // in the material
        let tp = ToolpathGenerator.generate(p)
        XCTAssertTrue(outerCut(tp).leadProblem)
        XCTAssertTrue(tp.warnings.contains { $0.contains("moved pierce point") })
    }

    func testHoleLeadCanBeMoved() {
        var p = plate()
        p.drawings[0].setLeadStart(1, near: Vec2(50, 35))            // top of the hole
        p.drawings[0].setLeadPierce(1, at: Vec2(50, 28))             // just above centre, inside the hole
        let tp = ToolpathGenerator.generate(p)
        let h = tp.cuts.first { $0.isHole }!
        XCTAssertEqual(h.contour, 1)
        XCTAssertEqual(h.pierce.y, 38, accuracy: 1e-9)
        XCTAssertEqual(h.contourStart.x, 60, accuracy: 1e-6)
        XCTAssertEqual(h.contourStart.y, 44, accuracy: 1e-6)         // r10 - kerf/2 = 9 above centre (35)
        XCTAssertFalse(h.leadProblem)
    }

    func testResetAndCopiesShareEdits() {
        var p = plate()
        p.placements.append(Placement(drawingID: p.drawings[0].id, position: Vec2(200, 10)))
        p.drawings[0].setLeadStart(0, near: Vec2(100, 40))
        let tp = ToolpathGenerator.generate(p)
        let outers = tp.cuts.filter { !$0.isHole }
        XCTAssertEqual(outers.count, 2)
        XCTAssertEqual(Set(outers.map { ($0.contourStart.x - 101).rounded() }), [10, 200])
        p.drawings[0].resetLeads()
        XCTAssertTrue(p.drawings[0].leadEdits.isEmpty)
        XCTAssertFalse(ToolpathGenerator.generate(p).cuts.contains { $0.leadEdited })
    }

    func testLeadEditsSaveAndOldFilesLoad() throws {
        var p = plate()
        p.drawings[0].setLeadStart(0, near: Vec2(100, 40))
        p.drawings[0].setLeadPierce(0, at: Vec2(110, 40))
        let back = try Project.decode(p.encoded())
        XCTAssertEqual(back.drawings[0].leadEdits, p.drawings[0].leadEdits)
        XCTAssertEqual(back.drawings[0].editedPierce(0)!.x, 110, accuracy: 1e-9)

        // a project saved before lead edits existed
        var json = try JSONSerialization.jsonObject(with: p.encoded()) as! [String: Any]
        var drawings = json["drawings"] as! [[String: Any]]
        drawings[0].removeValue(forKey: "leadEdits")
        json["drawings"] = drawings
        let old = try Project.decode(JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(old.drawings[0].leadEdits.isEmpty)
        XCTAssertEqual(old.drawings[0].bounds.width, 100, accuracy: 1e-9)
    }

    func testEditsScaleWithTheDrawing() {
        var p = plate()
        p.drawings[0].setLeadPierce(0, at: Vec2(-8, 30))
        p.drawings[0].setScale(2)
        XCTAssertEqual(p.drawings[0].editedPierce(0)!.x, -16, accuracy: 1e-9)
        XCTAssertEqual(p.drawings[0].editedPierce(0)!.y, 60, accuracy: 1e-9)
    }
}

/// Outlines that came in open because a line was drawn twice, and holes cut on the waste side.
final class CutoutSideTests: XCTestCase {

    /// 200 × 100 plate whose left edge is drawn twice (once in each direction) plus an r20 hole.
    let duplicatedEdgeDXF = """
    0\nSECTION\n2\nENTITIES
    0\nCIRCLE\n8\n0\n10\n100\n20\n50\n40\n20
    0\nLINE\n8\n0\n10\n0\n20\n0\n11\n200\n21\n0
    0\nLINE\n8\n0\n10\n200\n20\n0\n11\n200\n21\n100
    0\nLINE\n8\n0\n10\n200\n20\n100\n11\n0\n21\n100
    0\nLINE\n8\n0\n10\n0\n20\n100\n11\n0\n21\n0
    0\nLINE\n8\n0\n10\n0\n20\n0\n11\n0\n21\n100
    0\nCIRCLE\n8\n0\n10\n100\n20\n50\n40\n20
    0\nENDSEC\n0\nEOF\n
    """

    func project(_ contours: [Contour]) -> Project {
        var p = Project()
        let d = Drawing(name: "plate", contours: contours)
        p.drawings = [d]
        p.placements = [Placement(drawingID: d.id, position: Vec2(10, 10))]
        return p
    }

    func testDuplicatedLinesStillCloseTheOutline() throws {
        let res = try DXFImporter.importData(duplicatedEdgeDXF.data(using: .utf8)!, chainTolerance: 0.05)
        XCTAssertEqual(res.contours.count, 2, "duplicate circle and duplicate edge are dropped")
        XCTAssertTrue(res.contours.allSatisfy { $0.polyline.closed })
        let tp = ToolpathGenerator.generate(project(res.contours))
        let hole = try XCTUnwrap(tp.cuts.first { $0.isHole })
        // the hole's lead-in starts inside the hole (the waste), not in the plate
        XCTAssertLessThan(hole.pierce.distance(to: Vec2(110, 60)), 20)
        XCTAssertEqual(tp.cuts.filter { !$0.isHole }.count, 1)
        XCTAssertTrue(tp.warnings.isEmpty, "\(tp.warnings)")
    }

    func testSavedJobWithOpenOutlineIsRepairedOnLoad() throws {
        // what older versions stored: the loop, then the duplicate edge walked back up
        let broken = Polyline(points: [Vec2(0, 0), Vec2(200, 0), Vec2(200, 100), Vec2(0, 100), Vec2(0, 0), Vec2(0, 100)],
                              closed: false)
        let circle = Polyline(vertices: [Vertex(Vec2(120, 50), 1), Vertex(Vec2(80, 50), 1)], closed: true)
        var p = project([Contour(polyline: circle, layer: "0"), Contour(polyline: broken, layer: "0")])
        p.drawings[0].setLeadStart(0, near: Vec2(100, 70))
        XCTAssertTrue(ToolpathGenerator.generate(p).cuts.contains { !$0.isHole && !$0.path.closed && $0.leadInSegments == 0 },
                      "before: the outline is cut as an open path")

        let loaded = try Project.decode(p.encoded())
        let d = loaded.drawings[0]
        XCTAssertEqual(d.contours.count, 2)
        XCTAssertTrue(d.contours.allSatisfy { $0.polyline.closed })
        XCTAssertEqual(d.leadEdits.first?.contour, 0, "lead edit still points at the circle")
        let tp = ToolpathGenerator.generate(loaded)
        let hole = try XCTUnwrap(tp.cuts.first { $0.isHole })
        XCTAssertEqual(hole.contourStart.x, 110, accuracy: 1e-6)            // top of the hole (moved start kept)
        let kerf = loaded.tools.first { $0.id == loaded.operations[0].toolID }!.kerf
        XCTAssertEqual(hole.contourStart.y, 60 + 20 - kerf / 2, accuracy: 1e-6)   // top of the hole, kerf inside
        XCTAssertLessThan(hole.pierce.distance(to: Vec2(110, 60)), 20)
        XCTAssertNotNil(tp.cuts.first { !$0.isHole && $0.leadInSegments > 0 })
    }

    func testForceCutAsHoleOrOutline() throws {
        // a lone circle is a part outline: lead-in outside
        let circle = Polyline(vertices: [Vertex(Vec2(40, 20), 1), Vertex(Vec2(0, 20), 1)], closed: true)
        var p = project([Contour(polyline: circle, layer: "0")])
        let centre = Vec2(30, 30)
        var c = try XCTUnwrap(ToolpathGenerator.generate(p).cuts.first)
        XCTAssertFalse(c.isHole)
        XCTAssertGreaterThan(c.pierce.distance(to: centre), 20)

        p.drawings[0].setCutAsHole(0, true)
        c = try XCTUnwrap(ToolpathGenerator.generate(p).cuts.first)
        XCTAssertTrue(c.isHole)
        XCTAssertLessThan(c.pierce.distance(to: centre), 20, "lead-in inside")
        XCTAssertLessThan(c.contourStart.distance(to: centre), 20, "kerf inside")

        p.drawings[0].setCutAsHole(0, nil)
        XCTAssertTrue(p.drawings[0].leadEdits.isEmpty)
        XCTAssertFalse(ToolpathGenerator.generate(p).cuts.first!.isHole)
    }

    func testChangingSideDropsAMovedPierce() {
        let circle = Polyline(vertices: [Vertex(Vec2(40, 20), 1), Vertex(Vec2(0, 20), 1)], closed: true)
        var d = Drawing(name: "c", contours: [Contour(polyline: circle, layer: "0")])
        d.setLeadPierce(0, at: Vec2(50, 20))
        d.setCutAsHole(0, true)
        XCTAssertNil(d.leadEdit(0)?.pierce)
        XCTAssertEqual(d.leadEdit(0)?.hole, true)
    }

    func testMovingTheStartDropsAFreePierce() {
        let circle = Polyline(vertices: [Vertex(Vec2(40, 20), 1), Vertex(Vec2(0, 20), 1)], closed: true)
        var d = Drawing(name: "c", contours: [Contour(polyline: circle, layer: "0")])
        d.setLeadStart(0, near: Vec2(20, 0))
        d.setLeadPierce(0, at: Vec2(20, -10))
        d.setLeadStart(0, near: Vec2(20, 40))
        XCTAssertNil(d.leadEdit(0)?.pierce)
        XCTAssertEqual(d.editedStart(0)!.y, 40, accuracy: 1e-9)
    }

    func testPierceOffTheSheetWarns() {
        let circle = Polyline(vertices: [Vertex(Vec2(40, 20), 1), Vertex(Vec2(0, 20), 1)], closed: true)
        var p = project([Contour(polyline: circle, layer: "0")])
        p.drawings[0].setLeadStart(0, near: Vec2(20, 0))
        p.drawings[0].setLeadPierce(0, at: Vec2(20, -15))                  // 5 mm below the sheet
        XCTAssertTrue(ToolpathGenerator.generate(p).warnings.contains { $0.contains("off the sheet") })
    }
}
