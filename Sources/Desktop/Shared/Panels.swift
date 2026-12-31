import Foundation
import Observation
import CAMCore

// The sidebar forms, row for row as in the Mac's PartsPanel, OperationsPanel, ToolsPanel, JobPanel
// and DrawingEditPanel.

/// Values typed in the sidebars that aren't part of the job.
@Observable
final class PanelState {
    // drawing editor
    var moveX = 10.0
    var moveY = 0.0
    var angle = 90.0
    var factor = 1.0
    var diameter = 10.0
    /// The selection `diameter` was last filled in for: a new selection shows its circles' size.
    var diameterFor: Set<Int> = []
    var gapMax = 0.5
    var tinyMax = 1.0
    var newLayer = ""
    // tools
    var savedNote: String?
}

extension AppModel {
    func withDrawing(_ id: UUID, _ f: (inout Drawing) -> Void) {
        guard let i = project.drawings.firstIndex(where: { $0.id == id }) else { return }
        f(&project.drawings[i])
    }
    func withOperation(_ id: UUID, _ f: (inout CAMCore.Operation) -> Void) {
        guard let i = project.operations.firstIndex(where: { $0.id == id }) else { return }
        f(&project.operations[i])
    }
    func withTool(_ id: UUID, _ f: (inout Tool) -> Void) {
        guard let i = project.tools.firstIndex(where: { $0.id == id }) else { return }
        f(&project.tools[i])
    }
    func withPlacement(_ id: UUID, _ f: (inout Placement) -> Void) {
        guard let i = project.placements.firstIndex(where: { $0.id == id }) else { return }
        f(&project.placements[i])
    }
}

struct Sidebar {
    let model: AppModel
    let state: PanelState

    var units: Units { model.project.units }
    var digits: Int { units == .mm ? 2 : 4 }

    /// A length stored in mm, shown in the job's units.
    func length(_ label: String, _ mm: Double, key: String? = nil, feed: Bool = false, suffix: String? = nil,
                button: FormButton? = nil, _ set: @escaping (Double) -> Void) -> FormRow {
        let f = units.factor
        return .number(label, mm / f, digits: digits, suffix: suffix ?? (feed ? units.feedLabel : units.label), key: key, button: button) { set($0 * f) }
    }

    // MARK: Parts

