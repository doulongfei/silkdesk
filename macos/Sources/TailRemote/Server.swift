import CoreGraphics
import Darwin
import Foundation
import ImageIO

struct HostRequest: Sendable {
    let method: String
    let path: String
    let body: Data
    let local: Bool
    let direct: Bool
    let directAccess: DirectAccess?
    let directToken: String?
    let clientIP: String?
    let hostHeader: String?
    let query: [String: String]
    var transferHeaders: [String: String] = [:]
    var chunkRequest: HTTPRequest?

    init(
        method: String,
        path: String,
        body: Data,
        local: Bool,
        direct: Bool,
        directToken: String?,
        clientIP: String?,
        hostHeader: String?,
        directAccess: DirectAccess? = nil,
        query: [String: String] = [:]
    ) {
        self.method = method
        self.path = path
        self.body = body
        self.local = local
        self.direct = direct
        self.directToken = directToken
        self.directAccess = directAccess
        self.clientIP = clientIP
        self.hostHeader = hostHeader
        self.query = query
    }
}

struct HostResponse: Sendable {
    let status: Int
    let headers: [String: String]
    var body = Data()
    var file: HTTPFileBody?
    var pasteUpload: PasteUpload?
    var transferAuthorized: (@Sendable () -> Bool)?

    init(status: Int, headers: [String: String], body: Data = Data(), file: HTTPFileBody? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.file = file
    }

    @inline(never)
    init(status: Int, type: String, body: Data, extraHeaders: [String: String] = [:]) {
        var headers: [String: String] = [
            "content-type": type,
            "cache-control": "no-store",
            "x-frame-options": "DENY",
            "x-content-type-options": "nosniff"
        ]
        for (key, value) in extraHeaders {
            headers[key.lowercased()] = value
        }
        self.status = status
        self.headers = headers
        self.body = body
    }

    @inline(never)
    static func json(_ value: Any, status: Int = 200, extraHeaders: [String: String] = [:]) throws -> Self {
        Self(status: status, type: "application/json", body: try JSONSerialization.data(withJSONObject: value), extraHeaders: extraHeaders)
    }

    @inline(never)
    static func error(_ message: String, status: Int, code: String? = nil, authRequired: Bool = false, extraHeaders: [String: String] = [:]) -> Self {
        var fields: [String: Any] = ["error": message]
        if let code { fields["code"] = code }
        if authRequired { fields["authRequired"] = true }
        return Self(status: status, type: "application/json", body: (try? JSONSerialization.data(withJSONObject: fields)) ?? Data(), extraHeaders: extraHeaders)
    }
}

