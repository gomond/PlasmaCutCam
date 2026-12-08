import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CAMCore

// Command line front end: pcc <drawing.dxf|svg> [options]
// Useful for batch posting and for testing the CAM core without the GUI.

func usage() -> Never {
    print("""
    usage: pcc <file.dxf|file.svg|project.pcc> [options]
      --post <id>         post processor (\(PostLibrary.all().map { $0.id }.joined(separator: ", ")))
      --kerf <mm>         kerf width of the cutting tool
      --feed <mm/min>     cut feed rate
      --qty <n>           number of copies (nested)
      --sheet <WxH>       sheet size in mm (default 1220x1220)
      --scale <f>         scale drawing (e.g. 25.4 for inch drawings)
      --inch              output G-code in inches
      -o <file>           G-code output file (default: stdout)
      --png <file>        render a preview image of the toolpaths
      --save <file.pcc>   save the project
    """)
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let input = args.first, !input.hasPrefix("-") else { usage() }
args.removeFirst()

var opts: [String: String] = [:]
var flags: Set<String> = []
while !args.isEmpty {
    let a = args.removeFirst()
    if a == "--inch" { flags.insert(a); continue }
    guard !args.isEmpty else { usage() }
    opts[a] = args.removeFirst()
}

var project: Project
let url = URL(fileURLWithPath: input)
do {
    if url.pathExtension.lowercased() == "pcc" {
        project = try Project.decode(Data(contentsOf: url))
    } else {
        project = Project()
        let res = try Importer.importFile(url)
        for w in res.warnings { FileHandle.standardError.write("import: \(w)\n".data(using: .utf8)!) }
        FileHandle.standardError.write("units: \(res.unitsNote)\n".data(using: .utf8)!)
        project.name = url.deletingPathExtension().lastPathComponent
        let d = Drawing(name: project.name, contours: res.contours, scale: Double(opts["--scale"] ?? "1") ?? 1,
                        quantity: Int(opts["--qty"] ?? "1") ?? 1)
        project.add(d)
        if let sheet = opts["--sheet"] {
            let p = sheet.lowercased().split(separator: "x").compactMap { Double($0) }
            if p.count == 2 { project.sheet.width = p[0]; project.sheet.height = p[1] }
        }
        project.placements = Nester.nest(project).placements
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
} else if opts["--png"] == nil && opts["--save"] == nil {
    print(gcode, terminator: "")
}

if let save = opts["--save"] {
    try project.encoded().write(to: URL(fileURLWithPath: save))
}

if let png = opts["--png"] {
    let size = CGSize(width: 1600, height: 1200)
    var bb = Rect(minX: 0, minY: 0, maxX: project.sheet.width, maxY: project.sheet.height)
    var partsBB = Rect.empty
    for p in project.placements { if let d = project.drawing(p.drawingID) { partsBB = partsBB.union(p.placedBounds(for: d.bounds)) } }
    if !partsBB.isEmpty { bb = partsBB.expanded(by: 15) }
    let view = SceneRenderer.fit(bb, in: size)
    var o = SceneRenderer.Options()
    o.dark = false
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
