import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CAMCore

/// Stands in for MASSO Link: records requests and answers from a script.
final class FakeMassoLink: MassoLinkTransport, @unchecked Sendable {
    struct Seen { var method: String; var path: String; var headers: [String: String]; var body: [String: Any]? }
    private let lock = NSLock()
    private var _seen: [Seen] = []
    var seen: [Seen] { lock.withLock { _seen } }
    /// (method, path) → answers, used in turn; the last one repeats.
    var routes: [String: [(Int, String)]] = [:]

    func on(_ method: String, _ path: String, _ answers: (Int, String)...) { routes["\(method) \(path)"] = answers }

    func perform(_ request: URLRequest) async throws -> (Data, Int) {
        let url = request.url!
        let path = url.path.hasPrefix("/v1") ? String(url.path.dropFirst(3)) : url.path
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let key = "\(request.httpMethod ?? "GET") \(path)"
        let answer: (Int, String) = lock.withLock {
            _seen.append(Seen(method: request.httpMethod ?? "GET", path: path,
                              headers: request.allHTTPHeaderFields ?? [:], body: body))
            var list = routes[key] ?? [(404, #"{"error":"not_found","message":"No such path"}"#)]
            let a = list.count > 1 ? list.removeFirst() : list[0]
            routes[key] = list
            return a
        }
        return (Data(answer.1.utf8), answer.0)
    }
}

final class MassoLinkTests: XCTestCase {
    let info = MassoLinkInfo(port: 51763, token: "9f2c4e8a1b7d3f60c5e2a9d84b1f7c03", api: "1.0", link: "3.00", host: "window")

    func client(_ fake: FakeMassoLink) -> MassoLinkClient {
        MassoLinkClient(info: info, clientName: "PlasmaCutCam/test", transport: fake)
    }

    func testReadsAPIFileAsMassoDocumentsIt() throws {
        let json = """
        {
        "port" : 51763,
        "token" : "9f2c4e8a1b7d3f60c5e2a9d84b1f7c03",
        "pid" : 41822,
        "api" : "1.0",
        "link" : "3.00",
        "host" : "window",
        "started" : "2026-11-23T05:02:11Z"
        }
        """
        let i = try MassoLinkInfo.decode(Data(json.utf8))
        XCTAssertEqual(i, info)
        XCTAssertEqual(i.baseURL.absoluteString, "http://127.0.0.1:51763/v1")
        XCTAssertThrowsError(try MassoLinkInfo.decode(Data("{}".utf8))) { XCTAssertEqual($0 as? MassoLinkError, .badAPIFile) }
    }

    func testNoAPIFileMeansNotRunning() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try MassoLinkInfo.load(from: [dir.appendingPathComponent("api.json")])) {
            XCTAssertEqual($0 as? MassoLinkError, .notRunning)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("api.json")
        try Data(#"{"port":1234,"token":"abc"}"#.utf8).write(to: f)
        XCTAssertEqual(try MassoLinkInfo.load(from: [dir.appendingPathComponent("missing.json"), f]).port, 1234)
    }

    func testAPIFileLocations() {
        let home = URL(fileURLWithPath: "/Users/me")
        let urls = MassoLinkInfo.candidateURLs(environment: [:], home: home)
        XCTAssertEqual(urls.first?.path, "/Users/me/Library/Application Support/MASSO Link/api.json")
        let over = MassoLinkInfo.candidateURLs(environment: ["MASSO_LINK_API_JSON": "/opt/ml/api.json"], home: home)
        XCTAssertEqual(over.map(\.path), ["/opt/ml/api.json"])
    }

    func testListsMachinesWithTokenAndClientName() async throws {
        let fake = FakeMassoLink()
        fake.on("GET", "/machines", (200, """
        [{"id":"3f9a2c4b7d1e5a60","name":"My Mill","ip":"192.168.1.50","connection":"connected","busy":"none","pinSet":true},
         {"id":"b81e07d2c44a9f13","name":"Router 2","ip":"192.168.1.51","connection":"no_pin","busy":"none","pinSet":false}]
        """))
        let ms = try await client(fake).machines()
        XCTAssertEqual(ms.map(\.name), ["My Mill", "Router 2"])
        XCTAssertTrue(ms[0].isConnected)
        XCTAssertFalse(ms[1].isConnected)
        XCTAssertTrue(ms[1].connectionText.contains("access code"))
        let r = fake.seen[0]
        XCTAssertEqual(r.headers["Authorization"], "Bearer 9f2c4e8a1b7d3f60c5e2a9d84b1f7c03")
        XCTAssertEqual(r.headers["X-Masso-Client"], "PlasmaCutCam/test")
    }

    func testSendsFileAndWaitsUntilDone() async throws {
        let fake = FakeMassoLink()
        fake.on("POST", "/machines/3f9a2c4b7d1e5a60/files", (202, """
        {"id":"t3-9C2F","machine":"3f9a2c4b7d1e5a60","client":"PlasmaCutCam/test","path":"/tmp/Plate.nc",
         "file":"Plate.nc","folder":"/Jobs","kind":"file","state":"queued","percent":0,"filesDone":0,"filesTotal":1,
         "size":48211,"queuedAt":"2026-11-23T05:12:40Z","startedAt":null,"doneAt":null,"error":null}
        """))
        fake.on("GET", "/transfers/t3-9C2F",
                (200, #"{"id":"t3-9C2F","state":"sending","percent":40,"error":null}"#),
                (200, #"{"id":"t3-9C2F","state":"done","percent":100,"error":null}"#))
        let c = client(fake)
        let t = try await c.send(file: URL(fileURLWithPath: "/tmp/Plate.nc"), toMachine: "3f9a2c4b7d1e5a60", folder: "Jobs/")
        XCTAssertEqual(t.state, "queued")
        XCTAssertEqual(fake.seen[0].body?["path"] as? String, "/tmp/Plate.nc")
        XCTAssertEqual(fake.seen[0].body?["folder"] as? String, "/Jobs")
        XCTAssertEqual(fake.seen[0].headers["Content-Type"], "application/json")

        var states: [String] = []
        let done = try await c.waitUntilFinished(t, pollInterval: 0.01) { states.append($0.state) }
        XCTAssertEqual(states, ["queued", "sending", "done"])
        XCTAssertEqual(done.state, "done")
        XCTAssertNil(done.failureText)
    }

    func testTopOfDriveSendsNoFolder() async throws {
        let fake = FakeMassoLink()
        fake.on("POST", "/machines/m1/files", (202, #"{"id":"t1","state":"done"}"#))
        _ = try await client(fake).send(file: URL(fileURLWithPath: "/tmp/a.nc"), toMachine: "m1", folder: " / ")
        XCTAssertNil(fake.seen[0].body?["folder"])
    }

    func testFailedTransferExplainsWhatToDo() async throws {
        let fake = FakeMassoLink()
        fake.on("GET", "/transfers/t9", (200, """
        {"id":"t9","state":"failed","error":{"error":"no_usb_drive","message":"No USB drive in the machine","code":7}}
        """))
        let t = try await client(fake).waitUntilFinished(MassoTransfer(id: "t9", state: "queued"), pollInterval: 0.01)
        XCTAssertEqual(t.failureText, "No USB drive in the machine. Put a USB drive in the controller.")
    }

    func testErrorAnswersBecomeReadableErrors() async throws {
        let fake = FakeMassoLink()
        fake.on("POST", "/machines/m1/files", (409, #"{"error":"pin_required","message":"My Mill needs its access code"}"#))
        do {
            _ = try await client(fake).send(file: URL(fileURLWithPath: "/tmp/a.nc"), toMachine: "m1", folder: nil)
            XCTFail("should throw")
        } catch let e as MassoLinkError {
            XCTAssertEqual(e, .api(status: 409, id: "pin_required", message: "My Mill needs its access code"))
            XCTAssertTrue(e.localizedDescription.contains("F1 › Settings › Network"))
        }
        fake.on("GET", "/machines", (401, #"{"error":"unauthorized","message":"Wrong token"}"#))
        do { _ = try await client(fake).machines(); XCTFail("should throw") }
        catch { XCTAssertTrue(error.localizedDescription.contains("Restart MASSO Link")) }
    }

    func testStatusInWords() async throws {
        let fake = FakeMassoLink()
        fake.on("GET", "/machines/m1/status", (200, """
        {"id":"m1","name":"Plasma","ip":"192.168.1.50","connection":"connected","state":"running","busy":"none",
         "serial":7120,"model":"G3","machineType":"mill","firmware":"v5.110","waiting":null,"alarm":null,
         "job":{"file":"Bracket.nc","percent":42,"runTimeSec":372},"partsCounter":12,"lastSeen":"2026-11-23T05:10:12Z"}
        """))
        let s = try await client(fake).status(machine: "m1")
        XCTAssertEqual(s.stateText, "cutting Bracket.nc")
        XCTAssertEqual(MassoStatus(id: "x", connection: "offline").stateText, "not connected")
        XCTAssertEqual(MassoStatus(id: "x", state: "alarm", alarm: .init(code: 3, text: "Z motor alarm")).stateText,
                       "in alarm: Z motor alarm")
    }

    func testFindsMachineByNameOrId() {
        let ms = [MassoMachine(id: "3f9a", name: "My Mill"), MassoMachine(id: "b81e", name: "Plasma")]
        XCTAssertEqual(MassoLinkClient.find("plasma", in: ms)?.id, "b81e")
        XCTAssertEqual(MassoLinkClient.find("3f9a", in: ms)?.name, "My Mill")
        XCTAssertNil(MassoLinkClient.find("Lathe", in: ms))
    }

    func testFolderNames() {
        XCTAssertEqual(MassoLinkClient.normalizedFolder("Jobs"), "/Jobs")
        XCTAssertEqual(MassoLinkClient.normalizedFolder("/Jobs/Plasma/"), "/Jobs/Plasma")
        XCTAssertEqual(MassoLinkClient.normalizedFolder("\\Jobs"), "/Jobs")
        XCTAssertNil(MassoLinkClient.normalizedFolder(""))
        XCTAssertNil(MassoLinkClient.normalizedFolder("/"))
        XCTAssertNil(MassoLinkClient.normalizedFolder(nil))
    }
}
