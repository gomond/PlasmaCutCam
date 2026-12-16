import XCTest
@testable import CAMCore

final class GCodeSyntaxTests: XCTestCase {
    typealias T = GCodeSyntax.Token

    /// The text each token covers, with its kind, so failures read as G-code.
    func spans(_ text: String) -> [String] {
        let ns = text as NSString
        return GCodeSyntax.tokens(in: text).map { t in
            "\(t.kind):\(ns.substring(with: NSRange(location: t.location, length: t.length)))"
        }
    }

    func testSetupTorchAndTHCWords() {
        XCTAssertEqual(spans("T112 M6"), ["setup:T112", "setup:M6"])
        XCTAssertEqual(spans("G200 F200 P3.8 D400 C1.5 V0 A0 O0 S0"), ["setup:G200"])
        XCTAssertEqual(spans("M3"), ["torch:M3"])
        XCTAssertEqual(spans("M03"), ["torch:M03"])
        XCTAssertEqual(spans("M5"), ["torch:M5"])
        XCTAssertEqual(spans("M667 F600"), ["thc:M667"])
        XCTAssertEqual(spans("M666"), ["thc:M666"])
    }

    func testModalCodesAndCutMovesStayPlain() {
        for line in ["G21", "G17", "G90", "G80", "G94", "M30", "G1 X10 Y20 F2280",
                     "G3 X30.849 Y33.395 I-1.649 J0.412", "G2 X1 Y1 I0 J1", "G38.2 Z-50 F200", "M67 E3 Q0"] {
            XCTAssertEqual(spans(line).filter { !$0.hasPrefix("z:") }, [], line)
        }
    }

    func testRapidLineWithZAndMachineCoordinates() {
        XCTAssertEqual(spans("G53 G0 Z0"), ["rapid:G53 G0 Z0", "setup:G53", "z:Z0"])
        XCTAssertEqual(spans("G0 Z15"), ["rapid:G0 Z15", "z:Z15"])
        XCTAssertEqual(spans("G00 X32.086 Y31.334"), ["rapid:G00 X32.086 Y31.334"])
        XCTAssertEqual(spans("G1 Z-1.5 F300"), ["z:Z-1.5"])
    }

    func testComments() {
        XCTAssertEqual(spans("(PlasmaCutCam  bracket  2026-12-16 12:41)"), ["comment:(PlasmaCutCam  bracket  2026-12-16 12:41)"])
        XCTAssertEqual(spans("G0 X1 Y2 (to pierce)"), ["rapid:G0 X1 Y2", "comment:(to pierce)"])
        XCTAssertEqual(spans("M5 ; torch off"), ["torch:M5", "comment:; torch off"])
        XCTAssertEqual(spans("(unclosed M3"), ["comment:(unclosed M3"], "M3 inside a comment is not the torch")
    }

    func testOffsetsCountUTF16AfterNonASCIIComments() {
        // Tool names contain an en dash; offsets must still land on the right characters.
        let text = "(Tool 2: 45A – 3 mm mild steel  kerf 1.5)\nM3\r\nM5\n"
        XCTAssertEqual(spans(text), ["comment:(Tool 2: 45A – 3 mm mild steel  kerf 1.5)", "torch:M3", "torch:M5"])
        let tokens = GCodeSyntax.tokens(in: text)
        XCTAssertEqual(tokens[1].location, ("(Tool 2: 45A – 3 mm mild steel  kerf 1.5)\n" as NSString).length)
    }

    func testLineNumbers() {
        XCTAssertEqual(spans("N10 M3"), ["lineNumber:N10", "torch:M3"])
    }

    func testPostedMassoJob() throws {
        var p = Project()
        let outer = Polyline(points: [Vec2(0, 0), Vec2(100, 0), Vec2(100, 50), Vec2(0, 50)], closed: true)
        let hole = Polyline(vertices: [Vertex(Vec2(60, 25), 1), Vertex(Vec2(40, 25), 1)], closed: true)
        let d = Drawing(name: "plate", contours: [Contour(polyline: outer, layer: "0"), Contour(polyline: hole, layer: "0")])
        p.drawings = [d]
        p.placements = [Placement(drawingID: d.id, position: Vec2(10, 10))]
        let text = PostLibrary.post(id: "masso-dthc").generate(project: p, toolpath: ToolpathGenerator.generate(p))
        let ns = text as NSString
        let tokens = GCodeSyntax.tokens(in: text)
        for t in tokens { XCTAssertLessThanOrEqual(t.location + t.length, ns.length) }
        let words = spans(text)
        XCTAssertEqual(words.filter { $0 == "torch:M3" }.count, 2)
        XCTAssertEqual(words.filter { $0 == "torch:M5" }.count, 2)
        XCTAssertGreaterThanOrEqual(words.filter { $0 == "thc:M667" }.count, 1)   // small holes are cut without THC
        XCTAssertEqual(words.filter { $0 == "thc:M666" }.count, 2, "M666 before every M5")
        XCTAssertTrue(words.contains("rapid:G53 G0 Z0"))
        XCTAssertTrue(words.contains("setup:T112"))
        // Every comment line is one comment token covering the whole line.
        for line in text.split(separator: "\n") where line.hasPrefix("(") {
            XCTAssertTrue(words.contains("comment:" + line), String(line))
        }
    }

    func testLargeProgramIsQuick() {
        let line = "G0 X123.456 Y78.9\nM3\nM667 F600\nG1 X200 Y78.9 F2280\nM666\nM5\nG0 Z15\n"
        let text = String(repeating: line, count: 20_000)       // 140,000 lines
        let start = Date()
        let tokens = GCodeSyntax.tokens(in: text)
        XCTAssertEqual(tokens.count, 20_000 * 7)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
    }
}
