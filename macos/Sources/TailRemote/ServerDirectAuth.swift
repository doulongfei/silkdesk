import Foundation

extension HostHTTPServer {
    private struct LoginScope {
        let access: DirectAccess
        let peer: String
        let device: String
        let cookie: String?
    }

    private static func deviceName(_ agent: String) -> String {
        let os = agent.contains("Windows") ? "Windows" : agent.contains("Android") ? "Android" :
            (agent.contains("iPhone") || agent.contains("iPad")) ? "iOS" : agent.contains("Macintosh") ? "Mac" : "Client"
        let browser = agent.contains("Edg/") ? "Edge" : agent.contains("Firefox/") ? "Firefox" :
            agent.contains("Chrome/") ? "Chrome" : agent.contains("Safari/") ? "Safari" : "Browser"
        return os + " · " + browser
    }

    // Mac UI and automatic rotation share the same policy. Never deliver
    // plaintext temporary codes through the HTTP control plane.
    func issueTemporary(mode: TemporaryMode, seconds: Int, revision: UUID) async -> Bool {
        guard directConfig.enabled, let plan = gatewayPlan, plan.options.only else { return false }
        let generation = directGeneration
        let value = TemporaryCodeManager.generate()
        if directConfig.protectedCode {
            let verifier = directConfig.fixedVerifier
            if !verifier.isEmpty {
                guard let result = try? await AccessCode.shared.process(value, against: verifier), result != "ok" else { return false }
            }
        } else if DirectNetworkConfig.tokenMatches(value, expected: directConfig.token) { return false }
        guard directGeneration == generation, gatewayPlan == plan, directConfig.enabled else { return false }
        return directSessions.issue(value, mode: mode, seconds: seconds, identity: plan.options.identity, revision: revision)
    }
    private func rotateTemporary(seconds: Int, revision: UUID, generation: UInt64) async {
        for attempt in 0..<3 {
            guard directGeneration == generation, directSessions.issueRevision == revision else { break }
            if await issueTemporary(mode: .rotating, seconds: seconds, revision: revision) { return }
            if attempt < 2 { try? await Task.sleep(for: .milliseconds(350)) }
        }
        directSessions.rotationFailed(revision)
    }

    private static let directCookieName = "tr_direct"
    private static let authWindowSeconds: TimeInterval = 60
    private static let authMaxFailures = 5
    private static let authMaxTrackedPeers = 256

    // MARK: - Direct Network (LAN / VPN) Handler