actor HostHTTPServer {
    typealias Handler = @Sendable (HostRequest) async throws -> HostResponse
    typealias UploadCreator = @Sendable (String, String, String?, String?, Bool, String?) async throws -> (url: URL, handle: FileHandle?, relativePath: String, releaseLease: (@Sendable () -> Void)?)
    typealias DownloadLookup = @Sendable (String) async -> (url: URL, name: String)?
    typealias TailscaleProxyVerifier = @Sendable (_ clientIP: String, _ clientPort: UInt16, _ serverPort: UInt16) -> Bool

    private let listener: TailHTTPServer
    private let pacer: HTTPTransferPacer
    private var directListener: TailHTTPServer?
    private var gatewayListener: TailHTTPServer?
    private let supervisor = GatewaySupervisor()
    private var gatewayIdentity: UUID?
    private var gatewayID: UUID?
    private(set) var gatewaySelected = false
    private(set) var gatewayPlan: GatewayPlan?
    private(set) var httpPolicy: GatewayPlan?
    private var stagedHTTP: GatewayOptions?

    // Preparing the candidate may open a socket. Only the intersection
    // of the old and new permissions is usable until the commit.
    // A rotating CA may answer the loopback readiness probe only.
    private var stagedIdentity: UUID?
    func stageIdentity(_ id: UUID?) {
        stagedIdentity = id
        syncAdvertiser()
    }

    func stageHTTP(_ limits: GatewayOptions?) { stagedHTTP = limits }

    func permitsHTTP(_ row: GatewayAddress) -> Bool {
        guard !row.isVPN else { return false }
        guard let limits = stagedHTTP else { return true }
        return !limits.only && limits.networks.contains(row.network)
    }
    nonisolated let directSessions = DirectSessionManager()
    private var httpsListener: TailHTTPServer?
    private var httpsConfig: LANHTTPS?
    private var httpsGeneration: UInt64 = 0
    private var directTask: Task<Void, Never>?
    private let directAdvertiser = DirectNetworkAdvertiser()
    var directConfig = DirectNetworkConfig()
    private(set) var directBoundPort: UInt16 = 0
    private(set) var directGeneration: UInt64 = 0
    var checkingPasscode = false
    var passcodeFailures = 0
    var retryPasscodeAt = Date.distantPast
    var authFailures: [String: [Date]] = [:]

    private let webRoot: URL
    private let handler: Handler
    private let createUpload: UploadCreator
    private let downloadLookup: DownloadLookup
    private let appleTouchIconProvider: (@Sendable () -> Data?)?
    private let tailscaleProxyVerifier: TailscaleProxyVerifier
    nonisolated let localKey: String
    private let localKeyURL: URL?
    private var persistedLocalKey = false
    private var stopped = false
    private var remoteOrigin: String?
    private var remoteAvailable = false

    /// Thread-safe lazily-cached 180×180 PNG rendered once from `SilkDesk.icns` in the app bundle.
    static let cachedAppleTouchIconPNG: Data? = {
        guard let url = Bundle.main.url(forResource: "SilkDesk", withExtension: "icns") else {
            return nil
        }
        return renderAppleTouchIconPNG(from: url)
    }()

    static func renderAppleTouchIconPNG(from icnsURL: URL, size: Int = 180) -> Data? {
        guard let source = CGImageSourceCreateWithURL(icnsURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let scaled = ctx.makeImage(),
              let data = CFDataCreateMutable(nil, 0),
              let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, scaled, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    init(
        webRoot: URL,
        port: UInt16 = TSAccess.localPort,
        handler: @escaping Handler,
        createUpload: @escaping UploadCreator,
        downloadLookup: @escaping DownloadLookup,
        appleTouchIconProvider: (@Sendable () -> Data?)? = nil,
        pacer: HTTPTransferPacer = .shared,
        tailscaleProxyVerifier: @escaping TailscaleProxyVerifier = {
            TailscaleProxyPeer.isTrustedLoopbackProxy(clientIP: $0, clientPort: $1, serverPort: $2)
        },
        localKey: String = LocalKeyStore.generateKey(),
        localKeyURL: URL? = nil
    ) {
        self.pacer = pacer
        self.listener = TailHTTPServer(host: "127.0.0.1", port: port, pacer: pacer)
        self.webRoot = webRoot
        self.handler = handler
        self.createUpload = createUpload
        self.downloadLookup = downloadLookup
        self.appleTouchIconProvider = appleTouchIconProvider
        self.tailscaleProxyVerifier = tailscaleProxyVerifier
        self.localKey = localKey
        self.localKeyURL = localKeyURL
    }

    func setRemoteURL(_ url: URL?) {
        remoteOrigin = url?.absoluteString
        remoteAvailable = url != nil
        syncAdvertiser()
    }

    func markRemoteUnavailable() {
        remoteAvailable = false
        syncAdvertiser()
    }

    private func syncAdvertiser() {
        directAdvertiser.sync(
            remoteURL: remoteAvailable ? remoteOrigin : (gatewayIdentity == stagedIdentity ? nil : gatewayPlan?.advertisedURL),
            directPort: directConfig.enabled && !gatewaySelected ? directBoundPort : nil
        )
    }
    func waitUntilListening() async throws { try await listener.waitUntilListening() }

    var listeningPort: UInt16? {
        get async {
            await listener.listeningPort
        }
    }

    func stop() async {
        stopped = true
        directGeneration &+= 1
        directConfig.enabled = false
        remoteOrigin = nil
        remoteAvailable = false
        await stopDirect()
        await listener.stop()
        if persistedLocalKey, let localKeyURL {
            LocalKeyStore.remove(at: localKeyURL, matching: localKey)
            persistedLocalKey = false
        }
    }

    func run() async throws {
        defer {
            stopped = true
            if persistedLocalKey, let localKeyURL {
                LocalKeyStore.remove(at: localKeyURL, matching: localKey)
                persistedLocalKey = false
            }
        }
        try await listener.run(onListening: { try await self.persistLocalKey() }) {
            request in await self.httpResponse(to: request)
        }
    }

    // A second instance that loses the bind must never replace the running CLI key.
    private func persistLocalKey() throws {
        guard !stopped else { throw CancellationError() }
        guard let localKeyURL, !persistedLocalKey else { return }
        try LocalKeyStore.write(localKey, to: localKeyURL)
        persistedLocalKey = true
    }

    func configureDirect(_ config: DirectNetworkConfig, httpEnabled: Bool = true, useGateway: Bool = false) async throws {
        directGeneration &+= 1
        let gen = directGeneration

        if !config.enabled {
            directConfig = config
            clearAllAuthFailures()
            await stopDirect()
            return
        }

        func install() {
            if config.token != directConfig.token {
                directSessions.fixedChanged()
                passcodeFailures = 0
                retryPasscodeAt = .distantPast
            }
            directConfig = config
        }
        if useGateway { gatewaySelected = true }
        if !httpEnabled {
            gatewaySelected = true
            let old = directListener
            let oldTask = directTask
            directListener = nil
            directTask = nil
            install()
            directBoundPort = 0
            syncAdvertiser()
            await old?.stop()
            oldTask?.cancel()
            return
        }

        let listenerAlive: Bool
        if let directListener {
            listenerAlive = await directListener.listeningPort != nil
        } else {
            listenerAlive = false
        }
        guard gen == directGeneration else { return }

        let needsRestart = !listenerAlive || directConfig.port != config.port
        guard needsRestart else {
            gatewaySelected = useGateway
            install()
            clearAllAuthFailures()
            directBoundPort = await directListener?.listeningPort ?? config.port
            guard gen == directGeneration else { return }
            syncAdvertiser()
            return
        }

        // Start the new listener before stopping the existing one.
        let newServer = TailHTTPServer(host: "0.0.0.0", port: config.port, reuse: true, pacer: pacer)
        let newTask = Task {
            do { try await newServer.run { request in await self.httpResponseDirect(to: request) } }
            catch is CancellationError { }
            catch {
                NSLog("SilkDesk Direct HTTP: %@", error.localizedDescription)
            }
        }
        do {
            try await newServer.waitUntilListening()
        } catch {
            await newServer.stop()
            newTask.cancel()
            throw error
        }

        let boundPort = await newServer.listeningPort ?? config.port
        guard gen == directGeneration else {
            await newServer.stop()
            newTask.cancel()
            return
        }

        let oldServer = directListener
        let oldTask = directTask
        gatewaySelected = useGateway
        directListener = newServer
        directTask = newTask
        install()
        directBoundPort = boundPort
        clearAllAuthFailures()
        syncAdvertiser()

        if let oldServer {
            await oldServer.stop()
        }
        oldTask?.cancel()
    }

    func configureHTTPS(_ config: LANHTTPS?, identity: LANIdentity? = nil) async throws {
        if let config {
            guard gatewayID == nil, directConfig.enabled, config.port != directBoundPort,
                  DirectNetworkConfig.isValidPort(config.port), LANHTTPS.validHost(config.host) else {
                throw LANHTTPS.Failure("Enable LAN first and select a separate HTTPS port.")
            }
            if config == httpsConfig, await httpsListener?.listeningPort != nil { return }
        }
        let localIdentity = try identity ?? config?.restore()
        httpsGeneration &+= 1
        let generation = httpsGeneration
        let old = httpsListener
        httpsListener = nil
        httpsConfig = nil
        await old?.stop()
        guard generation == httpsGeneration, let config, let localIdentity, directConfig.enabled else { return }
        let listener = TailHTTPServer(host: "0.0.0.0", port: config.port, pacer: pacer, identity: localIdentity)
        httpsListener = listener
        Task {
            do {
                try await listener.run { request in
                    await self.httpResponseDirect(to: request, tlsAuthority: config.authority)
                }
            } catch is CancellationError {} catch {
                NSLog("SilkDesk HTTPS: %@", error.localizedDescription)
            }
        }
        do {
            try await listener.waitUntilListening()
            guard generation == httpsGeneration else { throw CancellationError() }
            httpsConfig = config
        } catch {
            if generation == httpsGeneration { httpsListener = nil }
            await listener.stop()
            throw error
        }
    }

    private func stopDirect() async {
        directBoundPort = 0
        await stopGateway()
        try? await configureHTTPS(nil)
        syncAdvertiser()
        let server = directListener
        let task = directTask
        directListener = nil
        directTask = nil
        if let server {
            await server.stop()
        }
        task?.cancel()
    }

    // MARK: - Isolated LAN gateway ingress

    // Reapplying legacy preferences must not revoke unrelated HTTP/TLS logins.
    func restoreLegacyAccess() async {
        httpPolicy = nil
        directSessions.reconcile(nil)
        await stopGateway(preserveSessions: true)
    }

    func stopGateway(preserveSessions: Bool = false) async {
        gatewayID = nil
        gatewayPlan = nil
        gatewayIdentity = nil
        if !preserveSessions { directSessions.reset(); httpPolicy = nil }
        let old = gatewayListener
        gatewayListener = nil
        syncAdvertiser()
        await supervisor.stop()
        await old?.stop()
    }

    func gatewayIsReady(_ plan: GatewayPlan) -> Bool {
        gatewayPlan == plan && gatewayID != nil
    }

    // Prune unauthorized routes before performing any async operation. Existing
    // authorized connections stay live while the new addresses are being probed.
    func restrictGateway(_ plan: GatewayPlan) {
        directSessions.reconcile(plan)
        httpPolicy = plan
        guard let old = gatewayPlan else { return }
        guard old.options.identity == plan.options.identity else {
            gatewayPlan = nil
            syncAdvertiser()
            return
        }
        let retained = old.addresses.filter { plan.addresses.contains($0) }
        gatewayPlan = retained.isEmpty ? nil : GatewayPlan(options: old.options, addresses: retained,
                                                          hostname: old.hostname == plan.hostname ? old.hostname : "")
        if old != gatewayPlan { syncAdvertiser() }
    }

    func startGateway(_ plan: GatewayPlan, vault: GatewayVault, binary: URL) async throws -> Data {
        try await updateGateway(plan, vault: vault, binary: binary).root
    }

    func updateGateway(_ plan: GatewayPlan, vault: GatewayVault, binary: URL) async throws -> GatewayStatus {
        guard directConfig.enabled, !plan.addresses.isEmpty, httpsListener == nil,
              DirectNetworkConfig.isValidPort(plan.options.port), plan.options.port != directConfig.port else {
            throw LANHTTPS.Failure("Enable LAN and select a separate HTTPS port and a trusted network.")
        }
        restrictGateway(plan)
        if gatewayIdentity != plan.options.identity, gatewayID != nil { await stopGateway(); httpPolicy = plan }
        guard directConfig.enabled else { throw CancellationError() }
        let id = gatewayID ?? UUID()
        do {
            var launch: GatewayLaunch?
            if gatewayID == nil {
                let secret = LocalKeyStore.generateKey()
                guard !secret.isEmpty else { throw LANHTTPS.Failure("Gateway random source failed") }
                gatewayIdentity = plan.options.identity
                gatewayID = id
                let upstream = TailHTTPServer(host: "127.0.0.1", port: 0, pacer: pacer)
                gatewayListener = upstream
                Task {
                    try? await upstream.run { request in
                        await self.gatewayResponse(request, id: id, secret: secret)
                    }
                }
                try await upstream.waitUntilListening()
                guard let port = await upstream.listeningPort, gatewayID == id else { throw CancellationError() }
                launch = GatewayLaunch(cidrs: plan.addresses.map(\.cidr), tunnels: plan.tunnels, hostname: plan.hostname, port: plan.options.port,
                                       backend: port, directory: vault.directory.path, key: vault.key, secret: secret, pin: vault.pin)
            }
            let status = try await supervisor.exchange(plan: plan, binary: binary, launch: launch)
            guard gatewayID == id, directConfig.enabled else { throw CancellationError() }
            if gatewayPlan != status.plan {
                gatewayPlan = status.plan
                syncAdvertiser()
            }
            return status
        } catch {
            if gatewayID == id { await stopGateway(preserveSessions: true) }
            throw error
        }
    }

    private func gatewayResponse(_ request: HTTPRequest, id: UUID, secret: String) async -> HostResponse {
        let h = request.headers
        guard id == gatewayID, directConfig.enabled,
              DirectNetwork.normalizeMappedIPv4(request.clientIP) == "127.0.0.1",
              DirectNetworkConfig.constantTimeEqual(h["x-tailremote-gateway"] ?? "", secret),
              let peer = h["x-tailremote-peer"], let address = h["x-tailremote-address"],
              let host = h["host"]?.lowercased() else {
            return .error("Gateway authentication required.", status: 403)
        }
        if request.path == "/.well-known/tailremote/ready", request.method == "GET", peer == address {
            return HostResponse(status: 200, headers: ["x-tailremote-ready": "1", "cache-control": "no-store"])
        }
        guard gatewayIdentity != stagedIdentity, let plan = gatewayPlan,
              plan.matchesBinding(address: address, binding: h["x-tailremote-binding"]),
              plan.accepts(host: host, address: address, peer: peer) else {
            return .error("Gateway address unavailable.", status: 403)
        }
        return await httpResponseDirect(to: request, tlsAuthority: host, gateway: (peer, address))
    }

    // MARK: - Loopback & Tailscale Serve Handler

    private func httpResponse(to request: HTTPRequest) async -> HostResponse {
        let headers = request.headers
        // Serve passes the original authority. Never accept a public Funnel request.
        guard headers["tailscale-funnel-request"] == nil,
              let host = headers["host"] else {
            return .error("Private connection required.", status: 403)
        }
        let boundPort = await listeningPort
        let localAuthority = boundPort.map { "127.0.0.1:\($0)" }
        let localSecretOk = !localKey.isEmpty
            && headers["x-tailremote-local"].map { DirectNetworkConfig.constantTimeEqual($0, localKey) } == true
        let local = host == localAuthority && headers["x-forwarded-for"] == nil && localSecretOk
        let origin = (local ? "http://" : "https://") + host
        let isVerifiedRemote = !local
            && origin == remoteOrigin
            && headers["x-forwarded-for"] != nil
            && boundPort.map { tailscaleProxyVerifier(request.clientIP, request.clientPort, $0) } == true
        guard local || isVerifiedRemote else {
            return .error("Unknown host.", status: 403)
        }
        if !local && !remoteAvailable {
            if request.path.hasPrefix("/api/") && request.method != "GET",
               !originMatches(headers["origin"], expected: origin) {
                return .error("Open this action from SilkDesk.", status: 403)
            }
            return .error(
                TSAccess.AccessError.reconnecting.errorDescription ?? "Tailscale is reconnecting...",
                status: 503,
                extraHeaders: ["Retry-After": "5"]
            )
        }

        let clientIP = headers["x-forwarded-for"]?.split(separator: ",").last?
            .trimmingCharacters(in: .whitespaces)
        return await response(to: request, local: local, direct: false, origin: origin, clientIP: clientIP, hostHeader: host)
    }

    func originMatches(_ actual: String?, expected: String) -> Bool {
        guard let actual else { return false }
        return actual.lowercased() == expected.lowercased()
    }

    // MARK: - Shared File & API Handlers

    private nonisolated func handleFileUpload(_ request: HTTPRequest, paste: PasteUpload? = nil, authorized: @escaping @Sendable () -> Bool) async -> HostResponse {
        let filename = request.headers["x-filename"] ?? "file"
        let relativePath = request.headers["x-relative-path"]
        let transferId = request.headers["x-transfer-id"]
        let isDirectory = (request.headers["x-entry-type"] ?? "").lowercased() == "directory"
        let destination = paste.map { $0.folder == nil ? "clipboard" : "folder" }
            ?? (request.headers["x-destination"] ?? "downloads").lowercased()
        do {
            guard authorized() else { return .error("Session locked.", status: 401) }
            let (targetURL, handle, storedPath, releaseLease): (URL, FileHandle?, String, (@Sendable () -> Void)?)
            if let paste {
                guard let transferId, PlatformTransfer.isValidTransferId(transferId),
                      let relativePath, !relativePath.isEmpty else {
                    return .error("Invalid paste item.", status: 400)
                }
                (targetURL, handle, storedPath, releaseLease) = try await HTTPFileIO.run {
                    try paste.transfer.createUploadFileWithLease(filename: filename, destination: destination,
                        relativePath: relativePath, transferId: transferId, isDirectory: isDirectory,
                        baseDirectoryOverride: try paste.directory(), stageForPaste: paste.folder != nil, stagingID: paste.stagingID)
                }
            } else {
                (targetURL, handle, storedPath, releaseLease) = try await createUpload(
                    filename, destination, relativePath, transferId, isDirectory, request.headers["x-destination-path"])
            }
            defer { releaseLease?() }
            var bytesWritten: Int64 = 0
            if isDirectory || handle == nil {
                while (try await request.nextBodyChunk()) != nil { guard authorized() else { throw CancellationError() } }
                guard authorized() else { throw CancellationError() }
                return try .json([
                    "name": targetURL.lastPathComponent,
                    "path": storedPath,
                    "destination": destination,
                    "size": 0
                ])
            }
            let fileHandle = handle!
            let identity = try PlatformTransfer.UploadIdentity(fileHandle)
            let completed: URL
            let writeThreshold = 65536
            var pending = Data()
            do {
                while let chunk = try await request.nextBodyChunk() {
                    try await pacer.pace(bytes: chunk.count)
                    guard authorized() else { throw CancellationError() }
                    let batch: Data
                    if pending.isEmpty && chunk.count >= writeThreshold {
                        batch = chunk
                    } else {
                        pending.append(chunk)
                        guard pending.count >= writeThreshold else { continue }
                        batch = pending
                        pending = Data()
                    }
                    try await HTTPFileIO.run { try fileHandle.write(contentsOf: batch) }
                    bytesWritten += Int64(batch.count)
                }
                guard authorized() else { throw CancellationError() }
                let tail = pending
                completed = try await HTTPFileIO.run {
                    if !tail.isEmpty { try fileHandle.write(contentsOf: tail) }
                    try fileHandle.close()
                    guard authorized(), identity.matches(targetURL) else { throw CancellationError() }
                    if let paste, try paste.directory() != nil {
                        return try identity.publish(targetURL, name: (storedPath as NSString).lastPathComponent)
                    }
                    return targetURL
                }
                bytesWritten += Int64(tail.count)
            } catch {
                try? await HTTPFileIO.run {
                    try? fileHandle.close()
                    identity.discard(targetURL)
                }
                throw error
            }
            var components = storedPath.split(separator: "/").map(String.init)
            if !components.isEmpty { components[components.count - 1] = completed.lastPathComponent }
            return try .json([
                "name": completed.lastPathComponent,
                "path": components.joined(separator: "/"),
                "destination": destination,
                "size": bytesWritten
            ])
        } catch is CancellationError {
            return .error("Upload cancelled.", status: 409)
        } catch let error as TailHTTPConnection.FramingError {
            return .error("Invalid HTTP request body.", status: error.status)
        } catch let error as PlatformError {
            return .error(error.localizedDescription, status: error.status)
        } catch {
            return .error(error.localizedDescription, status: 500)
        }
    }

    private nonisolated func handleFileDownload(_ request: HTTPRequest) async -> HostResponse {
        guard let token = request.query["token"], !token.isEmpty,
              let entry = await downloadLookup(token),
              let body = try? await HTTPFileIO.run({ try HTTPFileBody(url: entry.url) }) else {
            return .error("File is no longer available.", status: 404)
        }
        let encoded = entry.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "download"
        var asciiFallback = ""
        asciiFallback.reserveCapacity(entry.name.count)
        for ch in entry.name {
            asciiFallback.append(ch.isASCII && ch != "\"" ? ch : "_")
        }
        return HostResponse(
            status: 200,
            headers: [
                "content-type": "application/octet-stream",
                "cache-control": "no-store",
                "x-frame-options": "DENY",
                "content-disposition": "attachment; filename=\"\(asciiFallback)\"; filename*=UTF-8''\(encoded)"
            ],
            file: body
        )
    }

    private static func staticResource(for path: String) -> (file: String, mime: String)? {
        if path == "/" || path.hasPrefix("/display/") {
            return ("index.html", "text/html; charset=utf-8")
        }
        // The bundle ships flat, read-only web assets.
        let file = String(path.dropFirst())
        guard !file.contains("/") else { return nil }
        switch (file as NSString).pathExtension {
        case "js": return (file, "text/javascript")
        case "css": return (file, "text/css")
        case "svg": return (file, "image/svg+xml")
        case "webmanifest": return (file, "application/manifest+json")
        case "png": return (file, "image/png")
        case "webp": return (file, "image/webp")
        default: return nil
        }
    }

    private static func inlineStatusHTML(_ body: Data, statusJSON: Data) -> Data? {
        guard let html = String(data: body, encoding: .utf8),
              let range = html.range(of: "<script"),
              let json = String(data: statusJSON, encoding: .utf8) else { return nil }
        var script = "<script>window.__trInitialStatus="
        script.reserveCapacity(json.count + 48)
        for scalar in json.unicodeScalars {
            switch scalar.value {
            case 0x3C: script += "\\u003c"
            case 0x3E: script += "\\u003e"
            case 0x26: script += "\\u0026"
            case 0x2028: script += "\\u2028"
            case 0x2029: script += "\\u2029"
            default: script.unicodeScalars.append(scalar)
            }
        }
        script += ";</script>"
        var inlined = html
        inlined.insert(contentsOf: script, at: range.lowerBound)
        return inlined.data(using: .utf8)!
    }

    func response(to request: HTTPRequest, local: Bool, direct: Bool, origin: String, clientIP: String?, hostHeader: String?, directAccess: DirectAccess? = nil, inlineStatus: Bool = true) async -> HostResponse {
        let authorized: @Sendable () -> Bool = { [directSessions] in
            guard let id = directAccess?.authID else { return !direct }
            return directSessions.lease(id) != nil
        }
        if request.path == "/api/files/upload" && request.method == "POST" {
            guard originMatches(request.headers["origin"], expected: origin) else {
                return .error("Open this action from SilkDesk.", status: 403)
            }
            return await handleFileUpload(request, authorized: authorized)
        }
        if request.path == "/api/files/download" && request.method == "GET" {
            var response = await handleFileDownload(request)
            response.file?.authorized = authorized
            return response
        }
        if request.path.hasPrefix("/api/") {
            if request.method != "GET" && !originMatches(request.headers["origin"], expected: origin) {
                return .error("Open this action from SilkDesk.", status: 403)
            }
            // JSON can encode each clipboard byte as a six-byte Unicode escape.
            let maxBytes = request.path == "/api/clipboard/png" ? ClipboardContent.maxBytes :
                (request.path == "/api/clipboard" ? (12 * 1024 * 1024 + 4096) : (512 * 1024))
            let token = direct ? directConfig.token : nil
            do {
                let streaming = request.path == "/api/clipboard/upload" && request.method == "POST"
                let transfers = TransferAPI.matches(request.path)
                let chunk = transfers && request.path == TransferAPI.prefix + "chunk"
                var input = HostRequest(
                    method: request.method,
                    path: request.path,
                    body: streaming || chunk ? Data() : try await request.readBodyData(maxBytes: maxBytes),
                    local: local,
                    direct: direct,
                    directToken: token,
                    clientIP: clientIP,
                    hostHeader: hostHeader,
                    directAccess: directAccess,
                    query: request.query
                )
                if transfers {
                    input.transferHeaders = request.headers.filter {
                        $0.key.hasPrefix("x-transfer-") || ["x-login-id", "range", "if-range"].contains($0.key)
                    }
                    if chunk { input.chunkRequest = request }
                }
                let response = try await handler(input)
                guard streaming, let paste = response.pasteUpload else { return response }
                let result = await handleFileUpload(request, paste: paste, authorized: { authorized() && paste.active() })
                if let ticket = request.query["ticket"] {
                    await paste.transfer.grants.finishUpload(ticket)
                }
                return result
            } catch HTTPBodyError.payloadTooLarge {
                return .error("Request body too large.", status: 413)
            } catch {
                return .error(error.localizedDescription, status: 400)
            }
        }

        guard request.method == "GET" || request.method == "HEAD" else {
            return .error("Method not supported.", status: 405)
        }
        guard let resource = Self.staticResource(for: request.path) else {
            return .error("Not found.", status: 404)
        }
        let url = webRoot.appendingPathComponent(resource.file)
        if let body = try? await HTTPFileIO.run({ try Data(contentsOf: url) }) {
            if resource.file == "index.html", request.method == "GET", inlineStatus,
               let statusResp = try? await handler(HostRequest(
                   method: "GET",
                   path: "/api/status",
                   body: Data(),
                   local: local,
                   direct: direct,
                   directToken: direct ? directConfig.token : nil,
                   clientIP: clientIP,
                   hostHeader: hostHeader, directAccess: directAccess
               )),
               statusResp.status == 200,
               let inlined = Self.inlineStatusHTML(body, statusJSON: statusResp.body) {
                return HostResponse(status: 200, type: resource.mime, body: inlined, extraHeaders: ["Cache-Control": "no-store"])
            }
            return HostResponse(status: 200, type: resource.mime, body: body)
        }
        if resource.file == "icon-180.png", let png = appleTouchIconProvider?() ?? Self.cachedAppleTouchIconPNG {
            return HostResponse(status: 200, type: "image/png", body: png, extraHeaders: [
                "Cache-Control": "public, max-age=86400"
            ])
        }
        return .error("Web resource not found.", status: 404)
    }
}
