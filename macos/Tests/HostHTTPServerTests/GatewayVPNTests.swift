import Foundation
import XCTest
@testable import TailRemote

final class GatewayVPNTests: XCTestCase {
    private let local = "100.85.1.9"
    private let peer = "100.85.2.7"
    private let lan = GatewayAddress(name: "en0", ip: "192.168.1.9", prefix: 24, network: "en0 192.168.1.0/24 192.168.1.1")
    private func tunnel(_ name: String = "utun100", _ index: UInt32 = 18,
                        _ services: [String] = []) throws -> GatewayAddress {
        try XCTUnwrap(VPNPolicy.candidate(name: name, index: index, ip: local, mask: .max, services: services, link: "link-A"))
    }
    private func settings(_ row: GatewayAddress) -> GatewayOptions {
        GatewayOptions(port: 7445, only: true, networks: [lan.network], identity: UUID(),
                       vpn: [row.network: [peer + "/32"]])
    }
    private func access(_ row: GatewayAddress, _ options: GatewayOptions) -> DirectAccess {
        DirectAccess(transport: .gateway, address: row.ip, network: row.scope, identity: options.identity, authID: nil)
    }

    func testExistingLANNeverOptsIntoVPN() throws {
        let id = UUID()
        let original: [String: Any] = ["port": 7445, "only": true, "networks": [lan.network], "identity": id.uuidString]
        let options = try JSONDecoder().decode(GatewayOptions.self, from: JSONSerialization.data(withJSONObject: original))
        XCTAssertEqual(options.identity, id)
        XCTAssertNil(options.vpn)
        XCTAssertEqual(lan.approved(by: options), lan)
        let vpn = try tunnel()
        XCTAssertNil(vpn.approved(by: options))
        XCTAssertFalse(vpn.contains(peer))
        XCTAssertEqual(GatewayAddress.unambiguous([vpn, lan]), [lan, vpn])
        XCTAssertEqual(GatewayAddress.unambiguous([vpn, lan, try tunnel("utun4")]), [lan])
        XCTAssertNil(GatewayAddress.candidate(name: "en0", ip: local, mask: 0xffff0000, router: "-"))
        XCTAssertNil(VPNPolicy.candidate(name: "en0", index: 2, ip: local, mask: .max, services: [], link: "A"))
        for name in ["utun", "utun1x", "lo0", "bridge100", "awdl0"] { XCTAssertFalse(VPNPolicy.tunnelName(name)) }
        for name in ["utun0", "utun100", "wg1", "zt0", "tap0", "tun1"] { XCTAssertTrue(VPNPolicy.tunnelName(name)) }
        for ip in ["100.63.255.255", "100.128.0.0", "169.254.1.2", "198.18.0.1", "8.8.8.8", "127.0.0.1", "::1"] {
            XCTAssertNil(VPNPolicy.candidate(name: "utun1", index: 4, ip: ip, mask: .max, services: [], link: "A"))
        }
    }

    func testSourceParsingAndTunnelIdentity() throws {
        XCTAssertEqual(VPNPolicy.sources(peer + "，10.2.0.0/16, " + peer, local: local),
                       ["10.2.0.0/16", peer + "/32"])
        for bad in ["", local, "10.0.0.0/8", "100.64.0.0/10", "100.85.2.7/16", "100.85.0.0/15",
                    "100.128.0.0/16", "127.0.0.1", "169.254.5.5", "::1", "10.0.0.1/33", "1.2.3.4", "10.0.2.3/"] {
            XCTAssertNil(VPNPolicy.sources(bad, local: local), bad)
        }
        let vpn = try tunnel("utun100", 18, ["svc-A"])
        var options = settings(vpn)
        XCTAssertNil(try tunnel("utun100", 18, ["svc-B"]).approved(by: options))
        XCTAssertNil(try tunnel("utun23", 18, ["svc-A"]).approved(by: options))
        options.vpn = [vpn.network: ["100.85.0.0/16"]]
        let row = try XCTUnwrap(vpn.approved(by: options))
        XCTAssertTrue(row.contains(peer))
        XCTAssertFalse(row.contains(local))
        XCTAssertFalse(row.contains("100.86.2.7"))
        XCTAssertEqual(try JSONDecoder().decode(GatewayOptions.self, from: JSONEncoder().encode(options)), options)
        let privateRow = try XCTUnwrap(VPNPolicy.candidate(name: "utun2", index: 21, ip: "10.1.2.3", mask: 0xffffff00, services: [], link: "A"))
        XCTAssertEqual(privateRow.cidr, "10.1.2.3/32")
        XCTAssertFalse(privateRow.contains("10.1.2.4"))
    }