    func httpResponseDirect(to request: HTTPRequest, tlsAuthority: String? = nil, gateway: (peer: String, address: String)? = nil) async -> HostResponse {
        guard directConfig.enabled, !directConfig.token.isEmpty else {
            return .error("Direct Network is disabled.", status: 403)
        }
        if directConfig.protectedCode && gateway == nil {
            return .error("Use the approved HTTPS address.", status: 403)
        }
        let headers = request.headers
        guard headers["tailscale-funnel-request"] == nil,
              let host = headers["host"], !host.isEmpty else {
            return .error("Direct connection required.", status: 403)
        }

        // Protocol comes only from the accepting listener, never forwarded headers.
        let secure = tlsAuthority != nil
        if let tlsAuthority, host.lowercased() != tlsAuthority {
            return .error("Incorrect HTTPS host.", status: 403)
        }
        let origin = (secure ? "https://" : "http://") + host.lowercased()
        let peerIP = gateway?.peer ?? DirectNetwork.normalizeMappedIPv4(request.clientIP)
        // WebRTC must advertise the real interface even for Bonjour URLs.
        let transport: DirectTransport = gateway != nil ? .gateway : (secure ? .manualTLS : .http)
        let localIP = gateway?.address ?? request.localIP ?? ""
        var access = DirectAccess(transport: transport, address: localIP, network: "", identity: nil, authID: nil)
        if gatewaySelected || gateway != nil {
            guard let plan = gateway == nil ? httpPolicy : gatewayPlan, let row = plan.addresses.first(where: { $0.ip == localIP && $0.contains(peerIP) }),
                  // An IP can move between LAN and a tunnel before the next
                  // scheduled probe. The loopback integration fixture cannot move.
                  localIP == "127.0.0.1" || GatewayAddress.discover().contains(where: { $0.approved(by: plan.options) == row }),
                  transport == .gateway || (transport == .http && !plan.options.only && permitsHTTP(row) &&
                  (host.lowercased() == "\(localIP):\(directConfig.port)" ||
                   (!plan.hostname.isEmpty && host.lowercased() == "\(plan.hostname):\(directConfig.port)"))) else {
                return .error("Network not authorized.", status: 403)
            }
            access = DirectAccess(transport: transport, address: localIP, network: row.scope,
                                  identity: plan.options.identity, authID: nil)
        }
        let mediaHost = access.identity != nil ? localIP : host
        let session = access.identity != nil
        let scope = LoginScope(access: access, peer: peerIP, device: Self.deviceName(headers["user-agent"] ?? ""),
                               cookie: extractDirectCookie(request, secure: secure, session: session))
        if let expected = headers["x-login-id"],
           request.path.hasPrefix("/api/session-") || request.path.hasPrefix("/api/sessions/") || request.path == "/api/auth" || request.path == "/api/offer" || request.path == "/api/status" ||
           request.path == "/api/files/upload" || TransferAPI.matches(request.path) || request.path.hasPrefix("/api/clipboard") {
            let active = scope.cookie.flatMap { directSessions.state($0, access: access, peer: peerIP) }
            guard active?.id.uuidString == expected else {
                return .error("Session changed.", status: 401, code: "direct-ended", authRequired: true)
            }
        }
        if request.method == "POST", ["/api/session-logout", "/api/session-state"].contains(request.path) {
            guard originMatches(headers["origin"], expected: origin) else { return .error("Wrong origin.", status: 403) }
            let state = scope.cookie.flatMap {
                directSessions.state($0, access: access, peer: peerIP, heartbeat: true)
            }
            if request.path == "/api/session-logout" {
                if let state { directSessions.revoke(state.id) }
                return HostResponse(status: 204, headers: ["cache-control": "no-store",
                    "set-cookie": makeClearDirectCookie(secure: secure, session: session)])
            }
            guard let state else { return .error("Session ended.", status: 401, code: "direct-ended") }
            var result: [String: Any] = ["locked": state.locked, "kind": state.kind.rawValue, "id": state.id.uuidString]
            if let attempt = state.unlockAttempt { result["unlockAttempt"] = attempt }
            return (try? .json(result)) ??
                .error("No state", status: 500)
        }
        if request.path.hasPrefix("/invite/") {
            let ticket = String(request.path.dropFirst("/invite/".count))
            guard transport == .gateway, directSessions.availableInvite(ticket, origin: origin, access: access) else {
                return .error("Invitation expired or already used. Request a new link.", status: 403)
            }
            if request.method == "GET" {
                let active = scope.cookie.flatMap { directSessions.state($0, access: access, peer: peerIP) }
                let zh = headers["accept-language"]?.lowercased().hasPrefix("zh") == true
                let title = zh ? "连接这台 Mac" : "Connect to this Mac"
                let warning = active == nil ?
                    (zh ? "确认后将使用一次性邀请。仅接受可信的邀请。" : "Continue to redeem this one-time invitation. Only accept trusted invites.") :
                    (zh ? "继续将结束当前浏览器的登录，并切换到邀请会话。" : "Continuing ends this browser’s current login and replaces it with the invited session.")
                let html = """
                <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
                <title>SilkDesk</title><style>body{color-scheme:light dark;background:Canvas;color:CanvasText;font:17px system-ui;margin:18vh auto;padding:24px;max-width:26em}
                h1{font-size:24px}p{line-height:1.6}button{background:#0864ca;border:0;border-radius:10px;color:white;font:inherit;padding:12px 22px;cursor:pointer}</style>
                <main>SilkDesk<h1>\(title)</h1><p>\(warning)</p>
                <form method="post"><input type="hidden" name="login" value="\(active?.id.uuidString ?? "none")">
                <button type="submit">\(zh ? "确认连接" : "Confirm connection")</button></form></main>
                """
                return HostResponse(status: 200, type: "text/html; charset=utf-8", body: Data(html.utf8),
                    extraHeaders: ["referrer-policy": "origin", "x-robots-tag": "noindex, nofollow",
                                   "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"])
            }
            let generation = directGeneration
            guard request.method == "POST", originMatches(headers["origin"], expected: origin),
                  let body = try? await request.readBodyData(maxBytes: 128),
                  directGeneration == generation, directConfig.enabled, access.allowed(by: gatewayPlan),
                  let key = directSessions.loginWithInvite(ticket, origin: origin, access: access, peer: peerIP,
                      device: scope.device, replacing: scope.cookie, confirmation: String(decoding: body, as: UTF8.self)) else {
                return .error("Invitation expired or already used. Request a new link.", status: 403)
            }
            return HostResponse(status: 303, headers: [
                "location": "/", "cache-control": "no-store", "referrer-policy": "no-referrer",
                "set-cookie": sessionCookie(key, secure: true, session: true)
            ])
        }

        // Short QR/link bootstrap: GET /T/<token> or /t/<token> sets HttpOnly cookie and redirects to /.
        if !directConfig.protectedCode, request.method == "GET",
           (request.path.hasPrefix("/T/") || request.path.hasPrefix("/t/")) {
            let pathToken = String(request.path.dropFirst(3))
            if !pathToken.isEmpty && !pathToken.contains("/") {
                if let retryAfter = rateLimitRetryAfter(peerIP) {
                    return rateLimitedResponse(retryAfter: retryAfter)
                }
                let matchedToken = directConfig.token
                if DirectNetworkConfig.tokenMatches(pathToken, expected: matchedToken) {
                    clearAuthFailures(peerIP)
                    return HostResponse(
                        status: 302,
                        headers: [
                            "location": "/",
                            "cache-control": "no-store",
                            "referrer-policy": "no-referrer",
                            "set-cookie": makeDirectCookie(token: matchedToken, secure: secure, scope: scope),
                            "x-frame-options": "DENY",
                            "x-content-type-options": "nosniff"
                        ]
                    )
                }
                recordAuthFailure(peerIP)
                return HostResponse(
                    status: 302,
                    headers: [
                        "location": "/",
                        "cache-control": "no-store",
                        "x-frame-options": "DENY",
                        "x-content-type-options": "nosniff"
                    ]
                )
            }
        }

        // One-click QR / link bootstrap: GET /?token=<secret> sets HttpOnly cookie and strips token from URL.
        if !directConfig.protectedCode && request.method == "GET" && !request.path.hasPrefix("/api/"),
           let queryToken = request.query["token"], !queryToken.isEmpty {
            if let retryAfter = rateLimitRetryAfter(peerIP) {
                return rateLimitedResponse(retryAfter: retryAfter)
            }
            let matchedToken = directConfig.token
            if DirectNetworkConfig.tokenMatches(queryToken, expected: matchedToken) {
                clearAuthFailures(peerIP)
                let base = await response(to: request, local: false, direct: true, origin: origin, clientIP: peerIP, hostHeader: mediaHost, inlineStatus: true)
                return makeBootstrapResponse(base: base, path: request.path, token: matchedToken, secure: secure, scope: scope)
            }
            recordAuthFailure(peerIP)
        }

        // Handle POST /api/auth before checking cookie.
        if request.path == "/api/auth" && request.method == "POST" {
            guard originMatches(headers["origin"], expected: origin) else {
                return .error("Open this action from SilkDesk.", status: 403)
            }
            return await handleDirectAuth(request, peerIP: peerIP, secure: secure, scope: scope)
        }

        var authenticated = false
        var clearStaleCookie = false
        if let cookieValue = scope.cookie {
            if !session, let retry = rateLimitRetryAfter(peerIP) { return rateLimitedResponse(retryAfter: retry) }
            let bound = directSessions.authenticated(cookieValue, access: access, peer: peerIP)
            let state = directSessions.state(cookieValue, access: access, peer: peerIP,
                                             heartbeat: request.path == "/api/session-lease")
            if let state, state.locked, request.path == "/api/session-lock", request.method == "POST",
               request.query["pauseTransfers"] == "1", headers["x-login-id"] == state.id.uuidString,
               originMatches(headers["origin"], expected: origin) {
                directSessions.lockLogin(state.id, pauseTransfers: true)
                return HostResponse(status: 204, headers: ["cache-control": "no-store"])
            }
            if let state, state.locked, TransferAPI.whileLocked(request.method, request.path),
               headers["x-login-id"] == state.id.uuidString,
               directSessions.transferAccess(auth: state.id) != nil {
                // This is deliberately not a general authenticated session.
                let restricted = DirectAccess(transport: access.transport, address: access.address,
                    network: access.network, identity: access.identity, authID: state.id)
                return await response(to: request, local: false, direct: true, origin: origin, clientIP: peerIP,
                                      hostHeader: mediaHost, directAccess: restricted)
            }
            if state?.locked == true {
                if request.path.hasPrefix("/api/") {
                    return .error("Session locked.", status: 401, code: "direct-locked", authRequired: true)
                }
                return await response(to: request, local: false, direct: true, origin: origin, clientIP: peerIP,
                                      hostHeader: mediaHost, directAccess: nil, inlineStatus: false)
            }
            if let bound {
                access = bound
                authenticated = true
            } else if session || cookieValue.utf8.count == 64 {
                // Stale opaque sessions are expected after revocation or app restart.
                // Only actual passcode attempts count toward the gateway limit.
                clearStaleCookie = true
            } else {
                recordAuthFailure(peerIP)
                if let retryAfter = rateLimitRetryAfter(peerIP) {
                    return rateLimitedResponse(retryAfter: retryAfter, clearCookie: true, secure: secure, session: session)
                }
                clearStaleCookie = true
            }
        }
        if request.path.hasPrefix("/api/"), !authenticated {
            var extra: [String: String] = [:]
            if clearStaleCookie {
                extra["cache-control"] = "no-store"
                // Never let a late 401 for the previous opaque cookie clear a
                // freshly rotated session in another tab.
                if !session && scope.cookie?.utf8.count != 64 {
                    extra["Set-Cookie"] = makeClearDirectCookie(secure: secure, session: false)
                }
            }
            return .error("Authentication required.", status: 401, code: clearStaleCookie ? "direct-ended" : nil, authRequired: true, extraHeaders: extra)
        }
        if let id = access.authID {
            if request.path == "/api/session-lease", request.method == "GET",
               let lease = directSessions.lease(id) {
                return (try? .json(["seconds": lease.seconds, "warn": lease.warn, "id": id.uuidString,
                                    "kind": lease.kind.rawValue, "absolute": lease.absolute, "grace": lease.grace,
                                    "recovery": lease.recovery, "streaming": lease.streaming])) ?? .error("No lease", status: 500)
            }
            if request.path == "/api/session-lock", request.method == "POST" {
                guard originMatches(headers["origin"], expected: origin) else { return .error("Wrong origin.", status: 403) }
                directSessions.lockLogin(id, pauseTransfers: request.query["pauseTransfers"] == "1")
                return HostResponse(status: 204, headers: ["cache-control": "no-store"])
            }
        }
        if request.path == "/api/peers" {
            return .error("Tailnet access required.", status: 403)
        }

        return await response(to: request, local: false, direct: true, origin: origin, clientIP: peerIP,
                              hostHeader: mediaHost, directAccess: access, inlineStatus: authenticated)
    }

