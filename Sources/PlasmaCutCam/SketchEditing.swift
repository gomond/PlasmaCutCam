import Foundation
import AppKit
import CAMCore

/// Tools of the drawing editor.
enum SketchTool: String, CaseIterable, Identifiable {
    case select, line, rectangle, circle, arc, trim
    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: return "Select"
        case .line: return "Line"
        case .rectangle: return "Rectangle"
        case .circle: return "Circle"
        case .arc: return "Arc"
        case .trim: return "Trim"
        }
    }

    var key: String {
        switch self {
        case .select: return "V"
        case .line: return "L"
        case .rectangle: return "R"
        case .circle: return "C"
        case .arc: return "A"
        case .trim: return "T"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .circle: return "circle"
        case .arc: return "circle.bottomhalf.filled"
        case .trim: return "scissors"
        }
    }

    /// What to do next, given how many points of the shape have been clicked.
    func hint(points: Int) -> String {
        switch self {
        case .select:
            return "Click to select, drag a window (left to right: fully inside; right to left: touching), double-click for a whole contour. Drag to move, \u{2325}-drag to copy, \u{232B} to delete."
        case .line:
            return points == 0 ? "Click the start point, or type x,y and press Return."
                : "Click the next point, or type x,y · @dx,dy · a length. Return or Esc ends the line."
        case .rectangle:
            return points == 0 ? "Click the first corner, or type x,y." : "Click the opposite corner, or type @width,height."
        case .circle:
            return points == 0 ? "Click the centre, or type x,y." : "Click a point on the circle, or type the radius."
        case .arc:
            return ["Click the start of the arc.", "Click a point the arc passes through.", "Click the end of the arc."][Swift.min(points, 2)]
        case .trim:
            return "Click the part of a line or arc to remove. It is cut where other lines cross it."
        }
    }
}

extension AppModel {
    var editingDrawing: Drawing? { editingDrawingID.flatMap { project.drawing($0) } }

    /// The drawing "Edit Drawing" opens: the selected part's, else the one picked in the Parts tab.
    var drawingToEdit: UUID? {
        if let id = selection.first, let pl = project.placements.first(where: { $0.id == id }) { return pl.drawingID }
        if let d = selectedDrawing, project.drawing(d) != nil { return d }
        return project.drawings.count == 1 ? project.drawings[0].id : nil
    }

    func editSelectedDrawing() {
        if let id = drawingToEdit { beginEditing(id) }
    }

    func beginEditing(_ drawingID: UUID) {
        guard let d = project.drawing(drawingID) else { return }
        simStop()
        editLeads = false
        editingDrawingID = drawingID
        selectedDrawing = drawingID
        sketch = Sketch(drawing: d)
        sketchSelection = []
        sketchTool = .select
        sketchInput = ""
        sketchLayer = d.layers.first ?? "0"
        sketchCleanupNote = nil
        sketchFitRequest += 1
    }

    func endEditing() {
        editingDrawingID = nil
        sketchSelection = []
        sketchInput = ""
        sketchCursor = nil
        fitRequest += 1
    }

    /// Saves an edited sketch into the drawing (one undo step). Every copy on the sheet updates.
    /// Returns how far the drawing's coordinates moved (points held by the caller must move by minus this).
    @discardableResult
    func commitSketch(_ s: Sketch, select: Set<Int> = []) -> Vec2 {
        guard let id = editingDrawingID else { return .zero }
        sketchCleanupNote = nil
        breakUndoCoalescing()
        var s = s
        let shift = project.replaceGeometry(of: id, with: s.contours())
        if shift != .zero {
            // keep the sketch in the drawing's coordinates; the canvas shifts its view to match
            s.transform(Set(s.items.indices), by: .translation(-shift))
            sketchLastShift = shift
            sketchShiftEvent += 1
        }
        sketch = s
        sketchSelection = select.filter { s.items.indices.contains($0) }
        breakUndoCoalescing()
        return shift
    }

    /// After undo/redo: reload the sketch from the drawing, keeping the view on the same geometry.
    func sketchAfterUndo(from before: Project) {
        guard let id = editingDrawingID else { return }
        guard let d = project.drawing(id) else { endEditing(); return }
        if let oldPl = before.placements.first(where: { $0.drawingID == id }),
           let newPl = project.placements.first(where: { $0.drawingID == id }),
           let oldD = before.drawing(id) {
            // sheet position of the drawing origin tells how far its coordinates moved
            let mOld = oldPl.transform(for: oldD.bounds), mNew = newPl.transform(for: d.bounds)
            let shift = mNew.inverted.apply(mOld.apply(.zero)) * -1
            if shift.length > 1e-9 { sketchLastShift = shift; sketchShiftEvent += 1 }
        }
        sketch = Sketch(drawing: d)
        sketchSelection = []
        sketchCleanupNote = nil
    }

    // MARK: Selection commands

    func sketchSelectAll() { sketchSelection = Set(sketch.items.indices) }

    func sketchDelete() {
        guard !sketchSelection.isEmpty else { return }
        var s = sketch
        s.delete(sketchSelection)
        commitSketch(s)
    }

    func sketchMove(by d: Vec2, copy: Bool) {
        guard !sketchSelection.isEmpty, d.length > 0 else { return }
        var s = sketch
        if copy {
            let added = s.copy(sketchSelection, by: .translation(d))
            commitSketch(s, select: added)
        } else {
            s.transform(sketchSelection, by: .translation(d))
            commitSketch(s, select: movedIndices(sketchSelection, in: s))
        }
    }

