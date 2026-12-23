import Foundation

extension HostHTTPServer {
    private struct LoginScope { let access: DirectAccess; let peer: String }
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
                  transport == .gateway || (transport == .http && !plan.options.only && permitsHTTP(row) &&
                  (host.lowercased() == "\(localIP):\(directConfig.port)" ||
                   (!plan.hostname.isEmpty && host.lowercased() == "\(plan.hostname):\(directConfig.port)"))) else {
                return .error("Network not authorized.", status: 403)
            }
            access = DirectAccess(transport: transport, address: localIP, network: row.network,
                                  identity: plan.options.identity, authID: nil)
        }
        let mediaHost = access.identity != nil ? localIP : host
        let session = access.identity != nil
        let scope = LoginScope(access: access, peer: peerIP)
        if request.method == "GET", request.path.hasPrefix("/invite/") {
            let ticket = String(request.path.dropFirst("/invite/".count))
            guard transport == .gateway, directSessions.redeem(ticket, origin: origin, access: access) else {
                return .error("Invitation expired or already used. Request a new link.", status: 403)
            }
            return HostResponse(status: 302, headers: [
                "location": "/", "cache-control": "no-store", "referrer-policy": "no-referrer",
                "set-cookie": makeDirectCookie(token: directConfig.token, secure: true, scope: scope)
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
                return .error("Open this action from TailRemote.", status: 403)
            }
            return await handleDirectAuth(request, peerIP: peerIP, secure: secure, scope: scope)
        }

        var authenticated = false
        var clearStaleCookie = false
        if let cookieValue = extractDirectCookie(request, secure: secure, session: session) {
            if let retryAfter = rateLimitRetryAfter(peerIP) {
                return rateLimitedResponse(retryAfter: retryAfter)
            }
            let bound = directSessions.authenticated(cookieValue, access: access, peer: peerIP)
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
            if clearStaleCookie { extra["Set-Cookie"] = makeClearDirectCookie(secure: secure, session: session) }
            return .error("Authentication required.", status: 401, code: clearStaleCookie ? "direct-locked" : nil, authRequired: true, extraHeaders: extra)
        }
        if let id = access.authID {
            if request.path == "/api/session-lease", request.method == "GET",
               let lease = directSessions.lease(id) {
                return (try? .json(["seconds": lease.seconds, "warn": lease.warn, "id": id.uuidString])) ?? .error("No lease", status: 500)
            }
            if request.path == "/api/session-lock", request.method == "POST" {
                guard originMatches(headers["origin"], expected: origin) else { return .error("Wrong origin.", status: 403) }
                directSessions.revoke(id)
                return HostResponse(status: 204, headers: ["cache-control": "no-store",
                    "set-cookie": makeClearDirectCookie(secure: secure, session: session)])
            }
        }
        if request.path == "/api/peers" {
            return .error("Tailnet access required.", status: 403)
        }

        let resp = await response(to: request, local: false, direct: true, origin: origin, clientIP: peerIP, hostHeader: mediaHost, directAccess: access, inlineStatus: authenticated)
        if clearStaleCookie {
            var respHeaders = resp.headers
            respHeaders["set-cookie"] = makeClearDirectCookie(secure: secure, session: session)
            return HostResponse(status: resp.status, headers: respHeaders, body: resp.body, file: resp.file)
        }
        return resp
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
        let valid: Bool
        if directConfig.protectedCode {
            guard secure, scope.access.transport == .gateway else { return .error("HTTPS required.", status: 403) }
            // One in-flight check and a host-wide budget in addition to the per-peer limit.
            if checkingPasscode { return rateLimitedResponse(retryAfter: 1) }
            if retryPasscodeAt > Date() {
                return rateLimitedResponse(retryAfter: max(1, Int(ceil(retryPasscodeAt.timeIntervalSinceNow))))
            }
            let generation = directGeneration
            checkingPasscode = true
            valid = (try? await AccessCode.shared.process(candidate, against: current)) == "ok"
            checkingPasscode = false
            guard generation == directGeneration, current == directConfig.token, directConfig.enabled,
                  scope.access.allowed(by: gatewayPlan) else {
                return .error("Direct access changed.", status: 401, authRequired: true)
            }
            if valid { passcodeFailures = 0 }
            else {
                passcodeFailures = min(10, passcodeFailures + 1)
                if passcodeFailures >= 5 {
                    retryPasscodeAt = Date().addingTimeInterval(Double(min(900, 60 << (passcodeFailures - 5))))
                }
            }
        } else {
            valid = DirectNetworkConfig.tokenMatches(candidate, expected: current)
        }
        guard valid else {
            recordAuthFailure(peerIP)
            return .error("Incorrect passcode.", status: 401, authRequired: true)
        }
        clearAuthFailures(peerIP)
        do {
            return try .json(["ok": true], status: 200, extraHeaders: [
                "Set-Cookie": makeDirectCookie(token: directConfig.token, secure: secure, scope: scope)
            ])
        } catch {
            return .error(error.localizedDescription, status: 500)
        }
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
        let name = Self.cookieName(secure, session: managed)
        let plan = scope.access.transport == .http ? httpPolicy : gatewayPlan
        guard token == directConfig.token, directConfig.enabled, scope.access.allowed(by: plan),
              let value = directSessions.create(access: scope.access, peer: scope.peer) else {
            return makeClearDirectCookie(secure: secure, session: managed)
        }
        return "\(name)=\(value);\(secure ? " Secure;" : "") HttpOnly; SameSite=Lax; Path=/; Max-Age=86400"
    }

    private func makeClearDirectCookie(secure: Bool, session: Bool) -> String {
        "\(Self.cookieName(secure, session: session))=;\(secure ? " Secure;" : "") HttpOnly; SameSite=Lax; Path=/; Max-Age=0"
    }
}
