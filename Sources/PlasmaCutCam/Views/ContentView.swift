import SwiftUI
import UniformTypeIdentifiers
import CAMCore

struct ContentView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HSplitView {
            if model.editingDrawingID != nil {
                DrawingEditPanel(model: model)
                    .frame(minWidth: 330, idealWidth: 370, maxWidth: 520)
                VStack(spacing: 0) {
                    SketchCanvasView(model: model)
                        .frame(minWidth: 400, minHeight: 300)
                    Divider()
                    SketchStatusBar(model: model)
                }
                .layoutPriority(1)
            } else {
                sheetSidebar
                sheetCanvas
            }

            if model.showGCode && model.editingDrawingID == nil {
                GCodePanel(model: model)
                    .frame(minWidth: 260, idealWidth: 320, maxWidth: 600)
            }
        }
        .overlay(alignment: .top) {
            if let d = model.cloudDownload {
                CloudDownloadBanner(download: d) { model.cancelCloudDownload() }
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.cloudDownload)
        .toolbar { toolbar }
        .sheet(isPresented: $model.showMassoSend) { MassoSendView(model: model) }
        .onReceive(NotificationCenter.default.publisher(for: .pccShowHelp)) { note in
            if let page = note.object as? String { HelpCenter.shared.page = page }
            openWindow(id: "help")
        }
        .navigationTitle(model.project.name + (model.isDirty ? " — Edited" : ""))
        .navigationSubtitle(model.editingDrawing.map { "Editing \($0.name)" } ?? model.currentPost.name)
    }

    private var sheetSidebar: some View {
            VStack(spacing: 0) {
                Picker("", selection: $model.tab) {
                    ForEach(SidebarTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(8)
                Divider()
                Group {
                    switch model.tab {
                    case .parts: PartsPanel(model: model)
                    case .operations: OperationsPanel(model: model)
                    case .tools: ToolsPanel(model: model)
                    case .job: JobPanel(model: model)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(minWidth: 330, idealWidth: 370, maxWidth: 520)
    }

    private var sheetCanvas: some View {
            VStack(spacing: 0) {
                CanvasView(model: model)
                    .frame(minWidth: 400, minHeight: 300)
                    .overlay(alignment: .top) {
                        if let f = model.nestProgress {
                            NestProgressView(fraction: f) { model.cancelNest() }
                                .padding(.top, 12)
                        } else if model.editLeads {
                            LeadEditBanner { model.editLeads = false }
                                .padding(.top, 12)
                        }
                    }
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        for p in providers {
                            _ = p.loadObject(ofClass: URL.self) { url, _ in
                                guard let url else { return }
                                DispatchQueue.main.async { model.open(url: url) }
                            }
                        }
                        return true
                    }
                Divider()
                SimulationBar(model: model)
                StatusBar(model: model)
            }
            .layoutPriority(1)
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.importDrawingPanel() } label: { Label("Import", systemImage: "square.and.arrow.down") }
                .help("Import DXF, SVG or SolidCraft (⌘I)")
        }
        ToolbarItemGroup {
            Button { model.nest() } label: { Label("Nest", systemImage: "square.grid.3x2") }
                .help("Nest all parts on the sheet (⌘K)")
                .disabled(model.project.drawings.isEmpty || model.nestProgress != nil)
            Button { model.fitRequest += 1 } label: { Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right") }
                .help("Zoom to fit (F, or double-click)")
            Button { model.editSelectedDrawing() } label: { Label("Edit Drawing", systemImage: "pencil.and.outline") }
                .help("Edit the selected part's drawing (⇧⌘E, or double-click the part)")
                .disabled(model.editingDrawingID != nil || model.drawingToEdit == nil)
            Toggle(isOn: $model.editLeads) { Label("Edit Leads", systemImage: "scope") }
                .help("Move lead-ins and pierce points (L)")
                .disabled(model.project.placements.isEmpty || model.editingDrawingID != nil)
            Toggle(isOn: $model.showRapids) { Label("Rapids", systemImage: "arrow.triangle.swap") }
                .help("Show rapid moves")
            Toggle(isOn: $model.showLeads) { Label("Leads", systemImage: "arrow.turn.down.right") }
                .help("Show lead-ins / lead-outs")
            Toggle(isOn: $model.showDimensions) { Label("Dimensions", systemImage: "ruler") }
                .help("Show dimensions of the parts, or of the selected parts (⌥⌘D). Only shown, never saved or cut.")
            Toggle(isOn: $model.showGCode) { Label("G-code", systemImage: "doc.plaintext") }
                .help("Show G-code")
            Button { model.exportGCode() } label: { Label("Post G-code", systemImage: "square.and.arrow.up") }
                .help("Run post processor and save G-code (⌘E)")
            Button { model.sendToMasso() } label: { Label("Send to MASSO", systemImage: "paperplane") }
                .help("Post the job and send it to the MASSO's USB drive through MASSO Link (⌥⌘E)")
        }
    }
}

struct SimulationBar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Button { model.simToggle() } label: { Image(systemName: model.simPlaying ? "pause.fill" : "play.fill") }
                .help("Play / pause simulation (space)")
                .disabled(model.timeline.total <= 0)
            Button { model.simStop() } label: { Image(systemName: "stop.fill") }
                .help("Stop simulation")
                .disabled(!model.simActive)
            Slider(value: Binding(get: { model.simTime },
                                  set: { model.simActive = true; model.simTime = $0 }),
                   in: 0...max(model.timeline.total, 0.001))
            Text("\(timeString(model.simTime)) / \(timeString(model.timeline.total))")
                .monospacedDigit()
                .frame(width: 100, alignment: .trailing)
            Picker("", selection: $model.simSpeed) {
                ForEach([1.0, 2, 5, 10, 25, 50, 100], id: \.self) { Text("\(Int($0))×").tag($0) }
            }
            .labelsHidden()
            .frame(width: 70)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

struct StatusBar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            if let c = model.cursor {
                Text("X \(model.fmtLen(c.x))  Y \(model.fmtLen(c.y))").monospacedDigit()
            }
            Text("\(model.stats.pierces) pierces • \(model.fmtLen(model.stats.cutLength)) \(model.project.units.label) cut • \(timeString(model.stats.seconds))")
            if !model.toolpath.warnings.isEmpty {
                Button {
                    model.tab = .job
                } label: {
                    Label("\(model.toolpath.warnings.count) warning(s)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.borderless)
            }
            Spacer()
            if let m = model.message {
                Text(m).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button { model.message = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
    }
}

struct GCodePanel: View {
    @Bindable var model: AppModel

    var body: some View {
        // After Post G-code, exactly the file that was saved, until the job changes.
        let saved = model.savedGCode
        let text = saved?.text ?? model.gcode
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("G-code").font(.headline)
                    if let saved {
                        HStack(spacing: 4) {
                            Text("Saved as \(saved.url.lastPathComponent)")
                                .lineLimit(1).truncationMode(.middle)
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([saved.url])
                            } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.borderless)
                            .help("Show in Finder")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Save…") { model.exportGCode() }
                Button("Send to MASSO…") { model.sendToMasso() }
            }
            .padding(8)
            Divider()
            GCodeTextView(text: text)
        }
    }
}

struct NestProgressView: View {
    let fraction: Double
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text("Nesting…").font(.callout.weight(.medium))
                ProgressView(value: fraction).frame(width: 180)
            }
            Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(radius: 4, y: 2)
    }
}

struct LeadEditBanner: View {
    let done: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "scope").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Editing lead-ins").font(.callout.weight(.medium))
                Text("Click a contour to start its cut there · drag a pierce point to slide it along its contour · \u{2325}-drag to place it anywhere · right-click for hole/outline side and reset. Applies to every copy of the part.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 420, alignment: .leading)
            Button("Done", action: done)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(radius: 4, y: 2)
    }
}
