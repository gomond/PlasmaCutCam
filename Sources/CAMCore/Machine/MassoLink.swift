import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Client for the local web API of MASSO Link 3 (API 1.0), used to send posted G-code straight to a
// MASSO controller's USB drive. MASSO Link does the networking, the controller's access code and the
// encryption; this only talks to MASSO Link on 127.0.0.1. By MASSO's design the API cannot move a
// machine: a sent file still has to be loaded and started at the machine.
// Reference: docs.masso.com.au, "MASSO Link API" and "MASSO Link API – Endpoints".

/// The contents of MASSO Link's api.json: where its API listens and the token for it.
/// MASSO Link rewrites the file (new port, new token) each time it starts and removes it when it closes.
public struct MassoLinkInfo: Codable, Equatable, Sendable {
    public var port: Int
    public var token: String
    public var api: String?
    public var link: String?
    /// "window" or "headless".
    public var host: String?

    public init(port: Int, token: String, api: String? = nil, link: String? = nil, host: String? = nil) {
        self.port = port; self.token = token; self.api = api; self.link = link; self.host = host
    }

    public var baseURL: URL { URL(string: "http://127.0.0.1:\(port)/v1")! }

    /// Places api.json is looked for, most likely first. `MASSO_LINK_API_JSON` overrides them.
    /// On macOS MASSO Link keeps it in ~/Library/Application Support/MASSO Link/. On Windows and Linux it
    /// is in the folder MASSO Link runs from, which can be anywhere, so the variable is needed there.
    public static func candidateURLs(environment: [String: String] = ProcessInfo.processInfo.environment,
                                     home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        if let p = environment["MASSO_LINK_API_JSON"], !p.isEmpty {
            return [URL(fileURLWithPath: (p as NSString).expandingTildeInPath)]
        }
        return [
            home.appendingPathComponent("Library/Application Support/MASSO Link/api.json"),
            home.appendingPathComponent("MASSO Link/api.json"),
        ]
    }

    public static func decode(_ data: Data) throws -> MassoLinkInfo {
        do { return try JSONDecoder().decode(MassoLinkInfo.self, from: data) }
        catch { throw MassoLinkError.badAPIFile }
    }

    /// Reads api.json, or throws `.notRunning` when there is none (MASSO Link isn't running).
    public static func load(from urls: [URL] = candidateURLs()) throws -> MassoLinkInfo {
        for u in urls {
            if let data = try? Data(contentsOf: u) { return try decode(data) }
        }
        throw MassoLinkError.notRunning
    }
}

public enum MassoLinkError: Error, Equatable, LocalizedError {
    /// No api.json, or nothing answers at its port.
    case notRunning
    case badAPIFile
    /// An error answer from MASSO Link: HTTP status, its fixed error id and its message.
    case api(status: Int, id: String, message: String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning:
            return "MASSO Link isn't running. Start MASSO Link 3 on this computer, then try again."
        case .badAPIFile:
            return "MASSO Link's api.json could not be read. Quit and restart MASSO Link, then try again."
        case let .api(status, id, message):
            if let hint = MassoLinkError.hint(for: id) { return "\(message.isEmpty ? id : message). \(hint)" }
            if status == 401 { return "MASSO Link refused the connection (\(message)). Restart MASSO Link, then try again." }
            return message.isEmpty ? "MASSO Link answered \(status) \(id)" : message
        case let .badResponse(s):
            return "Unexpected answer from MASSO Link: \(s)"
        }
    }

    /// What to do about the errors a send can meet.
    static func hint(for id: String) -> String? {
        switch id {
        case "pin_needed", "pin_required":
            return "Enter the machine's access code in MASSO Link (set on the controller in F1 › Settings › Network)."
        case "machine_offline":
            return "Check that the MASSO is switched on and on the same network as this computer."
        case "no_usb_drive":
            return "Put a USB drive in the controller."
        case "machine_busy":
            return "MASSO Link is already sending or syncing to that machine. Try again when it has finished."
        case "file_type_not_allowed":
            return "MASSO Link only sends G-code files ending in .nc, .tap, .txt, .cnc, .ngc, .gcode or .eia."
        default:
            return nil
        }
    }
}

