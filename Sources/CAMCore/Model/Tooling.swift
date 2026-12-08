import Foundation

public enum ToolKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case plasma, marker, punch
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .plasma: return "Plasma cut"
        case .marker: return "Marker / scribe"
        case .punch: return "Center punch / spot"
        }
    }
}

/// A tool / cut-chart entry. All lengths in mm, feeds in mm/min, times in seconds.
public struct Tool: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: ToolKind
    public var number: Int
    public var kerf: Double
    public var feed: Double
    public var pierceHeight: Double
    public var pierceDelay: Double
    public var cutHeight: Double
    public var amps: Double
    public var pressure: Double
    public var thc: Bool
    /// Arc voltage for the torch height controller (0 = controller samples it automatically).
    public var arcVoltage: Double = 0
    public var notes: String

    public init(name: String, kind: ToolKind = .plasma, number: Int = 1, kerf: Double = 1.5, feed: Double = 2500,
                pierceHeight: Double = 3.8, pierceDelay: Double = 0.5, cutHeight: Double = 1.5,
                amps: Double = 45, pressure: Double = 5.5, thc: Bool = true, notes: String = "") {
        self.id = UUID()
        self.name = name; self.kind = kind; self.number = number; self.kerf = kerf; self.feed = feed
        self.pierceHeight = pierceHeight; self.pierceDelay = pierceDelay; self.cutHeight = cutHeight
        self.amps = amps; self.pressure = pressure; self.thc = thc; self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case id, name, kind, number, kerf, feed, pierceHeight, pierceDelay, cutHeight, amps, pressure, thc, arcVoltage, notes
    }

    /// Tolerant decoding so files written by older versions (missing newer keys) still open.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Tool(name: "Tool")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        kind = try c.decodeIfPresent(ToolKind.self, forKey: .kind) ?? d.kind
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? d.number
        kerf = try c.decodeIfPresent(Double.self, forKey: .kerf) ?? d.kerf
        feed = try c.decodeIfPresent(Double.self, forKey: .feed) ?? d.feed
        pierceHeight = try c.decodeIfPresent(Double.self, forKey: .pierceHeight) ?? d.pierceHeight
        pierceDelay = try c.decodeIfPresent(Double.self, forKey: .pierceDelay) ?? d.pierceDelay
        cutHeight = try c.decodeIfPresent(Double.self, forKey: .cutHeight) ?? d.cutHeight
        amps = try c.decodeIfPresent(Double.self, forKey: .amps) ?? d.amps
        pressure = try c.decodeIfPresent(Double.self, forKey: .pressure) ?? d.pressure
        thc = try c.decodeIfPresent(Bool.self, forKey: .thc) ?? d.thc
        arcVoltage = try c.decodeIfPresent(Double.self, forKey: .arcVoltage) ?? 0
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    /// Example starting values only — always check your torch manufacturer's cut chart.
    public static var defaults: [Tool] {
        [
            Tool(name: "45A – 1.5 mm mild steel", number: 1, kerf: 1.2, feed: 6000, pierceHeight: 3.8,
                 pierceDelay: 0.1, cutHeight: 1.5, amps: 45, notes: "Example values – check your cut chart"),
            Tool(name: "45A – 3 mm mild steel", number: 2, kerf: 1.5, feed: 3800, pierceHeight: 3.8,
                 pierceDelay: 0.4, cutHeight: 1.5, amps: 45, notes: "Example values – check your cut chart"),
            Tool(name: "45A – 6 mm mild steel", number: 3, kerf: 1.8, feed: 1700, pierceHeight: 3.8,
                 pierceDelay: 0.8, cutHeight: 1.5, amps: 45, notes: "Example values – check your cut chart"),
            Tool(name: "Low-amp marking", kind: .marker, number: 10, kerf: 0, feed: 6000, pierceHeight: 3,
                 pierceDelay: 0, cutHeight: 3, amps: 15, thc: false),
            Tool(name: "Spot / center punch", kind: .punch, number: 20, kerf: 0, feed: 1000, pierceHeight: 3,
                 pierceDelay: 0.2, cutHeight: 3, amps: 45, thc: false),
        ]
    }
}

public enum CutSide: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, outside, inside, onLine
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .auto: return "Auto (outside parts, inside holes)"
        case .outside: return "Outside"
        case .inside: return "Inside"
        case .onLine: return "On the line"
        }
    }
}

public enum CutDirection: String, Codable, CaseIterable, Sendable, Identifiable {
    case standard, reversed
    public var id: String { rawValue }
    public var label: String {
        self == .standard ? "Standard (outer CW, holes CCW)" : "Reversed (outer CCW, holes CW)"
    }
}

public enum LeadType: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, line, arc
    public var id: String { rawValue }
}

public struct LeadSettings: Codable, Hashable, Sendable {
    public var type: LeadType
    /// Line length or arc radius (mm).
    public var length: Double
    /// Line: approach angle in degrees (90 = perpendicular). Arc: sweep in degrees.
    public var angle: Double
    public init(type: LeadType, length: Double, angle: Double) {
        self.type = type; self.length = length; self.angle = angle
    }
}

public enum StartPointRule: String, Codable, CaseIterable, Sendable, Identifiable {
    case longestEdge, nearestToLast, corner
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .longestEdge: return "Middle of longest edge"
        case .nearestToLast: return "Nearest to previous cut"
        case .corner: return "Sharpest corner"
        }
    }
}

public enum OperationKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case plasmaCut, mark, punch
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .plasmaCut: return "Plasma cut"
        case .mark: return "Mark / etch"
        case .punch: return "Center punch holes"
        }
    }
}

public struct Operation: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var kind: OperationKind
    public var toolID: UUID?
    /// Layers this operation applies to (empty = all layers).
    public var layers: [String]
    /// Parts this operation applies to (empty = all parts).
    public var drawingIDs: [UUID]
    public var side: CutSide
    public var direction: CutDirection
    public var leadIn: LeadSettings
    public var leadOut: LeadSettings
    public var overcut: Double
    public var startPoint: StartPointRule
    /// Holes smaller than this (mm) are cut slower.
    public var smallHoleDiameter: Double
    public var smallHoleFeedPercent: Double
    /// Punch op: only holes up to this diameter (mm).
    public var punchMaxDiameter: Double
    /// Extra offset added on top of kerf/2 (mm, positive leaves part bigger).
    public var allowance: Double

    public init(name: String, kind: OperationKind, toolID: UUID?, layers: [String] = []) {
        self.id = UUID()
        self.name = name
        self.enabled = true
        self.kind = kind
        self.toolID = toolID
        self.layers = layers
        self.drawingIDs = []
        self.side = kind == .plasmaCut ? .auto : .onLine
        self.direction = .standard
        self.leadIn = LeadSettings(type: kind == .plasmaCut ? .arc : .none, length: 4, angle: 90)
        self.leadOut = LeadSettings(type: kind == .plasmaCut ? .line : .none, length: 2, angle: 90)
        self.overcut = kind == .plasmaCut ? 1 : 0
        self.startPoint = .longestEdge
        self.smallHoleDiameter = 25
        self.smallHoleFeedPercent = 60
        self.punchMaxDiameter = 12
        self.allowance = 0
    }

    public static func defaults(tools: [Tool]) -> [Operation] {
        let cut = tools.first { $0.kind == .plasma && $0.name.contains("3 mm") } ?? tools.first { $0.kind == .plasma }
        return [Operation(name: "Cut parts", kind: .plasmaCut, toolID: cut?.id)]
    }
}
