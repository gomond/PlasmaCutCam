import Foundation

/// True-shape nesting on a conservative raster.
///
/// Each part is rasterised onto a fine grid (cell size `c`) so that a cell is set whenever any point of
/// the part's material touches it (cells crossed by an edge, plus cells whose centre is inside). A second
/// mask is that one grown by the part spacing with an exact cell-distance structuring element, so a part
/// whose grown mask does not overlap any placed material is at least `spacing` away from every other
/// part. Parts are placed largest first at the first free position in gravity order (left-most then
/// lowest, or lowest then left-most), trying each allowed rotation. Holes of placed parts stay free in
/// the grid, so smaller parts drop into them.
public enum TrueShapeNester {

    // MARK: - Bit rows

    /// A 2D bitset: bit `x` of row `y` is cell (x, y).
    struct Bits: Equatable {
        let width: Int
        let height: Int
        /// Words per row. Grids get one spare word so shifted reads never run past the row.
        let stride: Int
        var words: [UInt64]

        init(width: Int, height: Int, spareWord: Bool = false) {
            self.width = Swift.max(0, width)
            self.height = Swift.max(0, height)
            stride = (self.width + 63) / 64 + (spareWord ? 1 : 0)
            words = [UInt64](repeating: 0, count: Swift.max(1, stride * self.height))
        }

        @inline(__always) func get(_ x: Int, _ y: Int) -> Bool {
            (words[y * stride + (x >> 6)] >> UInt64(x & 63)) & 1 == 1
        }

        @inline(__always) mutating func set(_ x: Int, _ y: Int) {
            words[y * stride + (x >> 6)] |= 1 << UInt64(x & 63)
        }

        mutating func setRun(_ y: Int, _ x0: Int, _ x1: Int) {
            guard x0 <= x1 else { return }
            for x in x0...x1 { set(x, y) }
        }

        func row(_ y: Int) -> [UInt64] { Array(words[(y * stride)..<((y + 1) * stride)]) }

        mutating func orRow(_ y: Int, _ r: [UInt64]) {
            let base = y * stride
            for k in 0..<Swift.min(stride, r.count) { words[base + k] |= r[k] }
        }

        var count: Int { words.reduce(0) { $0 + $1.nonzeroBitCount } }
    }

    /// `r` shifted towards higher x by `s` cells.
    static func shiftUp(_ r: [UInt64], _ s: Int) -> [UInt64] {
        if s == 0 { return r }
        let n = r.count, ws = s >> 6, bs = UInt64(s & 63)
        var o = [UInt64](repeating: 0, count: n)
        if ws >= n { return o }
        for k in ws..<n {
            var v = r[k - ws] << bs
            if bs != 0 && k - ws - 1 >= 0 { v |= r[k - ws - 1] >> (64 - bs) }
            o[k] = v
        }
        return o
    }

    /// `r` shifted towards lower x by `s` cells.
    static func shiftDown(_ r: [UInt64], _ s: Int) -> [UInt64] {
        if s == 0 { return r }
        let n = r.count, ws = s >> 6, bs = UInt64(s & 63)
        var o = [UInt64](repeating: 0, count: n)
        if ws >= n { return o }
        for k in 0..<(n - ws) {
            var v = r[k + ws] >> bs
            if bs != 0 && k + ws + 1 < n { v |= r[k + ws + 1] << (64 - bs) }
            o[k] = v
        }
        return o
    }

    /// Smears a row horizontally so every set cell also sets its neighbours within `by` cells.
    static func smear(_ row: [UInt64], by: Int) -> [UInt64] {
        var r = row
        var covered = 0
        while covered < by {
            let s = Swift.min(covered + 1, by - covered)
            let a = shiftUp(r, s), b = shiftDown(r, s)
            for k in r.indices { r[k] |= a[k] | b[k] }
            covered += s
        }
        return r
    }

    // MARK: - Masks

    /// A packed raster with per-row non-empty word ranges, ready for fast collision tests.
    struct Mask {
        let w: Int
        let h: Int
        let stride: Int
        let bits: [UInt64]
        let lo: [Int]
        let hi: [Int]
        /// Non-empty rows, middle-out (collisions tend to show up away from the extremities first).
        let order: [Int]

