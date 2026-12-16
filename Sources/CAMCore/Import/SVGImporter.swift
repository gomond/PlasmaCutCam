import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// SVG reader: path, rect, circle, ellipse, line, polyline, polygon, groups with transforms.
/// Units are derived from the root width/height + viewBox (defaults to 96 px per inch).
public enum SVGImporter {

    public static func importData(_ data: Data, chainTolerance: Double) throws -> ImportResult {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        if !parser.parse() {
            throw ImportError.unreadable(parser.parserError?.localizedDescription ?? "invalid SVG")
        }
        // Flip Y (SVG is y-down).
        let flip = Affine.scale(1, -1)
        let pieces = delegate.pieces.map { (layer: $0.layer, pl: $0.pl.transformed(flip)) }
        let contours = Importer.buildContours(pieces, tolerance: chainTolerance)
        if contours.isEmpty { throw ImportError.empty }
        var w = delegate.warnings
        if delegate.skippedText > 0 { w.append("Ignored \(delegate.skippedText) text element(s) – convert text to paths first.") }
        return ImportResult(contours: contours, warnings: w, unitsNote: delegate.unitsNote)
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var pieces: [(layer: String, pl: Polyline)] = []
        var warnings: [String] = []
        var unitsNote = "px (96/in)"
        var skippedText = 0
        var stack: [(transform: Affine, layer: String, skip: Bool)] = []
        var rootSet = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes a: [String: String]) {
            let el = name.split(separator: ":").last.map(String.init) ?? name
            let parent = stack.last ?? (Affine.identity, "0", false)
            var m = parent.transform
            var layer = parent.layer
            var skip = parent.skip

            if el == "svg" && !rootSet {
                rootSet = true
                m = rootTransform(a)
            }
            if ["defs", "clipPath", "mask", "symbol", "marker", "pattern", "metadata", "title", "desc", "style"].contains(el) { skip = true }
            if let t = a["transform"] { m = parseTransform(t).then(m) }
            if el == "g" {
                if a["inkscape:groupmode"] == "layer", let l = a["inkscape:label"] { layer = l }
                else if parent.layer == "0", let id = a["id"], !id.hasPrefix("g") { layer = id }
            }
            stack.append((m, layer, skip))
            guard !skip else { return }
            if a["display"] == "none" || (a["style"]?.contains("display:none") ?? false) { return }

            func num(_ k: String, _ d: Double = 0) -> Double { a[k].flatMap(parseLength) ?? d }
            var local: [Polyline] = []
            switch el {
            case "path":
                if let d = a["d"] { local = PathParser(d).parse() }
            case "rect":
                let x = num("x"), y = num("y"), w = num("width"), h = num("height")
                var rx = a["rx"].flatMap(parseLength), ry = a["ry"].flatMap(parseLength)
                if rx == nil { rx = ry }; if ry == nil { ry = rx }
                let r = Swift.min(rx ?? 0, w / 2, h / 2)
                if w > 0 && h > 0 {
                    if r > 1e-9 && abs((rx ?? 0) - (ry ?? 0)) < 1e-9 {
                        let k = tan(Double.pi / 8)
                        local = [Polyline(vertices: [
                            Vertex(Vec2(x + r, y), 0), Vertex(Vec2(x + w - r, y), k),
                            Vertex(Vec2(x + w, y + r), 0), Vertex(Vec2(x + w, y + h - r), k),
                            Vertex(Vec2(x + w - r, y + h), 0), Vertex(Vec2(x + r, y + h), k),
                            Vertex(Vec2(x, y + h - r), 0), Vertex(Vec2(x, y + r), k),
                        ], closed: true)]
                    } else {
                        local = [Polyline(points: [Vec2(x, y), Vec2(x + w, y), Vec2(x + w, y + h), Vec2(x, y + h)], closed: true)]
                    }
                }
            case "circle":
                let r = num("r")
                if r > 0 {
                    let c = Vec2(num("cx"), num("cy"))
                    local = [Polyline(vertices: [Vertex(c + Vec2(r, 0), 1), Vertex(c - Vec2(r, 0), 1)], closed: true)]
                }
            case "ellipse":
                let rx = num("rx"), ry = num("ry"), c = Vec2(num("cx"), num("cy"))
                if rx > 0 && ry > 0 {
                    if abs(rx - ry) < 1e-9 {
                        local = [Polyline(vertices: [Vertex(c + Vec2(rx, 0), 1), Vertex(c - Vec2(rx, 0), 1)], closed: true)]
                    } else {
                        let n = 144
                        local = [Polyline(points: (0..<n).map { k in
                            let t = Double(k) / Double(n) * twoPi
                            return c + Vec2(rx * cos(t), ry * sin(t))
                        }, closed: true)]
                    }
                }
            case "line":
                local = [Polyline(points: [Vec2(num("x1"), num("y1")), Vec2(num("x2"), num("y2"))], closed: false)]
            case "polyline", "polygon":
                let nums = PathParser.numbers(a["points"] ?? "")
                var pts: [Vec2] = []
                var k = 0
                while k + 1 < nums.count { pts.append(Vec2(nums[k], nums[k + 1])); k += 2 }
                if pts.count >= 2 { local = [Polyline(points: pts, closed: el == "polygon")] }
            case "text", "tspan", "image", "use":
                if el == "text" { skippedText += 1 }
            default:
                break
            }
            for pl in local where pl.segmentCount > 0 {
                pieces.append((layer, pl.transformed(m)))
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = stack.popLast()
        }

        func rootTransform(_ a: [String: String]) -> Affine {
            let pxToMM = 25.4 / 96
            func mm(_ s: String?) -> Double? {
                guard let s = s?.trimmingCharacters(in: .whitespaces), !s.hasSuffix("%") else { return nil }
                let units: [(String, Double)] = [("mm", 1), ("cm", 10), ("in", 25.4), ("pt", 25.4 / 72), ("pc", 25.4 / 6), ("px", pxToMM)]
                for (u, f) in units where s.hasSuffix(u) {
                    return Double(s.dropLast(u.count)).map { $0 * f }
                }
                return Double(s).map { $0 * pxToMM }
            }
            let w = mm(a["width"]), h = mm(a["height"])
            if let vb = a["viewBox"] {
                let n = PathParser.numbers(vb)
                if n.count == 4, n[2] > 0, n[3] > 0 {
                    let sx = w.map { $0 / n[2] } ?? pxToMM
                    let sy = h.map { $0 / n[3] } ?? sx
                    let s = w != nil ? sx : sy
                    unitsNote = w != nil ? "document size \(a["width"] ?? "")" : "px (96/in)"
                    return Affine.translation(Vec2(-n[0], -n[1])).then(.scale(s, s))
                }
            }
            if a["width"] != nil { unitsNote = "document size \(a["width"]!)" }
            return .scale(pxToMM, pxToMM)
        }
    }

