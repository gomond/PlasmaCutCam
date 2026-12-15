import Foundation

public struct ImportResult: Sendable {
    public var contours: [Contour]
    public var warnings: [String]
    /// Human readable description of the units found in the file.
    public var unitsNote: String
}

public enum ImportError: LocalizedError {
    case unreadable(String)
    case unsupported(String)
    case empty
    public var errorDescription: String? {
        switch self {
        case .unreadable(let s): return "Could not read file: \(s)"
        case .unsupported(let s): return s
        case .empty: return "No usable geometry was found in the file."
        }
    }
}

public enum Importer {
    /// Imports DXF or SVG by file extension and chains the geometry into contours.
    public static func importFile(_ url: URL, chainTolerance: Double = 0.05) throws -> ImportResult {
        let ext = url.pathExtension.lowercased()
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw ImportError.unreadable(error.localizedDescription) }
        switch ext {
        case "dxf": return try DXFImporter.importData(data, chainTolerance: chainTolerance)
        case "svg": return try SVGImporter.importData(data, chainTolerance: chainTolerance)
        case "sc", "solidcraft":
            var parts = try SolidCraftImporter.importFile(url, chainTolerance: chainTolerance)
            if parts.count > 1 { parts[0].result.warnings.append("Only body \(parts[0].body) of \(parts.count) was imported.") }
            return parts[0].result
        default: throw ImportError.unsupported("Unsupported file type .\(ext) – use DXF, SVG or a SolidCraft design (.sc).")
        }
    }

    /// File extensions that can be imported as drawings.
    public static let extensions: Set<String> = ["dxf", "svg", "sc", "solidcraft"]

    /// Imports a file as one or more parts: a SolidCraft design gives one part per body,
    /// named "<file> – <body>" when there are several; DXF and SVG give one part named after the file.
    public static func importParts(_ url: URL, chainTolerance: Double = 0.05) throws -> [(name: String, result: ImportResult)] {
        let base = url.deletingPathExtension().lastPathComponent
        switch url.pathExtension.lowercased() {
        case "sc", "solidcraft":
            let parts = try SolidCraftImporter.importFile(url, chainTolerance: chainTolerance)
            if parts.count == 1 { return [(base, parts[0].result)] }
            return parts.map { ("\(base) \u{2013} \($0.body)", $0.result) }
        default:
            return [(base, try importFile(url, chainTolerance: chainTolerance))]
        }
    }

    /// Groups raw pieces per layer, chains open pieces and returns contours.
    static func buildContours(_ pieces: [(layer: String, pl: Polyline)], tolerance: Double) -> [Contour] {
        var byLayer: [String: [Polyline]] = [:]
        var order: [String] = []
        for p in pieces {
            if byLayer[p.layer] == nil { order.append(p.layer) }
            byLayer[p.layer, default: []].append(p.pl)
        }
        var out: [Contour] = []
        for layer in order {
            let list = byLayer[layer]!
            var open: [Polyline] = []
            var closed: [Polyline] = []
            for pl in list {
                guard pl.segmentCount > 0 else { continue }
                if pl.closed {
                    let c = pl.cleaned()
                    // the same closed shape twice (e.g. two identical CIRCLEs) would be cut twice
                    if !closed.contains(where: { Chainer.sameClosed($0, c, tolerance: tolerance) }) { closed.append(c) }
                } else {
                    open.append(pl)
                }
            }
            for pl in closed { out.append(Contour(polyline: pl, layer: layer)) }
            for pl in Chainer.chainCleaned(open, closed: closed, tolerance: tolerance) {
                out.append(Contour(polyline: pl, layer: layer))
            }
        }
        return out.filter { $0.polyline.segmentCount > 0 }
    }
}

/// ASCII DXF reader: LINE, ARC, CIRCLE, LWPOLYLINE, POLYLINE, ELLIPSE, SPLINE, INSERT (blocks).
public enum DXFImporter {
    struct Pair { let code: Int; let value: String }

    struct Entity {
        var type: String
        var pairs: [Pair]
        var vertices: [Entity] = []

