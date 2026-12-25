import XCTest
import Foundation
@testable import TailRemote

final class ResumableTransferTests: XCTestCase {
    let peer = "192.168.5.2"
    let access = DirectAccess(transport: .gateway, address: "192.168.5.1", network: "lan", identity: UUID(), authID: nil)

    func testOnlyExistingFixedTasksSurviveOrdinaryLock() throws {
        let manager = DirectSessionManager()
        let cookie = try XCTUnwrap(manager.create(access: access, peer: peer))
        let id = try XCTUnwrap(manager.authenticated(cookie, access: access, peer: peer)?.authID)
        let owner = try XCTUnwrap(manager.transferAccess(auth: id)?.owner)
        manager.lockLogin(id)
        XCTAssertNil(manager.lease(id))
        XCTAssertEqual(manager.transferAccess(owner: owner)?.suspended, false)
        manager.manage(owner, end: false)
        XCTAssertEqual(manager.transferAccess(owner: owner)?.suspended, true)
        let rotated = try XCTUnwrap(manager.unlock(cookie, access: access, peer: peer, candidate: "ok", fixedVerified: true))
        let next = try XCTUnwrap(manager.authenticated(rotated, access: access, peer: peer)?.authID)
        XCTAssertNotEqual(id, next)
        XCTAssertNil(manager.transferAccess(auth: id))
        XCTAssertEqual(manager.transferAccess(auth: next)?.owner, owner)
        manager.manage(owner, end: true)
        XCTAssertNil(manager.transferAccess(owner: owner))
        let invite = try XCTUnwrap(manager.create(access: access, peer: peer, invitation: true))
        let guest = try XCTUnwrap(manager.authenticated(invite, access: access, peer: peer)?.authID)
        manager.lockLogin(guest)
        XCTAssertNil(manager.transferAccess(auth: guest))
    }

    func testLockedRouteSet() {
        for cmd in ["create", "manifest", "seal", "deliver", "resume", "chunk/../create"] {
            XCTAssertFalse(TransferAPI.whileLocked("POST", TransferAPI.prefix + cmd))
        }
        XCTAssertFalse(TransferAPI.whileLocked("POST", "/api/clipboard/upload"))
        XCTAssertTrue(TransferAPI.whileLocked("POST", TransferAPI.prefix + "chunk"))
        XCTAssertTrue(TransferAPI.whileLocked("GET", TransferAPI.prefix + "range"))
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testUnverifiedBlockNeverCommittedAndDuplicateNameIsExclusive() throws {
        let dir = try TransferDirectory(scratch())
        let bytes = Data("SilkDesk".utf8)
        let digest = TransferAPI.hash(bytes)
        let item = TransferManifestItem(path: "a.txt", directory: false, size: bytes.count)
        let slot = TransferSlot(item: item, parent: dir, root: dir, name: "a.txt")
        XCTAssertThrowsError(try slot.apply(bytes: bytes, digest: "bad", expected: "", allowed: { true }))
        let ready = try slot.apply(bytes: bytes, digest: digest, expected: TransferAPI.hash(Data(digest.utf8)), allowed: { true })
        XCTAssertEqual(ready.offset, bytes.count)
        XCTAssertThrowsError(try ready.apply(bytes: nil, digest: "", expected: ready.chain, allowed: { false }))
        try Data([1]).write(to: dir.url.appendingPathComponent("a.txt"))
        let done = try ready.apply(bytes: nil, digest: "", expected: ready.chain, allowed: { true })
        XCTAssertEqual(done.receipt, "a (1).txt")
        XCTAssertEqual(try Data(contentsOf: dir.url.appendingPathComponent("a (1).txt")), bytes)
        XCTAssertEqual(try Data(contentsOf: dir.url.appendingPathComponent("a.txt")), Data([1]))
    }

    func testReplacementCannotBeWrittenOrRemoved() throws {
        let dir = try TransferDirectory(scratch())
        let item = TransferManifestItem(path: "a", directory: false, size: 1)
        let slot = TransferSlot(item: item, parent: dir, root: dir, name: "a")
        let bytes = Data([1]), digest = TransferAPI.hash(bytes)
        let ready = try slot.apply(bytes: bytes, digest: digest, expected: TransferAPI.hash(Data(digest.utf8)), allowed: { true })
        let part = try XCTUnwrap(ready.part)
        let file = dir.url.appendingPathComponent(part.name)
        try FileManager.default.moveItem(at: file, to: dir.url.appendingPathComponent("old"))
        try Data([42]).write(to: file)
        XCTAssertThrowsError(try ready.apply(bytes: nil, digest: "", expected: ready.chain, allowed: { true }))
        part.discard()
        XCTAssertEqual(try Data(contentsOf: file), Data([42]))
    }

    func testRangePinsSourceAndDetectsModification() throws {
        let path = try scratch().appendingPathComponent("data")
        try Data([1,2,3]).write(to: path)
        let source = try TransferSource(HTTPFileBody(url: path))
        XCTAssertEqual(try source.read(from: 1, through: 2), Data([2,3]))
        XCTAssertThrowsError(try source.read(from: 1, through: 3))
        let handle = try FileHandle(forWritingTo: path)
        try handle.truncate(atOffset: 1)
        try handle.close()
        XCTAssertThrowsError(try source.read(from: 0, through: 0))
    }

    @MainActor
    func testBatchSealResumeAndLostReceipt() async throws {
        let host = HostController()
        let id = UUID(), key = String(repeating: "a", count: 64)
        let dir = try scratch()
        let path = try XCTUnwrap(host.transfer.registerProbedFolder(dir.path))
        func call(_ op: String, _ body: Data = Data(), item: Int? = nil, headers: [String:String] = [:]) async -> HostResponse {
            var query = ["task": id.uuidString, "start": "0"]
            if let item { query["item"] = String(item) }
            var req = HostRequest(method: op == "status" ? "GET" : "POST", path: TransferAPI.prefix + op, body: body,
                                  local: true, direct: false, directToken: nil, clientIP: nil, hostHeader: nil, query: query)
            req.transferHeaders = headers
            if req.transferHeaders["x-transfer-key"] == nil { req.transferHeaders["x-transfer-key"] = key }
            return await host.handle(req)
        }
        let spec = try JSONSerialization.data(withJSONObject: ["destination":"folder","path":path,"total":3,"count":2])
        let items = [TransferManifestItem(path:"目录/a", directory:false, size:3),
                     TransferManifestItem(path:"目录/empty", directory:true, size:0)]
        let create = await call("create", spec)
        XCTAssertEqual(create.status, 200)
        let denied = await call("status", headers:["x-transfer-key":String(repeating:"b",count:64)])
        XCTAssertEqual(denied.status, 403)
        for _ in 0..<2 {
            let page = await call("manifest", try JSONEncoder().encode(items))
            XCTAssertEqual(page.status, 200)
        }
        let sealed = await call("seal")
        XCTAssertEqual(sealed.status, 200)
        let data = Data([1,2,3]), digest = TransferAPI.hash(data)
        let headers = ["x-transfer-offset":"0", "x-transfer-sha256":digest,
                       "x-transfer-chain":TransferAPI.hash(Data(digest.utf8))]
        let first = await call("chunk", data, item:0, headers:headers)
        XCTAssertEqual(first.status, 200)
        let replay = await call("chunk", data, item:0, headers:headers)
        XCTAssertEqual(replay.status, 409)
        _ = await call("pause")
        let blocked = await call("complete", item:1, headers:["x-transfer-offset":"0"])
        XCTAssertEqual(blocked.status, 409)
        _ = await call("resume")
        for _ in 0..<2 {
            var finish = headers
            finish["x-transfer-offset"] = "3"
            let receipt = await call("complete", item:0, headers:finish)
            XCTAssertEqual(receipt.status, 200)
        }
        let empty = await call("complete", item:1, headers:["x-transfer-offset":"0"])
        XCTAssertEqual(empty.status, 200)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("目录/a")), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("目录").path).count, 2)
        host.transfers.prune(now: .now.advanced(by: .seconds(1801)))
        let expired = await call("status")
        XCTAssertEqual(expired.status, 410)
    }
}