    private func makeBootstrapResponse(base: HostResponse, path: String, token: String, secure: Bool, scope: LoginScope) -> HostResponse {
        let cookie = makeDirectCookie(token: token, secure: secure, scope: scope)
        if base.status == 200, base.headers["content-type"]?.lowercased().hasPrefix("text/html") == true {
            var respHeaders = base.headers
            respHeaders["cache-control"] = "no-store"
            respHeaders["set-cookie"] = cookie
            respHeaders["referrer-policy"] = "no-referrer"
            return HostResponse(status: base.status, headers: respHeaders, body: base.body)
        }
        let rawPath = path.isEmpty ? "/" : path
        let safePath = (rawPath.hasPrefix("/") && !rawPath.hasPrefix("//") && !rawPath.contains("\r") && !rawPath.contains("\n")) ? rawPath : "/"
        let target = safePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "/"
        return HostResponse(
            status: 302,
            headers: [
                "location": target,
                "cache-control": "no-store",
                "set-cookie": cookie,
                "x-frame-options": "DENY",
                "x-content-type-options": "nosniff"
            ]
        )
    }

    private func rateLimitRetryAfter(_ peerIP: String) -> Int? {
        let now = Date()
        let recentPeer = (authFailures[peerIP] ?? []).filter { now.timeIntervalSince($0) < Self.authWindowSeconds }
        authFailures[peerIP] = recentPeer.isEmpty ? nil : recentPeer

        guard recentPeer.count >= Self.authMaxFailures, let oldest = recentPeer.first else {
            return nil
        }
        let remaining = Int(ceil(Self.authWindowSeconds - now.timeIntervalSince(oldest)))
        return max(1, min(Int(Self.authWindowSeconds), remaining))
    }