        func str(_ code: Int) -> String? { pairs.first { $0.code == code }?.value }
        func dbl(_ code: Int, _ def: Double = 0) -> Double { str(code).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? def }
        func int(_ code: Int, _ def: Int = 0) -> Int { str(code).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? def }
        func all(_ code: Int) -> [Double] { pairs.filter { $0.code == code }.compactMap { Double($0.value.trimmingCharacters(in: .whitespaces)) } }
        var layer: String { str(8) ?? "0" }
        /// OCS with negative Z extrusion mirrors X.
        var mirrored: Bool { dbl(230, 1) < 0 }
    }

    struct Block { var name: String; var base: Vec2; var entities: [Entity] }

    public static func importData(_ data: Data, chainTolerance: Double) throws -> ImportResult {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
                ?? String(data: data, encoding: .isoLatin1) else { throw ImportError.unreadable("unknown text encoding") }
        if text.hasPrefix("AutoCAD Binary DXF") { throw ImportError.unsupported("Binary DXF is not supported – save as ASCII DXF.") }
        let pairs = parsePairs(text)
        var warnings: [String] = []

        // header units
        var insUnits = 0
        if let idx = pairs.firstIndex(where: { $0.code == 9 && $0.value.trimmingCharacters(in: .whitespaces) == "$INSUNITS" }),
           idx + 1 < pairs.count, pairs[idx + 1].code == 70 {
            insUnits = Int(pairs[idx + 1].value.trimmingCharacters(in: .whitespaces)) ?? 0
        }
        let (scale, unitsNote): (Double, String) = {
            switch insUnits {
            case 1: return (25.4, "inches")
            case 2: return (304.8, "feet")
            case 4: return (1, "millimetres")
            case 5: return (10, "centimetres")
            case 6: return (1000, "metres")
            default: return (1, "unitless (assumed mm)")
            }
        }()

        // sections
        var blocks: [String: Block] = [:]
        var entities: [Entity] = []
        var i = 0
        while i < pairs.count {
            let p = pairs[i]
            if p.code == 0 && p.value == "SECTION", i + 1 < pairs.count {
                let name = pairs[i + 1].value
                i += 2
                var sectionPairs: [Pair] = []
                while i < pairs.count && !(pairs[i].code == 0 && pairs[i].value == "ENDSEC") {
                    sectionPairs.append(pairs[i]); i += 1
                }
                if name == "ENTITIES" { entities = groupEntities(sectionPairs) }
                if name == "BLOCKS" { blocks = parseBlocks(sectionPairs) }
            }
            i += 1
        }

        var pieces: [(layer: String, pl: Polyline)] = []
        var skipped: [String: Int] = [:]
        convert(entities, blocks: blocks, transform: .identity, depth: 0, into: &pieces, skipped: &skipped)
        for (k, v) in skipped.sorted(by: { $0.key < $1.key }) { warnings.append("Ignored \(v) \(k) entit\(v == 1 ? "y" : "ies").") }

        let scaled = pieces.map { (layer: $0.layer, pl: $0.pl.transformed(.scale(scale, scale))) }
        let contours = Importer.buildContours(scaled, tolerance: chainTolerance)
        if contours.isEmpty { throw ImportError.empty }
        return ImportResult(contours: contours, warnings: warnings, unitsNote: unitsNote)
    }

    static func parsePairs(_ text: String) -> [Pair] {
        var lines: [Substring] = []
        text.enumerateLines { line, _ in lines.append(Substring(line)) }
        var out: [Pair] = []
        out.reserveCapacity(lines.count / 2)
        var k = 0
        while k + 1 < lines.count {
            if let code = Int(lines[k].trimmingCharacters(in: .whitespaces)) {
                out.append(Pair(code: code, value: lines[k + 1].trimmingCharacters(in: .whitespaces)))
                k += 2
            } else {
                k += 1
            }
        }
        return out
    }

