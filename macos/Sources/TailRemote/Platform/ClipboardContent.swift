import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

// Only the five-byte revision notice goes over the shared control channel.
// The HTTP request authorizes one viewer before reading the current pasteboard.
extension PlatformTransfer {
    func snapshot(session: String, types: Set<String>) throws -> [String: Any] {
        let pb = pasteboard
        let start = revision
        func result(_ kind: String, _ data: [String: Any] = [:]) throws -> [String: Any] {
            guard revision == start else { throw ClipboardContent.changed }
            return data.merging(["kind": kind, "revision": start]) { _, value in value }
        }
        guard !isConcealedPasteboard(pb) else { return try result("private") }
        let formats = pb.types ?? []
        if formats.contains(.fileURL) {
            guard types.contains("files") else { return try result("native") }
            let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !urls.isEmpty else { return try result("native") }
            return try result("files", ["files": try grants.issue(urls, session: session)])
        }
        if formats.contains(.png) || formats.contains(.tiff) ||
            formats.contains(where: { UTType($0.rawValue)?.conforms(to: .image) == true }) {
            return try result(types.contains("image") ? "image" : "native")
        }
        let plain = types.contains("text") ? clipboardText() : ""
        if types.contains("html"), let html = pb.string(forType: .html), !html.isEmpty,
           html.utf8.count + plain.utf8.count <= Self.maxClipboardTextBytes {
            return try result("html", ["html": html, "text": plain])
        }
        if !plain.isEmpty { return try result("text", ["text": plain]) }
        return try result(formats.isEmpty ? "empty" : "native")
    }

    func imageSource() throws -> Data {
        let pb = pasteboard
        guard !isConcealedPasteboard(pb), !(pb.types ?? []).contains(.fileURL) else {
            throw ClipboardContent.changed
        }
        let types = [NSPasteboard.PasteboardType.png, .tiff] + (pb.types ?? []).filter {
            UTType($0.rawValue)?.conforms(to: .image) == true
        }
        for type in types {
            if let data = pb.data(forType: type), !data.isEmpty { return data }
        }
        throw ClipboardContent.changed
    }
}

enum ClipboardContent {
    static let maxBytes = 20 * 1024 * 1024
    static var changed: PlatformError { PlatformError("Clipboard changed.", status: 409) }
    static var tooLarge: PlatformError { PlatformError("Clipboard limit exceeded.", status: 413) }

    // Validate dimensions before decoding, then emit a single PNG without source metadata.
    static func png(_ data: Data, upload: Bool) throws -> Data {
        let invalid = PlatformError("Invalid clipboard image.", status: 415)
        guard data.count <= (upload ? maxBytes : 128 * 1024 * 1024) else { throw tooLarge }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(src) as String?,
              !upload || type == UTType.png.identifier,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { throw invalid }
        guard w <= 16384, h <= 16384, w * h <= 32 * 1024 * 1024 else { throw tooLarge }
        let out = NSMutableData()
        guard let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete,
              let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
        else { throw invalid }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw invalid }
        guard out.length <= maxBytes else { throw tooLarge }
        return out as Data
    }
}

// Tickets are short-lived, opaque and single use. A media session owns its
// tickets and stream lifetime, even on a network without a direct login ID.
@MainActor
final class ClipboardGrants {
    struct Entry: Sendable {
        let url: URL
        let name: String
        let folder: Bool
        let identity: UInt64
        let device: Int32
        let session: String
        var expiry: TimeInterval

