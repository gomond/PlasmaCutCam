import Foundation

/// Template driven G-code post processor.
///
/// Template lines may contain `{variable}` placeholders. A line beginning with `#` is written as a comment.
/// Lines that expand to nothing are dropped. Available variables:
///   units, date, program, material, thickness, safeZ, pierceHeight, cutHeight, pierceDelay, pierceDelayMs,
///   feed, plungeFeed, probeDepth, probeFeed, switchOffset, toolNumber, toolName, kerf, amps,
///   x, y, i, j, F (modal " F<feed>" or empty), smallHolePct, blend, cutCount, cutLength, time,
///   arcVoltage, thcFeed, thcOn ("M667 F<thcFeed>" when THC applies to this cut), thcOff ("M666" when the tool uses THC),
///   ohmic (1/0), stopAfterPierce (1/0)
public struct PostProcessor: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var notes: String
    public var fileExtension: String
    public var commentStart: String = "("
    public var commentEnd: String = ")"
    public var decimalsMM: Int = 3
    public var decimalsInch: Int = 4
    public var lineNumbers: Bool = false
    public var useArcs: Bool = true
    public var header: [String]
    public var footer: [String]
    public var toolChange: [String]
    public var rapid: String = "G0 X{x} Y{y}"
    public var linear: String = "G1 X{x} Y{y}{F}"
    public var arcCW: String = "G2 X{x} Y{y} I{i} J{j}{F}"
    public var arcCCW: String = "G3 X{x} Y{y} I{i} J{j}{F}"
    public var cutStart: [String]
    public var cutEnd: [String]
    public var markStart: [String]
    public var markEnd: [String]
    public var punch: [String]
    public var smallHoleStart: [String] = []
    public var smallHoleEnd: [String] = []

    // MARK: Built-ins

    public static let builtIns: [PostProcessor] = [massoDTHC, machThc, genericZ, qtPlasmaC, grbl]

    /// MASSO G3 / MASSO Touch, software V5+, with the MASSO DTHC (per MASSO's "Plasma POST Processor Requirements").
    /// M3 performs touch-off, pierce, pierce delay and the move to cut height itself, so the file
    /// contains no probing, no dwell and no Z moves while cutting.
    ///
    /// Until the first M3 has touched off, the Z work zero is whatever the machine had: on a newly homed MASSO
    /// it is the home position at the top of Z travel, where `G0 Z{safeZ}` would drive the torch up into the
    /// home switch. So the header lifts the torch to the top in machine coordinates (`G53 G0 Z0`, home is
    /// machine Z0) and only the moves after a touch-off use the safe Z above the plate.
    public static let massoDTHC = PostProcessor(
        id: "masso-dthc", name: "MASSO with MASSO DTHC (G200, V5+)",
        notes: "T112 M6 selects plasma mode. G200 sets touch-off feed (F), pierce height (P), pierce delay in ms (D), cut height (C), arc voltage (V, 0 = auto), probe input (O) and stop-after-pierce (S). M3 probes, pierces and drops to cut height automatically; M667/M666 switch THC on/off.",
        fileExtension: "nc",
        header: ["#PlasmaCutCam  {program}  {date}", "#Material: {material} {thickness}", "#Cuts: {cutCount}  Est. time: {time}",
                 "{units}", "G17", "G90", "G80", "G94", "T112 M6",
                 "#Torch to the top of Z travel: Z zero is the plate only after the first touch-off", "G53 G0 Z0"],
        footer: ["G0 Z{safeZ}", "{returnHome}", "M30"],
        toolChange: ["#Tool {toolNumber}: {toolName}  kerf {kerf}",
                     "G200 F{probeFeed} P{pierceHeight} D{pierceDelayMs} C{cutHeight} V{arcVoltage} A0 O{ohmic} S{stopAfterPierce}"],
        cutStart: ["M3", "{thcOn}"],
        cutEnd: ["{thcOff}", "M5", "G0 Z{safeZ}"],
        markStart: ["M3"],
        markEnd: ["M5", "G0 Z{safeZ}"],
        punch: ["M3", "M5", "G0 Z{safeZ}"])

    public static let machThc = PostProcessor(
        id: "mach3-thc", name: "Mach3 / Mach4 plasma (THC, G31 touch-off)",
        notes: "Floating-head touch-off with G31 before every pierce, then pierce/cut heights. G4 P is in seconds (check Mach's dwell setting).",
        fileExtension: "tap",
        header: ["#PlasmaCutCam  {program}  {date}", "#Material: {material} {thickness}", "#Cuts: {cutCount}  Est. time: {time}",
                 "{units}", "G90 G40 G17", "G91.1", "G0 Z{safeZ}"],
        footer: ["G0 Z{safeZ}", "{returnHome}", "M5", "M30"],
        toolChange: ["#Tool {toolNumber}: {toolName}  kerf {kerf}"],
        cutStart: ["G31 Z{probeDepth} F{probeFeed}", "G92 Z0", "G0 Z{switchOffset}", "G92 Z0",
                   "G0 Z{pierceHeight}", "M3", "G4 P{pierceDelay}", "G1 Z{cutHeight} F{plungeFeed}"],
        cutEnd: ["M5", "G0 Z{safeZ}"],
        markStart: ["G31 Z{probeDepth} F{probeFeed}", "G92 Z0", "G0 Z{switchOffset}", "G92 Z0",
                    "G0 Z{cutHeight}", "M3", "G4 P{pierceDelay}"],
        markEnd: ["M5", "G0 Z{safeZ}"],
        punch: ["G31 Z{probeDepth} F{probeFeed}", "G92 Z0", "G0 Z{switchOffset}", "G92 Z0",
                "G0 Z{cutHeight}", "M3", "G4 P{pierceDelay}", "M5", "G0 Z{safeZ}"])

    public static let genericZ = PostProcessor(
        id: "generic-z", name: "Generic RS-274 (fixed Z heights, no probing)",
        notes: "Rapids at safe Z, pierce at pierce height, cut at cut height. No touch-off.",
        fileExtension: "nc",
        header: ["#PlasmaCutCam  {program}  {date}", "#Material: {material} {thickness}", "{units}", "G90 G40 G17", "G91.1", "G0 Z{safeZ}"],
        footer: ["G0 Z{safeZ}", "{returnHome}", "M5", "M30"],
        toolChange: ["#Tool {toolNumber}: {toolName}  kerf {kerf}"],
        cutStart: ["G0 Z{pierceHeight}", "M3", "G4 P{pierceDelay}", "G1 Z{cutHeight} F{plungeFeed}"],
        cutEnd: ["M5", "G0 Z{safeZ}"],
        markStart: ["G0 Z{cutHeight}", "M3", "G4 P{pierceDelay}"],
        markEnd: ["M5", "G0 Z{safeZ}"],
        punch: ["G0 Z{cutHeight}", "M3", "G4 P{pierceDelay}", "M5", "G0 Z{safeZ}"])

    public static let qtPlasmaC = PostProcessor(
        id: "qtplasmac", name: "LinuxCNC QtPlasmaC",
        notes: "QtPlasmaC handles probing, pierce height/delay and THC from its material table. No Z moves are output. Small holes use velocity reduction (M67 E3).",
        fileExtension: "ngc",
        header: ["#PlasmaCutCam  {program}  {date}", "#Material: {material} {thickness}", "{units}",
                 "G40 G49 G80 G90 G92.1 G94 G97", "G64 P{blend}", "M52 P1"],
        footer: ["{returnHome}", "M2"],
        toolChange: ["#Tool {toolNumber}: {toolName}  kerf {kerf}"],
        cutStart: ["M3 $0 S1"],
        cutEnd: ["M5 $0"],
        markStart: ["M3 $1 S1"],
        markEnd: ["M5 $1"],
        punch: ["M3 $2 S1", "G91", "G1 X0.000001", "G90", "M5 $2"],
        smallHoleStart: ["M67 E3 Q{smallHolePct}"],
        smallHoleEnd: ["M67 E3 Q0"])

    public static let grbl = PostProcessor(
        id: "grbl", name: "GRBL / FluidNC (torch on/off, no Z)",
        notes: "Torch fired with M3/M5, pierce delay via G4 (seconds). No height control output.",
        fileExtension: "nc",
        header: ["#PlasmaCutCam  {program}  {date}", "{units}", "G90 G17 G94"],
        footer: ["M5", "{returnHome}", "M2"],
        toolChange: ["#Tool {toolNumber}: {toolName}  kerf {kerf}"],
        cutStart: ["M3 S1000", "G4 P{pierceDelay}"],
        cutEnd: ["M5"],
        markStart: ["M3 S1000"],
        markEnd: ["M5"],
        punch: ["M3 S1000", "G4 P{pierceDelay}", "M5"])

    public init(id: String, name: String, notes: String, fileExtension: String,
                header: [String], footer: [String], toolChange: [String],
                cutStart: [String], cutEnd: [String], markStart: [String], markEnd: [String], punch: [String],
                smallHoleStart: [String] = [], smallHoleEnd: [String] = []) {
        self.id = id; self.name = name; self.notes = notes; self.fileExtension = fileExtension
        self.header = header; self.footer = footer; self.toolChange = toolChange
        self.cutStart = cutStart; self.cutEnd = cutEnd; self.markStart = markStart; self.markEnd = markEnd
        self.punch = punch; self.smallHoleStart = smallHoleStart; self.smallHoleEnd = smallHoleEnd
    }

    /// The file to write for a name chosen in a save panel: adds this post's extension when there is
    /// none, and removes a repeated one ("Job.nc.nc" → "Job.nc"). Another extension the user typed is kept.
    public func outputURL(for url: URL) -> URL {
        let ext = fileExtension.lowercased()
        guard !ext.isEmpty else { return url }
        var u = url
        while u.pathExtension.lowercased() == ext && u.deletingPathExtension().pathExtension.lowercased() == ext {
            u = u.deletingPathExtension()
        }
        if u.pathExtension.isEmpty { u = u.appendingPathExtension(fileExtension) }
        return u
    }

    // MARK: Generation

    public func generate(project: Project, toolpath: Toolpath, programName: String? = nil) -> String {
        var w = Writer(post: self, units: project.units)
        let stats = toolpath.stats(project)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let mins = Int(stats.seconds) / 60, secs = Int(stats.seconds) % 60

        var vars: [String: String] = [
            "units": project.units == .mm ? "G21" : "G20",
            "date": df.string(from: Date()),
            "program": programName ?? project.name,
            "material": project.sheet.material,
            "thickness": w.lenStr(project.sheet.thickness) + project.units.label,
            "safeZ": w.len(project.machine.safeZ),
            "probeDepth": w.len(project.machine.probeDepth),
            "probeFeed": w.len(project.machine.probeFeed),
            "switchOffset": w.len(project.machine.switchOffset),
            "plungeFeed": w.len(project.machine.plungeRate),
            "blend": w.len(0.1),
            "cutCount": "\(toolpath.cuts.count)",
            "cutLength": w.lenStr(stats.cutLength) + project.units.label,
            "time": String(format: "%d:%02d", mins, secs),
            "returnHome": project.machine.returnToOrigin ? "G0 X0 Y0" : "",
            "ohmic": project.machine.ohmicProbe ? "1" : "0",
            "stopAfterPierce": project.machine.stopAfterPierceThickness > 0 &&
                project.sheet.thickness >= project.machine.stopAfterPierceThickness - 1e-9 ? "1" : "0",
        ]
        let thcFeed = w.fmt(project.machine.thcZFeed / project.units.factor, project.units == .mm ? 0 : 1)
        vars["thcFeed"] = thcFeed

        w.emit(header, vars)
        var lastTool: UUID?
        var pos: Vec2?
        for cut in toolpath.cuts {
            guard let tool = project.tool(cut.toolID) else { continue }
            vars["toolNumber"] = "\(tool.number)"
            vars["toolName"] = tool.name
            vars["kerf"] = w.lenStr(tool.kerf)
            vars["amps"] = w.fmt(tool.amps, 1)
            vars["pierceHeight"] = w.len(tool.pierceHeight)
            vars["cutHeight"] = w.len(tool.cutHeight)
            vars["pierceDelay"] = w.fmt(tool.pierceDelay, 2)
            vars["pierceDelayMs"] = "\(Int((tool.pierceDelay * 1000).rounded()))"
            vars["feed"] = w.len(cut.feed)
            vars["smallHolePct"] = w.fmt(tool.feed > 0 ? cut.feed / tool.feed * 100 : 100, 0)
            vars["arcVoltage"] = w.fmt(tool.arcVoltage, 1)
            let thcThisCut = tool.thc && tool.kind == .plasma && !(cut.smallHole && project.machine.thcOffInSmallHoles)
            vars["thcOn"] = thcThisCut ? "M667 F" + thcFeed : ""
            vars["thcOff"] = tool.thc && tool.kind == .plasma ? "M666" : ""
            if lastTool != cut.toolID {
                w.emit(toolChange, vars)
                lastTool = cut.toolID
            }
            // rapid to pierce
            if pos == nil || pos!.distance(to: cut.pierce) > 1e-6 {
                vars["x"] = w.len(cut.pierce.x); vars["y"] = w.len(cut.pierce.y)
                w.emit([rapid], vars)
            }
            switch cut.kind {
            case .punch:
                w.emit(punch, vars)
                pos = cut.pierce
                continue
            case .mark: w.emit(markStart, vars)
            case .cut: w.emit(cutStart, vars)
            }
            if cut.smallHole { w.emit(smallHoleStart, vars) }
            w.lastFeed = nil
            for seg in cut.path.segments {
                w.move(seg, feed: cut.feed, vars: &vars)
            }
            if cut.smallHole { w.emit(smallHoleEnd, vars) }
            w.emit(cut.kind == .mark ? markEnd : cutEnd, vars)
            pos = cut.end
        }
        w.emit(footer, vars)
        return w.out.joined(separator: "\n") + "\n"
    }

    struct Writer {
        let post: PostProcessor
        let units: Units
        var out: [String] = []
        var lineNo: Int = 10
        var lastFeed: Double?
        var lastLine: String?

        init(post: PostProcessor, units: Units) { self.post = post; self.units = units }

        var decimals: Int { units == .mm ? post.decimalsMM : post.decimalsInch }

        func fmt(_ v: Double, _ dec: Int) -> String {
            var s = String(format: "%.\(dec)f", v)
            if s.contains(".") {
                while s.hasSuffix("0") { s.removeLast() }
                if s.hasSuffix(".") { s.removeLast() }
            }
            if s == "-0" { s = "0" }
            return s
        }
        /// Length (mm) converted to output units.
        func len(_ mm: Double) -> String { fmt(mm / units.factor, decimals) }
        func lenStr(_ mm: Double) -> String { fmt(mm / units.factor, units == .mm ? 2 : 3) }

        mutating func emit(_ lines: [String], _ vars: [String: String]) {
            for raw in lines {
                var line = PostProcessor.expand(raw, vars)
                let isComment = line.hasPrefix("#")
                if isComment {
                    line = post.commentStart + String(line.dropFirst()).replacingOccurrences(of: "(", with: "[")
                        .replacingOccurrences(of: ")", with: "]") + post.commentEnd
                }
                line = line.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
                // drop a repeated rapid (e.g. safe-Z retract at end of cut followed by the same in the footer)
                if line.hasPrefix("G0 ") && lastLine == line { continue }
                lastLine = line
                if post.lineNumbers && !isComment { line = "N\(lineNo) " + line; lineNo += 10 }
                out.append(line)
            }
        }

        mutating func move(_ seg: Segment, feed: Double, vars: inout [String: String]) {
            if seg.isArc && post.useArcs {
                let g = seg.arcGeom
                // very large radius arcs are output as lines
                if g.radius < 50000 {
                    // split arcs > 180° to keep controllers happy
                    if abs(g.sweep) > .pi + 1e-9 {
                        let (a, b) = (seg.sub(0, 0.5), seg.sub(0.5, 1))
                        move(a, feed: feed, vars: &vars); move(b, feed: feed, vars: &vars)
                        return
                    }
                    vars["x"] = len(seg.p1.x); vars["y"] = len(seg.p1.y)
                    vars["i"] = len(g.center.x - seg.p0.x); vars["j"] = len(g.center.y - seg.p0.y)
                    vars["F"] = feedWord(feed)
                    emit([g.sweep < 0 ? post.arcCW : post.arcCCW], vars)
                    return
                }
            }
            if seg.isArc {
                let pts = seg.discretize(tolerance: 0.01)
                for p in pts.dropFirst() { line(to: p, feed: feed, vars: &vars) }
            } else {
                line(to: seg.p1, feed: feed, vars: &vars)
            }
        }

        mutating func line(to p: Vec2, feed: Double, vars: inout [String: String]) {
            vars["x"] = len(p.x); vars["y"] = len(p.y)
            vars["F"] = feedWord(feed)
            emit([post.linear], vars)
        }

        mutating func feedWord(_ f: Double) -> String {
            if let lf = lastFeed, abs(lf - f) < 1e-6 { return "" }
            lastFeed = f
            return " F" + fmt(f / units.factor, units == .mm ? 0 : 1)
        }
    }

    static func expand(_ template: String, _ vars: [String: String]) -> String {
        var result = ""
        var i = template.startIndex
        while i < template.endIndex {
            let c = template[i]
            if c == "{", let close = template[i...].firstIndex(of: "}") {
                let name = String(template[template.index(after: i)..<close])
                if let v = vars[name] {
                    result += v
                    i = template.index(after: close)
                    continue
                }
            }
            result.append(c)
            i = template.index(after: i)
        }
        return result
    }
}

/// Loads built-in and user post processors (JSON files in Application Support/PlasmaCutCam/Posts).
public enum PostLibrary {
    public static var userDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("PlasmaCutCam/Posts", isDirectory: true)
    }

    public static func all() -> [PostProcessor] {
        var list = PostProcessor.builtIns
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: userDirectory, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension.lowercased() == "json" {
                if let data = try? Data(contentsOf: f), let p = try? JSONDecoder().decode(PostProcessor.self, from: data) {
                    list.removeAll { $0.id == p.id }
                    list.append(p)
                }
            }
        }
        return list
    }

    public static func post(id: String) -> PostProcessor {
        all().first { $0.id == id } ?? PostProcessor.massoDTHC
    }

    /// Writes a copy of a post to the user folder so it can be edited.
    @discardableResult
    public static func exportForEditing(_ post: PostProcessor) throws -> URL {
        try FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        var copy = post
        copy.id = post.id + "-custom"
        copy.name = post.name + " (custom)"
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let url = userDirectory.appendingPathComponent(copy.id + ".json")
        try enc.encode(copy).write(to: url)
        return url
    }
}
