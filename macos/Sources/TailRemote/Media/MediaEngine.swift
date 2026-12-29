import AppKit
import CoreGraphics
import Foundation
import PrivacyCore

struct MediaTransportOfferOptions {
    var sdp: String
    var fps: Int
    var maxBitrateMbps: Int? = nil
    var codec: String? = nil
    var preferredCodec: String? = nil
    var hevcLevel: Int? = nil
    var audio: Bool = false
    var hostIPs: [String]
    var direct: Bool = false
    var fixedBenchmarkBitrateBps: Int? = nil
    var lanPerformance = false
}

struct MediaTransportAnswerResult {
    let sdp: String
    let captureLimits: CaptureLimits
}

struct MediaTransportSessionSnapshot {
    let connectionState: String
    let iceState: String
    let encoder: String?
    let width: Int?
    let height: Int?
    let framesEncoded: Int?
    let fps: Double?
}

@MainActor
final class MediaEngine {
    weak var sessionManager: DirectSessionManager?
    lazy var privacy: PrivacyScreenManager = {
        let manager = PrivacyScreenManager()
        manager.engine = self
        return manager
    }()

    func releasePrivacyInput() {
        for session in sessions.values { session.releaseInput() }
    }

    func privacyChanged() {
        for session in sessions.values {
            session.updatePrivacyGate()
            session.sendMessage("privacy-changed")
        }
    }

    var onEmergencyDisconnect: (() -> Void)?

    func emergencyDisconnect() {
        onEmergencyDisconnect?()
        for id in Array(sessions.keys) {
            sessions[id]?.sendMessage("privacy-emergency")
            close(sessionID: id, reason: .emergency)
        }
    }

    func refreshPrivacyFilters() async -> Bool {
        for (id, session) in Array(sessions) {
            guard !Task.isCancelled else { return false }
            do {
                try await session.serializedSwitch { [weak self] in
                    guard let self, self.sessions[id] === session else { return }
                    try await session.waitUntilPrepared()
                    guard self.sessions[id] === session else { return }
                    guard session.preparedOrPreparing else { return }
                    try await session.refreshPrivacyCapture()
                }
            } catch {
                if sessions[id] === session { return false }
            }
        }
        return true
    }

    var directCount: Int { sessions.values.filter(\.direct).count }
    private let backend: TailRTCBackend
    private var sessions: [String: ActiveSession] = [:]
    private var activity: NSObjectProtocol?
    private nonisolated(unsafe) var screenWakeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var displayReconfigRegistered = false
    private var captureRestartTask: Task<Void, Never>?
    var onAllSessionsClosed: (() -> Void)?
    var onCopyShortcut: (() -> Void)?
    var onClipboardRevoked: ((String) -> Void)?
    var onSessionCountChanged: ((Int) -> Void)?

