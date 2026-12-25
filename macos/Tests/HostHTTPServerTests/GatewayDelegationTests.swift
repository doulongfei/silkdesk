import CTailRTC
import Darwin
import Foundation
import XCTest
@testable import TailRemote

final class GatewayDelegationTests: XCTestCase {
    let local = "100.85.1.9"
    let peer = "100.85.2.7"
    let lan = GatewayAddress(name: "en0", ip: "192.168.1.9", prefix: 24, network: "home")
    func tunnel() throws -> GatewayAddress {
        try XCTUnwrap(VPNPolicy.candidate(name: "utun4", index: 15, ip: local, mask: .max, services: ["svc"]))
    }
    func login(_ row: GatewayAddress, _ opts: GatewayOptions) -> DirectAccess {
        DirectAccess(transport: .gateway, address: row.ip, network: row.scope, identity: opts.identity, authID: nil)
    }

    func testV160DecodingAndPolicyChanges() throws {
        let vpn = try tunnel()
        let original: [String: Any] = ["port": 7445, "only": true, "identity": UUID().uuidString,
                                       "networks": [lan.network], "vpn": [vpn.network: [peer + "/32"]]]
        let old = try JSONDecoder().decode(GatewayOptions.self, from: JSONSerialization.data(withJSONObject: original))
        let listed = try XCTUnwrap(vpn.approved(by: old))
        XCTAssertFalse(listed.delegated)
        XCTAssertFalse(listed.contains("100.90.1.7"))
        var next = old
        next.delegatedVPN = [vpn.network]
        XCTAssertNil(vpn.approved(by: next))
        next.vpn = nil
        let row = try XCTUnwrap(vpn.approved(by: next))
        XCTAssertTrue(row.delegated)
        XCTAssertTrue(row.contains("100.90.1.7"))
        for ip in [local, "0.0.0.0", "169.254.1.9", "::1", "8.8.8.8", "127.0.0.1"] {
            XCTAssertFalse(row.contains(ip))
        }
        XCTAssertEqual(try JSONDecoder().decode(GatewayOptions.self, from: JSONEncoder().encode(next)), next)
        for (a, b) in [(old, next), (next, old)] {
            let fallback = try XCTUnwrap(GatewayNetworkPolicy.rollback(from: a, to: b))
            XCTAssertNil(vpn.approved(by: fallback))
            XCTAssertEqual(lan.approved(by: fallback), lan)
        }
        let manager = DirectSessionManager()
        let key = try XCTUnwrap(manager.create(access: login(row, next), peer: peer))
        let id = try XCTUnwrap(manager.authenticated(key, access: login(row, next), peer: peer)?.authID)
        let plan = GatewayPlan(options: old, addresses: [listed, lan], hostname: "mini.local")
        manager.reconcile(plan)
        XCTAssertNil(manager.transferAccess(auth: id))
        XCTAssertFalse(plan.matchesBinding(address: row.ip, binding: row.binding))
        XCTAssertTrue(plan.matchesBinding(address: listed.ip, binding: listed.binding))
        XCTAssertFalse(plan.matchesBinding(address: listed.ip, binding: nil))
        XCTAssertFalse(plan.matchesBinding(address: lan.ip, binding: row.binding))
        next.delegatedVPN = nil
        next.vpn = [vpn.network: []]
        XCTAssertNil(vpn.approved(by: next))
    }

    func testScopedMediaAndWireFormat() throws {
        let vpn = try tunnel()
        let opts = GatewayOptions(port: 7445, only: true, networks: [lan.network], identity: UUID(),
                                  delegatedVPN: [vpn.network])
        let row = try XCTUnwrap(vpn.approved(by: opts))
        let plan = GatewayPlan(options: opts, addresses: [lan, row], hostname: "mini.local")
        XCTAssertEqual(plan.tunnels[local]?.delegated, true)
        XCTAssertEqual(plan.tunnels[local]?.sources, [])
        XCTAssertEqual(plan.tunnels[local]?.binding, row.binding)
        let auth = login(row, opts)
        let route = try XCTUnwrap(VPNMediaRoute.resolve(auth, peer: peer, hosts: [local], options: opts, discover: { [vpn] }))
        XCTAssertEqual(route.ports.text, "45000-45100")
        XCTAssertEqual(route.index, 15)
        XCTAssertEqual(route.peer, GatewayAddress.parse(peer))
        XCTAssertThrowsError(try VPNMediaRoute.resolve(auth, peer: peer, hosts: [local], options: opts, discover: { [] }))
        XCTAssertThrowsError(try VPNMediaRoute.resolve(auth, peer: peer, hosts: [lan.ip], options: opts, discover: { [vpn] }))
        XCTAssertNil(try VPNMediaRoute.resolve(login(lan, opts), peer: peer, hosts: [lan.ip], options: opts))
        XCTAssertNil(try VPNMediaRoute.resolve(nil, peer: peer, hosts: [], options: opts))
        XCTAssertEqual(VPNMediaPorts.parse("65000-65535")?.last, 65535)
        for invalid in ["0-0","2000-1999","65000-65536","1-2","43000-45000","45000","-"] {
            XCTAssertNil(VPNMediaPorts.parse(invalid))
        }
    }

    func testNativeScopedUDPSocketAndExhaustion() throws {
        let index = if_nametoindex("lo0")
        XCTAssertNotEqual(index, 0)
        var config = tailrtc_config_t()
        VPNMediaRoute(local: 0x7f000001, peer: 0x7f000002, index: index, ports: .standard).apply(to: &config)
        let rtc = try XCTUnwrap(tailrtc_create(&config))
        defer { tailrtc_destroy(rtc) }
        let port = tailrtc_local_port(rtc)
        XCTAssertTrue((45000...45100).contains(port))
        config.port_first = port
        config.port_last = port
        XCTAssertNil(tailrtc_create(&config))
        config.interface_index = 0
        config.port_last = 45100
        XCTAssertNil(tailrtc_create(&config))
    }
}
