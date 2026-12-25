import AppKit
import ApplicationServices
import Foundation

@MainActor
struct TransferFocus {
    let pid: pid_t
    let window: AXUIElement
    let field: AXUIElement
    init?() {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard let window = DropTargetProbe.axElementAttribute(app, kAXFocusedWindowAttribute),
              let field = DropTargetProbe.axElementAttribute(app, kAXFocusedUIElementAttribute) else { return nil }
        self.pid = pid
        self.window = window
        self.field = field
    }
    func contains(_ point: CGPoint) -> Bool {
        var element: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let element, let target = DropTargetProbe.enclosingWindow(for: element) else { return false }
        return CFEqual(target, window)
    }
    func current() -> Bool {
        guard let now = TransferFocus() else { return false }
        return pid == now.pid && CFEqual(window, now.window) && CFEqual(field, now.field)
    }
}

extension HostController {
    private func transferOwner(_ req: HostRequest) throws -> TransferOwner {
        if req.local { return .local }
        if req.direct {
            guard let auth = req.directAccess?.authID, req.transferHeaders["x-login-id"] == auth.uuidString,
                  let state = sessionManager?.transferAccess(auth: auth) else { throw TransferAPI.denied }
            return .direct(state.owner)
        }
        // Server.swift has verified the Serve proxy, authority and forwarded address.
        guard let ip = req.clientIP, let access, access.online,
              let node = try access.cachedLink(from: ip)?.viewer.ID else {
            throw PlatformError("Checking peer.", status: 503)
        }
        return .tail(node, ip)
    }

    func transferResponse(_ req: HostRequest) async -> HostResponse {
        do {
            return try await runTransfer(req)
        } catch let error as PlatformError {
            return .error(error.localizedDescription, status: error.status)
        } catch is DecodingError {
            return .error("Invalid transfer manifest.", status: 400)
        } catch {
            return .error("Transfer unavailable.", status: 424)
        }
    }

