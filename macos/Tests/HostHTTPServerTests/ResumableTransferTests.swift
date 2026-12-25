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