    func testGatewayWireFormatAndApprovedMediaAddress() throws {
        let vpn = try tunnel(), options = settings(vpn)
        let row = try XCTUnwrap(vpn.approved(by: options))
        let plan = GatewayPlan(options: options, addresses: [lan, row], hostname: "mini.local")
        let update = GatewayUpdate(plan)
        XCTAssertEqual(update.cidrs, ["192.168.1.9/24", "100.85.1.9/32"])
        XCTAssertEqual(update.tunnels[local]?.index, 18)
        XCTAssertEqual(update.tunnels[local]?.sources, [peer + "/32"])
        let origin = "https://" + local + ":7445"
        XCTAssertTrue(plan.urls.contains(origin))
        XCTAssertTrue(plan.accepts(host: local + ":7445", address: local, peer: peer))
        XCTAssertFalse(plan.accepts(host: local + ":7445", address: local, peer: "100.85.2.8"))
        XCTAssertFalse(plan.accepts(host: "mini.local:7445", address: local, peer: peer))
        XCTAssertFalse(plan.accepts(host: "mini.local:7445", address: lan.ip, peer: peer))
        XCTAssertTrue(plan.accepts(host: "mini.local:7445", address: lan.ip, peer: "192.168.1.5"))
        XCTAssertNil(GatewayPlan(options: options, addresses: [row], hostname: "").advertisedURL)
        XCTAssertEqual(DirectNetwork.mediaIP(access: access(row, options), hostHeader: lan.ip, clientIP: peer), local)
        XCTAssertEqual(DirectNetwork.mediaIP(access: access(lan, options), hostHeader: "mini.local", clientIP: peer), lan.ip)
        let http = DirectAccess(transport: .http, address: local, network: row.scope, identity: options.identity, authID: nil)
        var dual = options
        dual.only = false
        XCTAssertFalse(http.allowed(by: GatewayPlan(options: dual, addresses: [row], hostname: "")))
    }

    func testVPNRemovalInvalidatesOnlyItsInvitesMediaAndTransfers() throws {
        let vpn = try tunnel(), options = settings(vpn)
        let row = try XCTUnwrap(vpn.approved(by: options))
        let manager = DirectSessionManager()
        let origin = "https://" + local + ":7445"
        let remote = access(row, options), wired = access(lan, options)
        let invite = try XCTUnwrap(manager.invitation(for: origin, access: remote))
        XCTAssertFalse(manager.availableInvite(invite, origin: "https://" + lan.ip + ":7445", access: wired))
        let key = try XCTUnwrap(manager.create(access: remote, peer: peer))
        let cookie = try XCTUnwrap(manager.create(access: wired, peer: "192.168.1.55"))
        let auth = try XCTUnwrap(manager.authenticated(key, access: remote, peer: peer))
        let accessID = try XCTUnwrap(auth.authID)
        XCTAssertNotNil(manager.transferAccess(auth: accessID))
        let lanOnly = GatewayPlan(options: options, addresses: [lan], hostname: "mini.local")
        manager.reconcile(lanOnly)
        XCTAssertNil(manager.transferAccess(auth: accessID))
        XCTAssertFalse(manager.redeem(invite, origin: origin, access: remote))
        XCTAssertFalse(auth.canContinue(plan: lanOnly, validIDs: manager.validIDs()))
        XCTAssertNotNil(manager.authenticated(cookie, access: wired, peer: "192.168.1.55"))
        XCTAssertNil(try tunnel("utun100", 38).approved(by: options))
        manager.reconcile(GatewayPlan(options: options, addresses: [lan, row], hostname: "mini.local"))
        XCTAssertNil(manager.authenticated(key, access: remote, peer: peer))
        XCTAssertNotNil(manager.authenticated(cookie, access: wired, peer: "192.168.1.55"))
    }

