import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CAMCore

enum SidebarTab: String, CaseIterable, Identifiable {
    case parts = "Parts", operations = "Operations", tools = "Tools", job = "Job"
    var id: String { rawValue }
}

/// Simulation timeline built from a toolpath.
struct SimTimeline {
    struct Event {
        enum Kind { case rapid, pierce, cut }
        var kind: Kind
        var start: Double
        var duration: Double
        var cutIndex: Int
        var from: Vec2
        var to: Vec2
    }
    var events: [Event] = []
    var total: Double = 0

    init() {}

    init(toolpath: Toolpath, project: Project) {
        var t = 0.0
        var pos = Vec2.zero
        for (i, c) in toolpath.cuts.enumerated() {
            let rd = pos.distance(to: c.pierce) / max(project.machine.rapidRate, 1) * 60
            events.append(Event(kind: .rapid, start: t, duration: rd, cutIndex: i, from: pos, to: c.pierce)); t += rd
            let pd = (project.tool(c.toolID)?.pierceDelay ?? 0) + project.machine.pierceOverhead
            events.append(Event(kind: .pierce, start: t, duration: pd, cutIndex: i, from: c.pierce, to: c.pierce)); t += pd
            if c.kind != .punch {
                let cd = c.path.length / max(c.feed, 1) * 60
                events.append(Event(kind: .cut, start: t, duration: cd, cutIndex: i, from: c.pierce, to: c.end)); t += cd
            }
            pos = c.end
        }
        total = t
    }

    /// (finished cuts, length done in current cut, torch position, torch on)
    func state(at t: Double, toolpath: Toolpath) -> (Int, Double, Vec2, Bool) {
        guard !events.isEmpty else { return (0, 0, .zero, false) }
        if t >= total { return (toolpath.cuts.count, 0, toolpath.cuts.last?.end ?? .zero, false) }
        // binary search
        var lo = 0, hi = events.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if events[mid].start <= t { lo = mid } else { hi = mid - 1 }
        }
        let e = events[lo]
        let f = e.duration > 0 ? min(1, max(0, (t - e.start) / e.duration)) : 1
        switch e.kind {
        case .rapid: return (e.cutIndex, 0, Vec2.lerp(e.from, e.to, f), false)
        case .pierce: return (e.cutIndex, 0, e.from, true)
        case .cut:
            let cut = toolpath.cuts[e.cutIndex]
            let len = cut.path.length * f
            return (e.cutIndex, len, cut.path.point(atDistance: len), true)
        }
    }
}

/// A G-code file as it was written by Post G-code.
struct SavedGCode: Equatable {
    var url: URL
    var text: String
}

@Observable
final class AppModel {
    var project: Project {
        didSet { projectChanged(from: oldValue) }
    }
    var toolpath = Toolpath()
    var stats = ToolpathStats()
    var fileURL: URL?
    var isDirty = false
    /// File ▸ Open Recent, newest first.
    private let recents = RecentFiles.standard()
    private(set) var recentFiles: [URL] = RecentFiles.standard().load()
    var recentJobs: [URL] { recentFiles.filter(RecentFiles.isJob) }
    var recentDrawings: [URL] { recentFiles.filter { !RecentFiles.isJob($0) } }
    var selection: Set<UUID> = []
    var selectedDrawing: UUID?
    var selectedOperation: UUID?
    var selectedTool: UUID?
    var tab: SidebarTab = .parts
    var showGCode = false
    /// The G-code file saved last, while the job is unchanged since: the G-code panel shows exactly that file.
    var savedGCode: SavedGCode?
    /// The Send to MASSO sheet (MassoSendView).
    var showMassoSend = false
    var showRapids = true
    var showLeads = true
    /// Dimensions over the parts, to check sizes. A view setting only: not part of the job file.
    var showDimensions = false
    var showParts = true
    var fitRequest = 0
    /// Canvas mode for moving lead-ins and pierce points.
    var editLeads = false