    func parts() -> [FormRow] {
        let p = model.project
        var rows: [FormRow] = []
        rows.append(.buttons([
            FormButton("Import DXF / SVG\u{2026}", tip: "Import drawings (Ctrl+I). You can also drop files onto the sheet.") { model.importDrawingPanel() },
            FormButton("Nest", enabled: !p.drawings.isEmpty && model.nestProgress == nil, tip: "Lay out all parts (quantity of each) on the sheet") { model.nest() },
        ], key: "parts-top"))
        if p.drawings.isEmpty {
            rows.append(.note("Import a DXF or SVG drawing, or drop files onto the sheet."))
        }
        for d in p.drawings {
            let id = d.id
            let n = p.placements.filter { $0.drawingID == id }.count
            rows.append(FormRow(key: "\(id):head", kind: .header("\(d.name)   (\(n) placed)")))
            rows.append(FormRow(key: "\(id):size", kind: .value("Size", "\(model.fmtLen(d.bounds.width)) \u{00D7} \(model.fmtLen(d.bounds.height)) \(units.label)", warn: false)))
            let open = d.openContourCount
            rows.append(FormRow(key: "\(id):contours", kind: .value("Contours", "\(d.contours.count)" + (open > 0 ? "  (\(open) open)" : ""), warn: open > 0)))
            rows.append(FormRow(key: "\(id):layers", kind: .value("Layers", d.layers.joined(separator: ", "), warn: false)))
            if !d.leadEdits.isEmpty {
                rows.append(FormRow(key: "\(id):leads", kind: .value("Lead-in edits", "\(d.leadEdits.count)", warn: false)))
                rows.append(.buttons([FormButton("Reset lead-ins", tip: "Put every lead-in on this part back where the operation places it") {
                    model.breakUndoCoalescing()
                    model.withDrawing(id) { $0.resetLeads() }
                }], right: true, key: "\(id):resetleads"))
            }
            let choices = ScaleChoice.allCases
            rows.append(.picker("Drawing units", choices.map(\.label), choices.firstIndex(of: ScaleChoice.from(d.scale)), key: "\(id):units") { i in
                let c = choices[i]
                if c != .custom { model.breakUndoCoalescing(); model.withDrawing(id) { $0.setScale(c.factor) } }
            })
            rows.append(.number("Scale factor", d.scale, digits: 4, suffix: "\u{00D7}", key: "\(id):scale") { v in
                if v > 0 { model.withDrawing(id) { $0.setScale(v) } }
            })
            rows.append(.number("Quantity (for nesting)", Double(d.quantity), digits: 0, key: "\(id):qty") { v in
                model.withDrawing(id) { $0.quantity = max(0, min(10000, Int(v.rounded()))) }
            })
            rows.append(.buttons([
                FormButton("Edit Drawing\u{2026}", tip: "Clean up or change this part's drawing (or double-click the part on the sheet)") { model.beginEditing(id) },
                FormButton("Add copy") { model.addCopy(of: id) },
                FormButton("Remove part") { model.removeDrawing(id) },
            ], key: "\(id):actions"))
        }

        if model.selection.count == 1, let sid = model.selection.first, let pl = p.placements.first(where: { $0.id == sid }) {
            rows.append(.header("Selected part"))
            rows.append(length("X", pl.position.x, key: "sel:x") { v in model.withPlacement(sid) { $0.position.x = v } })
            rows.append(length("Y", pl.position.y, key: "sel:y") { v in model.withPlacement(sid) { $0.position.y = v } })
            rows.append(.number("Rotation", pl.rotation, digits: 2, suffix: "\u{00B0}", key: "sel:rot") { v in model.withPlacement(sid) { $0.rotation = v } })
            rows.append(.toggle("Mirrored", pl.mirrored, key: "sel:mirror") { on in model.withPlacement(sid) { $0.mirrored = on } })
            rows.append(.buttons([
                FormButton("\u{21BA} 90\u{00B0}", tip: "Rotate 90\u{00B0} counter-clockwise (R)") { model.rotateSelection(by: 90) },
                FormButton("\u{21BB} 90\u{00B0}", tip: "Rotate 90\u{00B0} clockwise (Shift+R)") { model.rotateSelection(by: -90) },
                FormButton("Duplicate", tip: "Ctrl+D") { model.duplicateSelection() },
                FormButton("Delete", tip: "Delete this copy (Delete)") { model.deleteSelection() },
            ], key: "sel:actions"))
            rows.append(.note("Drag parts on the sheet to move them (Alt snaps to 1 mm). Arrow keys nudge, R rotates."))
        }

        rows.append(.header("Nesting"))
        rows.append(length("Part spacing", p.nest.spacing) { v in model.project.nest.spacing = v })
        rows.append(length("Sheet margin", p.nest.margin) { v in model.project.nest.margin = v })
        let methods = NestMethod.allCases
        rows.append(.picker("Method", methods.map(\.label), methods.firstIndex(of: p.nest.method)) { i in model.project.nest.method = methods[i] })
        var steps: [Double] = [0, 180, 90, 45, 15]
        if !steps.contains(p.nest.rotationStep) { steps.append(p.nest.rotationStep) }
        rows.append(.picker("Rotation", steps.map { $0 == 0 ? "None" : String(format: "%g\u{00B0} steps", $0) }, steps.firstIndex(of: p.nest.rotationStep)) { i in
            model.project.nest.rotationStep = steps[i]
        })
        if p.nest.method == .trueShape {
            let g = NestGravity.allCases
            rows.append(.picker("Gravity", g.map(\.label), g.firstIndex(of: p.nest.gravity)) { i in model.project.nest.gravity = g[i] })
            rows.append(.toggle("Nest parts inside holes", p.nest.partsInHoles) { on in model.project.nest.partsInHoles = on })
            var res: [(Double, String)] = [(0, "Automatic"), (0.25, "Very fine (0.25 mm grid, slow)"), (0.5, "Fine (0.5 mm grid)"),
                                           (1, "Normal (1 mm grid)"), (2, "Coarse (2 mm grid, fast)")]
            if !res.contains(where: { $0.0 == p.nest.resolution }) { res.append((p.nest.resolution, String(format: "%g mm grid", p.nest.resolution))) }
            rows.append(.picker("Accuracy", res.map(\.1), res.firstIndex { $0.0 == p.nest.resolution }) { i in model.project.nest.resolution = res[i].0 })
            rows.append(.note("Parts are packed by their real outline. Small parts can drop into the holes of larger ones; they are cut before the part around them."))
        } else if p.nest.rotationStep > 0 && !p.nest.allows90 {
            rows.append(.note("Rectangular nesting only uses 90\u{00B0} turns."))
        }
        return rows
    }

    // MARK: Operations