        func open() throws -> HTTPFileBody {
            let gone = CocoaError(.fileReadUnknown)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_ino == identity, info.st_dev == device,
                  (info.st_mode & S_IFMT) == (folder ? S_IFDIR : S_IFREG) else { throw gone }
            if !folder {
                let body = try HTTPFileBody(url: url)
                guard fstat(body.handle.fileDescriptor, &info) == 0,
                      info.st_ino == identity, info.st_dev == device else { throw gone }
                return body
            }
            // NSFileCoordinator produces a temporary ZIP. Keep only the open
            // descriptor while streaming. The system cleans up the snapshot.
            var error: NSError?
            var file: HTTPFileBody?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .forUploading, error: &error) { snapshot in
                file = try? HTTPFileBody(url: snapshot)
            }
            if let error { throw error }
            guard let file else { throw gone }
            return file
        }
    }

    // A paste has multiple streams. Bind the selected folder to one media
    // session and keep its identity private, even for direct network clients.
    private var folders: [String: Entry] = [:]
    private var activeStreams: [String: Int] = [:]
    private var staging: [String: UUID] = [:]

    func stagingID(session: String) throws -> UUID {
        guard let id = staging[session] else { throw ClipboardContent.changed }
        return id
    }

    func finishUpload(_ ticket: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let count = activeStreams[ticket] else { return }
        activeStreams[ticket] = count > 1 ? count - 1 : nil
        folders[ticket]?.expiry = now + 900
    }

    func issueFolder(_ url: URL, session: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> String {
        folders = folders.filter { $0.value.expiry > now || activeStreams[$0.key] != nil }
        var info = stat()
        guard folders.count < 256, url.isFileURL, lstat(url.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR else { throw ClipboardContent.changed }
        let ticket = UUID().uuidString
        folders[ticket] = Entry(url: url, name: url.lastPathComponent, folder: true, identity: info.st_ino,
                                device: info.st_dev, session: session, expiry: now + 900)
        return ticket
    }

    func upload(ticket: String?, session: String, transfer: PlatformTransfer,
                now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> PasteUpload {
        var folder: Entry?
        if let ticket {
            guard let target = folders[ticket], target.session == session, target.expiry > now || activeStreams[ticket] != nil else {
                throw PlatformError("Paste destination expired.", status: 409)
            }
            folder = target
            folders[ticket]?.expiry = now + 900
            activeStreams[ticket, default: 0] += 1
        } else if staging[session] == nil {
            staging[session] = UUID()
        }
        let lease = leases[session] ?? OSAllocatedUnfairLock(initialState: true)
        leases[session] = lease
        return PasteUpload(transfer: transfer, folder: folder, stagingID: ticket == nil ? staging[session] : nil, active: { lease.withLock { $0 } })
    }

    struct Gesture {
        let session: String
        let revision: UInt32
        let focus: TransferFocus?
        let expires: ContinuousClock.Instant
    }
    private var gestures: [String: Gesture] = [:]

    func capture(session: String, revision: UInt32, focus: TransferFocus?) -> String {
        gestures = gestures.filter { $0.value.expires > .now && $0.value.session != session }
        let token = UUID().uuidString
        gestures[token] = Gesture(session: session, revision: revision, focus: focus, expires: .now.advanced(by: .seconds(120)))
        return token
    }

    func takeGesture(_ token: String?, session: String) -> Gesture? {
        guard let token, let entry = gestures[token], entry.session == session, entry.expires > .now else { return nil }
        return gestures.removeValue(forKey: token)
    }

    private var entries: [String: Entry] = [:]
    private var leases: [String: OSAllocatedUnfairLock<Bool>] = [:]
    // Browsers can request all selected folders at once. Coordinate snapshots
    // sequentially off the main actor instead of rejecting a second valid ticket.
    private let archives = DispatchQueue(label: "org.eu.doufei.silkdesk.clipboard.archives", qos: .utility)

    func issue(_ urls: [URL], session: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> [[String: Any]] {
        guard urls.count <= 32 else { throw ClipboardContent.tooLarge }
        entries = entries.filter { $0.value.expiry > now && $0.value.session != session }
        guard entries.count + urls.count <= 256 else { throw ClipboardContent.tooLarge }
        var issued: [String: Entry] = [:]
        var files: [[String: Any]] = []
        for url in urls {
            var info = stat()
            guard url.isFileURL, lstat(url.path, &info) == 0,
                  [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else {
                throw PlatformError("Unsupported clipboard file.", status: 415)
            }
            let folder = (info.st_mode & S_IFMT) == S_IFDIR
            let name = PlatformTransfer.sanitizeFilename(url.lastPathComponent) + (folder ? ".zip" : "")
            let token = UUID().uuidString
            issued[token] = Entry(url: url, name: name, folder: folder, identity: info.st_ino, device: info.st_dev,
                                  session: session, expiry: now + 120)
            files.append(["name": name, "token": token, "folder": folder, "size": folder ? 0 : info.st_size])
        }
        entries.merge(issued) { _, new in new }
        return files
    }

    func redeem(_ token: String, session: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> Entry {
        guard let entry = entries[token], entry.session == session, entry.expiry > now else {
            throw PlatformError("Clipboard download expired.", status: 404)
        }
        entries.removeValue(forKey: token)
        return entry
    }

    func download(_ token: String, session: String) async throws -> HostResponse {
        let entry = try redeem(token, session: session)
        let lease = leases[session] ?? OSAllocatedUnfairLock(initialState: true)
        leases[session] = lease
        var file: HTTPFileBody
        if entry.folder {
            file = try await withCheckedThrowingContinuation { continuation in
                archives.async {
                    continuation.resume(with: Result {
                        guard lease.withLock({ $0 }) else { throw CancellationError() }
                        return try entry.open()
                    })
                }
            }
        } else {
            file = try await HTTPFileIO.run { try entry.open() }
        }
        guard lease.withLock({ $0 }) else { throw CancellationError() }
        file.authorized = { lease.withLock { $0 } }
        let encoded = entry.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "download"
        return HostResponse(status: 200, headers: [
            "content-type": entry.folder ? "application/zip" : "application/octet-stream",
            "cache-control": "no-store", "x-content-type-options": "nosniff",
            "content-disposition": "attachment; filename=\"download\"; filename*=UTF-8''\(encoded)"
        ], file: file)
    }

    func revoke(_ session: String) {
        leases.removeValue(forKey: session)?.withLock { $0 = false }
        gestures = gestures.filter { $0.value.session != session }
        staging.removeValue(forKey: session)
        folders = folders.filter { $0.value.session != session }
        activeStreams = activeStreams.filter { folders[$0.key] != nil }
        entries = entries.filter { $0.value.session != session }
    }

    func revokeAll() {
        for lease in leases.values { lease.withLock { $0 = false } }
        leases.removeAll()
        gestures.removeAll()
        staging.removeAll()
        activeStreams.removeAll()
        folders.removeAll()
        entries.removeAll()
    }
}
