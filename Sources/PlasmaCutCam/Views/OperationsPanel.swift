import SwiftUI
import CAMCore

struct OperationsPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                ForEach(Array(model.project.operations.enumerated()), id: \.element.id) { idx, op in
                    HStack {
                        Toggle("", isOn: $model.project.operations[idx].enabled).labelsHidden()
                        Image(systemName: icon(op.kind)).frame(width: 18)
                        VStack(alignment: .leading) {
                            Text(op.name)
                            Text(subtitle(op)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if model.selectedOperation == op.id {
                            Button { move(idx, -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(idx == 0)
                            Button { move(idx, 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless)
                                .disabled(idx == model.project.operations.count - 1)
                        }
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 2)
                    .background(model.selectedOperation == op.id ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .onTapGesture { model.selectedOperation = op.id }
                }
                HStack {
                    Menu {
                        ForEach(OperationKind.allCases) { k in
                            Button(k.label) { add(k) }
                        }
                    } label: { Label("Add operation", systemImage: "plus") }
                    .fixedSize()
                    Spacer()
                    if let i = selectedIndex {
                        Button(role: .destructive) {
                            model.breakUndoCoalescing()
                            model.project.operations.remove(at: i)
                            model.selectedOperation = nil
                        } label: { Image(systemName: "trash") }
                    }
                }
            } header: {
                Text("Operations run top to bottom")
            }

            if let i = selectedIndex {
                editor(i)
            } else {
                Text("Select an operation to edit it.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if model.selectedOperation == nil { model.selectedOperation = model.project.operations.first?.id }
        }
    }

    var selectedIndex: Int? { model.project.operations.firstIndex { $0.id == model.selectedOperation } }

    func icon(_ k: OperationKind) -> String {
        switch k {
        case .plasmaCut: return "flame"
        case .mark: return "pencil.tip"
        case .punch: return "smallcircle.filled.circle"
        }
    }

    func subtitle(_ op: CAMCore.Operation) -> String {
        let tool = model.project.tool(op.toolID)?.name ?? "no tool"
        let layers = op.layers.isEmpty ? "all layers" : op.layers.joined(separator: ", ")
        return "\(tool) • \(layers)"
    }

    func move(_ i: Int, _ d: Int) {
        let j = i + d
        guard j >= 0, j < model.project.operations.count else { return }
        model.breakUndoCoalescing()
        model.project.operations.swapAt(i, j)
    }

    func add(_ k: OperationKind) {
        let wantKind: ToolKind = k == .plasmaCut ? .plasma : (k == .mark ? .marker : .punch)
        let tool = model.project.tools.first { $0.kind == wantKind } ?? model.project.tools.first
        var op = CAMCore.Operation(name: k.label, kind: k, toolID: tool?.id)
        // marking / punching usually happens first
        let layers = model.project.allLayers
        if k == .mark, let l = layers.first(where: { $0.lowercased().contains("etch") || $0.lowercased().contains("mark") }) {
            op.layers = [l]
        }
        model.breakUndoCoalescing()
        if k == .plasmaCut { model.project.operations.append(op) } else { model.project.operations.insert(op, at: 0) }
        model.selectedOperation = op.id
    }

    @ViewBuilder
    func editor(_ i: Int) -> some View {
        let units = model.project.units
        let op = model.project.operations[i]
        Section("Operation") {
            TextField("Name", text: $model.project.operations[i].name)
            Picker("Type", selection: $model.project.operations[i].kind) {
                ForEach(OperationKind.allCases) { Text($0.label).tag($0) }
            }
            Picker("Tool", selection: $model.project.operations[i].toolID) {
                Text("None").tag(UUID?.none)
                ForEach(model.project.tools) { t in
                    Text("\(t.number): \(t.name)").tag(UUID?.some(t.id))
                }
            }
            if let t = model.project.tool(op.toolID) {
                Text("Kerf \(model.fmtLen(t.kerf)) \(units.label) • Feed \(model.fmtLen(t.feed)) \(units.feedLabel)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }

        Section("Applies to") {
            layerPicker(i)
            partPicker(i)
        }

        if op.kind == .punch {
            Section("Center punch") {
                LengthField(title: "Holes up to Ø", mm: $model.project.operations[i].punchMaxDiameter, units: units)
                Text("Spots the centre of every hole up to this size (e.g. for drilling later). Combine with a cut operation that runs afterwards if you also want the holes cut.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Section("Path") {
                if op.kind == .plasmaCut {
                    Picker("Cut side", selection: $model.project.operations[i].side) {
                        ForEach(CutSide.allCases) { Text($0.label).tag($0) }
                    }
                    LengthField(title: "Extra allowance", mm: $model.project.operations[i].allowance, units: units)
                }
                Picker("Direction", selection: $model.project.operations[i].direction) {
                    ForEach(CutDirection.allCases) { Text($0.label).tag($0) }
                }
                Picker("Start point", selection: $model.project.operations[i].startPoint) {
                    ForEach(StartPointRule.allCases) { Text($0.label).tag($0) }
                }
            }
            if op.kind == .plasmaCut {
                Section("Lead in / out") {
                    leadEditor("Lead in", $model.project.operations[i].leadIn, units)
                    leadEditor("Lead out", $model.project.operations[i].leadOut, units)
                    LengthField(title: "Overcut", mm: $model.project.operations[i].overcut, units: units)
                }
                Section("Small holes") {
                    LengthField(title: "Holes smaller than Ø", mm: $model.project.operations[i].smallHoleDiameter, units: units)
                    NumberField(title: "Cut at feed", value: $model.project.operations[i].smallHoleFeedPercent, suffix: "%", digits: 0)
                }
            }
        }
    }

    @ViewBuilder
    func leadEditor(_ title: String, _ lead: Binding<LeadSettings>, _ units: Units) -> some View {
        Picker(title, selection: lead.type) {
            Text("None").tag(LeadType.none)
            Text("Line").tag(LeadType.line)
            Text("Arc").tag(LeadType.arc)
        }
        if lead.wrappedValue.type != .none {
            LengthField(title: lead.wrappedValue.type == .arc ? "  Radius" : "  Length", mm: lead.length, units: units)
            NumberField(title: lead.wrappedValue.type == .arc ? "  Sweep" : "  Angle", value: lead.angle, suffix: "°", digits: 0)
        }
    }

    @ViewBuilder
    func layerPicker(_ i: Int) -> some View {
        let all = model.project.allLayers
        let sel = model.project.operations[i].layers
        DisclosureGroup("Layers: \(sel.isEmpty ? "all" : sel.joined(separator: ", "))") {
            Toggle("All layers", isOn: Binding(get: { sel.isEmpty }, set: { if $0 { model.project.operations[i].layers = [] } else { model.project.operations[i].layers = all } }))
            ForEach(all, id: \.self) { l in
                Toggle(l, isOn: Binding(
                    get: { sel.isEmpty || sel.contains(l) },
                    set: { on in
                        var cur = sel.isEmpty ? all : sel
                        if on { if !cur.contains(l) { cur.append(l) } } else { cur.removeAll { $0 == l } }
                        model.project.operations[i].layers = cur.count == all.count ? [] : cur
                    }))
                .padding(.leading, 12)
            }
        }
    }

    @ViewBuilder
    func partPicker(_ i: Int) -> some View {
        let all = model.project.drawings
        let sel = model.project.operations[i].drawingIDs
        DisclosureGroup("Parts: \(sel.isEmpty ? "all" : "\(sel.count) selected")") {
            Toggle("All parts", isOn: Binding(get: { sel.isEmpty }, set: { if $0 { model.project.operations[i].drawingIDs = [] } else { model.project.operations[i].drawingIDs = all.map { $0.id } } }))
            ForEach(all) { d in
                Toggle(d.name, isOn: Binding(
                    get: { sel.isEmpty || sel.contains(d.id) },
                    set: { on in
                        var cur = sel.isEmpty ? all.map { $0.id } : sel
                        if on { if !cur.contains(d.id) { cur.append(d.id) } } else { cur.removeAll { $0 == d.id } }
                        model.project.operations[i].drawingIDs = cur.count == all.count ? [] : cur
                    }))
                .padding(.leading, 12)
            }
        }
    }
}
