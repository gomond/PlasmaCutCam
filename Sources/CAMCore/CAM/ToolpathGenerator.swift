import Foundation

public enum CutKind: String, Codable, Sendable { case cut, mark, punch }

/// One pierce-to-torch-off motion.
public struct CutPath: Sendable {
    public var operationID: UUID
    public var toolID: UUID
    public var placementID: UUID
    public var kind: CutKind
    /// Full motion from pierce point: lead-in + contour + overcut + lead-out (open polyline).
    public var path: Polyline
    public var leadInSegments: Int
    public var leadOutSegments: Int
    public var feed: Double
    public var isHole: Bool
    public var smallHole: Bool
    /// Index of the drawing contour this cut follows (-1 if none).
    public var contour: Int = -1
    /// The user moved this cut's start point or pierce point.
    public var leadEdited = false
    /// A moved pierce point sits on the part side, or its lead-in crosses the part.
    public var leadProblem = false
    public var pierce: Vec2 { path.startPoint }
    /// Where the lead-in meets the contour.
    public var contourStart: Vec2 { leadInSegments > 0 ? path.segment(leadInSegments - 1).p1 : path.startPoint }
    public var end: Vec2 { path.endPoint }
}

public struct ToolpathStats: Sendable {
    public var cutLength: Double = 0
    public var rapidLength: Double = 0
    public var pierces: Int = 0
    public var seconds: Double = 0
    public init() {}
}

public struct Toolpath: Sendable {
    public var cuts: [CutPath] = []
    public var warnings: [String] = []
    public init() {}

    public func stats(_ project: Project) -> ToolpathStats {
        var s = ToolpathStats()
        var pos = Vec2.zero
        for c in cuts {
            let r = pos.distance(to: c.pierce)
            s.rapidLength += r
            s.seconds += r / Swift.max(project.machine.rapidRate, 1) * 60
            s.pierces += 1
            let tool = project.tool(c.toolID)
            s.seconds += (tool?.pierceDelay ?? 0) + project.machine.pierceOverhead
            let l = c.path.length
            s.cutLength += l
            s.seconds += l / Swift.max(c.feed, 1) * 60
            pos = c.end
        }
        if project.machine.returnToOrigin {
            let r = pos.distance(to: .zero)
            s.rapidLength += r
            s.seconds += r / Swift.max(project.machine.rapidRate, 1) * 60
        }
        return s
    }
}

public enum ToolpathGenerator {

    struct Loop {
        var path: Polyline        // closed (or open for on-line open contours)
        var isHole: Bool
        var depth: Int
        var holeSize: Double      // smallest bbox dimension of the original contour
        var center: Vec2          // for punch operations
        var contour = -1          // index into Drawing.contours
        var startHint: Vec2?      // user-moved start point
        var pierceHint: Vec2?     // user-moved pierce point
    }