    static func parseLength(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        for u in ["px", "mm", "pt", "cm", "in"] where t.hasSuffix(u) {
            return Double(t.dropLast(u.count))
        }
        return Double(t)
    }

    static func parseTransform(_ s: String) -> Affine {
        var result = Affine.identity
        let scanner = s.replacingOccurrences(of: ",", with: " ")
        var rest = Substring(scanner)
        while let open = rest.firstIndex(of: "("), let close = rest.firstIndex(of: ")") {
            let name = rest[..<open].trimmingCharacters(in: .whitespaces)
            let args = PathParser.numbers(String(rest[rest.index(after: open)..<close]))
            var t = Affine.identity
            switch name {
            case "matrix" where args.count == 6:
                t = Affine(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5])
            case "translate":
                t = .translation(Vec2(args.first ?? 0, args.count > 1 ? args[1] : 0))
            case "scale":
                let sx = args.first ?? 1
                t = .scale(sx, args.count > 1 ? args[1] : sx)
            case "rotate":
                let ang = (args.first ?? 0) * .pi / 180
                if args.count == 3 {
                    let c = Vec2(args[1], args[2])
                    t = Affine.translation(-c).then(.rotation(ang)).then(.translation(c))
                } else { t = .rotation(ang) }
            case "skewX":
                t = Affine(a: 1, b: 0, c: tan((args.first ?? 0) * .pi / 180), d: 1, tx: 0, ty: 0)
            case "skewY":
                t = Affine(a: 1, b: tan((args.first ?? 0) * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            default: break
            }
            // SVG transform lists apply right-to-left
            result = t.then(result)
            rest = rest[rest.index(after: close)...]
        }
        return result
    }
}

/// SVG path data parser producing polylines (lines + circular arcs; curves are flattened).
struct PathParser {
    let tokens: [Token]
    enum Token { case cmd(Character), num(Double) }