    func operations() -> [FormRow] {
        let p = model.project
        if model.selectedOperation == nil, let first = p.operations.first?.id {
            UI.async { if model.selectedOperation == nil { model.selectedOperation = first } }
        }
        var rows: [FormRow] = [.header("Operations run top to bottom")]
        let ops = p.operations
        let selIndex = ops.firstIndex { $0.id == model.selectedOperation }
        rows.append(.list(ops.map { op in
            let tool = p.tool(op.toolID)?.name ?? "no tool"
            let layers = op.layers.isEmpty ? "all layers" : op.layers.joined(separator: ", ")
            return FormListItem(title: op.name, subtitle: "\(tool) \u{2022} \(layers)", checked: op.enabled)
        }, selected: selIndex, key: "ops", select: { i in
            if ops.indices.contains(i) { model.selectedOperation = ops[i].id }
        }, check: { i, on in
            if ops.indices.contains(i) { model.withOperation(ops[i].id) { $0.enabled = on } }
        }))
        rows.append(.note("Tick an operation to use it; untick to skip it."))
        rows.append(.buttons(OperationKind.allCases.map { k in FormButton("+ " + k.label) { addOperation(k) } }, key: "ops-add"))
        rows.append(.buttons([
            FormButton("\u{25B2} Up", enabled: (selIndex ?? 0) > 0) { moveOperation(-1) },
            FormButton("\u{25BC} Down", enabled: selIndex.map { $0 < ops.count - 1 } ?? false) { moveOperation(1) },
            FormButton("Delete", enabled: selIndex != nil) {
                guard let i = selIndex else { return }
                model.breakUndoCoalescing()
                model.project.operations.remove(at: i)
                model.selectedOperation = nil
            },
        ], key: "ops-edit"))

        guard let i = selIndex else {
            rows.append(.note("Select an operation to edit it.", .normal))
            return rows
        }
        let op = ops[i], id = op.id
        rows.append(.header("Operation"))
        rows.append(.text("Name", op.name, key: "op:name") { s in model.withOperation(id) { $0.name = s } })
        let kinds = OperationKind.allCases
        rows.append(.picker("Type", kinds.map(\.label), kinds.firstIndex(of: op.kind), key: "op:kind") { k in model.withOperation(id) { $0.kind = kinds[k] } })
        let tools = p.tools
        rows.append(.picker("Tool", ["None"] + tools.map { "\($0.number): \($0.name)" },
                            op.toolID.flatMap { tid in tools.firstIndex { $0.id == tid }.map { $0 + 1 } } ?? 0, key: "op:tool") { k in
            model.withOperation(id) { $0.toolID = k == 0 ? nil : tools[k - 1].id }
        })
        if let t = p.tool(op.toolID) {
            rows.append(.note("Kerf \(model.fmtLen(t.kerf)) \(units.label) \u{2022} Feed \(model.fmtLen(t.feed)) \(units.feedLabel)"))
        }

        // Applies to
        let allLayers = p.allLayers
        rows.append(.header("Layers: \(op.layers.isEmpty ? "all" : op.layers.joined(separator: ", "))"))
        rows.append(.toggle("All layers", op.layers.isEmpty, key: "op:alllayers") { on in
            model.withOperation(id) { $0.layers = on ? [] : allLayers }
        })
        for l in allLayers {
            rows.append(FormRow.toggle(l, op.layers.isEmpty || op.layers.contains(l), key: "op:layer:\(l)") { on in
                model.withOperation(id) { o in
                    var cur = o.layers.isEmpty ? allLayers : o.layers
                    if on { if !cur.contains(l) { cur.append(l) } } else { cur.removeAll { $0 == l } }
                    o.layers = cur.count == allLayers.count ? [] : cur
                }
            }.indented())
        }
        let allParts = p.drawings
        rows.append(.header("Parts: \(op.drawingIDs.isEmpty ? "all" : "\(op.drawingIDs.count) selected")"))
        rows.append(.toggle("All parts", op.drawingIDs.isEmpty, key: "op:allparts") { on in
            model.withOperation(id) { $0.drawingIDs = on ? [] : allParts.map(\.id) }
        })
        for d in allParts {
            let did = d.id
            rows.append(FormRow.toggle(d.name, op.drawingIDs.isEmpty || op.drawingIDs.contains(did), key: "op:part:\(did)") { on in
                model.withOperation(id) { o in
                    var cur = o.drawingIDs.isEmpty ? allParts.map(\.id) : o.drawingIDs
                    if on { if !cur.contains(did) { cur.append(did) } } else { cur.removeAll { $0 == did } }
                    o.drawingIDs = cur.count == allParts.count ? [] : cur
                }
            }.indented())
        }

        if op.kind == .punch {
            rows.append(.header("Center punch"))
            rows.append(length("Holes up to \u{00D8}", op.punchMaxDiameter, key: "op:punch") { v in model.withOperation(id) { $0.punchMaxDiameter = v } })
            rows.append(.note("Spots the centre of every hole up to this size (e.g. for drilling later). Combine with a cut operation that runs afterwards if you also want the holes cut."))
        } else {
            rows.append(.header("Path"))
            if op.kind == .plasmaCut {
                let sides = CutSide.allCases
                rows.append(.picker("Cut side", sides.map(\.label), sides.firstIndex(of: op.side), key: "op:side") { k in model.withOperation(id) { $0.side = sides[k] } })
                rows.append(length("Extra allowance", op.allowance, key: "op:allow") { v in model.withOperation(id) { $0.allowance = v } })
            }
            let dirs = CutDirection.allCases
            rows.append(.picker("Direction", dirs.map(\.label), dirs.firstIndex(of: op.direction), key: "op:dir") { k in model.withOperation(id) { $0.direction = dirs[k] } })
            let starts = StartPointRule.allCases
            rows.append(.picker("Start point", starts.map(\.label), starts.firstIndex(of: op.startPoint), key: "op:start") { k in model.withOperation(id) { $0.startPoint = starts[k] } })
            if op.kind == .plasmaCut {
                rows.append(.header("Lead in / out"))
                rows += lead("Lead in", op.leadIn, key: "op:in") { f in model.withOperation(id) { f(&$0.leadIn) } }
                rows += lead("Lead out", op.leadOut, key: "op:out") { f in model.withOperation(id) { f(&$0.leadOut) } }
                rows.append(length("Overcut", op.overcut, key: "op:overcut") { v in model.withOperation(id) { $0.overcut = v } })
                rows.append(.header("Small holes"))
                rows.append(length("Holes smaller than \u{00D8}", op.smallHoleDiameter, key: "op:small") { v in model.withOperation(id) { $0.smallHoleDiameter = v } })
                rows.append(.number("Cut at feed", op.smallHoleFeedPercent, digits: 0, suffix: "%", key: "op:smallfeed") { v in model.withOperation(id) { $0.smallHoleFeedPercent = v } })
            }
        }
        return rows
    }