/// A machine set up in MASSO Link (GET /v1/machines).
public struct MassoMachine: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var ip: String?
    /// connected, connecting, pin_required, no_pin, other_client, offline
    public var connection: String?
    /// sending, syncing, none
    public var busy: String?

    public init(id: String, name: String, ip: String? = nil, connection: String? = nil, busy: String? = nil) {
        self.id = id; self.name = name; self.ip = ip; self.connection = connection; self.busy = busy
    }

    public var isConnected: Bool { connection == "connected" }

    /// The connection in words, for a machine picker.
    public var connectionText: String {
        switch connection {
        case "connected": return "connected"
        case "connecting": return "connecting…"
        case "pin_required": return "wrong access code: enter it in MASSO Link"
        case "no_pin": return "needs its access code: enter it in MASSO Link"
        case "other_client": return "in use by MASSO Link on another computer"
        case "offline": return "not connected"
        case let c?: return c
        case nil: return "unknown"
        }
    }
}

/// A machine's live status (GET /v1/machines/{id}/status). Fields after `busy` only while connected.
public struct MassoStatus: Codable, Equatable, Sendable {
    public struct Job: Codable, Equatable, Sendable {
        public var file: String?
        public var percent: Double?
        public var runTimeSec: Double?
    }
    public struct Alarm: Codable, Equatable, Sendable {
        public var code: Int?
        public var text: String?
    }
    public var id: String
    public var name: String?
    public var connection: String?
    /// running, waiting, alarm, ready, unknown
    public var state: String?
    public var busy: String?
    public var firmware: String?
    public var job: Job?
    public var alarm: Alarm?

    public init(id: String, name: String? = nil, connection: String? = nil, state: String? = nil, busy: String? = nil,
                firmware: String? = nil, job: Job? = nil, alarm: Alarm? = nil) {
        self.id = id; self.name = name; self.connection = connection; self.state = state; self.busy = busy
        self.firmware = firmware; self.job = job; self.alarm = alarm
    }

    /// The machine's state in words.
    public var stateText: String {
        switch state {
        case "running":
            if let f = job?.file { return "cutting \(f)" }
            return "running a job"
        case "waiting": return "waiting for the operator"
        case "alarm": return "in alarm" + (alarm?.text.map { ": \($0)" } ?? "")
        case "ready": return "ready"
        default: return MassoMachine(id: id, name: name ?? "", connection: connection).connectionText
        }
    }
}

/// A file being sent (POST /v1/machines/{id}/files, GET /v1/transfers/{tid}).
public struct MassoTransfer: Codable, Equatable, Sendable {
    public struct Failure: Codable, Equatable, Sendable {
        public var error: String?
        public var message: String?
    }
    public var id: String
    public var machine: String?
    public var file: String?
    public var folder: String?
    /// queued, sending, done, failed, cancelled
    public var state: String
    public var percent: Double?
    public var error: Failure?

    public init(id: String, machine: String? = nil, file: String? = nil, folder: String? = nil, state: String,
                percent: Double? = nil, error: Failure? = nil) {
        self.id = id; self.machine = machine; self.file = file; self.folder = folder; self.state = state
        self.percent = percent; self.error = error
    }

    public var isFinished: Bool { state == "done" || state == "failed" || state == "cancelled" }

    /// Why it failed, with what to do about it.
    public var failureText: String? {
        guard state == "failed" || state == "cancelled" else { return nil }
        if state == "cancelled" { return "Sending was cancelled." }
        let id = error?.error ?? "transfer_error"
        let msg = error?.message ?? "Sending failed"
        if let hint = MassoLinkError.hint(for: id) { return "\(msg). \(hint)" }
        return msg
    }
}