extension HostHTTPServerTests {
    // Real loopback HTTP, not a direct call to the route. Exercise the
    // streaming body limit, connection reset, response length and byte ranges.
    func testResumableUploadAndDownloadOverHTTP() async throws {
        let host = await MainActor.run { HostController() }
        let base = uploads!.resolvingSymlinksInPath()
        let grant = try await MainActor.run { try host.transfer.grants.issueFolder(base, session: "local") }
        let instance = HostHTTPServer(webRoot: root, port: 0, handler: { await host.handle($0) },
            createUpload: { _, _, _, _, _, _ in throw TransferAPI.invalid }, downloadLookup: { _ in nil })
        let running = Task { try await instance.run() }
        defer { running.cancel(); Task { await instance.stop() } }
        try await instance.waitUntilListening()
        let bound = await instance.listeningPort
        let port = try XCTUnwrap(bound)
        let authority = "127.0.0.1:\(port)"
        let key = String(repeating: "f", count: 64)
        let headers = ["Origin":"http://" + authority, "X-Transfer-Key":key, LocalKeyStore.headerName:instance.localKey]
        var id = UUID().uuidString
        func call(_ op: String, _ body: Data = Data(), fields: [String:String] = [:]) throws -> WireResponse {
            let url = TransferAPI.prefix + op + "?task=" + id + "&start=0" + (["chunk","complete","status"].contains(op) ? "&item=0" : "")
            return try request(url, method: ["range","status"].contains(op) ? "GET" : "POST",
                headers: headers.merging(fields, uniquingKeysWith: { _, b in b }), body: body, on: port)
        }
        let bytes = payload(TransferAPI.block + 40000)
        let create = try JSONSerialization.data(withJSONObject: ["destination":"folder","count":1,"total":bytes.count,"ticket":grant])
        XCTAssertEqual(try call("create", create, fields:["Origin":"https://invalid.example"]).status, 403)
        XCTAssertEqual(try call("create", create).status, 200)
        let items = [TransferManifestItem(path:"sample.bin", directory:false, size:bytes.count)]
        XCTAssertEqual(try call("manifest", JSONEncoder().encode(items)).status, 200)
        XCTAssertEqual(try call("seal").status, 200)
        var chain = ""
        for offset in [0, TransferAPI.block] {
            let data = bytes.subdata(in: offset..<min(offset + TransferAPI.block, bytes.count))
            let sha = digest(data)
            chain = digest(Data((chain + sha).utf8))
            let fields = ["X-Transfer-Offset":String(offset), "X-Transfer-SHA256":sha, "X-Transfer-Chain":chain]
            if offset > 0 {
                let client = try TCPClient(port:port)
                let lines = headers.merging(fields, uniquingKeysWith: { _, b in b }).map { "\($0.key): \($0.value)\r\n" }.joined()
                try client.write("POST \(TransferAPI.prefix)chunk?task=\(id)&item=0 HTTP/1.1\r\nHost: \(authority)\r\n\(lines)Content-Length: \(data.count)\r\n\r\n")
                try client.write(Data(data.prefix(1000)))
                client.close(reset:true)
                try await Task.sleep(for:.milliseconds(200))
                XCTAssertEqual(try call("status").json["offset"] as? Int, offset)
                XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("sample.bin").path))
            }
            let reply = try call("chunk", data, fields:fields)
            XCTAssertEqual(reply.status, 200)
            XCTAssertEqual(reply.json["offset"] as? Int, offset + data.count)
        }
        let end = ["X-Transfer-Offset":String(bytes.count), "X-Transfer-Chain":chain]
        XCTAssertEqual(try call("complete", fields:end).status, 200)
        XCTAssertEqual(try call("complete", fields:end).status, 200)
        XCTAssertEqual(try call("finish").status, 200)
        let url = base.appendingPathComponent("sample.bin")
        XCTAssertEqual(try digest(Data(contentsOf:url)), digest(bytes))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:base.path), ["sample.bin"])
        let token = try await MainActor.run {
            try XCTUnwrap(host.transfer.grants.issue([url], session:"local").first?["token"] as? String)
        }
        id = UUID().uuidString
        let info = try call("create", JSONSerialization.data(withJSONObject: ["destination":"download","count":1,"total":0,"token":token]))
        let etag = try XCTUnwrap(info.json["tag"] as? String)
        XCTAssertEqual(try call("range", fields:["Range":"bytes=0-3","If-Range":"other"]).status, 412)
        XCTAssertEqual(try call("range", fields:["Range":"bytes=45-9","If-Range":etag]).status, 416)
        var received = Data()
        for offset in [0, TransferAPI.block] {
            let end = min(offset + TransferAPI.block, bytes.count) - 1
            let response = try call("range", fields:["Range":"bytes=\(offset)-\(end)","If-Range":etag])
            XCTAssertEqual(response.status, 206)
            XCTAssertEqual(response.headers["content-range"], "bytes \(offset)-\(end)/\(bytes.count)")
            XCTAssertEqual(response.headers["x-transfer-sha256"], digest(response.body))
            received.append(response.body)
        }
        XCTAssertEqual(digest(received), digest(bytes))
        XCTAssertEqual(try call("finish").status, 200)
    }
}