    private func lead(_ title: String, _ l: LeadSettings, key: String, _ change: @escaping ((inout LeadSettings) -> Void) -> Void) -> [FormRow] {
        let types: [LeadType] = [.none, .line, .arc]
        var rows: [FormRow] = [.picker(title, ["None", "Line", "Arc"], types.firstIndex(of: l.type), key: key + ":type") { k in change { $0.type = types[k] } }]
        if l.type != .none {
            rows.append(length(l.type == .arc ? "Radius" : "Length", l.length, key: key + ":len") { v in change { $0.length = v } }.indented())
            rows.append(FormRow.number(l.type == .arc ? "Sweep" : "Angle", l.angle, digits: 0, suffix: "\u{00B0}", key: key + ":ang") { v in change { $0.angle = v } }.indented())
        }
        return rows
    }

    private func moveOperation(_ d: Int) {
        guard let i = model.project.operations.firstIndex(where: { $0.id == model.selectedOperation }) else { return }
        let j = i + d
        guard j >= 0, j < model.project.operations.count else { return }
        model.breakUndoCoalescing()
        model.project.operations.swapAt(i, j)
    }

    private func addOperation(_ k: OperationKind) {
        let wantKind: ToolKind = k == .plasmaCut ? .plasma : (k == .mark ? .marker : .punch)
        let tool = model.project.tools.first { $0.kind == wantKind } ?? model.project.tools.first
        var op = CAMCore.Operation(name: k.label, kind: k, toolID: tool?.id)
        // marking / punching usually happens first
        let layers = model.project.allLayers
        if k == .mark, let l = layers.first(where: { $0.lowercased().contains("etch") || $0.lowercased().contains("mark") }) {
            op.layers = [l]
        }
        model.breakUndoCoalescing()
        if k == .plasmaCut { model.project.operations.append(op) } else { model.project.operations.insert(op, at: 0) }
        model.selectedOperation = op.id
    }

    // MARK: Tools