    func testLinkReuseAndVerifiedSubset() throws {
        func anonymous(_ stamp: String) throws -> GatewayAddress {
            try XCTUnwrap(VPNPolicy.candidate(name: "utun5", index: 12, ip: local, mask: .max,
                                               services: [], link: stamp))
        }
        let opts = settings(try anonymous("1.9"))
        XCTAssertNil(try anonymous("2.5").approved(by: opts))
        let stable = try tunnel("utun5", 12, ["svc-A"])
        let saved = settings(stable)
        let old = try XCTUnwrap(stable.approved(by: saved))
        let restored = try XCTUnwrap(tunnel("utun5", 21, ["svc-A"]).approved(by: saved))
        let plan = GatewayPlan(options: saved, addresses: [lan, restored], hostname: "mini.local")
        XCTAssertFalse(access(old, saved).allowed(by: plan))
        XCTAssertEqual(plan.retaining([restored]).urls, ["https://" + local + ":7445"])
        XCTAssertEqual(plan.retaining([lan]).hostname, "mini.local")
        XCTAssertEqual(plan.retaining([restored]).tunnels.count, 1)
        XCTAssertTrue(plan.retaining([lan]).tunnels.isEmpty)
        let before = GatewayPlan(options: saved, addresses: [lan, old], hostname: "mini.local")
        XCTAssertEqual(before.stillReady(for: plan)?.addresses, [lan])
        XCTAssertNil(before.stillReady(for: plan.retaining([restored])))
        var moved = saved
        moved.port += 1
        XCTAssertNil(before.stillReady(for: GatewayPlan(options: moved, addresses: [lan, old], hostname: "")))
        XCTAssertNil(VPNPolicy.candidate(name: "utun5", index: 12, ip: local, mask: .max, services: []))
        let id = UUID().uuidString
        XCTAssertEqual(VPNPolicy.serviceID("State:/Network/Service/\(id)/IPv4"), id)
        XCTAssertNil(VPNPolicy.serviceID("State:/Network/Service/utun5/IPv4"))
    }

    func testSourceEditIsolatedAcrossTwoTunnelsAndLAN() throws {
        let first = try tunnel()
        let second = try XCTUnwrap(VPNPolicy.candidate(name: "utun8", index: 36, ip: "10.8.0.2",
                                                       mask: .max, services: ["svc-B"]))
        var opts = settings(first)
        opts.vpn?[second.network] = ["10.8.0.4/32"]
        let manager = DirectSessionManager()
        let entries = [(first, peer), (second, "10.8.0.4"), (lan, "192.168.1.5")]
        var ids = [UUID]()
        for (row, client) in entries {
            let route = access(try XCTUnwrap(row.approved(by: opts)), opts)
            let cookie = try XCTUnwrap(manager.create(access: route, peer: client))
            ids.append(try XCTUnwrap(manager.authenticated(cookie, access: route, peer: client)?.authID))
        }
        opts.vpn?[first.network] = ["100.85.2.8/32"]
        let rows = entries.compactMap { $0.0.approved(by: opts) }
        XCTAssertEqual(rows.count, 3)
        manager.reconcile(GatewayPlan(options: opts, addresses: rows, hostname: "mini.local"))
        XCTAssertNil(manager.transferAccess(auth: ids[0]))
        XCTAssertNotNil(manager.transferAccess(auth: ids[1]))
        XCTAssertNotNil(manager.transferAccess(auth: ids[2]))
        XCTAssertEqual(manager.validIDs(), Set(ids.dropFirst()))
    }

    func testReconnectRestoresOnlyTheApprovedIdentityAfterProbe() throws {
        let first = try tunnel("utun100", 20, ["net-A"])
        let options = settings(first)
        let original = GatewayPlan.current(options, discovered: [lan, first])
        let offline = GatewayPlan.current(options, discovered: [lan])
        XCTAssertEqual(original.stillReady(for: offline)?.addresses, [lan])
        let other = try tunnel("utun100", 20, ["net-B"])
        XCTAssertEqual(GatewayPlan.current(options, discovered: [lan, other]), offline)
        let restored = try tunnel("utun100", 22, ["net-A"])
        let next = GatewayPlan.current(options, discovered: [lan, restored])
        XCTAssertEqual(next.tunnels[local]?.index, 22)
        XCTAssertEqual(next.tunnels[local]?.sources, [peer + "/32"])
        XCTAssertNotEqual(original.tunnels[local]?.binding, next.tunnels[local]?.binding)
        XCTAssertEqual(offline.stillReady(for: next)?.addresses, [lan])
        let changedPrefix = try XCTUnwrap(VPNPolicy.candidate(name: first.name, index: 20, ip: local,
                                                              mask: 0xff000000, services: ["net-A"]))
        let endpoints = GatewayVPNEndpoint.rows(saved: options, current: [changedPrefix])
        XCTAssertEqual(endpoints.count, 2)
        XCTAssertNil(changedPrefix.approved(by: options))
        XCTAssertEqual(endpoints.first { $0.live != nil }?.history.count, 0)
    }

    func testPolicyChangesCannotRollBackToWiderPermissions() throws {
        let row = try tunnel()
        var old = settings(row)
        var next = old
        old.vpn = [row.network: ["100.85.0.0/16"]]
        next.port = 7446
        let fallback = try XCTUnwrap(GatewayNetworkPolicy.rollback(from: old, to: next))
        XCTAssertEqual(fallback.networks, [lan.network])
        XCTAssertNil(fallback.vpn)
        XCTAssertNil(row.approved(by: fallback))
        XCTAssertNotEqual(row.approved(by: old)?.scope, row.approved(by: next)?.scope)
    }
}