    deinit {
        if let observer = screenWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            screenWakeObserver = nil
        }
        if displayReconfigRegistered {
            CGDisplayRemoveReconfigurationCallback(
                Self.displayReconfigurationCallback,
                Unmanaged.passUnretained(self).toOpaque()
            )
            displayReconfigRegistered = false
        }
    }

    private func startDisplayObservers() {
        if screenWakeObserver == nil {
            screenWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleCaptureRestart(waking: true)
                }
            }
        }
        if !displayReconfigRegistered {
            let status = CGDisplayRegisterReconfigurationCallback(
                Self.displayReconfigurationCallback,
                Unmanaged.passUnretained(self).toOpaque()
            )
            if status == .success {
                displayReconfigRegistered = true
            }
        }
    }

    private func stopDisplayObservers() {
        captureRestartTask?.cancel()
        captureRestartTask = nil
        if let observer = screenWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            screenWakeObserver = nil
        }
        if displayReconfigRegistered {
            CGDisplayRemoveReconfigurationCallback(
                Self.displayReconfigurationCallback,
                Unmanaged.passUnretained(self).toOpaque()
            )
            displayReconfigRegistered = false
        }
    }

    private nonisolated static let displayReconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
        let relevant: CGDisplayChangeSummaryFlags = [
            .addFlag, .removeFlag, .enabledFlag, .disabledFlag, .mirrorFlag, .unMirrorFlag,
            .movedFlag, .setMainFlag, .setModeFlag, .desktopShapeChangedFlag
        ]
        guard !flags.intersection(relevant).isEmpty else { return }
        let engine = Unmanaged<MediaEngine>.fromOpaque(userInfo).takeUnretainedValue()
        Task { @MainActor [weak engine] in
            engine?.scheduleCaptureRestart()
        }
    }

    private func scheduleCaptureRestart(waking: Bool = false) {
        privacy.topologyChanged(waking: waking)
        guard !sessions.isEmpty else { return }
        captureRestartTask?.cancel()
        captureRestartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled, !self.sessions.isEmpty else { return }
            let ids = ShieldReport.desktopIDs()
            for session in self.sessions.values {
                if !ids.contains(session.displayID) { session.waitForScreen() }
                session.notifyTopology()
            }
            guard !ids.isEmpty else { return }
            await self.restartActiveCaptures()
        }
    }

    private func restartActiveCaptures() async {
        let activeSessions = Array(sessions)
        for (id, session) in activeSessions {
            guard !Task.isCancelled, sessions[id] === session else { continue }
            await session.restartCapture()
        }
    }

    private func updateActivity() {
        PlatformPower.setSessionActive(!sessions.isEmpty)
        onSessionCountChanged?(sessions.count)
        if sessions.isEmpty {
            stopDisplayObservers()
            if let token = activity {
                ProcessInfo.processInfo.endActivity(token)
                activity = nil
            }
        } else {
            startDisplayObservers()
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .latencyCritical],
                    reason: "Active SilkDesk remote desktop session"
                )
            }
        }
    }

    init(backend: TailRTCBackend = TailRTCBackend(useSystemAudioCapture: true)) {
        self.backend = backend
    }

    var supportedCodecs: [String] { backend.supportedCodecs }
    var sessionCount: Int { sessions.count }
    var lastSessionError: String?

    func sessionSummaries() async -> [[String: Any]] {
        var summaries: [[String: Any]] = []
        for (id, session) in Array(sessions).insertionSorted(by: { $0.key < $1.key }) {
            let snap = await session.transport.snapshot()
            guard sessions[id] === session else { continue }
            var summary: [String: Any] = [
                "id": id,
                "direct": session.direct,
                "connectionState": snap.connectionState,
                "iceState": snap.iceState
            ]
            if let encoder = snap.encoder { summary["encoder"] = encoder }
            if let width = snap.width { summary["width"] = width }
            if let height = snap.height { summary["height"] = height }
            if let framesEncoded = snap.framesEncoded { summary["framesEncoded"] = framesEncoded }
            if let fps = snap.fps { summary["fps"] = fps }
            if !session.direct, let viewerID = session.viewer?.ID,
               let path = TSAccess.connectionPath(for: viewerID, fallback: session.viewer?.networkPath) {
                summary["networkPath"] = path
            }
            summaries.append(summary)
        }
        return summaries
    }

    func isControlled(by nodeID: String) -> Bool {
        sessions.values.contains { $0.viewer?.ID == nodeID }
    }

    func hasViewer(address: String?) -> Bool {
        guard let address else { return false }
        return sessions.values.contains { $0.viewer?.TailscaleIPs?.contains(address) == true }
    }

    func enforceDirectAccess(plan: GatewayPlan?, validIDs: Set<UUID>) {
        let revoked = sessions.compactMap { id, session -> String? in
            guard session.direct else { return nil }
            guard let access = session.directAccess else { return plan == nil ? nil : id }
            return access.canContinue(plan: plan, validIDs: validIDs) ? nil : id
        }
        for id in revoked {
            sessions[id]?.sendMessage("direct-locked")
            close(sessionID: id, reason: .accessChanged)
        }
    }

    func endDirectViewers() {
        var ids: [String] = []
        for (id, session) in sessions where session.direct { ids.append(id) }
        for id in ids {
            sessions[id]?.sendMessage("direct-locked")
            close(sessionID: id, reason: .accessChanged)
        }
    }

    func endViewers(address: String?) {
        guard let address else { return }
        for (id, session) in sessions where session.viewer?.TailscaleIPs?.contains(address) == true {
            session.notifyDirectionChange()
            close(sessionID: id)
        }
    }

    enum SessionAccess {
        case notFound
        case allowed
        case forbidden
    }

    func sessionAccess(sessionID: String, callerIP: String?, direct: Bool, access: DirectAccess? = nil) -> SessionAccess {
        guard let session = sessions[sessionID] else { return .notFound }
        guard session.direct == direct, let callerIP else { return .forbidden }
        if direct && session.directAccess?.authID != access?.authID { return .forbidden }
        if session.ownerClientIP == callerIP { return .allowed }
        if session.viewer?.TailscaleIPs?.contains(where: { $0.lowercased() == callerIP }) == true {
            return .allowed
        }
        return .forbidden
    }

    func answer(sdp: String, displayID: CGDirectDisplayID, fps: Int, maxBitrateMbps: Int? = nil, showCursor: Bool = false, codec: String?,
                preferredCodec: String? = nil, hevcLevel: Int? = nil, maxCaptureSize: (width: Int, height: Int)? = nil, autoHeight: Int? = nil, audio: Bool, hostIPs: [String], viewer: TSAccess.Node?, direct: Bool = false, ownerClientIP: String? = nil, directAccess: DirectAccess? = nil, switchDirection: Bool, clientID: String? = nil, trace: Bool = false, lanPerformance: Bool = false, requirePrivacy: Bool = false) async throws -> (sessionID: String, sdp: String) {
        guard privacy.mayConnect else { throw MediaError("Mac privacy protection is ending. Reconnect later.") }
        let id = UUID().uuidString
        let route = try VPNMediaRoute.resolve(directAccess, peer: ownerClientIP, hosts: hostIPs)
        let transport = try backend.makeSession(route: route)
        let capture = MediaCapture(transport: transport)
        capture.privacy = privacy
        capture.autoHeight = autoHeight
        capture.setPrivacyPaused(true)
        #if !TAILREMOTE_RELEASE_APP
        if trace, FrameTrace.directory != nil {
            capture.trace = FrameTrace(file: id + ".capture.csv", columns: "ptsMs,callbackMs,returnedMs,status,displayMs")
        }
        #endif
        let session = ActiveSession(
            transport: transport,
            capture: capture,
            displayID: displayID,
            viewer: viewer,
            direct: direct,
            ownerClientIP: ownerClientIP,
            directAccess: directAccess,
            clientID: clientID
        )
        session.didFinish = { [weak self] in Task { @MainActor in self?.close(sessionID: id) } }
        session.didCaptureStop = { [weak self] in self?.scheduleCaptureRestart() }
        session.didStart = { [weak self] in self?.lastSessionError = nil }
        session.didFail = { [weak self] error in self?.lastSessionError = error.localizedDescription }
        session.privacyConnected = { [weak self] in
            guard let self, self.sessions[id] != nil, self.privacy.mayConnect else { return false }
            let owner: PrivacyOwner
            if let authID = directAccess?.authID {
                guard let login = self.sessionManager?.privacyOwner(authID) else { return false }
                owner = login
            } else if let viewer {
                owner = .tailnet(viewer.ID)
            } else {
                owner = .legacy(ownerClientIP ?? id, clientID ?? id)
            }
            guard self.privacy.connected(id, owner: owner, requirePrivacy: requirePrivacy) else { return false }
            // Transfer ownership only after the incoming connection has been
            // admitted. No empty interval, no grace for a displaced client.
            if self.privacy.reservesExit, let clientID, !clientID.isEmpty {
                self.closeOtherClients(keeping: clientID, excluding: id)
            }
            return true
        }
        session.revokeClipboard = { [weak self] in self?.onClipboardRevoked?(id) }
        session.onCopyShortcut = onCopyShortcut
        session.manager = sessionManager
        session.wireCallbacks()

        sessions[id] = session
        updateActivity()
        do {
            // The opposite host can see this reservation before either side starts capture.
            if let viewer {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    PeerDiscovery.checkControlDirection(viewer, switchDirection: switchDirection) { err in
                        if let err { cont.resume(throwing: err) } else { cont.resume() }
                    }
                }
            }
            guard sessions[id] != nil else { throw MediaError("Session closed.") }

            #if !TAILREMOTE_RELEASE_APP
            let fixedRateBps: Int? = capture.trace != nil &&
                ProcessInfo.processInfo.environment["TAILREMOTE_BENCHMARK_RATE"] == "fixed-6m" ? 6_000_000 : nil
            #else
            let fixedRateBps: Int? = nil
            #endif
            let options = MediaTransportOfferOptions(
                sdp: sdp,
                fps: fps,
                maxBitrateMbps: maxBitrateMbps,
                codec: codec,
                preferredCodec: preferredCodec,
                hevcLevel: hevcLevel,
                audio: audio,
                hostIPs: hostIPs,
                direct: direct,
                fixedBenchmarkBitrateBps: fixedRateBps,
                lanPerformance: lanPerformance
            )
            let result = try await transport.negotiateOffer(options) { limits in
                session.startPreparing(displayID: displayID, fps: fps, limits: limits, maxSize: maxCaptureSize, showCursor: showCursor)
            }
            guard sessions[id] != nil else { throw MediaError("Session closed.") }
            if let clientID, !clientID.isEmpty, !privacy.reservesExit {
                closeOtherClients(keeping: clientID, excluding: id)
            }
            return (id, result.sdp)
        } catch {
            close(sessionID: id)
            throw error
        }
    }

    func updateStream(sessionID: String, maxBitrateMbps: Int?, updateBitrate: Bool, fps: Int?, showCursor: Bool? = nil,
                      autoHeight: Int? = nil, expectedView: UInt32? = nil) async throws -> Bool {
        guard let session = sessions[sessionID] else { return false }
        return try await session.serializedSwitch { [weak self] in
            guard let self, self.sessions[sessionID] === session else { return false }
            try await session.waitUntilPrepared()
            guard self.sessions[sessionID] === session else { return false }
            if let expectedView {
                guard session.view.acceptsAdjustment(expectedView), session.capture.autoHeight != nil else {
                    throw PlatformError("View changed.", status: 409)
                }
            }
            return try await StreamChange.apply(capture: {
                if fps != nil || showCursor != nil || autoHeight != nil {
                    try await session.capture.update(fps: fps, showCursor: showCursor, autoHeight: autoHeight)
                }
            }, current: { self.sessions[sessionID] === session }, transport: {
                session.transport.updateStream(maxBitrateMbps: maxBitrateMbps, updateBitrate: updateBitrate, fps: fps)
            }, retire: { self.close(sessionID: sessionID) })
        }
    }

    func switchDisplay(sessionID: String, displayID: CGDirectDisplayID, maxBitrateMbps: Int?, updateBitrate: Bool,
                       fps: Int?, showCursor: Bool? = nil, sequence: UInt32? = nil, autoHeight: Int? = nil) async throws -> Bool {
        // Reserve the latest request before queuing. Intermediate clicks must
        // not start a new capture or briefly resume a superseded view.
        guard let session = sessions[sessionID], session.view.begin(sequence) else { return false }
        if sequence != nil { session.waitForScreen() }
        return try await session.serializedSwitch { [weak self] in
            guard let self, self.sessions[sessionID] === session else { return false }
            try await session.waitUntilPrepared()
            guard self.sessions[sessionID] === session, session.view.sequence == (sequence ?? 0) else { return false }
            session.waitForScreen()
            session.capture.autoHeight = autoHeight
            let committed = try await StreamChange.apply(capture: {
                if sequence != nil {
                    // Different SCStream identity rejects queued samples even on
                    // identical displays. Keep the negotiated transport and audio.
                    try await session.replaceSource(displayID: displayID, fps: fps, showCursor: showCursor)
                } else if session.capture.stream == nil {
                    try await session.startMissingStream(displayID: displayID, fps: fps, showCursor: showCursor)
                } else {
                    try await session.capture.switchDisplay(to: displayID, fps: fps, showCursor: showCursor)
                }
            }, current: { self.sessions[sessionID] === session }, transport: {
                session.transport.updateStream(maxBitrateMbps: maxBitrateMbps, updateBitrate: updateBitrate, fps: fps)
            }, retire: { self.close(sessionID: sessionID) })
            guard committed, session.view.sequence == (sequence ?? 0) else { return false }
            session.setDisplay(displayID)
            if let sequence { session.transport.stateLock.withLock { $0.viewFrames.arm(sequence) } }
            session.resumeScreen()
            return true
        }
    }

    func refreshDisplayGeometry(displayID: CGDirectDisplayID) async {
        for (id, session) in Array(sessions) where session.displayID == displayID {
            _ = try? await session.serializedSwitch { [weak self] in
                guard let self, self.sessions[id] === session else { return }
                try await session.waitUntilPrepared()
                guard self.sessions[id] === session else { return }
                do { try await session.capture.refreshGeometry() }
                catch {
                    if self.sessions[id] === session { self.close(sessionID: id) }
                    throw error
                }
            }
        }
    }

    func broadcast(_ text: String) {
        for session in sessions.values {
            session.sendMessage(text)
        }
    }

    func clipboardDisplay(_ id: String) -> CGDirectDisplayID? { sessions[id]?.displayID }
    func clipboardReady(_ id: String, key: String) -> Bool {
        guard let session = sessions[id], session.clipboardReady else { return false }
        return session.view.acceptsClipboard(key, session: id)
    }

    func notifyClipboardChange(_ frame: Data) {
        for session in sessions.values where session.clipboardReady { session.sendBinary(frame) }
    }

    func broadcastBinary(_ data: Data) {
        for session in sessions.values {
            session.sendBinary(data)
        }
    }

    func enableAudio(sessionID: String, sdp: String) async throws -> String? {
        guard let session = sessions[sessionID] else { return nil }
        guard let answer = try await session.transport.renegotiateAudio(offerSDP: sdp) else { return nil }
        guard sessions[sessionID] != nil else { return nil }
        return answer
    }

    func stats(sessionID: String) async -> [String: Any]? {
        guard let session = sessions[sessionID] else { return nil }
        #if !TAILREMOTE_RELEASE_APP
        let includeExtended = session.capture.trace != nil
        #else
        let includeExtended = false
        #endif
        var result = await session.transport.stats(includeExtended: includeExtended)
        guard sessions[sessionID] === session else { return nil }
        let capture = session.capture.captureCounters()
        result["autoFpsLimit"] = session.capture.autoFpsLimit
        result["framesCaptured"] = capture.frames
        result["idleSamples"] = capture.idle
        result["timedCaptures"] = capture.timed
        result["captureWaitMs"] = capture.waitMs
        result["coalescedFrames"] = capture.skipped
        result["sampleTimeMs"] = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000.0
        if !session.direct, let viewerID = session.viewer?.ID,
           let path = TSAccess.connectionPath(for: viewerID, fallback: session.viewer?.networkPath) {
            result["networkPath"] = path
        }
        #if !TAILREMOTE_RELEASE_APP
        if includeExtended {
            result["hostMonoMs"] = FrameTrace.nowMs
            result["hostWallMs"] = Date().timeIntervalSince1970 * 1000
        }
        #endif
        return result
    }

    private func closeOtherClients(keeping clientID: String, excluding currentID: String) {
        let displaced = sessions.compactMap { (sessionID, session) -> (String, ActiveSession)? in
            guard sessionID != currentID, session.clientID != clientID else { return nil }
            return (sessionID, session)
        }
        for (sessionID, session) in displaced {
            session.sendMessage("session-replaced")
            close(sessionID: sessionID, reason: .replaced)
        }
    }

    func close(sessionID: String, reason: PrivacyEndReason = .transport) {
        let removed = sessions.removeValue(forKey: sessionID)
        removed?.shutdown()
        if removed != nil { onClipboardRevoked?(sessionID) }
        if removed != nil { privacy.disconnected(sessionID, reason: reason) }
        updateActivity()
        if removed != nil && sessions.isEmpty {
            onAllSessionsClosed?()
        }
    }
}

