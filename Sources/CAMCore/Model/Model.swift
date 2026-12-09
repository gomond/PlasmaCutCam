import Foundation

public enum Units: String, Codable, CaseIterable, Sendable, Identifiable {
    case mm, inch
    public var id: String { rawValue }
    public var factor: Double { self == .mm ? 1 : 25.4 }   // mm per unit
    public var label: String { self == .mm ? "mm" : "in" }
    public var feedLabel: String { self == .mm ? "mm/min" : "in/min" }
}

/// A closed or open contour on a named layer.
public struct Contour: Codable, Hashable, Sendable {
    public var polyline: Polyline
    public var layer: String
    public init(polyline: Polyline, layer: String) { self.polyline = polyline; self.layer = layer }
}

/// A lead-in the user moved on one contour of a part. Every copy of the part uses it.
public struct LeadEdit: Codable, Hashable, Sendable {
    /// Index into `Drawing.contours`.
    public var contour: Int
    /// Where the cut starts, as a fraction (0..<1) of the contour's length along its drawn direction.
    public var start: Double?
    /// Pierce point as a fraction of the drawing's width and height; nil = the operation's lead-in.
    public var pierce: Vec2?
    /// Cut as a hole (true: kerf and lead-in inside) or as an outline (false: outside); nil = automatic.
    public var hole: Bool?

    public init(contour: Int, start: Double? = nil, pierce: Vec2? = nil, hole: Bool? = nil) {
        self.contour = contour; self.start = start; self.pierce = pierce; self.hole = hole
    }

    var isEmpty: Bool { start == nil && pierce == nil && hole == nil }
}

