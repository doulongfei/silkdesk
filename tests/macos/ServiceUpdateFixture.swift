// A test-only identity. Both versions execute the shipping update handoff.
// Only the first process is allowed to submit a registration.
import Darwin
import Foundation
import ServiceManagement

enum Product {
    static let bundleID = "org.eu.doufei.silkdesk.continuitytest"
}

@main
enum ServiceUpdateFixture {
    static func main() throws {
        let args = CommandLine.arguments
        if args.dropFirst().first == UpdateReplacement.command {
            exit(UpdateReplacement.runChild(args))
        }
        guard let installed = InstalledAppBundle.resolve(executableURL: InstalledAppBundle.currentProcessExecutableURL()) else {
            exit(2)
        }
        UpdateReplacement.noteLaunch(ready: false)
        let main = SMAppService.mainApp
        let daemon = SMAppService.daemon(plistName: Product.bundleID + ".service.plist")
        if args.count == 2 && args[1] == "register" {
            try main.register()
            if ProcessInfo.processInfo.environment["TEST_PENDING_DAEMON"] == "yes" {
                // This inert fixture never runs a privileged helper or approves it.
                do { try daemon.register() } catch {
                    guard daemon.status == .requiresApproval else { throw error }
                }
            }
        }
        if args.count == 2 && args[1] == "update" {
            let stage = FileManager.default.temporaryDirectory
                .appendingPathComponent("SilkDesk-Update-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "next/SilkDesk.app"),
                                             to: stage.appendingPathComponent("SilkDesk.app"))
            try UpdateReplacement.launch(target: installed, stage: stage, version: "0.0.2")
            return
        }
        let flags = "login=\(main.status.rawValue) enabled=\(main.status == .enabled) daemon=\(daemon.status.rawValue) pending=\(daemon.status == .requiresApproval)"
        let failure = installed.bundleURL.deletingLastPathComponent().appendingPathComponent("simulate-early-exit")
        if args.count == 2 {
            print(flags)
        } else if FileManager.default.fileExists(atPath: failure.path) {
            if installed.version == "0.0.2" { exit(9) }
            let marker = installed.bundleURL.deletingLastPathComponent().appendingPathComponent("restored")
            try flags.write(to: marker, atomically: true, encoding: .utf8)
        } else if installed.version == "0.0.2" {
            let marker = installed.bundleURL.deletingLastPathComponent().appendingPathComponent("restarted")
            UpdateReplacement.noteLaunch(ready: true)
            sleep(2)
            try flags.write(to: marker, atomically: true, encoding: .utf8)
        }
    }
}