@MainActor
private final class ActiveSession {
    private static let pictureReady = "video-ready".data(using: .utf8)!
    private static let requestKeyframe = "request-keyframe".data(using: .utf8)!

    let transport: TailRTCSession
    let capture: MediaCapture
    private(set) var displayID: CGDirectDisplayID
    let viewer: TSAccess.Node?
    let direct: Bool
    let ownerClientIP: String?
    weak var manager: DirectSessionManager?
    let directAccess: DirectAccess?
    let clientID: String?
    private let controls: PlatformInputSession

    var onCopyShortcut: (() -> Void)?
    var revokeClipboard: (() -> Void)?
    var clipboardReady: Bool {
        guard !closed, connected, !waitingForScreen, !view.pending, capture.privacy?.inputPaused != true else { return false }
        if let auth = directAccess?.authID { return manager?.lease(auth) != nil }
        return true
    }

    var privacyConnected: (() -> Bool)?
    var didFinish: (() -> Void)?
    var didCaptureStop: (() -> Void)?
    var didStart: (() -> Void)?
    var didFail: ((Error) -> Void)?

    private let streamID = UUID()
    private var connected = false
    private var captureStarted = false
    fileprivate var view = ViewFence()
    private var waitingForScreen = false
    private var closed = false
    private var prepareTask: Task<Void, Error>?
    private var lastSwitchTask: Task<Void, Never>?
    private var cursorTask: Task<Void, Never>?
    private var lastCursorShape: String = "default"