/// An imported drawing (a "part").
public struct Drawing: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Geometry as imported (millimetres, after the file's own unit conversion).
    public var original: [Contour]
    /// Extra scale applied on top of the import (e.g. 25.4 to treat a unitless file as inches).
    public var scale: Double
    public var quantity: Int
    /// Scaled geometry translated so its bounding box starts at (0,0).
    public private(set) var contours: [Contour]
    public private(set) var bounds: Rect
    /// Lead-ins the user moved (start and/or pierce point per contour).
    public var leadEdits: [LeadEdit] = []

    enum CodingKeys: String, CodingKey { case id, name, original, scale, quantity, contours, bounds, leadEdits }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Part"
        original = try c.decode([Contour].self, forKey: .original)
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        quantity = try c.decodeIfPresent(Int.self, forKey: .quantity) ?? 1
        leadEdits = try c.decodeIfPresent([LeadEdit].self, forKey: .leadEdits) ?? []
        // Jobs saved before duplicate lines were removed on import can hold an outline that never closed.
        if let fixed = Chainer.repairOpen(original, tolerance: 0.05) {
            original = fixed.contours
            leadEdits = leadEdits.compactMap { e in
                guard let i = fixed.indexMap[e.contour] else { return nil }
                var e = e; e.contour = i; return e
            }
        }
        contours = []
        bounds = .empty
        rebuild()
    }

    public init(name: String, contours: [Contour], scale: Double = 1, quantity: Int = 1) {
        self.id = UUID()
        self.name = name
        self.original = contours
        self.scale = scale
        self.quantity = quantity
        self.contours = []
        self.bounds = .empty
        rebuild()
    }

    public mutating func setScale(_ s: Double) {
        scale = s
        rebuild()
    }

    mutating func rebuild() {
        var bb = Rect.empty
        let scaled = original.map { c -> Contour in
            let pl = c.polyline.transformed(.scale(scale, scale))
            bb = bb.union(pl.bounds)
            return Contour(polyline: pl, layer: c.layer)
        }
        let shift = bb.isEmpty ? Affine.identity : Affine.translation(Vec2(-bb.minX, -bb.minY))
        contours = scaled.map { Contour(polyline: $0.polyline.transformed(shift), layer: $0.layer) }
        bounds = bb.isEmpty ? Rect(minX: 0, minY: 0, maxX: 0, maxY: 0)
                            : Rect(minX: 0, minY: 0, maxX: bb.width, maxY: bb.height)
    }

    public var layers: [String] {
        var seen: [String] = []
        for c in contours where !seen.contains(c.layer) { seen.append(c.layer) }
        return seen
    }

    public var openContourCount: Int { contours.filter { !$0.polyline.closed }.count }

    // MARK: Lead edits (all points in drawing coordinates)

    public func leadEdit(_ contour: Int) -> LeadEdit? { leadEdits.first { $0.contour == contour } }

    /// The moved start point of a contour, if any.
    public func editedStart(_ contour: Int) -> Vec2? {
        guard let f = leadEdit(contour)?.start, contours.indices.contains(contour) else { return nil }
        let pl = contours[contour].polyline
        return pl.point(atDistance: f * pl.length)
    }

    /// The moved pierce point of a contour, if any.
    public func editedPierce(_ contour: Int) -> Vec2? {
        guard let p = leadEdit(contour)?.pierce else { return nil }
        return Vec2(p.x * bounds.width, p.y * bounds.height)
    }

    /// Starts the cut of `contour` at the point on it nearest to `p`, with the operation's normal
    /// lead-in (a pierce point placed with `setLeadPierce` is dropped).
    public mutating func setLeadStart(_ contour: Int, near p: Vec2) {
        guard contours.indices.contains(contour) else { return }
        let pl = contours[contour].polyline
        let len = pl.length
        guard len > 0 else { return }
        let loc = pl.closestLocation(to: p)
        var f = pl.distance(alongTo: loc.index, t: loc.t) / len
        if f >= 1 { f -= 1 }
        updateLead(contour) { $0.start = Swift.max(0, f); $0.pierce = nil }
    }

    /// Pierces `contour` at `p` (a straight lead-in to the start point); nil restores the normal lead-in.
    public mutating func setLeadPierce(_ contour: Int, at p: Vec2?) {
        guard contours.indices.contains(contour) else { return }
        let w = bounds.width, h = bounds.height
        updateLead(contour) { $0.pierce = p.map { Vec2(w > 0 ? $0.x / w : 0, h > 0 ? $0.y / h : 0) } }
    }

    /// Replaces the geometry with `new` (drawing coordinates, as shown) after an edit. The drawing is then
    /// re-based so its bounds start at 0; returns that shift (new origin in the old coordinates).
    /// Lead-in edits stay on contours that didn't change; the rest are dropped.
    @discardableResult
    public mutating func replaceContours(_ new: [Contour]) -> Vec2 {
        struct Kept { let polyline: Polyline; let layer: String; let start: Vec2?; let pierce: Vec2?; let hole: Bool? }
        let kept: [Kept] = leadEdits.compactMap { e in
            guard contours.indices.contains(e.contour) else { return nil }
            return Kept(polyline: contours[e.contour].polyline, layer: contours[e.contour].layer,
                        start: editedStart(e.contour), pierce: editedPierce(e.contour), hole: e.hole)
        }
        let bb = new.reduce(Rect.empty) { $0.union($1.polyline.bounds) }
        let shift = bb.isEmpty ? Vec2.zero : bb.min
        let s = scale > 0 ? scale : 1
        original = new.map { Contour(polyline: $0.polyline.transformed(.scale(1 / s, 1 / s)), layer: $0.layer) }
        leadEdits = []
        rebuild()
        for k in kept {
            guard let j = new.indices.first(where: { new[$0].layer == k.layer && new[$0].polyline.closed == k.polyline.closed
                                                     && Chainer.sameClosed(new[$0].polyline, k.polyline, tolerance: 1e-6) }) else { continue }
            if let h = k.hole { setCutAsHole(j, h) }
            if let st = k.start { setLeadStart(j, near: st - shift) }
            if let pz = k.pierce { setLeadPierce(j, at: pz - shift) }
        }
        return shift
    }

    /// Cuts `contour` as a hole (lead-in inside it), as an outline (lead-in outside), or nil = automatic.
    /// A moved pierce point is dropped, since it would now be on the wrong side.
    public mutating func setCutAsHole(_ contour: Int, _ hole: Bool?) {
        guard contours.indices.contains(contour) else { return }
        updateLead(contour) { $0.hole = hole; $0.pierce = nil }
    }

    /// Restores the operation's own lead-in on one contour, or on all of them.
    public mutating func resetLeads(_ contour: Int? = nil) {
        if let contour { leadEdits.removeAll { $0.contour == contour } } else { leadEdits.removeAll() }
    }

    private mutating func updateLead(_ contour: Int, _ change: (inout LeadEdit) -> Void) {
        var e = leadEdit(contour) ?? LeadEdit(contour: contour)
        change(&e)
        leadEdits.removeAll { $0.contour == contour }
        if !e.isEmpty { leadEdits.append(e) }
    }
}

