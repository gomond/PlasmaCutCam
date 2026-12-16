import Foundation

/// The editable geometry of a drawing: loose lines and arcs (like DXF entities), each on a layer.
/// Edits work on these pieces; `contours()` joins them back into the contours a `Drawing` stores.
public struct Sketch: Sendable, Equatable {
    public struct Item: Sendable, Hashable {
        public var seg: Segment
        public var layer: String
        public init(_ seg: Segment, layer: String) { self.seg = seg; self.layer = layer }
    }

    public var items: [Item]

    /// Ends closer than this are treated as joined (same as the importer).
    public static let joinTolerance = 0.05

    public init(items: [Item] = []) { self.items = items }

    /// The drawing's contours, split into their lines and arcs (drawing coordinates, as shown).
    public init(drawing: Drawing) {
        items = drawing.contours.flatMap { c in c.polyline.segments.map { Item($0, layer: c.layer) } }
    }

    /// Joined into contours per layer; repeated pieces are dropped.
    public func contours() -> [Contour] {
        var layers: [String] = []
        for it in items where !layers.contains(it.layer) { layers.append(it.layer) }
        var out: [Contour] = []
        for layer in layers {
            let pieces = items.filter { $0.layer == layer }.map { Polyline(segments: [$0.seg], closed: false) }
            for pl in Chainer.chainCleaned(pieces, tolerance: Self.joinTolerance) where pl.segmentCount > 0 {
                out.append(Contour(polyline: pl, layer: layer))
            }
        }
        return out
    }

    public var bounds: Rect { items.reduce(Rect.empty) { $0.union($1.seg.bounds) } }

    public func bounds(of idx: Set<Int>) -> Rect {
        idx.reduce(Rect.empty) { items.indices.contains($1) ? $0.union(items[$1].seg.bounds) : $0 }
    }

    public var layers: [String] {
        var out: [String] = []
        for it in items where !out.contains(it.layer) { out.append(it.layer) }
        return out
    }

    // MARK: - Queries

