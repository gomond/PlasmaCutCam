import SwiftUI
import CAMCore

struct PartsPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                HStack {
                    Button { model.importDrawingPanel() } label: { Label("Import DXF / SVG…", systemImage: "square.and.arrow.down") }
                    Spacer()
                    Button { model.nest() } label: { Label("Nest", systemImage: "square.grid.3x2") }
                        .disabled(model.project.drawings.isEmpty)
                        .help("Lay out all parts (quantity of each) on the sheet")
                }
                if model.project.drawings.isEmpty {
                    Text("Import a DXF or SVG drawing, or drop files onto the sheet.")
                        .foregroundStyle(.secondary)
                }
            }

            ForEach($model.project.drawings) { $d in
                Section {
                    drawingRow($d)
                } header: {
                    HStack {
                        Image(systemName: "puzzlepiece.extension")
                        Text(d.name).lineLimit(1)
                        Spacer()
                        let n = model.project.placements.filter { $0.drawingID == d.id }.count
                        Text("\(n) placed").foregroundStyle(.secondary).font(.caption)
                    }
                }
            }

            if let sel = selectedPlacementIndex {
                Section("Selected part") {
                    placementEditor(sel)
                }
            }

            Section("Nesting") {
                LengthField(title: "Part spacing", mm: $model.project.nest.spacing, units: model.project.units)
                LengthField(title: "Sheet margin", mm: $model.project.nest.margin, units: model.project.units)
                Toggle("Allow 90° rotation", isOn: $model.project.nest.allowRotation)
            }
        }
        .formStyle(.grouped)
    }

    var selectedPlacementIndex: Int? {
        guard model.selection.count == 1, let id = model.selection.first else { return nil }
        return model.project.placements.firstIndex { $0.id == id }
    }

    @ViewBuilder
    func drawingRow(_ d: Binding<Drawing>) -> some View {
        let dr = d.wrappedValue
        LabeledContent("Size") {
            Text("\(model.fmtLen(dr.bounds.width)) × \(model.fmtLen(dr.bounds.height)) \(model.project.units.label)")
        }
        LabeledContent("Contours") {
            let open = dr.openContourCount
            Text("\(dr.contours.count)" + (open > 0 ? "  (\(open) open)" : ""))
                .foregroundStyle(open > 0 ? .orange : .primary)
        }
        LabeledContent("Layers") {
            Text(dr.layers.joined(separator: ", ")).lineLimit(2).multilineTextAlignment(.trailing)
        }
        Picker("Drawing units", selection: Binding(
            get: { ScaleChoice.from(dr.scale) },
            set: { c in
                if c != .custom { model.breakUndoCoalescing(); d.wrappedValue.setScale(c.factor) }
            })) {
            ForEach(ScaleChoice.allCases) { Text($0.label).tag($0) }
        }
        NumberField(title: "Scale factor", value: Binding(get: { dr.scale }, set: { if $0 > 0 { d.wrappedValue.setScale($0) } }), suffix: "×", digits: 4)
        IntField(title: "Quantity (for nesting)", value: d.quantity, range: 0...10000)
        HStack {
            Button("Add copy") { model.addCopy(of: dr.id) }
            Spacer()
            Button(role: .destructive) { model.removeDrawing(dr.id) } label: { Label("Remove part", systemImage: "trash") }
        }
    }

    @ViewBuilder
    func placementEditor(_ i: Int) -> some View {
        let units = model.project.units
        LengthField(title: "X", mm: $model.project.placements[i].position.x, units: units)
        LengthField(title: "Y", mm: $model.project.placements[i].position.y, units: units)
        NumberField(title: "Rotation", value: $model.project.placements[i].rotation, suffix: "°", digits: 2)
        Toggle("Mirrored", isOn: $model.project.placements[i].mirrored)
        HStack {
            Button { model.rotateSelection(by: 90) } label: { Image(systemName: "rotate.left") }.help("Rotate 90° CCW (R)")
            Button { model.rotateSelection(by: -90) } label: { Image(systemName: "rotate.right") }.help("Rotate 90° CW (⇧R)")
            Button("Duplicate") { model.duplicateSelection() }
            Spacer()
            Button(role: .destructive) { model.deleteSelection() } label: { Image(systemName: "trash") }.help("Delete this copy (⌫)")
        }
        Text("Drag parts on the sheet to move them (⌥ snaps to 1 mm). Arrow keys nudge, R rotates.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

enum ScaleChoice: String, CaseIterable, Identifiable {
    case mm, inch, cm, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .mm: return "As imported"
        case .inch: return "Inches (×25.4)"
        case .cm: return "Centimetres (×10)"
        case .custom: return "Custom"
        }
    }
    var factor: Double {
        switch self {
        case .mm: return 1
        case .inch: return 25.4
        case .cm: return 10
        case .custom: return 1
        }
    }
    static func from(_ s: Double) -> ScaleChoice {
        if abs(s - 1) < 1e-9 { return .mm }
        if abs(s - 25.4) < 1e-9 { return .inch }
        if abs(s - 10) < 1e-9 { return .cm }
        return .custom
    }
}
