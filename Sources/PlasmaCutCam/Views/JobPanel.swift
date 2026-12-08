import SwiftUI
import AppKit
import CAMCore

struct JobPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        let u = model.project.units
        Form {
            Section("Job") {
                TextField("Name", text: $model.project.name)
                Picker("Units", selection: $model.project.units) {
                    Text("Millimetres").tag(Units.mm)
                    Text("Inches").tag(Units.inch)
                }
            }
            Section("Sheet / material") {
                TextField("Material", text: $model.project.sheet.material)
                LengthField(title: "Thickness", mm: $model.project.sheet.thickness, units: u)
                LengthField(title: "Width (X)", mm: $model.project.sheet.width, units: u)
                LengthField(title: "Height (Y)", mm: $model.project.sheet.height, units: u)
                HStack {
                    Text("Presets").foregroundStyle(.secondary)
                    Spacer()
                    Button("4×4 ft") { setSheet(1219.2, 1219.2) }
                    Button("4×8 ft") { setSheet(2438.4, 1219.2) }
                    Button("2×1 m") { setSheet(2000, 1000) }
                    Button("3×1.5 m") { setSheet(3000, 1500) }
                }
                .controlSize(.small)
            }
            Section("Machine & post processor") {
                Picker("Post processor", selection: $model.project.machine.postID) {
                    ForEach(model.posts) { Text($0.name).tag($0.id) }
                }
                Text(model.currentPost.notes).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Customise post…") { customise() }
                        .help("Copies this post to a JSON file you can edit, then reveals it in Finder")
                    Button("Reload posts") { model.reloadPosts() }
                    Spacer()
                }
                LengthField(title: "Safe Z (rapid height)", mm: $model.project.machine.safeZ, units: u)
                if !isMasso {
                    LengthField(title: "Plunge feed", mm: $model.project.machine.plungeRate, units: u, feed: true)
                }
                LengthField(title: "Rapid speed (for estimates)", mm: $model.project.machine.rapidRate, units: u, feed: true)
                Toggle("Return to X0 Y0 at end", isOn: $model.project.machine.returnToOrigin)
            }
            Section("Torch height control") {
                LengthField(title: "THC Z feed", mm: $model.project.machine.thcZFeed, units: u, feed: true)
                Toggle("THC off in small holes", isOn: $model.project.machine.thcOffInSmallHoles)
                Text("Small-hole size is set on the cut operation. Arc voltage is set per tool (0 = auto).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if isMasso {
                Section("MASSO plasma (G200)") {
                    LengthField(title: "Touch-off feed (F)", mm: $model.project.machine.probeFeed, units: u, feed: true)
                    Picker("Probe input (O)", selection: $model.project.machine.ohmicProbe) {
                        Text("Touch / float switch (O0)").tag(false)
                        Text("Ohmic (O1)").tag(true)
                    }
                    LengthField(title: "Pause after pierce from (S1)", mm: $model.project.machine.stopAfterPierceThickness, units: u)
                    Text(stopNote).font(.caption).foregroundStyle(.secondary)
                    Text("Pierce height (P), pierce delay (D) and cut height (C) come from the tool. MASSO's M3 does the touch-off, pierce and drop to cut height, so no Z moves are written during cuts. Set the torch touch offset in MASSO's plasma settings.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Section("Touch-off (floating head, G31)") {
                    LengthField(title: "Probe to Z", mm: $model.project.machine.probeDepth, units: u)
                    LengthField(title: "Probe feed", mm: $model.project.machine.probeFeed, units: u, feed: true)
                    LengthField(title: "Switch offset", mm: $model.project.machine.switchOffset, units: u)
                    Text("Used by posts that probe before each pierce (Mach3/Mach4 THC).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Estimate") {
                let s = model.stats
                LabeledContent("Cuts / pierces", value: "\(s.pierces)")
                LabeledContent("Cut length", value: "\(model.fmtLen(s.cutLength)) \(u.label)")
                LabeledContent("Rapid travel", value: "\(model.fmtLen(s.rapidLength)) \(u.label)")
                LabeledContent("Estimated time", value: timeString(s.seconds))
                NumberField(title: "Overhead per pierce", value: $model.project.machine.pierceOverhead, suffix: "s", digits: 1)
            }
            if !model.toolpath.warnings.isEmpty {
                Section("Warnings") {
                    ForEach(Array(model.toolpath.warnings.enumerated()), id: \.offset) { _, w in
                        Label(w, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    var isMasso: Bool { model.project.machine.postID.hasPrefix("masso") }

    var stopNote: String {
        let t = model.project.machine.stopAfterPierceThickness
        if t <= 0 { return "0 = never pause. Otherwise MASSO stops after each pierce (S1) on sheets this thick or thicker so you can clear dross, then continues on Cycle Start." }
        let on = model.project.sheet.thickness >= t - 1e-9
        return on ? "This job will pause after every pierce (S1)." : "This job will not pause after piercing (S0)."
    }

    func setSheet(_ w: Double, _ h: Double) {
        model.breakUndoCoalescing()
        model.project.sheet.width = w
        model.project.sheet.height = h
        model.fitRequest += 1
    }

    func customise() {
        do {
            let url = try PostLibrary.exportForEditing(model.currentPost)
            model.reloadPosts()
            NSWorkspace.shared.activateFileViewerSelecting([url])
            model.message = "Edit \(url.lastPathComponent), then press Reload posts. See README for template variables."
        } catch {
            model.alert("Could not export post", error.localizedDescription)
        }
    }
}

func timeString(_ s: Double) -> String {
    let t = Int(s.rounded())
    if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60) }
    return String(format: "%d:%02d", t / 60, t % 60)
}