    static func groupEntities(_ pairs: [Pair]) -> [Entity] {
        var raw: [Entity] = []
        var current: Entity?
        for p in pairs {
            if p.code == 0 {
                if let c = current { raw.append(c) }
                current = Entity(type: p.value, pairs: [])
            } else {
                current?.pairs.append(p)
            }
        }
        if let c = current { raw.append(c) }
        // attach VERTEX records to POLYLINE
        var out: [Entity] = []
        var poly: Entity?
        for e in raw {
            if var pl = poly {
                if e.type == "VERTEX" { pl.vertices.append(e); poly = pl; continue }
                out.append(pl); poly = nil
                if e.type == "SEQEND" { continue }
            }
            if e.type == "POLYLINE" { poly = e; continue }
            out.append(e)
        }
        if let pl = poly { out.append(pl) }
        return out
    }

    static func parseBlocks(_ pairs: [Pair]) -> [String: Block] {
        let ents = groupEntities(pairs)
        var blocks: [String: Block] = [:]
        var current: Block?
        for e in ents {
            if e.type == "BLOCK" {
                current = Block(name: e.str(2) ?? "", base: Vec2(e.dbl(10), e.dbl(20)), entities: [])
            } else if e.type == "ENDBLK" {
                if let b = current { blocks[b.name] = b }
                current = nil
            } else {
                current?.entities.append(e)
            }
        }
        return blocks
    }

    static func convert(_ entities: [Entity], blocks: [String: Block], transform m: Affine, depth: Int,
                        into pieces: inout [(layer: String, pl: Polyline)], skipped: inout [String: Int]) {
        for e in entities {
            let ocs: Affine = e.mirrored ? .scale(-1, 1) : .identity
            func add(_ pl: Polyline, ocsApplies: Bool = true) {
                let t = ocsApplies ? ocs.then(m) : m
                pieces.append((e.layer, pl.transformed(t)))
            }
            switch e.type {
            case "LINE":
                let a = Vec2(e.dbl(10), e.dbl(20)), b = Vec2(e.dbl(11), e.dbl(21))
                if a.distance(to: b) > 1e-9 { add(Polyline(points: [a, b], closed: false), ocsApplies: false) }
            case "CIRCLE":
                let c = Vec2(e.dbl(10), e.dbl(20)), r = e.dbl(40)
                if r > 1e-9 { add(circle(c, r)) }
            case "ARC":
                let c = Vec2(e.dbl(10), e.dbl(20)), r = e.dbl(40)
                let a0 = e.dbl(50) * .pi / 180, a1 = e.dbl(51) * .pi / 180
                var sweep = (a1 - a0).truncatingRemainder(dividingBy: twoPi)
                if sweep <= 1e-12 { sweep += twoPi }
                if r > 1e-9 {
                    if sweep >= twoPi - 1e-9 { add(circle(c, r)) } else { add(arcPolyline(c, r, a0, sweep)) }
                }
            case "LWPOLYLINE":
                var verts: [Vertex] = []
                for p in e.pairs {
                    let v = Double(p.value) ?? 0
                    switch p.code {
                    case 10: verts.append(Vertex(Vec2(v, 0), 0))
                    case 20: if !verts.isEmpty { verts[verts.count - 1].p.y = v }
                    case 42: if !verts.isEmpty { verts[verts.count - 1].bulge = v }
                    default: break
                    }
                }
                let closed = (e.int(70) & 1) != 0
                addPoly(verts, closed: closed, add: { add($0) })
            case "POLYLINE":
                let flags = e.int(70)
                if (flags & 16) != 0 || (flags & 64) != 0 { skipped["mesh POLYLINE", default: 0] += 1; continue }
                var verts: [Vertex] = []
                for v in e.vertices {
                    let vf = v.int(70)
                    if (vf & 16) != 0 { continue } // spline frame control point
                    verts.append(Vertex(Vec2(v.dbl(10), v.dbl(20)), v.dbl(42)))
                }
                let is3D = (flags & 8) != 0
                addPoly(verts, closed: (flags & 1) != 0, add: { add($0, ocsApplies: !is3D) })
            case "ELLIPSE":
                let c = Vec2(e.dbl(10), e.dbl(20))
                let major = Vec2(e.dbl(11), e.dbl(21))
                let ratio = e.dbl(40, 1)
                let u0 = e.dbl(41, 0), u1 = e.dbl(42, twoPi)
                var sweep = (u1 - u0).truncatingRemainder(dividingBy: twoPi)
                if sweep <= 1e-9 { sweep += twoPi }
                let dir: Double = e.mirrored ? -1 : 1
                let minor = (e.mirrored ? major.rightPerp : major.leftPerp) * ratio
                let r = major.length
                if abs(ratio - 1) < 1e-6 {
                    let base = major.angle
                    if sweep >= twoPi - 1e-9 { add(circle(c, r), ocsApplies: false) } else { add(arcPolyline(c, r, base + dir * u0, dir * sweep), ocsApplies: false) }
                } else {
                    let n = Swift.max(24, Int(ceil(sweep / twoPi * Swift.max(72, r * 2))))
                    var pts: [Vec2] = []
                    for k in 0...n {
                        let u = u0 + sweep * Double(k) / Double(n)
                        pts.append(c + major * cos(u) + minor * sin(u))
                    }
                    let full = sweep >= twoPi - 1e-9
                    if full { pts.removeLast() }
                    add(Polyline(points: pts, closed: full), ocsApplies: false)
                }
            case "SPLINE":
                if let pl = spline(e) { add(pl, ocsApplies: false) } else { skipped["SPLINE", default: 0] += 1 }
            case "INSERT":
                guard depth < 8, let name = e.str(2), let block = blocks[name] else { skipped["INSERT", default: 0] += 1; continue }
                let ins = Vec2(e.dbl(10), e.dbl(20))
                let sx = e.dbl(41, 1), sy = e.dbl(42, 1)
                let rot = e.dbl(50) * .pi / 180
                let cols = Swift.max(1, e.int(70, 1)), rows = Swift.max(1, e.int(71, 1))
                let cs = e.dbl(44), rs = e.dbl(45)
                for r in 0..<rows {
                    for cc in 0..<cols {
                        let offset = Vec2(Double(cc) * cs, Double(r) * rs).rotated(by: rot)
                        let local = Affine.translation(-block.base)
                            .then(.scale(sx, sy))
                            .then(.rotation(rot))
                            .then(.translation(ins + offset))
                        convert(block.entities, blocks: blocks, transform: local.then(ocs).then(m), depth: depth + 1,
                                into: &pieces, skipped: &skipped)
                    }
                }
            case "POINT", "ATTDEF", "ATTRIB", "VIEWPORT", "SEQEND", "VERTEX":
                continue
            default:
                skipped[e.type, default: 0] += 1
            }
        }
    }

