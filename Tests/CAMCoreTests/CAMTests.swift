import XCTest
@testable import CAMCore

final class CAMTests: XCTestCase {

    func plateWithHole() -> Project {
        var p = Project()
        let outer = Polyline(points: [Vec2(0, 0), Vec2(100, 0), Vec2(100, 50), Vec2(0, 50)], closed: true)
        let hole = Polyline(vertices: [Vertex(Vec2(60, 25), 1), Vertex(Vec2(40, 25), 1)], closed: true) // r = 10
        let d = Drawing(name: "plate", contours: [Contour(polyline: outer, layer: "0"), Contour(polyline: hole, layer: "0")])
        p.drawings = [d]
        p.placements = [Placement(drawingID: d.id, position: Vec2(10, 10))]
        let toolID = p.operations[0].toolID!
        let ti = p.tools.firstIndex { $0.id == toolID }!
        p.tools[ti].kerf = 2
        p.operations[0].overcut = 0
        return p
    }

    /// Main contour of a cut (without leads).
    func mainContour(_ c: CutPath) -> Polyline {
        let segs = c.path.segments
        return Polyline(segments: Array(segs[c.leadInSegments..<(segs.count - c.leadOutSegments)]), closed: true)
    }

    func testKerfCompensationAndDirection() {
        let p = plateWithHole()
        let tp = ToolpathGenerator.generate(p)
        XCTAssertEqual(tp.cuts.count, 2)
        // hole first
        XCTAssertTrue(tp.cuts[0].isHole)
        XCTAssertFalse(tp.cuts[1].isHole)

        let hole = mainContour(tp.cuts[0])
        XCTAssertEqual(hole.bounds.width, 18, accuracy: 1e-6)       // r 10 - kerf/2
        XCTAssertTrue(hole.isCCW, "holes are cut counter-clockwise")

        let outer = mainContour(tp.cuts[1])
        XCTAssertEqual(outer.bounds.width, 102, accuracy: 1e-6)
        XCTAssertEqual(outer.bounds.height, 52, accuracy: 1e-6)
        XCTAssertFalse(outer.isCCW, "outer contours are cut clockwise")
        XCTAssertEqual(outer.bounds.minX, 9, accuracy: 1e-6)        // placed at x=10, minus kerf/2
    }

    func testLeadInStartsInWaste() {
        let p = plateWithHole()
        let tp = ToolpathGenerator.generate(p)
        let partArea = Rect(minX: 10, minY: 10, maxX: 110, maxY: 60)
        let outerPierce = tp.cuts[1].pierce
        XCTAssertFalse(partArea.contains(outerPierce), "outer lead-in must start outside the part")
        let holePierce = tp.cuts[0].pierce
        XCTAssertLessThan(holePierce.distance(to: Vec2(60, 35)), 10, "hole lead-in must start inside the hole")
    }

    func testSmallHoleSlowdown() {
        var p = plateWithHole()
        p.operations[0].smallHoleDiameter = 25
        p.operations[0].smallHoleFeedPercent = 50
        let tp = ToolpathGenerator.generate(p)
        let tool = p.tool(p.operations[0].toolID)!
        XCTAssertEqual(tp.cuts[0].feed, tool.feed * 0.5, accuracy: 1e-9)
        XCTAssertEqual(tp.cuts[1].feed, tool.feed, accuracy: 1e-9)
    }

    func testMirroredPlacementKeepsDirection() {
        var p = plateWithHole()
        p.placements[0].mirrored = true
        let tp = ToolpathGenerator.generate(p)
        XCTAssertTrue(mainContour(tp.cuts[0]).isCCW)
        XCTAssertFalse(mainContour(tp.cuts[1]).isCCW)
    }

    func testPostOutputInches() {
        var p = plateWithHole()
        p.units = .inch
        p.machine.postID = "generic-z"
        let tp = ToolpathGenerator.generate(p)
        let g = PostLibrary.post(id: "generic-z").generate(project: p, toolpath: tp)
        XCTAssertTrue(g.contains("G20"))
        XCTAssertTrue(g.contains("G3 ") || g.contains("G2 "))
        XCTAssertEqual(g.components(separatedBy: "\nM3\n").count - 1, 2)
        XCTAssertFalse(g.contains("{"), "unexpanded template variable")
        // safe Z 15 mm -> 0.5906 in
        XCTAssertTrue(g.contains("G0 Z0.5906"))
    }

    func testAllBuiltInPostsExpand() {
        let p = plateWithHole()
        let tp = ToolpathGenerator.generate(p)
        for post in PostProcessor.builtIns {
            let g = post.generate(project: p, toolpath: tp)
            XCTAssertFalse(g.contains("{"), "\(post.id) left an unexpanded variable")
            XCTAssertGreaterThan(g.count, 100)
        }
    }