/// One copy of a drawing placed on the sheet.
public struct Placement: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var drawingID: UUID
    /// Lower-left corner of the placed (rotated) part's bounding box.
    public var position: Vec2
    /// Rotation in degrees (counter-clockwise).
    public var rotation: Double
    public var mirrored: Bool

    public init(drawingID: UUID, position: Vec2, rotation: Double = 0, mirrored: Bool = false) {
        self.id = UUID()
        self.drawingID = drawingID
        self.position = position
        self.rotation = rotation
        self.mirrored = mirrored
    }

    /// Transform from drawing coordinates to sheet coordinates.
    public func transform(for drawingBounds: Rect) -> Affine {
        var m = Affine.identity
        if mirrored { m = m.then(.scale(-1, 1)) }
        m = m.then(.rotation(rotation * .pi / 180))
        var bb = Rect.empty
        for c in drawingBounds.corners { bb.include(m.apply(c)) }
        return m.then(.translation(position - bb.min))
    }

    /// After the drawing's geometry was re-based by `shift` (see `Drawing.replaceContours`), moves the
    /// placement so unchanged geometry stays at the same place on the sheet.
    public mutating func keepInPlace(oldBounds: Rect, newBounds: Rect, shift: Vec2) {
        let old = transform(for: oldBounds)
        var zero = self
        zero.position = .zero
        let t0 = zero.transform(for: newBounds).apply(.zero)
        position = old.apply(.zero) + old.applyVector(shift) - t0
    }

    public func placedBounds(for drawingBounds: Rect) -> Rect {
        let m = transform(for: drawingBounds)
        var bb = Rect.empty
        for c in drawingBounds.corners { bb.include(m.apply(c)) }
        return bb
    }
}

public struct Sheet: Codable, Hashable, Sendable {
    public var width: Double = 1220
    public var height: Double = 1220
    public var thickness: Double = 3
    public var material: String = "Mild steel"
    public init() {}
}

public enum NestMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case trueShape, rectangular
    public var id: String { rawValue }
    public var label: String { self == .trueShape ? "True shape" : "Rectangular (bounding box)" }
}

public enum NestGravity: String, Codable, CaseIterable, Sendable, Identifiable {
    case left, bottom
    public var id: String { rawValue }
    public var label: String { self == .left ? "Pack to the left (X)" : "Pack to the bottom (Y)" }
}

public struct NestSettings: Codable, Hashable, Sendable {
    /// Minimum gap between part outlines (mm).
    public var spacing: Double = 6
    /// Minimum distance from the sheet edge (mm).
    public var margin: Double = 10
    public var method: NestMethod = .trueShape
    /// Rotation increment in degrees; 0 = parts keep their drawing orientation.
    public var rotationStep: Double = 90
    public var gravity: NestGravity = .left
    /// Allow small parts to be nested inside the holes of bigger parts.
    public var partsInHoles: Bool = true
    /// True-shape raster cell size in mm (0 = automatic).
    public var resolution: Double = 0

    public init() {}

    /// Rectangular nesting can only use 90° turns.
    public var allows90: Bool {
        rotationStep > 0 && abs(90.0.truncatingRemainder(dividingBy: rotationStep)) < 1e-9
    }

    /// Rotation angles to try, in degrees.
    public var rotations: [Double] {
        guard rotationStep > 0 else { return [0] }
        let step = Swift.max(1, rotationStep)
        return Array(stride(from: 0.0, to: 360.0 - 1e-9, by: step))
    }