    // drawing editor (see SketchEditing.swift)
    /// The drawing open in the editor (nil = the sheet is shown).
    var editingDrawingID: UUID?
    var sketch = Sketch()
    var sketchSelection: Set<Int> = []
    var sketchTool: SketchTool = .select
    /// Layer that new lines, circles etc. go on.
    var sketchLayer = "0"
    var snapOptions = Sketch.SnapOptions()
    /// Coordinates or a length being typed while drawing.
    var sketchInput = ""
    var sketchCursor: Vec2?
    var sketchSnapKind: Sketch.SnapKind = .none
    /// Bumped when the drawing's origin moved; the editor canvas shifts its view by `sketchLastShift`.
    var sketchShiftEvent = 0
    var sketchLastShift = Vec2.zero
    var sketchFitRequest = 0
    /// Points clicked so far for the shape being drawn (for the hint text).
    var sketchPointCount = 0
    /// What the last Join / Delete pieces did, shown under those buttons.
    var sketchCleanupNote: String?
    /// Area (mm) the next fit should show instead of the whole sheet; the canvas clears it when it fits.
    var pendingFitRect: Rect?
    var cursor: Vec2?
    var message: String?
    /// A file being fetched from iCloud before it opens or imports (see `whenLocal`).
    var cloudDownload: CloudDownload?
    var posts: [PostProcessor] = PostLibrary.all()

    // simulation
    var simTime: Double = 0
    var simPlaying = false
    var simSpeed: Double = 5
    var simActive = false
    private(set) var timeline = SimTimeline()
    private var simTimer: Timer?

    // nesting
    var nestProgress: Double?
    private var nestFlag: NestCancelFlag?

    // undo
    private var undoStack: [Project] = []
    private var redoStack: [Project] = []
    private var lastUndoPush = Date.distantPast
    private var suppressUndo = false
    private var generation = 0

    init() {
        var p = Project()
        if let lib = ToolLibrary.load(), !lib.isEmpty {
            p.tools = lib
            p.operations = CAMCore.Operation.defaults(tools: lib)
        }
        project = p
        regenerate()
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private func projectChanged(from old: Project) {
        isDirty = true
        savedGCode = nil
        if !suppressUndo {
            let now = Date()
            if now.timeIntervalSince(lastUndoPush) > 0.6 {
                undoStack.append(old)
                if undoStack.count > 100 { undoStack.removeFirst() }
                redoStack.removeAll()
            }
            lastUndoPush = now
        }
        regenerate()
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(project)
        let before = project
        suppressUndo = true
        project = prev
        suppressUndo = false
        pruneSelection()
        sketchAfterUndo(from: before)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        let before = project
        suppressUndo = true
        project = next
        suppressUndo = false
        pruneSelection()
        sketchAfterUndo(from: before)
    }

    /// Forces the next change to become its own undo step.
    func breakUndoCoalescing() { lastUndoPush = .distantPast }

    private func pruneSelection() {
        let ids = Set(project.placements.map { $0.id })
        selection = selection.intersection(ids)
    }

    // MARK: Toolpath generation (background)

    func regenerate() {
        generation += 1
        let gen = generation
        let snapshot = project
        Task.detached(priority: .userInitiated) {
            let tp = ToolpathGenerator.generate(snapshot)
            let st = tp.stats(snapshot)
            let tl = SimTimeline(toolpath: tp, project: snapshot)
            await MainActor.run {
                guard gen == self.generation else { return }
                self.toolpath = tp
                self.stats = st
                self.timeline = tl
                if self.simTime > tl.total { self.simTime = tl.total }
            }
        }
    }

    var gcode: String {
        PostLibrary.post(id: project.machine.postID).generate(project: project, toolpath: toolpath)
    }

    var currentPost: PostProcessor { posts.first { $0.id == project.machine.postID } ?? PostProcessor.massoDTHC }

    // MARK: Simulation

    func simToggle() {
        if timeline.total <= 0 { return }
        simActive = true
        if simPlaying { simPause(); return }
        if simTime >= timeline.total { simTime = 0 }
        simPlaying = true
        var last = Date()
        simTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            self.simTime = min(self.timeline.total, self.simTime + now.timeIntervalSince(last) * self.simSpeed)
            last = now
            if self.simTime >= self.timeline.total { self.simPause() }
        }
    }