    private func rateLimitedResponse(retryAfter: Int, clearCookie: Bool = false, secure: Bool = false, session: Bool = false) -> HostResponse {
        var extra = ["Retry-After": String(retryAfter)]
        if clearCookie { extra["Set-Cookie"] = makeClearDirectCookie(secure: secure, session: session) }
        return .error(
            "Too many failed attempts. Try again in a minute.",
            status: 429,
            authRequired: true,
            extraHeaders: extra
        )
    }

    private func recordAuthFailure(_ peerIP: String) {
        let now = Date()
        if authFailures[peerIP] == nil && authFailures.count >= Self.authMaxTrackedPeers {
            for (ip, stamps) in authFailures {
                let kept = stamps.filter { now.timeIntervalSince($0) < Self.authWindowSeconds }
                authFailures[ip] = kept.isEmpty ? nil : kept
            }
            if authFailures.count >= Self.authMaxTrackedPeers,
               let oldestIP = authFailures.min(by: { ($0.value.last ?? .distantPast) < ($1.value.last ?? .distantPast) })?.key {
                authFailures.removeValue(forKey: oldestIP)
            }
        }
        var recent = (authFailures[peerIP] ?? []).filter { now.timeIntervalSince($0) < Self.authWindowSeconds }
        recent.append(now)
        authFailures[peerIP] = recent
    }