        init(_ b: Bits) {
            w = b.width; h = b.height; stride = b.stride; bits = b.words
            var lo = [Int](repeating: 0, count: b.height), hi = lo
            var rows: [Int] = []
            for y in 0..<b.height {
                var first = -1, last = -1
                for k in 0..<b.stride where b.words[y * b.stride + k] != 0 {
                    if first < 0 { first = k }
                    last = k
                }
                if first >= 0 { lo[y] = first; hi[y] = last + 1; rows.append(y) }
            }
            self.lo = lo; self.hi = hi
            let mid = Double(b.height - 1) / 2
            order = rows.sorted { abs(Double($0) - mid) < abs(Double($1) - mid) }
        }
    }

    /// One drawing at one rotation, rasterised.
    struct Shape {
        let rotation: Double
        /// Material.
        let u: Mask
        /// Material grown by the spacing (same frame as `u`).
        let d: Mask
        let uBits: Bits
        /// Local coordinates of the lower-left corner of mask cell (0, 0).
        let origin: Vec2
        /// Tight bounds of the part in local coordinates (rotated, corner bbox at the origin).
        let localMin: Vec2
        let localMax: Vec2
        /// Centre of the material in local coordinates.
        let centroid: Vec2
    }

    /// Structuring element of the spacing: `hw[|dy|]` is the half-width (in cells) for a row offset.
    /// Two cells offset by (dx, dy) hold points closer than `spacing` only if
    /// (max(|dx|-1,0)·cw)² + (max(|dy|-1,0)·ch)² < spacing².
    static func structuringElement(spacing: Double, cw: Double, ch: Double) -> [Int] {
        guard spacing > 1e-9 else { return [0] }
        var hw: [Int] = []
        var dy = 0
        while true {
            let my = Double(Swift.max(dy - 1, 0)) * ch
            if my >= spacing { break }
            hw.append(Int(((spacing * spacing - my * my).squareRoot() / cw).rounded(.down)) + 1)
            dy += 1
        }
        return hw
    }

    /// Grid cell size in mm.
    public static func cellSize(_ ns: NestSettings, sheet: Sheet) -> Double {
        if ns.resolution > 0 { return Swift.max(0.05, ns.resolution) }
        let byArea = (Swift.max(1, sheet.width * sheet.height) / 2.5e6).squareRoot()
        let bySpacing = Swift.max(ns.spacing / 3, 0.5)
        return Swift.min(Swift.max(Swift.min(byArea, bySpacing), 0.5), 3)
    }

    // MARK: - Part geometry

    /// The contours that describe a part's physical outline for nesting.
    struct Outline {
        /// Closed loops filled even-odd (outer boundaries, through-cut holes, parts inside holes).
        var loops: [Polyline]
        /// Whether each loop bounds a hole (material outside it) rather than material inside it.
        var holes: [Bool]
        /// Open contours: their cells are marked but not filled.
        var lines: [Polyline]
    }

    static func outline(of d: Drawing, project: Project, partsInHoles: Bool) -> Outline {
        let polys = d.contours.map { $0.polyline }
        let (depth, _) = Chainer.nestingDepths(polys)

        // Which layers are cut right through? (Marking layers don't make holes.)
        let cutOps = project.operations.filter {
            $0.enabled && $0.kind == .plasmaCut && ($0.drawingIDs.isEmpty || $0.drawingIDs.contains(d.id))
        }
        let claimed = Set(project.operations.filter { $0.enabled }.flatMap { $0.layers })
        func throughCut(_ layer: String) -> Bool {
            if cutOps.isEmpty { return true }
            return cutOps.contains { $0.layers.isEmpty ? !claimed.contains(layer) : $0.layers.contains(layer) }
        }

        var physical: [Polyline] = []
        var lines: [Polyline] = []
        for (i, c) in d.contours.enumerated() {
            let pl = c.polyline
            if !pl.closed || depth[i] < 0 { lines.append(pl); continue }
            if depth[i] == 0 || throughCut(c.layer) { physical.append(pl) }
        }
        let (pd, _) = Chainer.nestingDepths(physical)
        let outers = physical.enumerated().filter { pd[$0.offset] == 0 }.map { $0.element }
        var holes = pd.map { $0 % 2 == 1 }
        if !partsInHoles { physical = outers; holes = outers.map { _ in false } }

        // An open contour outside every outer boundary means the outline is broken: nest the bounding box.
        let broken = physical.isEmpty || lines.contains { l in
            guard let p = l.vertices.first?.p else { return false }
            return !outers.contains { $0.bounds.expanded(by: 1e-6).contains(p) && ($0.contains(p) || $0.distance(to: p) < 1e-6) }
        }
        if broken {
            let b = d.bounds
            let rect = Polyline(points: b.corners, closed: true)
            return Outline(loops: [rect], holes: [false], lines: [])
        }
        return Outline(loops: physical, holes: holes, lines: lines)
    }

