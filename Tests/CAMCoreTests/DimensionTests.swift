import XCTest
import CoreGraphics
@testable import CAMCore

final class DimensionTests: XCTestCase {

    func testPartDimensions() {
        let outer = Polyline(points: [Vec2(0, 0), Vec2(100, 0), Vec2(100, 50), Vec2(0, 50)], closed: true)
        let hole = Polyline(vertices: [Vertex(Vec2(30, 25), 1), Vertex(Vec2(10, 25), 1)], closed: true)   // Ø20 at (20, 25)
        let slot = Polyline(points: [Vec2(60, 20), Vec2(90, 20), Vec2(90, 30), Vec2(60, 30)], closed: true)
        let mark = Polyline(points: [Vec2(40, 40), Vec2(50, 40)], closed: false)
        let d = Drawing(name: "p", contours: [hole, outer, slot, mark].map { Contour(polyline: $0, layer: "0") }, scale: 2)
        let dims = SceneRenderer.dimensions(of: d)
        XCTAssertEqual(dims.width, 200, accuracy: 1e-9)    // the drawing's scale is applied
        XCTAssertEqual(dims.height, 100, accuracy: 1e-9)
        XCTAssertEqual(dims.holes.count, 2)                // the open mark is not a hole
        let round = dims.holes.first { $0.diameter != nil }
        XCTAssertEqual(round?.diameter ?? 0, 40, accuracy: 1e-9)
        XCTAssertEqual(round?.center.x ?? 0, 40, accuracy: 1e-9)
        XCTAssertEqual(round?.center.y ?? 0, 50, accuracy: 1e-9)
        let other = dims.holes.first { $0.diameter == nil }
        XCTAssertEqual(other?.size, Vec2(60, 20))
    }

    func testFormat() {
        XCTAssertEqual(SceneRenderer.formatDimension(115, units: .mm), "115")
        XCTAssertEqual(SceneRenderer.formatDimension(17.2, units: .mm), "17.2")
        XCTAssertEqual(SceneRenderer.formatDimension(8.4999, units: .mm), "8.5")
        XCTAssertEqual(SceneRenderer.formatDimension(25.4, units: .inch), "1")
        XCTAssertEqual(SceneRenderer.formatDimension(6.35, units: .inch), "0.25")
    }

    /// The overlay only draws: the job is unchanged and nothing of it reaches the G-code.
    func testOverlayDoesNotChangeJobOrGCode() throws {
        var p = Project()
        let outer = Polyline(points: [Vec2(0, 0), Vec2(100, 0), Vec2(100, 50), Vec2(0, 50)], closed: true)
        let d = Drawing(name: "p", contours: [Contour(polyline: outer, layer: "0")])
        p.drawings = [d]
        p.placements = [Placement(drawingID: d.id, position: Vec2(10, 10))]
        let before = try p.encoded()
        let tp = ToolpathGenerator.generate(p)
        let gcode = PostLibrary.post(id: p.machine.postID).generate(project: p, toolpath: tp)
        var o = SceneRenderer.Options()
        o.showDimensions = true
        let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        SceneRenderer(project: p, toolpath: tp, view: SceneRenderer.fit(Rect(minX: 0, minY: 0, maxX: 200, maxY: 100), in: CGSize(width: 400, height: 300)),
                      options: o).draw(in: ctx, size: CGSize(width: 400, height: 300))
        XCTAssertEqual(try p.encoded(), before)
        XCTAssertEqual(PostLibrary.post(id: p.machine.postID).generate(project: p, toolpath: ToolpathGenerator.generate(p)), gcode)
    }
}
