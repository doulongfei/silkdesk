import Foundation
import Darwin

extension DirectNetworkConfig {
    static let disabledPrefix = "tr-argon2id-disabled:"
    var fixedDisabled: Bool { token.hasPrefix(Self.disabledPrefix) }
    var fixedVerifier: String { fixedDisabled ? String(token.dropFirst(Self.disabledPrefix.count)) : token }
    var protectedCode: Bool { token.hasPrefix("tr-argon2id-") }

    static func validNewCode(_ value: String) -> Bool {
        (4...128).contains(value.unicodeScalars.count) &&
            value.trimmingCharacters(in: .whitespacesAndNewlines) == value &&
            !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

/// No bearer credential goes through the argument list or the environment.
/// Serialize memory-hard operations even when multiple clients submit at once.
actor AccessCode {
    static let shared = AccessCode()
    private let binary: URL
    init(binary: URL? = nil) {
        self.binary = binary ?? ProcessInfo.processInfo.environment["TR_GATEWAY_TEST_BINARY"]
            .flatMap { path in Bundle.main.bundleURL.pathExtension == "app" ? nil : URL(fileURLWithPath: path) }
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TailRemoteGateway")
    }

    func process(_ value: String, against record: String = "") throws -> String {
        guard DirectNetworkConfig.validNewCode(value) else { return "" }
        let task = Process(), input = Pipe(), output = Pipe()
        task.executableURL = binary
        task.arguments = ["--credential"]
        task.environment = [:]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        let bytes = try JSONEncoder().encode(["value": value, "record": record])
        try task.run()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try input.fileHandleForWriting.write(contentsOf: bytes)
            try input.fileHandleForWriting.close()
        } catch { task.terminate(); throw error }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

struct IdlePolicy: Equatable, Sendable {
    static let choices = [5, 10, 15, 30, 60, 0]
    var minutes = 10
    var warn = true
    var grace = 120
    static let graceChoices = [60, 120, 300, 600]
    static var saved: Self {
        let settings = UserDefaults.standard
        let value = settings.object(forKey: "directIdle.minutes") as? Int ?? 10
        let seconds = settings.integer(forKey: "directIdle.grace")
        return Self(minutes: choices.contains(value) ? value : 10,
                    warn: settings.object(forKey: "directIdle.warn") as? Bool ?? true,
                    grace: graceChoices.contains(seconds) ? seconds : 120)
    }
    func save() {
        UserDefaults.standard.set(grace, forKey: "directIdle.grace")
        UserDefaults.standard.set(minutes, forKey: "directIdle.minutes")
        UserDefaults.standard.set(warn, forKey: "directIdle.warn")
    }
}
