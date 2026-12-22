import SwiftUI
import CAMCore

/// Talks to MASSO Link 3 for the Send to MASSO sheet.
@MainActor @Observable
final class MassoSender {
    enum Phase: Equatable {
        case loading
        case ready
        /// MASSO Link can't be reached, or has no machines.
        case problem(String)
        case sending(Double?)
        case sent(String)
        case failed(String)
    }

    var phase: Phase = .loading
    var machines: [MassoMachine] = []
    var status: MassoStatus?
    var machineID: String = UserDefaults.standard.string(forKey: "massoMachineID") ?? "" {
        didSet {
            UserDefaults.standard.set(machineID, forKey: "massoMachineID")
            if machineID != oldValue { Task { await refreshStatus() } }
        }
    }
    var folder: String = UserDefaults.standard.string(forKey: "massoFolder") ?? "" {
        didSet { UserDefaults.standard.set(folder, forKey: "massoFolder") }
    }
    private var client: MassoLinkClient?
    private var transferID: String?
    private var cancelled = false

    var machine: MassoMachine? { machines.first { $0.id == machineID } }

    var isBusy: Bool {
        if case .sending = phase { return true }
        return phase == .loading
    }

    static var clientName: String {
        "PlasmaCutCam/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
    }

    /// Reads api.json again (MASSO Link gets a new port and token each time it starts) and lists the machines.
    func refresh() async {
        phase = .loading
        do {
            let c = try MassoLinkClient.connect(clientName: Self.clientName)
            client = c
            machines = try await c.machines()
            guard !machines.isEmpty else {
                phase = .problem("MASSO Link has no machines yet. Add your MASSO in MASSO Link (Add a machine), then press Refresh.")
                return
            }
            if machine == nil {
                machineID = (machines.first { $0.isConnected } ?? machines[0]).id
            }
            phase = .ready
            await refreshStatus()
        } catch {
            machines = []
            phase = .problem(error.localizedDescription)
        }
    }

    func refreshStatus() async {
        guard let client, !machineID.isEmpty else { status = nil; return }
        status = try? await client.status(machine: machineID)
    }

    /// Why sending this file now isn't allowed, if it isn't.
    func blockReason(fileName: String) -> String? {
        guard let m = machine else { return "Choose a machine." }
        guard m.isConnected else { return "\(m.name) is \(m.connectionText)." }
        if let s = status, let loaded = s.job?.file, s.state == "running" || s.state == "waiting",
           (loaded as NSString).lastPathComponent.caseInsensitiveCompare(fileName) == .orderedSame {
            return "\(m.name) is running \(loaded). Give this file another name so the job that's running isn't replaced."
        }
        return nil
    }

    func send(_ file: URL) async {
        guard let client, let m = machine else { return }
        cancelled = false
        phase = .sending(nil)
        do {
            var done = try await client.send(file: file, toMachine: m.id, folder: folder)
            transferID = done.id
            while !done.isFinished {
                phase = .sending(done.percent)
                try await Task.sleep(nanoseconds: 400_000_000)
                done = try await client.transfer(done.id)
            }
            transferID = nil
            if let why = done.failureText {
                phase = .failed(why)
            } else {
                let place = MassoLinkClient.normalizedFolder(folder).map { "the \($0) folder" } ?? "the top folder"
                phase = .sent("\(file.lastPathComponent) is on \(m.name)'s USB drive, in \(place). Load it and start it at the machine.")
            }
        } catch {
            transferID = nil
            phase = cancelled ? .failed("Sending was cancelled.") : .failed(error.localizedDescription)
        }
        await refreshStatus()
    }

    func cancel() async {
        cancelled = true
        guard let client, let id = transferID else { return }
        _ = try? await client.cancel(transfer: id)
    }
}

/// File ▸ Send to MASSO…: posts the job and sends it to a MASSO's USB drive through MASSO Link 3.
struct MassoSendView: View {
    @Bindable var model: AppModel
    @State private var sender = MassoSender()
    @State private var fileName = ""
    @Environment(\.dismiss) private var dismiss

    private var isMassoPost: Bool {
        model.currentPost.id.lowercased().hasPrefix("masso") || model.currentPost.name.localizedCaseInsensitiveContains("masso")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Send to MASSO").font(.title2.bold())
            Text("Posts this job and sends the G-code to the MASSO's USB drive through MASSO Link. Nothing moves: load and start the file at the machine.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            switch sender.phase {
            case .loading where sender.machines.isEmpty:
                HStack { ProgressView().controlSize(.small); Text("Looking for MASSO Link…") }
            case .problem(let why):
                notice(why, symbol: "exclamationmark.triangle.fill", color: .orange)
            default:
                form
            }

            if !isMassoPost {
                notice("The post processor is \(model.currentPost.name), not MASSO. Choose the MASSO post in the Job tab unless you meant this.",
                       symbol: "exclamationmark.triangle.fill", color: .orange)
            }

            switch sender.phase {
            case .sending(let p):
                ProgressView(value: (p ?? 0) / 100) { Text("Sending…") }
            case .sent(let s):
                notice(s, symbol: "checkmark.circle.fill", color: .green)
            case .failed(let s):
                notice(s, symbol: "xmark.octagon.fill", color: .red)
            default:
                EmptyView()
            }

            HStack {
                Button("Help") { NotificationCenter.default.post(name: .pccShowHelp, object: "masso-and-gcode.html") }
                Button("Refresh") { Task { await sender.refresh() } }.disabled(sender.isBusy)
                Spacer()
                if case .sending = sender.phase {
                    Button("Cancel Sending") { Task { await sender.cancel() } }
                } else {
                    Button(isFinished ? "Done" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Send") { send() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSend)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            if fileName.isEmpty { fileName = model.massoFileName }
            await sender.refresh()
        }
    }

    private var isFinished: Bool {
        if case .sent = sender.phase { return true }
        return false
    }

    private var trimmedName: String { fileName.trimmingCharacters(in: .whitespaces) }

    private var canSend: Bool {
        guard !trimmedName.isEmpty, !sender.isBusy, sender.blockReason(fileName: sendName) == nil else { return false }
        if case .problem = sender.phase { return false }
        return true
    }

    /// The file name with the post's extension added if it was left off.
    private var sendName: String {
        model.currentPost.outputURL(for: URL(fileURLWithPath: trimmedName)).lastPathComponent
    }

    private var form: some View {
        Form {
            Picker("Machine", selection: $sender.machineID) {
                ForEach(sender.machines) { m in
                    Text(m.isConnected ? m.name : "\(m.name) (\(m.connectionText))").tag(m.id)
                }
            }
            if let s = sender.status {
                LabeledContent("Status", value: s.stateText)
            }
            TextField("USB folder", text: $sender.folder, prompt: Text("top of the drive"))
            TextField("File name", text: $fileName)
            if let why = sender.blockReason(fileName: sendName) {
                Text(why).font(.callout).foregroundStyle(.orange)
            } else if sender.status?.state == "running" {
                Text("The machine is cutting. MASSO Link sends more slowly while it cuts, so the cut isn't disturbed.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .disabled(sender.isBusy)
    }

    private func notice(_ text: String, symbol: String, color: Color) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }

    private func send() {
        let url: URL
        do { url = try model.writeGCodeForMasso(named: sendName) }
        catch { sender.phase = .failed("Could not write the G-code: \(error.localizedDescription)"); return }
        model.message = "G-code posted for MASSO: \(url.lastPathComponent) (\(model.toolpath.cuts.count) cuts)."
        Task { await sender.send(url) }
    }
}