    func simPause() {
        simPlaying = false
        simTimer?.invalidate()
        simTimer = nil
    }

    func simStop() {
        simPause()
        simActive = false
        simTime = 0
    }

    func simState() -> (Int, Double, Vec2, Bool)? {
        guard simActive else { return nil }
        return timeline.state(at: simTime, toolpath: toolpath)
    }

    // MARK: File handling

    func newProject() {
        guard confirmDiscard() else { return }
        simStop()
        var p = Project()
        if let lib = ToolLibrary.load(), !lib.isEmpty { p.tools = lib; p.operations = CAMCore.Operation.defaults(tools: lib) }
        suppressUndo = true
        project = p
        suppressUndo = false
        undoStack.removeAll(); redoStack.removeAll()
        fileURL = nil
        isDirty = false
        selection = []
        editingDrawingID = nil
        fitRequest += 1
    }

    func openProject() {
        guard confirmDiscard() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "pcc") ?? .json, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url: url)
    }

    func open(url: URL) {
        let ext = url.pathExtension.lowercased()
        if Importer.extensions.contains(ext) { importDrawing(url: url); return }
        whenLocal(url) { self.openJob(url: url) }
    }

    /// Runs `then` once `url`'s contents are on this Mac: straight away for an ordinary file. For one
    /// whose contents are still in iCloud, the download happens off the main thread with a banner and
    /// Cancel, so a slow or stuck iCloud can't freeze the app. Opening another file replaces the wait.
    func whenLocal(_ url: URL, then: @escaping () -> Void) {
        guard CloudFiles.needsDownload(url) else { then(); return }
        let d = CloudDownload(url: url)
        cloudDownload = d
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        Task.detached {
            // Reading the placeholder makes macOS fetch the contents; this waits until they're here.
            let result = Result { _ = try Data(contentsOf: url) }
            await MainActor.run {
                guard self.cloudDownload?.id == d.id else { return }   // cancelled or replaced
                self.cloudDownload = nil
                switch result {
                case .success: then()
                case .failure(let e):
                    self.alert("Could not download \u{201C}\(url.lastPathComponent)\u{201D} from iCloud", e.localizedDescription)
                }
            }
        }
    }

    /// Stops waiting for an iCloud download (macOS may still finish it in the background).
    func cancelCloudDownload() {
        guard let d = cloudDownload else { return }
        cloudDownload = nil
        message = "Stopped waiting for \u{201C}\(d.name)\u{201D} to download from iCloud."
    }

    private func openJob(url: URL) {
        do {
            let p = try Project.decode(Data(contentsOf: url))
            simStop()
            suppressUndo = true
            project = p
            suppressUndo = false
            undoStack.removeAll(); redoStack.removeAll()
            fileURL = url
            isDirty = false
            selection = []
            editingDrawingID = nil
            recentFiles = recents.add(url)
            // Zoom to the job's parts rather than the whole sheet (an empty job shows the sheet).
            var r = Rect.empty
            for pl in p.placements { if let d = p.drawing(pl.drawingID) { r = r.union(pl.placedBounds(for: d.bounds)) } }
            pendingFitRect = r.isEmpty ? nil : r
            fitRequest += 1
        } catch {
            alert("Could not open project", error.localizedDescription)
        }
    }

    @discardableResult
    func save(as: Bool = false) -> Bool {
        var url = fileURL
        if url == nil || `as` {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [UTType(filenameExtension: "pcc") ?? .json]
            panel.nameFieldStringValue = project.name + ".pcc"
            guard panel.runModal() == .OK, let u = panel.url else { return false }
            url = u
        }
        guard let url else { return false }
        do {
            if project.name == "Untitled" || `as` {
                project.name = url.deletingPathExtension().lastPathComponent
            }
            try project.encoded().write(to: url)
            fileURL = url
            isDirty = false
            recentFiles = recents.add(url)
            return true
        } catch {
            alert("Could not save", error.localizedDescription)
            return false
        }
    }

    func confirmDiscard() -> Bool {
        guard isDirty, !(project.drawings.isEmpty) else { return true }
        let a = NSAlert()
        a.messageText = "Save changes to \(project.name)?"
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Don't Save")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func importDrawingPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "dxf") ?? .data, .svg]
            + ["sc", "solidcraft"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { importDrawing(url: url) }
    }

    func importDrawing(url: URL) {
        whenLocal(url) { self.importLocalDrawing(url: url) }
    }

    private func importLocalDrawing(url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "sc" || ext == "solidcraft" {
            // SolidCraft rebuilds the design first, which takes a moment: do it off the main thread.
            message = "Rebuilding \(url.lastPathComponent) in SolidCraft\u{2026}"
            Task.detached {
                let result = Result { try Importer.importParts(url) }
                await MainActor.run { self.finishImport(url: url, result) }
            }
            return
        }
        finishImport(url: url, Result { try Importer.importParts(url) })
    }

    private func finishImport(url: URL, _ result: Result<[(name: String, result: ImportResult)], Error>) {
        do {
            let parts = try result.get()
            breakUndoCoalescing()
            var p = project
            var added: [Drawing] = []
            for part in parts {
                let d = Drawing(name: part.name, contours: part.result.contours)
                if p.drawings.isEmpty && p.name == "Untitled" { p.name = url.deletingPathExtension().lastPathComponent }
                p.add(d)
                added.append(d)
            }
            project = p
            guard let last = added.last else { return }
            selectedDrawing = last.id
            let ids = Set(added.map(\.id))
            selection = Set(project.placements.filter { ids.contains($0.drawingID) }.map(\.id))
            var lines: [String] = []
            for (d, part) in zip(added, parts) {
                var info = "Imported \(d.name): \(fmtLen(d.bounds.width)) × \(fmtLen(d.bounds.height)) \(project.units.label), \(d.contours.count) contours (\(part.result.unitsNote))."
                if !part.result.warnings.isEmpty { info += " " + part.result.warnings.joined(separator: " ") }
                lines.append(info)
            }
            message = lines.joined(separator: " ")
            tab = .parts
            // Zoom to what was just imported (several files imported together: all of them).
            var r = Rect.empty
            for d in added {
                for pl in project.placements where pl.drawingID == d.id { r = r.union(pl.placedBounds(for: d.bounds)) }
            }
            if !r.isEmpty { pendingFitRect = pendingFitRect.map { $0.union(r) } ?? r }
            fitRequest += 1
            recentFiles = recents.add(url)
        } catch {
            if message?.hasPrefix("Rebuilding") == true { message = nil }
            alert("Import failed", error.localizedDescription)
        }
    }

    /// Opens a file the user picked outside the Open panel (Open Recent, Finder, Dock): a job replaces
    /// the current one after offering to save it; a drawing is imported into the current job.
    func openAsked(url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            recentFiles = recents.remove(url)
            alert("\u{201C}\(url.lastPathComponent)\u{201D} can\u{2019}t be found", "It may have been moved, renamed or deleted. It has been removed from Open Recent.")
            return
        }
        if RecentFiles.isJob(url) {
            guard url.standardizedFileURL != fileURL?.standardizedFileURL || isDirty else { return }   // already open
            guard confirmDiscard() else { return }
        }
        open(url: url)
    }

    func clearRecentFiles() {
        recents.clear()
        recentFiles = []
    }

    func exportGCode() {
        guard !toolpath.cuts.isEmpty else {
            alert("Nothing to export", "There are no toolpaths. Import a drawing and make sure an operation is enabled.")
            return
        }
        let post = currentPost
        let panel = NSSavePanel()
        // No content types: macOS doesn't know .nc/.tap/.ngc, and with an unknown type the panel added
        // the extension a second time ("Job.nc.nc"). The extension is handled by outputURL(for:) instead.
        panel.allowedContentTypes = []
        panel.nameFieldStringValue = project.name + "." + post.fileExtension
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        let url = post.outputURL(for: picked)
        if url != picked && FileManager.default.fileExists(atPath: url.path) {
            // the panel only asked about the name it showed
            let a = NSAlert()
            a.messageText = "\u{201C}\(url.lastPathComponent)\u{201D} already exists. Do you want to replace it?"
            a.addButton(withTitle: "Replace")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        writeGCode(to: url)
    }

    /// Writes the job's G-code to `url`, then shows the G-code panel with that file.
    func writeGCode(to url: URL) {
        let post = currentPost
        do {
            let text = post.generate(project: project, toolpath: toolpath, programName: url.deletingPathExtension().lastPathComponent)
            try text.write(to: url, atomically: true, encoding: .utf8)
            message = "G-code written to \(url.lastPathComponent) (\(toolpath.cuts.count) cuts, \(post.name))."
            savedGCode = SavedGCode(url: url, text: text)
            showGCode = true
        } catch {
            alert("Could not write G-code", error.localizedDescription)
        }
    }

    /// File ▸ Send to MASSO…: opens the sheet that posts the job and sends it through MASSO Link 3.
    func sendToMasso() {
        guard !toolpath.cuts.isEmpty else {
            alert("Nothing to send", "There are no toolpaths. Import a drawing and make sure an operation is enabled.")
            return
        }
        showMassoSend = true
    }

    /// The name the G-code gets on the MASSO's USB drive.
    var massoFileName: String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let base = project.name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? "Job" : base) + "." + currentPost.fileExtension
    }

    /// Posts the job into PlasmaCutCam's own folder for MASSO Link to read, and returns the file.
    func writeGCodeForMasso(named name: String) throws -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("PlasmaCutCam/Sent to MASSO", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = currentPost.outputURL(for: dir.appendingPathComponent(name))
        let text = currentPost.generate(project: project, toolpath: toolpath,
                                        programName: url.deletingPathExtension().lastPathComponent)
        try text.write(to: url, atomically: true, encoding: .utf8)
        savedGCode = SavedGCode(url: url, text: text)   // the G-code panel shows the file that was sent
        return url
    }

    // MARK: Editing helpers

    /// Lays out all parts in the background; `nestProgress` is non-nil while it runs.
    func nest() {
        guard nestProgress == nil, !project.drawings.isEmpty else { return }
        let snapshot = project
        let flag = NestCancelFlag()
        nestFlag = flag
        nestProgress = 0
        Task.detached(priority: .userInitiated) {
            var lastReport = Date.distantPast
            let res = Nester.nest(snapshot) { f in
                if flag.isSet { return false }
                let now = Date()
                if now.timeIntervalSince(lastReport) > 0.05 {
                    lastReport = now
                    Task { @MainActor in
                        if self.nestFlag === flag && self.nestProgress != nil { self.nestProgress = f }
                    }
                }
                return true
            }
            await MainActor.run { self.finishNest(res, flag: flag) }
        }
    }

    func cancelNest() { nestFlag?.set() }

    private func finishNest(_ res: Nester.Result, flag: NestCancelFlag) {
        guard nestFlag === flag else { return }
        nestFlag = nil
        nestProgress = nil
        if res.cancelled { message = "Nesting cancelled – layout unchanged."; return }
        breakUndoCoalescing()
        project.placements = res.placements
        selection = []
        let used = String(format: "%.0f%%", res.utilization * 100)
        message = res.unplaced > 0
            ? "\(res.unplaced) part(s) did not fit on the sheet. \(res.placements.count) nested, \(used) of the sheet used."
            : "Nested \(res.placements.count) part(s) – \(used) of the sheet used."
        fitRequest += 1
    }

    func movePlacement(_ id: UUID, to pos: Vec2) {
        guard let i = project.placements.firstIndex(where: { $0.id == id }) else { return }
        project.placements[i].position = pos
    }

    func rotateSelection(by deg: Double) {
        breakUndoCoalescing()
        for id in selection {
            guard let i = project.placements.firstIndex(where: { $0.id == id }),
                  let d = project.drawing(project.placements[i].drawingID) else { continue }
            let before = project.placements[i].placedBounds(for: d.bounds)
            var r = (project.placements[i].rotation + deg).truncatingRemainder(dividingBy: 360)
            if r < 0 { r += 360 }
            project.placements[i].rotation = r
            // keep the part centred where it was
            let after = project.placements[i].placedBounds(for: d.bounds)
            project.placements[i].position = project.placements[i].position + (before.center - after.center)
        }
    }

    func nudgeSelection(_ v: Vec2) {
        for id in selection {
            guard let i = project.placements.firstIndex(where: { $0.id == id }) else { continue }
            project.placements[i].position = project.placements[i].position + v
        }
    }

    func deleteSelection() {
        breakUndoCoalescing()
        project.placements.removeAll { selection.contains($0.id) }
        selection = []
    }

    func duplicateSelection() {
        breakUndoCoalescing()
        var newSel: Set<UUID> = []
        for id in selection {
            guard let pl = project.placements.first(where: { $0.id == id }), let d = project.drawing(pl.drawingID) else { continue }
            var copy = Placement(drawingID: pl.drawingID, position: .zero, rotation: pl.rotation, mirrored: pl.mirrored)
            let bb = pl.placedBounds(for: d.bounds)
            copy.position = Vec2(bb.maxX + project.nest.spacing, bb.minY)
            project.placements.append(copy)
            newSel.insert(copy.id)
        }
        selection = newSel
    }

    func addCopy(of drawingID: UUID) {
        guard let d = project.drawing(drawingID) else { return }
        breakUndoCoalescing()
        let p = Placement(drawingID: drawingID, position: Nester.firstFreeSpot(for: d.bounds, in: project))
        project.placements.append(p)
        selection = [p.id]
    }

    func removeDrawing(_ id: UUID) {
        breakUndoCoalescing()
        project.remove(drawingID: id)
        if selectedDrawing == id { selectedDrawing = nil }
        pruneSelection()
    }

    // MARK: Lead-in editing

    /// One contour of one placed part.
    struct LeadTarget: Equatable {
        let placementID: UUID
        let drawingID: UUID
        let contour: Int
    }

    /// The closed-contour cut whose pierce point is within `tolerance` mm of `p`.
    func pierceHit(_ p: Vec2, tolerance: Double) -> (target: LeadTarget, cut: CutPath)? {
        var best: (LeadTarget, CutPath, Double)?
        for c in toolpath.cuts where c.kind != .punch && c.contour >= 0 {
            let dist = c.pierce.distance(to: p)
            guard dist <= tolerance, dist < (best?.2 ?? .infinity),
                  let pl = project.placements.first(where: { $0.id == c.placementID }),
                  let d = project.drawing(pl.drawingID), d.contours.indices.contains(c.contour),
                  d.contours[c.contour].polyline.closed else { continue }
            best = (LeadTarget(placementID: pl.id, drawingID: d.id, contour: c.contour), c, dist)
        }
        return best.map { ($0.0, $0.1) }
    }

    /// The closed contour of a placed part within `tolerance` mm of `p`.
    func contourHit(_ p: Vec2, tolerance: Double) -> LeadTarget? {
        var best: (LeadTarget, Double)?
        for pl in project.placements {
            guard let d = project.drawing(pl.drawingID),
                  pl.placedBounds(for: d.bounds).expanded(by: tolerance).contains(p) else { continue }
            let q = pl.transform(for: d.bounds).inverted.apply(p)
            for (i, c) in d.contours.enumerated() where c.polyline.closed {
                let dist = c.polyline.distance(to: q)
                if dist <= tolerance && dist < (best?.1 ?? .infinity) {
                    best = (LeadTarget(placementID: pl.id, drawingID: d.id, contour: i), dist)
                }
            }
        }
        return best?.0
    }

    private func withLeadTarget(_ t: LeadTarget, _ change: (inout Drawing, (Vec2) -> Vec2) -> Void) {
        guard let pl = project.placements.first(where: { $0.id == t.placementID }),
              let di = project.drawings.firstIndex(where: { $0.id == t.drawingID }) else { return }
        let toDrawing = pl.transform(for: project.drawings[di].bounds).inverted
        var d = project.drawings[di]
        change(&d) { toDrawing.apply($0) }
        if d != project.drawings[di] { project.drawings[di] = d }
    }

    /// Starts the cut of the target contour at the point on it nearest to `p` (sheet mm), with the
    /// operation's normal lead-in.
    func moveLeadStart(_ t: LeadTarget, to p: Vec2) {
        withLeadTarget(t) { d, local in d.setLeadStart(t.contour, near: local(p)) }
    }

    /// Pierces the target contour at `p` (sheet mm) with a straight lead-in.
    func moveLeadPierce(_ t: LeadTarget, to p: Vec2) {
        withLeadTarget(t) { d, local in d.setLeadPierce(t.contour, at: local(p)) }
    }

    /// Fixes the start point where it currently is (before the pierce point is moved freely).
    func pinLeadStart(_ t: LeadTarget, at p: Vec2) {
        withLeadTarget(t) { d, local in
            if d.leadEdit(t.contour)?.start == nil { d.setLeadStart(t.contour, near: local(p)) }
        }
    }

    /// Cuts the target contour as a hole (lead-in inside), an outline (lead-in outside), or nil = automatic.
    func setCutAsHole(_ t: LeadTarget, _ hole: Bool?) {
        breakUndoCoalescing()
        withLeadTarget(t) { d, _ in d.setCutAsHole(t.contour, hole) }
    }

    /// The generated cut for a target contour (first one if the contour is cut by several operations).
    func cut(for t: LeadTarget) -> CutPath? {
        toolpath.cuts.first { $0.placementID == t.placementID && $0.contour == t.contour && $0.kind != .punch }
    }

    /// Restores the operation's lead-in on one contour, or on every contour of the part.
    func resetLeads(_ t: LeadTarget, wholePart: Bool) {
        breakUndoCoalescing()
        withLeadTarget(t) { d, _ in d.resetLeads(wholePart ? nil : t.contour) }
    }

    func placementAt(_ p: Vec2) -> UUID? {
        var best: (UUID, Double)?
        for pl in project.placements.reversed() {
            guard let d = project.drawing(pl.drawingID) else { continue }
            let bb = pl.placedBounds(for: d.bounds)
            guard bb.expanded(by: 2).contains(p) else { continue }
            // prefer a hit on the actual outline region
            let m = pl.transform(for: d.bounds)
            let inside = d.contours.contains { c in c.polyline.closed && c.polyline.transformed(m).contains(p) }
            let score = (inside ? 0 : 1e9) + bb.width * bb.height
            if best == nil || score < best!.1 { best = (pl.id, score) }
        }
        return best?.0
    }

    func fmtLen(_ mm: Double) -> String {
        let v = mm / project.units.factor
        return String(format: project.units == .mm ? "%.1f" : "%.3f", v)
    }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    func reloadPosts() {
        posts = PostLibrary.all()
        savedGCode = nil     // an edited post changes the G-code without changing the job
    }

}

/// Persistent default tool library.
enum ToolLibrary {
    static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("PlasmaCutCam/tools.json")
    }

    static func load() -> [Tool]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Tool].self, from: data)
    }

    static func save(_ tools: [Tool]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        try enc.encode(tools).write(to: url)
    }
}

/// Thread-safe cancel flag for background nesting.
final class NestCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}