    static func makeShape(_ o: Outline, drawing d: Drawing, rotation: Double, cw: Double, ch: Double,
                          se hw: [Int]) -> Shape? {
        let local = Placement(drawingID: d.id, position: .zero, rotation: rotation).transform(for: d.bounds)
        let tol = Swift.min(0.02, Swift.min(cw, ch) * 0.02)
        var loops: [[Vec2]] = []
        var loopIsHole: [Bool] = []
        for (i, l) in o.loops.enumerated() {
            let pts = l.transformed(local).discretized(tolerance: tol)
            if pts.count >= 3 { loops.append(pts); loopIsHole.append(o.holes[i]) }
        }
        let lines = o.lines.map { $0.transformed(local).discretized(tolerance: tol) }.filter { !$0.isEmpty }

        var bb = Rect.empty
        for l in loops { for p in l { bb.include(p) } }
        for l in lines { for p in l { bb.include(p) } }
        guard !bb.isEmpty else { return nil }

        let pad = Swift.max(hw[0], hw.count - 1) + 1
        let origin = bb.min - Vec2(Double(pad) * cw, Double(pad) * ch)
        let nx = Int(((bb.maxX - origin.x) / cw + 1e-7).rounded(.down)) + 1 + pad
        let ny = Int(((bb.maxY - origin.y) / ch + 1e-7).rounded(.down)) + 1 + pad
        var u = Bits(width: nx, height: ny)

        func cellPt(_ p: Vec2) -> Vec2 { Vec2((p.x - origin.x) / cw, (p.y - origin.y) / ch) }

        // Every cell an edge passes through. Open lines mark both neighbours when they run along a grid
        // line; loops are first shrunk by a hair (1e-6 cell) so a part edge lying exactly on a grid line
        // doesn't claim the empty cell beyond it.
        var eps = 1e-7
        func markEdge(_ a: Vec2, _ b: Vec2) {
            let dx = b.x - a.x
            func mark(_ col: Int, _ y0: Double, _ y1: Double) {
                guard col >= 0 && col < nx else { return }
                let r0 = Swift.max(0, Int((Swift.min(y0, y1) - eps).rounded(.down)))
                let r1 = Swift.min(ny - 1, Int((Swift.max(y0, y1) + eps).rounded(.down)))
                if r0 <= r1 { for r in r0...r1 { u.set(col, r) } }
            }
            if abs(dx) < 1e-12 {
                let c0 = Int((a.x - eps).rounded(.down)), c1 = Int((a.x + eps).rounded(.down))
                for col in c0...c1 { mark(col, a.y, b.y) }
                return
            }
            let xmin = Swift.min(a.x, b.x), xmax = Swift.max(a.x, b.x)
            let slope = (b.y - a.y) / dx
            let c0 = Int((xmin - eps).rounded(.down)), c1 = Int((xmax + eps).rounded(.down))
            for col in c0...c1 {
                let sx0 = Swift.min(Swift.max(Double(col), xmin), xmax)
                let sx1 = Swift.max(Swift.min(Double(col + 1), xmax), xmin)
                mark(col, a.y + (sx0 - a.x) * slope, a.y + (sx1 - a.x) * slope)
            }
        }

        // Even-odd scanline fill at cell centres.
        var crossings = [[Double]](repeating: [], count: ny)
        let shrink = 1e-6
        for (li, l) in loops.enumerated() {
            let pts = l.map(cellPt)
            var area2 = 0.0
            for i in pts.indices { let a = pts[i], b = pts[(i + 1) % pts.count]; area2 += a.x * b.y - b.x * a.y }
            let materialLeft = (area2 > 0) != loopIsHole[li]

            // inward-offset copy of the loop (for edge marking only)
            var ring: [Vec2] = []
            for p in pts where ring.last.map({ $0.distance(to: p) > 1e-12 }) ?? true { ring.append(p) }
            if ring.count > 1 && ring.first!.distance(to: ring.last!) <= 1e-12 { ring.removeLast() }
            let m = ring.count
            var normals: [Vec2] = []
            for i in 0..<m {
                let t = (ring[(i + 1) % m] - ring[i]).normalized
                normals.append(materialLeft ? Vec2(-t.y, t.x) : Vec2(t.y, -t.x))
            }
            var inner: [Vec2] = []
            for i in 0..<m {
                let n0 = normals[(i + m - 1) % m], n1 = normals[i]
                let denom = 1 + n0.dot(n1)
                var off = denom > 1e-3 ? (n0 + n1) * (1 / denom) : n1
                if off.length > 100 { off = off * (100 / off.length) }
                inner.append(ring[i] + off * shrink)
            }
            eps = 0
            for i in 0..<m where m >= 2 { markEdge(inner[i], inner[(i + 1) % m]) }

            for i in pts.indices {
                let a = pts[i], b = pts[(i + 1) % pts.count]
                let ylo = Swift.min(a.y, b.y), yhi = Swift.max(a.y, b.y)
                if yhi - ylo < 1e-15 { continue }
                let j0 = Swift.max(0, Int((ylo - 0.5).rounded(.up)))
                let j1 = Swift.min(ny - 1, Int((yhi - 0.5).rounded(.up)) - 1)
                if j0 > j1 { continue }
                for j in j0...j1 {
                    let y = Double(j) + 0.5
                    crossings[j].append(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y))
                }
            }
        }
        eps = 1e-7
        for l in lines {
            let pts = l.map(cellPt)
            if pts.count == 1 { markEdge(pts[0], pts[0]) }
            for i in 0..<(pts.count - 1) { markEdge(pts[i], pts[i + 1]) }
        }
        for j in 0..<ny where crossings[j].count >= 2 {
            let xs = crossings[j].sorted()
            var k = 0
            while k + 1 < xs.count {
                let i0 = Swift.max(0, Int((xs[k] - 0.5).rounded(.up)))
                let i1 = Swift.min(nx - 1, Int((xs[k + 1] - 0.5).rounded(.up)) - 1)
                u.setRun(j, i0, i1)
                k += 2
            }
        }