    func testArcEndpointsConsistentInGCode() {
        // Every G2/G3 must have I/J so that |start-center| == |end-center|
        let p = plateWithHole()
        let tp = ToolpathGenerator.generate(p)
        let g = PostProcessor.genericZ.generate(project: p, toolpath: tp)
        var x = 0.0, y = 0.0
        for line in g.split(separator: "\n") {
            var vals: [Character: Double] = [:]
            for word in line.split(separator: " ") {
                if let c = word.first, let v = Double(word.dropFirst()) { vals[c] = v }
            }
            if line.hasPrefix("G2 ") || line.hasPrefix("G3 ") {
                let cx = x + vals["I"]!, cy = y + vals["J"]!
                let r0 = hypot(x - cx, y - cy), r1 = hypot(vals["X"]! - cx, vals["Y"]! - cy)
                XCTAssertEqual(r0, r1, accuracy: 0.002, "arc radius mismatch in: \(line)")
            }
            if line.hasPrefix("G0 ") || line.hasPrefix("G1 ") || line.hasPrefix("G2 ") || line.hasPrefix("G3 ") {
                if let nx = vals["X"] { x = nx }
                if let ny = vals["Y"] { y = ny }
            }
        }
    }

    func testDXFInchUnitsAndBulges() throws {
        let dxf = """
        0\nSECTION\n2\nHEADER\n9\n$INSUNITS\n70\n1\n0\nENDSEC\n0\nSECTION\n2\nENTITIES
        0\nLWPOLYLINE\n8\nCUT\n90\n4\n70\n1\n10\n0\n20\n0\n10\n2\n20\n0\n42\n1\n10\n2\n20\n1\n10\n0\n20\n1
        0\nCIRCLE\n8\nCUT\n10\n1\n20\n0.5\n40\n0.25
        0\nENDSEC\n0\nEOF\n
        """
        let res = try DXFImporter.importData(dxf.data(using: .utf8)!, chainTolerance: 0.05)
        XCTAssertEqual(res.contours.count, 2)
        let slot = res.contours.max { $0.polyline.bounds.width < $1.polyline.bounds.width }!.polyline
        XCTAssertEqual(slot.bounds.width, 2.5 * 25.4, accuracy: 1e-6)   // bulge adds a 0.5" half circle
        XCTAssertEqual(slot.bounds.height, 25.4, accuracy: 1e-6)
    }

    func testNesterFitsParts() {
        var p = plateWithHole()
        p.drawings[0].quantity = 20
        p.sheet.width = 500; p.sheet.height = 500
        let res = Nester.nest(p)
        XCTAssertEqual(res.placements.count + res.unplaced, 20)
        XCTAssertGreaterThanOrEqual(res.placements.count, 16)
        let d = p.drawings[0]
        let boxes = res.placements.map { $0.placedBounds(for: d.bounds) }
        for i in 0..<boxes.count {
            XCTAssertTrue(Rect(minX: 0, minY: 0, maxX: 500, maxY: 500).contains(boxes[i]))
            for j in (i + 1)..<boxes.count {
                XCTAssertFalse(boxes[i].expanded(by: -0.01).intersects(boxes[j].expanded(by: -0.01)), "overlap \(i) \(j)")
            }
        }
    }

    func testProjectRoundTrip() throws {
        let p = plateWithHole()
        let q = try Project.decode(p.encoded())
        XCTAssertEqual(q.drawings.count, 1)
        XCTAssertEqual(q.drawings[0].contours.count, 2)
        XCTAssertEqual(q.placements[0].position, p.placements[0].position)
    }

    func testGCodeFileNameGetsOneExtension() {
        let post = PostProcessor.massoDTHC
        func name(_ n: String) -> String { post.outputURL(for: URL(fileURLWithPath: "/tmp/" + n)).lastPathComponent }
        XCTAssertEqual(post.fileExtension, "nc")
        XCTAssertEqual(name("Job.nc"), "Job.nc")
        XCTAssertEqual(name("Job.nc.nc"), "Job.nc")
        XCTAssertEqual(name("Job.NC.nc"), "Job.NC")
        XCTAssertEqual(name("Job"), "Job.nc")
        XCTAssertEqual(name("Bearing Housing - Sketch1.nc.nc"), "Bearing Housing - Sketch1.nc")
        XCTAssertEqual(name("Job.tap"), "Job.tap", "an extension the user typed is kept")
        XCTAssertEqual(name("Rev 1.2"), "Rev 1.2", "a dotted name counts as having an extension")
    }
}

