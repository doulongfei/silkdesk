import AppKit
import XCTest
@testable import TailRemote

final class StatusBadgeAppearanceTests: XCTestCase {
    private struct RGBA {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat
    }

    private func srgb(_ color: NSColor?, in appearance: NSAppearance) -> RGBA? {
        guard let color else { return nil }
        var out: RGBA?
        appearance.performAsCurrentDrawingAppearance {
            guard let rgb = color.usingColorSpace(.sRGB) else { return }
            out = RGBA(r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent, a: rgb.alphaComponent)
        }
        return out
    }

    private func srgb(_ cgColor: CGColor?) -> RGBA? {
        guard let cgColor, let rgb = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB) else { return nil }
        return RGBA(r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent, a: rgb.alphaComponent)
    }

    private func composite(_ fg: RGBA, over bg: RGBA) -> RGBA {
        let a = fg.a
        return RGBA(
            r: fg.r * a + bg.r * (1 - a),
            g: fg.g * a + bg.g * (1 - a),
            b: fg.b * a + bg.b * (1 - a),
            a: 1
        )
    }

    private func relativeLuminance(_ c: RGBA) -> CGFloat {
        func linear(_ v: CGFloat) -> CGFloat {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    private func contrastRatio(_ fg: RGBA, against bg: RGBA) -> CGFloat {
        let l1 = relativeLuminance(composite(fg, over: bg))
        let l2 = relativeLuminance(bg)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func makeReadyState(connections: Int, interfaces: [DirectNetworkInterface] = [],
                                deviceName: String = "Test Mac") -> HubState {
        HubState(
            languageCode: "en",
            deviceName: deviceName,
            remoteURL: nil,
            networkError: nil,
            displayError: nil,
            screenRecording: true,
            accessibility: true,
            launchAtLogin: false,
            lockScreenAccess: false,
            connections: connections,
            peers: [],
            incomingPeerIDs: [],
            connectingPeerIDs: [],
            wakingPeerIDs: [],
            peerWakeFeedback: [:],
            copiedPeerID: nil,
            discovering: false,
            discoveryError: nil,
            copied: false,
            directEnabled: true,
            directPort: 7444,
            directToken: "tok123",
            directInterfaces: interfaces,
            selectedDirectAddress: "",
            directError: nil,
            directCopied: false,
            shareTab: .direct,
            aiCopiedTarget: nil,
            updaterState: .idle,
            appVersion: "2.2.0"
        )
    }

    @MainActor
    func testDirectStatusRequiresAtLeastOneUsableAddressForPartial() {
        var down = makeReadyState(connections: 1)
        down.gatewayIssues = ["100.90.118.57": "bind"]
        XCTAssertEqual(down.directAvailability, .unavailable)
        let lan = DirectNetworkInterface(name: "en0", address: "192.168.1.10", label: "LAN", httpsPort: 7445)
        var healthy = makeReadyState(connections: 0, interfaces: [lan])
        XCTAssertEqual(healthy.directAvailability, .ready)
        healthy.gatewayIssues = down.gatewayIssues
        XCTAssertEqual(healthy.directAvailability, .partial)
    }

    @MainActor
    func testPreferencesKeepFixedGeometryAcrossAllSections() throws {
        _ = NSApplication.shared
        let model = HubViewModel(host: HostController(), onSyncTailnet: { $0() },
                                 onOpenPeer: { _ in }, onPeersUpdated: { _ in }, readRecent: { [:] })
        let vc = HubViewController(model: model)
        _ = vc.view
        defer { vc.closeDetails() }
        let vpn = DirectNetworkInterface(name: "utun100", address: "100.90.118.57", label: "VPN", httpsPort: 7445)
        let name = String(repeating: "StudioMac", count: 7)
        vc.render(makeReadyState(connections: 1, interfaces: [vpn], deviceName: name))
        vc.showPreferences()
        let panel = try XCTUnwrap(vc.launchAtLoginCheckbox.window)
        let root = try XCTUnwrap(panel.contentView)
        panel.layoutIfNeeded()
        let initial = panel.frame
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        for i in [1, 2, 3, 4, 5, 6, 0, 1] {
            let section = try XCTUnwrap(descendants(root).first {
                $0.identifier?.rawValue == "settings.section.\(i)"
            } as? ModernButton)
            XCTAssertEqual(section.bounds.width, 150, accuracy: 1)
            XCTAssertTrue(section.accessibilityPerformPress())
            panel.layoutIfNeeded()
            XCTAssertEqual(panel.frame, initial)
            XCTAssertEqual(root.bounds.size, NSSize(width: 600, height: 390))
            if i == 1 {
                let address = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTextField }.first {
                    $0.stringValue.contains(vpn.base(port: 7444))
                })
                // AppKit text fields extend beyond their Auto Layout alignment rect.
                XCTAssertEqual(address.alignmentRect(forFrame: address.frame).width, 366, accuracy: 1)
                let device = try XCTUnwrap(descendants(root).compactMap { $0 as? NSTextField }.first {
                    $0.stringValue.contains(name)
                })
                XCTAssertGreaterThan(device.bounds.height, address.bounds.height)
                XCTAssertTrue(root.bounds.contains(device.convert(device.bounds, to: root)))
                XCTAssertGreaterThanOrEqual(address.bounds.height + 1, address.fittingSize.height)
                XCTAssertTrue(root.bounds.contains(address.convert(address.bounds, to: root)))
            }
            if i == 6 {
                let labels = descendants(root).compactMap { ($0 as? ModernButton)?.accessibilityLabel() }
                XCTAssertTrue(labels.contains(lanText("项目官网", "Website")))
                XCTAssertFalse(labels.contains(lanText("源代码", "Source code")))
            }
        }
    }

    @MainActor
    func testSettingsAndAddressRowsSurviveNetworkChanges() throws {
        _ = NSApplication.shared
        let model = HubViewModel(host: HostController(), onSyncTailnet: { $0() },
                                 onOpenPeer: { _ in }, onPeersUpdated: { _ in }, readRecent: { [:] })
        let vc = HubViewController(model: model)
        _ = vc.view
        defer { vc.closeDetails() }
        let lan = DirectNetworkInterface(name: "en0", address: "192.168.10.20", label: "Wi-Fi")
        let vpn = DirectNetworkInterface(name: "utun100", address: "100.90.118.57", label: "VPN", httpsPort: 7445)
        vc.render(makeReadyState(connections: 1, interfaces: [lan, vpn]))
        XCTAssertEqual(vc.directCard.visibleAddressCount, 2)
        vc.showPreferences()
        let settings = try XCTUnwrap(vc.launchAtLoginCheckbox.window)
        XCTAssertTrue(settings.isVisible)
        XCTAssertTrue(vc.remoteUnlockCheckbox.window === settings)
        settings.layoutIfNeeded()
        XCTAssertGreaterThan(vc.launchAtLoginCheckbox.bounds.width, 0)

        func findQR(_ root: NSView, _ address: String) -> ModernButton? {
            if root.identifier?.rawValue == "qr." + address { return root as? ModernButton }
            for child in root.subviews {
                if let button = findQR(child, address) { return button }
            }
            return nil
        }
        // A gateway address with no valid invitation must not display a QR fallback.
        let unavailable = try XCTUnwrap(findQR(vc.directCard.view, vpn.address))
        XCTAssertFalse(unavailable.accessibilityPerformPress())
        let available = try XCTUnwrap(findQR(vc.directCard.view, lan.address))
        XCTAssertTrue(available.accessibilityPerformPress())
        XCTAssertEqual(vc.directCard.expandedOrigin, lan.base(port: 7444))
        vc.render(makeReadyState(connections: 1, interfaces: [vpn]))
        XCTAssertNil(vc.directCard.expandedOrigin)
        XCTAssertEqual(vc.directCard.visibleAddressCount, 1)
        vc.render(makeReadyState(connections: 1, interfaces: [vpn, lan]))
        XCTAssertNil(vc.directCard.expandedOrigin)
        XCTAssertEqual(vc.directCard.visibleAddressCount, 2)
        vc.closeDetails()
        XCTAssertFalse(settings.isVisible)
    }

    @MainActor
    func testStatusBadgeAdaptsAcrossAppearanceTransitionsWithUnchangedState() throws {
        _ = NSApplication.shared
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let light = try XCTUnwrap(NSAppearance(named: .aqua))

        let model = HubViewModel(
            host: HostController(),
            onSyncTailnet: { $0() },
            onOpenPeer: { _ in },
            onPeersUpdated: { _ in },
            readRecent: { [:] }
        )
        let vc = HubViewController(model: model)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: HubTheme.windowWidth, height: HubTheme.initialHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = vc
        _ = vc.view

        let transitions: [(NSAppearance, NSAppearance, Bool)] = [
            (dark, light, false),
            (light, dark, true)
        ]

        for connections in [0, 1] {
            let state = makeReadyState(connections: connections)
            for (initial, target, expectLightText) in transitions {
                window.appearance = initial
                initial.performAsCurrentDrawingAppearance {
                    vc.render(state, force: true)
                }
                window.layoutIfNeeded()

                window.appearance = target
                vc.render(state)
                window.layoutIfNeeded()

                let textColor = try XCTUnwrap(srgb(vc.statusLabel.textColor, in: vc.statusLabel.effectiveAppearance))
                let rootBg = try XCTUnwrap(srgb(vc.rootView.layer?.backgroundColor))
                let pillFill = try XCTUnwrap(srgb(vc.statusPill.layer?.backgroundColor))
                let pillBg = composite(pillFill, over: rootBg)
                let textLum = relativeLuminance(textColor)
                let contrast = contrastRatio(textColor, against: pillBg)

                if expectLightText {
                    XCTAssertGreaterThan(textLum, 0.7, "Expected light badge text in dark mode (connections=\(connections))")
                } else {
                    XCTAssertLessThan(textLum, 0.2, "Expected dark badge text in light mode (connections=\(connections))")
                }
                XCTAssertGreaterThanOrEqual(
                    contrast,
                    7.0,
                    "Expected WCAG AAA contrast >= 7.0 (got \(contrast), connections=\(connections), target=\(target.name.rawValue))"
                )
            }
        }
    }

    @MainActor
    func testInactiveShareTabAndOfflinePeerDotsAdaptAcrossAppearanceTransitions() throws {
        _ = NSApplication.shared
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let light = try XCTUnwrap(NSAppearance(named: .aqua))

        let tab = ShareTabButton(title: "Direct", onSelect: {})
        let offlinePeer = DesktopPeer(
            id: "peer-offline",
            name: "Sleeping Mac",
            available: false,
            deviceType: "desktop"
        )
        let peerRow = PeerRow(
            peer: offlinePeer,
            incoming: false,
            isConnecting: false,
            onConnect: { _ in },
            onWake: { _ in },
            onCopyURL: { _ in },
            onOpenTroubleshooting: {}
        )

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        container.addSubview(tab.control)
        container.addSubview(peerRow.view)
        let window = NSWindow(
            contentRect: container.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = container

        for (initial, target, expectLightDot) in [(dark, light, false), (light, dark, true)] {
            window.appearance = initial
            initial.performAsCurrentDrawingAppearance {
                tab.update(selected: false, active: false)
                peerRow.update(
                    peer: offlinePeer,
                    incoming: false,
                    isConnecting: false,
                    isWaking: false,
                    wakeFeedback: nil,
                    copiedURL: false,
                    lang: AppLanguage.shared
                )
            }
            window.layoutIfNeeded()

            window.appearance = target
            window.layoutIfNeeded()

            let tabDotColor = try XCTUnwrap(srgb(tab.dot.layer?.backgroundColor))
            let peerDotColor = try XCTUnwrap(srgb(peerRow.statusDot.layer?.backgroundColor))

            if expectLightDot {
                XCTAssertGreaterThan(relativeLuminance(tabDotColor), 0.7)
                XCTAssertGreaterThan(relativeLuminance(peerDotColor), 0.7)
            } else {
                XCTAssertLessThan(relativeLuminance(tabDotColor), 0.2)
                XCTAssertLessThan(relativeLuminance(peerDotColor), 0.2)
            }
        }
    }
}
