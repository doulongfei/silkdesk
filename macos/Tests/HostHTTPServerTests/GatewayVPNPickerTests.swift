import AppKit
import XCTest
@testable import TailRemote

@MainActor
final class GatewayVPNPickerTests: XCTestCase {
    private let lan = GatewayAddress(name: "en0", ip: "192.168.0.33", prefix: 24, network: "home")
    private let peer = "100.85.2.7"

    private func tunnel(_ link: String, name: String = "utun100", ip: String = "100.90.118.57") throws -> GatewayAddress {
        try XCTUnwrap(VPNPolicy.candidate(name: name, index: 20, ip: ip, mask: 0xff000000,
                                          services: [], link: link))
    }

    private func descendants(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { descendants($0) }
    }

    private func panel(_ options: GatewayOptions, live: [GatewayAddress]) throws
        -> (GatewayNetworkPicker, NSButton, NSView) {
        _ = NSApplication.shared
        let picker = GatewayNetworkPicker(previous: options, current: [lan] + live)
        let root = try XCTUnwrap(picker.view().documentView)
        let toggles = descendants(root).compactMap { $0 as? NSButton }.filter { $0.title.contains("utun100") }
        XCTAssertEqual(toggles.count, 1)
        let toggle = try XCTUnwrap(toggles.first)
        XCTAssertEqual(toggle.state, .on)
        return (picker, toggle, root)
    }

    private func review(_ root: NSView) throws {
        let button = try XCTUnwrap(descendants(root).first { $0.identifier?.rawValue == "vpn.review" } as? NSButton)
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
    }

    func testTwoOfflineApprovalsAndOneLiveReplacement() throws {
        let first = try tunnel("A"), second = try tunnel("B"), current = try tunnel("C")
        let old = GatewayOptions(port: 7445, only: true, networks: [lan.network], identity: UUID(),
                                 delegatedVPN: [first.network, second.network])
        let (picker, _, root) = try panel(old, live: [current])
        let untouched = try picker.selection { [lan, current] }
        XCTAssertEqual(untouched.tunnelKeys, old.tunnelKeys)
        XCTAssertNil(current.approved(by: untouched))
        try review(root)
        XCTAssertThrowsError(try picker.selection { [lan, second] })
        XCTAssertThrowsError(try picker.selection { [lan] })
        let saved = try picker.selection { [lan, current] }
        XCTAssertEqual(saved.delegatedVPN, [current.network])
        XCTAssertEqual(saved.identity, old.identity)
        XCTAssertNil(first.approved(by: saved))
        XCTAssertNil(second.approved(by: saved))
        XCTAssertTrue(try XCTUnwrap(current.approved(by: saved)).delegated)
        XCTAssertEqual(lan.approved(by: saved), lan)
        let (reopened, _, controls) = try panel(saved, live: [current])
        XCTAssertFalse(descendants(controls).contains { $0.identifier?.rawValue == "vpn.review" })
        XCTAssertEqual(try reopened.selection { [lan, current] }, saved)
    }

    func testMatchingIdentityKeepsItsPolicyAndCleansHistoryOnlyWhileLive() throws {
        let previous = try tunnel("A"), current = try tunnel("B")
        let old = GatewayOptions(port: 7445, only: true, networks: [lan.network], identity: UUID(),
                                 vpn: [current.network: [peer + "/32"]], delegatedVPN: [previous.network])
        let (picker, _, _) = try panel(old, live: [current])
        XCTAssertThrowsError(try picker.selection { [lan, previous] })
        let saved = try picker.selection { [lan, current] }
        XCTAssertEqual(saved.vpn, old.vpn)
        XCTAssertNil(saved.delegatedVPN)
        XCTAssertEqual(saved.requiredLiveTunnels(replacing: old), [current.network])
        XCTAssertNil(previous.approved(by: saved))
    }

    func testOfflineRevocationRemovesAllIdentitiesOnlyForThatEndpoint() throws {
        let first = try tunnel("A"), second = try tunnel("B")
        let other = try tunnel("Z", name: "utun9", ip: "100.90.118.58")
        let old = GatewayOptions(port: 7445, only: true, networks: [lan.network], identity: UUID(),
                                 vpn: [first.network: [peer + "/32"]], delegatedVPN: [second.network, other.network])
        let (picker, toggle, _) = try panel(old, live: [other])
        XCTAssertEqual(try picker.selection { [lan, other] }.tunnelKeys, old.tunnelKeys)
        toggle.performClick(nil)
        let saved = try picker.selection { [lan, other] }
        XCTAssertEqual(saved.tunnelKeys, [other.network])
        XCTAssertNil(saved.vpn)
        XCTAssertEqual(lan.approved(by: saved), lan)
    }

    func testReconfirmationKeepsIPRestrictionAndRequiresExplicitDelegation() throws {
        let first = try tunnel("A"), second = try tunnel("B"), current = try tunnel("C")
        let old = GatewayOptions(port: 7445, only: true, networks: [lan.network], identity: UUID(),
                                 vpn: [first.network: [peer + "/32"]], delegatedVPN: [second.network])
        let (picker, _, root) = try panel(old, live: [current])
        try review(root)
        let saved = try picker.selection { [lan, current] }
        XCTAssertEqual(saved.vpn, [current.network: [peer + "/32"]])
        XCTAssertNil(saved.delegatedVPN)
        let mode = try XCTUnwrap(descendants(root).compactMap { $0 as? NSPopUpButton }.first)
        mode.selectItem(at: 0)
        let delegated = try picker.selection { [lan, current] }
        XCTAssertTrue(delegated.needsDelegationConfirmation(previous: old))
    }

    func testConflictingListsRequireNewInput() throws {
        let first = try tunnel("A"), second = try tunnel("B"), current = try tunnel("C")
        let old = GatewayOptions(port: 7445, only: true, networks: [lan.network], identity: UUID(),
                                 vpn: [first.network: [peer + "/32"], second.network: ["10.0.0.1/32"]])
        let (picker, _, root) = try panel(old, live: [current])
        try review(root)
        XCTAssertThrowsError(try picker.selection { [lan, current] })
        let field = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTextField }.first { $0.placeholderString != nil })
        field.stringValue = peer
        XCTAssertEqual(try picker.selection { [lan, current] }.vpn, [current.network: [peer + "/32"]])
    }
}
