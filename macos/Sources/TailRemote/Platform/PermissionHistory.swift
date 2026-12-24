import Foundation
import Security

enum MacPermission: String, CaseIterable {
    case screen, control

    var legacyKey: String { "TailRemote.\(rawValue)PermissionPrompted" }
    var service: String { self == .screen ? "ScreenCapture" : "Accessibility" }
    var settings: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(service)")! }

    // Fixed literals only. Never passed to a shell or a remote API.
    var resetCommand: String { "/usr/bin/tccutil reset \(service) com.reddawn.tailremote" }
}

struct PermissionIdentity: Codable, Equatable {
    let bundleID: String
    let teamID: String?
    let requirement: String?
    let path: String
    let build: String

    private static let flags = SecCSFlags(rawValue: 0)

    static func current() -> Self {
        let bundle = Bundle.main
        var running: SecCode?
        var disk: SecStaticCode?
        var requirement: SecRequirement?
        var description: CFString?
        var info: CFDictionary?
        if SecCodeCopySelf(flags, &running) == errSecSuccess, let running,
           SecCodeCopyStaticCode(running, flags, &disk) == errSecSuccess, let disk {
            if SecCodeCopyDesignatedRequirement(disk, flags, &requirement) == errSecSuccess, let requirement {
                SecRequirementCopyString(requirement, flags, &description)
            }
            SecCodeCopySigningInformation(disk, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        }
        let attributes = info as? [String: Any]
        return Self(bundleID: bundle.bundleIdentifier ?? "",
                    teamID: attributes?[kSecCodeInfoTeamIdentifier as String] as? String,
                    requirement: description as String?,
                    path: bundle.bundleURL.resolvingSymlinksInPath().path,
                    build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
    }

    static func acceptsUpgrade(at app: URL) -> Bool {
        var code: SecCode?
        var installed: SecStaticCode?
        var candidate: SecStaticCode?
        var original: SecRequirement?
        var incoming: SecRequirement?
        guard SecCodeCopySelf(flags, &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, flags, &installed) == errSecSuccess, let installed,
              SecStaticCodeCreateWithPath(app as CFURL, flags, &candidate) == errSecSuccess, let candidate,
              SecCodeCopyDesignatedRequirement(installed, flags, &original) == errSecSuccess, let original,
              SecCodeCopyDesignatedRequirement(candidate, flags, &incoming) == errSecSuccess, let incoming
        else { return false }
        return SecStaticCodeCheckValidity(candidate, flags, original) == errSecSuccess &&
            SecCodeCheckValidity(code, flags, incoming) == errSecSuccess
    }

    // Test the earlier grant's requirement against this process. A version,
    // path, certificate renewal or CDHash change alone cannot decide access.
    static func satisfies(_ original: String) -> Bool? {
        var running: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf(flags, &running) == errSecSuccess, let running,
              SecRequirementCreateWithString(original as CFString, flags, &requirement) == errSecSuccess,
              let requirement else { return nil }
        let status = SecCodeCheckValidity(running, flags, requirement)
        if status == errSecSuccess { return true }
        return status == errSecCSReqFailed ? false : nil
    }
}

enum PermissionPhase: Equatable {
    case notRequested, requesting, granted, notGranted, restartSuggested, identityChanged, recoverySuggested
}

struct PermissionStatus: Equatable {
    var screen: PermissionPhase = .notRequested
    var control: PermissionPhase = .notRequested

    var missing: [MacPermission] {
        MacPermission.allCases.filter { ($0 == .screen ? screen : control) != .granted }
    }
    var commands: String { missing.map(\.resetCommand).joined(separator: "\n") }
}

/// Local hints only. The system checks are authoritative for every operation.
@MainActor
final class PermissionHistory {
    private struct Record: Codable, Equatable {
        var success: PermissionIdentity?
        var asked: PermissionIdentity?
        var lastResult: Bool?
        var legacyPrompt = false
    }
    enum Action { case none, request, settings }
    private let defaults: UserDefaults
    private let satisfies: (String) -> Bool?
    private var checks: [String: Bool] = [:]
    private var unknown = Set<String>()
    private var records: [MacPermission: Record] = [:]
    private var requests: [MacPermission: ContinuousClock.Instant] = [:]
    let identity: PermissionIdentity
    private(set) var status = PermissionStatus()

    init(defaults: UserDefaults = .standard, identity: PermissionIdentity = .current(),
         satisfies: @escaping (String) -> Bool? = PermissionIdentity.satisfies) {
        self.defaults = defaults
        self.identity = identity
        self.satisfies = satisfies
        for kind in MacPermission.allCases {
            if let data = defaults.data(forKey: Self.key(kind)),
               let record = try? JSONDecoder().decode(Record.self, from: data) {
                records[kind] = record
            } else if defaults.bool(forKey: kind.legacyKey) {
                // A #45 prompt is neither proof of consent nor a reason to
                // suppress a first request by this signed build.
                save(Record(legacyPrompt: true), kind)
            }
        }
    }

    private static func key(_ kind: MacPermission) -> String { "TailRemote.permissions.v1." + kind.rawValue }
    private func save(_ record: Record, _ kind: MacPermission) {
        guard records[kind] != record, let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.key(kind))
        records[kind] = record
        defaults.removeObject(forKey: kind.legacyKey)
    }

    private func compatible(_ old: PermissionIdentity) -> Bool? {
        if old.bundleID != identity.bundleID { return false }
        guard let original = old.requirement, !original.isEmpty else { return nil }
        if identity.requirement == original { return true }
        if let known = checks[original] { return known }
        if unknown.contains(original) { return nil }
        if let match = satisfies(original) { checks[original] = match; return match }
        unknown.insert(original)
        return nil
    }

    private func phase(_ kind: MacPermission, granted: Bool, now: ContinuousClock.Instant) -> PermissionPhase {
        var record = records[kind] ?? Record()
        record.lastResult = granted
        defer { save(record, kind) }
        if granted {
            requests.removeValue(forKey: kind)
            record.success = identity
            record.asked = identity
            record.legacyPrompt = false
            return .granted
        }
        if let since = requests[kind] {
            if since.duration(to: now) < .seconds(15) { return .requesting }
            return .restartSuggested
        }
        if let success = record.success {
            if compatible(success) == false { return .identityChanged }
            return .recoverySuggested
        }
        if record.legacyPrompt { return .recoverySuggested }
        return record.asked == nil ? .notRequested : .notGranted
    }

    func observe(screen: Bool, control: Bool, now: ContinuousClock.Instant = .now) {
        status = PermissionStatus(screen: phase(.screen, granted: screen, now: now),
                                  control: phase(.control, granted: control, now: now))
    }

    func action(_ kind: MacPermission, granted: Bool, retry: Bool = false,
                now: ContinuousClock.Instant = .now) -> Action {
        guard !granted else { return .none }
        if let start = requests[kind], start.duration(to: now) < .seconds(15) { return .settings }
        var record = records[kind] ?? Record()
        if !retry, let asked = record.asked,
           (asked == identity || compatible(asked) == true) { return .settings }
        record.asked = identity
        save(record, kind)
        requests[kind] = now
        return .request
    }

    func lastGrant(_ kind: MacPermission) -> PermissionIdentity? { records[kind]?.success }
}