    public static func generate(_ project: Project) -> Toolpath {
        var tp = Toolpath()
        var position = Vec2.zero

        // drawing-level nesting classification cache
        var classCache: [UUID: (depth: [Int], parent: [Int?])] = [:]
        for d in project.drawings {
            classCache[d.id] = Chainer.nestingDepths(d.contours.map { $0.polyline })
        }

        // placement checks
        for p in project.placements {
            guard let d = project.drawing(p.drawingID) else { continue }
            let bb = p.placedBounds(for: d.bounds)
            if bb.minX < -1e-6 || bb.minY < -1e-6 || bb.maxX > project.sheet.width + 1e-6 || bb.maxY > project.sheet.height + 1e-6 {
                tp.warnings.append("\(d.name) is (partly) outside the sheet.")
            }
        }

        // Parts nested inside another part's hole must be cut before that part (once the host is cut
        // free it can shift or tip, and the hole's slug drops away).
        let hosts = containment(project, classes: classCache)

        // Layers explicitly assigned to an operation are excluded from "all layers" operations.
        let claimedLayers = Set(project.operations.filter { $0.enabled }.flatMap { $0.layers })

        for op in project.operations where op.enabled {
            guard let tool = project.tool(op.toolID) else {
                tp.warnings.append("Operation '\(op.name)' has no tool selected.")
                continue
            }
            // Pre-compute offset loops per drawing (in drawing coordinates).
            var perDrawing: [UUID: [Loop]] = [:]
            for d in project.drawings where op.drawingIDs.isEmpty || op.drawingIDs.contains(d.id) {
                let (loops, warns) = buildLoops(drawing: d, op: op, tool: tool, classes: classCache[d.id]!,
                                                excluded: op.layers.isEmpty ? claimedLayers : [],
                                                thickness: project.sheet.thickness)
                perDrawing[d.id] = loops
                tp.warnings.append(contentsOf: warns)
            }

            // Order placements nearest-neighbour.
            var remaining = project.placements.filter { perDrawing[$0.drawingID] != nil }
            while !remaining.isEmpty {
                // Only placements with no uncut parts nested inside them are eligible.
                let pending = Set(remaining.map { $0.id })
                var eligible = Set(remaining.map { $0.id })
                for (child, host) in hosts where pending.contains(child) { eligible.remove(host) }
                if eligible.isEmpty { eligible = pending }   // safety net; containment can't be cyclic
                var bestIdx = 0
                var bestD = Double.infinity
                for (i, p) in remaining.enumerated() where eligible.contains(p.id) {
                    guard let d = project.drawing(p.drawingID) else { continue }
                    let bb = p.placedBounds(for: d.bounds)
                    let dist = bb.distance(to: position)
                    if dist < bestD - 1e-9 { bestD = dist; bestIdx = i }
                }
                let placement = remaining.remove(at: bestIdx)
                guard let drawing = project.drawing(placement.drawingID), let loops = perDrawing[drawing.id] else { continue }
                let m = placement.transform(for: drawing.bounds)
                let flips = m.determinant < 0

                var items: [Loop] = loops.map { l in
                    var t = l
                    t.path = l.path.transformed(m)
                    if flips && t.path.closed { t.path = t.path.reversed() }   // keep the cut direction rule
                    t.center = m.apply(l.center)
                    t.startHint = l.startHint.map(m.apply)
                    t.pierceHint = l.pierceHint.map(m.apply)
                    return t
                }
                // deepest first, nearest neighbour within the same depth
                while !items.isEmpty {
                    let maxDepth = items.map { $0.depth }.max()!
                    var bi = -1
                    var bd = Double.infinity
                    for (i, it) in items.enumerated() where it.depth == maxDepth {
                        let dist = op.kind == .punch ? it.center.distance(to: position) : it.path.distance(to: position)
                        if dist < bd { bd = dist; bi = i }
                    }
                    let it = items.remove(at: bi)
                    if let cut = makeCut(it, op: op, tool: tool, placement: placement, from: position) {
                        if cut.leadProblem {
                            tp.warnings.append("\(drawing.name): a moved pierce point is on the part side of the cut, or its lead-in crosses the part.")
                        }
                        let pz = cut.pierce
                        if pz.x < -1e-6 || pz.y < -1e-6 || pz.x > project.sheet.width + 1e-6 || pz.y > project.sheet.height + 1e-6 {
                            let w = "\(drawing.name): a pierce point is off the sheet – the torch would pierce thin air."
                            if !tp.warnings.contains(w) { tp.warnings.append(w) }
                        }
                        tp.cuts.append(cut)
                        position = cut.end
                    }
                }
            }
        }
        // de-duplicate warnings, keeping order
        var seen = Set<String>()
        tp.warnings = tp.warnings.filter { seen.insert($0).inserted }
        return tp
    }

    // MARK: - Containment