    init(_ d: String) { tokens = PathParser.tokenize(d) }

    static func numbers(_ s: String) -> [Double] {
        tokenize(s).compactMap { if case .num(let v) = $0 { return v } else { return nil } }
    }

    static func tokenize(_ s: String) -> [Token] {
        var out: [Token] = []
        let chars = Array(s.utf8)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if (c >= 65 && c <= 90) || (c >= 97 && c <= 122), c != 101, c != 69 { // letters except e/E
                out.append(.cmd(Character(UnicodeScalar(c)))); i += 1; continue
            }
            if c == 45 || c == 43 || c == 46 || (c >= 48 && c <= 57) {
                var j = i
                if chars[j] == 45 || chars[j] == 43 { j += 1 }
                var seenDot = false, seenExp = false
                while j < chars.count {
                    let d = chars[j]
                    if d >= 48 && d <= 57 { j += 1 }
                    else if d == 46 && !seenDot && !seenExp { seenDot = true; j += 1 }
                    else if (d == 101 || d == 69) && !seenExp {
                        seenExp = true; j += 1
                        if j < chars.count && (chars[j] == 45 || chars[j] == 43) { j += 1 }
                    } else { break }
                }
                if let v = Double(String(decoding: chars[i..<j], as: UTF8.self)) { out.append(.num(v)) }
                i = Swift.max(j, i + 1)
                continue
            }
            i += 1
        }
        return out
    }

    func parse() -> [Polyline] {
        var result: [Polyline] = []
        var segs: [Segment] = []
        var cur = Vec2.zero, start = Vec2.zero
        var lastCtrl: Vec2?
        var lastCmd: Character = " "
        var idx = 0
        var cmd: Character = " "

        func finish(closed: Bool) {
            if !segs.isEmpty {
                if closed && segs.last!.p1.distance(to: segs.first!.p0) > 1e-9 { segs.append(Segment(segs.last!.p1, segs.first!.p0)) }
                if closed { segs[segs.count - 1].p1 = segs[0].p0 }
                result.append(Polyline(segments: segs, closed: closed && segs.count >= 2))
            }
            segs = []
        }
        func next() -> Double { if idx < tokens.count, case .num(let v) = tokens[idx] { idx += 1; return v }; idx += 1; return 0 }
        func addLine(_ p: Vec2) { if p.distance(to: cur) > 1e-12 { segs.append(Segment(cur, p)) }; cur = p }
        func addPoints(_ pts: [Vec2]) { for p in pts.dropFirst() { addLine(p) } }

        while idx < tokens.count {
            if case .cmd(let c) = tokens[idx] { cmd = c; idx += 1 } else if cmd == " " { idx += 1; continue }
            let rel = cmd.isLowercase
            let base = rel ? cur : .zero
            switch cmd.uppercased().first! {
            case "M":
                finish(closed: false)
                cur = base + Vec2(next(), next()); start = cur
                cmd = rel ? "l" : "L"   // subsequent pairs are lineto
            case "L": addLine(base + Vec2(next(), next()))
            case "H": addLine(Vec2((rel ? cur.x : 0) + next(), cur.y))
            case "V": addLine(Vec2(cur.x, (rel ? cur.y : 0) + next()))
            case "Z":
                if cur.distance(to: start) > 1e-12 { addLine(start) }
                finish(closed: true)
                cur = start
            case "C":
                let c1 = base + Vec2(next(), next()), c2 = base + Vec2(next(), next()), p = base + Vec2(next(), next())
                addPoints(PathParser.cubic(cur, c1, c2, p)); lastCtrl = c2
            case "S":
                let c1 = ("CScs".contains(lastCmd) && lastCtrl != nil) ? cur * 2 - lastCtrl! : cur
                let c2 = base + Vec2(next(), next()), p = base + Vec2(next(), next())
                addPoints(PathParser.cubic(cur, c1, c2, p)); lastCtrl = c2
            case "Q":
                let c = base + Vec2(next(), next()), p = base + Vec2(next(), next())
                addPoints(PathParser.quad(cur, c, p)); lastCtrl = c
            case "T":
                let c = ("QTqt".contains(lastCmd) && lastCtrl != nil) ? cur * 2 - lastCtrl! : cur
                let p = base + Vec2(next(), next())
                addPoints(PathParser.quad(cur, c, p)); lastCtrl = c
            case "A":
                let rx = abs(next()), ry = abs(next()), rot = next() * .pi / 180
                let large = next() != 0, sweepFlag = next() != 0
                let p = base + Vec2(next(), next())
                segs.append(contentsOf: PathParser.arc(cur, p, rx, ry, rot, large, sweepFlag))
                cur = p
            default:
                idx += 1
            }
            lastCmd = cmd
            if !"CSQTcsqt".contains(cmd) { lastCtrl = nil }
        }
        finish(closed: false)
        return result
    }

