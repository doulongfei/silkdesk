import AppKit
import PrivacyCore
import ScreenCaptureKit

/// One pair of pipes per instance. Only a current instance may update state.
@MainActor
final class ShieldProcess {
    private let process = Process()
    private let input = Pipe()
    private let notices = Pipe()
    private(set) var supervisor = ShieldSupervisor(now: 0)
    private(set) var standby: Bool
    // Not evidence of coverage. Used only to keep excluding a stalled
    // helper while its last reported windows are still known to SCK.
    private(set) var lastWindows: Set<CGWindowID> = []
    var report: ShieldReport? {
        didSet { if let report { lastWindows = Set(report.windows) } }
    }
    var retiring = false
    var pid: pid_t { process.processIdentifier }
    var running: Bool { process.isRunning }
    var health: ShieldSupervisor.Health { supervisor.health() }

    init(executable: URL, prefs: PrivacyPreferences, standby: Bool) throws {
        self.standby = standby
        process.executableURL = executable
        var arguments = [prefs.style.rawValue, "--guard", PrivacyPreferences.picture.path]
        if AppLanguage.shared.resolvedCode.hasPrefix("zh") { arguments.append("--zh") }
        if standby { arguments.append("--standby") }
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = notices
        guard ShieldSupervisor.nonblocking(input.fileHandleForWriting) else {
            throw MediaError("Cannot configure privacy helper pipe.")
        }
        supervisor = ShieldSupervisor()
        try process.run()
    }

    func observe(_ notify: @escaping @MainActor (ShieldProcess, ShieldReport?) -> Void) {
        Task { @MainActor [self] in
            do {
                for try await line in notices.fileHandleForReading.bytes.lines {
                    let notice = try JSONDecoder().decode(ShieldNotice.self, from: Data(line.utf8))
                    let event = notice.report.event
                    let timely = supervisor.receive(notice.stamp)
                    if !timely && ["ready", "changing", "promoted"].contains(event) { continue }
                    if event == "promoted" { standby = false }
                    notify(self, notice.report)
                }
            } catch {
                // A broken reporting pipe is not proof that its windows are gone.
                try? input.fileHandleForWriting.close()
                NSLog("Privacy helper reporting pipe failed.")
            }
            if running {
                notify(self, ShieldReport("pipeLost"))
                while running { try? await Task.sleep(for: .milliseconds(100)) }
            }
            notify(self, nil)
        }
    }

    func command(_ line: String) {
        guard running else { return }
        do { try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
        catch { try? input.fileHandleForWriting.close() }
    }

    func ping() { command("H \(ShieldSupervisor.uptime)") }

    func retire() {
        retiring = true
        // Only after verified replacement, confirmed lock, or explicit release.
        if running { _ = Darwin.kill(pid, SIGKILL) }
    }
}

struct PrivacyExclusion: Equatable {
    let targets: [pid_t: Set<CGWindowID>]

    func filter(_ display: SCDisplay, _ content: SCShareableContent) throws -> SCContentFilter {
        let apps = content.applications.filter { targets[$0.processID] != nil }
        if !targets.isEmpty && Set(apps.map(\.processID)) == Set(targets.keys) {
            return SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: [])
        }
        // During handover all guards must be excluded. Never accept an empty
        // window list or an unverified window owned by a different process.
        var matches: [SCWindow] = []
        for (pid, ids) in targets {
            let found = content.windows.filter { ids.contains($0.windowID) && $0.owningApplication?.processID == pid }
            guard !ids.isEmpty, Set(found.map(\.windowID)) == ids else {
                throw MediaError("Privacy windows are not yet available.")
            }
            matches += found
        }
        guard !matches.isEmpty else { throw MediaError("Privacy filter unavailable.") }
        return SCContentFilter(display: display, excludingWindows: matches)
    }
}
