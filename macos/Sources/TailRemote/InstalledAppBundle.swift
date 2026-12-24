import Foundation
import MachO

// Accept the actual release grammar only. A stable release sorts after
// every beta of the same numeric version. Compare beta counters numerically.
enum SemVer {
    static func parseStrict(_ raw: String) -> [Int]? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "v" || value.first == "V" { value.removeFirst() }
        let parts = value.components(separatedBy: "-beta.")
        guard parts.count <= 2 else { return nil }
        func number(_ str: String) -> Int? {
            guard !str.isEmpty, str.utf8.allSatisfy({ (48...57).contains($0) }),
                  str == "0" || str.first != "0" else { return nil }
            return Int(str)
        }
        let core = parts[0].components(separatedBy: ".")
        guard core.count == 3 else { return nil }
        var order = core.compactMap(number)
        guard order.count == 3 else { return nil }
        if parts.count == 2 {
            guard let n = number(parts[1]), n > 0 else { return nil }
            order += [0, n]
        } else { order += [1, 0] }
        return order
    }

    static func isNewer(_ remote: String, than local: String) -> Bool {
        guard let r = parseStrict(remote), let l = parseStrict(local) else { return false }
        return l.lexicographicallyPrecedes(r)
    }
}

struct InstalledAppBundle: Equatable, Sendable {
    static let expectedBundleIdentifier = Product.bundleID
    static let expectedPackageType = "APPL"

    let bundleURL: URL
    let executableURL: URL
    let executableName: String
    let version: String

    static func currentProcessExecutableURL() -> URL? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let path = String(cString: buffer)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func lstatMode(_ path: String) -> mode_t? {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT
    }

    static func resolve(executableURL: URL?) -> InstalledAppBundle? {
        guard let executableURL,
              let realExec = realPath(executableURL.path),
              lstatMode(realExec) == S_IFREG else {
            return nil
        }
        let realExecURL = URL(fileURLWithPath: realExec)
        let macosDir = realExecURL.deletingLastPathComponent()
        let contentsDir = macosDir.deletingLastPathComponent()
        let appURL = contentsDir.deletingLastPathComponent()
        guard macosDir.lastPathComponent == "MacOS",
              contentsDir.lastPathComponent == "Contents" else {
            return nil
        }
        return validate(appBundleURL: appURL, expectedExecutableName: realExecURL.lastPathComponent)
    }

    static func validate(appBundleURL: URL, expectedExecutableName: String? = nil) -> InstalledAppBundle? {
        let appPath = appBundleURL.path
        guard appPath.hasPrefix("/"),
              appPath != "/",
              appBundleURL.pathExtension == "app",
              appBundleURL.lastPathComponent != ".app" else {
            return nil
        }
        let contentsURL = appBundleURL.appendingPathComponent("Contents", isDirectory: true)
        let macosURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let plistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
        guard lstatMode(appPath) == S_IFDIR,
              lstatMode(contentsURL.path) == S_IFDIR,
              lstatMode(macosURL.path) == S_IFDIR,
              lstatMode(plistURL.path) == S_IFREG else {
            return nil
        }
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        guard (plist["CFBundleIdentifier"] as? String) == expectedBundleIdentifier,
              (plist["CFBundlePackageType"] as? String) == expectedPackageType,
              let bundleExec = plist["CFBundleExecutable"] as? String,
              !bundleExec.isEmpty,
              !bundleExec.contains("/"),
              bundleExec != ".",
              bundleExec != ".." else {
            return nil
        }
        if let expectedExecutableName, bundleExec != expectedExecutableName {
            return nil
        }
        let execURL = macosURL.appendingPathComponent(bundleExec, isDirectory: false)
        guard lstatMode(execURL.path) == S_IFREG else { return nil }
        guard let rawVersion = ((plist["SilkDeskVersion"] ?? plist["CFBundleShortVersionString"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              SemVer.parseStrict(rawVersion) != nil else {
            return nil
        }
        return InstalledAppBundle(
            bundleURL: appBundleURL,
            executableURL: execURL,
            executableName: bundleExec,
            version: rawVersion
        )
    }
}
