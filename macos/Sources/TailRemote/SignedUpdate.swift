import CryptoKit
import Foundation

/// Authenticate the exact payload bytes before interpreting any download URL.
/// A signing key is independent from the certificate used by codesign.
enum SignedUpdate {
    struct Envelope: Codable {
        let payload: Data
        let signature: Data
    }
    enum Failure: LocalizedError {
        case rejected
        var errorDescription: String? { "SilkDesk could not authenticate this update. Nothing was installed." }
    }

    static func verify(_ data: Data, key: Data, channel: String) throws -> UpdateManifest {
        guard data.count <= 256 * 1024,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              verifier.isValidSignature(envelope.signature, for: envelope.payload),
              let json = try? JSONObject.decode(envelope.payload),
              json["product"] as? String == Product.bundleID,
              json["channel"] as? String == channel,
              let version = json["version"] as? String,
              let order = SemVer.parseStrict(version),
              channel == "beta" || order[3] == 1,
              version.first?.isNumber == true,
              version == version.trimmingCharacters(in: .whitespacesAndNewlines)
        else { throw Failure.rejected }
        let manifest = try UpdateManifest(data: envelope.payload)
        guard let original = json["platforms"] as? [String: Any], original.count == 1,
              original["macos-arm64"] != nil || original["macos"] != nil,
              manifest.platforms["macos-arm64"] != nil || manifest.platforms["macos"] != nil
        else { throw Failure.rejected }
        for (platform, asset) in manifest.platforms {
            let arch = platform == "macos-x86_64" ? "x86_64" : "arm64"
            guard asset.version == nil || asset.version == version,
                  asset.sha256.utf8.count == 64, asset.sha256.allSatisfy({ $0.isHexDigit }),
                  asset.urls == nil, asset.xzUrl == nil, asset.xzUrls == nil,
                  asset.xzArm64Url == nil, asset.xzArm64Urls == nil,
                  asset.url == Product.downloadBase + "v\(version)/SilkDesk-\(version)-\(arch).zip"
            else { throw Failure.rejected }
        }
        #if arch(x86_64)
        guard manifest.platforms["macos-x86_64"] != nil else { throw Failure.rejected }
        #endif
        return manifest
    }
}
