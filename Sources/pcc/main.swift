import Foundation
#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif
import CAMCore

// Command line front end: pcc <drawing.dxf|svg|sc> [options]
// Useful for batch posting and for testing the CAM core without the GUI.

func usage() -> Never {
    print("""
    usage: pcc <file.dxf|file.svg|design.sc>[=qty] ... [options]
           pcc <project.pcc> [options]
      --post <id>         post processor (\(PostLibrary.all().map { $0.id }.joined(separator: ", ")))
      --kerf <mm>         kerf width of the cutting tool
      --feed <mm/min>     cut feed rate
      --qty <n>           copies of each drawing without its own =qty (default 1)
      --sheet <WxH>       sheet size in mm (default 1220x1220)
      --nest <true|rect>  true-shape (default) or rectangular nesting
      --rotate <deg>      nest rotation step: 0 (none), 180, 90 (default), 45, 15 ...
      --gravity <left|bottom>  pack direction for true-shape nesting
      --spacing <mm>      gap between parts (default 6)
      --margin <mm>       sheet edge margin (default 10)
      --no-holes          don't nest parts inside holes of other parts
      --res <mm>          true-shape grid cell size (default: automatic)
      --scale <f>         scale drawing (e.g. 25.4 for inch drawings)
      --inch              output G-code in inches
      -o <file>           G-code output file (default: stdout)
      --png <file>        render a preview image of the toolpaths
      --dims              show part dimensions in the --png image
      --save <file.pcc>   save the project
      --masso <machine>   send the G-code to this MASSO (name or id in MASSO Link 3, which must be running)
      --masso-folder <f>  folder on the MASSO's USB drive (default: the top of the drive)
    """)
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
var inputs: [String] = []
while let a = args.first, !a.hasPrefix("-") { inputs.append(a); args.removeFirst() }
guard let input = inputs.first else { usage() }

var opts: [String: String] = [:]
var flags: Set<String> = []
while !args.isEmpty {
    let a = args.removeFirst()
    if a == "--inch" || a == "--no-holes" || a == "--dims" { flags.insert(a); continue }
    guard !args.isEmpty else { usage() }
    opts[a] = args.removeFirst()
}

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

var project: Project
let url = URL(fileURLWithPath: input)
do {
    if url.pathExtension.lowercased() == "pcc" {
        project = try Project.decode(Data(contentsOf: url))
    } else {
        project = Project()
        for spec in inputs {
            // "part.dxf=5" -> 5 copies
            var path = spec
            var qty = Int(opts["--qty"] ?? "1") ?? 1
            if let eq = spec.lastIndex(of: "="), let n = Int(spec[spec.index(after: eq)...]) {
                path = String(spec[..<eq]); qty = n
            }
            let u = URL(fileURLWithPath: path)
            for (name, res) in try Importer.importParts(u) {
                for w in res.warnings { log("import: \(w)") }
                log("\(name): \(res.unitsNote)")
                if project.drawings.isEmpty { project.name = u.deletingPathExtension().lastPathComponent }
                project.add(Drawing(name: name, contours: res.contours, scale: Double(opts["--scale"] ?? "1") ?? 1,
                                    quantity: qty))
            }
        }
        if let sheet = opts["--sheet"] {
            let p = sheet.lowercased().split(separator: "x").compactMap { Double($0) }
            if p.count == 2 { project.sheet.width = p[0]; project.sheet.height = p[1] }
        }
        if let m = opts["--nest"] { project.nest.method = m.hasPrefix("rect") ? .rectangular : .trueShape }
        if let r = opts["--rotate"].flatMap(Double.init) { project.nest.rotationStep = r }
        if let g = opts["--gravity"] { project.nest.gravity = g.hasPrefix("b") ? .bottom : .left }
        if let v = opts["--spacing"].flatMap(Double.init) { project.nest.spacing = v }
        if let v = opts["--margin"].flatMap(Double.init) { project.nest.margin = v }
        if flags.contains("--no-holes") { project.nest.partsInHoles = false }
        if let v = opts["--res"].flatMap(Double.init) { project.nest.resolution = v }
        let start = Date()
        let res = Nester.nest(project)
        project.placements = res.placements
        log(String(format: "nest: %d placed, %d did not fit, %.1f%% of sheet used (%.2f s)",
                   res.placements.count, res.unplaced, res.utilization * 100, Date().timeIntervalSince(start)))
    }
} catch {
    FileHandle.standardError.write("error: \(error.localizedDescription)\n".data(using: .utf8)!)
    exit(1)
}

if let post = opts["--post"] { project.machine.postID = post }
if flags.contains("--inch") { project.units = .inch }
if let k = opts["--kerf"].flatMap(Double.init), let id = project.operations.first?.toolID,
   let i = project.tools.firstIndex(where: { $0.id == id }) { project.tools[i].kerf = k }
if let f = opts["--feed"].flatMap(Double.init), let id = project.operations.first?.toolID,
   let i = project.tools.firstIndex(where: { $0.id == id }) { project.tools[i].feed = f }

let tp = ToolpathGenerator.generate(project)
for w in tp.warnings { FileHandle.standardError.write("warning: \(w)\n".data(using: .utf8)!) }
let st = tp.stats(project)
FileHandle.standardError.write(String(format: "parts: %d  cuts: %d  cut length: %.0f mm  rapids: %.0f mm  est. time: %d:%02d\n",
                                      project.placements.count, tp.cuts.count, st.cutLength, st.rapidLength,
                                      Int(st.seconds) / 60, Int(st.seconds) % 60).data(using: .utf8)!)

let post = PostLibrary.post(id: project.machine.postID)
let gcode = post.generate(project: project, toolpath: tp)
if let out = opts["-o"] {
    try gcode.write(toFile: out, atomically: true, encoding: .utf8)
} else if opts["--png"] == nil && opts["--save"] == nil && opts["--masso"] == nil {
    print(gcode, terminator: "")
}

if let machineKey = opts["--masso"] {
    // write the file MASSO Link sends: the -o file, or one in the temporary folder
    let file = opts["-o"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory.appendingPathComponent(project.name + "." + post.fileExtension)
    if opts["-o"] == nil { try gcode.write(to: file, atomically: true, encoding: .utf8) }
    do {
        let client = try MassoLinkClient.connect(clientName: "pcc")
        let machines = try await client.machines()
        guard let m = MassoLinkClient.find(machineKey, in: machines) else {
            log("masso: no machine called \"\(machineKey)\" in MASSO Link. Machines: "
                + (machines.isEmpty ? "none" : machines.map(\.name).joined(separator: ", ")))
            exit(2)
        }
        let status = try await client.status(machine: m.id)
        if let loaded = status.job?.file,
           status.state == "running" || status.state == "waiting",
           (loaded as NSString).lastPathComponent.caseInsensitiveCompare(file.lastPathComponent) == .orderedSame {
            log("masso: \(m.name) is running \(loaded); choose another output file name")
            exit(5)
        }
        let t = try await client.send(file: file, toMachine: m.id, folder: opts["--masso-folder"])
        let done = try await client.waitUntilFinished(t)
        if let why = done.failureText { log("masso: \(why)"); exit(5) }
        log("masso: sent \(file.lastPathComponent) to \(m.name)")
    } catch {
        log("masso: \(error.localizedDescription)")
        exit(5)
    }
}

if let save = opts["--save"] {
    try project.encoded().write(to: URL(fileURLWithPath: save))
}

#if canImport(CoreGraphics) && canImport(ImageIO)
if let png = opts["--png"] {
    let size = CGSize(width: 1600, height: 1200)
    var bb = Rect(minX: 0, minY: 0, maxX: project.sheet.width, maxY: project.sheet.height)
    var partsBB = Rect.empty
    for p in project.placements { if let d = project.drawing(p.drawingID) { partsBB = partsBB.union(p.placedBounds(for: d.bounds)) } }
    if !partsBB.isEmpty { bb = partsBB.expanded(by: 15) }
    let view = SceneRenderer.fit(bb, in: size)
    var o = SceneRenderer.Options()
    o.dark = false
    o.showDimensions = flags.contains("--dims")
    let r = SceneRenderer(project: project, toolpath: tp, view: view, options: o)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    r.draw(in: ctx, size: size)
    let img = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: png) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}
#else
if opts["--png"] != nil {
    FileHandle.standardError.write("warning: --png preview is only available on macOS for now\n".data(using: .utf8)!)
}
#endif
