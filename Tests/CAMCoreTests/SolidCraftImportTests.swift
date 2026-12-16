import XCTest
@testable import CAMCore

/// Imports small SolidCraft designs that the tests build with solidcraft-cli. Skipped when SolidCraft is not installed.
final class SolidCraftImportTests: XCTestCase {

    var dir: URL!

    override func setUpWithError() throws {
        guard SolidCraftImporter.findCLI() != nil else { throw XCTSkip("SolidCraft is not installed") }
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pcc-sc-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// Builds a design from command steps and saves it as name.sc.
    func design(_ name: String, _ steps: [[String: Any]]) throws -> URL {
        let cli = SolidCraftImporter.findCLI()!
        let script = dir.appendingPathComponent(name + ".json")
        let out = dir.appendingPathComponent(name + ".sc")
        try JSONSerialization.data(withJSONObject: ["commands": steps]).write(to: script)
        let p = Process()
        p.executableURL = cli
        p.arguments = ["run", script.path, "--save", out.path, "--quiet"]
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "solidcraft-cli could not build \(name)")
        return out
    }

    /// 100 × 50 × 6 plate at the origin with a Ø10 hole at (20, 35): off-centre, so a mirrored import shows.
    var plateSteps: [[String: Any]] {
        [["command": "solid.box", "params": ["length": 100, "width": 50, "height": 6, "corner": [0, 0, 0], "body_name": "Plate"]],
         ["command": "solid.hole", "params": ["position": [20, 35, 6], "diameter": 10]]]
    }

    func checkPlate(_ r: ImportResult, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.contours.count, 2, file: file, line: line)
        let all = r.contours.map(\.polyline.bounds).reduce(Rect.empty) { $0.union($1) }
        XCTAssertEqual(all.width, 100, accuracy: 1e-3, file: file, line: line)
        XCTAssertEqual(all.height, 50, accuracy: 1e-3, file: file, line: line)
        guard let hole = r.contours.map(\.polyline.bounds).min(by: { $0.width < $1.width }) else { return }
        XCTAssertEqual(hole.width, 10, accuracy: 1e-3, file: file, line: line)
        XCTAssertEqual(hole.center.x - all.minX, 20, accuracy: 1e-3, file: file, line: line)
        XCTAssertEqual(hole.center.y - all.minY, 35, accuracy: 1e-3, file: file, line: line)
    }

    func testPlateTopFaceAndNonPlateSkipped() throws {
        let url = try design("plate", plateSteps + [
            ["command": "solid.box", "params": ["length": 20, "width": 20, "height": 10, "corner": [200, 0, 0], "body_name": "Stepped"]],
            ["command": "solid.box", "params": ["length": 10, "width": 10, "height": 30, "corner": [205, 5, 10],
                                                "operation": "join", "targets": ["Stepped"]]],
        ])
        let parts = try Importer.importParts(url)
        XCTAssertEqual(parts.map(\.name), ["plate"])   // the stepped block is not a plate
        checkPlate(parts[0].result)
        XCTAssertTrue(parts[0].result.unitsNote.contains("+Z face, 6 mm thick"), parts[0].result.unitsNote)
        XCTAssertTrue(parts[0].result.warnings.contains { $0.contains("Stepped") })
    }

    func testBottomFaceIsNotMirrored() throws {
        // Chamfered top edges make the bottom face the largest, so it is the one exported (seen from below).
        let url = try design("bottom", plateSteps + [
            ["command": "solid.chamfer", "params": ["edges": [[50, 0, 6], [50, 50, 6], [0, 25, 6], [100, 25, 6]], "distance": 2]],
        ])
        let parts = try Importer.importParts(url)
        XCTAssertEqual(parts.count, 1)
        XCTAssertTrue(parts[0].result.unitsNote.contains("-Z face"), parts[0].result.unitsNote)
        checkPlate(parts[0].result)
    }

    func testSheetMetalFlatPattern() throws {
        let url = try design("bracket", [
            ["command": "solid.box", "params": ["length": 100, "width": 60, "height": 2, "corner": [0, 0, 0], "body_name": "Bracket"]],
            ["command": "sheet.recognize", "params": ["body": "Bracket", "new_rule": "Steel2"]],
            ["command": "sheet.flange", "params": ["edges": [[50, 60, 2]], "height": 30]],
            ["command": "solid.box", "params": ["length": 40, "width": 30, "height": 5, "corner": [0, 200, 0], "body_name": "Tab"]],
        ])
        let parts = try Importer.importParts(url)
        XCTAssertEqual(Set(parts.map(\.name)), ["bracket \u{2013} Bracket", "bracket \u{2013} Tab"])
        let bracket = try XCTUnwrap(parts.first { $0.name.hasSuffix("Bracket") }).result
        XCTAssertTrue(bracket.unitsNote.contains("flat pattern"))
        let b = bracket.contours.map(\.polyline.bounds).reduce(Rect.empty) { $0.union($1) }
        // Unfolded: 100 wide, and the 60 mm base plus the 30 mm flange less the bend's allowance (86.5 mm here).
        XCTAssertEqual(Swift.max(b.width, b.height), 100, accuracy: 1e-3)
        XCTAssertGreaterThan(Swift.min(b.width, b.height), 60 + 20)
        XCTAssertLessThan(Swift.min(b.width, b.height), 60 + 30)
    }
}

/// Face choice, without SolidCraft.
final class SolidCraftFaceTests: XCTestCase {

    func testPickFacePrefersUpwardTwin() {
        let up: [String: Any] = ["surface_type": "plane", "point": [0.0, 0, 6], "plane_normal": [0.0, 0, 1], "area": 100.0]
        let down: [String: Any] = ["surface_type": "plane", "point": [0.0, 0, 0], "plane_normal": [0.0, 0, -1], "area": 100.0]
        let side: [String: Any] = ["surface_type": "plane", "point": [0.0, 0, 3], "plane_normal": [1.0, 0, 0], "area": 50.0]
        let face = SolidCraftImporter.pickFace([down, side, up])
        XCTAssertEqual(face?.normal, [0, 0, 1])
        XCTAssertEqual(face?.facesNegative, false)
        XCTAssertEqual(SolidCraftImporter.pickFace([down, side])?.facesNegative, true)
    }
}
