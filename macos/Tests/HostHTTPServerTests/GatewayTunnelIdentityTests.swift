import AppKit
import Darwin
import XCTest
@testable import TailRemote

@MainActor
final class GatewayTunnelIdentityTests: XCTestCase {
    private let ip = "100.85.1.9"
    private let mask: UInt32 = 0xff000000

    private func row(_ anchor: String) throws -> GatewayAddress {
        try XCTUnwrap(VPNPolicy.candidate(name: "utun100", index: 20, ip: ip, mask: mask,
                                          services: [], link: anchor))
    }

    private func observe(boot: String? = "boot-A", generation: UInt64? = 24) throws -> GatewayAddress {
        var now = GatewayTunnelIdentity()
        return try row(now.observe(name: "utun100", index: 20, ip: ip, mask: mask,
                                   previous: .init(), boot: boot, generation: generation))
    }

    func testPickerUnderTrafficAndInterfaceReuse() throws {
        _ = NSApplication.shared
        let lan = GatewayAddress(name: "en0", ip: "192.168.1.9", prefix: 24, network: "home")
        let options = GatewayOptions(port: 7445, only: true, networks: [lan.network], identity: UUID())
        func picker(_ address: GatewayAddress) throws -> GatewayNetworkPicker {
            let picker = GatewayNetworkPicker(previous: options, current: [lan, address])
            let document = try XCTUnwrap(picker.view().documentView)
            let stack = try XCTUnwrap(document.subviews.compactMap { $0 as? NSStackView }.first)
            let button = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSButton }
                .first { $0.title.contains("utun100") })
            XCTAssertEqual(button.state, .off)
            button.performClick(nil)
            return picker
        }
        // Replay the old timestamp-based key with just one second of traffic.
        let legacy = try picker(row("1000.0"))
        let changed = try row("1001.0")
        XCTAssertThrowsError(try legacy.selection { [lan, changed] })

        let original = try observe()
        let panel = try picker(original)
        let live = try observe()
        let saved = try panel.selection { [lan, live] }
        XCTAssertEqual(saved.delegatedVPN, [original.network])
        XCTAssertEqual(live.approved(by: saved)?.cidr, ip + "/32")
        XCTAssertEqual(lan.approved(by: saved), lan)
        XCTAssertNil(changed.approved(by: saved))
        var restricted = options
        restricted.vpn = [changed.network: ["100.85.2.7/32"]]
        XCTAssertNil(live.approved(by: restricted))
        XCTAssertTrue(saved.needsDelegationConfirmation(previous: restricted))
        XCTAssertFalse(saved.needsDelegationConfirmation(previous: options))
        XCTAssertFalse(saved.needsDelegationConfirmation(previous: saved))
        for other in [try observe(boot: "boot-B"), try observe(generation: 25)] {
            XCTAssertNil(other.approved(by: saved))
            XCTAssertThrowsError(try panel.selection { [lan, other] })
        }
        XCTAssertThrowsError(try panel.selection { [lan] })
    }

    func testFallbackOnlyAcrossContinuousScans() {
        var previous = GatewayTunnelIdentity()
        func scan(index: UInt32 = 20) -> String {
            var next = GatewayTunnelIdentity()
            let anchor = next.observe(name: "utun100", index: index, ip: ip, mask: mask,
                                      previous: previous, boot: "A", generation: nil)
            previous = next
            return anchor
        }
        let first = scan()
        XCTAssertEqual(scan(), first)
        XCTAssertNotEqual(scan(index: 21), first)
        let second = scan()
        previous = GatewayTunnelIdentity()
        XCTAssertNotEqual(scan(), second)
    }

    func testNativeInterfaceGenerationDuringTraffic() throws {
        let first = GatewayTunnelIdentity.generation("lo0")
        XCTAssertNil(GatewayTunnelIdentity.generation("silk-invalid"))
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/sbin/ping")
        task.arguments = ["-c", "2", "127.0.0.1"]
        task.standardOutput = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
        XCTAssertEqual(GatewayTunnelIdentity.generation("lo0"), first)
        print("Gateway tunnel identity: boot available = \(GatewayTunnelIdentity.boot != nil), generation available = \(first != nil)")
    }
}