    /// Rotates (degrees, counter-clockwise), mirrors or scales the selection about its centre.
    func sketchTransform(_ m: Affine) {
        guard !sketchSelection.isEmpty else { return }
        let c = sketch.bounds(of: sketchSelection).center
        var s = sketch
        s.transform(sketchSelection, by: Affine.translation(c * -1).then(m).then(.translation(c)))
        commitSketch(s, select: movedIndices(sketchSelection, in: s))
    }

    /// The full circles the selection touches (picking one arc of a circle counts).
    var selectedCircles: [Sketch.Circle] { sketch.circles(touching: sketchSelection) }

    /// Gives every selected circle the diameter `d` (mm), each about its own centre.
    func sketchResizeCircles(diameter d: Double) {
        let circles = selectedCircles
        guard !circles.isEmpty, d > 0 else { return }
        var s = sketch
        s.resize(circles, diameter: d)
        commitSketch(s, select: sketchSelection)
    }

    /// Selects every circle with the same diameter as the selected one(s).
    func sketchSelectCircles(diameter d: Double) {
        let tol = Swift.max(1e-3, d * 1e-6)
        sketchSelection = Set(sketch.circles().filter { abs($0.diameter - d) < tol }.flatMap(\.items))
    }

    func sketchSetLayer(_ layer: String) {
        guard !sketchSelection.isEmpty, !layer.isEmpty else { return }
        var s = sketch
        s.setLayer(sketchSelection, to: layer)
        commitSketch(s, select: sketchSelection)
        sketchLayer = layer
    }

    /// A transform keeps each piece in place in the list (arcs stay arcs), so the selection is unchanged.
    private func movedIndices(_ idx: Set<Int>, in s: Sketch) -> Set<Int> { idx.filter { s.items.indices.contains($0) } }

    // MARK: Clean-up

    /// Join: on the selected lines if any are selected, else on the whole drawing.
    func sketchJoinGaps(maxGap: Double) {
        let only = sketchSelection.isEmpty ? nil : sketchSelection
        let scope = only == nil ? "The drawing" : "The selected lines"
        let limit = "\(fmtLen(maxGap)) \(project.units.label)"
        var s = sketch
        let r = s.joinGaps(maxGap: maxGap, only: only)
        guard r.total > 0 else {
            let loose = sketch.looseEndCount(among: only)
            if loose == 0 {
                sketchCleanupNote = "Nothing to join: \(scope.lowercased()) \(only == nil ? "has" : "have") no loose ends (red dots)."
            } else if let d = sketch.shortestJoin(among: only) {
                sketchCleanupNote = "Nothing joined. \(scope) \(only == nil ? "has" : "have") \(loose) loose end\(loose == 1 ? "" : "s"), "
                    + "but the closest is \(fmtLen(d)) \(project.units.label) from anything it could join to, more than the \(limit) limit. "
                    + "Make “Join gaps up to” bigger to join it. Centre lines and other lines that aren't part of an outline always have loose ends: delete them if they shouldn't be cut."
            } else {
                sketchCleanupNote = "Nothing joined. \(scope) \(only == nil ? "has" : "have") \(loose) loose end\(loose == 1 ? "" : "s") "
                    + "with nothing on the same layer to join to. Lines that aren't part of an outline, like centre lines, can be deleted if they shouldn't be cut."
            }
            NSSound.beep()
            return
        }
        commitSketch(s)
        var done: [String] = []
        if r.gaps > 0 { done.append("closed \(r.gaps) gap\(r.gaps == 1 ? "" : "s")") }
        if r.toLines > 0 { done.append("connected \(r.toLines) end\(r.toLines == 1 ? "" : "s") to the line or arc \(r.toLines == 1 ? "it stops" : "they stop") on") }
        let text = done.joined(separator: " and ")
        let left = sketch.openEnds().count
        sketchCleanupNote = text.prefix(1).uppercased() + text.dropFirst() + "."
            + (left == 0 ? " No loose ends are left." : " \(left) loose end\(left == 1 ? " is" : "s are") left (red dots).")
    }

    func sketchDeleteTiny(maxSize: Double) {
        var s = sketch
        let n = s.deleteTiny(maxSize: maxSize)
        if n > 0 { commitSketch(s) } else { NSSound.beep() }
        sketchCleanupNote = n == 0 ? "Nothing smaller than \(fmtLen(maxSize)) \(project.units.label) found."
                         : "Deleted \(n) line\(n == 1 ? "" : "s")/arc\(n == 1 ? "" : "s") from tiny pieces."
    }

    // MARK: Typed coordinates

    /// Reads what was typed while drawing: "x,y" (absolute), "@dx,dy" (from the last point) or one number
    /// (a length from the last point towards the cursor, or a circle's radius). Returns the point to use.
    func pointFromTypedInput(_ text: String, last: Vec2?, cursor: Vec2?, circleCentre: Vec2?) -> Vec2? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")
        guard !t.isEmpty else { return nil }
        let f = project.units.factor     // typed values are in the job's units
        if t.hasPrefix("@") {
            let parts = t.dropFirst().split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { return nil }
            return (last ?? .zero) + Vec2(parts[0] * f, parts[1] * f)
        }
        let parts = t.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        if parts.count == 2, let x = parts[0], let y = parts[1] { return Vec2(x * f, y * f) }
        if parts.count == 1, let d = parts[0], d > 0 {
            if let c = circleCentre { return c + Vec2(d * f, 0) }
            guard let last else { return nil }
            var dir = Vec2(1, 0)
            if let cur = cursor, cur.distance(to: last) > 1e-9 { dir = (cur - last).normalized }
            return last + dir * (d * f)
        }
        return nil
    }
}
