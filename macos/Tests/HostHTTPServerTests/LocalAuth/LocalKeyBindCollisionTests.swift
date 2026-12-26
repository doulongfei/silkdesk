import Foundation
import XCTest
@testable import TailRemote

final class LocalKeyBindCollisionTests: XCTestCase {
    private func makeServer(port: UInt16, keyURL: URL) -> HostHTTPServer {
        HostHTTPServer(
            webRoot: keyURL.deletingLastPathComponent(), port: port,
            handler: { _ in try .json(["authorized": true]) },
            createUpload: { _, _, _, _, _, _ in throw CancellationError() },
            downloadLookup: { _ in nil },
            localKeyURL: keyURL
        )
    }

    func testKeyWriteFailureFailsStartupAndWaiters() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let server = makeServer(port: 0, keyURL: file.appendingPathComponent("local.key"))
        let task = Task { try await server.run() }
        do {
            try await server.waitUntilListening()
            XCTFail("A bound socket alone must not count as a successful startup")
            await server.stop()
        } catch {}
        if case .success = await task.result { XCTFail("Unable to persist the local key") }
        let port = await server.listeningPort
        XCTAssertNil(port)
        do {
            try await server.waitUntilListening()
            XCTFail("A late waiter must observe the same startup failure")
        } catch {}
        await server.stop()
    }

    func testFailedBindPreservesRunningServerKey() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let keyURL = root.appendingPathComponent("local.key")
        let first = makeServer(port: 0, keyURL: keyURL)
        let firstTask = Task { try await first.run() }
        do {
            try await first.waitUntilListening()
            let boundPort = await first.listeningPort
            let port = try XCTUnwrap(boundPort)
            let original = try Data(contentsOf: keyURL)
            XCTAssertEqual(String(data: original, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), first.localKey)
            let second = makeServer(port: port, keyURL: keyURL)
            let secondTask = Task { try await second.run() }
            do {
                try await second.waitUntilListening()
                XCTFail("Second listener must fail to bind")
                await second.stop()
            } catch {}
            do {
                try await secondTask.value
                XCTFail("Second server must exit with a bind error")
            } catch {}
            XCTAssertEqual(try Data(contentsOf: keyURL), original)
            await second.stop()
            XCTAssertEqual(try Data(contentsOf: keyURL), original)
            let client = try TCPClient(port: port)
            try client.write("GET /api/status HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(LocalKeyStore.headerName): \(first.localKey)\r\nConnection: close\r\n\r\n")
            XCTAssertEqual(try client.response().status, 200)
            await first.stop()
            try await firstTask.value
            XCTAssertFalse(FileManager.default.fileExists(atPath: keyURL.path))
        } catch {
            await first.stop()
            _ = await firstTask.result
            throw error
        }
    }
}
