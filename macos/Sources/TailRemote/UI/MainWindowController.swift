import AppKit
import QuartzCore

@MainActor
final class HubWindow: NSWindow {
    func repositionTrafficLights() {
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let xOffsets: [CGFloat] = [18, 38, 58]
        // Position traffic lights at y=24pt from the top edge.
        let targetCenterFromWindowTop: CGFloat = 24
        if let titlebarView = standardWindowButton(.closeButton)?.superview,
           let container = titlebarView.superview,
           container.frame.height < HubTheme.titlebarHeight {
            let delta = HubTheme.titlebarHeight - container.frame.height
            var cf = container.frame
            cf.size.height = HubTheme.titlebarHeight
            if !((container.superview?.isFlipped) ?? false) {
                cf.origin.y -= delta
            }
            container.frame = cf
            titlebarView.frame = container.bounds
        }
        for (type, x) in zip(buttons, xOffsets) {
            guard let btn = standardWindowButton(type), let superview = btn.superview else { continue }
            var f = btn.frame
            let targetTop = targetCenterFromWindowTop - f.height * 0.5
            f.origin.x = x
            f.origin.y = superview.isFlipped
                ? targetTop
                : max(2, superview.bounds.height - targetTop - f.height)
            btn.setFrameOrigin(f.origin)
        }
    }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        repositionTrafficLights()
    }
}

// Store content dimensions in points. An absent height follows the current cards.
struct HubWindowSize {
    private static let key = "SilkDesk.HubContentSize"
    private(set) var width: CGFloat
    private(set) var height: CGFloat?

    init(defaults: UserDefaults) {
        let saved = defaults.dictionary(forKey: Self.key)
        func read(_ name: String, _ range: ClosedRange<CGFloat>) -> CGFloat? {
            guard let number = saved?[name] as? NSNumber else { return nil }
            let value = CGFloat(number.doubleValue)
            guard value.isFinite, value > 0 else { return nil }
            return min(max(value, range.lowerBound), range.upperBound)
        }
        width = read("width", HubTheme.minWidth...HubTheme.maxWidth) ?? HubTheme.windowWidth
        height = read("height", HubTheme.minHeight...HubTheme.maxManualHeight)
    }

    mutating func record(from before: NSSize, to after: NSSize, defaults: UserDefaults) {
        // Moving only a side edge should not freeze automatic height.
        if abs(after.width - before.width) >= 1 {
            width = min(max(after.width, HubTheme.minWidth), HubTheme.maxWidth)
        }
        if abs(after.height - before.height) >= 1 {
            height = min(max(after.height, HubTheme.minHeight), HubTheme.maxManualHeight)
        }
        var saved = ["width": Double(width)]
        saved["height"] = height.map { Double($0) }
        defaults.set(saved, forKey: Self.key)
    }

    mutating func reset(defaults: UserDefaults) {
        defaults.removeObject(forKey: Self.key)
        self = HubWindowSize(defaults: defaults)
    }

    func fitted(contentHeight: CGFloat, screenHeight: CGFloat) -> NSSize {
        let limit = min(height == nil ? HubTheme.maxAutoHeight : HubTheme.maxManualHeight,
                        max(HubTheme.minHeight, screenHeight - 48))
        return NSSize(width: width, height: min(max(height ?? ceil(contentHeight), HubTheme.minHeight), limit))
    }
}

@MainActor
final class MainWindowController: NSObject {
    let model: HubViewModel
    private(set) var window: HubWindow?
    private var pollTimer: Timer?
    private var peerTimer: Timer?
    private let defaults: UserDefaults
    private var preferredSize: HubWindowSize
    private var resizeStart: NSSize?
    private var idleWidth: NSLayoutConstraint?
    private var suppressNextBecomeKeyRefresh = false

    init(model: HubViewModel, defaults: UserDefaults = .standard) {
        self.model = model
        self.defaults = defaults
        self.preferredSize = HubWindowSize(defaults: defaults)
    }

