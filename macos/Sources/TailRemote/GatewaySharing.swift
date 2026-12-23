import Foundation

// Only publish links after a verified handshake. In dual mode the existing
// HTTP listener is still usable explicitly, never a QR fallback on TLS failure.
@MainActor
enum GatewayViewModel {
    static weak var sessions: DirectSessionManager?
    static var ready: GatewayPlan?
    static var error: String?
    static var usingGateway: Bool { UserDefaults.standard.object(forKey: GatewayOptions.key) != nil }
    static var interfaces: [DirectNetworkInterface] {
        guard usingGateway else { return DirectNetwork.interfaces() }
        guard let ready else { return [] }
        return ready.addresses.map {
            let origin = "https://\($0.ip):\(ready.options.port)"
            return DirectNetworkInterface(name: $0.name, address: $0.ip, label: "\($0.name) · \($0.ip)", httpsPort: ready.options.port, invitation: sessions?.invitation(for: origin))
        }
    }
}

extension DirectNetworkInterface {
    func share(port: UInt16, token: String, qr: Bool = false) -> String {
        if let httpsPort {
            let base = "https://\(address):\(httpsPort)"
            return invitation.map { base + "/invite/" + $0 } ?? base
        }
        return qr ? DirectNetwork.qrURL(ip: address, port: port, token: token)
                  : DirectNetwork.shareURL(ip: address, port: port, token: token)
    }
    func base(port: UInt16) -> String {
        if let httpsPort { return "https://\(address):\(httpsPort)" }
        return DirectNetwork.baseURL(ip: address, port: port)
    }
}