    static func addPoly(_ vertsIn: [Vertex], closed: Bool, add: (Polyline) -> Void) {
        var verts = vertsIn
        // drop duplicate consecutive points
        var cleaned: [Vertex] = []
        for v in verts {
            if let last = cleaned.last, last.p.distance(to: v.p) < 1e-9 { cleaned[cleaned.count - 1].bulge = v.bulge; continue }
            cleaned.append(v)
        }
        verts = cleaned
        var isClosed = closed
        if verts.count > 2, verts.first!.p.distance(to: verts.last!.p) < 1e-9 {
            verts.removeLast(); isClosed = true
        }
        guard verts.count >= 2 else { return }
        add(Polyline(vertices: verts, closed: isClosed))
    }

    static func circle(_ c: Vec2, _ r: Double) -> Polyline {
        Polyline(vertices: [Vertex(c + Vec2(r, 0), 1), Vertex(c - Vec2(r, 0), 1)], closed: true)
    }

    static func arcPolyline(_ c: Vec2, _ r: Double, _ a0: Double, _ sweep: Double) -> Polyline {
        if abs(sweep) > .pi {
            let s1 = Segment.arc(center: c, radius: r, startAngle: a0, sweep: sweep / 2)
            let s2 = Segment.arc(center: c, radius: r, startAngle: a0 + sweep / 2, sweep: sweep / 2)
            return Polyline(segments: [s1, Segment(s1.p1, s2.p1, s2.bulge)], closed: false)
        }
        return Polyline(segments: [Segment.arc(center: c, radius: r, startAngle: a0, sweep: sweep)], closed: false)
    }