    func tools() -> [FormRow] {
        let p = model.project
        if model.selectedTool == nil, let first = p.tools.first?.id {
            UI.async { if model.selectedTool == nil { model.selectedTool = first } }
        }
        let tools = p.tools
        let selIndex = tools.firstIndex { $0.id == model.selectedTool }
        var rows: [FormRow] = [.header("Tool library (cut chart)")]
        rows.append(.list(tools.map { t in
            FormListItem(title: "\(t.number): \(t.name)", subtitle: "kerf \(model.fmtLen(t.kerf)) \u{2022} \(model.fmtLen(t.feed)) \(units.feedLabel)")
        }, selected: selIndex, key: "tools", select: { i in if tools.indices.contains(i) { model.selectedTool = tools[i].id } }))
        rows.append(.buttons([
            FormButton("New") {
                let n = (model.project.tools.map { $0.number }.max() ?? 0) + 1
                let t = Tool(name: "New tool", number: n)
                model.breakUndoCoalescing()
                model.project.tools.append(t)
                model.selectedTool = t.id
            },
            FormButton("Duplicate", enabled: selIndex != nil) {
                guard let i = selIndex else { return }
                var t = model.project.tools[i]
                t.id = UUID()
                t.name += " copy"
                t.number = (model.project.tools.map { $0.number }.max() ?? 0) + 1
                model.breakUndoCoalescing()
                model.project.tools.append(t)
                model.selectedTool = t.id
            },
            FormButton("Delete", enabled: selIndex != nil) {
                guard let i = selIndex else { return }
                let id = model.project.tools[i].id
                model.breakUndoCoalescing()
                model.project.tools.remove(at: i)
                for k in model.project.operations.indices where model.project.operations[k].toolID == id {
                    model.project.operations[k].toolID = nil
                }
                model.selectedTool = model.project.tools.first?.id
            },
        ], key: "tools-edit"))

        if let i = selIndex {
            let t = tools[i], id = t.id
            rows.append(.header("Tool"))
            rows.append(.text("Name", t.name, key: "tool:name") { s in model.withTool(id) { $0.name = s } })
            let kinds = ToolKind.allCases
            rows.append(.picker("Type", kinds.map(\.label), kinds.firstIndex(of: t.kind), key: "tool:kind") { k in model.withTool(id) { $0.kind = kinds[k] } })
            rows.append(.number("Tool number", Double(t.number), digits: 0, key: "tool:num") { v in model.withTool(id) { $0.number = max(0, min(999, Int(v.rounded()))) } })
            rows.append(length("Kerf width", t.kerf, key: "tool:kerf") { v in model.withTool(id) { $0.kerf = v } })
            rows.append(length("Feed rate", t.feed, key: "tool:feed", feed: true) { v in model.withTool(id) { $0.feed = v } })
            rows.append(.header("Heights & pierce"))
            rows.append(length("Pierce height", t.pierceHeight, key: "tool:ph") { v in model.withTool(id) { $0.pierceHeight = v } })
            rows.append(.number("Pierce delay", t.pierceDelay, digits: 2, suffix: "s", key: "tool:pd") { v in model.withTool(id) { $0.pierceDelay = v } })
            rows.append(length("Cut height", t.cutHeight, key: "tool:ch") { v in model.withTool(id) { $0.cutHeight = v } })
            rows.append(.toggle("Torch height control", t.thc, key: "tool:thc") { on in model.withTool(id) { $0.thc = on } })
            if t.thc {
                rows.append(.number("Arc voltage (0 = auto)", t.arcVoltage, digits: 1, suffix: "V", key: "tool:av") { v in model.withTool(id) { $0.arcVoltage = v } })
            }
            rows.append(.header("Notes (for your reference)"))
            rows.append(.number("Amps", t.amps, digits: 0, suffix: "A", key: "tool:amps") { v in model.withTool(id) { $0.amps = v } })
            rows.append(.number("Air pressure", t.pressure, digits: 1, suffix: "bar", key: "tool:bar") { v in model.withTool(id) { $0.pressure = v } })
            rows.append(.text("Notes", t.notes, multiline: true, key: "tool:notes") { s in model.withTool(id) { $0.notes = s } })
        }

        rows.append(.header("Default library"))
        rows.append(.buttons([FormButton("Save as default library for new jobs") {
            do {
                try ToolLibrary.save(model.project.tools)
                state.savedNote = "Saved \(model.project.tools.count) tools."
            } catch { state.savedNote = error.localizedDescription }
        }], key: "tools-save"))
        if let n = state.savedNote { rows.append(.note(n, .success, key: "tools-saved")) }
        rows.append(.note("Default values are examples only \u{2013} always use your torch manufacturer's cut chart for amps, speed, heights and pierce delay."))
        return rows
    }

    // MARK: Job