    /// Maps each placement that sits inside a hole of another placement to that host placement.
    static func containment(_ project: Project, classes: [UUID: (depth: [Int], parent: [Int?])]) -> [UUID: UUID] {
        struct Info { let id: UUID; let bounds: Rect; let probe: Vec2?; let holes: [Polyline] }
        var infos: [Info] = []
        for p in project.placements {
            guard let d = project.drawing(p.drawingID), let cls = classes[d.id] else { continue }
            let m = p.transform(for: d.bounds)
            var probe: Vec2?
            var holes: [Polyline] = []
            for (i, c) in d.contours.enumerated() where c.polyline.closed {
                let depth = cls.depth[i]
                if depth == 0 && probe == nil, let v = c.polyline.vertices.first { probe = m.apply(v.p) }
                if depth >= 0 && depth % 2 == 1 { holes.append(c.polyline.transformed(m)) }
            }
            infos.append(Info(id: p.id, bounds: p.placedBounds(for: d.bounds), probe: probe, holes: holes))
        }
        var host: [UUID: UUID] = [:]
        var hostArea: [UUID: Double] = [:]
        for child in infos {
            guard let probe = child.probe else { continue }
            for parent in infos where parent.id != child.id && !parent.holes.isEmpty {
                let pb = parent.bounds.expanded(by: 1e-6)
                guard pb.contains(child.bounds.min) && pb.contains(child.bounds.max) else { continue }
                for h in parent.holes {
                    let hb = h.bounds
                    guard hb.contains(probe), h.contains(probe) else { continue }
                    // innermost host wins (smallest hole)
                    let area = hb.width * hb.height
                    if area < hostArea[child.id] ?? .infinity { host[child.id] = parent.id; hostArea[child.id] = area }
                }
            }
        }
        return host
    }

    // MARK: - Loops

    static func buildLoops(drawing: Drawing, op: Operation, tool: Tool,
                           classes: (depth: [Int], parent: [Int?]), excluded: Set<String> = [],
                           thickness: Double = 0) -> ([Loop], [String]) {
        var loops: [Loop] = []
        var warnings: [String] = []
        let half = tool.kind == .plasma ? tool.kerf / 2 + op.allowance : 0
        for (i, c) in drawing.contours.enumerated() {
            if !op.layers.isEmpty && !op.layers.contains(c.layer) { continue }
            if excluded.contains(c.layer) { continue }
            let firstNew = loops.count
            defer {
                let start = drawing.editedStart(i), pierce = drawing.editedPierce(i)
                for k in firstNew..<loops.count {
                    loops[k].contour = i
                    loops[k].startHint = start
                    loops[k].pierceHint = pierce
                }
            }
            let pl = c.polyline
            var depth = classes.depth[i]
            var isHole = depth >= 0 && depth % 2 == 1
            if c.polyline.closed, let forced = drawing.leadEdit(i)?.hole, forced != isHole {
                // user override: a forced hole is cut before the outline around it
                isHole = forced
                depth = Swift.max(depth, 0) + 1
            }
            let bb = pl.bounds
            let size = Swift.min(bb.width, bb.height)

            if op.kind == .punch {
                guard pl.closed, isHole || depth > 0 || pl.isCircle else { continue }
                if size <= op.punchMaxDiameter + 1e-9 {
                    var center = bb.center
                    if pl.isCircle { center = pl.segment(0).arcGeom.center }
                    loops.append(Loop(path: Polyline(points: [center], closed: false), isHole: true,
                                      depth: Swift.max(depth, 0), holeSize: size, center: center))
                }
                continue
            }

            if op.kind == .plasmaCut && pl.closed && isHole && size < thickness - 1e-9 {
                warnings.append("\(drawing.name): Ø\(String(format: "%.1f", size)) mm hole is smaller than the \(String(format: "%g", thickness)) mm material – plasma holes this small are usually poor. Consider a center-punch operation and drilling.")
            }
            if !pl.closed || depth < 0 {
                if op.kind == .plasmaCut {
                    warnings.append("\(drawing.name): open contour on layer '\(c.layer)' is cut on the line (no kerf offset). Check for gaps in the drawing.")
                }
                loops.append(Loop(path: pl, isHole: false, depth: 0, holeSize: size, center: bb.center))
                continue
            }

            // normalise to CCW
            var ccw = pl.isCCW ? pl : pl.reversed()
            if op.kind == .plasmaCut && half > 1e-9 && op.side != .onLine {
                let outward: Bool
                switch op.side {
                case .auto: outward = !isHole
                case .outside: outward = true
                case .inside: outward = false
                case .onLine: outward = false
                }
                // For CCW contours left = inside, so outward offset is negative.
                let results = Offsetter.offset(ccw, by: outward ? -half : half)
                if results.isEmpty {
                    warnings.append("\(drawing.name): a \(String(format: "%.1f", size)) mm feature is too small for the kerf and was skipped.")
                    continue
                }
                for r in results {
                    ccw = r.isCCW ? r : r.reversed()
                    loops.append(Loop(path: ccw, isHole: isHole, depth: depth, holeSize: size, center: bb.center))
                }
            } else {
                loops.append(Loop(path: ccw, isHole: isHole, depth: depth, holeSize: size, center: bb.center))
            }
        }
        return (loops, warnings)
    }

