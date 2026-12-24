import AppKit
import PrivacyCore
import ScreenCaptureKit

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
    private(set) var state: State = .off {
        didSet {
            guard oldValue != state else { return }
            engine?.privacyChanged()
        }
    }
    private var prefs = PrivacyPreferences.read()
    private var peers = PrivacySession()
    private var child: ShieldProcess?
    private var previous: ShieldProcess?
    private var guards: [ShieldProcess] { [child, previous].compactMap { $0 } }
    private var attempts = 0
    private var transition = SuspendingClock.now
    private var generation: UInt64 = 0
    private var refresh: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var lockAttempt = MacLockCoordinator()
    private var emergencyUntil = ContinuousClock.now
    private var manualLock: Task<Void, Never>?
    private var manualLockResult = ""
    private var lastVerified: Date?
    private var verifiedLayout: [UInt32: CGRect] = [:]
    private var nextCheck = SuspendingClock.now
    private var lastEnd = "ended"
    private var noDisplay = false
    private var lockedFiltersReady = false
    private let output = OutputMute()
    private let recovery = LocalShieldRecovery()
    weak var engine: MediaEngine?
    private let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SilkDeskShield")
    var installed: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

    var exclusion: PrivacyExclusion? {
        guard !guards.isEmpty else { return nil }
        var targets: [pid_t: Set<CGWindowID>] = [:]
        for helper in guards {
            targets[helper.pid] = helper === previous ? helper.lastWindows : Set(helper.report?.windows ?? [])
        }
        return PrivacyExclusion(targets: targets)
    }

    var mayConnect: Bool {
        ContinuousClock.now >= emergencyUntil && [.off, .covering, .protected, .systemLocked].contains(state)
    }
    var reservesExit: Bool { child != nil || previous != nil }
    var reservesStandbyExit: Bool { child?.standby == true || previous?.standby == true }
    var videoPaused: Bool {
        if state == .systemLocked { return !lockedFiltersReady || previous != nil }
        return state != .off && state != .protected
    }
    var inputPaused: Bool {
        if reservesExit && SuspendingClock.now >= nextCheck {
            nextCheck = .now.advanced(by: .milliseconds(250))
            validateCoverage()
        } else if state == .systemLocked && !MacScreenLock.confirmed { syncSystemLock() }
        return !mayConnect || videoPaused || manualLock != nil
    }
    var statusTitle: String {
        switch state {
        case .systemLocked: return lanText("Mac 已锁定", "Mac locked")
        case .off: return lanText("隐私屏", "Privacy")
        case .protected: return lanText("已遮挡", "Covered") + " · " + String(verifiedLayout.count)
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
            if reservesExit { emergency() }
        } else if next.automatic && !peers.live.isEmpty && state == .off {
            start(.automatic)
        }
    }

    func connected(_ id: String, owner: PrivacyOwner, requirePrivacy: Bool) -> Bool {
        guard mayConnect else { return false }
        let intent = engine?.sessionManager?.privacyIntent(for: owner) ?? .disabled
        let required = requirePrivacy || intent == .manual
        guard !required || prefs.allowed else { return false }
        peers.connect(id, owner: owner)
        if state == .off && prefs.allowed && (required || prefs.automatic || intent == .automatic) {
            start(required ? .manual : .automatic)
        } else if child != nil {
            remember(intent == .manual || required || !prefs.automatic ? .manual : .automatic, owners: [owner])
            // A new stream may have been prepared before protection was requested.
            if state == .systemLocked { recheckLockedFilters() } else { topologyChanged() }
        }
        if reservesExit || output.enabled { watch() }
        return mayConnect && peers.live[id] != nil
    }

    private func remember(_ value: PrivacyIntent, owners: Set<PrivacyOwner>) {
        engine?.sessionManager?.setPrivacyIntent(value, for: owners)
    }

    func disconnected(_ id: String, reason: PrivacyEndReason) {
        let hold = reservesExit || output.enabled
        let grace = engine?.sessionManager?.reconnectGrace ?? IdlePolicy.saved.grace
        peers.disconnect(id, now: .now, grace: hold && reason.allowsReconnect ? grace : 0)
        if hold { updateLifetime() }
        if peers.empty { manualLockResult = "" }
    }

    private func updateLifetime() {
        let hold = prefs.holdWhileLocked
        let sessions = engine?.sessionManager
        peers.expire(now: .now) { sessions?.privacyPresence($0, holdWhileLocked: hold) ?? .ended }
        guard peers.empty else { return }
        output.restore()
        if reservesExit && state != .ending { stop(lock: prefs.lockOnEnd) }
    }

    func disconnectResult() async -> String {
        if !peers.empty { return "shared" }
        guard reservesExit || state == .locking || state == .lockFailed else { return "ended" }
        for _ in 0..<28 {
            if !peers.empty { return "shared" }
            if state == .lockFailed { return "unconfirmed" }
            if !reservesExit && state == .off { return lastEnd }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
        }
        return "unconfirmed"
    }

    func action(_ action: String, session: String) throws -> [String: Any] {
        guard peers.live[session] != nil else { throw PlatformError("Session not connected.", status: 409) }
        validateCoverage()
        let sole = peers.soleOwner(session)
        if action != "state" {
            guard (state == .off || state == .protected) && manualLock == nil else {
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
            if child == nil { start(.manual) }
            else { remember(.manual, owners: peers.owners) }
        case "disable":
            guard !prefs.automatic else { throw PlatformError("Automatic protection is enabled.", status: 409) }
            remember(.disabled, owners: peers.owners)
            if reservesExit { stop(lock: false) }
        case "mute":
            if !output.enabled {
                defer { if output.needsWatch { watch() } }
                try output.begin()
            }
        case "restore": output.restore()
        case "lock":
            if manualLock == nil {
                engine?.releasePrivacyInput()
                manualLockResult = "pending"
                manualLock = Task { @MainActor [weak self] in
                    let locked = await MacLockCoordinator.requestAndVerify()
                    self?.manualLockResult = locked ? "locked" : "unconfirmed"
                    self?.syncSystemLock()
                    self?.manualLock = nil
                }
            }
        default: throw PlatformError("Invalid privacy action.", status: 400)
        }
        let layout = ShieldReport.desktopBounds()
        let report = child?.report
        let checked: Set<UInt32>
        if let child, child.running, child.health == .live, let report, [.covering, .protected].contains(state) {
            checked = report.verifiedDisplays(pid: child.pid, desktops: layout)
        } else { checked = [] }
        if state == .protected && (layout != verifiedLayout || checked.isEmpty || checked != Set(layout.keys)) {
            topologyChanged()
        }
        let details: [[String: Any]] = layout.keys.sorted().map { id in
            let bounds = layout[id]!
            let index = report?.displays.firstIndex(of: id)
            let scale = index.flatMap { i in report.flatMap { $0.scales.indices.contains(i) ? $0.scales[i] : nil } }
            return ["id": id, "primary": id == CGMainDisplayID(), "width": bounds.width, "height": bounds.height,
                    "scale": scale ?? 0, "verified": checked.contains(id)]
        }
        return ["state": state.rawValue, "allowed": prefs.allowed && installed, "automatic": prefs.automatic,
                "covered": state == .protected ? checked.count : 0, "total": layout.count, "sole": sole,
                "desktops": details, "recovering": previous != nil, "revision": generation,
                "lastVerified": lastVerified?.timeIntervalSince1970 ?? 0, "restarts": attempts,
                "muteAvailable": output.available, "muted": output.muted, "managedMute": output.enabled,
                "muteWarning": output.warning,
                "systemLock": manualLockResult, "lockOnEnd": prefs.lockOnEnd]
    }

    private func launch(standby: Bool) throws -> ShieldProcess {
        let helper = try ShieldProcess(executable: executable, prefs: prefs, standby: standby)
        helper.observe { [weak self] source, message in
            guard let self, source === self.child || source === self.previous else { return }
            if let message { self.receive(message, from: source) }
            else { self.finished(source) }
        }
        helper.ping()
        return helper
    }

    private func start(_ intent: PrivacyIntent) {
        guard !reservesExit, prefs.allowed, mayConnect else { return }
        remember(intent, owners: peers.owners)
        state = .covering
        transition = .now
        attempts = 0
        lastVerified = nil
        noDisplay = false
        lastEnd = "ended"
        engine?.releasePrivacyInput()
        do {
            child = try launch(standby: false)
            watch()
        } catch {
            NSLog("Unable to launch privacy helper: %@", error.localizedDescription)
            unguardedFailure()
        }
    }

    private func replaceStalledHelper() {
        guard let old = child, previous == nil, !old.standby, attempts < 3 else {
            emergency()
            return
        }
        topologyChanged()
        do {
            let replacement = try launch(standby: true)
            previous = old
            child = replacement
            attempts += 1
            transition = .now
            engine?.privacyChanged()
        } catch {
            NSLog("Cannot start standby privacy helper: %@", error.localizedDescription)
            emergency()
        }
    }

    private func receive(_ message: ShieldReport, from source: ShieldProcess) {
        switch message.event {
        case "emergency":
            // Local takeover always wins, even if a viewer just sent D.
            emergency()
        case "shortcutUnavailable", "pipeLost":
            if !source.retiring && ![.ending, .locking, .lockFailed].contains(state) { emergency() }
        case "locked":
            if ![.locking, .lockFailed].contains(state) { emergency() }
            if MacScreenLock.confirmed { confirmedLock() }
        case "lockFailed":
            if state != .locking && state != .lockFailed { emergency() }
            state = .lockFailed
        case "forced":
            forceLocalExit()
        default:
            guard source === child else { return }
            syncSystemLock()
            if message.event == "changing" { topologyChanged(); return }
            guard message.event == "ready", state == .covering || state == .protected else { return }
            if source.report != message { topologyChanged(); source.report = message }
            guard source.running, message.onScreen(pid: source.pid) else {
                if state == .protected { topologyChanged() }
                return
            }
            if state == .covering && refresh == nil && previous?.retiring != true { updateFilters() }
        }
    }

    private func syncSystemLock() {
        guard reservesExit else { return }
        let next = state.observingSystemLock(MacScreenLock.confirmed)
        guard next != state else { return }
        let retain = state == .protected && previous == nil && child?.health == .live
        transition = .now
        invalidateFilters()
        lockedFiltersReady = next == .systemLocked && retain
        state = next
        engine?.releasePrivacyInput()
        if next == .systemLocked && !retain { recheckLockedFilters() }
    }

    // The login window is a separate desktop. Keep existing verified filters
    // or wait for PID exclusion, never claim that user desktops are covered.
    private func recheckLockedFilters() {
        guard state == .systemLocked, previous == nil, let child else { return }
        lockedFiltersReady = false
        invalidateFilters()
        engine?.privacyChanged()
        let epoch = generation
        refresh = Task { @MainActor [weak self] in
            guard let self, let engine = self.engine else { return }
            let success = await engine.refreshPrivacyFilters()
            guard self.generation == epoch, self.state == .systemLocked, !Task.isCancelled else { return }
            self.refresh = nil
            guard success, child.running, child.health == .live, MacScreenLock.confirmed else { return }
            self.lockedFiltersReady = true
            engine.privacyChanged()
        }
    }

    private func validateCoverage() {
        syncSystemLock()
        guard state == .protected else { return }
        guard let child, child.running, child.health == .live,
              verifiedLayout == ShieldReport.desktopBounds(),
              child.report?.onScreen(pid: child.pid) == true else {
            topologyChanged()
            return
        }
        lastVerified = Date()
    }

    func topologyChanged(waking: Bool = false) {
        guard child != nil, state == .protected || state == .covering else { return }
        if state == .protected || waking { transition = .now }
        state = .covering
        engine?.releasePrivacyInput()
        invalidateFilters()
    }

    private func invalidateFilters() {
        generation &+= 1
        refresh?.cancel()
        refresh = nil
        child?.report = nil
        verifiedLayout = [:]
    }

    private func updateFilters() {
        guard let child, let report = child.report else { return }
        let epoch = generation
        let layout = ShieldReport.desktopBounds()
        refresh = Task { @MainActor [weak self] in
            guard let self, let engine = self.engine else { return }
            let success = await engine.refreshPrivacyFilters()
            guard epoch == self.generation, !Task.isCancelled, self.state == .covering,
                  self.child === child else { return }
            self.refresh = nil
            self.syncSystemLock()
            guard success, self.state == .covering, child.running, child.health == .live,
                  self.child?.report == report, layout == ShieldReport.desktopBounds(),
                  report.onScreen(pid: child.pid) else { return }
            if let previous = self.previous {
                // Replace only once both the backup cover and the two-process
                // exclusion are verified. Keep input paused through promotion.
                previous.retire()
                return
            }
            self.verifiedLayout = layout
            self.lastVerified = Date()
            self.state = .protected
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
                if !self.reservesExit && !self.output.needsWatch {
                    self.peers.clearGaps()
                    self.watcher = nil
                    return
                }
                for helper in self.guards where !helper.retiring { helper.ping() }
                self.validateCoverage()
                self.supervise()
            }
        }
    }

    private func supervise() {
        let elapsed = transition.duration(to: .now)
        switch state {
        case .protected, .covering:
            if child?.health == .lost { replaceStalledHelper(); return }
            if child?.health == .stale { topologyChanged() }
            let empty = ShieldReport.desktopIDs().isEmpty
            if empty != noDisplay { noDisplay = empty; topologyChanged(waking: true); return }
            if !empty && state == .covering && elapsed >= .seconds(15) { emergency() }
        case .systemLocked:
            if child?.health == .lost || previous != nil { emergency() }
            else if child?.health == .stale && lockedFiltersReady { recheckLockedFilters() }
            else if !lockedFiltersReady && refresh == nil { recheckLockedFilters() }
        case .ending:
            if elapsed > .seconds(5) { for helper in guards { helper.retire() } }
        case .locking, .lockFailed:
            switch lockAttempt.step(elapsed: elapsed, confirmed: MacScreenLock.confirmed) {
            case .confirmed: confirmedLock()
            case .fallback: MacScreenLock.fallback()
            case .unconfirmed:
                state = .lockFailed
                if guards.contains(where: { $0.health == .lost }) {
                    recovery.show { [weak self] in self?.forceLocalExit() }
                }
                // A suspended process cannot handle the local shortcut.
                for helper in guards where helper.running && helper.health == .lost {
                    _ = Darwin.kill(helper.pid, SIGCONT)
                }
            case .wait: break
            }
        default: break
        }
    }

    private func confirmedLock() {
        recovery.hide()
        lastEnd = "locked"
        for helper in guards { helper.retire() }
    }

    private func forceLocalExit() {
        emergency()
        lastEnd = "unconfirmed"
        recovery.hide()
        for helper in guards { helper.retire() }
    }

    private func stop(lock: Bool) {
        guard reservesExit, ![.locking, .lockFailed].contains(state),
              state != .ending || lock else { return }
        state = lock ? .locking : .ending
        lastEnd = lock ? "unconfirmed" : "ended"
        transition = .now
        lockAttempt = MacLockCoordinator()
        invalidateFilters()
        engine?.releasePrivacyInput()
        for helper in guards { helper.command(lock ? "L" : "D") }
        if lock { MacScreenLock.request() }
    }

    private func emergency() {
        emergencyUntil = .now.advanced(by: .seconds(30))
        stop(lock: true)
        engine?.sessionManager?.revokePrivacyOwners(peers.owners)
        engine?.emergencyDisconnect()
        output.restore()
        peers.clearGaps()
    }

    private func finished(_ helper: ShieldProcess) {
        let replacing = previous === helper && helper.retiring && state == .covering
        if previous === helper { previous = nil } else { child = nil }
        if !reservesExit { recovery.hide() }
        if replacing {
            child?.command("P")
            topologyChanged(waking: true)
            return
        }
        if state == .ending || lastEnd == "locked" || helper.retiring {
            if !reservesExit {
                invalidateFilters()
                state = .off
            }
            return
        }
        if reservesExit { emergency() } else { unguardedFailure() }
    }

    private func unguardedFailure() {
        invalidateFilters()
        state = .failed
        emergency()
        lastEnd = "unconfirmed"
        Task { @MainActor [weak self] in
            let locked = await MacLockCoordinator.requestAndVerify()
            guard let self else { return }
            self.lastEnd = locked ? "locked" : "unconfirmed"
            self.state = .off
            if !locked {
                let alert = NSAlert()
                alert.messageText = lanText("隐私屏意外退出", "Privacy screen stopped")
                alert.informativeText = lanText("远程连接已断开，无法确认 Mac 已锁定。请在本机检查。", "Viewers were disconnected. Check the Mac as its lock could not be confirmed.")
                NonModalAlert.present(alert, tag: "shield-unconfirmed")
            }
        }
    }

    func shutdown() {
        output.restore()
        if reservesExit { stop(lock: true) }
    }
}