    func job() -> [FormRow] {
        let p = model.project
        let m = p.machine
        var rows: [FormRow] = [.header("Job")]
        rows.append(.text("Name", p.name, key: "job:name") { s in model.project.name = s })
        rows.append(.picker("Units", ["Millimetres", "Inches"], p.units == .mm ? 0 : 1) { i in model.project.units = i == 0 ? .mm : .inch })
        rows.append(.header("Sheet / material"))
        rows.append(.text("Material", p.sheet.material, key: "job:material") { s in model.project.sheet.material = s })
        rows.append(length("Thickness", p.sheet.thickness) { v in model.project.sheet.thickness = v })
        rows.append(length("Width (X)", p.sheet.width) { v in model.project.sheet.width = v })
        rows.append(length("Height (Y)", p.sheet.height) { v in model.project.sheet.height = v })
        rows.append(.buttons([
            FormButton("4\u{00D7}4 ft") { setSheet(1219.2, 1219.2) },
            FormButton("4\u{00D7}8 ft") { setSheet(2438.4, 1219.2) },
            FormButton("2\u{00D7}1 m") { setSheet(2000, 1000) },
            FormButton("3\u{00D7}1.5 m") { setSheet(3000, 1500) },
        ], key: "job-presets"))

        rows.append(.header("Machine & post processor"))
        let posts = model.posts
        rows.append(.picker("Post processor", posts.map(\.name), posts.firstIndex { $0.id == m.postID }) { i in model.project.machine.postID = posts[i].id })
        rows.append(.note(model.currentPost.notes, key: "job:postnotes"))
        rows.append(.buttons([
            FormButton("Customise post\u{2026}", tip: "Copies this post to a JSON file you can edit, then shows it in \(Dialogs.fileManagerName)") { customisePost() },
            FormButton("Reload posts") { model.reloadPosts() },
        ], key: "job-posts"))
        let isMasso = m.postID.hasPrefix("masso")
        rows.append(length("Safe Z (rapid height)", m.safeZ) { v in model.project.machine.safeZ = v })
        if !isMasso { rows.append(length("Plunge feed", m.plungeRate, feed: true) { v in model.project.machine.plungeRate = v }) }
        rows.append(length("Rapid speed (for estimates)", m.rapidRate, feed: true) { v in model.project.machine.rapidRate = v })
        rows.append(.toggle("Return to X0 Y0 at end", m.returnToOrigin) { on in model.project.machine.returnToOrigin = on })

        rows.append(.header("Torch height control"))
        rows.append(length("THC Z feed", m.thcZFeed, feed: true) { v in model.project.machine.thcZFeed = v })
        rows.append(.toggle("THC off in small holes", m.thcOffInSmallHoles) { on in model.project.machine.thcOffInSmallHoles = on })
        rows.append(.note("Small-hole size is set on the cut operation. Arc voltage is set per tool (0 = auto)."))

        if isMasso {
            rows.append(.header("MASSO plasma (G200)"))
            rows.append(length("Touch-off feed (F)", m.probeFeed, feed: true) { v in model.project.machine.probeFeed = v })
            rows.append(.picker("Probe input (O)", ["Touch / float switch (O0)", "Ohmic (O1)"], m.ohmicProbe ? 1 : 0) { i in model.project.machine.ohmicProbe = i == 1 })
            rows.append(length("Pause after pierce from (S1)", m.stopAfterPierceThickness) { v in model.project.machine.stopAfterPierceThickness = v })
            let t = m.stopAfterPierceThickness
            let stopNote: String
            if t <= 0 { stopNote = "0 = never pause. Otherwise MASSO stops after each pierce (S1) on sheets this thick or thicker so you can clear dross, then continues on Cycle Start." }
            else { stopNote = p.sheet.thickness >= t - 1e-9 ? "This job will pause after every pierce (S1)." : "This job will not pause after piercing (S0)." }
            rows.append(.note(stopNote, key: "job:stopnote"))
            rows.append(.note("Pierce height (P), pierce delay (D) and cut height (C) come from the tool. MASSO's M3 does the touch-off, pierce and drop to cut height, so no Z moves are written during cuts. Set the torch touch offset in MASSO's plasma settings."))
        } else {
            rows.append(.header("Touch-off (floating head, G31)"))
            rows.append(length("Probe to Z", m.probeDepth) { v in model.project.machine.probeDepth = v })
            rows.append(length("Probe feed", m.probeFeed, feed: true) { v in model.project.machine.probeFeed = v })
            rows.append(length("Switch offset", m.switchOffset) { v in model.project.machine.switchOffset = v })
            rows.append(.note("Used by posts that probe before each pierce (Mach3/Mach4 THC)."))
        }

        rows.append(.header("Estimate"))
        let s = model.stats
        rows.append(.value("Cuts / pierces", "\(s.pierces)"))
        rows.append(.value("Cut length", "\(model.fmtLen(s.cutLength)) \(units.label)"))
        rows.append(.value("Rapid travel", "\(model.fmtLen(s.rapidLength)) \(units.label)"))
        rows.append(.value("Estimated time", timeString(s.seconds)))
        rows.append(.number("Overhead per pierce", m.pierceOverhead, digits: 1, suffix: "s") { v in model.project.machine.pierceOverhead = v })
        if !model.toolpath.warnings.isEmpty {
            rows.append(.header("Warnings"))
            for (k, w) in model.toolpath.warnings.enumerated() { rows.append(.note("\u{26A0} " + w, .warning, key: "warn:\(k)")) }
        }
        return rows
    }

