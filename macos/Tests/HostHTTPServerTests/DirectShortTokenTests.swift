import CoreImage.CIFilterBuiltins
import Darwin
import CryptoKit
import Foundation
import XCTest
@testable import TailRemote

final class DirectShortTokenTests: XCTestCase {
    private var root: URL!
    private var server: HostHTTPServer!
    private var runTask: Task<Void, Error>!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SilkDesk-short-qr-\(UUID())")
        let webRoot = root.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: webRoot, withIntermediateDirectories: true)
        try Data("<!doctype html><html><body>ok</body></html>".utf8).write(to: webRoot.appendingPathComponent("index.html"))

        server = HostHTTPServer(
            webRoot: webRoot,
            port: 0,
            handler: { req in
                try .json(["ok": true, "direct": req.direct, "token": req.directToken ?? "",
                           "local": req.local, "client": req.clientIP ?? "", "media": req.hostHeader ?? ""])
            },
            createUpload: { _, _, _, _, _, _ in
                throw PlatformError("unused", status: 500)
            },
            downloadLookup: { _ in nil }
        )
        runTask = Task { try await server.run() }
        try await server.waitUntilListening()
    }

    override func tearDown() async throws {
        if let server { await server.stop() }
        runTask?.cancel()
        if let root { try? FileManager.default.removeItem(at: root) }
        try await super.tearDown()
    }

    private func reservePort() throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = INADDR_ANY
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(fd, 4), 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        XCTAssertEqual(got, 0)
        return (fd, UInt16(bigEndian: addr.sin_port))
    }

    private func unusedPort() throws -> UInt16 {
        let (fd, port) = try reservePort()
        Darwin.close(fd)
        return port
    }

    func testLANHTTPSInputValidation() {
        XCTAssertTrue(LANHTTPS.validHost("192.168.0.42"))
        XCTAssertTrue(LANHTTPS.validHost("mac-mini.home.arpa"))
        for invalid in ["", "../", "mac\nDNS.2=example.com", "a.b:42", "https://a.b", "*.test", "bad..com", "1.2.3.999"] {
            XCTAssertFalse(LANHTTPS.validHost(invalid))
        }
    }

    // Identity import changes the login keychain. Run on ephemeral CI hosts only.
    func testDirectHTTPSLoopback() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true")
        let httpPort = try unusedPort()
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: httpPort, token: "ABC123"))
        let port = try unusedPort()
        let (config, identity) = try LANHTTPS.generate(host: "127.0.0.1", port: port)
        XCTAssertEqual(config.fingerprint.count, 64)
        _ = try config.restore()
        try await server.configureHTTPS(config, identity: identity)
        let pem = root.appendingPathComponent("public.pem")
        let b64 = config.certificates[0].base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        try Data("-----BEGIN CERTIFICATE-----\n\(b64)\n-----END CERTIFICATE-----\n".utf8).write(to: pem)

        func fetch(_ path: String, _ args: [String] = []) throws -> String {
            let curl = Process()
            curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            curl.arguments = ["-q", "-sS", "--http1.1", "--max-time", "8", "--noproxy", "*",
                              "--cacert", pem.path, "-i", config.url + path] + args
            let stdout = Pipe()
            curl.standardOutput = stdout
            try curl.run()
            let out = stdout.fileHandleForReading.readDataToEndOfFile()
            curl.waitUntilExit()
            guard curl.terminationStatus == 0 else { throw LANHTTPS.Failure("curl failed (\(curl.terminationStatus))") }
            return String(decoding: out, as: UTF8.self)
        }

        let json = ["-d", #"{"token":"ABC123"}"#]
        let bad = try fetch("/api/auth", json + ["-H", "Origin: http://\(config.authority)"])
        XCTAssertTrue(bad.contains(" 403 "))
        let ok = try fetch("/api/auth", json + ["-H", "Origin: \(config.url)"])
        XCTAssertTrue(ok.contains(" 200 "))
        let opaque = try XCTUnwrap(ok.components(separatedBy: "__Host-tr_direct=").dropFirst().first?.components(separatedBy: ";").first)
        XCTAssertEqual(opaque.count, 64)
        XCTAssertTrue(ok.contains("Secure; HttpOnly"))
        let stale = try fetch("/api/status", ["-b", "tr_direct=ABC123"])
        XCTAssertTrue(stale.contains(" 401 "))
        let status = try fetch("/api/status", ["-b", "__Host-tr_direct=" + opaque])
        XCTAssertTrue(status.contains(" 200 "))
        XCTAssertTrue(try fetch("/", ["-H", "Host: invalid.test"]).contains(" 403 "))
        try await server.configureDirect(DirectNetworkConfig())
        XCTAssertThrowsError(try fetch("/"))
    }

    func testGatewayNetworkPolicy() throws {
        for name in ["utun2", "lo0", "bridge100", "awdl0", "en"] {
            XCTAssertNil(GatewayAddress.candidate(name: name, ip: "10.0.0.4", mask: 0xffffff00, router: "-"))
        }
        for ip in ["8.8.8.8","100.64.0.1","127.0.0.1","172.32.0.1","192.169.1.1","::1"] {
            XCTAssertNil(GatewayAddress.candidate(name: "en0", ip: ip, mask: 0xffffff00, router: "-"))
        }
        let a = try XCTUnwrap(GatewayAddress.candidate(name: "en1", ip: "192.168.10.4", mask: 0xfffffc00, router: "-"))
        let alias = try XCTUnwrap(GatewayAddress.candidate(name: "en1", ip: "192.168.10.5", mask: .max, router: "-"))
        XCTAssertTrue(GatewayAddress.resolveAliases([alias]).isEmpty)
        XCTAssertEqual(GatewayAddress.resolveAliases([a, alias]).last?.cidr, "192.168.10.5/22")
        XCTAssertTrue(a.contains("192.168.8.3"))
        XCTAssertFalse(a.contains("192.168.12.3"))
        let options = GatewayOptions(port: 7445, only: true, networks: [a.network], identity: UUID())
        let plan = GatewayPlan(options: options, addresses: [a], hostname: "mini.local")
        XCTAssertTrue(plan.accepts(host: "mini.local:7445", address: a.ip, peer: "192.168.9.5"))
        XCTAssertFalse(plan.accepts(host: "192.168.11.2:7445", address: a.ip, peer: "192.168.9.5"))
        XCTAssertFalse(plan.accepts(host: "mini.local:7445", address: a.ip, peer: "10.0.0.5"))
        XCTAssertFalse(plan.accepts(host: "mini.local:7444", address: a.ip, peer: "192.168.9.5"))
    }

    func testGatewayRollbackRetainsRestrictions() {
        let old = GatewayOptions(port: 7445, only: false, networks: ["wifi", "lan"], identity: UUID())
        var candidate = old
        candidate.networks = ["lan", "new"]
        candidate.only = true
        candidate.port = 7446
        candidate.identity = UUID()
        let fallback = GatewayNetworkPolicy.rollback(from: old, to: candidate)
        XCTAssertEqual(fallback?.identity, old.identity)
        XCTAssertEqual(fallback?.port, 7445)
        XCTAssertEqual(fallback?.only, true)
        XCTAssertEqual(fallback?.networks, ["lan"])
        XCTAssertEqual(GatewayNetworkPolicy.rollback(from: fallback, to: old), fallback)
        XCTAssertEqual(GatewayNetworkPolicy.rollback(from: old, to: nil), old)
    }

    func testScopedRevocationAndInvitationExpiry() throws {
        let manager = DirectSessionManager()
        let origin = "https://192.168.1.5:7445"
        let now = Date()
        let identity = UUID()
        let scope = DirectAccess(transport: .gateway, address: "192.168.1.5", network: "home", identity: identity, authID: nil)
        let moved = DirectAccess(transport: .gateway, address: scope.address, network: "office", identity: identity, authID: nil)
        let ticket = try XCTUnwrap(manager.invitation(for: origin, access: scope, now: now))
        XCTAssertFalse(manager.redeem(ticket, origin: origin, access: moved, now: now))
        let copy = try XCTUnwrap(manager.invitation(for: origin, access: scope, copy: true, now: now.addingTimeInterval(119)))
        XCTAssertNotEqual(ticket, copy)
        XCTAssertTrue(manager.redeem(copy, origin: origin, access: scope, now: now.addingTimeInterval(121)))
        XCTAssertFalse(manager.redeem(copy, origin: origin, access: scope, now: now.addingTimeInterval(122)))
        let card = DirectNetworkInterface(name: "en0", address: "192.168.1.5", label: "LAN", httpsPort: 7445, invitation: ticket)
        XCTAssertEqual(card.share(port: 7444, token: "ABC123", qr: true), origin + "/invite/" + ticket)
        XCTAssertEqual(card.share(port: 7444, token: "ABC123"), origin + "/invite/" + ticket)
        XCTAssertFalse(manager.redeem(ticket, origin: origin + "0", access: scope, now: now))
        XCTAssertFalse(manager.redeem(ticket, origin: origin, access: scope, now: now.addingTimeInterval(121)))
        let row = GatewayAddress(name: "en0", ip: "192.168.1.5", prefix: 24, network: "home")
        var opts = GatewayOptions(port: 7445, only: false, networks: ["home", "office"], identity: identity)
        let peer = "192.168.1.2"
        func access(_ t: DirectTransport) -> DirectAccess {
            DirectAccess(transport: t, address: row.ip, network: row.network, identity: opts.identity, authID: nil)
        }
        func login(_ t: DirectTransport) throws -> DirectAccess {
            let key = try XCTUnwrap(manager.create(access: access(t), peer: peer))
            XCTAssertNil(manager.authenticated(key, access: access(t), peer: "192.168.1.8"))
            return try XCTUnwrap(manager.authenticated(key, access: access(t), peer: peer))
        }
        let secure = try login(.gateway), plain = try login(.http)
        opts.only = true
        let plan = GatewayPlan(options: opts, addresses: [row], hostname: "")
        manager.reconcile(plan)
        XCTAssertTrue(secure.canContinue(plan: plan, validIDs: manager.validIDs()))
        XCTAssertFalse(plain.canContinue(plan: plan, validIDs: manager.validIDs()))
        XCTAssertEqual(manager.invitation(for: origin, access: scope), ticket)
        let office = GatewayAddress(name: row.name, ip: row.ip, prefix: row.prefix, network: "office")
        manager.reconcile(GatewayPlan(options: opts, addresses: [office], hostname: ""))
        XCTAssertFalse(manager.redeem(ticket, origin: origin, access: scope))
        XCTAssertFalse(secure.canContinue(plan: plan, validIDs: manager.validIDs()))
    }

    func testIdleDeadlineIsPerLogin() throws {
        final class Clock: @unchecked Sendable { var now = ContinuousClock.now }
        let clock = Clock()
        let manager = DirectSessionManager(clock: { clock.now })
        manager.configure(IdlePolicy(minutes: 5, warn: true))
        let access = DirectAccess(transport: .http, address: "127.0.0.1", network: "", identity: nil, authID: nil)
        func login() throws -> UUID {
            let key = try XCTUnwrap(manager.create(access: access, peer: "client"))
            return try XCTUnwrap(manager.authenticated(key, access: access, peer: "client")?.authID)
        }
        let first = try login(), second = try login()
        clock.now = clock.now.advanced(by: .seconds(270))
        XCTAssertEqual(manager.lease(first)?.seconds, 30)
        XCTAssertTrue(manager.activity(second))
        clock.now = clock.now.advanced(by: .seconds(30))
        XCTAssertFalse(manager.activity(first))
        XCTAssertNil(manager.lease(first))
        XCTAssertEqual(manager.validIDs(), Set([second]))
        manager.configure(IdlePolicy(minutes: 0, warn: false))
        clock.now = clock.now.advanced(by: .seconds(600))
        XCTAssertNotNil(manager.lease(second))
        manager.revoke(second)
        XCTAssertNil(manager.lease(second))
    }

    func testCustomStorageIsNotALegacyBearer() throws {
        let url = root.appendingPathComponent("passcode-settings.json")
        for enabled in [false, true] {
            let config = DirectNetworkConfig(enabled: enabled, port: 7444, token: "tr-argon2id-v1:opaque")
            try SettingsStore.saveDirectNetwork(config, to: url)
            XCTAssertEqual(SettingsStore.loadDirectNetwork(from: url), config)
            XCTAssertEqual(config.dictionary["token"] as? String, "")
            XCTAssertEqual(config.dictionary["enabled"] as? Bool, false)
        }
        let legacy = DirectNetworkConfig(enabled: true, port: 7444, token: "ABC123")
        try SettingsStore.saveDirectNetwork(legacy, to: url)
        XCTAssertEqual(SettingsStore.loadDirectNetwork(from: url), legacy)
        XCTAssertNil(legacy.dictionary["passcodeVerifier"])
    }

    func testCustomPINAndLimits() async throws {
        XCTAssertFalse(DirectNetworkConfig.validNewCode("123"))
        XCTAssertFalse(DirectNetworkConfig.validNewCode(String(repeating: "a", count: 129)))
        XCTAssertTrue(DirectNetworkConfig.validNewCode("0123"))
        guard ProcessInfo.processInfo.environment["TR_GATEWAY_TEST_BINARY"] != nil else { throw XCTSkip("Native helper required") }
        let record = try await AccessCode.shared.process("0123")
        XCTAssertTrue(record.hasPrefix("tr-argon2id-v1:"))
        let ok = try await AccessCode.shared.process("0123", against: record)
        let bad = try await AccessCode.shared.process("0124", against: record)
        XCTAssertEqual(ok, "ok")
        XCTAssertEqual(bad, "")
    }

    func testCaddyThroughSwift() async throws {
        guard let path = ProcessInfo.processInfo.environment["TR_GATEWAY_TEST_BINARY"] else {
            throw XCTSkip("Build the native Go helper first")
        }
        let binary = URL(fileURLWithPath: path)
        let direct = DirectNetworkConfig(enabled: true, port: try unusedPort(), token: "ABC123")
        try await server.configureDirect(direct, httpEnabled: false)
        XCTAssertThrowsError(try request("/", on: direct.port))
        let address = GatewayAddress(name: "test", ip: "127.0.0.1", prefix: 8, network: "test")
        let options = GatewayOptions(port: try unusedPort(), only: true, networks: ["test"], identity: UUID())
        let plan = GatewayPlan(options: options, addresses: [address], hostname: "mini.local")
        // Seed the old CA with the real helper, then use only its migrated
        // file key for the rest of this test, including backup restoration.
        let id = options.identity, home = try XCTUnwrap(root)
        let keyFile = GatewayKeyFile(home: home, id: id)
        defer {
            UserDefaults.standard.removeObject(forKey: GatewayVault.pinKey(id))
            UserDefaults.standard.removeObject(forKey: keyFile.marker)
        }
        let vault = GatewayVault(directory: home.appendingPathComponent("Gateway/" + id.uuidString),
                                 key: Data(repeating: 10, count: 32))
        let cert = try await server.startGateway(plan, vault: vault, binary: binary)
        await server.stopGateway()
        UserDefaults.standard.set(Data(SHA256.hash(data: cert)), forKey: GatewayVault.pinKey(id))
        let migration = GatewayCertificateManager { identity, create, interactive in
            try GatewayVault.load(identity, createKey: create, interactive: interactive, home: home) { _, _ in vault.key }
        }
        let old = try await migration.unlock(id, interactive: true)
        let status = try await server.updateGateway(plan, vault: old, binary: binary)
        XCTAssertEqual(status.root, cert)
        try await migration.pin(status.root, id: id, backup: status.backup)
        await migration.lock()
        let pinned = try GatewayVault.load(id, createKey: false, interactive: false, home: home) { _, _ in
            XCTFail("The migrated gateway must reopen without the keychain")
            throw LANHTTPS.Failure("keychain-error")
        }
        let verified = try pinned.check(restore: false, binary: binary)
        XCTAssertEqual(verified.error, "")
        XCTAssertEqual(verified.backup, "ready")
        await server.stopGateway()
        try FileManager.default.removeItem(at: pinned.directory)
        XCTAssertEqual(try pinned.check(restore: false, binary: binary).error, "missing-root")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pinned.directory.path))
        XCTAssertEqual(try pinned.check(restore: true, binary: binary).error, "")
        await server.stageIdentity(options.identity)
        let restored = try await server.startGateway(plan, vault: pinned, binary: binary)
        XCTAssertEqual(cert, restored)
        let config = LANHTTPS(host: address.ip, port: options.port, certificates: [cert])
        let pem = root.appendingPathComponent("public.pem")
        let b64 = config.certificates[0].base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        try Data("-----BEGIN CERTIFICATE-----\n\(b64)\n-----END CERTIFICATE-----\n".utf8).write(to: pem)

        func fetch(_ path: String, _ args: [String] = []) throws -> String {
            let curl = Process()
            curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            curl.arguments = ["-q", "-sS", "--http1.1", "--max-time", "8", "--noproxy", "*",
                              "--cacert", pem.path, "-i", config.url + path] + args
            let stdout = Pipe()
            curl.standardOutput = stdout
            try curl.run()
            let out = stdout.fileHandleForReading.readDataToEndOfFile()
            curl.waitUntilExit()
            guard curl.terminationStatus == 0 else { throw LANHTTPS.Failure("curl failed (\(curl.terminationStatus))") }
            return String(decoding: out, as: UTF8.self)
        }

        XCTAssertTrue(try fetch("/").contains(" 403 "))
        await server.stageIdentity(nil)
        let json = ["-d", #"{"token":"ABC123"}"#]
        let bad = try fetch("/api/auth", json + ["-H", "Origin: http://\(config.authority)"])
        XCTAssertTrue(bad.contains(" 403 "))
        let ok = try fetch("/api/auth", json + ["-H", "Origin: \(config.url)"])
        XCTAssertTrue(ok.contains(" 200 "))
        let value = try XCTUnwrap(ok.components(separatedBy: "__Host-tr_gateway=").dropFirst().first?.components(separatedBy: ";").first)
        XCTAssertEqual(value.count, 64)
        XCTAssertTrue(ok.contains("Secure; HttpOnly"))
        XCTAssertFalse(ok.contains("ABC123"))
        let cookie = ["-b", "__Host-tr_gateway=" + value]
        let state = try fetch("/api/status", cookie + ["-H", "X-TailRemote-Local: forged", "-H", "X-Forwarded-For: 10.0.0.8"])
        XCTAssertTrue(state.contains(" 200 "))
        XCTAssertTrue(state.contains(#""local":false"#))
        XCTAssertTrue(state.contains(#""direct":true"#))
        XCTAssertTrue(state.contains(#""client":"127.0.0.1""#))
        XCTAssertTrue(state.contains(#""media":"127.0.0.1""#))
        let updated = GatewayPlan(options: options, addresses: [address], hostname: "renamed.local")
        let sameRoot = try await server.startGateway(updated, vault: pinned, binary: binary)
        XCTAssertEqual(cert, sameRoot)
        XCTAssertTrue(try fetch("/api/status", cookie).contains(" 200 "))
        let scope = DirectAccess(transport: .gateway, address: address.ip, network: address.network, identity: options.identity, authID: nil)
        let ticket = try XCTUnwrap(server.directSessions.invitation(for: config.url, access: scope))
        let link = "/invite/" + ticket
        let confirm = ["-H", "Origin: \(config.url)", "-d", "login=none"]
        for _ in 0..<2 {
            let preview = try fetch(link)
            XCTAssertTrue(preview.contains(" 200 "))
            XCTAssertTrue(preview.contains("method=\"post\""))
            XCTAssertFalse(preview.lowercased().contains("set-cookie:"))
        }
        XCTAssertTrue(try fetch(link, ["-d", "login=none"]).contains(" 403 "))
        XCTAssertTrue(try fetch(link, cookie + confirm).contains(" 403 "))
        XCTAssertTrue(try fetch(link, confirm).contains(" 303 "))
        XCTAssertTrue(try fetch(link, confirm).contains(" 403 "))
        XCTAssertTrue(try fetch("/invite/" + ticket).contains(" 403 "))
        try await server.configureDirect(direct, httpEnabled: true, useGateway: true)
        let plain = try request("/t/ABC123", on: direct.port)
        XCTAssertEqual(plain.status, 403, "HTTPS-only policy must reject HTTP even if a listener exists")
        var dual = options
        dual.only = false
        await server.stageHTTP(options)
        _ = try await server.startGateway(GatewayPlan(options: dual, addresses: [address], hostname: "renamed.local"), vault: pinned, binary: binary)
        XCTAssertEqual(try request("/t/ABC123", on: direct.port).status, 403)
        await server.stageHTTP(nil)
        XCTAssertEqual(try request("/t/ABC123", on: direct.port).status, 302)
        XCTAssertEqual(try request("/", host: "127.0.0.1", headers: ["X-Forwarded-For": "192.0.2.1"], on: direct.port).status, 200)
        for _ in 0..<6 {
            XCTAssertTrue(try fetch("/api/status", ["-b", "__Host-tr_gateway=ABC123"]).contains(" 401 "))
        }
        XCTAssertTrue(try fetch("/api/peers", cookie).contains(" 403 "))
        XCTAssertTrue(try fetch("/t/ABC123").contains(" 302 "))
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: direct.port, token: "ABC124"), httpEnabled: false)
        XCTAssertTrue(try fetch("/api/status", cookie).contains(" 401 "))
        let record = try await AccessCode.shared.process("0123")
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: direct.port, token: record), httpEnabled: false)
        XCTAssertFalse(try fetch("/t/0123").contains(" 302 "))
        let args = ["-H", "Origin: \(config.url)"]
        let pinLogin = try fetch("/api/auth", ["-d", #"{"token":"0123"}"#] + args)
        XCTAssertTrue(pinLogin.contains(" 200 "))
        let sessionKey = try XCTUnwrap(pinLogin.components(separatedBy: "__Host-tr_gateway=").dropFirst().first?.components(separatedBy: ";").first)
        XCTAssertNotEqual(sessionKey, record)
        let logged = ["-b", "__Host-tr_gateway=" + sessionKey]
        let initialLease = try fetch("/api/session-lease", logged)
        XCTAssertTrue(initialLease.contains(" 200 "))
        XCTAssertTrue(initialLease.contains(#""grace":0"#))
        XCTAssertTrue(initialLease.contains(#""recovery":"#))
        let staleOffer = try fetch("/api/offer", logged + args + ["-H", "X-Login-ID: outdated", "-d", "{}"])
        XCTAssertTrue(staleOffer.contains("direct-ended"))
        XCTAssertTrue(try fetch("/api/session-lock", logged + args + ["-X","POST"]).contains(" 204 "))
        XCTAssertTrue(try fetch("/api/status", logged).contains("direct-locked"))
        let unlocked = try fetch("/api/auth", logged + args + ["-d",
            #"{"token":"0123","unlock":true,"unlockAttempt":"0123456789abcdef0123456789abcdef"}"#])
        XCTAssertTrue(unlocked.contains(" 200 "))
        let renewed = try XCTUnwrap(unlocked.components(separatedBy: "__Host-tr_gateway=").dropFirst().first?.components(separatedBy: ";").first)
        XCTAssertNotEqual(renewed, sessionKey)
        let rotatedState = try fetch("/api/session-state", ["-b", "__Host-tr_gateway=" + renewed] + args + ["-X", "POST"])
        XCTAssertTrue(rotatedState.contains("0123456789abcdef0123456789abcdef"))
        let staleStatus = try fetch("/api/status", ["-b", "__Host-tr_gateway=" + renewed, "-H", "X-Login-ID: old"])
        XCTAssertTrue(staleStatus.contains("direct-ended"))
        XCTAssertTrue(try fetch("/api/status", logged).contains(" 401 "))
        XCTAssertTrue(try fetch("/api/status", ["-b", "__Host-tr_gateway=" + renewed]).contains(" 200 "))
        var exclusive = dual
        exclusive.only = true
        _ = try await server.startGateway(GatewayPlan(options: exclusive, addresses: [address], hostname: "renamed.local"), vault: pinned, binary: binary)
        let manager = server.directSessions
        let generated = await server.issueTemporary(mode: .single, seconds: 600, revision: manager.issueRevision)
        XCTAssertTrue(generated)
        let temporary = try XCTUnwrap(manager.pendingCode()?.code)
        let guestArgs = args + ["-d", "{\"token\":\"\(temporary)\"}"]
        let guest = try fetch("/api/auth", guestArgs)
        let guestKey = try XCTUnwrap(guest.components(separatedBy: "__Host-tr_gateway=").dropFirst().first?.components(separatedBy: ";").first)
        let guestLogin = ["-b", "__Host-tr_gateway=" + guestKey]
        XCTAssertNil(manager.pendingCode())
        XCTAssertTrue(try fetch("/api/auth", guestArgs).contains(" 401 "))
        XCTAssertTrue(try fetch("/api/session-lock", guestLogin + args + ["-X", "POST"]).contains(" 204 "))
        XCTAssertTrue(try fetch("/api/session-state", guestLogin + args + ["-X", "POST"]).contains("temporary"))
        let unlockArgs = args + ["-d", "{\"token\":\"\(temporary)\",\"unlock\":true}"]
        XCTAssertTrue(try fetch("/api/auth", unlockArgs).contains(" 401 "))
        let guestUnlock = try fetch("/api/auth", guestLogin + unlockArgs)
        let finalKey = try XCTUnwrap(guestUnlock.components(separatedBy: "__Host-tr_gateway=").dropFirst().first?.components(separatedBy: ";").first)
        XCTAssertNotEqual(guestKey, finalKey)
        let finalLogin = ["-b", "__Host-tr_gateway=" + finalKey]
        XCTAssertTrue(try fetch("/api/session-logout", finalLogin + ["-X", "POST"]).contains(" 403 "))
        XCTAssertTrue(try fetch("/api/session-logout", finalLogin + args + ["-X", "POST"]).contains(" 204 "))
        XCTAssertTrue(try fetch("/api/status", finalLogin).contains(" 401 "))
        let rotateOK = await server.issueTemporary(mode: .rotating, seconds: 600, revision: manager.issueRevision)
        XCTAssertTrue(rotateOK)
        let original = try XCTUnwrap(manager.pendingCode()?.code)
        let rotation = try fetch("/api/auth", args + ["-d", "{\"token\":\"\(original)\"}"])
        XCTAssertTrue(rotation.contains(" 200 "))
        for _ in 0..<100 {
            if manager.pendingCode() != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let replacement = try XCTUnwrap(manager.pendingCode())
        XCTAssertNotEqual(replacement.code, original)
        XCTAssertEqual(replacement.mode, .rotating)
        let oldTab = ["-b", "__Host-tr_gateway=" + renewed, "-H", "X-Login-ID: stale", "-X", "POST"]
        XCTAssertTrue(try fetch("/api/session-logout", oldTab + args).contains(" 401 "))
        XCTAssertTrue(try fetch("/api/status", ["-b", "__Host-tr_gateway=" + renewed]).contains(" 200 "))
        for _ in 0..<5 {
            XCTAssertTrue(try fetch("/api/auth", ["-d", #"{"token":"1111"}"#] + args).contains(" 401 "))
        }
        XCTAssertTrue(try fetch("/api/auth", ["-d", #"{"token":"0123"}"#] + args).contains(" 429 "))
        try await server.configureDirect(DirectNetworkConfig())
        let ready = await server.gatewayIsReady(plan)
        XCTAssertFalse(ready)
        try await server.configureDirect(direct)
        XCTAssertEqual(try request("/t/ABC123", on: direct.port).status, 302)
    }

    private func request(
        _ path: String,
        method: String = "GET",
        host: String = "127.0.0.1",
        headers: [String: String] = [:],
        body: Data = Data(),
        on port: UInt16
    ) throws -> WireResponse {
        let client = try TCPClient(host: host, port: port)
        var lines = ["\(method) \(path) HTTP/1.1", "Host: \(host):\(port)", "Connection: close"]
        for (k, v) in headers { lines.append("\(k): \(v)") }
        if !body.isEmpty { lines.append("Content-Length: \(body.count)") }
        try client.write(lines.joined(separator: "\r\n") + "\r\n\r\n")
        if !body.isEmpty { try client.write(body) }
        return try client.response()
    }

    func testShortTokenGenerationAndURLHelpers() {
        let alphabet = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        for _ in 0..<64 {
            let tok = DirectNetworkConfig.generateToken()
            XCTAssertEqual(tok.count, 6)
            XCTAssertTrue(tok.allSatisfy { alphabet.contains($0) }, "invalid char in \(tok)")
            XCTAssertTrue(DirectNetworkConfig.isShortToken(tok))
        }

        XCTAssertEqual(
            DirectNetwork.shareURL(ip: "192.168.100.100", port: 7444, token: "A3K9M7"),
            "http://192.168.100.100:7444/t/A3K9M7"
        )
        XCTAssertEqual(
            DirectNetwork.qrURL(ip: "192.168.100.100", port: 7444, token: "A3K9M7"),
            "HTTP://192.168.100.100:7444/T/A3K9M7"
        )

        let legacy = "0123456789abcdef0123456789abcdef"
        XCTAssertFalse(DirectNetworkConfig.isShortToken(legacy))
        XCTAssertEqual(
            DirectNetwork.shareURL(ip: "192.168.1.42", port: 7444, token: legacy),
            "http://192.168.1.42:7444/?token=\(legacy)"
        )
        XCTAssertEqual(
            DirectNetwork.qrURL(ip: "192.168.1.42", port: 7444, token: legacy),
            "http://192.168.1.42:7444/?token=\(legacy)"
        )
    }

    func testCoreImageQRProducesVersion2ForShortLANURL() {
        let qrURL = DirectNetwork.qrURL(ip: "192.168.100.100", port: 7444, token: "A3K9M7")
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(qrURL.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else {
            return XCTFail("CIFilter.qrCodeGenerator returned nil")
        }
        // CoreImage includes a 1-module quiet zone around the 25x25 Version 2 matrix -> 27x27.
        XCTAssertEqual(Int(output.extent.width), 27)
        XCTAssertEqual(Int(output.extent.height), 27)
    }

    func testShortPathBootstrapAndCrockfordNormalization() async throws {
        let directPort = try unusedPort()
        let token = "A0K1M7"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))
        let directOrigin = "http://127.0.0.1:\(directPort)"

        // GET /T/<token> sets HttpOnly cookie and 302 redirects to /
        let upper = try request("/T/\(token)", on: directPort)
        XCTAssertEqual(upper.status, 302)
        XCTAssertEqual(upper.headers["location"], "/")
        XCTAssertEqual(upper.headers["referrer-policy"], "no-referrer")
        let upperCookie = upper.headers["set-cookie"] ?? ""
        XCTAssertTrue(upperCookie.hasPrefix("tr_direct="))
        XCTAssertFalse(upperCookie.hasPrefix("tr_direct=" + token + ";"))
        XCTAssertTrue(upperCookie.contains("Max-Age=86400"))
        XCTAssertTrue(upperCookie.contains("HttpOnly"))

        // GET /t/<normalized> (lowercase + hyphen + o->0, l->1) sets canonical cookie and 302 redirects to /
        let lower = try request("/t/ao-klm7", on: directPort)
        XCTAssertEqual(lower.status, 302)
        XCTAssertEqual(lower.headers["location"], "/")
        XCTAssertTrue((lower.headers["set-cookie"] ?? "").hasPrefix("tr_direct="))

        // POST /api/auth accepts normalized Crockford input (spaces, hyphen, o->0, i/l->1)
        for variant in ["a0k-1m7", " aok im7 ", "AOKLM7", "a0k1m7"] {
            let auth = try request(
                "/api/auth",
                method: "POST",
                headers: ["Origin": directOrigin],
                body: Data("{\"token\":\"\(variant)\"}".utf8),
                on: directPort
            )
            XCTAssertEqual(auth.status, 200, "variant \(variant) should authenticate")
            XCTAssertTrue((auth.headers["set-cookie"] ?? "").hasPrefix("tr_direct="))
        }

        // Resulting cookie authenticates /api/state
        let state = try request("/api/state", headers: ["Cookie": upperCookie.components(separatedBy: ";")[0]], on: directPort)
        XCTAssertEqual(state.status, 200)
        XCTAssertEqual(state.json["direct"] as? Bool, true)
    }

    func testLegacyHexTokenRemainsExactAndCompatible() async throws {
        let directPort = try unusedPort()
        let legacy = "0123456789abcdef0123456789abcdef"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: legacy))
        let directOrigin = "http://127.0.0.1:\(directPort)"

        let bootstrap = try request("/?token=\(legacy)", on: directPort)
        XCTAssertEqual(bootstrap.status, 200)
        XCTAssertTrue((bootstrap.headers["set-cookie"] ?? "").hasPrefix("tr_direct="))

        // Legacy tokens must NOT be Crockford-normalized (uppercase/hyphenated should fail).
        let wrong = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": directOrigin],
            body: Data("{\"token\":\"\(legacy.uppercased())\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(wrong.status, 401)
    }

    func testRateLimitReturns429WithRetryAfterAndResetsOnRotationOrSuccess() async throws {
        let directPort = try unusedPort()
        let token = "A3K9M7"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))
        let directOrigin = "http://127.0.0.1:\(directPort)"

        // 4 wrong attempts + 1 success clears failure state
        for _ in 0..<4 {
            let r = try request(
                "/api/auth",
                method: "POST",
                headers: ["Origin": directOrigin],
                body: Data("{\"token\":\"ZZZZZZ\"}".utf8),
                on: directPort
            )
            XCTAssertEqual(r.status, 401)
        }
        let ok = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": directOrigin],
            body: Data("{\"token\":\"a3k-9m7\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(ok.status, 200)

        // 5 consecutive wrong attempts across /api/auth and /T/ trigger 429 with Retry-After
        for i in 0..<5 {
            if i < 3 {
                let r = try request(
                    "/api/auth",
                    method: "POST",
                    headers: ["Origin": directOrigin],
                    body: Data("{\"token\":\"WRONG1\"}".utf8),
                    on: directPort
                )
                XCTAssertEqual(r.status, 401)
            } else {
                let r = try request("/T/WRONG2", on: directPort)
                XCTAssertEqual(r.status, 302)
                XCTAssertNil(r.headers["set-cookie"])
            }
        }

        let limitedAuth = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": directOrigin],
            body: Data("{\"token\":\"\(token)\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(limitedAuth.status, 429)
        let retryAfter = Int(limitedAuth.headers["retry-after"] ?? "") ?? 0
        XCTAssertTrue((1...60).contains(retryAfter), "expected Retry-After in 1...60, got \(retryAfter)")

        let limitedPath = try request("/T/\(token)", on: directPort)
        XCTAssertEqual(limitedPath.status, 429)
        XCTAssertNotNil(limitedPath.headers["retry-after"])

        // Token rotation clears rate-limit state immediately
        let rotated = "B4M8N2"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: rotated))
        let afterRotate = try request("/T/\(rotated)", on: directPort)
        XCTAssertEqual(afterRotate.status, 302)
        XCTAssertTrue((afterRotate.headers["set-cookie"] ?? "").hasPrefix("tr_direct="))
    }

    func testPerIPRateLimitIsolationAcrossDistinctClientIPs() async throws {
        guard let altIP = DirectNetwork.interfaces().first(where: { $0.address != "127.0.0.1" })?.address else {
            throw XCTSkip("No secondary IPv4 interface available to test distinct client IPs")
        }
        let directPort = try unusedPort()
        let token = "C5N7P3"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))

        let alt = try XCTUnwrap(request("/T/\(token)", host: altIP, on: directPort).headers["set-cookie"]?.components(separatedBy: ";").first)
        // 5 failures from 127.0.0.1 rate-limit 127.0.0.1 only.
        for _ in 0..<5 {
            let r = try request("/T/WRONG1", host: "127.0.0.1", on: directPort)
            XCTAssertEqual(r.status, 302)
            XCTAssertNil(r.headers["set-cookie"])
        }

        let limitedSelf = try request("/T/\(token)", host: "127.0.0.1", on: directPort)
        XCTAssertEqual(limitedSelf.status, 429)
        let retryAfter = Int(limitedSelf.headers["retry-after"] ?? "") ?? 0
        XCTAssertTrue((1...60).contains(retryAfter))

        // Offending IP is also blocked during cooldown even with the valid cookie.
        let limitedSelfCookie = try request("/api/state", host: "127.0.0.1", headers: ["Cookie": "tr_direct=\(token)"], on: directPort)
        XCTAssertEqual(limitedSelfCookie.status, 429)

        // Distinct client IP with a valid cookie or fresh login is unaffected.
        let okAltCookie = try request("/api/state", host: altIP, headers: ["Cookie": alt], on: directPort)
        XCTAssertEqual(okAltCookie.status, 200)
        let okAlt = try request("/T/\(token)", host: altIP, on: directPort)
        XCTAssertEqual(okAlt.status, 302)
        XCTAssertTrue((okAlt.headers["set-cookie"] ?? "").hasPrefix("tr_direct="))
    }

    func testCookieGuessesTriggerRateLimitAndBlockEvenValidCookieDuringCooldown() async throws {
        let directPort = try unusedPort()
        let token = "D6P8R4"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))

        // First 4 wrong cookie guesses return 401 and clear the stale cookie.
        for i in 1...4 {
            let r = try request("/api/status", headers: ["Cookie": "tr_direct=BAD00\(i)"], on: directPort)
            XCTAssertEqual(r.status, 401)
            let sc = r.headers["set-cookie"] ?? ""
            XCTAssertTrue(sc.contains("tr_direct=;"), "stale cookie should be cleared on 401, got: \(sc)")
            XCTAssertTrue(sc.contains("Max-Age=0"), "stale cookie clear should include Max-Age=0, got: \(sc)")
        }

        // 5th wrong cookie guess trips the threshold and returns 429 with Retry-After + cookie clear.
        let fifth = try request("/api/status", headers: ["Cookie": "tr_direct=BAD005"], on: directPort)
        XCTAssertEqual(fifth.status, 429)
        let retryFifth = Int(fifth.headers["retry-after"] ?? "") ?? 0
        XCTAssertTrue((1...60).contains(retryFifth))
        XCTAssertTrue((fifth.headers["set-cookie"] ?? "").contains("Max-Age=0"))

        // 6th request from the same IP carrying the valid cookie is also rejected with 429 during cooldown.
        let validDuringCooldown = try request("/api/status", headers: ["Cookie": "tr_direct=\(token)"], on: directPort)
        XCTAssertEqual(validDuringCooldown.status, 429)
        let retrySixth = Int(validDuringCooldown.headers["retry-after"] ?? "") ?? 0
        XCTAssertTrue((1...60).contains(retrySixth))

        // Unauthenticated GET / with NO cookie still loads the login page normally.
        let loginPage = try request("/", on: directPort)
        XCTAssertEqual(loginPage.status, 200)
    }

    func testSettingsStoreEnforcesAndRepairsPrivatePermissions() throws {
        let dir = root.appendingPathComponent("settings-acl", isDirectory: true)
        let file = dir.appendingPathComponent("settings.json")
        try SettingsStore.saveDirectNetwork(DirectNetworkConfig(enabled: true, port: 7444, token: "A3K9M7"), to: file)

        var dst = stat()
        var fst = stat()
        XCTAssertEqual(Darwin.lstat(dir.path, &dst), 0)
        XCTAssertEqual(dst.st_mode & 0o777, 0o700)
        XCTAssertEqual(Darwin.lstat(file.path, &fst), 0)
        XCTAssertEqual(fst.st_mode & 0o777, 0o600)

        // Loosen permissions and verify load repairs both dir and file modes.
        XCTAssertEqual(Darwin.chmod(dir.path, 0o755), 0)
        XCTAssertEqual(Darwin.chmod(file.path, 0o644), 0)
        let loaded = SettingsStore.loadDirectNetwork(from: file)
        XCTAssertEqual(loaded.token, "A3K9M7")
        XCTAssertEqual(Darwin.lstat(dir.path, &dst), 0)
        XCTAssertEqual(dst.st_mode & 0o777, 0o700)
        XCTAssertEqual(Darwin.lstat(file.path, &fst), 0)
        XCTAssertEqual(fst.st_mode & 0o777, 0o600)
    }

    func testExcludedIPv4FiltersBenchmarkProxyRange() {
        for ip in ["127.0.0.1", "169.254.10.20", "198.18.0.1", "198.18.0.2", "198.19.0.1", "198.19.255.254"] {
            XCTAssertTrue(DirectNetwork.isExcludedIPv4(ip), "expected \(ip) to be excluded")
        }
        for ip in ["198.17.255.254", "198.20.0.1", "198.180.1.1", "192.168.1.42", "10.0.0.5", "172.16.0.5", "100.64.0.1"] {
            XCTAssertFalse(DirectNetwork.isExcludedIPv4(ip), "expected \(ip) to be allowed")
        }
    }

    func testResolveHostIPSupportsActiveLinkLocalWithoutDefaultLeak() {
        let lan = DirectNetworkInterface(name: "en0", address: "192.168.1.20", label: "LAN · 192.168.1.20")
        let llPrimary = DirectNetworkInterface(name: "en5", address: "169.254.10.20", label: "en5 · 169.254.10.20")
        let llAlt = DirectNetworkInterface(name: "en6", address: "169.254.88.5", label: "en6 · 169.254.88.5")

        // Explicit local 169.254.x.x Host header matches active local link-local interface
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.10.20:7444", clientIP: "169.254.42.9", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "[::ffff:169.254.10.20]:7444", clientIP: "::ffff:169.254.42.9", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.88.5:7444", clientIP: "169.254.42.9", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.88.5"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.10.20:7444", clientIP: "169.254.42.9", active: [], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )

        // Link-local peer with non-IP Host header resolves to local link-local interface (/24 preferred, then /16)
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "169.254.88.99", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.88.5"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "::ffff:169.254.88.99", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.88.5"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "169.254.42.9", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "169.254.42.9", active: [], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )

        // Spoofed/non-local 169.254.x.x Host header is rejected
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.99.99:7444", clientIP: "192.168.1.55", active: [lan], linkLocal: [llPrimary, llAlt]),
            "192.168.1.20"
        )
        XCTAssertNil(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.99.99:7444", clientIP: "192.168.1.55", active: [], linkLocal: [llPrimary, llAlt])
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.10.20:7444", clientIP: "192.168.1.55", active: [lan], linkLocal: []),
            "192.168.1.20"
        )

        // Normal non-link-local requests never fall back to link-local interfaces
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "192.168.1.20:7444", clientIP: "192.168.1.55", active: [lan], linkLocal: [llPrimary, llAlt]),
            "192.168.1.20"
        )
        XCTAssertNil(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "192.168.1.55", active: [], linkLocal: [llPrimary, llAlt])
        )
    }

    func testOccupiedPortRecoveryAllowsPortChangeWhileDisabled() async throws {
        // Hold an occupied port on INADDR_ANY so enabling Direct Network on it fails.
        let (fd, occupiedPort) = try reservePort()
        defer { Darwin.close(fd) }

        let token = "K4M9N2"
        do {
            try await server.configureDirect(DirectNetworkConfig(enabled: true, port: occupiedPort, token: token))
            XCTFail("expected occupied port to fail")
        } catch {
            // Expected bind failure
        }

        // Changing port while still disabled succeeds without binding.
        let freePort = try unusedPort()
        try await server.configureDirect(DirectNetworkConfig(enabled: false, port: freePort, token: token))

        // Enabling on the newly saved port succeeds.
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: freePort, token: token))
        let res = try request("/", on: freePort)
        XCTAssertEqual(res.status, 200)
    }

    func testFirstRunDirectNetworkDefaultDependsOnTailscaleInstallation() throws {
        let dir = root.appendingPathComponent("first-run-default", isDirectory: true)
        let file = dir.appendingPathComponent("settings.json")

        let unsetNoTS = SettingsStore.loadDirectNetwork(from: file, tailscaleInstalled: { false })
        XCTAssertTrue(unsetNoTS.enabled)
        XCTAssertEqual(unsetNoTS.port, DirectNetworkConfig.defaultPort)

        let unsetWithTS = SettingsStore.loadDirectNetwork(from: file, tailscaleInstalled: { true })
        XCTAssertFalse(unsetWithTS.enabled)
        XCTAssertEqual(unsetWithTS.port, DirectNetworkConfig.defaultPort)

        try SettingsStore.saveDirectNetwork(DirectNetworkConfig(enabled: false, port: 7444, token: "A3K9M7"), to: file)
        let explicitFalseNoTS = SettingsStore.loadDirectNetwork(from: file, tailscaleInstalled: { false })
        XCTAssertFalse(explicitFalseNoTS.enabled)
        XCTAssertEqual(explicitFalseNoTS.token, "A3K9M7")

        try Data("{\"directNetwork\":{\"enabled\":false}}".utf8).write(to: file)
        let partialFalseNoTS = SettingsStore.loadDirectNetwork(from: file, tailscaleInstalled: { false })
        XCTAssertFalse(partialFalseNoTS.enabled)
        XCTAssertEqual(partialFalseNoTS.port, DirectNetworkConfig.defaultPort)

        try SettingsStore.saveDirectNetwork(DirectNetworkConfig(enabled: true, port: 8444, token: "B4M7N9"), to: file)
        let explicitTrueWithTS = SettingsStore.loadDirectNetwork(from: file, tailscaleInstalled: { true })
        XCTAssertTrue(explicitTrueWithTS.enabled)
        XCTAssertEqual(explicitTrueWithTS.port, 8444)

        let missingBin = dir.appendingPathComponent("missing-tailscale").path
        XCTAssertFalse(TSAccess.isInstalled(candidates: [missingBin]))

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fakeBin = dir.appendingPathComponent("tailscale")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)
        XCTAssertTrue(TSAccess.isInstalled(candidates: [missingBin, fakeBin.path]))
    }
}