    static func cubic(_ p0: Vec2, _ c1: Vec2, _ c2: Vec2, _ p1: Vec2) -> [Vec2] {
        let len = p0.distance(to: c1) + c1.distance(to: c2) + c2.distance(to: p1)
        let n = Swift.min(400, Swift.max(8, Int(len / 0.5)))
        return (0...n).map { k in
            let t = Double(k) / Double(n), u = 1 - t
            return p0 * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + p1 * (t * t * t)
        }
    }

    static func quad(_ p0: Vec2, _ c: Vec2, _ p1: Vec2) -> [Vec2] {
        let len = p0.distance(to: c) + c.distance(to: p1)
        let n = Swift.min(400, Swift.max(8, Int(len / 0.5)))
        return (0...n).map { k in
            let t = Double(k) / Double(n), u = 1 - t
            return p0 * (u * u) + c * (2 * u * t) + p1 * (t * t)
        }
    }

    /// SVG endpoint arc -> segments (true arcs when circular, otherwise flattened).
    static func arc(_ p0: Vec2, _ p1: Vec2, _ rxIn: Double, _ ryIn: Double, _ phi: Double, _ large: Bool, _ sweep: Bool) -> [Segment] {
        if p0.distance(to: p1) < 1e-12 { return [] }
        var rx = rxIn, ry = ryIn
        if rx < 1e-12 || ry < 1e-12 { return [Segment(p0, p1)] }
        let cp = cos(phi), sp = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cp * dx + sp * dy, y1 = -sp * dx + cp * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { let s = lambda.squareRoot(); rx *= s; ry *= s }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = (Swift.max(0, num) / den).squareRoot()
        if large == sweep { coef = -coef }
        let cx1 = coef * rx * y1 / ry, cy1 = -coef * ry * x1 / rx
        let center = Vec2(cp * cx1 - sp * cy1 + (p0.x + p1.x) / 2, sp * cx1 + cp * cy1 + (p0.y + p1.y) / 2)
        func ang(_ u: Vec2, _ v: Vec2) -> Double { atan2(u.cross(v), u.dot(v)) }
        let v1 = Vec2((x1 - cx1) / rx, (y1 - cy1) / ry)
        let v2 = Vec2((-x1 - cx1) / rx, (-y1 - cy1) / ry)
        let theta1 = ang(Vec2(1, 0), v1)
        var dtheta = ang(v1, v2)
        if !sweep && dtheta > 0 { dtheta -= twoPi }
        if sweep && dtheta < 0 { dtheta += twoPi }
        if abs(rx - ry) < 1e-9 * Swift.max(rx, 1) {
            // circular: in SVG's y-down space a positive sweep is clockwise visually, but mathematically it's
            // still a positive angle in this coordinate system, so the bulge keeps the sign of dtheta.
            let n = abs(dtheta) > .pi ? 2 : 1
            var out: [Segment] = []
            var a = p0
            for k in 1...n {
                let b = k == n ? p1 : center + Vec2.polar(rx, theta1 + phi + dtheta * Double(k) / Double(n))
                out.append(Segment(a, b, tan(dtheta / Double(n) / 4)))
                a = b
            }
            return out
        }
        let n = Swift.max(8, Int(abs(dtheta) / (twoPi / 144)))
        var pts: [Vec2] = []
        for k in 0...n {
            let t = theta1 + dtheta * Double(k) / Double(n)
            let x = rx * cos(t), y = ry * sin(t)
            pts.append(Vec2(cp * x - sp * y + center.x, sp * x + cp * y + center.y))
        }
        pts[0] = p0; pts[pts.count - 1] = p1
        return zip(pts, pts.dropFirst()).map { Segment($0, $1) }
    }
}