    private func runTransfer(_ req: HostRequest) async throws -> HostResponse {
        let owner = try transferOwner(req)
        let op = String(req.path.dropFirst(TransferAPI.prefix.count))
        guard req.method == (["status", "range"].contains(op) ? "GET" : "POST"),
              let id = UUID(uuidString: req.query["task"] ?? "") else { throw TransferAPI.invalid }
        let key = try TransferAPI.key(req.transferHeaders["x-transfer-key"])
        let access = req.directAccess?.authID.flatMap { sessionManager?.transferAccess(auth: $0) }
        if access?.locked == true && !TransferAPI.whileLocked(req.method, req.path) {
            throw PlatformError("Unlock to continue.", status: 423)
        }
        transfers.prune()
        if op == "create" && transfers.jobs[id] == nil {
            guard let session = try? clipboardSession(req) else { throw TransferAPI.denied }
            let spec = try JSONDecoder().decode(TransferSpec.self, from: req.body)
            try spec.validate()
            let job = TransferJob(id: id, spec: spec, owner: owner, session: session, key: key, manager: sessionManager)
            try transfers.add(job)
            do {
                try await startTransfer(job)
                guard job.allowed() else { throw TransferAPI.denied }
                job.preparing = false
                return try job.status(nil)
            } catch {
                transfers.remove(id)
                // No confirmed prefix exists. A consumed grant or changed
                // origin must be explicitly selected again.
                throw PlatformError("Select the original files or destination again.", status: 410)
            }
        }
        guard let job = transfers.jobs[id] else { throw PlatformError("Transfer expired.", status: 410) }
        let nextKey = req.transferHeaders["x-transfer-next"]
        guard job.owner == owner, DirectNetworkConfig.constantTimeEqual(job.key, key) ||
                (op == "resume" && job.auth == access?.auth && DirectNetworkConfig.constantTimeEqual(job.key, nextKey ?? ""))
        else { throw TransferAPI.denied }
        if op == "cancel" {
            transfers.remove(id)
            return try .json(["cancelled": true])
        }
        if access?.suspended == true { throw PlatformError("Unlock to continue.", status: 423) }
        if job.preparing { return .error("Preparing transfer.", status: 425) }
        if op == "resume" {
            guard job.busy.isEmpty, !job.delivering else { throw TransferAPI.interrupted }
            if job.auth != access?.auth {
                job.key = try TransferAPI.key(nextKey)
                job.auth = access?.auth
                job.focus = nil
            }
            job.paused = false
            job.gate.withLock { $0 = true }
            return try job.status(nil)
        }
        guard job.auth == access?.auth else { throw PlatformError("Renew task authorization.", status: 401) }
        let index = req.query["item"].flatMap(Int.init)
        if op == "status" { return try job.status(index) }
        if op == "pause" {
            job.deliveryTask?.cancel()
            job.paused = true
            job.focus = nil
            job.gate.withLock { $0 = false }
            return try job.status(nil)
        }
        guard job.allowed(), !job.paused else { throw TransferAPI.interrupted }
        if op == "create" {
            guard try JSONDecoder().decode(TransferSpec.self, from: req.body) == job.spec else { throw TransferAPI.invalid }
            return try job.status(nil)
        }
        if op == "manifest" || op == "seal" {
            if job.sealed { return try job.status(nil) }
            guard (try? clipboardSession(req)) == job.session, job.directory != nil else { throw TransferAPI.denied }
            return try await registerTransfer(req, job: job, seal: op == "seal")
        }
        guard job.sealed else { throw TransferAPI.denied }
        if op == "finish" {
            guard job.busy.isEmpty, job.slots.allSatisfy({ $0.receipt != nil }),
                  job.spec.destination != "clipboard" || job.delivered,
                  job.source.map({ $0.file.count == job.highWater }) ?? true else { throw TransferAPI.interrupted }
            if !job.finished {
                job.finished = true
                job.touched = .now
                job.source = nil
                job.focus = nil
                job.slots = []
                job.manifest = []
            }
            return try job.status(nil)
        }
        guard !job.finished else { throw PlatformError("Already completed.", status: 410) }
        if op == "deliver" { return try await deliverTransfer(req, job: job) }
        if op == "range" { return try await transferRange(req, job: job) }
        guard op == "chunk" || op == "complete", let index, job.slots.indices.contains(index) else {
            throw TransferAPI.invalid
        }
        return try await writeTransfer(req, job: job, index: index, complete: op == "complete")
    }

    private func startTransfer(_ job: TransferJob) async throws {
        let spec = job.spec
        if spec.destination == "download" {
            let entry = try transfer.grants.redeem(spec.token ?? "", session: job.session)
            job.source = try await HTTPFileIO.run { try TransferSource(entry.open()) }
            job.sealed = true
            return
        }
        if spec.destination == "clipboard" {
            if let gesture = transfer.grants.takeGesture(spec.focus, session: job.session) {
                job.gestureValid = true
                job.revision = gesture.revision
                job.focus = gesture.focus
            }
        }
        let folder = try spec.ticket.flatMap {
            try transfer.grants.upload(ticket: $0, session: job.session, transfer: transfer).folder
        }
        defer { if let ticket = spec.ticket { transfer.grants.finishUpload(ticket) } }
        let staging = job.staging
        job.directory = try await HTTPFileIO.run { [transfer] in
            let url = try transfer.taskBase(spec.destination, ticket: folder, path: spec.path, stagingID: staging)
            return try TransferDirectory(url.resolvingSymlinksInPath())
        }
    }