    enum CodingKeys: String, CodingKey {
        case spacing, margin, method, rotationStep, gravity, partsInHoles, resolution
    }
    enum LegacyKeys: String, CodingKey { case allowRotation }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let d = NestSettings()
        spacing = try c.decodeIfPresent(Double.self, forKey: .spacing) ?? d.spacing
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? d.margin
        method = try c.decodeIfPresent(NestMethod.self, forKey: .method) ?? d.method
        if let step = try c.decodeIfPresent(Double.self, forKey: .rotationStep) {
            rotationStep = step
        } else if let allow = try legacy.decodeIfPresent(Bool.self, forKey: .allowRotation) {
            rotationStep = allow ? 90 : 0
        }
        gravity = try c.decodeIfPresent(NestGravity.self, forKey: .gravity) ?? d.gravity
        partsInHoles = try c.decodeIfPresent(Bool.self, forKey: .partsInHoles) ?? d.partsInHoles
        resolution = try c.decodeIfPresent(Double.self, forKey: .resolution) ?? d.resolution
    }
}

public struct MachineSettings: Codable, Hashable, Sendable {
    public var postID: String = "masso-dthc"
    /// Clearance height for rapids (mm).
    public var safeZ: Double = 15
    /// Used for time estimates (mm/min).
    public var rapidRate: Double = 10000
    public var plungeRate: Double = 1000
    /// Floating-head touch-off: probe travel and switch offset (mm).
    public var probeDepth: Double = -50
    public var probeFeed: Double = 200
    public var switchOffset: Double = 1.5
    public var returnToOrigin: Bool = true
    /// Torch-on / pierce overhead per pierce, in seconds, for time estimates.
    public var pierceOverhead: Double = 1.5
    /// Z feed rate the torch height controller may use while cutting (MASSO M667 F).
    public var thcZFeed: Double = 600
    /// Keep torch height control off while cutting small holes (they slow down and the arc voltage rises).
    public var thcOffInSmallHoles: Bool = true
    /// MASSO G200 O: true = ohmic probing input, false = touch (float switch) input.
    public var ohmicProbe: Bool = false
    /// MASSO G200 S1 (pause after pierce to clean dross) when sheet thickness >= this. 0 = never.
    public var stopAfterPierceThickness: Double = 0
    public init() {}

    enum CodingKeys: String, CodingKey {
        case postID, safeZ, rapidRate, plungeRate, probeDepth, probeFeed, switchOffset, returnToOrigin,
             pierceOverhead, thcZFeed, thcOffInSmallHoles, ohmicProbe, stopAfterPierceThickness
    }

    /// Tolerant decoding: missing keys fall back to defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MachineSettings()
        postID = try c.decodeIfPresent(String.self, forKey: .postID) ?? d.postID
        safeZ = try c.decodeIfPresent(Double.self, forKey: .safeZ) ?? d.safeZ
        rapidRate = try c.decodeIfPresent(Double.self, forKey: .rapidRate) ?? d.rapidRate
        plungeRate = try c.decodeIfPresent(Double.self, forKey: .plungeRate) ?? d.plungeRate
        probeDepth = try c.decodeIfPresent(Double.self, forKey: .probeDepth) ?? d.probeDepth
        probeFeed = try c.decodeIfPresent(Double.self, forKey: .probeFeed) ?? d.probeFeed
        switchOffset = try c.decodeIfPresent(Double.self, forKey: .switchOffset) ?? d.switchOffset
        returnToOrigin = try c.decodeIfPresent(Bool.self, forKey: .returnToOrigin) ?? d.returnToOrigin
        pierceOverhead = try c.decodeIfPresent(Double.self, forKey: .pierceOverhead) ?? d.pierceOverhead
        thcZFeed = try c.decodeIfPresent(Double.self, forKey: .thcZFeed) ?? d.thcZFeed
        thcOffInSmallHoles = try c.decodeIfPresent(Bool.self, forKey: .thcOffInSmallHoles) ?? d.thcOffInSmallHoles
        ohmicProbe = try c.decodeIfPresent(Bool.self, forKey: .ohmicProbe) ?? d.ohmicProbe
        stopAfterPierceThickness = try c.decodeIfPresent(Double.self, forKey: .stopAfterPierceThickness) ?? d.stopAfterPierceThickness
    }
}

public struct Project: Codable, Sendable {
    public var formatVersion: Int = 1
    public var name: String = "Untitled"
    public var units: Units = .mm
    public var sheet = Sheet()
    public var nest = NestSettings()
    public var machine = MachineSettings()
    public var drawings: [Drawing] = []
    public var placements: [Placement] = []
    public var tools: [Tool] = Tool.defaults
    public var operations: [Operation] = []