extension ResumableTransferTests {
    @MainActor
    func testRevokedDragCannotReleaseAtTarget() async {
        let geometry = NativeFileDrag.computeDragGeometry(normX:0.5, normY:0.5,
            displayBounds:CGRect(x:0, y:0, width:1000, height:800), primaryDisplayHeight:800, steps:3)
        var permitted = true, cancelled = false
        var up: CGPoint?
        let outcome = await NativeFileDrag.runEventSequence(geometry:geometry, postMouseEvent: { type, point, _ in
            if type == .leftMouseUp { up = point }
            return true
        }, postCancelKey:{ cancelled = true }, waitForSessionStart:{ permitted = false; return true },
            waitForSessionEnd:{ .copy }, stepDelayMs:0, settleBeforeDownMs:0, hoverBeforeUpMs:0, authorized:{ permitted })
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(cancelled)
        XCTAssertEqual(up, geometry.startCG)
    }

    func testRollbackVerifiesBytesBeforeRefreshingFileStamp() throws {
        let dir = try TransferDirectory(scratch())
        let url = dir.url.appendingPathComponent("partial")
        let prefix = Data("prefix".utf8)
        try Data("prefix-tail".utf8).write(to:url)
        let handle = try FileHandle(forUpdating:url)
        defer { try? handle.close() }
        let item = TransferManifestItem(path:"a", directory:false, size:10)
        var slot = TransferSlot(item:item, parent:dir, root:dir, name:"a")
        slot.offset = prefix.count
        slot.chain = digest(Data(digest(prefix).utf8))
        let renewed = try slot.rollback(handle)
        XCTAssertEqual(renewed.size, prefix.count)
        try handle.seek(toOffset:0)
        try handle.write(contentsOf:Data([0]))
        XCTAssertThrowsError(try slot.rollback(handle))
    }
}
