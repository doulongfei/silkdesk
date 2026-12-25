import Foundation
import Security

struct GatewayUpdate: Encodable, Sendable {
    let cidrs: [String]
    let tunnels: [String: GatewayTunnel]
    let hostname: String
    let port: UInt16
    init(_ plan: GatewayPlan) {
        cidrs = plan.addresses.map(\.cidr)
        tunnels = plan.tunnels
        hostname = plan.hostname
        port = plan.options.port
    }
}

struct GatewayReply: Decodable, Sendable {
    let root: Data?
    let ready: [String]?
    let issues: [String: String]?
    let error: String?
    var backup: String?
    var expires: String?
}

struct GatewayStatus: Sendable {
    let plan: GatewayPlan
    let root: Data
    let issues: [String: String]
    var backup: String?
    var expires: String?
}

enum GatewayHealthMonitor {
    static func checked(_ reply: GatewayReply, for plan: GatewayPlan) throws -> GatewayStatus {
        guard let root = reply.root, SecCertificateCreateWithData(nil, root as CFData) != nil,
              let list = reply.ready, !list.isEmpty else {
            throw LANHTTPS.Failure("SilkDeskGateway · " + (reply.error ?? "invalid health response"))
        }
        let active = plan.addresses.filter { list.contains($0.ip) }
        guard active.count == list.count else { throw LANHTTPS.Failure("Gateway address mismatch") }
        return GatewayStatus(plan: GatewayPlan(options: plan.options, addresses: active, hostname: plan.hostname),
                             root: root, issues: reply.issues ?? [:], backup: reply.backup, expires: reply.expires)
    }
}

// HostHTTPServer owns the isolated HTTP socket. This actor owns the child,
// serializes control messages and invalidates results from previous children.
actor GatewaySupervisor {
    private var process: GatewayProcess?
    private var request: UUID?

    func exchange(plan: GatewayPlan, binary: URL, launch: GatewayLaunch?) async throws -> GatewayStatus {
        guard request == nil else { throw CancellationError() }
        let id = UUID()
        request = id
        defer { if request == id { request = nil } }
        if let launch {
            guard process == nil else { throw CancellationError() }
            process = try GatewayProcess(binary: binary, launch: launch)
        }
        guard let child = process else { throw LANHTTPS.Failure("Gateway offline") }
        let reply = try await child.exchange(launch == nil ? GatewayUpdate(plan) : nil)
        guard request == id, child === process else { throw CancellationError() }
        let status = try GatewayHealthMonitor.checked(reply, for: plan)
        guard child.running else { throw LANHTTPS.Failure("Gateway offline") }
        return status
    }

    func stop() async {
        request = nil
        let child = process
        process = nil
        await child?.stop()
    }
}
