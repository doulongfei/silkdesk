import AppKit
import Darwin
import Foundation

/// The child is the installed, signed executable in a non-UI mode. It never
/// starts an app delegate or registers a service. Only the installed copy can
/// request a handoff, and neither a target path nor a launch command is accepted.
enum UpdateReplacement {
    static let command = "--finish-update"
    private static let prefix = "SilkDesk-Update-"

    enum Failure: LocalizedError {
        case handoff, invalidBundle, swap, rollback, launch, unconfirmed
        var errorDescription: String? {
            switch self {
            case .handoff: return "SilkDesk could not prepare the update. The installed app was not changed."
            case .invalidBundle: return "The update no longer matches the verified app."
            case .swap: return "This volume could not atomically exchange the app contents."
            case .rollback: return "SilkDesk could not restore the previous app. The backup was preserved."
            case .unconfirmed: return "Startup was not confirmed. The original Contents and recovery details were preserved."
            case .launch: return "The updated app did not launch. The previous app was restored."
            }
        }
    }

    static func launch(target: InstalledAppBundle, stage: URL, version: String) throws {
        guard stage.lastPathComponent.hasPrefix(prefix),
              let token = UUID(uuidString: String(stage.lastPathComponent.dropFirst(prefix.count))),
              directory(for: token).resolvingSymlinksInPath().path == stage.resolvingSymlinksInPath().path
        else { throw Failure.handoff }
        let child = Process()
        let pipe = Pipe()
        child.executableURL = target.executableURL
        child.arguments = [command, token.uuidString, version, String(getpid())]
        child.standardOutput = pipe
        child.standardInput = FileHandle.nullDevice
        try child.run()
        // Wait on a worker queue. The UI remains alive if the child cannot start.
        let reader = pipe.fileHandleForReading
        var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&fd, 1, 10_000) > 0, reader.readData(ofLength: 1) == Data([1]) else {
            if child.isRunning { child.terminate() }
            throw Failure.handoff
        }
    }

    private static func directory(for token: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(prefix + token.uuidString, isDirectory: true)
    }

    enum Startup { case ready, exited, unknown }
    private static let confirm = "--confirm-update"

    private struct Receipt: Codable {
        let pid: Int32
        let path: String
        let version: String
        let token: UUID
    }

    // No path or command is taken from launch arguments. Only acknowledge
    // our own installed copy in a private, existing handoff directory.
    static func noteLaunch(ready: Bool) {
        let args = CommandLine.arguments
        guard args.count == 3, args[1] == confirm, let token = UUID(uuidString: args[2]),
              let app = InstalledAppBundle.resolve(executableURL: InstalledAppBundle.currentProcessExecutableURL())
        else { return }
        let stage = directory(for: token)
        var st = stat()
        guard lstat(stage.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_uid == getuid(), st.st_mode & 0o077 == 0 else { return }
        let receipt = Receipt(pid: getpid(), path: app.bundleURL.path, version: app.version, token: token)
        let destination = stage.appendingPathComponent(ready ? "ready.json" : "started.json")
        try? JSONEncoder().encode(receipt).write(to: destination, options: .atomic)
    }

    private static func awaitStartup(_ target: URL, token: UUID, version: String) -> Startup {
        func receipt(_ name: String) -> Int32? {
            guard let data = try? Data(contentsOf: directory(for: token).appendingPathComponent(name)),
                  let value = try? JSONDecoder().decode(Receipt.self, from: data),
                  value.token == token, value.version == version, value.pid > 1,
                  value.path == target.path else { return nil }
            return value.pid
        }
        for _ in 0..<250 {
            if let pid = receipt("started.json") {
                if receipt("ready.json") == pid, kill(pid, 0) == 0 { return .ready }
                if kill(pid, 0) != 0, errno == ESRCH {
                    // Never roll back under another live copy.
                    usleep(250_000) // give Launch Services time to retire the exited PID
                    let running = NSRunningApplication.runningApplications(withBundleIdentifier: Product.bundleID)
                    return running.contains { $0.processIdentifier != getpid() && $0.processIdentifier != pid && !$0.isTerminated } ? .unknown : .exited
                }
            }
            usleep(100_000)
        }
        return .unknown
    }

    static func runChild(_ args: [String]) -> Int32 {
        guard args.count == 5, getuid() != 0, geteuid() == getuid(),
              let token = UUID(uuidString: args[2]), let parent = Int32(args[4]),
              parent > 1, getppid() == parent,
              let installed = InstalledAppBundle.resolve(executableURL: InstalledAppBundle.currentProcessExecutableURL())
        else { return 1 }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(parent, &path, UInt32(path.count)) > 0,
              URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().path == installed.executableURL.path
        else { return 1 }
        let stage = directory(for: token)
        let next = stage.appendingPathComponent("SilkDesk.app", isDirectory: true)
        var st = stat()
        guard lstat(stage.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_uid == getuid(), st.st_mode & 0o077 == 0,
              let incoming = InstalledAppBundle.validate(appBundleURL: next),
              incoming.version == args[3], SemVer.isNewer(incoming.version, than: installed.version),
              let requirement = PermissionIdentity.current().requirement, !requirement.isEmpty,
              PermissionIdentity.acceptsUpgrade(at: next), verifies(next, requirement: requirement)
        else { return 1 }

        FileHandle.standardOutput.write(Data([1]))
        defer { try? FileManager.default.removeItem(at: stage) }
        for _ in 0..<300 {
            if getppid() != parent { break }
            usleep(100_000)
        }
        guard getppid() != parent else { return 1 }
        do {
            try replace(target: installed.bundleURL, incoming: next, expected: args[3],
                        verify: { verifies($0, requirement: requirement) },
                        token: token, confirm: { awaitStartup($0, token: token, version: args[3]) },
                        open: { url in
                            let updated = InstalledAppBundle.validate(appBundleURL: url)?.version == args[3]
                            let arguments = updated ? ["--args", confirm, token.uuidString] : []
                            return run("/usr/bin/open", ["-n", url.path] + arguments)
                        })
            return 0
        } catch {
            NSLog("SilkDesk update: %@", error.localizedDescription)
            return 1
        }
    }

    private static func run(_ executable: String, _ args: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    private static func verifies(_ app: URL, requirement: String) -> Bool {
        run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", "=" + requirement, app.path])
    }

    /// Retain the original .app directory (including its file ID). No visible
    /// sibling app, no period with the installed path missing, no in-place
    /// changes to executable files, and no non-atomic fallback.
    static func replace(target: URL, incoming: URL, expected: String,
                        verify: (URL) -> Bool, token: UUID = UUID(),
                        confirm: (URL) -> Startup = { _ in .ready }, open: (URL) -> Bool) throws {
        let fm = FileManager.default
        guard let old = InstalledAppBundle.validate(appBundleURL: target), verify(target) else {
            throw Failure.invalidBundle
        }
        let working = target.deletingLastPathComponent()
            .appendingPathComponent(".silkdesk-" + UUID().uuidString, isDirectory: true)
        let live = target.appendingPathComponent("Contents", isDirectory: true)
        let saved = working.appendingPathComponent("Contents", isDirectory: true)
        var ownsDirectory = false
        var swapped = false
        defer { if ownsDirectory && !swapped { try? fm.removeItem(at: working) } }
        do {
            guard let new = InstalledAppBundle.validate(appBundleURL: incoming),
                  new.version == expected, new.executableName == old.executableName,
                  SemVer.isNewer(expected, than: old.version), verify(incoming)
            else { throw Failure.invalidBundle }
            try fm.createDirectory(at: working, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            ownsDirectory = true
            let journal = ["app": target.path, "previous": old.version, "requested": expected,
                           "operation": token.uuidString, "backup": saved.path]
            try JSONEncoder().encode(journal).write(to: working.appendingPathComponent("recovery.json"), options: .atomic)
            try fm.copyItem(at: incoming.appendingPathComponent("Contents", isDirectory: true), to: saved)
            guard InstalledAppBundle.validate(appBundleURL: target)?.version == old.version,
                  renamex_np(live.path, saved.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.swap }
            swapped = true
            guard InstalledAppBundle.validate(appBundleURL: target)?.version == expected,
                  verify(target) else { throw Failure.invalidBundle }
            guard open(target) else { throw Failure.launch }
            switch confirm(target) {
            case .ready:
                guard InstalledAppBundle.validate(appBundleURL: target)?.version == expected, verify(target)
                else { throw Failure.unconfirmed }
                swapped = false
            case .exited: throw Failure.launch
            case .unknown: throw Failure.unconfirmed
            }
        } catch Failure.unconfirmed {
            NSLog("SilkDesk recovery: %@", working.path)
            if CommandLine.arguments.dropFirst().first == command {
                _ = run("/usr/bin/open", ["-R", working.appendingPathComponent("recovery.json").path])
            }
            throw Failure.unconfirmed
        } catch {
            if swapped {
                guard renamex_np(live.path, saved.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.rollback }
                guard InstalledAppBundle.validate(appBundleURL: target)?.version == old.version, verify(target)
                else { throw Failure.rollback }
                swapped = false
            }
            if InstalledAppBundle.validate(appBundleURL: target)?.version == old.version, verify(target) {
                _ = open(target)
            }
            throw error
        }
    }
}