    private func registerTransfer(_ req: HostRequest, job: TransferJob, seal: Bool) async throws -> HostResponse {
        if !seal {
            let page = try JSONDecoder().decode([TransferManifestItem].self, from: req.body)
            guard !page.isEmpty, page.count <= 128, let start = req.query["start"].flatMap(Int.init),
                  start >= 0, start <= job.manifest.count, start + page.count <= job.spec.count else {
                throw TransferAPI.invalid
            }
            if start == job.manifest.count {
                job.manifest.append(contentsOf: page)
                job.touched = .now
            } else if job.manifest.dropFirst(start).prefix(page.count).elementsEqual(page) == false {
                throw TransferAPI.invalid
            }
            return try job.status(nil)
        }
        guard let directory = job.directory, job.manifest.count == job.spec.count else { throw TransferAPI.invalid }
        let spec = job.spec, manifest = job.manifest, batch = job.staging.uuidString, permit = job.allowed
        let unlocked: @Sendable () -> Bool = { [state = job.loginState] in permit() && state()?.locked != true }
        job.preparing = true
        defer { job.preparing = false }
        let slots = try await HTTPFileIO.run { [transfer] in
            try TransferManifestItem.prepare(manifest, total: spec.total, directory: directory,
                                             platform: transfer, batch: batch,
                                             destination: spec.destination, allowed: unlocked)
        }
        guard unlocked() else { throw TransferAPI.interrupted }
        job.slots = slots
        job.sealed = true
        job.touched = .now
        job.preparing = false
        return try job.status(nil)
    }

    private func writeTransfer(_ req: HostRequest, job: TransferJob, index: Int, complete: Bool) async throws -> HostResponse {
        let original = job.slots[index]
        if complete && original.receipt != nil { return try job.status(index) }
        guard original.receipt == nil, let offset = Int(req.transferHeaders["x-transfer-offset"] ?? ""),
              offset == original.offset else { return try .json(["offset": original.offset], status: 409) }
        guard job.busy.count < 2, job.busy.insert(index).inserted else { throw TransferAPI.interrupted }
        defer { job.busy.remove(index) }
        let permit = job.allowed
        var bytes: Data?
        if !complete {
            let size = min(TransferAPI.block, original.item.size - offset)
            guard size > 0 else { throw TransferAPI.invalid }
            if let stream = req.chunkRequest {
                guard stream.contentLength == nil || stream.contentLength == size else { throw TransferAPI.invalid }
                var data = Data()
                while let slice = try await stream.nextBodyChunk() {
                    guard slice.count <= size - data.count else { throw TransferAPI.invalid }
                    try await HTTPTransferPacer.shared.pace(bytes: slice.count)
                    guard permit() else { throw TransferAPI.interrupted }
                    data.append(slice)
                }
                guard data.count == size else { throw TransferAPI.interrupted }
                bytes = data
            } else { bytes = req.body }
        }
        let digest = req.transferHeaders["x-transfer-sha256"] ?? ""
        let chain = req.transferHeaders["x-transfer-chain"] ?? ""
        let next: TransferSlot
        do {
            next = try await HTTPFileIO.run { [bytes] in
                try original.apply(bytes: bytes, digest: digest, expected: chain, allowed: permit)
            }
        } catch let rollback as RolledBackWrite {
            job.slots[index].stamp = rollback.stamp
            throw TransferAPI.space
        }
        // If pause or auth rotation raced a successful disk write, keep its
        // acknowledgement. A terminal cancellation always wins over a late write.
        guard transfers.jobs[job.id] === job, job.valid else {
            HTTPFileIO.async { next.part?.discard() }
            throw TransferAPI.denied
        }
        job.slots[index] = next
        job.touched = .now
        return try job.status(index)
    }

    private func transferRange(_ req: HostRequest, job: TransferJob) async throws -> HostResponse {
        guard let source = job.source, req.transferHeaders["if-range"] == source.tag else { throw TransferAPI.source }
        let count = source.file.count
        let range = req.transferHeaders["range"] ?? ""
        let parts = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard range.hasPrefix("bytes="), parts.count == 2, let start = Int(parts[0]), let end = Int(parts[1]),
              start >= 0, start <= job.highWater, start < count,
              end == start + min(TransferAPI.block, count - start) - 1 else {
            return .error("Range unavailable.", status: 416, extraHeaders: ["Content-Range": "bytes */\(count)"])
        }
        guard job.busy.insert(0).inserted else { throw TransferAPI.interrupted }
        defer { job.busy.remove(0) }
        let permit = job.allowed
        let (data, digest) = try await HTTPFileIO.run {
            let bytes = try source.read(from: start, through: end)
            return (bytes, TransferAPI.hash(bytes))
        }
        guard permit() else { throw TransferAPI.interrupted }
        if end + 1 > job.highWater {
            job.highWater = end + 1
            job.touched = .now
        }
        var response = HostResponse(status: 206, type: "application/octet-stream", body: data, extraHeaders: [
            "content-range": "bytes \(start)-\(end)/\(count)", "accept-ranges": "bytes",
            "etag": source.tag, "x-transfer-sha256": digest
        ])
        response.transferAuthorized = permit
        return response
    }

