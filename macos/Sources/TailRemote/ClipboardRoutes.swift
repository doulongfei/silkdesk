import Foundation

// Only the session-authorized route can supply a base directory. No
// destination path or destination kind comes from upload headers.
struct PasteUpload: Sendable {
    let transfer: PlatformTransfer
    let folder: ClipboardGrants.Entry?
    let stagingID: UUID?
    let active: @Sendable () -> Bool

    func directory() throws -> URL? {
        guard active() else { throw PlatformError("Clipboard session unavailable.", status: 409) }
        guard let folder else { return nil }
        var info = stat()
        guard folder.url.resolvingSymlinksInPath().standardizedFileURL.path == folder.url.path,
              lstat(folder.url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_dev == folder.device, info.st_ino == folder.identity else {
            throw ClipboardContent.changed
        }
        return folder.url
    }
}

extension HostController {
    func clipboardSession(_ req: HostRequest) throws -> String {
        if req.local && req.query["session"] == nil { return "local" }
        guard let key = req.query["session"],
              let id = key.split(separator: "~", maxSplits: 1).first.map(String.init), !id.isEmpty,
              media.clipboardReady(id, key: key), !media.privacy.inputPaused else {
            throw PlatformError("Clipboard session unavailable.", status: 409)
        }
        try authorizeSessionAccess(req, sessionID: id)
        return id
    }

    func clipboardResponse(_ req: HostRequest) async throws -> HostResponse {
        let session = try clipboardSession(req)
        let revision = transfer.revision
        if let expected = req.query["revision"], UInt32(expected) != revision {
            throw ClipboardContent.changed
        }
        switch (req.method, req.path) {
        case ("POST", "/api/clipboard/focus"):
            let focus = transfer.grants.capture(session: session, revision: revision, focus: TransferFocus())
            return try .json(["kind": "clipboard", "focus": focus])
        case ("POST", "/api/clipboard/target"):
            let focus = req.query["task"] == "1" ? TransferFocus() : nil
            guard let display = media.clipboardDisplay(session) else { throw ClipboardContent.changed }
            let url = await DropTargetProbe.focusedFinderFolder(display: display)
            _ = try clipboardSession(req)
            guard media.clipboardDisplay(session) == display else { throw ClipboardContent.changed }
            guard let url else {
                let gesture = transfer.grants.capture(session: session, revision: revision, focus: focus)
                return try .json(["kind": "clipboard", "focus": gesture])
            }
            let ticket = try transfer.grants.issueFolder(url, session: session)
            return try .json(["kind": "folder", "ticket": ticket, "label": url.lastPathComponent])
        case ("POST", "/api/clipboard/upload"):
            guard req.query["session"] != nil else { throw ClipboardContent.changed }
            var response = HostResponse(status: 200, headers: [:])
            response.pasteUpload = try transfer.grants.upload(ticket: req.query["ticket"], session: session, transfer: transfer)
            return response
        case ("GET", "/api/clipboard"):
            if req.local && req.query["session"] == nil && req.query["types"] == nil {
                return try .json(["text": transfer.clipboardText()])
            }
            let types = Set((req.query["types"] ?? "text").split(separator: ",").map(String.init))
            return try .json(transfer.snapshot(session: session, types: types))
        case ("POST", "/api/clipboard"):
            let result = try await handleClipboardPost(req)
            _ = try clipboardSession(req)
            var fields = result as? [String: Any] ?? [:]
            fields["revision"] = transfer.revision
            fields["ok"] = true
            return try .json(fields)
        case ("GET", "/api/clipboard/png"), ("POST", "/api/clipboard/png"):
            let upload = req.method == "POST"
            guard upload || req.query["revision"] != nil else { throw ClipboardContent.changed }
            guard transfer.processingImages.insert(session).inserted else {
                throw PlatformError("Image in progress.", status: 409)
            }
            defer { transfer.processingImages.remove(session) }
            let source = try upload ? req.body : transfer.imageSource()
            let png = try await HTTPFileIO.run { try ClipboardContent.png(source, upload: upload) }
            _ = try clipboardSession(req)
            guard revision == transfer.revision else { throw ClipboardContent.changed }
            if upload {
                try transfer.setClipboardPNG(png)
                return try .json(["ok": true, "revision": transfer.revision] as [String: Any])
            }
            return HostResponse(status: 200, type: "image/png", body: png)
        case ("GET", "/api/clipboard/download"):
            var response = try await transfer.grants.download(req.query["token"] ?? "", session: session)
            _ = try clipboardSession(req)
            if let auth = req.directAccess?.authID, let active = response.file?.authorized {
                response.file?.authorized = { [sessionManager] in
                    active() && sessionManager?.lease(auth) != nil
                }
            }
            return response
        default:
            throw PlatformError("Unknown clipboard request.", status: 404)
        }
    }
}