    private func clearAuthFailures(_ peerIP: String) {
        authFailures[peerIP] = nil
    }

    func clearAllAuthFailures() {
        authFailures.removeAll()
    }

    private func handleDirectAuth(_ request: HTTPRequest, peerIP: String, secure: Bool, scope: LoginScope) async -> HostResponse {
        if let retryAfter = rateLimitRetryAfter(peerIP) {
            return rateLimitedResponse(retryAfter: retryAfter)
        }
        let body: Data
        do {
            body = try await request.readBodyData(maxBytes: 4096)
        } catch HTTPBodyError.payloadTooLarge {
            return .error("Request body too large.", status: 413, authRequired: true)
        } catch {
            return .error("Enter the passcode to connect.", status: 400, authRequired: true)
        }
        return await completeDirectAuth(body: body, peerIP: peerIP, secure: secure, scope: scope)
    }

    private func completeDirectAuth(body: Data, peerIP: String, secure: Bool, scope: LoginScope) async -> HostResponse {
        guard directConfig.enabled else {
            return .error("Direct access has expired.", status: 401, authRequired: true)
        }
        guard let dict = try? JSONObject.decode(body), let token = dict["token"] as? String else {
            return .error("Enter the passcode to connect.", status: 400, authRequired: true)
        }
        if let retryAfter = rateLimitRetryAfter(peerIP) {
            return rateLimitedResponse(retryAfter: retryAfter)
        }
        let candidate = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = directConfig.token
        let gateway = secure && scope.access.transport == .gateway
        let plan = scope.access.transport == .http ? httpPolicy : gatewayPlan
        guard scope.access.allowed(by: plan) else { return .error("Direct access changed.", status: 401) }
        let unlock = JSONObject.bool(dict, "unlock") == true
        let attempt: String? = (dict["unlockAttempt"] as? String).flatMap { value in
            value.utf8.count == 32 && value.allSatisfy(\.isHexDigit) ? value : nil
        }
        let prior = scope.cookie.flatMap { directSessions.state($0, access: scope.access, peer: peerIP) }
        if unlock && prior?.locked != true {
            return .error("Session ended.", status: 401, code: "direct-ended", authRequired: true)
        }
        if checkingPasscode { return rateLimitedResponse(retryAfter: 1) }
        if retryPasscodeAt > Date() {
            return rateLimitedResponse(retryAfter: max(1, Int(ceil(retryPasscodeAt.timeIntervalSinceNow))))
        }
        var value: String?
        if gateway, plan?.options.only == true {
            if unlock, prior?.kind == .temporary, let cookie = scope.cookie {
                value = directSessions.unlock(cookie, access: scope.access, peer: peerIP,
                                              candidate: candidate, fixedVerified: false, attempt: attempt)
            } else if !unlock, let login = directSessions.admitTemporary(candidate, access: scope.access,
                                                                         peer: peerIP, device: scope.device) {
                value = login.cookie
                if let seconds = login.rotate {
                    let revision = login.revision
                    let generation = directGeneration
                    Task { await self.rotateTemporary(seconds: seconds, revision: revision, generation: generation) }
                }
            }
        }
        if value == nil, !directConfig.fixedDisabled, !unlock || prior?.kind == .fixed {
            let valid: Bool
            if directConfig.protectedCode {
                guard gateway else { return .error("HTTPS required.", status: 403) }
                let generation = directGeneration
                checkingPasscode = true
                valid = (try? await AccessCode.shared.process(candidate, against: current)) == "ok"
                checkingPasscode = false
                guard generation == directGeneration, current == directConfig.token, directConfig.enabled,
                      scope.access.allowed(by: gatewayPlan) else {
                    return .error("Direct access changed.", status: 401, authRequired: true)
                }
            } else {
                valid = DirectNetworkConfig.tokenMatches(candidate, expected: current)
            }
            if valid {
                if unlock, let cookie = scope.cookie {
                    value = directSessions.unlock(cookie, access: scope.access, peer: peerIP,
                                                  candidate: candidate, fixedVerified: true, attempt: attempt)
                } else if !unlock {
                    value = directSessions.create(access: scope.access, peer: peerIP, device: scope.device)
                }
            }
        }
        guard let value else {
            if gateway {
                passcodeFailures = min(10, passcodeFailures + 1)
                if passcodeFailures >= 5 {
                    retryPasscodeAt = Date().addingTimeInterval(Double(min(900, 60 << (passcodeFailures - 5))))
                }
            }
            recordAuthFailure(peerIP)
            return .error("Incorrect passcode.", status: 401, code: "direct-wrong", authRequired: true)
        }
        if !unlock, let prior { directSessions.revoke(prior.id) }
        if gateway { passcodeFailures = 0 }
        clearAuthFailures(peerIP)
        return (try? .json(["ok": true], status: 200, extraHeaders: [
            "Set-Cookie": sessionCookie(value, secure: secure, session: scope.access.identity != nil)
        ])) ?? .error("Session creation failed.", status: 500)
    }