    /// The piece nearest to `p`, if it is within `tolerance`.
    public func hit(_ p: Vec2, tolerance: Double) -> Int? {
        var best: (Int, Double)?
        for (i, it) in items.enumerated() where it.seg.bounds.expanded(by: tolerance).contains(p) {
            let d = it.seg.distance(to: p)
            if d <= tolerance && d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }

    /// Pieces inside a window (`crossing` false), or touching it (`crossing` true).
    public func indices(inWindow r: Rect, crossing: Bool) -> Set<Int> {
        var out = Set<Int>()
        let edges = [Segment(Vec2(r.minX, r.minY), Vec2(r.maxX, r.minY)), Segment(Vec2(r.maxX, r.minY), Vec2(r.maxX, r.maxY)),
                     Segment(Vec2(r.maxX, r.maxY), Vec2(r.minX, r.maxY)), Segment(Vec2(r.minX, r.maxY), Vec2(r.minX, r.minY))]
        for (i, it) in items.enumerated() {
            let b = it.seg.bounds
            if r.contains(b) { out.insert(i); continue }
            guard crossing, r.intersects(b) else { continue }
            if r.contains(it.seg.p0) || r.contains(it.seg.p1) || r.contains(it.seg.point(at: 0.5))
                || edges.contains(where: { !Segment.intersections(it.seg, $0).isEmpty }) {
                out.insert(i)
            }
        }
        return out
    }

    /// Groups of pieces joined end to end (each group is one contour or open chain).
    public func components() -> [[Int]] {
        var parent = Array(items.indices)
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        let tol = Self.joinTolerance
        let cell = tol * 2
        struct Key: Hashable { let x: Int; let y: Int }
        func key(_ p: Vec2) -> Key { Key(x: Int((p.x / cell).rounded(.down)), y: Int((p.y / cell).rounded(.down))) }
        var grid: [Key: [(Int, Vec2)]] = [:]
        for (i, it) in items.enumerated() {
            for p in [it.seg.p0, it.seg.p1] {
                let k = key(p)
                for dx in -1...1 {
                    for dy in -1...1 {
                        for (j, q) in grid[Key(x: k.x + dx, y: k.y + dy)] ?? [] where q.distance(to: p) <= tol {
                            parent[find(i)] = find(j)
                        }
                    }
                }
                grid[k, default: []].append((i, p))
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in items.indices { groups[find(i), default: []].append(i) }
        return groups.values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    /// Every piece joined (end to end) to piece `i`.
    public func connected(to i: Int) -> Set<Int> {
        Set(components().first { $0.contains(i) } ?? [i])
    }

    /// Ends that don't meet another piece: gaps in the drawing.
    public func openEnds() -> [Vec2] {
        let tol = Self.joinTolerance
        let ends = items.flatMap { [$0.seg.p0, $0.seg.p1] }
        let cell = tol * 2
        struct Key: Hashable { let x: Int; let y: Int }
        func key(_ p: Vec2) -> Key { Key(x: Int((p.x / cell).rounded(.down)), y: Int((p.y / cell).rounded(.down))) }
        var grid: [Key: [Int]] = [:]
        for (i, p) in ends.enumerated() { grid[key(p), default: []].append(i) }
        var out: [Vec2] = []
        for (i, p) in ends.enumerated() {
            let k = key(p)
            var count = 0
            for dx in -1...1 {
                for dy in -1...1 {
                    for j in grid[Key(x: k.x + dx, y: k.y + dy)] ?? [] where j != i && ends[j].distance(to: p) <= tol { count += 1 }
                }
            }
            if count == 0 { out.append(p) }
        }
        return out
    }

    // MARK: - Snapping

    public enum SnapKind: String, Sendable { case end, mid, center, intersection, grid, none }

    public struct SnapOptions: Sendable, Equatable {
        public var end = true, mid = true, center = true, intersection = true
        /// Grid spacing in mm (nil = no grid snap).
        public var grid: Double? = 1
        public init() {}
    }

    /// The point to use for the cursor at `p`: the best object snap within `radius`, else the grid.
    public func snap(_ p: Vec2, radius: Double, options o: SnapOptions, excluding: Set<Int> = []) -> (point: Vec2, kind: SnapKind) {
        var best: (Vec2, SnapKind, Double)?
        func consider(_ q: Vec2, _ k: SnapKind, weight: Double) {
            let d = q.distance(to: p)
            guard d <= radius else { return }
            let score = d * weight
            if score < (best?.2 ?? .infinity) { best = (q, k, score) }
        }
        let near = items.indices.filter { !excluding.contains($0) && items[$0].seg.bounds.expanded(by: radius).contains(p) }
        for i in near {
            let s = items[i].seg
            if o.end { consider(s.p0, .end, weight: 1); consider(s.p1, .end, weight: 1) }
            if o.mid { consider(s.point(at: 0.5), .mid, weight: 1.3) }
        }
        if o.center {
            // a centre can lie outside its arc's bounds, so check every arc
            for (i, it) in items.enumerated() where it.seg.isArc && !excluding.contains(i) {
                consider(it.seg.arcGeom.center, .center, weight: 1.2)
            }
        }
        if o.intersection && near.count > 1 {
            for (a, i) in near.enumerated() {
                for j in near[(a + 1)...] {
                    for (t, _) in Segment.intersections(items[i].seg, items[j].seg) {
                        consider(items[i].seg.point(at: t), .intersection, weight: 1)
                    }
                }
            }
        }
        if let b = best { return (b.0, b.1) }
        if let g = o.grid, g > 0 { return (Vec2((p.x / g).rounded() * g, (p.y / g).rounded() * g), .grid) }
        return (p, .none)
    }

    // MARK: - Edits

    public mutating func delete(_ idx: Set<Int>) {
        items = items.enumerated().filter { !idx.contains($0.offset) }.map { $0.element }
    }

    /// Moves, rotates, mirrors or scales the pieces in `idx`.
    public mutating func transform(_ idx: Set<Int>, by m: Affine) {
        var out: [Item] = []
        for (i, it) in items.enumerated() {
            if idx.contains(i) {
                out.append(contentsOf: it.seg.transformed(m).map { Item($0, layer: it.layer) })
            } else {
                out.append(it)
            }
        }
        items = out
    }

    /// Adds transformed copies of the pieces in `idx`; returns the new pieces' indices.
    @discardableResult
    public mutating func copy(_ idx: Set<Int>, by m: Affine) -> Set<Int> {
        let start = items.count
        for i in idx.sorted() where items.indices.contains(i) {
            items.append(contentsOf: items[i].seg.transformed(m).map { Item($0, layer: items[i].layer) })
        }
        return Set(start..<items.count)
    }

    @discardableResult
    public mutating func add(_ segs: [Segment], layer: String) -> Set<Int> {
        let start = items.count
        items.append(contentsOf: segs.filter { $0.chordLength > 1e-9 }.map { Item($0, layer: layer) })
        return Set(start..<items.count)
    }

    // MARK: - Circles

    /// A full circle in the sketch: arcs (usually two) on one centre and radius that go all the way round.
    public struct Circle: Equatable, Sendable {
        public var items: [Int]
        public var center: Vec2
        public var radius: Double
        public var diameter: Double { 2 * radius }
    }

    /// Every full circle in the sketch. Arcs that only part-way round (fillets, slots' ends) are not circles.
    public func circles() -> [Circle] {
        let tol = 1e-4
        var groups: [(center: Vec2, radius: Double, items: [Int], sweep: Double)] = []
        for (i, it) in items.enumerated() where it.seg.isArc {
            let g = it.seg.arcGeom
            if let k = groups.firstIndex(where: { $0.center.distance(to: g.center) < tol * Swift.max(1, g.radius)
                                                  && abs($0.radius - g.radius) < tol * Swift.max(1, g.radius) }) {
                groups[k].items.append(i)
                groups[k].sweep += abs(g.sweep)
            } else {
                groups.append((g.center, g.radius, [i], abs(g.sweep)))
            }
        }
        return groups.filter { abs($0.sweep - 2 * .pi) < 1e-3 }
            .map { Circle(items: $0.items, center: $0.center, radius: $0.radius) }
    }

    /// The full circles that any of `idx` is part of.
    public func circles(touching idx: Set<Int>) -> [Circle] {
        circles().filter { !idx.isDisjoint(with: $0.items) }
    }

    /// Gives each circle the diameter `d`, about its own centre. Indices don't change.
    public mutating func resize(_ circles: [Circle], diameter d: Double) {
        guard d > 1e-9 else { return }
        for c in circles where c.radius > 1e-12 {
            let m = Affine.translation(c.center * -1).then(.scale(d / c.diameter, d / c.diameter)).then(.translation(c.center))
            for i in c.items where items.indices.contains(i) {
                if let s = items[i].seg.transformed(m).first { items[i].seg = s }
            }
        }
    }

    public mutating func setLayer(_ idx: Set<Int>, to layer: String) {
        for i in idx where items.indices.contains(i) { items[i].layer = layer }
    }

    /// Removes the part of the piece under `p` that lies between its nearest crossings with other
    /// pieces (the whole piece when nothing crosses it). Returns false when nothing is under `p`.
    @discardableResult
    public mutating func trim(at p: Vec2, tolerance: Double) -> Bool {
        guard let i = hit(p, tolerance: tolerance) else { return false }
        let s = items[i].seg
        var cuts: [Double] = []
        for (j, other) in items.enumerated() where j != i && other.seg.bounds.intersects(s.bounds.expanded(by: 1e-6)) {
            for (t, _) in Segment.intersections(s, other.seg) where t > 1e-7 && t < 1 - 1e-7 { cuts.append(t) }
        }
        let tc = s.closestParam(to: p)
        let lo = cuts.filter { $0 < tc }.max() ?? 0
        let hi = cuts.filter { $0 > tc }.min() ?? 1
        var keep: [Segment] = []
        if lo > 0 { keep.append(s.sub(0, lo)) }
        if hi < 1 { keep.append(s.sub(hi, 1)) }
        let layer = items[i].layer
        items.remove(at: i)
        items.insert(contentsOf: keep.map { Item($0, layer: layer) }, at: i)
        return true
    }

    /// What `joinGaps` did.
    public struct JoinResult: Equatable, Sendable {
        /// Gaps between two loose ends, bridged with a short line.
        public var gaps = 0
        /// Loose ends that stop on (or just short of) the middle of another line or arc – a line ending
        /// on a circle, say. That line or arc is split there so the end meets it.
        public var toLines = 0
        public var total: Int { gaps + toLines }
        public init(gaps: Int = 0, toLines: Int = 0) { self.gaps = gaps; self.toLines = toLines }
    }

    /// Connects loose ends on the same layer, up to `maxGap` mm apart:
    /// - two ends facing each other get a short line between them;
    /// - an end left over that stops on another line or arc partway along it (or within `maxGap` of it)
    ///   is connected there, splitting that line or arc, and bridged with a short line if it falls short.
    /// With `only`, just the loose ends of those pieces are joined (to each other, or to any line or arc).
    @discardableResult
    public mutating func joinGaps(maxGap: Double, only: Set<Int>? = nil) -> JoinResult {
        let tol = Self.joinTolerance
        let ends = looseEnds(only)
        var pairs: [(Int, Int, Double)] = []
        for a in ends.indices {
            for b in ends.indices where b > a && canPair(ends[a], ends[b]) {
                let d = ends[a].p.distance(to: ends[b].p)
                if d <= maxGap && d > tol * 0.5 { pairs.append((a, b, d)) }
            }
        }
        var result = JoinResult()
        var used = Set<Int>()
        var added: [Item] = []
        for (a, b, _) in pairs.sorted(by: { $0.2 < $1.2 }) where !used.contains(a) && !used.contains(b) {
            used.insert(a); used.insert(b)
            added.append(Item(Segment(ends[a].p, ends[b].p), layer: items[ends[a].item].layer))
            result.gaps += 1
        }

        // ends still loose: meet the nearest line or arc they touch or nearly touch
        var splits: [Int: [Double]] = [:]
        for (k, e) in ends.enumerated() where !used.contains(k) {
            guard let b = nearestOnLayer(e, within: Swift.max(maxGap, tol)) else { continue }
            let seg = items[b.item].seg
            var target = seg.point(at: b.t)
            if target.distance(to: seg.p0) <= tol { target = seg.p0 }
            else if target.distance(to: seg.p1) <= tol { target = seg.p1 }
            else { splits[b.item, default: []].append(b.t) }
            if target.distance(to: e.p) > tol { added.append(Item(Segment(e.p, target), layer: items[e.item].layer)) }
            result.toLines += 1
        }
        if !splits.isEmpty {
            var out: [Item] = []
            for (i, it) in items.enumerated() {
                guard let ts = splits[i] else { out.append(it); continue }
                let len = Swift.max(it.seg.length, 1e-12)
                var cuts: [Double] = []
                for t in ts.sorted() where t * len > 1e-6 && (1 - t) * len > 1e-6 {
                    if let last = cuts.last, (t - last) * len < 1e-6 { continue }
                    cuts.append(t)
                }
                let bounds = [0.0] + cuts + [1.0]
                for j in 0..<(bounds.count - 1) { out.append(Item(it.seg.sub(bounds[j], bounds[j + 1]), layer: it.layer)) }
            }
            items = out
        }
        items.append(contentsOf: added)
        return result
    }

    /// How many loose ends Join would work on (all of them, or those of the pieces in `only`).
    public func looseEndCount(among only: Set<Int>? = nil) -> Int { looseEnds(only).count }

    /// The shortest gap Join would have to bridge from one of those loose ends – to another loose end
    /// or to a line or arc on its layer – or nil when they have nothing to join to.
    public func shortestJoin(among only: Set<Int>? = nil) -> Double? {
        let ends = looseEnds(only)
        var best = Double.infinity
        for (a, e) in ends.enumerated() {
            for f in ends[(a + 1)...] where canPair(e, f) { best = Swift.min(best, e.p.distance(to: f.p)) }
            if let n = nearestOnLayer(e, within: .infinity) { best = Swift.min(best, n.d) }
        }
        return best.isFinite ? best : nil
    }

    private func looseEnds(_ only: Set<Int>?) -> [(p: Vec2, item: Int)] {
        let ends = openEndsWithOwner()
        guard let only else { return ends }
        return ends.filter { only.contains($0.item) }
    }

    /// Two loose ends can be bridged if they're on the same layer (each layer is chained on its own)
    /// and aren't the two ends of one straight line.
    private func canPair(_ a: (p: Vec2, item: Int), _ b: (p: Vec2, item: Int)) -> Bool {
        guard items[a.item].layer == items[b.item].layer else { return false }
        return a.item != b.item || items[a.item].seg.isArc
    }

    /// The closest point on another line or arc of the end's layer, within `reach`.
    private func nearestOnLayer(_ e: (p: Vec2, item: Int), within reach: Double) -> (item: Int, t: Double, d: Double)? {
        let layer = items[e.item].layer
        var best: (item: Int, t: Double, d: Double)?
        for (i, it) in items.enumerated() where i != e.item && it.layer == layer {
            if reach.isFinite && !it.seg.bounds.expanded(by: reach).contains(e.p) { continue }
            let t = it.seg.closestParam(to: e.p)
            let d = it.seg.point(at: t).distance(to: e.p)
            if d <= reach && d < (best?.d ?? .infinity) { best = (i, t, d) }
        }
        return best
    }

    private func openEndsWithOwner() -> [(p: Vec2, item: Int)] {
        let open = openEnds()
        var out: [(Vec2, Int)] = []
        for p in open {
            if let i = items.indices.first(where: { items[$0].seg.p0.distance(to: p) < 1e-9 || items[$0].seg.p1.distance(to: p) < 1e-9 }) {
                out.append((p, i))
            }
        }
        return out.map { (p: $0.0, item: $0.1) }
    }

    /// Deletes separate pieces (whole contours or chains) whose size is below `maxSize` mm.
    /// Returns how many pieces of geometry were removed.
    @discardableResult
    public mutating func deleteTiny(maxSize: Double) -> Int {
        var remove = Set<Int>()
        for group in components() {
            let b = group.reduce(Rect.empty) { $0.union(items[$1].seg.bounds) }
            if Swift.max(b.width, b.height) < maxSize { remove.formUnion(group) }
        }
        delete(remove)
        return remove.count
    }

    // MARK: - Shapes

    public static func rectangle(_ a: Vec2, _ b: Vec2) -> [Segment] {
        let p = [Vec2(a.x, a.y), Vec2(b.x, a.y), Vec2(b.x, b.y), Vec2(a.x, b.y)]
        return (0..<4).map { Segment(p[$0], p[($0 + 1) % 4]) }
    }

    public static func circle(center c: Vec2, radius r: Double) -> [Segment] {
        guard r > 1e-9 else { return [] }
        return [Segment(c + Vec2(r, 0), c - Vec2(r, 0), 1), Segment(c - Vec2(r, 0), c + Vec2(r, 0), 1)]
    }

    /// The arc from `a` through `m` to `b` (nil when the points are in a line).
    public static func arc(_ a: Vec2, through m: Vec2, _ b: Vec2) -> Segment? {
        let turn = (m - a).cross(b - m)
        guard abs(turn) > 1e-12 * Swift.max(1, (b - a).lengthSquared) else { return nil }
        let u = a - m, v = b - m
        let inscribed = acos(Swift.max(-1, Swift.min(1, u.dot(v) / (u.length * v.length))))
        let sweep = 2 * (Double.pi - inscribed)
        return Segment(a, b, (turn > 0 ? 1 : -1) * tan(sweep / 4))
    }
}
