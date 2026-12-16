import XCTest
@testable import CAMCore

/// Checks the MASSO DTHC post against MASSO's "Plasma POST Processor Requirements" (V5+).
final class MassoPostTests: XCTestCase {

    func project(holeRadius: Double = 10) -> Project {
        var p = Project()
        let outer = Polyline(points: [Vec2(0, 0), Vec2(100, 0), Vec2(100, 50), Vec2(0, 50)], closed: true)
        let hole = Polyline(vertices: [Vertex(Vec2(50 + holeRadius, 25), 1), Vertex(Vec2(50 - holeRadius, 25), 1)], closed: true)
        let d = Drawing(name: "plate", contours: [Contour(polyline: outer, layer: "0"), Contour(polyline: hole, layer: "0")])
        p.drawings = [d]
        p.placements = [Placement(drawingID: d.id, position: Vec2(10, 10))]
        p.machine.postID = "masso-dthc"
        return p
    }

    func gcode(_ p: Project) -> [String] {
        let tp = ToolpathGenerator.generate(p)
        return PostLibrary.post(id: "masso-dthc").generate(project: p, toolpath: tp)
            .split(separator: "\n").map(String.init)
    }

    func testDefaultPostIsMasso() {
        XCTAssertEqual(Project().machine.postID, "masso-dthc")
    }

    func testHeaderSelectsPlasmaToolAndG200BeforeFirstM3() throws {
        let lines = gcode(project())
        let t112 = try XCTUnwrap(lines.firstIndex(of: "T112 M6"))
        let g200 = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("G200 ") })
        let m3 = try XCTUnwrap(lines.firstIndex(of: "M3"))
        XCTAssertLessThan(t112, g200)
        XCTAssertLessThan(g200, m3)
        XCTAssertTrue(lines.contains("G21"))
        XCTAssertEqual(lines.last, "M30")
    }

    /// Before the first touch-off the Z work zero isn't the plate (after homing it is the top of travel),
    /// so the first Z move must be in machine coordinates, never `G0 Z<safe Z>`.
    func testTorchGoesToTopInMachineCoordinatesBeforeFirstTouchOff() throws {
        var p = project()
        p.machine.safeZ = 15
        let lines = gcode(p)
        let m3 = try XCTUnwrap(lines.firstIndex(of: "M3"))
        let zMoves = lines[..<m3].filter { $0.contains("Z") && !$0.hasPrefix("(") }
        XCTAssertEqual(zMoves, ["G53 G0 Z0"])
        let t112 = try XCTUnwrap(lines.firstIndex(of: "T112 M6"))
        XCTAssertLessThan(t112, try XCTUnwrap(lines.firstIndex(of: "G53 G0 Z0")))
        XCTAssertTrue(lines[m3...].contains("G0 Z15"), "after a touch-off, retracts use the safe Z above the plate")
    }

    func testG200Parameters() throws {
        var p = project()
        let ti = p.tools.firstIndex { $0.id == p.operations[0].toolID }!
        p.tools[ti].pierceHeight = 3.8
        p.tools[ti].cutHeight = 1.5
        p.tools[ti].pierceDelay = 0.4
        p.tools[ti].arcVoltage = 0
        p.machine.probeFeed = 200
        let g200 = try XCTUnwrap(gcode(p).first { $0.hasPrefix("G200 ") })
        XCTAssertEqual(g200, "G200 F200 P3.8 D400 C1.5 V0 A0 O0 S0")   // D in milliseconds
    }

    func testOhmicAndStopAfterPierce() throws {
        var p = project()
        p.machine.ohmicProbe = true
        p.machine.stopAfterPierceThickness = 6
        p.sheet.thickness = 3
        XCTAssertTrue(try XCTUnwrap(gcode(p).first { $0.hasPrefix("G200 ") }).hasSuffix("O1 S0"))
        p.sheet.thickness = 8
        XCTAssertTrue(try XCTUnwrap(gcode(p).first { $0.hasPrefix("G200 ") }).hasSuffix("O1 S1"))
    }

    func testCutSequenceHasNoProbingDwellOrZMovesWhileCutting() {
        var p = project()
        p.operations[0].smallHoleDiameter = 0      // THC on for every cut
        let lines = gcode(p)
        XCTAssertFalse(lines.contains { $0.hasPrefix("G31") || $0.hasPrefix("G38") || $0.hasPrefix("G4") || $0.hasPrefix("G92") })
        var cutting = false
        var cuts = 0
        for (k, l) in lines.enumerated() {
            if l == "M3" {
                cutting = true; cuts += 1
                XCTAssertTrue(lines[k + 1].hasPrefix("M667 F"), "M667 must follow M3")
                XCTAssertTrue(lines[k - 1].hasPrefix("G0 X"), "rapid to pierce point precedes M3")
            }
            if l == "M5" {
                XCTAssertEqual(lines[k - 1], "M666", "M666 must precede M5")
                XCTAssertTrue(lines[k + 1].hasPrefix("G0 Z"), "retract to safe Z after M5")
                cutting = false
            }
            if cutting { XCTAssertFalse(l.contains("Z"), "no Z words while cutting: \(l)") }
        }
        XCTAssertEqual(cuts, 2)
    }

    func testFirstFeedMoveAfterM667HasExplicitF() {
        let lines = gcode(project())
        for (k, l) in lines.enumerated() where l.hasPrefix("M667") {
            XCTAssertTrue(lines[k + 1].contains(" F"), "first cut move must restate feed: \(lines[k + 1])")
        }
    }

    func testSmallHoleRunsWithoutTHC() {
        var p = project(holeRadius: 5)             // 10 mm hole
        p.operations[0].smallHoleDiameter = 25
        p.machine.thcOffInSmallHoles = true
        let lines = gcode(p)
        XCTAssertEqual(lines.filter { $0.hasPrefix("M667") }.count, 1, "only the outer contour gets THC")
        XCTAssertEqual(lines.filter { $0 == "M666" }.count, 2, "M666 still precedes every M5")
    }

    func testInchOutput() throws {
        var p = project()
        p.units = .inch
        let lines = gcode(p)
        XCTAssertTrue(lines.contains("G20"))
        let g200 = try XCTUnwrap(lines.first { $0.hasPrefix("G200 ") })
        XCTAssertTrue(g200.contains("P0.1496"), g200)  // 3.8 mm
        XCTAssertTrue(g200.contains("D400"), g200)     // ms, unit independent
    }

    func testOldProjectFilesStillDecode() throws {
        // A machine section written before the THC/MASSO keys existed.
        let json = #"{"name":"old","machine":{"postID":"grbl","safeZ":20}}"#
        let p = try Project.decode(Data(json.utf8))
        XCTAssertEqual(p.machine.postID, "grbl")
        XCTAssertEqual(p.machine.safeZ, 20)
        XCTAssertEqual(p.machine.thcZFeed, 600)
        XCTAssertTrue(p.drawings.isEmpty)
    }
}