/// How requests reach MASSO Link; replaced in tests.
public protocol MassoLinkTransport: Sendable {
    func perform(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionMassoTransport: MassoLinkTransport {
    /// Errors that mean nothing is listening at the port: a stale api.json, MASSO Link not running.
    static let notRunningCodes: [URLError.Code] = [.cannotConnectToHost, .cannotFindHost]
    public init() {}
    public func perform(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let e as URLError where URLSessionMassoTransport.notRunningCodes.contains(e.code) {
            // a stale api.json from a MASSO Link that didn't close cleanly
            throw MassoLinkError.notRunning
        }
    }
}

public struct MassoLinkClient: Sendable {
    public var info: MassoLinkInfo
    /// Shown in MASSO Link's queue, Activity and log; only this client can cancel its own transfers.
    public var clientName: String
    var transport: MassoLinkTransport

    public init(info: MassoLinkInfo, clientName: String = "PlasmaCutCam",
                transport: MassoLinkTransport = URLSessionMassoTransport()) {
        self.info = info; self.clientName = clientName; self.transport = transport
    }

    /// Reads api.json afresh (the port and token change each time MASSO Link starts).
    public static func connect(clientName: String = "PlasmaCutCam") throws -> MassoLinkClient {
        MassoLinkClient(info: try MassoLinkInfo.load(), clientName: clientName)
    }

    // MARK: Calls

    public func machines() async throws -> [MassoMachine] {
        try await call("GET", "/machines")
    }

    public func status(machine id: String) async throws -> MassoStatus {
        try await call("GET", "/machines/\(Self.escape(id))/status")
    }

    /// Queues a file for the machine's USB drive. `folder` is a folder on the drive, e.g. "/Jobs"; nil or
    /// empty for the top of the drive.
    public func send(file: URL, toMachine id: String, folder: String?) async throws -> MassoTransfer {
        var body: [String: String] = ["path": file.path]
        if let f = Self.normalizedFolder(folder) { body["folder"] = f }
        return try await call("POST", "/machines/\(Self.escape(id))/files", body: body)
    }

    public func transfer(_ id: String) async throws -> MassoTransfer {
        try await call("GET", "/transfers/\(Self.escape(id))")
    }

    public func cancel(transfer id: String) async throws -> MassoTransfer {
        try await call("DELETE", "/transfers/\(Self.escape(id))")
    }

    /// Asks again until the transfer has finished, reporting each answer. Small files are often sent
    /// before the first ask, so only the final state is certain to be seen.
    public func waitUntilFinished(_ transfer: MassoTransfer, pollInterval: Double = 0.5,
                                  progress: (MassoTransfer) -> Void = { _ in }) async throws -> MassoTransfer {
        var t = transfer
        progress(t)
        while !t.isFinished {
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
            t = try await self.transfer(t.id)
            progress(t)
        }
        return t
    }

    /// Finds a machine by its id or its name (any letter case).
    public static func find(_ key: String, in machines: [MassoMachine]) -> MassoMachine? {
        machines.first { $0.id == key }
            ?? machines.first { $0.name.compare(key, options: .caseInsensitive) == .orderedSame }
    }

    /// "Jobs", "/Jobs/" → "/Jobs"; "", "/" → nil (top of the drive).
    public static func normalizedFolder(_ folder: String?) -> String? {
        guard let f = folder?.trimmingCharacters(in: .whitespaces) else { return nil }
        let parts = f.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return parts.isEmpty ? nil : "/" + parts.joined(separator: "/")
    }

    // MARK: Plumbing

    static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }

    func request(_ method: String, _ path: String, body: [String: String]? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: info.baseURL.absoluteString + path)!)
        r.httpMethod = method
        r.timeoutInterval = 15
        r.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization")
        r.setValue(clientName, forHTTPHeaderField: "X-Masso-Client")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        return r
    }

    /// The body of an error answer: {"error":"machine_busy","message":"My Mill is sending or syncing"}
    struct ErrorAnswer: Decodable { var error: String?; var message: String? }

    func call<T: Decodable>(_ method: String, _ path: String, body: [String: String]? = nil) async throws -> T {
        let (data, status) = try await transport.perform(request(method, path, body: body))
        guard (200..<300).contains(status) else {
            let e = try? JSONDecoder().decode(ErrorAnswer.self, from: data)
            throw MassoLinkError.api(status: status, id: e?.error ?? "http_\(status)", message: e?.message ?? "")
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw MassoLinkError.badResponse(String(decoding: data.prefix(200), as: UTF8.self)) }
    }
}