    private func setSheet(_ w: Double, _ h: Double) {
        model.breakUndoCoalescing()
        model.project.sheet.width = w
        model.project.sheet.height = h
        model.fitRequest += 1
    }

    private func customisePost() {
        do {
            let url = try PostLibrary.exportForEditing(model.currentPost)
            model.reloadPosts()
            Dialogs.reveal(url)
            model.message = "Edit \(url.lastPathComponent), then press Reload posts. See Help \u{25B8} Post processors for template variables."
        } catch {
            model.alert("Could not export post", error.localizedDescription)
        }
    }

    // MARK: Drawing editor

    func drawingEditor() -> [FormRow] {
        var rows: [FormRow] = []
        rows.append(FormRow(key: "ed:title", kind: .header("Editing: " + (model.editingDrawing?.name ?? "Drawing"))))
        rows.append(.buttons([FormButton("Done", tip: "Back to the sheet (Ctrl+Shift+E)") { model.endEditing() }], key: "ed:done"))
        let gaps = model.sketch.openEnds().count
        let contours = model.editingDrawing?.contours.count ?? 0
        rows.append(FormRow(key: "ed:count", kind: .value("\(contours) contour\(contours == 1 ? "" : "s")",
                                                         gaps > 0 ? "\(gaps) open end\(gaps == 1 ? "" : "s")" : "no open ends", warn: gaps > 0)))
        rows.append(.note("Changes apply to every copy of this part on the sheet. Ctrl+Z undoes."))

        rows.append(.header("Tool"))
        rows.append(.buttons(SketchTool.allCases.map { t in
            FormButton("\(t.symbol)  \(t.title)  (\(t.key))", checked: model.sketchTool == t, tip: "\(t.title) (\(t.key))") {
                model.sketchTool = t
                MainWindow.shared?.focusCanvas()
            }
        }, columns: 3, key: "ed:tools"))
        rows.append(.note(model.sketchTool.hint(points: model.sketchPointCount), key: "ed:hint"))

        if !model.sketchSelection.isEmpty { rows += selectionRows() }

        rows.append(.header("Clean up"))
        rows.append(length("Join gaps up to", state.gapMax, key: "ed:gap",
                           button: FormButton(model.sketchSelection.isEmpty ? "Join" : "Join Selected",
                                              tip: model.sketchSelection.isEmpty ? "Join loose ends anywhere in the drawing" : "Join the loose ends of the selected lines") {
            model.sketchJoinGaps(maxGap: state.gapMax)
            MainWindow.shared?.focusCanvas()
        }) { v in state.gapMax = max(v, 0) })
        rows.append(length("Delete pieces under", state.tinyMax, key: "ed:tiny", button: FormButton("Delete") {
            model.sketchDeleteTiny(maxSize: state.tinyMax)
            MainWindow.shared?.focusCanvas()
        }) { v in state.tinyMax = max(v, 0) })
        if let note = model.sketchCleanupNote {
            let failed = note.hasPrefix("Nothing")
            rows.append(.note((failed ? "\u{26A0} " : "\u{2714} ") + note, failed ? .warning : .success, key: "ed:cleanupnote"))
        }
        rows.append(.note("Join works on the selected lines, or on the whole drawing when nothing is selected. It adds a short line across each gap, and connects a line that stops on a circle, arc or line partway along it by splitting that circle, arc or line there. It works within each layer. Delete removes stray bits (whole contours or chains) smaller than the size given. Lines drawn twice are removed automatically."))

        rows.append(.header("Snap to"))
        rows.append(.toggle("End points", model.snapOptions.end) { on in model.snapOptions.end = on })
        rows.append(.toggle("Mid points", model.snapOptions.mid) { on in model.snapOptions.mid = on })
        rows.append(.toggle("Centres", model.snapOptions.center) { on in model.snapOptions.center = on })
        rows.append(.toggle("Intersections", model.snapOptions.intersection) { on in model.snapOptions.intersection = on })
        rows.append(.toggle("Grid", model.snapOptions.grid != nil) { on in model.snapOptions.grid = on ? (units == .mm ? 1 : 25.4 / 16) : nil })
        if let g = model.snapOptions.grid {
            rows.append(length("Grid spacing", g, key: "ed:grid") { v in model.snapOptions.grid = Swift.max(v, 0.01) }.indented())
        }
        rows.append(.note("Hold Shift while drawing or moving to stay level, upright or at 45\u{00B0}."))

        rows.append(.header("New lines go on layer"))
        let choices = layerChoices
        rows.append(.picker("Layer", choices, choices.firstIndex(of: model.sketchLayer), key: "ed:layer") { i in model.sketchLayer = choices[i] })
        rows.append(.text("", state.newLayer, placeholder: "New layer name", key: "ed:newlayer",
                          button: FormButton("Use") {
            let n = state.newLayer.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty { model.sketchLayer = n; state.newLayer = "" } else { beep() }
        }) { s in state.newLayer = s })
        return rows
    }

