import AppKit
import Foundation
import XCTest
@testable import TailRemote

@MainActor
final class PlatformTransferTests: XCTestCase {
    private var savedItems: [[NSPasteboard.PasteboardType: Data]] = []

    override func setUp() async throws {
        let pb = NSPasteboard.general
        savedItems = (pb.pasteboardItems ?? []).map { item in
            var map: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    map[type] = data
                }
            }
            return map
        }
    }

    override func tearDown() async throws {
        let pb = NSPasteboard.general
        pb.clearContents()
        if !savedItems.isEmpty {
            let restored = savedItems.map { map -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in map {
                    item.setData(data, forType: type)
                }
                return item
            }
            pb.writeObjects(restored)
        }
        savedItems = []
    }

    func testPollNotifiesWithoutContentForImagePasteboard() throws {
        let transfer = PlatformTransfer()
        var events: [Data] = []
        transfer.onClipboardEvent = { events.append($0) }

        let pb = NSPasteboard.general
        pb.clearContents()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertTrue(pb.setData(png, forType: .png))

        transfer.pollPasteboard()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(BinaryControlFrame.decode(events[0]), .clipboardChange(transfer.revision))
    }

    func testPollNotifiesWithoutContentForHtmlWithImageAndFallbackText() throws {
        let transfer = PlatformTransfer()
        var events: [Data] = []
        transfer.onClipboardEvent = { events.append($0) }

        let pb = NSPasteboard.general
        pb.clearContents()
        let html = #"hello<b>rich</b><img src="data:image/png;base64,iVBORw0KGgo=">"#
        XCTAssertTrue(pb.setString(html, forType: .html))
        XCTAssertTrue(pb.setString("hellorich", forType: .string))

        transfer.pollPasteboard()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(BinaryControlFrame.decode(events[0]), .clipboardChange(transfer.revision))
    }

    func testPollExposesTextOrHTMLOnDemand() throws {
        let transfer = PlatformTransfer()
        var events: [Data] = []
        transfer.onClipboardEvent = { events.append($0) }

        let pb = NSPasteboard.general
        pb.clearContents()
        XCTAssertTrue(pb.setString("<b>hello</b>", forType: .html))
        XCTAssertTrue(pb.setString("hello", forType: .string))

        transfer.pollPasteboard()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(BinaryControlFrame.decode(events[0]), .clipboardChange(transfer.revision))
        XCTAssertEqual(try transfer.snapshot(session: "a", types: ["text"])["text"] as? String, "hello")
        XCTAssertEqual(try transfer.snapshot(session: "a", types: ["text","html"])["html"] as? String, "<b>hello</b>")
    }

    func testSetClipboardContentPreservesHtmlAndTextViaController() async throws {
        let controller = HostController()
        var events: [Data] = []
        controller.transfer.onClipboardEvent = { events.append($0) }

        let html = #"hello<b>rich</b><img src="data:image/png;base64,iVBORw0KGgo=">"#
        let body = try JSONSerialization.data(withJSONObject: ["html": html, "text": "hellorich"])
        let req = HostRequest(
            method: "POST",
            path: "/api/clipboard",
            body: body,
            local: true,
            direct: false,
            directToken: nil,
            clientIP: "127.0.0.1",
            hostHeader: "127.0.0.1"
        )
        let res = await controller.handle(req)
        XCTAssertEqual(res.status, 200)

        let pb = NSPasteboard.general
        XCTAssertEqual(pb.string(forType: .html), html)
        XCTAssertEqual(pb.string(forType: .string), "hellorich")

        // Polling emits no event for the preceding API write.
        controller.transfer.pollPasteboard()
        XCTAssertTrue(events.isEmpty)
    }

    func testFileGrantsIncludeFoldersAndEmptyFilesAndExpire() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("silkdesk-multi-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dirURL = tmp.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let emptyURL = tmp.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        let file1 = tmp.appendingPathComponent("one.txt")
        try Data("alpha".utf8).write(to: file1)
        let file2 = tmp.appendingPathComponent("two.bin")
        try Data("beta123".utf8).write(to: file2)

        let transfer = PlatformTransfer()
        var events: [Data] = []
        transfer.onClipboardEvent = { events.append($0) }

        let pb = NSPasteboard.general
        pb.clearContents()
        XCTAssertTrue(pb.writeObjects([dirURL as NSURL, emptyURL as NSURL, file1 as NSURL, file2 as NSURL]))

        transfer.pollPasteboard()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(BinaryControlFrame.decode(events[0]), .clipboardChange(transfer.revision))
        XCTAssertNil(try transfer.snapshot(session: "a", types: ["text"])["files"])
        let snapshot = try transfer.snapshot(session: "a", types: ["files"])
        let files = try XCTUnwrap(snapshot["files"] as? [[String: Any]])
        XCTAssertEqual(files.compactMap { $0["name"] as? String }, ["subdir.zip", "empty.txt", "one.txt", "two.bin"])
        let token = try XCTUnwrap(files[2]["token"] as? String)
        XCTAssertThrowsError(try transfer.grants.redeem(token, session: "b"))
        let entry = try transfer.grants.redeem(token, session: "a")
        XCTAssertEqual(try entry.open().count, 5)
        XCTAssertThrowsError(try transfer.grants.redeem(token, session: "a"))
        let fresh = try transfer.grants.issue([file1, file2], session: "b", now: 10)
        let short = try XCTUnwrap(fresh[0]["token"] as? String)
        XCTAssertThrowsError(try transfer.grants.redeem(short, session: "b", now: 130))
        transfer.grants.revoke("b")
        let revoked = try XCTUnwrap(fresh[1]["token"] as? String)
        XCTAssertThrowsError(try transfer.grants.redeem(revoked, session: "b", now: 12))
    }

    func testConcurrentFolderDownloadsAreZipStreamsAndRevocable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = ["first", "second"].map { root.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("hello".utf8).write(to: folder.appendingPathComponent("demo.txt"))
        }
        let grants = ClipboardGrants()
        let tickets = try grants.issue(folders, session: "a")
        let first = try XCTUnwrap(tickets[0]["token"] as? String)
        let second = try XCTUnwrap(tickets[1]["token"] as? String)
        async let one = grants.download(first, session: "a")
        async let two = grants.download(second, session: "a")
        let responses = try await [one, two]
        for response in responses {
            let file = try XCTUnwrap(response.file)
            XCTAssertTrue(file.authorized())
            XCTAssertEqual(try file.handle.read(upToCount: 2), Data("PK".utf8))
        }
        grants.revoke("a")
        XCTAssertTrue(responses.allSatisfy { $0.file?.authorized() == false })
    }

    func testPasteTicketIsScopedRevocableAndRejectsReplacedDirectory() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let url = base.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let transfer = PlatformTransfer()
        let grants = transfer.grants
        let token = try grants.issueFolder(url, session: "a", now: 5)
        XCTAssertThrowsError(try grants.upload(ticket: token, session: "b", transfer: transfer, now: 6))
        let scope = try grants.upload(ticket: token, session: "a", transfer: transfer, now: 6)
        XCTAssertEqual(try scope.directory()?.path, url.path)
        _ = try grants.upload(ticket: token, session: "a", transfer: transfer, now: 1000)
        grants.finishUpload(token, now: 1100)
        grants.finishUpload(token, now: 1200)
        XCTAssertThrowsError(try grants.upload(ticket: token, session: "a", transfer: transfer, now: 2100))
        try FileManager.default.moveItem(at: url, to: base.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        XCTAssertThrowsError(try scope.directory())
        let native = try grants.upload(ticket: nil, session: "a", transfer: transfer)
        XCTAssertNil(try native.directory())
        grants.revoke("a")
        XCTAssertFalse(scope.active())
        XCTAssertFalse(native.active())
        XCTAssertThrowsError(try grants.upload(ticket: token, session: "a", transfer: transfer, now: 7))
    }

    func testStagedPasteCannotBeCommittedByAnotherSessionOrLegacyDrop() throws {
        let transfer = PlatformTransfer()
        let a = try transfer.grants.upload(ticket: nil, session: "a", transfer: transfer)
        let b = try transfer.grants.upload(ticket: nil, session: "b", transfer: transfer)
        let owner = try XCTUnwrap(a.stagingID)
        let file = try transfer.createUploadFileWithLease(filename: "example.txt", destination: "clipboard",
            relativePath: "example.txt", transferId: UUID().uuidString, stagingID: owner)
        try file.handle?.close()
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent().deletingLastPathComponent()) }
        XCTAssertEqual(try transfer.resolveClipboardFiles([file.relativePath], stagingID: owner).count, 1)
        XCTAssertThrowsError(try transfer.resolveClipboardFiles([file.relativePath], stagingID: b.stagingID))
        XCTAssertThrowsError(try transfer.resolveClipboardFiles([file.relativePath]))
        transfer.grants.revoke("a")
        XCTAssertThrowsError(try transfer.grants.stagingID(session: "a"))
        let fresh = try transfer.grants.upload(ticket: nil, session: "a", transfer: transfer)
        XCTAssertNotEqual(fresh.stagingID, owner)
    }

    func testCancelledAndCompletedPasteLeaveReplacementsAlone() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let transfer = PlatformTransfer()
        let file = try transfer.createUploadFileWithLease(filename: "one.txt", destination: "folder",
            baseDirectoryOverride: base, stageForPaste: true)
        let handle = try XCTUnwrap(file.handle)
        let original = try PlatformTransfer.UploadIdentity(handle)
        try handle.write(contentsOf: Data("payload".utf8))
        try handle.close()
        let moved = base.appendingPathComponent("one.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: false)
        let sibling = file.url.appendingPathComponent("user.txt")
        try Data("keep".utf8).write(to: sibling)
        original.discard(file.url)
        XCTAssertThrowsError(try original.publish(file.url, name: "two.txt"))
        XCTAssertEqual(try Data(contentsOf: sibling), Data("keep".utf8))
        try Data("preserve".utf8).write(to: base.appendingPathComponent("two.txt"))
        let result = try original.publish(moved, name: "two.txt")
        XCTAssertEqual(result.lastPathComponent, "two (1).txt")
        XCTAssertEqual(try Data(contentsOf: result), Data("payload".utf8))
        XCTAssertEqual(try Data(contentsOf: base.appendingPathComponent("two.txt")), Data("preserve".utf8))
    }

    func testFinderFocusExcludesSearchRenameAndSheets() {
        XCTAssertTrue(DropTargetProbe.acceptsPasteFocus(window: "AXStandardWindow", role: "AXOutline"))
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", nil] {
            XCTAssertFalse(DropTargetProbe.acceptsPasteFocus(window: "AXStandardWindow", role: role))
        }
        XCTAssertFalse(DropTargetProbe.acceptsPasteFocus(window: "AXSheet", role: "AXList"))
    }

    func testPNGAndSessionValidation() async throws {
        let controller = HostController()
        func request(_ method: String, local: Bool = true, data: Data = Data(), query: [String: String] = [:]) -> HostRequest {
            HostRequest(method: method, path: "/api/clipboard/png", body: data, local: local, direct: false,
                        directToken: nil, clientIP: "127.0.0.1", hostHeader: nil, query: query)
        }
        let forbidden = await controller.handle(request("GET", local: false))
        XCTAssertEqual(forbidden.status, 409)
        let invalid = await controller.handle(request("POST", data: Data("not a PNG".utf8)))
        XCTAssertEqual(invalid.status, 415)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let sent = await controller.handle(request("POST", data: data))
        XCTAssertEqual(sent.status, 200)
        let rev = String(controller.transfer.revision)
        let image = await controller.handle(request("GET", query: ["revision": rev]))
        XCTAssertEqual(image.status, 200)
        XCTAssertNotNil(NSBitmapImageRep(data: image.body))
        try controller.transfer.setClipboardText("new text")
        let stale = await controller.handle(request("GET", query: ["revision": rev]))
        XCTAssertEqual(stale.status, 409)
    }

    func testPollAndClipboardTextSkipConcealedAndTransientPasteboard() throws {
        let transfer = PlatformTransfer()
        var events: [Data] = []
        transfer.onClipboardEvent = { events.append($0) }

        let pb = NSPasteboard.general
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] {
            pb.clearContents()
            let item = NSPasteboardItem()
            item.setString("super-secret-password", forType: .string)
            item.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
            XCTAssertTrue(pb.writeObjects([item]))

            transfer.pollPasteboard()
            XCTAssertTrue(events.isEmpty, "expected \(marker) pasteboard to be skipped")
            XCTAssertEqual(transfer.clipboardText(), "")
            XCTAssertEqual(try transfer.snapshot(session: "a", types: ["text","files","image"])["kind"] as? String, "private")
        }

        pb.clearContents()
        XCTAssertTrue(pb.setString("plain-after-secret", forType: .string))
        transfer.pollPasteboard()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(BinaryControlFrame.decode(events[0]), .clipboardChange(transfer.revision))
        XCTAssertEqual(transfer.clipboardText(), "plain-after-secret")

        pb.clearContents()
        let large = String(repeating: "x", count: 70 * 1024)
        XCTAssertTrue(pb.setString(large, forType: .string))
        transfer.pollPasteboard()
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(BinaryControlFrame.decode(events[1]), .clipboardChange(transfer.revision))
    }

    func testSanitizeFilenameStripsBidiControlsAndPreservesUnicode() throws {
        XCTAssertEqual(PlatformTransfer.sanitizeFilename("invoice_\u{202E}gpj.exe"), "invoice_gpj.exe")

        let allBidi = "\u{061C}\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}"
        XCTAssertEqual(PlatformTransfer.sanitizeFilename("a\(allBidi)b.txt"), "ab.txt")
        XCTAssertTrue(PlatformTransfer.sanitizeFilename("\u{202E}").hasPrefix("file-"))

        XCTAssertEqual(PlatformTransfer.sanitizeFilename("测试_ملف.txt"), "测试_ملف.txt")
        XCTAssertEqual(PlatformTransfer.sanitizeFilename("photo_🎉_café.png"), "photo_🎉_café.png")

        XCTAssertEqual(
            PlatformTransfer.parseSafeRelativePath("dir/invoice_\u{202E}gpj.exe", percentDecode: false),
            ["dir", "invoice_gpj.exe"]
        )
        XCTAssertEqual(
            PlatformTransfer.parseSafeRelativePath("dir/测试_ملف.txt", percentDecode: false),
            ["dir", "测试_ملف.txt"]
        )
        XCTAssertNil(PlatformTransfer.parseSafeRelativePath("dir/.\u{202E}.", percentDecode: false))
        XCTAssertNil(PlatformTransfer.parseSafeRelativePath("dir/\u{202E}", percentDecode: false))

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("silkdesk-bidi-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let transfer = PlatformTransfer()
        let r1 = try transfer.createUploadFile(
            filename: "invoice_\u{202E}gpj.exe",
            destination: "downloads",
            baseDirectoryOverride: tmp
        )
        try r1.handle?.close()
        XCTAssertEqual(r1.url.lastPathComponent, "invoice_gpj.exe")

        let r2 = try transfer.createUploadFile(
            filename: "测试_ملف.txt",
            destination: "downloads",
            baseDirectoryOverride: tmp
        )
        try r2.handle?.close()
        XCTAssertEqual(r2.url.lastPathComponent, "测试_ملف.txt")
    }
}
