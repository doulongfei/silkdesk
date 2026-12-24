import Foundation

struct UpdateManifest: Sendable {
    struct PlatformAsset: Sendable {
        let version: String?
        let urls: [String]?
        let url: String?
        let sha256: String
        let xzUrls: [String]?
        let xzUrl: String?
        let xzSha256: String?
        let xzArm64Urls: [String]?
        let xzArm64Url: String?
        let xzArm64Sha256: String?

        init?(dictionary dict: [String: Any]) {
            guard let sha256 = dict["sha256"] as? String else { return nil }
            let rawVersion = (dict["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.version = rawVersion?.isEmpty == false ? rawVersion : nil
            self.urls = dict["urls"] as? [String]
            self.url = dict["url"] as? String
            self.sha256 = sha256
            self.xzUrls = dict["xzUrls"] as? [String]
            self.xzUrl = (dict["xzUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawXzSha = (dict["xzSha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.xzSha256 = rawXzSha?.isEmpty == false ? rawXzSha : nil
            self.xzArm64Urls = dict["xzArm64Urls"] as? [String]
            self.xzArm64Url = (dict["xzArm64Url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawXzArm64Sha = (dict["xzArm64Sha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.xzArm64Sha256 = rawXzArm64Sha?.isEmpty == false ? rawXzArm64Sha : nil
        }

        var resolvedURLs: [URL] {
            let raw = (urls?.isEmpty == false ? urls! : (url.map { [$0] } ?? []))
            return raw.compactMap { URL(string: $0) }
        }

        var resolvedXzURLs: [URL] {
            let raw = (xzUrls?.isEmpty == false ? xzUrls! : (xzUrl.flatMap { $0.isEmpty ? nil : [$0] } ?? []))
            return raw.compactMap { URL(string: $0) }
        }

        var resolvedXzArm64URLs: [URL] {
            let raw = (xzArm64Urls?.isEmpty == false ? xzArm64Urls! : (xzArm64Url.flatMap { $0.isEmpty ? nil : [$0] } ?? []))
            return raw.compactMap { URL(string: $0) }
        }

        func preferredDownload(supportsArm64Xz: Bool) -> (urls: [URL], sha256: String)? {
            if supportsArm64Xz, !resolvedXzArm64URLs.isEmpty, let sha = xzArm64Sha256 {
                return (resolvedXzArm64URLs, sha.lowercased())
            }
            if !resolvedXzURLs.isEmpty, let sha = xzSha256 {
                return (resolvedXzURLs, sha.lowercased())
            }
            guard !resolvedURLs.isEmpty else { return nil }
            return (resolvedURLs, sha256.lowercased())
        }
    }

    let version: String?
    let notes: String?
    let notesI18n: [String: String]?
    let platforms: [String: PlatformAsset]

    init(data: Data) throws {
        let dict = try JSONObject.decode(data)
        let rawVersion = (dict["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let topVersion = rawVersion?.isEmpty == false ? rawVersion : nil
        guard let rawPlatforms = dict["platforms"] as? [String: Any] else {
            throw NSError(domain: "SilkDeskUpdater", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Invalid update manifest."
            ])
        }
        var parsedPlatforms: [String: PlatformAsset] = [:]
        for (k, v) in rawPlatforms {
            if let obj = v as? [String: Any], let asset = PlatformAsset(dictionary: obj) { parsedPlatforms[k] = asset }
        }
        if let extensionData = dict["additionalPlatforms"] {
            guard let extra = extensionData as? [String: Any], extra.count == 1,
                  let raw = extra["macos-x86_64"] as? [String: Any],
                  let intel = PlatformAsset(dictionary: raw), rawPlatforms["macos-x86_64"] == nil else {
                throw SignedUpdate.Failure.rejected
            }
            parsedPlatforms["macos-x86_64"] = intel
        }
        guard topVersion != nil || parsedPlatforms.values.contains(where: { $0.version != nil }) else {
            throw NSError(domain: "SilkDeskUpdater", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Invalid update manifest."
            ])
        }
        self.version = topVersion
        self.notes = dict["notes"] as? String
        self.notesI18n = dict["notesI18n"] as? [String: String]
        self.platforms = parsedPlatforms
    }

    func localizedNotes(for langCode: String) -> String {
        if let localized = notesI18n?[langCode], !localized.isEmpty {
            return localized
        }
        return notes ?? ""
    }

    func assetForCurrentMac() -> PlatformAsset? {
        #if arch(arm64)
        return platforms["macos-arm64"] ?? platforms["macos"]
        #else
        return platforms["macos-x86_64"] ?? platforms["macos"]
        #endif
    }
}

struct UpdateRelease: Equatable, Sendable {
    let version: String
    let notes: String
    let urls: [URL]
    let sha256: String
}