    private var layerChoices: [String] {
        var l = model.sketch.layers
        if !l.contains(model.sketchLayer) { l.append(model.sketchLayer) }
        return l
    }

    /// Diameter of the selected circles, shown when the selection includes any.
    private func circleRows() -> [FormRow] {
        let circles = model.selectedCircles
        guard !circles.isEmpty else { return [] }
        let sizes = Set(circles.map { ($0.diameter * 1e4).rounded() / 1e4 })
        if state.diameterFor != model.sketchSelection {
            state.diameterFor = model.sketchSelection
            if sizes.count == 1, let d = sizes.first { state.diameter = d }
        }
        let label = circles.count == 1 ? "1 circle" : "\(circles.count) circles"
        let size = sizes.count == 1 ? "\u{2300}\(SceneRenderer.formatDimension(circles[0].diameter, units: units)) \(units.label)" : "different sizes"
        var rows: [FormRow] = [.value("Circles", "\(label), \(size)")]
        rows.append(length("Diameter", state.diameter, key: "ed:dia",
                           button: FormButton("Resize", tip: "Give the selected circles this diameter, each keeping its centre") {
            if state.diameter > 0 { model.sketchResizeCircles(diameter: state.diameter) } else { beep() }
            MainWindow.shared?.focusCanvas()
        }) { v in state.diameter = v })
        if sizes.count == 1 {
            let d = circles[0].diameter
            rows.append(.buttons([
                FormButton("Select All \u{2300}\(SceneRenderer.formatDimension(d, units: units))", tip: "Select every circle of this size in the drawing, to resize them together") {
                    model.sketchSelectCircles(diameter: d)
                },
            ], right: true, key: "ed:samedia"))
        }
        return rows
    }

    private func selectionRows() -> [FormRow] {
        let n = model.sketchSelection.count
        var rows: [FormRow] = [FormRow(key: "ed:selhead", kind: .header("Selection: \(n) line\(n == 1 ? "" : "s")/arc\(n == 1 ? "" : "s")"))]
        let layers = Set(model.sketchSelection.compactMap { model.sketch.items.indices.contains($0) ? model.sketch.items[$0].layer : nil })
        let choices = layerChoices
        let options = layers.count == 1 ? choices : ["Mixed"] + choices
        let sel = layers.count == 1 ? choices.firstIndex(of: layers.first!) : 0
        rows.append(.picker("Layer", options, sel, key: "ed:sellayer") { i in
            let name = options[i]
            if !(layers.count != 1 && i == 0) { model.sketchSetLayer(name) }
        })
        rows.append(length("Move X", state.moveX, key: "ed:mx") { v in state.moveX = v })
        rows.append(length("Move Y", state.moveY, key: "ed:my") { v in state.moveY = v })
        rows.append(.buttons([
            FormButton("Move") { model.sketchMove(by: Vec2(state.moveX, state.moveY), copy: false); MainWindow.shared?.focusCanvas() },
            FormButton("Copy", tip: "Add a moved copy, keeping the original") { model.sketchMove(by: Vec2(state.moveX, state.moveY), copy: true); MainWindow.shared?.focusCanvas() },
        ], right: true, key: "ed:move"))
        rows.append(.number("Rotate", state.angle, digits: 3, suffix: "\u{00B0}", key: "ed:rot",
                            button: FormButton("Rotate", tip: "Counter-clockwise about the centre of the selection; negative turns clockwise") {
            model.sketchTransform(.rotation(state.angle * .pi / 180)); MainWindow.shared?.focusCanvas()
        }) { v in state.angle = v })
        rows += circleRows()
        rows.append(.number("Scale", state.factor, digits: 4, suffix: "\u{00D7}", key: "ed:scale", button: FormButton("Scale") {
            if state.factor > 0 { model.sketchTransform(.scale(state.factor, state.factor)) } else { beep() }
            MainWindow.shared?.focusCanvas()
        }) { v in state.factor = v })
        rows.append(.buttons([
            FormButton("Mirror \u{2194} left\u{2013}right") { model.sketchTransform(.scale(-1, 1)) },
            FormButton("Mirror \u{2195} up\u{2013}down") { model.sketchTransform(.scale(1, -1)) },
        ], key: "ed:mirror"))
        rows.append(.buttons([
            FormButton("Select Whole Contours") {
                var all = Set<Int>()
                for i in model.sketchSelection { all.formUnion(model.sketch.connected(to: i)) }
                model.sketchSelection = all
            },
            FormButton("Delete") { model.sketchDelete() },
        ], key: "ed:selcmds"))
        return rows
    }
}