    private func deliverTransfer(_ req: HostRequest, job: TransferJob) async throws -> HostResponse {
        let session = try clipboardSession(req)
        guard job.spec.destination == "clipboard", !job.delivering,
              job.slots.allSatisfy({ $0.receipt != nil }) else { throw TransferAPI.denied }
        if job.delivered { return try job.status(nil) }
        let manual = req.query["confirm"] == "1"
        let sendOnly = job.spec.sendOnly == true
        if !manual {
            guard job.gestureValid, session == job.session, transfer.revision == job.revision,
                  sendOnly || job.focus?.current() == true else { throw TransferAPI.interrupted }
        }
        var names = [String](), roots = Set<String>()
        for slot in job.slots {
            let folder = slot.item.directory || slot.item.path.contains("/")
            if folder {
                let name = slot.root.url.lastPathComponent
                if roots.insert(name).inserted { names.append(name) }
            } else if let name = slot.receipt { names.append(name) }
        }
        let files = try transfer.resolveClipboardFiles(names, stagingID: job.staging)
        guard files.count == names.count, job.allowed() else { throw TransferAPI.interrupted }
        job.delivering = true
        defer { job.delivering = false; job.deliveryTask = nil }
        let permitted: @MainActor () -> Bool = { [weak self, weak job] in
            guard let self, let job, job.allowed(), job.loginState()?.locked != true,
                  (try? self.clipboardSession(req)) == session else { return false }
            return manual || (self.transfer.revision == job.revision &&
                              (sendOnly || job.focus?.current() == true))
        }
        if !manual, let drop = job.spec.drop {
            guard let display = media.clipboardDisplay(session) else { throw TransferAPI.interrupted }
            let point = DropTargetProbe.screenPoint(normX: drop.x, normY: drop.y, displayID: display)
            let task = Task { @MainActor [weak self, weak job] () -> NativeFileDrag.DropOutcome in
                guard let self, let job else { return .cancelled }
                let result = await self.nativeFileDrag.performDropWithFallback(
                    urls: files.map(\.url), at: drop.x, normY: drop.y, displayID: display,
                    authorized: {
                        permitted() && self.media.clipboardDisplay(session) == display &&
                            job.focus?.contains(point) == true
                    }, fallback: { false })
                if result.pending { return .indeterminate }
                return result.dropped ? .dropped : .rejected
            }
            job.deliveryTask = task
            let outcome = await task.value
            guard outcome == .dropped || outcome == .indeterminate else { throw TransferAPI.interrupted }
            job.delivered = true
            return try .json(["delivered": true, "pending": outcome == .indeterminate, "dropped": outcome == .dropped])
        }
        guard permitted() else { throw TransferAPI.interrupted }
        try transfer.writeClipboardFiles(files)
        job.delivered = true
        var pasted = false
        if !sendOnly && CGPreflightPostEventAccess(), job.allowed(), job.loginState()?.locked != true,
           (try? clipboardSession(req)) == session, manual || job.focus?.current() == true {
            let source = CGEventSource(stateID: .privateState)
            pasted = await DropTargetProbe.postCommandVPasteEvents(
                makeKeyEvent: { CGEvent(keyboardEventSource: source, virtualKey: $0, keyDown: $1) },
                post: { $0.post(tap: .cghidEventTap) }, keyHoldMs: 0)
        }
        return try .json(["delivered": true, "pasted": pasted, "revision": transfer.revision] as [String: Any])
    }
}