    deinit {
        pollTimer?.invalidate()
        peerTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func prepareWindow() {
        guard window == nil else { return }
        let controller = HubViewController(model: model) { [weak self] desiredHeight in
            self?.fitWindowHeight(to: desiredHeight)
        }
        controller.onResetWindowSize = { [weak self] in self?.resetWindowSize() }
        let initial = preferredSize.fitted(contentHeight: HubTheme.initialHeight,
                                           screenHeight: NSScreen.main?.visibleFrame.height ?? 900)
        // Construct with the final style and bounds. A fitting size inferred from
        // compressible title and address labels must not determine the first frame.
        let win = HubWindow(contentRect: NSRect(origin: .zero, size: initial),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        win.title = "SilkDesk"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.titlebarSeparatorStyle = .none
        win.collectionBehavior.insert(.fullScreenNone)
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        // A stack's fitting width changes when rows are hidden or replaced.
        // Prefer the saved width over intrinsic sizes, except during a live drag.
        let width = controller.view.widthAnchor.constraint(equalToConstant: initial.width)
        width.priority = .init(999)
        width.isActive = true
        idleWidth = width
        win.contentViewController = controller
        win.contentMinSize = NSSize(width: HubTheme.minWidth, height: HubTheme.minHeight)
        win.contentMaxSize = NSSize(width: HubTheme.maxWidth, height: HubTheme.maxManualHeight)
        win.setContentSize(initial)
        win.center()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(windowDidResize(_:)), name: NSWindow.didResizeNotification, object: win)
        nc.addObserver(self, selector: #selector(windowDidEndLiveResize(_:)), name: NSWindow.didEndLiveResizeNotification, object: win)
        nc.addObserver(self, selector: #selector(windowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: win)
        nc.addObserver(self, selector: #selector(windowWillStartLiveResize(_:)), name: NSWindow.willStartLiveResizeNotification, object: win)
        nc.addObserver(self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: win)
        win.repositionTrafficLights()
        window = win
        fitWindowHeight(to: controller.naturalContentHeight())
    }

    func show(refreshPeers shouldRefresh: Bool = true) {
        prepareWindow()
        #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
        let uiTestMode = UITestHarness.isEnabled(CommandLine.arguments)
        #else
        let uiTestMode = false
        #endif
        if !uiTestMode { model.refreshLocal() }
        (window?.contentViewController as? HubViewController)?.render(model.makeState(), force: true)
        suppressNextBecomeKeyRefresh = !shouldRefresh && !(window?.isKeyWindow ?? false)
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        if let controller = window?.contentViewController as? HubViewController {
            fitWindowHeight(to: controller.naturalContentHeight())
        }
        window?.repositionTrafficLights()
        NSApp.activate(ignoringOtherApps: true)
        if !uiTestMode { startPolling() }
        if shouldRefresh && !uiTestMode {
            model.refreshPeers()
        }
    }

    @objc private func windowDidResize(_ notification: Notification) {
        window?.repositionTrafficLights()
    }

    @objc private func windowDidEndLiveResize(_ notification: Notification) {
        guard let window, let before = resizeStart else { return }
        resizeStart = nil
        preferredSize.record(from: before, to: window.contentRect(forFrameRect: window.frame).size, defaults: defaults)
        idleWidth?.constant = preferredSize.width
        idleWidth?.isActive = true
        window.repositionTrafficLights()
        if let controller = window.contentViewController as? HubViewController {
            fitWindowHeight(to: controller.naturalContentHeight())
        }
    }

    func resetWindowSize() {
        preferredSize.reset(defaults: defaults)
        idleWidth?.constant = preferredSize.width
        guard let window, let controller = window.contentViewController as? HubViewController else { return }
        fitWindowHeight(to: controller.naturalContentHeight())
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
        if UITestHarness.isEnabled(CommandLine.arguments) { return }
        #endif
        model.refreshLocal()
        if suppressNextBecomeKeyRefresh {
            suppressNextBecomeKeyRefresh = false
            return
        }
        model.refreshViewingPeers()
        model.refreshPeers()
    }

    @objc private func windowWillStartLiveResize(_ notification: Notification) {
        guard let window else { return }
        resizeStart = window.contentRect(forFrameRect: window.frame).size
        idleWidth?.isActive = false
    }

    private func fitWindowHeight(to desiredContentHeight: CGFloat) {
        guard let window, resizeStart == nil else { return }
        let screen = window.screen ?? NSScreen.main
        let current = window.contentRect(forFrameRect: window.frame)
        var target = preferredSize.fitted(contentHeight: desiredContentHeight,
                                          screenHeight: screen?.visibleFrame.height ?? 900)
        if abs(current.width - target.width) >= 1 {
            window.setContentSize(NSSize(width: target.width, height: current.height))
            if let controller = window.contentViewController as? HubViewController {
                target = preferredSize.fitted(contentHeight: controller.naturalContentHeight(),
                                              screenHeight: screen?.visibleFrame.height ?? 900)
            }
        }
        // A content refresh must never replay an old width over a live drag.
        var frame = window.frame
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: target)).size
        guard abs(frame.height - size.height) >= 1 || frame.width != size.width else { return }
        frame.origin.y = frame.maxY - size.height
        frame.size = size
        if let screen { frame = window.constrainFrameRect(frame, to: screen) }
        window.setFrame(frame, display: true, animate: false)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        pollTimer?.invalidate()
        pollTimer = nil
        peerTimer?.invalidate()
        peerTimer = nil
        resizeStart = nil
        idleWidth?.isActive = true
        let closingWindow = notification.object as? NSWindow ?? window
        (closingWindow?.contentViewController as? HubViewController)?.closeDetails()
        // Hide Dock icon again once closed.
        DispatchQueue.main.async {
            let hasVisibleMainWindow = NSApp.windows.contains {
                $0 !== closingWindow && $0.isVisible && $0.canBecomeMain && !($0 is NSPanel)
            }
            if !hasVisibleMainWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refreshLocal() }
        }
        peerTimer?.invalidate()
        peerTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refreshPeers(background: true) }
        }
    }
}
