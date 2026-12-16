import Foundation

/// Reads SolidCraft designs (.sc). The file holds the feature history, not cut geometry, so the
/// design is rebuilt by SolidCraft's own command-line tool (`solidcraft-cli`, inside SolidCraft.app)
/// and each body is exported as a 1:1 mm DXF: a sheet-metal body as its flat pattern, any other body
/// as its largest flat face (a plate's top face, holes included), seen from outside the body.
/// Each body becomes one part.
public enum SolidCraftImporter {

    public struct Part: Sendable {
        public var body: String
        public var result: ImportResult
    }

    /// Where solidcraft-cli is looked for: $PCC_SOLIDCRAFT_CLI, then SolidCraft.app in the usual places.
    public static func findCLI() -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["PCC_SOLIDCRAFT_CLI"], !env.isEmpty { candidates.append(env) }
        #if os(macOS)
        for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
            candidates.append(dir + "/SolidCraft.app/Contents/MacOS/solidcraft-cli")
        }
        #endif
        return candidates.lazy.map { URL(fileURLWithPath: $0) }.first { fm.isExecutableFile(atPath: $0.path) }
    }

    public static func importFile(_ url: URL, chainTolerance: Double) throws -> [Part] {
        guard let cli = findCLI() else {
            #if os(macOS)
            throw ImportError.unsupported("Importing a SolidCraft design needs SolidCraft installed in Applications. " +
                                          "Alternatively, export the part from SolidCraft as DXF and import that.")
            #else
            throw ImportError.unsupported("SolidCraft designs can only be imported on a Mac with SolidCraft installed. " +
                                          "Export the part from SolidCraft as DXF and import that instead.")
            #endif
        }
        // Each run of the CLI rebuilds the design, so the work is done in as few runs as possible.
        // 1. Rebuild the design: body names, sizes and volumes.
        let evalJSON = try run(cli, ["eval", url.path, "--quiet"], what: "rebuild the design")
        let bodies = (evalJSON["bodies"] as? [[String: Any]] ?? []).compactMap(Body.init)
        guard !bodies.isEmpty else { throw ImportError.unsupported("The SolidCraft design has no bodies to cut.") }

        var parts: [Part] = []
        var faceBodies = bodies
        // 2. Sheet-metal bodies (only if the design has sheet metal at all): their flat patterns.
        if designMentionsSheetMetal(url) {
            faceBodies = []
            for body in bodies {
                let step: [String: Any] = ["command": "sheet.export_dxf", "params": ["body": body.name, "bend_lines": false]]
                if let r = try? runScript(cli, design: url, steps: [step], what: "export the flat pattern"),
                   let dxf = r.first?["dxf"] as? String,
                   var res = try? DXFImporter.importData(Data(dxf.utf8), chainTolerance: chainTolerance) {
                    res.unitsNote = "SolidCraft sheet metal \(body.name), flat pattern"
                    parts.append(Part(body: body.name, result: res))
                } else {
                    faceBodies.append(body)   // refused: not a sheet-metal body
                }
            }
        }
        // 3. The other bodies' faces, in one run, then the largest flat face of each.
        var skipped: [String] = []          // no flat face
        var notPlates: [Part] = []          // not a flat plate (a bolt, a motor, a weldment...)
        if !faceBodies.isEmpty {
            let faceSteps = faceBodies.map { ["command": "model.faces", "params": ["body": $0.name]] as [String: Any] }
            let faceResults = try runScript(cli, design: url, steps: faceSteps, what: "list the bodies' faces")
            var chosen: [(Body, Face)] = []
            for (i, body) in faceBodies.enumerated() {
                let faces = (faceResults.indices.contains(i) ? faceResults[i]["faces"] as? [[String: Any]] : nil) ?? []
                if let f = pickFace(faces) { chosen.append((body, f)) } else { skipped.append(body.name) }
            }
            // 4. Export those faces: all in one run, or one by one if that fails.
            let steps = chosen.map { ["command": "file.export_face_dxf", "params": ["body": $0.0.name, "point": $0.1.point]] as [String: Any] }
            var dxfs: [String?] = Array(repeating: nil, count: chosen.count)
            if let r = try? runScript(cli, design: url, steps: steps, what: "export the faces"), r.count == chosen.count {
                dxfs = r.map { $0["dxf"] as? String }
            } else {
                for (i, step) in steps.enumerated() {
                    dxfs[i] = (try? runScript(cli, design: url, steps: [step], what: "export a face"))?.first?["dxf"] as? String
                }
            }
            for ((body, face), dxf) in zip(chosen, dxfs) {
                guard let dxf, var res = try? DXFImporter.importData(Data(dxf.utf8), chainTolerance: chainTolerance) else {
                    skipped.append(body.name); continue
                }
                // A face is drawn as seen from outside the body: one facing -X, -Y or -Z comes out mirrored.
                // Flip it back so the part is the right way round (for -Z exactly as seen from above).
                if face.facesNegative {
                    let flip = Affine.scale(1, -1)
                    res.contours = res.contours.map { Contour(polyline: $0.polyline.transformed(flip), layer: $0.layer) }
                }
                var note = "SolidCraft body \(body.name), \(face.axisName) face"
                let t = body.thickness(along: face.normal)
                if let t { note += String(format: ", %.4g mm thick", t) }
                res.unitsNote = note
                if let t, t > 50 {
                    res.warnings.append(String(format: "%@ is %.4g mm thick, more than a plasma torch cuts: delete it if it is not a cut part.", body.name, t))
                }
                let part = Part(body: body.name, result: res)
                // A plate's volume is its face area times its thickness; a bolt's or a motor's is far less.
                if let t, let v = body.volume, t > 0, v < face.area * t * 0.85 { notPlates.append(part) } else { parts.append(part) }
            }
        }
        if parts.isEmpty && notPlates.isEmpty {
            throw ImportError.unsupported("None of the design's bodies has a flat face to cut (\(skipped.joined(separator: ", "))).")
        }
        var notes: [String] = []
        if parts.isEmpty {
            parts = notPlates
            notes.append("None of the bodies is a flat plate; each was imported as the outline of its largest flat face.")
        } else if !notPlates.isEmpty {
            notes.append("Skipped \(notPlates.map(\.body).joined(separator: ", ")): not flat plates.")
        }
        if !skipped.isEmpty { notes.append("Skipped \(skipped.joined(separator: ", ")): no flat face to cut.") }
        parts[0].result.warnings += notes
        return parts
    }

    struct Body {
        var name: String
        var volume: Double?
        var bboxMin: [Double]?
        var bboxMax: [Double]?
        init?(_ j: [String: Any]) {
            guard let n = j["name"] as? String else { return nil }
            name = n
            volume = j["volume_mm3"] as? Double
            let bb = j["bbox"] as? [String: Any]
            bboxMin = bb?["min"] as? [Double]
            bboxMax = bb?["max"] as? [Double]
        }
        /// The body's size along an axis-aligned face normal, from its bounding box.
        func thickness(along n: [Double]) -> Double? {
            guard let mn = bboxMin, let mx = bboxMax, mn.count == 3, mx.count == 3 else { return nil }
            for k in 0..<3 where abs(abs(n[k]) - 1) < 1e-6 { return mx[k] - mn[k] }
            return nil
        }
    }

    /// Whether the design's history has any sheet-metal feature (its document.json, in the .sc zip).
    static func designMentionsSheetMetal(_ url: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", url.path, "document.json"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return true }   // can't tell: try the flat patterns
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return true }
        return String(decoding: data, as: UTF8.self).contains("\"sheet")
    }

    // MARK: - Face choice

    struct Face {
        var point: [Double]; var normal: [Double]; var area: Double
        /// The normal's main component is negative.
        var facesNegative: Bool {
            let k = (0..<3).max { abs(normal[$0]) < abs(normal[$1]) }!
            return normal[k] < 0
        }
        var axisName: String {
            for k in 0..<3 where abs(abs(normal[k]) - 1) < 1e-6 { return (normal[k] > 0 ? "+" : "-") + ["X", "Y", "Z"][k] }
            return "angled"
        }
    }

    /// The largest planar face; between faces of (nearly) the same area, e.g. a plate's top and bottom,
    /// the one facing most toward +Z, then +Y, then +X, so a plate drawn on XY is seen from above.
    static func pickFace(_ faces: [[String: Any]]) -> Face? {
        let flat: [Face] = faces.compactMap { f in
            guard f["surface_type"] as? String == "plane",
                  let p = f["point"] as? [Double], p.count == 3,
                  let n = f["plane_normal"] as? [Double], n.count == 3,
                  let a = f["area"] as? Double, a > 0 else { return nil }
            return Face(point: p, normal: n, area: a)
        }
        guard let maxArea = flat.map(\.area).max() else { return nil }
        let big = flat.filter { $0.area >= maxArea * 0.98 }
        return big.max { a, b in
            for k in [2, 1, 0] where abs(a.normal[k] - b.normal[k]) > 1e-6 { return a.normal[k] < b.normal[k] }
            return a.area < b.area
        }
    }

    // MARK: - Running solidcraft-cli

    static func runScript(_ cli: URL, design: URL, steps: [[String: Any]], what: String) throws -> [[String: Any]] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pcc-sc-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try JSONSerialization.data(withJSONObject: ["commands": steps.map { ["command": $0["command"]!, "params": $0["params"]!] }])
            .write(to: tmp)
        let out = try run(cli, ["run", tmp.path, "--in", design.path, "--results", "--quiet"], what: what)
        guard let results = out["results"] as? [[String: Any]] else {
            throw ImportError.unreadable("SolidCraft could not \(what).")
        }
        return results
    }

    /// Runs the CLI with its JSON written to a file (so a large reply can't fill a pipe) and returns it.
    /// A reply that is a bare list (run --results) comes back as ["results": list].
    static func run(_ cli: URL, _ args: [String], what: String) throws -> [String: Any] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pcc-sc-out-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = cli
        p.arguments = args + ["--json-out", tmp.path]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { throw ImportError.unreadable("Could not start SolidCraft's command-line tool: \(error.localizedDescription)") }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let data = (try? Data(contentsOf: tmp)) ?? Data()
        let obj = try? JSONSerialization.jsonObject(with: data)
        if p.terminationStatus != 0 {
            let msg = (obj as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["error"] as? String }
                ?? stderr.split(separator: "\n").last.map(String.init) ?? "exit status \(p.terminationStatus)"
            throw ImportError.unreadable("SolidCraft could not \(what): \(msg)")
        }
        if let d = obj as? [String: Any] { return d }
        if let l = obj as? [[String: Any]] { return ["results": l] }
        throw ImportError.unreadable("SolidCraft could not \(what): unexpected reply.")
    }
}