    static func spline(_ e: DXFImporter.Entity) -> Polyline? {
        let degree = e.int(71, 3)
        let flags = e.int(70)
        let knots = e.all(40)
        let xs = e.all(10), ys = e.all(20)
        let weightsRaw = e.all(41)
        let ctrl = zip(xs, ys).map { Vec2($0, $1) }
        let closed = (flags & 1) != 0
        if ctrl.count > degree, knots.count == ctrl.count + degree + 1 {
            let w = weightsRaw.count == ctrl.count ? weightsRaw : Array(repeating: 1.0, count: ctrl.count)
            let u0 = knots[degree], u1 = knots[ctrl.count]
            guard u1 > u0 else { return nil }
            var approxLen = 0.0
            for k in 1..<ctrl.count { approxLen += ctrl[k].distance(to: ctrl[k - 1]) }
            let n = Swift.min(4000, Swift.max(ctrl.count * 12, Int(approxLen / 0.5)))
            var pts: [Vec2] = []
            for k in 0...n {
                let u = u0 + (u1 - u0) * Double(k) / Double(n)
                pts.append(deBoor(u: Swift.min(u, u1 - 1e-12 * (u1 - u0)), degree: degree, knots: knots, ctrl: ctrl, weights: w))
            }
            pts[pts.count - 1] = deBoorEnd(u1, degree: degree, knots: knots, ctrl: ctrl, weights: w, fallback: pts.last!)
            let isClosed = closed || pts.first!.distance(to: pts.last!) < 1e-6
            if isClosed && pts.count > 2 && pts.first!.distance(to: pts.last!) < 1e-6 { pts.removeLast() }
            return Polyline(points: simplify(pts, tol: 0.002), closed: isClosed && pts.count > 2)
        }
        // fit points only
        let fx = e.all(11), fy = e.all(21)
        let fit = zip(fx, fy).map { Vec2($0, $1) }
        if fit.count >= 2 { return Polyline(points: fit, closed: closed) }
        return nil
    }

    static func deBoorEnd(_ u: Double, degree: Int, knots: [Double], ctrl: [Vec2], weights: [Double], fallback: Vec2) -> Vec2 {
        // clamped splines end exactly on the last control point
        let clampedEnd = knots.suffix(degree + 1).allSatisfy { abs($0 - u) < 1e-12 }
        return clampedEnd ? ctrl.last! : fallback
    }

    static func deBoor(u: Double, degree p: Int, knots t: [Double], ctrl: [Vec2], weights w: [Double]) -> Vec2 {
        // find span k such that t[k] <= u < t[k+1]
        var k = p
        while k < ctrl.count - 1 && !(u >= t[k] && u < t[k + 1]) { k += 1 }
        var d: [(Vec2, Double)] = (0...p).map { j in
            let idx = j + k - p
            return (ctrl[idx] * w[idx], w[idx])
        }
        if p > 0 {
            for r in 1...p {
                for j in stride(from: p, through: r, by: -1) {
                    let i = j + k - p
                    let denom = t[i + p - r + 1] - t[i]
                    let alpha = denom.magnitude < 1e-15 ? 0 : (u - t[i]) / denom
                    d[j] = (d[j - 1].0 * (1 - alpha) + d[j].0 * alpha, d[j - 1].1 * (1 - alpha) + d[j].1 * alpha)
                }
            }
        }
        let (pt, wt) = d[p]
        return wt.magnitude < 1e-15 ? pt : pt / wt
    }

    /// Ramer–Douglas–Peucker simplification.
    static func simplify(_ pts: [Vec2], tol: Double) -> [Vec2] {
        guard pts.count > 2 else { return pts }
        var keep = Array(repeating: false, count: pts.count)
        keep[0] = true; keep[pts.count - 1] = true
        var stack = [(0, pts.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let seg = Segment(pts[a], pts[b])
            var maxD = 0.0, idx = a
            for i in (a + 1)..<b {
                let d = seg.distance(to: pts[i])
                if d > maxD { maxD = d; idx = i }
            }
            if maxD > tol { keep[idx] = true; stack.append((a, idx)); stack.append((idx, b)) }
        }
        return pts.enumerated().filter { keep[$0.offset] }.map { $0.element }
    }
}