    // MARK: - Cut construction

    static func makeCut(_ loop: Loop, op: Operation, tool: Tool, placement: Placement, from position: Vec2) -> CutPath? {
        let kind: CutKind = op.kind == .punch ? .punch : (op.kind == .mark ? .mark : .cut)
        if kind == .punch {
            var cut = CutPath(operationID: op.id, toolID: tool.id, placementID: placement.id, kind: .punch,
                              path: Polyline(points: [loop.center], closed: false), leadInSegments: 0, leadOutSegments: 0,
                              feed: tool.feed, isHole: true, smallHole: false)
            cut.contour = loop.contour
            return cut
        }

        var path = loop.path
        guard path.segmentCount > 0 else { return nil }

        if !path.closed {
            // open contour: start from the end nearer the torch
            if path.endPoint.distance(to: position) < path.startPoint.distance(to: position) { path = path.reversed() }
            var cut = CutPath(operationID: op.id, toolID: tool.id, placementID: placement.id, kind: kind, path: path,
                              leadInSegments: 0, leadOutSegments: 0, feed: tool.feed, isHole: false, smallHole: false)
            cut.contour = loop.contour
            return cut
        }

        // Direction. path is CCW here. Standard: outer CW, holes CCW.
        var wantCCW = loop.isHole
        if op.direction == .reversed { wantCCW.toggle() }
        if !wantCCW { path = path.reversed() }

        // Start point
        let segs = path.segments
        var startIdx = 0
        var startT = 0.0
        if let hint = loop.startHint {
            let loc = path.closestLocation(to: hint)
            startIdx = loc.index; startT = loc.t
        } else {
        switch op.startPoint {
        case .longestEdge:
            var best = -1.0
            for (i, s) in segs.enumerated() where !s.isArc {
                if s.length > best { best = s.length; startIdx = i; startT = 0.5 }
            }
            if best < 0 {
                // all arcs: start at the point nearest the previous position
                let loc = path.closestLocation(to: position)
                startIdx = loc.index; startT = loc.t
            }
        case .nearestToLast:
            let loc = path.closestLocation(to: position)
            startIdx = loc.index; startT = loc.t
        case .corner:
            var sharpest = -2.0
            for i in 0..<segs.count {
                let prev = segs[(i - 1 + segs.count) % segs.count]
                let turn = 1 - prev.tangent(at: 1).dot(segs[i].tangent(at: 0))
                if turn > sharpest + 1e-9 { sharpest = turn; startIdx = i; startT = 0 }
            }
        }
        }
        path = path.restarted(at: startIdx, t: startT)

        // Waste side normal at the start point.
        let isCCWnow = path.isCCW
        // outer contour: waste outside; hole: waste inside. For a CCW loop, left = inside.
        let wasteIsLeft: Bool = loop.isHole ? isCCWnow : !isCCWnow
        func wasteNormal(_ t: Vec2) -> Vec2 { wasteIsLeft ? t.leftPerp : t.rightPerp }

        let first = path.segment(0)
        let P = first.p0
        let T = first.tangent(at: 0)
        let N = wasteNormal(T)

        // limit lead size for holes
        func capped(_ v: Double) -> Double {
            guard loop.isHole, op.side != .outside else { return v }
            let limit = loop.holeSize * 0.2
            return Swift.min(v, limit)
        }

        var segments: [Segment] = []
        var leadInCount = 0
        var leadProblem = false
        if op.kind == .plasmaCut, let pz = loop.pierceHint {
            // User-placed pierce: straight lead-in to the start point.
            if pz.distance(to: P) > 0.05 {
                let lead = Segment(pz, P, 0)
                segments.append(lead); leadInCount = 1
                if (pz - P).dot(N) < -1e-9 { leadProblem = true }
                for s in path.segments where !leadProblem {
                    if Segment.intersections(lead, s).contains(where: { $0.0 < 1 - 1e-6 }) { leadProblem = true }
                }
            }
        } else if op.kind == .plasmaCut {
            let len = capped(op.leadIn.length)
            if len > 0.05 {
                switch op.leadIn.type {
                case .none: break
                case .line:
                    let a = op.leadIn.angle * .pi / 180
                    let S = P + N * (len * sin(a)) - T * (len * cos(a))
                    segments.append(Segment(S, P, 0)); leadInCount = 1
                case .arc:
                    let beta = Swift.max(10, Swift.min(180, op.leadIn.angle)) * .pi / 180
                    let C = P + N * len
                    let sign: Double = T.cross(N) < 0 ? 1 : -1
                    let back = Segment.arc(center: C, radius: len, startAngle: (-N).angle, sweep: sign * beta)
                    var lead = back.reversed
                    lead.p1 = P
                    segments.append(lead); leadInCount = 1
                }
            }
        }

        segments.append(contentsOf: path.segments)

        // overcut
        var endPoint = P
        var endTangent = path.segment(path.segmentCount - 1).tangent(at: 1)
        if op.kind == .plasmaCut && op.overcut > 1e-6 {
            let oc = path.prefix(length: Swift.min(op.overcut, path.length * 0.5))
            if oc.segmentCount > 0 {
                segments.append(contentsOf: oc.segments)
                let lastSeg = oc.segment(oc.segmentCount - 1)
                endPoint = lastSeg.p1
                endTangent = lastSeg.tangent(at: 1)
            }
        }

        var leadOutCount = 0
        if op.kind == .plasmaCut {
            let len = capped(op.leadOut.length)
            let Ne = wasteNormal(endTangent)
            if len > 0.05 {
                switch op.leadOut.type {
                case .none: break
                case .line:
                    let a = op.leadOut.angle * .pi / 180
                    let E = endPoint + Ne * (len * sin(a)) + endTangent * (len * cos(a))
                    segments.append(Segment(endPoint, E, 0)); leadOutCount = 1
                case .arc:
                    let beta = Swift.max(10, Swift.min(180, op.leadOut.angle)) * .pi / 180
                    let C = endPoint + Ne * len
                    let sign: Double = endTangent.cross(Ne) > 0 ? 1 : -1
                    var seg = Segment.arc(center: C, radius: len, startAngle: (-Ne).angle, sweep: sign * beta)
                    seg.p0 = endPoint
                    segments.append(seg); leadOutCount = 1
                }
            }
        }

        // snap continuity
        for i in 1..<segments.count { segments[i].p0 = segments[i - 1].p1 }

        let small = loop.isHole && loop.holeSize < op.smallHoleDiameter
        var feed = tool.feed
        if small && op.kind == .plasmaCut { feed *= Swift.max(5, Swift.min(100, op.smallHoleFeedPercent)) / 100 }

        var cut = CutPath(operationID: op.id, toolID: tool.id, placementID: placement.id, kind: kind,
                          path: Polyline(segments: segments, closed: false),
                          leadInSegments: leadInCount, leadOutSegments: leadOutCount,
                          feed: feed, isHole: loop.isHole, smallHole: small && op.kind == .plasmaCut)
        cut.contour = loop.contour
        cut.leadEdited = loop.startHint != nil || loop.pierceHint != nil
        cut.leadProblem = leadProblem
        return cut
    }
}
