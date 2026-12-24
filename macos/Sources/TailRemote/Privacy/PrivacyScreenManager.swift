import AppKit
import PrivacyCore
import ScreenCaptureKit

struct PrivacyExclusion: Equatable {
    let pid: pid_t
    let windows: Set<CGWindowID>

    func filter(_ display: SCDisplay, _ content: SCShareableContent) throws -> SCContentFilter {
        // Prefer the dedicated helper process. The filter then follows its new
        // windows across Space and topology changes, without hiding TailRemote.
        if let app = content.applications.first(where: { $0.processID == pid }) {
            return SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
        }
        let matches = content.windows.filter { windows.contains($0.windowID) && $0.owningApplication?.processID == pid }
        guard matches.count == windows.count else { throw MediaError("Privacy windows are not yet available.") }
        return SCContentFilter(display: display, excludingWindows: matches)
    }
}

@MainActor
final class PrivacyScreenManager {
    enum State: String {
        case off, covering, protected, systemLocked, ending, locking, lockFailed, failed

        func observingSystemLock(_ locked: Bool) -> State {
            switch self {
            case .protected, .covering: return locked ? .systemLocked : self
            case .systemLocked: return locked ? self : .covering
            case .off, .ending, .locking, .lockFailed, .failed: return self
            }
        }
    }
    private(set) var state: State = .off
    private var prefs = PrivacyPreferences.read()
    private var peers = PrivacySession()
    private var report: ShieldReport?
    private var heartbeat = ContinuousClock.now
    private var transition = ContinuousClock.now
    private var generation: UInt64 = 0
    private var child: Process?
    private var commands: FileHandle?
    private var refresh: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var acknowledgedLock = false
    private var forcedRelease = false
    private var emergencyUntil = ContinuousClock.now
    private var manualLock: Task<Void, Never>?
    private var manualLockResult = ""
    private let output = OutputMute()
    weak var engine: MediaEngine?
    private let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TailRemoteShield")
    var installed: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }
    var exclusion: PrivacyExclusion? {
        guard let child, let report, report.event == "ready" else { return nil }
        return PrivacyExclusion(pid: child.processIdentifier, windows: Set(report.windows))
    }
    var mayConnect: Bool {
        ContinuousClock.now >= emergencyUntil && state != .locking && state != .lockFailed && state != .ending
    }
    var reservesExit: Bool { child != nil }
    var inputPaused: Bool {
        if state == .systemLocked && !MacScreenLock.confirmed { syncSystemLock() }
        return !mayConnect || state == .covering || state == .failed || manualLock != nil
    }
    var statusTitle: String {
        switch state {
        case .systemLocked: return lanText("Mac 已锁定", "Mac locked")
        case .off: return lanText("隐私屏", "Privacy")
        case .protected: return lanText("已遮挡", "Covered") + " · " + String(report?.displays.count ?? 0)
        case .covering: return lanText("遮挡中", "Covering")
        case .locking, .ending: return lanText("正在结束", "Ending")
        case .failed, .lockFailed: return lanText("请检查隐私屏", "Check shield")
        }
    }

    func configure(_ next: PrivacyPreferences) {
        prefs = next
        next.save()
        if !next.allowed {
            output.restore()
            if child != nil { emergency() }
            else if state == .failed { state = .off }
        } else if next.automatic && !peers.live.isEmpty && state == .off {
            start()
        }
    }

    func connected(_ id: String, owner: PrivacyOwner) {
        let wasEmpty = peers.empty
        peers.connect(id, owner: owner)
        if wasEmpty && prefs.automatic && prefs.allowed && state == .off { start() }
        if child != nil || output.enabled { watch() }
    }

    func disconnected(_ id: String, explicit: Bool = false) {
        let hold = child != nil || output.enabled
        peers.disconnect(id, now: .now, grace: hold && !explicit ? IdlePolicy.saved.grace : 0)
        if hold { updateLifetime() }
        if peers.empty {
            if state == .failed && child == nil { state = .off }
            manualLockResult = ""
        }
    }

    private func updateLifetime() {
        peers.expire(now: .now) { engine?.sessionManager?.privacyPresence($0) ?? .ended }
        guard peers.empty else { return }
        output.restore()
        if child != nil { stop(lock: prefs.lockOnEnd) }
    }

    func action(_ action: String, session: String) throws -> [String: Any] {
        guard peers.live[session] != nil else { throw PlatformError("Session not connected.", status: 409) }
        syncSystemLock()
        let sole = peers.soleOwner(session)
        if action != "state" {
            guard state == .off || state == .protected || (state == .failed && child == nil) else {
                throw PlatformError("Wait for the privacy transition.", status: 409)
            }
            guard prefs.allowed else { throw PlatformError("Disabled on the Mac.", status: 403) }
            guard (sole || action == "enable") && mayConnect else {
                throw PlatformError("Another session needs protection.", status: 409)
            }
        }
        switch action {
        case "state": break
        case "enable":
            if child == nil { start() }
        case "disable":
            guard !prefs.automatic else { throw PlatformError("Automatic protection is enabled.", status: 409) }
            if child == nil { state = .off } else { stop(lock: false) }
        case "mute":
            if !output.enabled { try output.begin(); watch() }
        case "restore": output.restore()
        case "lock":
            if manualLock == nil {
                engine?.releasePrivacyInput()
                manualLockResult = "pending"
                MacScreenLock.request()
                manualLock = Task { @MainActor [weak self] in
                    for tick in 1...16 {
                        if MacScreenLock.confirmed { break }
                        if tick == 4 { MacScreenLock.fallback() }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    self?.manualLockResult = MacScreenLock.confirmed ? "locked" : "unconfirmed"
                    self?.manualLock = nil
                }
            }
        default: throw PlatformError("Invalid privacy action.", status: 400)
        }
        let count = report?.displays.count ?? 0
        let total = ShieldReport.desktopIDs()
        if state == .protected && report?.covers(total) != true { topologyChanged() }
        return ["state": state.rawValue, "allowed": prefs.allowed && installed, "automatic": prefs.automatic,
                "covered": state == .protected ? count : 0, "total": total.count, "sole": sole,
                "muteAvailable": output.available, "muted": output.muted, "managedMute": output.enabled,
                "systemLock": manualLockResult, "lockOnEnd": prefs.lockOnEnd]
    }

    private func start() {
        guard child == nil, prefs.allowed, mayConnect else { return }
        state = .covering
        engine?.releasePrivacyInput()
        heartbeat = .now
        transition = .now
        acknowledgedLock = false
        forcedRelease = false
        let task = Process(), input = Pipe(), notices = Pipe()
        task.executableURL = executable
        var arguments = [prefs.style.rawValue, "--guard", PrivacyPreferences.picture.path]
        if AppLanguage.shared.resolvedCode.hasPrefix("zh") { arguments.append("--zh") }
        task.arguments = arguments
        task.standardInput = input
        task.standardOutput = notices
        do { try task.run() } catch {
            state = .failed
            NSLog("Unable to launch privacy helper: %@", error.localizedDescription)
            return
        }
        commands = input.fileHandleForWriting
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        child = task
        watch()
        Task { @MainActor [weak self] in
            do {
                for try await line in notices.fileHandleForReading.bytes.lines {
                    guard let self, self.child === task else { return }
                    let message = try JSONDecoder().decode(ShieldReport.self, from: Data(line.utf8))
                    self.receive(message)
                }
            } catch { NSLog("Privacy helper connection lost.") }
            guard let self, self.child === task else { return }
            self.finished()
        }
    }

    private func receive(_ message: ShieldReport) {
        heartbeat = .now
        syncSystemLock()
        switch message.event {
        case "emergency": emergency()
        case "locked": acknowledgedLock = true
        case "lockFailed": state = .lockFailed
        case "forced":
            forcedRelease = true
            emergencyUntil = .now.advanced(by: .seconds(30))
        case "shortcutUnavailable": state = .failed
        case "changing": topologyChanged()
        case "ready":
            guard state == .covering || state == .protected else { return }
            guard let child, message.onScreen(pid: child.processIdentifier) else { topologyChanged(); return }
            if message != report {
                topologyChanged()
                report = message
            }
            if state == .covering && refresh == nil { updateFilters() }
        default: break
        }
    }

    // The login window owns a different desktop. Do not report covered
    // desktops there, wait for normal windows or interrupt the unlock daemon.
    // The first input after unlock must wait for a fresh coverage check.
    private func syncSystemLock() {
        guard child != nil else { return }
        let next = state.observingSystemLock(MacScreenLock.confirmed)
        guard next != state else { return }
        state = next
        report = nil
        transition = .now
        invalidateFilters()
        engine?.releasePrivacyInput()
    }

    func topologyChanged() {
        guard child != nil, state == .protected || state == .covering else { return }
        if state == .protected { transition = .now }
        state = .covering
        report = nil
        engine?.releasePrivacyInput()
        invalidateFilters()
    }

    private func invalidateFilters() {
        generation &+= 1
        refresh?.cancel()
        refresh = nil
    }

    private func updateFilters() {
        let epoch = generation
        refresh = Task { @MainActor [weak self] in
            guard let self, let engine = self.engine else { return }
            let success = await engine.refreshPrivacyFilters()
            guard epoch == self.generation, !Task.isCancelled, self.state == .covering else { return }
            self.refresh = nil
            if success && self.report?.covers(ShieldReport.desktopIDs()) == true {
                self.state = .protected
            }
        }
    }

    private func watch() {
        guard watcher == nil else { return }
        watcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                self.updateLifetime()
                self.output.reconcile()
                if self.child == nil && !self.output.enabled {
                    self.peers.clearGaps()
                    self.watcher = nil
                    return
                }
                self.syncSystemLock()
                let elapsed = self.transition.duration(to: .now)
                switch self.state {
                case .protected, .covering:
                    if self.heartbeat.duration(to: .now) > .seconds(5) { self.topologyChanged() }
                    if self.state == .covering && self.transition.duration(to: .now) > .seconds(12) { self.emergency() }
                case .ending:
                    // A manual removal is already authorized. Don't wait forever
                    // if the child cannot read a clean dismissal.
                    if elapsed > .seconds(5) { self.child?.terminate() }
                case .lockFailed:
                    if MacScreenLock.confirmed {
                        self.acknowledgedLock = true
                        self.child?.terminate()
                    }
                case .locking:
                    if elapsed >= .seconds(1) && elapsed < .seconds(2) { MacScreenLock.fallback() }
                    if elapsed >= .seconds(5) { self.state = .lockFailed }
                default: break
                }
            }
        }
    }

    private func stop(lock: Bool) {
        guard child != nil, state != .locking, state != .lockFailed, state != .ending else { return }
        state = lock ? .locking : .ending
        transition = .now
        invalidateFilters()
        engine?.releasePrivacyInput()
        if lock { MacScreenLock.request() }
        try? commands?.write(contentsOf: Data((lock ? "L\n" : "D\n").utf8))
    }

    private func emergency() {
        emergencyUntil = .now.advanced(by: .seconds(30))
        stop(lock: true)
        engine?.sessionManager?.revokePrivacyOwners(peers.owners)
        engine?.emergencyDisconnect()
        output.restore()
        peers.clearGaps()
    }

    private func finished() {
        let expected = state == .ending || acknowledgedLock || forcedRelease
        let shortcutFailed = state == .failed
        child = nil
        commands = nil
        report = nil
        invalidateFilters()
        if expected {
            state = .off
        } else {
            state = .failed
            if !shortcutFailed {
                emergency()
                // No helper remains to confirm the lock. Keep the emergency
                // disconnect in force while the host attempts both methods.
                MacScreenLock.request()
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    guard !MacScreenLock.confirmed else { return }
                    MacScreenLock.fallback()
                    try? await Task.sleep(for: .seconds(2))
                    if !MacScreenLock.confirmed {
                        NSLog("Privacy helper exited unexpectedly and Mac lock was not confirmed.")
                        let alert = NSAlert()
                        alert.messageText = lanText("隐私屏意外退出", "Privacy screen stopped")
                        alert.informativeText = lanText("远程连接已断开，无法确认 Mac 已锁定。请在本机检查。", "Viewers were disconnected. Check the Mac as its lock could not be confirmed.")
                        NonModalAlert.present(alert, tag: "shield-unconfirmed")
                    }
                }
            }
            if peers.empty { state = .off }
        }
    }

    func shutdown() {
        output.restore()
        if child != nil { stop(lock: true) }
    }
}
