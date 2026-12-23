import Foundation

// Only publish links after a verified handshake. In dual mode the existing
// HTTP listener is still usable explicitly, never a QR fallback on TLS failure.
@MainActor
enum GatewaySharing {
    static var ready: GatewayPlan?
    static var error: String?
    static var usingGateway: Bool { UserDefaults.standard.object(forKey: GatewayOptions.key) != nil }
    static var interfaces: [DirectNetworkInterface] {
        guard usingGateway else { return DirectNetwork.interfaces() }
        guard let ready else { return [] }
        return ready.addresses.map {
            DirectNetworkInterface(name: $0.name, address: $0.ip, label: "\($0.name) · \($0.ip)", httpsPort: ready.options.port)
        }
    }
}

extension DirectNetworkInterface {
    func share(port: UInt16, token: String, qr: Bool = false) -> String {
        if let httpsPort {
            let base = "https://\(address):\(httpsPort)"
            return DirectNetworkConfig.isShortToken(token) ? base + "/t/" + token : base + "/?token=" + token
        }
        return qr ? DirectNetwork.qrURL(ip: address, port: port, token: token)
                  : DirectNetwork.shareURL(ip: address, port: port, token: token)
    }
    func base(port: UInt16) -> String {
        if let httpsPort { return "https://\(address):\(httpsPort)" }
        return DirectNetwork.baseURL(ip: address, port: port)
    }
}
