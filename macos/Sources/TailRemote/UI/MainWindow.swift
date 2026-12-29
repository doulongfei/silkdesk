import AppKit

// MARK: - HubViewController

@MainActor
final class HubViewController: NSViewController {
    let model: HubViewModel
    var onResetWindowSize: (() -> Void)?
    private let onDesiredHeight: ((CGFloat) -> Void)?

    let rootView = ThemedView(
        frame: NSRect(x: 0, y: 0, width: HubTheme.windowWidth, height: HubTheme.initialHeight),
        translatesMask: true,
        style: .windowBackground
    )

    // Titlebar controls
    let titlebarTabsContainer = ThemedView(style: .fill(.labelColor, alpha: 0.06))
    var tailscaleTabBtn: ShareTabButton!
    var directTabBtn: ShareTabButton!
    let statusPill = ThemedView(pill: true)
    private let statusDot = HubTheme.makeDot(size: 7, color: .systemGreen)
    let statusLabel = HubTheme.makeLabel("", size: 12, weight: .semibold)

    // Scroll & body
    private let scrollView = NSScrollView()
    private let documentView = ThemedView(flipped: true)
    private let bodyStack = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 18)

    // Share section
    private let shareTitleLabel = HubTheme.makeLabel("", size: 12, weight: .semibold, color: .secondaryLabelColor)
    var permissionsBanner: PermissionsBanner!
    let shareCard = HubTheme.makeCard(cornerRadius: 14, hasShadow: true)
    let tailscaleCard = TailscaleShareCard()
    let directCard = DirectShareCard()
    private let approvalText = NSTextField(wrappingLabelWithString: "")
    private let approvalButton = ModernButton(variant: .secondary, compact: true)
    private var approvalRow: NSStackView!
    private let networkCard = LANNetworkCard()
    private let permissionButton = ModernButton(variant: .secondary, compact: true, leadingSymbol: "checkmark.shield")
    private let settingsButton = ModernButton(variant: .icon, compact: true, leadingSymbol: "gearshape")
    private var preferencesWindow: NSPanel?
    private let settingsScroll = NSScrollView()
    private var selectedSettings = 0
    private let sections = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 8)
    private let options = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 12)
    private let appearanceKey = "SilkDesk.HubAppearance"
    private lazy var lanSettings = LANSettings(model: model)
    private var devicesSection: NSStackView!

    // Devices section
    private let devicesTitleLabel = HubTheme.makeLabel("", size: 12, weight: .semibold, color: .secondaryLabelColor)
    private let devicesSpinner = NSProgressIndicator()
    let emptyCard = HubTheme.makeCard(cornerRadius: 14, hasShadow: false)
    private let emptyIconView = NSImageView()
    private let emptyTitleLabel = HubTheme.makeLabel("", size: 14, weight: .semibold, singleLine: true)
    private let emptySubtitleLabel = HubTheme.makeLabel("", size: 12.5, color: .secondaryLabelColor, singleLine: false)
    private let emptyAICopyButton = ModernButton(variant: .secondary, compact: true, title: AppLanguage.shared.t("ai.copy"))
    let peersCard = HubTheme.makeCard(cornerRadius: 14, hasShadow: true)
    private let peersStack = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 0)

    // Footer
    private let footerBar = ThemedView(style: .footerBar)
    private let footerUpdateBox = NSView()
    private(set) var currentFooterUpdateView: NSView?
    private var lastFooterUpdaterState: AppUpdater.State?
    private var lastFooterLanguageCode: String?
    private var lastFooterAppVersion: String?
    private let displayErrorLabel = HubTheme.makeLabel("", size: 12, color: .systemRed)
    let remoteUnlockCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let launchAtLoginCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    private var observers: [NSObjectProtocol] = []
    private var peerRowsByID: [String: PeerRow] = [:]
    private var renderedPeerIDs: [String] = []
    private var renderedState: HubState?

    init(model: HubViewModel, onDesiredHeight: ((CGFloat) -> Void)? = nil) {
        self.model = model
        self.onDesiredHeight = onDesiredHeight
        super.init(nibName: nil, bundle: nil)
    }

    required convenience init?(coder: NSCoder) { fatalError() }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        applyAppearance()
    }

    override func loadView() {
        self.view = rootView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildHierarchy()
        bindCallbacks()
        render(model.makeState(), force: true)
    }

    private func buildHierarchy() {
        rootView.widthAnchor.constraint(greaterThanOrEqualToConstant: HubTheme.minWidth).isActive = true
        rootView.widthAnchor.constraint(lessThanOrEqualToConstant: HubTheme.maxWidth).isActive = true
        rootView.onRefreshShortcut = { [weak self] in
            guard let self else { return }
            self.model.refreshPeers()
        }

        // 1. Titlebar (44 pt total: 8 pt top padding + 36 pt bar)
        let titlebarContainer = NSView()
        titlebarContainer.translatesAutoresizingMaskIntoConstraints = false
        let titlebarBar = NSView()
        titlebarBar.translatesAutoresizingMaskIntoConstraints = false
        titlebarContainer.addSubview(titlebarBar)
        rootView.addSubview(titlebarContainer)

        tailscaleTabBtn = ShareTabButton(title: "Tailscale") { [weak self] in self?.model.shareTab = .tailscale }
        directTabBtn = ShareTabButton(title: "LAN / VPN") { [weak self] in self?.model.shareTab = .direct }
        titlebarTabsContainer.layer?.cornerRadius = 8
        titlebarTabsContainer.layer?.cornerCurve = .continuous
        let tabsStack = HubTheme.makeStack([tailscaleTabBtn.control, directTabBtn.control], orientation: .horizontal, alignment: .centerY, spacing: 2)
        titlebarTabsContainer.addSubview(tabsStack)
        tabsStack.pinEdges(to: titlebarTabsContainer, inset: 2)

        // Status pill
        let statusStack = HubTheme.makeStack([statusDot, statusLabel], orientation: .horizontal, alignment: .centerY, spacing: 6)
        statusLabel.setContentCompressionResistancePriority(.init(999), for: .horizontal)
        statusPill.addSubview(statusStack)
        statusStack.pinEdges(to: statusPill, horizontal: 10, vertical: 5)

        titlebarBar.addSubview(titlebarTabsContainer)
        titlebarBar.addSubview(statusPill)
        let centerTabs = titlebarTabsContainer.centerXAnchor.constraint(equalTo: titlebarBar.centerXAnchor)
        centerTabs.priority = .init(750)

        NSLayoutConstraint.activate([
            titlebarContainer.topAnchor.constraint(equalTo: rootView.topAnchor),
            titlebarContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            titlebarContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            titlebarContainer.heightAnchor.constraint(equalToConstant: HubTheme.titlebarHeight),

            titlebarBar.topAnchor.constraint(equalTo: titlebarContainer.topAnchor, constant: 6),
            titlebarBar.leadingAnchor.constraint(equalTo: titlebarContainer.leadingAnchor),
            titlebarBar.trailingAnchor.constraint(equalTo: titlebarContainer.trailingAnchor),
            titlebarBar.heightAnchor.constraint(equalToConstant: 36),

            centerTabs,
            titlebarTabsContainer.leadingAnchor.constraint(greaterThanOrEqualTo: titlebarBar.leadingAnchor, constant: 84),
            titlebarTabsContainer.centerYAnchor.constraint(equalTo: titlebarBar.centerYAnchor),

            statusPill.leadingAnchor.constraint(greaterThanOrEqualTo: titlebarTabsContainer.trailingAnchor, constant: 8),
            statusPill.trailingAnchor.constraint(equalTo: titlebarBar.trailingAnchor, constant: -13),
            statusPill.centerYAnchor.constraint(equalTo: titlebarBar.centerYAnchor)
        ])

        // 2. ScrollView & Body
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        rootView.addSubview(scrollView)

        scrollView.documentView = documentView
        documentView.addSubview(bodyStack)
        documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor).isActive = true
        bodyStack.pinEdges(to: documentView, top: 10, leading: 18, bottom: 18, trailing: 18)

        // Share section
        permissionsBanner = PermissionsBanner(
            onRequestPermission: { [weak self] in self?.model.requestPermission($0) },
            onCheck: { [weak self] in self?.model.recheckPermissions() },
            onRepair: { [weak self] in self?.showPermissionRepair() },
            onRestart: { [weak self] in self?.confirmPermissionRestart() }
        )
        let shareCardContent = HubTheme.makeStack([tailscaleCard.view, directCard.view], orientation: .vertical, alignment: .width, spacing: 0)
        shareCard.addSubview(shareCardContent)
        shareCardContent.pinEdges(to: shareCard, inset: 16)

        approvalText.font = .systemFont(ofSize: 12.5)
        approvalText.textColor = .systemOrange
        approvalText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        approvalButton.onClick = { [weak self] in self?.model.openServiceApprovals() }
        approvalRow = HubTheme.makeStack([approvalText, HubTheme.makeSpacer(minWidth: 4), approvalButton],
                                         orientation: .horizontal, alignment: .centerY, spacing: 8)
        settingsButton.onClick = { [weak self] in self?.showPreferences() }
        applyAppearance()
        let heading = HubTheme.makeStack([shareTitleLabel, HubTheme.makeSpacer(), settingsButton],
                                         orientation: .horizontal, alignment: .centerY)
        let shareSection = HubTheme.makeStack([heading, permissionsBanner.view, approvalRow, shareCard], orientation: .vertical, alignment: .width, spacing: 9)
        bodyStack.addArrangedSubview(shareSection)

        // Devices section
        devicesSpinner.style = .spinning
        devicesSpinner.controlSize = .mini
        devicesSpinner.translatesAutoresizingMaskIntoConstraints = false
        devicesSpinner.isHidden = true
        devicesTitleLabel.setContentHuggingPriority(.required, for: .horizontal)

        let devicesHeader = HubTheme.makeStack([devicesTitleLabel, devicesSpinner, HubTheme.makeSpacer(priority: .init(1))], orientation: .horizontal, alignment: .centerY, spacing: 6)

        emptyIconView.translatesAutoresizingMaskIntoConstraints = false
        emptyIconView.contentTintColor = .secondaryLabelColor
        emptyIconView.setContentHuggingPriority(.required, for: .horizontal)
        emptyIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        emptyTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptySubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptySubtitleLabel.preferredMaxLayoutWidth = 380
        emptyAICopyButton.isHidden = true
        emptyAICopyButton.onClick = { [weak self] in self?.model.copyTroubleshootingForAI(.discovery) }
        let emptyTextStack = HubTheme.makeStack([emptyTitleLabel, emptySubtitleLabel, emptyAICopyButton], orientation: .vertical, alignment: .leading, spacing: 6)
        let emptyRow = HubTheme.makeStack([emptyIconView, emptyTextStack], orientation: .horizontal, alignment: .centerY, spacing: 14)
        emptyCard.addSubview(emptyRow)
        emptyRow.pinEdges(to: emptyCard, inset: 16)

        peersCard.addSubview(peersStack)
        peersStack.pinEdges(to: peersCard)

        bodyStack.addArrangedSubview(networkCard.view)
        devicesSection = HubTheme.makeStack([devicesHeader, emptyCard, peersCard], orientation: .vertical, alignment: .width, spacing: 9)
        bodyStack.addArrangedSubview(devicesSection)

        // 3. Footer Divider & Footer Bar
        let footerDivider = HubTheme.makeDivider(alpha: 0.5)
        rootView.addSubview(footerDivider)
        rootView.addSubview(footerBar)

        footerUpdateBox.translatesAutoresizingMaskIntoConstraints = false
        footerUpdateBox.setContentHuggingPriority(.required, for: .horizontal)
        footerUpdateBox.setContentCompressionResistancePriority(.init(490), for: .horizontal)
        footerUpdateBox.pinSize(height: 24)

        displayErrorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for (cb, action) in [(remoteUnlockCheckbox, #selector(toggleRemoteUnlock(_:))), (launchAtLoginCheckbox, #selector(toggleLaunchAtLogin(_:)))] {
            cb.target = self
            cb.action = action
            cb.translatesAutoresizingMaskIntoConstraints = false
            cb.lineBreakMode = .byTruncatingTail
            cb.setContentHuggingPriority(.defaultLow, for: .horizontal)
            cb.setContentCompressionResistancePriority(.init(480), for: .horizontal)
        }

        permissionButton.onClick = { [weak self] in
            self?.selectedSettings = 5
            self?.showPreferences()
        }
        let footerStack = HubTheme.makeStack([
            footerUpdateBox,
            displayErrorLabel,
            HubTheme.makeSpacer(),
            permissionButton
        ], orientation: .horizontal, alignment: .centerY, spacing: 12)
        footerBar.addSubview(footerStack)
        footerStack.pinEdges(to: footerBar, horizontal: 18, vertical: 12)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: titlebarContainer.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            footerBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: rootView.bottomAnchor)
        ])
    }

    private func bindCallbacks() {
        tailscaleCard.onCopyLink = { [weak self] in self?.model.copyURL() }
        tailscaleCard.onCopyErrorForAI = { [weak self] in self?.model.copyTroubleshootingForAI(.tailscale) }

        directCard.onToggleEnabled = { [weak self] in self?.model.setDirectEnabled($0) }
        directCard.issues.addArrangedSubview(networkCard.rows)
        directCard.issues.addArrangedSubview(networkCard.retry)
        directCard.onManage = { [weak self] in self?.showPreferences(section: 1) }
        networkCard.privacy.onClick = { [weak self] in self?.showPreferences(section: 4) }
        directCard.vpnPolicy = { [weak self] address in
            guard let entry = self?.model.host.lanMenu?.coordinator.status?.plan.addresses.first(where: {
                $0.ip == address && $0.isVPN
            }) else { return nil }
            return entry.delegated ? lanText("VPN 策略", "VPN policy") : lanText("IP 限制", "IP filter")
        }
        directCard.onResize = { [weak self] in self?.notifyDesiredHeight() }
        directCard.onCopyLink = { [weak self] in self?.model.copyDirectURL($0, port: $1) ?? false }
        directCard.onCode = { [weak self] in self?.lanSettings.editCode() }
        directCard.onTemporary = { [weak self] in self?.lanSettings.editTemporary() }
        directCard.onSessions = { [weak self] in self?.lanSettings.manageSessions() }
        directCard.onIdle = { [weak self] in self?.lanSettings.editIdle() }
        directCard.onRenew = { [weak self] in self?.model.refreshInvitation(origin: $0) }
        directCard.onCopyErrorForAI = { [weak self] in self?.model.copyTroubleshootingForAI(.direct) }
        directCard.onSetPort = { [weak self] port, done in
            guard let self else { done(nil); return }
            self.model.setDirectPort(port, completion: done)
        }

        model.onChange = { [weak self] state in self?.render(state) }

        let langObs = NotificationCenter.default.addObserver(forName: AppLanguage.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.render(self.model.makeState())
            }
        }
        let updObs = NotificationCenter.default.addObserver(forName: AppUpdater.didChangeNotification, object: model.updater, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.render(self.model.makeState())
            }
        }
        observers = [langObs, updObs]
    }

    func render(_ state: HubState, force: Bool = false) {
        guard force || state != renderedState else { return }
        renderedState = state

        let lang = AppLanguage.shared
        let permissionsReady = state.screenRecording && state.accessibility

        // Titlebar tabs & right controls
        let tsActive = state.remoteURL != nil && state.networkError == nil
        let dnActive = state.directAvailability == .ready || state.directAvailability == .partial
        tailscaleTabBtn.update(selected: state.shareTab == .tailscale, active: tsActive)
        directTabBtn.update(selected: state.shareTab == .direct, active: dnActive)
        titlebarTabsContainer.isHidden = false

        // The title bar describes the host. Tab dots describe each access path.
        let online = tsActive || dnActive
        let ready = online && permissionsReady
        statusLabel.stringValue = !online
            ? lang.t("status.offline")
            : (!permissionsReady
                ? lang.t("status.setupNeeded")
                : (state.connections > 0
                    ? lang.t("status.connected", ["count": "\(state.connections)"])
                    : lang.t("status.ready")))
        let partial = permissionsReady && (state.directAvailability == .partial ||
            (tsActive && state.directAvailability == .unavailable))
        if partial { statusLabel.stringValue = lanText("部分可用", "Partial") }
        statusLabel.toolTip = statusLabel.stringValue
        let statusColor: NSColor = ready && !partial ? .systemGreen : .systemOrange
        statusLabel.textColor = .labelColor
        statusDot.style = .fill(statusColor)
        statusPill.style = .fill(statusColor, alpha: 0.11)

        // Share section
        shareTitleLabel.stringValue = state.shareTab == .direct ? "SilkDesk" : lang.t("share.title")
        shareTitleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        shareTitleLabel.textColor = .labelColor
        permissionButton.configure(title: lanText("系统权限", "Permissions"), leadingSymbol: "checkmark.shield")
        settingsButton.toolTip = lanText("设置", "Settings")
        settingsButton.customAccessibilityLabel = lanText("设置", "Settings")
        if state.shareTab != .direct || !permissionsReady { directCard.hideQR() }
        approvalRow.isHidden = !state.loginApproval && !state.daemonApproval
        if !approvalRow.isHidden {
            if state.loginApproval && state.daemonApproval {
                approvalText.stringValue = lanText("请先允许 SilkDesk 在后台运行以启用锁屏输入，再核对「登录时打开」。", "Approve background activity for Lock Screen input, then check Open at Login.")
            } else if state.daemonApproval {
                approvalText.stringValue = lanText("锁屏输入待批准。请由管理员允许 SilkDesk 在后台运行。", "Lock Screen input needs admin approval for background activity.")
            } else {
                approvalText.stringValue = lanText("登录启动待批准。请在登录项中允许 SilkDesk。", "Allow SilkDesk in Login Items to launch at login.")
            }
            approvalButton.configure(title: lanText("打开系统设置", "Open Settings"), leadingSymbol: "gearshape")
        }
        permissionsBanner.view.isHidden = permissionsReady
        shareCard.isHidden = !permissionsReady
        if !permissionsReady {
            directCard.closePortPopover()
            permissionsBanner.update(state: state, lang: lang)
        } else {
            let showTailscale = state.shareTab == .tailscale
            tailscaleCard.view.isHidden = !showTailscale
            directCard.view.isHidden = showTailscale
            if showTailscale {
                directCard.closePortPopover()
                tailscaleCard.update(state: state, lang: lang)
            } else {
                networkCard.update(state, host: model.host)
                directCard.issues.isHidden = networkCard.rows.isHidden && networkCard.retry.isHidden
                directCard.update(state: state, lang: lang)
            }
        }

        let directPage = state.shareTab == .direct
        networkCard.view.isHidden = !directPage || !permissionsReady
        devicesSection.isHidden = directPage


        // Devices section
        devicesTitleLabel.stringValue = lang.t("devices.title")
        let showSpinner = state.discovering && state.peers.isEmpty
        devicesSpinner.isHidden = !showSpinner
        if showSpinner { devicesSpinner.startAnimation(nil) } else { devicesSpinner.stopAnimation(nil) }

        if let error = state.discoveryError, state.peers.isEmpty {
            emptyCard.isHidden = false
            peersCard.isHidden = true
            clearPeerRowsIfNeeded()
            let showAI = !AITroubleshoot.isSimpleTailscalePrerequisite(error)
            let tunRequired = error == TSAccess.AccessError.tunRequired.errorDescription
            emptyIconView.image = HubTheme.symbolImage("wifi.exclamationmark", size: 22, weight: .regular)
            emptyTitleLabel.stringValue = lang.t("devices.errorTitle")
            emptySubtitleLabel.stringValue = tunRequired
                ? lang.t("tailscale.tunRequired")
                : (showAI ? lang.t("ai.tailscaleFailed") : error)
            emptyAICopyButton.isHidden = !showAI
            if showAI {
                configureAICopyButton(emptyAICopyButton, copied: state.aiCopiedTarget == .discovery, lang: lang)
            }
        } else if state.peers.isEmpty {
            emptyCard.isHidden = false
            peersCard.isHidden = true
            clearPeerRowsIfNeeded()
            emptyIconView.image = HubTheme.symbolImage("laptopcomputer.and.iphone", size: 22, weight: .regular)
            emptyTitleLabel.stringValue = state.discovering ? lang.t("devices.looking") : lang.t("devices.emptyTitle")
            emptySubtitleLabel.stringValue = lang.t("devices.emptySub")
            emptyAICopyButton.isHidden = true
        } else {
            emptyCard.isHidden = true
            peersCard.isHidden = false
            syncPeerRows(state: state, lang: lang)
        }

        // Footer
        updateFooterUpdaterControl(state: state, lang: lang)
        displayErrorLabel.stringValue = state.displayError ?? ""
        displayErrorLabel.isHidden = (state.displayError == nil)

        let checkboxAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        remoteUnlockCheckbox.attributedTitle = NSAttributedString(string: lanText("允许在 Mac 锁屏时输入", "Lock Screen input"), attributes: checkboxAttrs)
        remoteUnlockCheckbox.allowsMixedState = state.daemonApproval
        remoteUnlockCheckbox.state = state.daemonApproval ? .mixed : (state.lockScreenAccess ? .on : .off)
        remoteUnlockCheckbox.isEnabled = !state.daemonBusy
        remoteUnlockCheckbox.toolTip = lang.t("footer.remoteUnlockHelp")

        launchAtLoginCheckbox.attributedTitle = NSAttributedString(string: lang.t("footer.launchAtLogin"), attributes: checkboxAttrs)
        launchAtLoginCheckbox.allowsMixedState = state.loginApproval
        launchAtLoginCheckbox.state = state.loginApproval ? .mixed : (state.launchAtLogin ? .on : .off)
        launchAtLoginCheckbox.isEnabled = !state.loginBusy

        if preferencesWindow?.isVisible == true { refreshPreferences() }
        notifyDesiredHeight()
    }

    private func makeFooterHoverControl(hoverTint: NSColor, hoverAlpha: CGFloat) -> HubActionControl {
        let btn = HubActionControl()
        btn.wantsLayer = true
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.tracksHover = true
        btn.focusRingCornerRadius = 6
        btn.layer?.cornerRadius = 6
        btn.layer?.cornerCurve = .continuous
        btn.hoverFill = (hoverTint, 0, hoverAlpha)
        return btn
    }

    private func makeFooterIconButton(symbol: String, size: CGFloat, tint: NSColor, tooltip: String, a11y: String, onClick: @escaping () -> Void) -> NSView {
        let btn = makeFooterHoverControl(hoverTint: tint, hoverAlpha: 0.12)
        let icon = HubTheme.makeSymbolView(symbol, size: size, weight: .semibold, tint: tint)
        btn.addSubview(icon)
        btn.pinSize(width: 24, height: 22)
        icon.pinCenter(in: btn)
        btn.toolTip = tooltip
        btn.customAccessibilityLabel = a11y
        btn.onClick = onClick
        return btn
    }

    private func makeFooterSpinnerBox(tooltip: String) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        let sp = NSProgressIndicator()
        sp.style = .spinning
        sp.controlSize = .small
        sp.translatesAutoresizingMaskIntoConstraints = false
        sp.startAnimation(nil)
        box.addSubview(sp)
        box.toolTip = tooltip
        box.pinSize(width: 22, height: 22)
        sp.pinCenter(in: box)
        return box
    }

    private func updateFooterUpdaterControl(state: HubState, lang: AppLanguage) {
        if lastFooterUpdaterState == state.updaterState,
           lastFooterLanguageCode == state.languageCode,
           lastFooterAppVersion == state.appVersion,
           currentFooterUpdateView != nil {
            return
        }

        if case .downloading(let version, let progress) = state.updaterState,
           case .downloading = lastFooterUpdaterState,
           let ring = currentFooterUpdateView as? CustomDrawView {
            ring.content = .progressRing(progress)
            ring.toolTip = lang.t("update.downloading", ["version": version, "pct": "\(Int(progress * 100))"])
            lastFooterUpdaterState = state.updaterState
            lastFooterLanguageCode = state.languageCode
            lastFooterAppVersion = state.appVersion
            return
        }

        currentFooterUpdateView?.removeFromSuperview()
        let next: NSView

        let updater = model.updater
        switch state.updaterState {
        case .available(let release):
            let text = lang.t("menu.updateAvailable", ["version": release.version])
            next = makeFooterIconButton(symbol: "arrow.up.circle.fill", size: 16, tint: .controlAccentColor, tooltip: text, a11y: text) {
                updater.presentAvailableUpdate(release)
            }
        case .downloading(let version, let progress):
            let ring = CustomDrawView(width: 23, height: 15, content: .progressRing(progress))
            ring.toolTip = lang.t("update.downloading", ["version": version, "pct": "\(Int(progress * 100))"])
            next = ring
        case .verifying:
            next = makeFooterSpinnerBox(tooltip: lang.t("update.verifying"))
        case .installing:
            next = makeFooterSpinnerBox(tooltip: lang.t("update.installing"))
        case .error(let message):
            let a11y = message.isEmpty ? lang.t("menu.checkUpdates") : message
            next = makeFooterIconButton(symbol: "exclamationmark.circle.fill", size: 15, tint: .systemOrange, tooltip: message, a11y: a11y) {
                updater.retryInstall()
            }
        case .idle, .checking:
            let btn = makeFooterHoverControl(hoverTint: .labelColor, hoverAlpha: 0.06)
            let suffix = Bundle.main.object(forInfoDictionaryKey: "SilkDeskPreview") as? String
            let title = "v\(state.appVersion)" + (suffix.map { " · " + $0 } ?? "")
            let versionLabel = HubTheme.makeLabel(title, size: 12, weight: .medium, monospaced: true, color: .secondaryLabelColor)
            let build = model.permissions.identity.build
            if !build.isEmpty { versionLabel.toolTip = "SilkDesk \(state.appVersion) (\(build))" }
            versionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            let stack = HubTheme.makeStack([versionLabel], orientation: .horizontal, alignment: .centerY, spacing: 5)
            if case .checking = state.updaterState {
                let sp = NSProgressIndicator()
                sp.style = .spinning
                sp.controlSize = .mini
                sp.startAnimation(nil)
                stack.addArrangedSubview(sp)
            }
            btn.addSubview(stack)
            stack.pinEdges(to: btn, horizontal: 6, vertical: 2)
            btn.hoverLabel = versionLabel
            btn.toolTip = [versionLabel.toolTip, lang.t("menu.checkUpdates")].compactMap { $0 }.joined(separator: "\n")
            btn.customAccessibilityLabel = "v\(state.appVersion), \(lang.t("menu.checkUpdates"))"
            btn.onClick = { updater.checkForUpdates(manual: true) }
            next = btn
        }

        footerUpdateBox.addSubview(next)
        NSLayoutConstraint.activate([
            next.leadingAnchor.constraint(equalTo: footerUpdateBox.leadingAnchor),
            next.trailingAnchor.constraint(equalTo: footerUpdateBox.trailingAnchor),
            next.centerYAnchor.constraint(equalTo: footerUpdateBox.centerYAnchor)
        ])
        currentFooterUpdateView = next
        lastFooterUpdaterState = state.updaterState
        lastFooterLanguageCode = state.languageCode
        lastFooterAppVersion = state.appVersion
    }

    private func removeAllPeerStackSubviews() {
        for view in peersStack.arrangedSubviews {
            peersStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func clearPeerRowsIfNeeded() {
        guard !renderedPeerIDs.isEmpty else { return }
        removeAllPeerStackSubviews()
        peerRowsByID.removeAll()
        renderedPeerIDs.removeAll()
    }

    private func syncPeerRows(state: HubState, lang: AppLanguage) {
        let newIDs = state.peers.map(\.id)

        if newIDs != renderedPeerIDs {
            for id in Array(peerRowsByID.keys) where !newIDs.contains(id) {
                peerRowsByID.removeValue(forKey: id)
            }
            removeAllPeerStackSubviews()

            for (index, peer) in state.peers.enumerated() {
                if index > 0 {
                    peersStack.addArrangedSubview(HubTheme.makeDivider(alpha: 0.45, leadingInset: 62))
                }
                let row: PeerRow
                if let existing = peerRowsByID[peer.id] {
                    row = existing
                } else {
                    let created = PeerRow(
                        peer: peer,
                        incoming: state.incomingPeerIDs.contains(peer.id),
                        isConnecting: state.connectingPeerIDs.contains(peer.id),
                        isWaking: state.wakingPeerIDs.contains(peer.id),
                        wakeFeedback: state.peerWakeFeedback[peer.id],
                        copiedURL: state.copiedPeerID == peer.id,
                        onConnect: { [weak self] targetPeer in self?.model.connect(to: targetPeer) },
                        onWake: { [weak self] targetPeer in self?.model.wake(peer: targetPeer) },
                        onCopyURL: { [weak self] targetPeer in self?.model.copyPeerURL(targetPeer) },
                        onOpenTroubleshooting: { [weak self] in
                            guard let self else { return }
                            NSWorkspace.shared.open(self.troubleshootingURL())
                        }
                    )
                    peerRowsByID[peer.id] = created
                    row = created
                }
                peersStack.addArrangedSubview(row.view)
            }
            renderedPeerIDs = newIDs
        }

        for peer in state.peers {
            peerRowsByID[peer.id]?.update(
                peer: peer,
                incoming: state.incomingPeerIDs.contains(peer.id),
                isConnecting: state.connectingPeerIDs.contains(peer.id),
                isWaking: state.wakingPeerIDs.contains(peer.id),
                wakeFeedback: state.peerWakeFeedback[peer.id],
                copiedURL: state.copiedPeerID == peer.id,
                lang: lang
            )
        }
    }

    func naturalContentHeight() -> CGFloat {
        rootView.layoutSubtreeIfNeeded()
        documentView.layoutSubtreeIfNeeded()
        let scrollContentHeight = documentView.fittingSize.height
        let footerHeight = max(44, footerBar.fittingSize.height + 1)
        return scrollContentHeight + HubTheme.titlebarHeight + footerHeight
    }

    private func notifyDesiredHeight() {
        let desired = naturalContentHeight()
        if desired > 0 {
            onDesiredHeight?(desired)
        }
    }

    private func troubleshootingURL() -> URL {
        return URL(string: "https://github.com/doulongfei/silkdesk/blob/main/docs/Guide.md")!
    }

    @objc private func toggleRemoteUnlock(_ sender: NSButton) {
        if renderedState?.daemonApproval == true {
            model.openServiceApprovals()
            render(model.makeState(), force: true)
            return
        }
        let desired = sender.state == .on
        render(model.makeState(), force: true)
        model.setLockScreenAccess(desired)
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSButton) {
        if renderedState?.loginApproval == true {
            model.openServiceApprovals()
            render(model.makeState(), force: true)
            return
        }
        let desired = sender.state == .on
        render(model.makeState(), force: true)
        model.setLaunchAtLogin(desired)
    }
}

extension HubViewController {
    private func applyAppearance() {
        let name = UserDefaults.standard.string(forKey: appearanceKey)
        let appearance: NSAppearance? = name == "light" ? NSAppearance(named: .aqua)
            : name == "dark" ? NSAppearance(named: .darkAqua) : nil
        rootView.appearance = appearance
        rootView.window?.appearance = appearance
        preferencesWindow?.appearance = appearance
    }

    func closeDetails() {
        directCard.hideQR()
        preferencesWindow?.close()
    }

    private enum PreferencesLayout {
        static let size = NSSize(width: 600, height: 390)
        static let sidebar: CGFloat = 150
        static let gap: CGFloat = 16
        static let inset: CGFloat = 18
        static let textWidth = size.width - sidebar - 3 * gap - 2 * inset
    }

    func showSessions() { lanSettings.manageSessions() }

    func showPreferences(section: Int? = nil) {
        if let section, (0...6).contains(section) { selectedSettings = section }
        if preferencesWindow == nil {
            let size = PreferencesLayout.size
            let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            let root = ThemedView(frame: NSRect(origin: .zero, size: size), translatesMask: true, style: .windowBackground)
            panel.contentView = root
            // Keep AppKit from fitting the panel to the active category's intrinsic width.
            panel.contentMinSize = size
            panel.contentMaxSize = size
            panel.setContentSize(size)
            let gap = PreferencesLayout.gap
            let inset = PreferencesLayout.inset
            let card = HubTheme.makeCard(cornerRadius: 14, hasShadow: false)
            root.addSubview(sections)
            root.addSubview(card)
            settingsScroll.translatesAutoresizingMaskIntoConstraints = false
            settingsScroll.drawsBackground = false
            settingsScroll.hasVerticalScroller = true
            settingsScroll.autohidesScrollers = true
            settingsScroll.scrollerStyle = .overlay
            card.addSubview(settingsScroll)
            settingsScroll.pinEdges(to: card, inset: 6)
            let doc = ThemedView(flipped: true)
            settingsScroll.documentView = doc
            doc.addSubview(options)
            options.pinEdges(to: doc, inset: inset - 6)
            NSLayoutConstraint.activate([
                root.widthAnchor.constraint(equalToConstant: size.width),
                root.heightAnchor.constraint(equalToConstant: size.height),
                sections.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: gap),
                sections.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
                sections.widthAnchor.constraint(equalToConstant: PreferencesLayout.sidebar),
                card.leadingAnchor.constraint(equalTo: sections.trailingAnchor, constant: gap),
                card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -gap),
                card.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
                card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
                doc.widthAnchor.constraint(equalTo: settingsScroll.contentView.widthAnchor)
            ])
            preferencesWindow = panel
            panel.center()
        }
        refreshPreferences()
        settingsScroll.documentView?.scroll(.zero)
        applyAppearance()
        preferencesWindow?.makeKeyAndOrderFront(nil)
    }

    private func refreshPreferences() {
        guard let state = renderedState else { return }
        preferencesWindow?.title = "SilkDesk · " + lanText("设置", "Settings")
        let names = [lanText("通用", "General"), lanText("网络", "Network"), lanText("访问与安全", "Security"),
                     lanText("证书", "Certificates"), lanText("隐私屏", "Privacy"), lanText("系统权限", "Permissions"),
                     lanText("关于", "About")]
        let icons = ["gearshape", "network", "lock", "doc.badge.gearshape", "eye.slash", "checkmark.shield", "info.circle"]
        for stack in [sections, options] {
            for row in stack.arrangedSubviews {
                stack.removeArrangedSubview(row)
                row.removeFromSuperview()
            }
        }
        for i in names.indices {
            let choice = ModernButton(variant: i == selectedSettings ? .primary : .secondary, compact: true,
                                      title: names[i], leadingSymbol: icons[i])
            choice.identifier = NSUserInterfaceItemIdentifier("settings.section.\(i)")
            choice.onClick = { [weak self] in
                self?.selectedSettings = i
                self?.refreshPreferences()
                self?.settingsScroll.documentView?.scroll(.zero)
            }
            choice.setContentHuggingPriority(.defaultLow, for: .horizontal)
            sections.addArrangedSubview(choice)
        }
        options.addArrangedSubview(HubTheme.makeLabel(names[selectedSettings], size: 17, weight: .semibold))
        func note(_ title: String) {
            let label = HubTheme.makeLabel(title, size: 13, color: .secondaryLabelColor, singleLine: false)
            label.cell?.usesSingleLineMode = false
            label.cell?.wraps = true
            label.lineBreakMode = .byCharWrapping
            label.preferredMaxLayoutWidth = PreferencesLayout.textWidth
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .vertical)
            label.toolTip = title
            options.addArrangedSubview(label)
        }
        func action(_ title: String, _ icon: String, enabled: Bool = true, _ block: @escaping (HubViewController) -> Void) {
            let button = ModernButton(variant: .secondary, compact: true, title: title, leadingSymbol: icon)
            button.isEnabled = enabled
            button.onClick = { [weak self] in
                guard let self else { return }
                block(self)
                self.refreshPreferences()
            }
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            options.addArrangedSubview(button)
        }
        switch selectedSettings {
        case 0:
            note(lanText("窗口外观", "Window appearance"))
            let appearance = NSSegmentedControl(labels: [lanText("跟随系统", "System"), lanText("浅色", "Light"), lanText("深色", "Dark")],
                                                trackingMode: .selectOne, target: self, action: #selector(setAppearance(_:)))
            appearance.selectedSegment = ["system", "light", "dark"].firstIndex(of: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? 0
            options.addArrangedSubview(appearance)
            let lang = NSPopUpButton(frame: .zero, pullsDown: false)
            lang.addItems(withTitles: [lanText("语言 · 跟随系统", "Language · System"), "简体中文", "繁體中文", "English", "日本語", "한국어", "Deutsch", "Français", "Español", "Português"])
            lang.selectItem(at: AppLanguage.choices.firstIndex(of: AppLanguage.shared.overrideCode ?? "") ?? 0)
            lang.target = self
            lang.action = #selector(setLanguage(_:))
            options.addArrangedSubview(lang)
            for box in [launchAtLoginCheckbox, remoteUnlockCheckbox] {
                options.addArrangedSubview(box)
            }
            action(lanText("恢复主窗口默认尺寸", "Reset main window size"), "arrow.up.left.and.arrow.down.right") {
                $0.onResetWindowSize?()
            }
        case 1:
            note(state.deviceName + " · LAN / VPN")
            action(lanText("管理网络与 HTTPS", "Networks & HTTPS"), "slider.horizontal.3", enabled: state.directEnabled) {
                $0.model.host.lanMenu?.configureGateway()
            }
            if !state.directEnabled { note(lanText("请先开启直连网络。", "Enable direct access first.")) }
            for item in state.directInterfaces where state.directEnabled {
                note(item.name + "   " + item.base(port: state.directPort))
            }
            if state.directEnabled {
                if let config = state.gatewayOptions {
                    note((config.only ? lanText("仅 HTTPS", "HTTPS only") : "HTTPS + HTTP") + " · " + String(config.port))
                    for endpoint in state.unavailableVPN {
                        note(endpoint.name + "   " + endpoint.address + " · " + endpoint.statusText)
                    }
                    for (ip, issue) in state.gatewayIssues.sorted(by: { $0.key < $1.key }) {
                        note(ip + " · " + LANNetworkCard.reason(issue))
                    }
                    action(lanText("重启并校验 HTTPS", "Restart and verify HTTPS"), "arrow.clockwise") { $0.model.host.lanMenu?.restartGateway() }
                    action(lanText("高级 · 恢复兼容模式…", "Advanced · Restore legacy access…"), "exclamationmark.triangle") { $0.model.host.lanMenu?.resumeLegacy() }
                } else if GatewayViewModel.usingGateway {
                    note(lanText("无法读取自动 HTTPS 配置，已阻止回退到 HTTP。请重新配置或手动恢复。", "Cannot read automatic HTTPS settings. HTTP fallback is blocked. Reconfigure or explicitly restore legacy access."))
                    action(lanText("恢复兼容模式…", "Restore legacy access…"), "exclamationmark.triangle") { $0.model.host.lanMenu?.resumeLegacy() }
                } else {
                    note(lanText("兼容模式 · HTTP 端口 ", "Legacy access · HTTP port ") + String(state.directPort))
                    if LANHTTPS.saved != nil {
                        action(lanText("关闭手动 HTTPS…", "Disable manual HTTPS…"), "exclamationmark.triangle") { $0.model.host.lanMenu?.disable() }
                    }
                }
            }
        case 2:
            let idle = state.idle.minutes == 0 ? lanText("关闭", "Off") : String(state.idle.minutes) + lanText(" 分钟", " min")
            note(lanText("空闲锁定 · ", "Idle lock · ") + idle + lanText("　访客重连 · ", "   Guest reconnect · ") + String(state.idle.grace) + " s")
            action(lanText("固定码", "Fixed code"), "key") { $0.lanSettings.editCode() }
            action(lanText("临时授权码", "Temporary code"), "number") { $0.lanSettings.editTemporary() }
            action(lanText("空闲锁定", "Idle lock"), "timer") { $0.lanSettings.editIdle() }
            action(lanText("会话管理", "Sessions"), "desktopcomputer") { $0.lanSettings.manageSessions() }
        case 3:
            if let config = state.gatewayOptions {
                note("SHA-256 · " + LANHTTPSMenu.fingerprint(config))
                note(lanText("到期时间（UTC）  ", "Expires (UTC)  ") + (model.host.lanMenu?.coordinator.status?.expires ?? "—"))
                action(lanText("校验、导出与恢复…", "Verify, export & recover…"), "doc.badge.gearshape") { $0.model.host.lanMenu?.showCertificate() }
            } else if GatewayViewModel.usingGateway {
                note(lanText("自动 HTTPS 配置异常。请先在网络设置中恢复。", "Automatic HTTPS needs attention in Network settings."))
                action(lanText("网络设置", "Network settings"), "network") { $0.showPreferences(section: 1) }
            } else {
                if !state.directEnabled { note(lanText("请先开启直连网络。", "Enable direct access first.")) }
                if state.manualPort != nil {
                    action(lanText("导出公有证书", "Export public certificate"), "square.and.arrow.up") { $0.model.host.lanMenu?.showCertificate() }
                } else {
                    action(lanText("配置自动 HTTPS", "Configure automatic HTTPS"), "network", enabled: state.directEnabled) { $0.model.host.lanMenu?.configureGateway() }
                }
                note(lanText("高级 · 手动 HTTPS", "Advanced · Manual HTTPS"))
                action(lanText("生成局域网证书…", "Create LAN certificate…"), "doc.badge.plus", enabled: state.directEnabled) { $0.model.host.lanMenu?.create() }
                action(lanText("导入 PKCS#12…", "Import PKCS#12…"), "square.and.arrow.down", enabled: state.directEnabled) { $0.model.host.lanMenu?.importIdentity() }
            }
        case 4:
            note(model.host.media.privacy.statusTitle)
            let prefs = state.privacyPreferences
            for (title, flag) in [(lanText("允许远程遮挡", "Allow remote cover"), prefs.allowed),
                                  (lanText("连接时自动开启", "Automatic cover"), prefs.allowed && prefs.automatic),
                                  (lanText("锁定后保留遮罩", "Keep cover on viewer lock"), prefs.allowed && prefs.holdWhileLocked),
                                  (lanText("受保护会话结束时锁定 Mac", "Lock Mac after protected sessions"), prefs.allowed && prefs.lockOnEnd)] {
                note(title + " · " + (flag ? lanText("开", "On") : lanText("关", "Off")))
            }
            action(lanText("编辑策略与遮罩图片…", "Edit policy & cover image…"), "eye.slash") { controller in
                PrivacySettings(controller.model.host.media.privacy).present()
                controller.model.refreshLocal()
                controller.render(controller.model.makeState(), force: true)
            }
            note(lanText("本机按 Control + Option + Shift + P 可断开远程连接并锁屏。",
                         "Press Control + Option + Shift + P on the Mac to disconnect and lock."))
        case 5:
            let ready = lanText("已授权", "Allowed"), missing = lanText("需核对", "Check")
            note(lanText("屏幕录制", "Screen Recording") + " · " + (state.screenRecording ? ready : missing))
            note(lanText("辅助功能", "Accessibility") + " · " + (state.accessibility ? ready : missing))
            let off = lanText("已关闭", "Off")
            let pending = lanText("待批准", "Pending")
            note(lanText("开机自启", "Open at login") + " · " + (state.loginApproval ? pending : (state.launchAtLogin ? ready : off)))
            note(lanText("锁屏输入", "Lock Screen input") + " · " + (state.daemonApproval ? pending : (state.lockScreenAccess ? ready : off)))
            action(lanText("重新检查", "Check again"), "arrow.clockwise") { $0.model.recheckPermissions() }
            action(lanText("系统登录项与后台服务", "Login items & background services"), "gearshape") { $0.model.openServiceApprovals() }
        default:
            note("SilkDesk  v" + state.appVersion)
            action(AppLanguage.shared.t("menu.checkUpdates"), "arrow.down.circle") { $0.model.updater.checkForUpdates(manual: true) }
            action(lanText("项目官网", "Website"), "globe") { _ in
                if let url = URL(string: "https://silkdesk.doufei.eu.org/") { NSWorkspace.shared.open(url) }
            }
        }
    }

    @objc private func setLanguage(_ sender: NSPopUpButton) {
        guard AppLanguage.choices.indices.contains(sender.indexOfSelectedItem) else { return }
        let value = AppLanguage.choices[sender.indexOfSelectedItem]
        UserDefaults.standard.set(value, forKey: AppLanguage.key)
        AppLanguage.shared.overrideCode = value.isEmpty ? nil : value
    }

    @objc private func setAppearance(_ sender: NSSegmentedControl) {
        let choices = ["system", "light", "dark"]
        guard choices.indices.contains(sender.selectedSegment) else { return }
        UserDefaults.standard.set(choices[sender.selectedSegment], forKey: appearanceKey)
        applyAppearance()
    }
}
