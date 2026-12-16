import SwiftUI
import AppKit
import CAMCore

/// Sidebar of the drawing editor: tools, snapping, the selection's commands and clean-up.
struct DrawingEditPanel: View {
    @Bindable var model: AppModel
    @State private var moveX = 10.0
    @State private var moveY = 0.0
    @State private var angle = 90.0
    @State private var factor = 1.0
    @State private var diameter = 10.0
    @State private var gapMax = 0.5
    @State private var tinyMax = 1.0
    @State private var newLayer = ""

    private var units: Units { model.project.units }

    var body: some View {
        Form {
            Section {
                HStack {
                    Label(model.editingDrawing?.name ?? "Drawing", systemImage: "pencil.and.outline")
                        .font(.headline).lineLimit(1)
                    Spacer()
                    Button("Done") { model.endEditing() }
                        .buttonStyle(.borderedProminent)
                        .help("Back to the sheet (Esc with nothing selected, then Done)")
                }
                let gaps = model.sketch.openEnds().count
                let contours = model.editingDrawing?.contours.count ?? 0
                HStack {
                    Text("\(contours) contour\(contours == 1 ? "" : "s")")
                    if gaps > 0 {
                        Text("· \(gaps) open end\(gaps == 1 ? "" : "s")").foregroundStyle(.orange)
                            .help("Ends that don't meet anything are marked with red dots. Use Clean up to join them.")
                    }
                }
                .font(.callout)
                Text("Changes apply to every copy of this part on the sheet. ⌘Z undoes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Tool") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(SketchTool.allCases) { t in
                        let label = VStack(spacing: 3) {
                            Image(systemName: t.symbol).font(.title3)
                            Text(t.title).font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 40)
                        Group {
                            if model.sketchTool == t {
                                Button { model.sketchTool = t } label: { label }.buttonStyle(.borderedProminent)
                            } else {
                                Button { model.sketchTool = t } label: { label }.buttonStyle(.bordered)
                            }
                        }
                        .help("\(t.title) (\(t.key))")
                    }
                }
                Text(model.sketchTool.hint(points: model.sketchPointCount))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.sketchSelection.isEmpty {
                selectionSection
            }

            Section("Clean up") {
                HStack {
                    LengthField(title: "Join gaps up to", mm: $gapMax, units: units)
                    Button(model.sketchSelection.isEmpty ? "Join" : "Join Selected") {
                        afterTyping { model.sketchJoinGaps(maxGap: gapMax) }
                    }
                    .help(model.sketchSelection.isEmpty ? "Join loose ends anywhere in the drawing" : "Join the loose ends of the selected lines")
                }
                HStack {
                    LengthField(title: "Delete pieces under", mm: $tinyMax, units: units)
                    Button("Delete") { afterTyping { model.sketchDeleteTiny(maxSize: tinyMax) } }
                }
                if let note = model.sketchCleanupNote {
                    let failed = note.hasPrefix("Nothing")
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(failed ? .orange : .green)
                        Text(note).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                }
                Text("Join works on the selected lines, or on the whole drawing when nothing is selected. It adds a short line across each gap, and connects a line that stops on a circle, arc or line partway along it by splitting that circle, arc or line there. It works within each layer. Delete removes stray bits (whole contours or chains) smaller than the size given. Lines drawn twice are removed automatically.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Snap to") {
                Toggle("End points", isOn: $model.snapOptions.end)
                Toggle("Mid points", isOn: $model.snapOptions.mid)
                Toggle("Centres", isOn: $model.snapOptions.center)
                Toggle("Intersections", isOn: $model.snapOptions.intersection)
                Toggle("Grid", isOn: Binding(get: { model.snapOptions.grid != nil },
                                             set: { model.snapOptions.grid = $0 ? (units == .mm ? 1 : 25.4 / 16) : nil }))
                if model.snapOptions.grid != nil {
                    LengthField(title: "Grid spacing",
                                mm: Binding(get: { model.snapOptions.grid ?? 1 }, set: { model.snapOptions.grid = Swift.max($0, 0.01) }),
                                units: units)
                }
                Text("Hold Shift while drawing or moving to stay level, upright or at 45°.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("New lines go on layer") {
                Picker("Layer", selection: $model.sketchLayer) {
                    ForEach(layerChoices, id: \.self) { Text($0).tag($0) }
                }
                HStack {
                    TextField("New layer name", text: $newLayer)
                    Button("Use") {
                        let n = newLayer.trimmingCharacters(in: .whitespaces)
                        if !n.isEmpty { model.sketchLayer = n; newLayer = "" }
                    }
                    .disabled(newLayer.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.sketchSelection, initial: true) {
            // show the size of the circle(s) just selected, ready to change
            let sizes = Set(model.selectedCircles.map { ($0.diameter * 1e4).rounded() / 1e4 })
            if sizes.count == 1, let d = sizes.first { diameter = d }
        }
    }

    /// A number field only takes what was typed on Return or when it loses focus, and clicking a button
    /// doesn't take focus – so finish the typing first, then run the button's action and hand the
    /// keyboard back to the drawing.
    private func afterTyping(_ action: @escaping () -> Void) {
        let window = NSApp.keyWindow
        window?.makeFirstResponder(nil)
        DispatchQueue.main.async {
            action()
            SketchNSView.focus(in: window)
        }
    }

    private var layerChoices: [String] {
        var l = model.sketch.layers
        if !l.contains(model.sketchLayer) { l.append(model.sketchLayer) }
        return l
    }

    @ViewBuilder private var selectionSection: some View {
        let n = model.sketchSelection.count
        Section("Selection: \(n) line\(n == 1 ? "" : "s")/arc\(n == 1 ? "" : "s")") {
            let layers = Set(model.sketchSelection.compactMap { model.sketch.items.indices.contains($0) ? model.sketch.items[$0].layer : nil })
            Picker("Layer", selection: Binding(get: { layers.count == 1 ? layers.first! : "" },
                                               set: { model.sketchSetLayer($0) })) {
                if layers.count != 1 { Text("Mixed").tag("") }
                ForEach(layerChoices, id: \.self) { Text($0).tag($0) }
            }
            LengthField(title: "Move X", mm: $moveX, units: units)
            LengthField(title: "Move Y", mm: $moveY, units: units)
            HStack {
                Spacer()
                Button("Move") { afterTyping { model.sketchMove(by: Vec2(moveX, moveY), copy: false) } }
                Button("Copy") { afterTyping { model.sketchMove(by: Vec2(moveX, moveY), copy: true) } }
                    .help("Add a moved copy, keeping the original")
            }
            HStack {
                NumberField(title: "Rotate", value: $angle, suffix: "°", digits: 3)
                Button("Rotate") { afterTyping { model.sketchTransform(.rotation(angle * .pi / 180)) } }
                    .help("Counter-clockwise about the centre of the selection; negative turns clockwise")
            }
            circleRows
            HStack {
                NumberField(title: "Scale", value: $factor, suffix: "×", digits: 4)
                Button("Scale") { afterTyping { if factor > 0 { model.sketchTransform(.scale(factor, factor)) } } }
            }
            HStack {
                Text("Mirror")
                Spacer()
                Button { model.sketchTransform(.scale(-1, 1)) } label: { Label("Left–right", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                Button { model.sketchTransform(.scale(1, -1)) } label: { Label("Up–down", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") }
            }
            HStack {
                Button("Select Whole Contours") {
                    var all = Set<Int>()
                    for i in model.sketchSelection { all.formUnion(model.sketch.connected(to: i)) }
                    model.sketchSelection = all
                }
                Spacer()
                Button(role: .destructive) { model.sketchDelete() } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }
}

extension DrawingEditPanel {
    /// Diameter of the selected circles, shown when the selection includes any.
    @ViewBuilder var circleRows: some View {
        let circles = model.selectedCircles
        if !circles.isEmpty {
            let sizes = Set(circles.map { ($0.diameter * 1e4).rounded() / 1e4 })
            let label = circles.count == 1 ? "1 circle" : "\(circles.count) circles"
            let size = sizes.count == 1 ? "\u{2300}\(SceneRenderer.formatDimension(circles[0].diameter, units: units)) \(units.label)" : "different sizes"
            LabeledContent("Circles", value: "\(label), \(size)")
            HStack {
                LengthField(title: "Diameter", mm: $diameter, units: units)
                Button("Resize") { afterTyping { model.sketchResizeCircles(diameter: diameter) } }
                    .help("Give the selected circles this diameter, each keeping its centre")
                    .disabled(diameter <= 0)
            }
            if sizes.count == 1 {
                HStack {
                    Spacer()
                    Button("Select All \u{2300}\(SceneRenderer.formatDimension(circles[0].diameter, units: units))") { model.sketchSelectCircles(diameter: circles[0].diameter) }
                        .help("Select every circle of this size in the drawing, to resize them together")
                }
            }
        }
    }
}

/// Status line under the editor canvas: cursor position, snap, and what's being typed.
struct SketchStatusBar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            if let c = model.sketchCursor {
                Text("X \(model.fmtLen(c.x))  Y \(model.fmtLen(c.y))").monospacedDigit()
            }
            if model.sketchSnapKind != .none && model.sketchTool != .select && model.sketchTool != .trim {
                Text("snap: \(snapName(model.sketchSnapKind))").foregroundStyle(.orange)
            }
            if !model.sketchInput.isEmpty {
                Text("Typed: \(model.sketchInput)  (Return to use, Esc to clear)")
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
            }
            Spacer()
            if let m = model.message {
                Text(m).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button { model.message = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .frame(height: 24)
    }

    private func snapName(_ k: Sketch.SnapKind) -> String {
        switch k {
        case .end: return "end point"
        case .mid: return "mid point"
        case .center: return "centre"
        case .intersection: return "intersection"
        case .grid: return "grid"
        case .none: return ""
        }
    }
}