    init(transport: TailRTCSession, capture: MediaCapture, displayID: CGDirectDisplayID, viewer: TSAccess.Node?, direct: Bool, ownerClientIP: String? = nil, directAccess: DirectAccess? = nil, clientID: String? = nil) {
        self.transport = transport
        self.capture = capture
        self.displayID = displayID
        self.viewer = viewer
        self.direct = direct
        self.ownerClientIP = ownerClientIP
        self.directAccess = directAccess
        self.clientID = clientID
        self.controls = PlatformInputSession(display: displayID)
    }

    func setDisplay(_ newDisplayID: CGDirectDisplayID) {
        displayID = newDisplayID
        controls.setDisplay(newDisplayID)
    }

    func serializedSwitch<T>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = lastSwitchTask
        let task = Task<T, Error> { @MainActor in
            _ = await previous?.value
            return try await body()
        }
        lastSwitchTask = Task { @MainActor in
            _ = try? await task.value
        }
        return try await task.value
    }

    func startPreparing(displayID: CGDirectDisplayID, fps: Int, limits: CaptureLimits, maxSize: (width: Int, height: Int)? = nil, showCursor: Bool) {
        prepareTask = Task { @MainActor [weak self] in
            guard let self, !self.closed else { throw MediaError("Session closed.") }
            do {
                try await self.capture.prepare(displayID: displayID, fps: fps, limits: limits, maxSize: maxSize, showCursor: showCursor)
                guard !self.closed, let stream = self.capture.stream else {
                    if let orphan = self.capture.detachStream() {
                        self.capture.removeOutput(from: orphan)
                    }
                    throw MediaError("Session closed.")
                }
                try await stream.startCapture()
                if self.closed {
                    try? await stream.stopCapture()
                    let detached = self.capture.detachStream() ?? stream
                    self.capture.removeOutput(from: detached)
                    throw MediaError("Session closed.")
                }
                self.captureStarted = true
                if self.connected {
                    self.capture.requestKeyframe()
                    self.didStart?()
                }
            } catch {
                if !self.closed {
                    self.didFail?(error)
                    NSLog("Capture start failed: %@", error.localizedDescription)
                    self.didFinish?()
                }
                throw error
            }
        }
    }

    var preparedOrPreparing: Bool { prepareTask != nil }

    func resumeScreen() {
        waitingForScreen = false
        updatePrivacyGate()
    }

    func waitForScreen() {
        waitingForScreen = true
        releaseInput()
        updatePrivacyGate()
    }

    func updatePrivacyGate() {
        if waitingForScreen || capture.privacy?.inputPaused == true { revokeClipboard?() }
        capture.setPrivacyPaused(!connected || waitingForScreen || capture.privacy?.videoPaused == true)
    }

    func waitUntilPrepared() async throws {
        try await prepareTask?.value
    }

    func refreshPrivacyCapture() async throws {
        try await capture.refreshPrivacyFilter()
        // On an unchanged desktop there may be only idle samples after an
        // in-place filter change. A new filtered stream guarantees a first
        // picture without recycling anything captured before the filter ACK.
        try await Task.sleep(for: .milliseconds(200))
        guard !closed else { throw CancellationError() }
        if capture.privacy?.state == .systemLocked { return }
        guard capture.privacy?.state == .covering else { throw CancellationError() }
        if capture.needsFreshPicture {
            try await recreateCaptureStream()
            guard !closed, captureStarted, capture.stream != nil else { throw MediaError("Capture unavailable.") }
        }
    }

    func restartCapture() async {
        guard !closed, prepareTask != nil else { return }
        _ = try? await serializedSwitch { [weak self] in
            guard let self, !self.closed, self.prepareTask != nil else { return }
            try await self.waitUntilPrepared()
            guard !self.closed else { return }
            try await self.recreateCaptureStream()
        }
    }

    func replaceSource(displayID: CGDirectDisplayID, fps: Int?, showCursor: Bool?) async throws {
        if let old = capture.detachStream() {
            capture.removeOutput(from: old)
            captureStarted = false
            try await old.stopCapture()
        }
        try await startMissingStream(displayID: displayID, fps: fps, showCursor: showCursor)
    }

    func startMissingStream(displayID: CGDirectDisplayID, fps: Int?, showCursor: Bool?) async throws {
        guard !closed else { throw MediaError("Session closed.") }
        capture.resetFrameStateForRestart()
        try await createAndStartStream(displayID: displayID, fps: fps, showCursor: showCursor)
    }

    private func createAndStartStream(displayID: CGDirectDisplayID, fps: Int? = nil, showCursor: Bool? = nil) async throws {
        do {
            try await capture.reprepare(displayID: displayID, fps: fps, showCursor: showCursor)
            guard !closed, let newStream = capture.stream else {
                if let orphan = capture.detachStream() {
                    capture.removeOutput(from: orphan)
                }
                return
            }
            try await newStream.startCapture()
            if closed {
                try? await newStream.stopCapture()
                let detached = capture.detachStream() ?? newStream
                capture.removeOutput(from: detached)
                return
            }
            captureStarted = true
        } catch {
            if let failed = capture.detachStream() {
                capture.removeOutput(from: failed)
            }
            throw error
        }
    }

    private func recreateCaptureStream() async throws {
        guard let target = ShieldReport.captureTarget(current: displayID, main: CGMainDisplayID(),
                                                       active: ShieldReport.desktopIDs()) else { return }
        if let oldStream = capture.detachStream() {
            if captureStarted {
                captureStarted = false
                try? await oldStream.stopCapture()
            }
            capture.removeOutput(from: oldStream)
        }
        capture.resetFrameStateForRestart()
        guard !closed else { return }

        let retryDelaysMs = [0, 350, 750, 1500]
        var lastError: Error?
        for delayMs in retryDelaysMs {
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !closed else { return }
            do {
                try await createAndStartStream(displayID: target)
                if !closed && displayID != target {
                    // Keep the original input target gated until the viewer selects
                    // a fallback via a fresh offer or an explicit legacy switch.
                    waitForScreen()
                    notifyTopology()
                } else if !closed && waitingForScreen {
                    resumeScreen()
                }
                return
            } catch {
                lastError = error
            }
        }
        if let lastError, !closed {
            didFail?(lastError)
            NSLog("Screen capture restart failed: %@", lastError.localizedDescription)
            didFinish?()
        }
    }

    func wireCallbacks() {
        capture.didStop = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.closed else { return }
                self.didCaptureStop?()
            }
        }
        let capture = self.capture
        transport.onFrameDropped = { [weak capture] in
            capture?.noteFrameDropped()
        }
        transport.onKeyframeRequest = { [weak capture] in
            capture?.requestKeyframe()
        }
        transport.onConnected = { [weak self] in
            guard let self, !self.closed, !self.connected else { return }
            if let id = self.directAccess?.authID,
               self.manager?.media(id, stream: self.streamID, connected: true) != true {
                self.didFinish?()
                return
            }
            self.connected = true
            guard self.privacyConnected?() == true, !self.closed else {
                self.connected = false
                if let id = self.directAccess?.authID { self.manager?.media(id, stream: self.streamID, connected: false) }
                self.didFinish?()
                return
            }
            self.updatePrivacyGate()
            self.startCursorPolling()
            if self.captureStarted {
                self.capture.requestKeyframe()
                self.didStart?()
            }
        }
        transport.onDisconnected = { [weak self] in
            guard let self else { return }
            self.capture.setPrivacyPaused(true)
            self.releaseInput()
            self.didFinish?()
        }
        transport.onDataChannelMessage = { [weak self] packet in
            guard let self, !self.closed else { return }
            if packet == Self.requestKeyframe { self.capture.requestKeyframe(); return }
            if packet == Self.pictureReady {
                if !self.view.pending { self.capture.viewerHasPicture() }
                return
            }
            if self.view.pending {
                guard self.connected, !self.waitingForScreen, self.capture.privacy?.inputPaused != true else { return }
                let current = self.view.sequence
                let proof = self.transport.stateLock.withLock {
                    $0.viewFrames.sequence == current ? $0.viewFrames.proof : nil
                }
                if self.view.acknowledge(packet, proof: proof) {
                    self.capture.viewerHasPicture()
                    self.sendMessage("view-open:\(self.view.sequence)")
                }
                return
            }
            guard let packet = self.view.input(packet) else { return }
            let request = packet.first == 0x09 ? BinaryInputFrame.appSwitch(packet) : nil
            let data = request?.key ?? packet
            if let first = data.first, first >= 0x01 && first <= 0x08 {
                guard self.connected, !self.waitingForScreen, self.capture.privacy?.inputPaused != true else { return }
                if first == 0x05, self.capture.privacy?.reservesExit == true,
                   case let .key(true, modifiers, _, code)? = BinaryInputFrame.decode(data),
                   modifiers & 7 == 7,
                   code == "KeyP" || (code == "KeyR" && self.capture.privacy?.reservesStandbyExit == true) { return }
                if let id = self.directAccess?.authID {
                    guard let frame = BinaryInputFrame.decode(data) else { return }
                    if frame.renewsIdleDeadline {
                        guard self.manager?.activity(id) == true else { return }
                    } else if self.manager?.lease(id) == nil { return }
                }
                self.controls.handle(data)
                if first == 0x05, case let .key(true, mods, false, code)? = BinaryInputFrame.decode(data),
                   mods & 15 == 8, code == "KeyC" || code == "KeyX" {
                    self.onCopyShortcut?()
                }
                // Acknowledge delivery to the input handler, not a change of frontmost app.
                if first == 0x05, case let .key(_, mods, false, "Tab")? = BinaryInputFrame.decode(data), mods & 8 != 0 {
                    let suffix = request.map { ":" + String($0.id) } ?? ""
                    self.sendMessage("app-switch-received" + suffix)
                }
            }
        }
    }

    private var topologyNotice: Task<Void, Never>?
    func notifyTopology() {
        topologyNotice?.cancel()
        if transport.sendDataChannelText("display-configuration-changed") { return }
        topologyNotice = Task { @MainActor [weak self] in
            for delay in [250, 500, 1000, 2000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !self.closed else { return }
                if self.transport.sendDataChannelText("display-configuration-changed") { return }
            }
            if let self, !self.closed, self.connected { self.didFinish?() }
        }
    }

    func notifyDirectionChange() {
        sendMessage("direction-switched")
    }

    func sendMessage(_ text: String) {
        transport.sendDataChannelText(text)
    }

    func sendBinary(_ data: Data) {
        transport.sendDataChannelBinary(data)
    }

    func releaseInput() { controls.releaseHeld() }

    func shutdown() {
        topologyNotice?.cancel()
        if connected, let id = directAccess?.authID {
            manager?.media(id, stream: streamID, connected: false)
        }
        closed = true
        prepareTask?.cancel()
        prepareTask = nil
        cursorTask?.cancel()
        cursorTask = nil
        controls.releaseHeld()
        capture.stop()
        transport.close()
        let stream = capture.detachStream()
        if captureStarted, let stream {
            captureStarted = false
            let capture = self.capture
            Task { @MainActor in
                try? await stream.stopCapture()
                capture.removeOutput(from: stream)
                #if !TAILREMOTE_RELEASE_APP
                capture.trace?.flush()
                #endif
            }
        } else if let stream {
            capture.removeOutput(from: stream)
        }
    }

    private func startCursorPolling() {
        guard cursorTask == nil else { return }
        cursorTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.closed {
                let shape = MediaEngine.currentCursorShape()
                if shape != self.lastCursorShape {
                    self.lastCursorShape = shape
                    self.sendBinary(BinaryControlFrame.encodeCursorShape(shape))
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }
}

extension BinaryInputFrame {
    var renewsIdleDeadline: Bool {
        switch self {
        case .key(false, _, _, _), .mouseButton(false, _, _, _, _, _): return false
        case .wheel(_, _, _, _, _, let dx, let dy): return dx != 0 || dy != 0
        case .magnify(_, _, _, _, let amount): return amount != 0
        default: return true
        }
    }
}