    public init() {
        operations = Operation.defaults(tools: tools)
    }

    enum CodingKeys: String, CodingKey {
        case formatVersion, name, units, sheet, nest, machine, drawings, placements, tools, operations
    }

    /// Tolerant decoding: sections missing from older files fall back to defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled"
        units = try c.decodeIfPresent(Units.self, forKey: .units) ?? .mm
        sheet = try c.decodeIfPresent(Sheet.self, forKey: .sheet) ?? Sheet()
        nest = try c.decodeIfPresent(NestSettings.self, forKey: .nest) ?? NestSettings()
        machine = try c.decodeIfPresent(MachineSettings.self, forKey: .machine) ?? MachineSettings()
        drawings = try c.decodeIfPresent([Drawing].self, forKey: .drawings) ?? []
        placements = try c.decodeIfPresent([Placement].self, forKey: .placements) ?? []
        tools = try c.decodeIfPresent([Tool].self, forKey: .tools) ?? Tool.defaults
        operations = try c.decodeIfPresent([Operation].self, forKey: .operations) ?? []
    }

    public func drawing(_ id: UUID) -> Drawing? { drawings.first { $0.id == id } }
    public func tool(_ id: UUID?) -> Tool? { tools.first { $0.id == id } }

    public var allLayers: [String] {
        var seen: [String] = []
        for d in drawings { for l in d.layers where !seen.contains(l) { seen.append(l) } }
        return seen
    }

    /// Adds a drawing and places `quantity` copies roughly where nesting would.
    public mutating func add(_ drawing: Drawing) {
        drawings.append(drawing)
        assignMarkingLayers(drawing.layers)
        let free = Nester.firstFreeSpot(for: drawing.bounds, in: self)
        placements.append(Placement(drawingID: drawing.id, position: free))
        if drawing.quantity > 1 {
            for _ in 1..<drawing.quantity {
                let p = Nester.firstFreeSpot(for: drawing.bounds, in: self)
                placements.append(Placement(drawingID: drawing.id, position: p))
            }
        }
    }

    /// Replaces a drawing's geometry after editing (drawing coordinates, as shown). Every copy on the
    /// sheet stays where it was. Returns the shift of the drawing's origin (see `Drawing.replaceContours`).
    @discardableResult
    public mutating func replaceGeometry(of id: UUID, with contours: [Contour]) -> Vec2 {
        guard let di = drawings.firstIndex(where: { $0.id == id }) else { return .zero }
        let oldBounds = drawings[di].bounds
        let shift = drawings[di].replaceContours(contours)
        let newBounds = drawings[di].bounds
        for i in placements.indices where placements[i].drawingID == id {
            placements[i].keepInPlace(oldBounds: oldBounds, newBounds: newBounds, shift: shift)
        }
        assignMarkingLayers(drawings[di].layers)
        return shift
    }

    /// Layers named like "etch", "mark", "scribe" or "engrave" get a marking operation automatically.
    public mutating func assignMarkingLayers(_ layers: [String]) {
        let keys = ["etch", "mark", "scribe", "engrave"]
        let markLayers = layers.filter { l in keys.contains { l.lowercased().contains($0) } }
        let claimed = Set(operations.flatMap { $0.layers })
        let newLayers = markLayers.filter { !claimed.contains($0) }
        guard !newLayers.isEmpty else { return }
        if let i = operations.firstIndex(where: { $0.kind == .mark && !$0.layers.isEmpty }) {
            operations[i].layers.append(contentsOf: newLayers)
        } else {
            let tool = tools.first { $0.kind == .marker } ?? tools.first
            var op = Operation(name: "Mark " + newLayers.joined(separator: ", "), kind: .mark, toolID: tool?.id)
            op.layers = newLayers
            operations.insert(op, at: 0)
        }
    }

    public mutating func remove(drawingID: UUID) {
        drawings.removeAll { $0.id == drawingID }
        placements.removeAll { $0.drawingID == drawingID }
        for i in operations.indices { operations[i].drawingIDs.removeAll { $0 == drawingID } }
    }

    public func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(self)
    }

    public static func decode(_ data: Data) throws -> Project {
        try JSONDecoder().decode(Project.self, from: data)
    }
}