    private func extractDirectCookie(_ request: HTTPRequest, secure: Bool, session: Bool) -> String? {
        guard let cookieHeader = request.headers["cookie"] else { return nil }
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            if trimmed[..<eq] == Self.cookieName(secure, session: session) {
                return String(trimmed[trimmed.index(after: eq)...])
            }
        }
        return nil
    }

    private static func cookieName(_ secure: Bool, session: Bool) -> String {
        if session { return secure ? "__Host-tr_gateway" : "tr_gateway_http" }
        return secure ? "__Host-tr_direct" : directCookieName
    }

    private func makeDirectCookie(token: String, secure: Bool, scope: LoginScope) -> String {
        let managed = scope.access.identity != nil
        let plan = scope.access.transport == .http ? httpPolicy : gatewayPlan
        guard token == directConfig.token, directConfig.enabled, scope.access.allowed(by: plan),
              let value = directSessions.create(access: scope.access, peer: scope.peer, device: scope.device) else {
            return makeClearDirectCookie(secure: secure, session: managed)
        }
        if let cookie = scope.cookie, let prior = directSessions.state(cookie, access: scope.access, peer: scope.peer) {
            directSessions.revoke(prior.id)
        }
        return sessionCookie(value, secure: secure, session: managed)
    }

    private func sessionCookie(_ value: String, secure: Bool, session: Bool) -> String {
        let name = Self.cookieName(secure, session: session)
        return "\(name)=\(value);\(secure ? " Secure;" : "") HttpOnly; SameSite=Lax; Path=/; Max-Age=86400"
    }

    private func makeClearDirectCookie(secure: Bool, session: Bool) -> String {
        "\(Self.cookieName(secure, session: session))=;\(secure ? " Secure;" : "") HttpOnly; SameSite=Lax; Path=/; Max-Age=0"
    }
}