        // Grow by the spacing.
        var dm = Bits(width: nx, height: ny)
        let distinct = Array(Set(hw)).sorted()
        for j in 0..<ny {
            let r = u.row(j)
            if !r.contains(where: { $0 != 0 }) { continue }
            var smeared: [Int: [UInt64]] = [:]
            var cur = r, curW = 0
            for w in distinct {
                cur = smear(cur, by: w - curW); curW = w
                smeared[w] = cur
            }
            for (ady, w) in hw.enumerated() {
                let row = smeared[w]!
                dm.orRow(j + ady, row)          // pad guarantees these rows exist
                if ady > 0 { dm.orRow(j - ady, row) }
            }
        }

        // Trim both to the grown mask's bounding box.
        var minC = Int.max, maxC = -1, minR = Int.max, maxR = -1
        for j in 0..<ny {
            for k in 0..<dm.stride {
                let wv = dm.words[j * dm.stride + k]
                if wv == 0 { continue }
                minR = Swift.min(minR, j); maxR = Swift.max(maxR, j)
                minC = Swift.min(minC, k * 64 + wv.trailingZeroBitCount)
                maxC = Swift.max(maxC, k * 64 + 63 - wv.leadingZeroBitCount)
            }
        }
        guard maxR >= 0 else { return nil }
        let tw = maxC - minC + 1, th = maxR - minR + 1
        func trim(_ b: Bits) -> Bits {
            var t = Bits(width: tw, height: th)
            for j in 0..<th {
                let r = shiftDown(b.row(j + minR), minC)
                for k in 0..<t.stride { t.words[j * t.stride + k] = k < r.count ? r[k] : 0 }
                // clear anything past the trimmed width
                let extra = t.stride * 64 - tw
                if extra > 0 { t.words[j * t.stride + t.stride - 1] &= (~UInt64(0)) >> UInt64(extra) }
            }
            return t
        }
        let ut = trim(u), dt = trim(dm)
        let o2 = origin + Vec2(Double(minC) * cw, Double(minR) * ch)
        var sx = 0.0, sy = 0.0, cnt = 0.0
        for j in 0..<ut.height {
            for k in 0..<ut.stride {
                var w = ut.words[j * ut.stride + k]
                while w != 0 {
                    let b = w.trailingZeroBitCount
                    sx += Double(k * 64 + b) + 0.5; sy += Double(j) + 0.5; cnt += 1
                    w &= w - 1
                }
            }
        }
        let centroid = cnt > 0 ? o2 + Vec2(sx / cnt * cw, sy / cnt * ch) : bb.center
        return Shape(rotation: rotation, u: Mask(ut), d: Mask(dt), uBits: ut, origin: o2,
                     localMin: bb.min, localMax: bb.max, centroid: centroid)
    }

    // MARK: - Search

    /// First position (in gravity order, starting at linear index `start`) where `m` fits.
    static func firstFit(_ m: Mask, grid g: UnsafePointer<UInt64>, gStride: Int, nX: Int, nY: Int,
                         xMajor: Bool, from start: Int, cancel: () -> Bool) -> Int? {
        let total = nX * nY
        if start >= total || m.order.isEmpty { return start < total ? start : nil }
        return m.bits.withUnsafeBufferPointer { mbBuf -> Int? in
            m.lo.withUnsafeBufferPointer { loBuf -> Int? in
                m.hi.withUnsafeBufferPointer { hiBuf -> Int? in
                    m.order.withUnsafeBufferPointer { ordBuf -> Int? in
                        let mb = mbBuf.baseAddress!, lo = loBuf.baseAddress!, hi = hiBuf.baseAddress!
                        let mStride = m.stride
                        @inline(__always) func hits(_ j: Int, _ cx: Int, _ cy: Int) -> Bool {
                            let gRow = g + (cy + j) * gStride
                            let mRow = mb + j * mStride
                            var k = lo[j]
                            let kEnd = hi[j]
                            while k < kEnd {
                                let s = cx + (k << 6)
                                let wi = s >> 6, sh = UInt64(s & 63)
                                var v = gRow[wi] &>> sh
                                if sh != 0 { v |= gRow[wi + 1] &<< (64 - sh) }
                                if v & mRow[k] != 0 { return true }
                                k += 1
                            }
                            return false
                        }
                        var last = -1
                        var idx = start
                        var sinceCheck = 0
                        while idx < total {
                            let cx = xMajor ? idx / nY : idx % nX
                            let cy = xMajor ? idx % nY : idx / nX
                            var blocked = false
                            if last >= 0 && hits(last, cx, cy) {
                                blocked = true
                            } else {
                                for j in ordBuf where j != last {
                                    if hits(j, cx, cy) { blocked = true; last = j; break }
                                }
                            }
                            if !blocked { return idx }
                            idx += 1
                            sinceCheck += 1
                            if sinceCheck >= 16384 {
                                sinceCheck = 0
                                if cancel() { return nil }
                            }
                        }
                        return nil
                    }
                }
            }
        }
    }

    // MARK: - Nest

    public static func nest(_ project: Project, progress: ((Double) -> Bool)? = nil) -> Nester.Result {
        let ns = project.nest
        let sheetW = project.sheet.width, sheetH = project.sheet.height
        let spacing = Swift.max(0, ns.spacing), margin = Swift.max(0, ns.margin)
        let c = cellSize(ns, sheet: project.sheet)
        // Cells are stretched slightly so the usable sheet is a whole number of cells each way: a part
        // exactly as wide as the usable sheet then still fits.
        let usableW = sheetW - 2 * margin, usableH = sheetH - 2 * margin
        let nCols = Swift.max(1, Int((usableW / c - 1e-9).rounded(.up)))
        let nRows = Swift.max(1, Int((usableH / c - 1e-9).rounded(.up)))
        let cw = Swift.max(usableW, 1e-3) / Double(nCols), ch = Swift.max(usableH, 1e-3) / Double(nRows)
        let hw = structuringElement(spacing: spacing, cw: cw, ch: ch)
        let dxMax = hw[0], dyMax = hw.count - 1

        // Grid covering the region the grown masks may occupy: the usable sheet plus the spacing halo.
        let g0 = Vec2(margin - Double(dxMax) * cw, margin - Double(dyMax) * ch)
        let cols = usableW > 0 ? nCols + 2 * dxMax : 0
        let rows = usableH > 0 ? nRows + 2 * dyMax : 0

        var cancelled = false
        func report(_ f: Double) -> Bool {
            guard let progress else { return true }
            if !progress(Swift.min(1, Swift.max(0, f))) { cancelled = true }
            return !cancelled
        }

        // Rasterise every drawing at every rotation (identical masks are dropped).
        let drawings = project.drawings.filter { $0.quantity > 0 }
        var shapes: [[Shape]] = []
        let rotations = ns.rotations
        for (n, d) in drawings.enumerated() {
            let o = outline(of: d, project: project, partsInHoles: ns.partsInHoles)
            var list: [Shape] = []
            for r in rotations {
                guard let s = makeShape(o, drawing: d, rotation: r, cw: cw, ch: ch, se: hw) else { continue }
                if list.contains(where: { $0.uBits == s.uBits }) { continue }
                list.append(s)
            }
            shapes.append(list)
            if !report(0.1 * Double(n + 1) / Double(Swift.max(1, drawings.count))) { break }
        }

        var placements: [Placement] = []
        var unplaced = 0
        let totalItems = drawings.reduce(0) { $0 + $1.quantity }
        guard !cancelled, cols > 0, rows > 0 else {
            return Nester.Result(placements: [], unplaced: cancelled ? 0 : totalItems, utilization: 0, cancelled: cancelled)
        }

        // Largest parts first.
        let areas = drawings.map { Nester.materialArea($0) }
        var items: [Int] = []
        for (i, d) in drawings.enumerated() { items += Array(repeating: i, count: d.quantity) }
        items.sort { a, b in
            if abs(areas[a] - areas[b]) > 1e-9 { return areas[a] > areas[b] }
            let ba = drawings[a].bounds, bb = drawings[b].bounds
            return ba.width * ba.height > bb.width * bb.height
        }

        var grid = Bits(width: cols, height: rows, spareWord: true)
        let xMajor = ns.gravity == .left
        var hints = shapes.map { [Int](repeating: 0, count: $0.count) }
        var used = 0.0

        for (n, di) in items.enumerated() {
            if !report(0.1 + 0.9 * Double(n) / Double(Swift.max(1, items.count))) { break }
            let d = drawings[di]
            var best: (si: Int, cx: Int, cy: Int, key: (Double, Double))?
            for (si, s) in shapes[di].enumerated() {
                let nX = cols - s.d.w + 1, nY = rows - s.d.h + 1
                guard nX > 0, nY > 0 else { hints[di][si] = Int.max; continue }
                let found = grid.words.withUnsafeBufferPointer { gb in
                    firstFit(s.d, grid: gb.baseAddress!, gStride: grid.stride, nX: nX, nY: nY, xMajor: xMajor,
                             from: hints[di][si], cancel: { !report(0.1 + 0.9 * Double(n) / Double(Swift.max(1, items.count))) })
                }
                if cancelled { break }
                guard let idx = found else { hints[di][si] = Int.max; continue }
                hints[di][si] = idx
                let cx = xMajor ? idx / nY : idx % nX
                let cy = xMajor ? idx % nY : idx / nX
                let t = g0 + Vec2(Double(cx) * cw, Double(cy) * ch) - s.origin
                // Pack left: smallest right edge, then lowest centre of mass. Pack down: smallest top edge,
                // then left-most centre of mass.
                let key = xMajor ? (t.x + s.localMax.x, t.y + s.centroid.y) : (t.y + s.localMax.y, t.x + s.centroid.x)
                if let b = best {
                    // Edges within about a part gap of each other count as level; the centre of mass decides.
                    let tie = Swift.max(spacing, 4 * Swift.max(cw, ch))
                    let better = key.0 < b.key.0 - tie || (abs(key.0 - b.key.0) <= tie && key.1 < b.key.1 - 1e-9)
                    if !better { continue }
                }
                best = (si, cx, cy, key)
            }
            if cancelled { break }
            guard let b = best else { unplaced += 1; continue }

            // Occupy the material cells.
            let s = shapes[di][b.si]
            let ub = s.uBits
            for j in 0..<ub.height {
                let gBase = (b.cy + j) * grid.stride
                for k in 0..<ub.stride {
                    let m = ub.words[j * ub.stride + k]
                    if m == 0 { continue }
                    let bit = b.cx + k * 64
                    let wi = bit >> 6, sh = UInt64(bit & 63)
                    grid.words[gBase + wi] |= m &<< sh
                    if sh != 0 { grid.words[gBase + wi + 1] |= m &>> (64 - sh) }
                }
            }
            let t = g0 + Vec2(Double(b.cx) * cw, Double(b.cy) * ch) - s.origin
            placements.append(Placement(drawingID: d.id, position: t, rotation: s.rotation))
            used += areas[di]
        }
        if !cancelled { _ = report(1) }
        let usable = Swift.max(1, (sheetW - 2 * margin) * (sheetH - 2 * margin))
        let placedCount = placements.count
        return Nester.Result(placements: placements,
                             unplaced: cancelled ? 0 : Swift.max(unplaced, totalItems - placedCount),
                             utilization: used / usable, cancelled: cancelled)
    }
}
