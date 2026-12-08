import SwiftUI
import CAMCore

struct ToolsPanel: View {
    @Bindable var model: AppModel
    @State private var savedNote: String?

    var body: some View {
        Form {
            Section {
                ForEach(model.project.tools) { t in
                    HStack {
                        Image(systemName: t.kind == .plasma ? "flame" : (t.kind == .marker ? "pencil.tip" : "smallcircle.filled.circle"))
                            .frame(width: 18)
                        VStack(alignment: .leading) {
                            Text("\(t.number): \(t.name)")
                            Text("kerf \(model.fmtLen(t.kerf)) • \(model.fmtLen(t.feed)) \(model.project.units.feedLabel)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 2)
                    .background(model.selectedTool == t.id ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .onTapGesture { model.selectedTool = t.id }
                }
                HStack {
                    Button { addTool() } label: { Label("New", systemImage: "plus") }
                    Button { duplicate() } label: { Label("Duplicate", systemImage: "plus.square.on.square") }.disabled(selectedIndex == nil)
                    Spacer()
                    Button(role: .destructive) { deleteTool() } label: { Image(systemName: "trash") }.disabled(selectedIndex == nil)
                }
            } header: { Text("Tool library (cut chart)") }

            if let i = selectedIndex { editor(i) }

            Section {
                Button("Save as default library for new jobs") {
                    do {
                        try ToolLibrary.save(model.project.tools)
                        savedNote = "Saved \(model.project.tools.count) tools."
                    } catch { savedNote = error.localizedDescription }
                }
                if let savedNote { Text(savedNote).font(.caption).foregroundStyle(.secondary) }
                Text("Default values are examples only – always use your torch manufacturer's cut chart for amps, speed, heights and pierce delay.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { if model.selectedTool == nil { model.selectedTool = model.project.tools.first?.id } }
    }

    var selectedIndex: Int? { model.project.tools.firstIndex { $0.id == model.selectedTool } }

    func addTool() {
        let n = (model.project.tools.map { $0.number }.max() ?? 0) + 1
        let t = Tool(name: "New tool", number: n)
        model.breakUndoCoalescing()
        model.project.tools.append(t)
        model.selectedTool = t.id
    }

    func duplicate() {
        guard let i = selectedIndex else { return }
        var t = model.project.tools[i]
        t.id = UUID()
        t.name += " copy"
        t.number = (model.project.tools.map { $0.number }.max() ?? 0) + 1
        model.breakUndoCoalescing()
        model.project.tools.append(t)
        model.selectedTool = t.id
    }

    func deleteTool() {
        guard let i = selectedIndex else { return }
        let id = model.project.tools[i].id
        model.breakUndoCoalescing()
        model.project.tools.remove(at: i)
        for k in model.project.operations.indices where model.project.operations[k].toolID == id {
            model.project.operations[k].toolID = nil
        }
        model.selectedTool = model.project.tools.first?.id
    }

    @ViewBuilder
    func editor(_ i: Int) -> some View {
        let u = model.project.units
        Section("Tool") {
            TextField("Name", text: $model.project.tools[i].name)
            Picker("Type", selection: $model.project.tools[i].kind) {
                ForEach(ToolKind.allCases) { Text($0.label).tag($0) }
            }
            IntField(title: "Tool number", value: $model.project.tools[i].number, range: 0...999)
            LengthField(title: "Kerf width", mm: $model.project.tools[i].kerf, units: u)
            LengthField(title: "Feed rate", mm: $model.project.tools[i].feed, units: u, feed: true)
        }
        Section("Heights & pierce") {
            LengthField(title: "Pierce height", mm: $model.project.tools[i].pierceHeight, units: u)
            NumberField(title: "Pierce delay", value: $model.project.tools[i].pierceDelay, suffix: "s", digits: 2)
            LengthField(title: "Cut height", mm: $model.project.tools[i].cutHeight, units: u)
            Toggle("Torch height control", isOn: $model.project.tools[i].thc)
            if model.project.tools[i].thc {
                NumberField(title: "Arc voltage (0 = auto)", value: $model.project.tools[i].arcVoltage, suffix: "V", digits: 1)
            }
        }
        Section("Notes (for your reference)") {
            NumberField(title: "Amps", value: $model.project.tools[i].amps, suffix: "A", digits: 0)
            NumberField(title: "Air pressure", value: $model.project.tools[i].pressure, suffix: "bar", digits: 1)
            TextField("Notes", text: $model.project.tools[i].notes, axis: .vertical)
        }
    }
}
