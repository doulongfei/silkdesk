import AppKit
import CoreImage.CIFilterBuiltins
import QuartzCore

// MARK: - QR Code Generator

enum QRCodeImage {
    private static let context = CIContext()

    static func make(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = string.data(using: .utf8)!
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        let n = Int(extent.width)
        guard n >= 21, n == Int(extent.height) else { return nil }

        // Render 1-pixel-per-module bitmap (top-down RGBA8) to read module matrix.
        var pixels = [UInt8](repeating: 255, count: n * n * 4)
        context.render(
            output,
            toBitmap: &pixels,
            rowBytes: n * 4,
            bounds: extent,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        // Crop CoreImage's outer quiet zone to the active QR module bounds.
        var minX = n, maxX = -1, minY = n, maxY = -1
        for y in 0..<n {
            for x in 0..<n where pixels[(y * n + x) * 4] < 128 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        let q = maxX - minX + 1
        guard q >= 21, q == (maxY - minY + 1) else { return nil }

        let canvasSize: CGFloat = 352 // 4x of 88pt
        let m = canvasSize / CGFloat(q)
        guard let cgCtx = CGContext(
            data: nil,
            width: Int(canvasSize),
            height: Int(canvasSize),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        cgCtx.setAllowsAntialiasing(true)
        cgCtx.setShouldAntialias(true)
        let fg = CGColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 1.0)
        cgCtx.setFillColor(fg)
        cgCtx.setStrokeColor(fg)

        // CIContext.render writes top-down (y=0 is top row).
        // After cropping to [minX...maxX, minY...maxY], the three 7x7 finder patterns
        // sit at top-left (0,0), top-right (q-7,0), and bottom-left (0,q-7).
        func isFinder(_ x: Int, _ y: Int) -> Bool {
            (x < 7 && y < 7) || (x >= q - 7 && y < 7) || (x < 7 && y >= q - 7)
        }

        // Draw non-finder modules cleanly (CGContext is bottom-up, so flip Y).
        let overlap: CGFloat = 0.25
        for y in 0..<q {
            for x in 0..<q {
                if isFinder(x, y) { continue }
                let sx = minX + x
                let sy = minY + y
                if pixels[(sy * n + sx) * 4] < 128 {
                    let rect = CGRect(
                        x: CGFloat(x) * m - overlap * 0.5,
                        y: CGFloat(q - 1 - y) * m - overlap * 0.5,
                        width: m + overlap,
                        height: m + overlap
                    )
                    cgCtx.fill(rect)
                }
            }
        }

        // Draw the three 7x7 finder patterns with only the outer-facing corner rounded.
        enum OuterCorner { case topLeft, topRight, bottomLeft }
        func oneCornerPath(_ r: CGRect, corner: OuterCorner, radius: CGFloat) -> CGPath {
            let p = CGMutablePath()
            let tl: CGFloat = corner == .topLeft ? radius : 0
            let tr: CGFloat = corner == .topRight ? radius : 0
            let bl: CGFloat = corner == .bottomLeft ? radius : 0
            p.move(to: CGPoint(x: r.minX + tl, y: r.maxY))
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: tr)
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: 0)
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: bl)
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: tl)
            p.closeSubpath()
            return p
        }

        let finders: [(Int, Int, OuterCorner)] = [
            (0, 0, .topLeft),
            (q - 7, 0, .topRight),
            (0, q - 7, .bottomLeft),
        ]
        cgCtx.setLineJoin(.miter)
        for (fx, fy, corner) in finders {
            let bx = CGFloat(fx) * m
            let by = CGFloat(q - fy - 7) * m
            let ringRect = CGRect(x: bx + 0.5 * m, y: by + 0.5 * m, width: 6 * m, height: 6 * m)
            cgCtx.setLineWidth(m)
            cgCtx.addPath(oneCornerPath(ringRect, corner: corner, radius: 2.0 * m))
            cgCtx.strokePath()

            let coreRect = CGRect(x: bx + 2 * m, y: by + 2 * m, width: 3 * m, height: 3 * m)
            cgCtx.addPath(oneCornerPath(coreRect, corner: corner, radius: 1.0 * m))
            cgCtx.fillPath()
        }

        guard let cg = cgCtx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: canvasSize, height: canvasSize))
    }

    @MainActor
    static func makeCrispView(image: NSImage? = nil) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.layer?.magnificationFilter = .linear
        view.layer?.minificationFilter = .trilinear
        view.layer?.contentsGravity = .resizeAspect
        setCrispImage(image, on: view)
        return view
    }

    @MainActor
    static func setCrispImage(_ image: NSImage?, on view: NSView) {
        view.layer?.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

@MainActor
private struct QRCodeBadge {
    static let badgeSize: CGFloat = 88

    let view = ThemedView()
    private let qrView = QRCodeImage.makeCrispView()
    private var currentURL: String?

    init() {
        view.pinSize(width: Self.badgeSize, height: Self.badgeSize)
        view.layer?.cornerRadius = 8
        view.layer?.cornerCurve = .continuous
        view.addSubview(qrView)
        qrView.pinCenter(in: view)
        let qrWidth = qrView.widthAnchor.constraint(equalToConstant: Self.badgeSize)
        let qrHeight = qrView.heightAnchor.constraint(equalToConstant: Self.badgeSize)
        NSLayoutConstraint.activate([qrWidth, qrHeight])
        view.onAppearance = { container, dark in
            container.layer?.backgroundColor = dark ? NSColor.white.cgColor : nil
            let size: CGFloat = dark ? (Self.badgeSize - 8) : Self.badgeSize
            qrWidth.constant = size
            qrHeight.constant = size
        }
    }

    mutating func update(url: String?) {
        if let url {
            if url != currentURL {
                currentURL = url
                let image = QRCodeImage.make(from: url)
                QRCodeImage.setCrispImage(image, on: qrView)
                view.isHidden = (image == nil)
            }
        } else {
            currentURL = nil
            QRCodeImage.setCrispImage(nil, on: qrView)
            view.isHidden = true
        }
    }
}

@MainActor
private func configureShareCopyButton(_ button: ModernButton, copied: Bool, lang: AppLanguage) {
    button.variant = copied ? .success : .primary
    button.setStableWidth(
        forTitles: [lang.t("share.copyLink"), lang.t("share.copied")],
        leadingSymbols: ["link", "checkmark"]
    )
    button.configure(
        title: copied ? lang.t("share.copied") : lang.t("share.copyLink"),
        leadingSymbol: copied ? "checkmark" : "link"
    )
}

@MainActor
func configureAICopyButton(_ button: ModernButton, copied: Bool, lang: AppLanguage) {
    button.variant = copied ? .success : .secondary
    button.configure(
        title: copied ? lang.t("ai.copied") : lang.t("ai.copy"),
        leadingSymbol: copied ? "checkmark" : "doc.on.doc"
    )
}

// MARK: - Port Editor Popover

final class PortEditorViewController: NSViewController {
    private let initialPort: UInt16
    private let onApplyPort: (UInt16, @escaping @MainActor (String?) -> Void) -> Void
    private let onDismiss: () -> Void

    private let titleLabel = HubTheme.makeLabel("", size: 12.5, weight: .semibold)
    private let textField = NSTextField()
    private let applyButton = ModernButton(variant: .primary, compact: true)
    private let footnoteLabel = HubTheme.makeLabel("", size: 11, color: .secondaryLabelColor, singleLine: false)
    private var isApplying = false
    private var applyGen: UInt64 = 0

    init(
        initialPort: UInt16,
        onApplyPort: @escaping (UInt16, @escaping @MainActor (String?) -> Void) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.initialPort = initialPort
        self.onApplyPort = onApplyPort
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required convenience init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let lang = AppLanguage.shared
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = lang.t("direct.portTitle")

        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.bezelStyle = .roundedBezel
        textField.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textField.placeholderString = "7444"
        textField.stringValue = String(initialPort)
        textField.target = self
        textField.action = #selector(submitDraftAction(_:))
        (textField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        textField.pinSize(width: 96)

        applyButton.configure(title: lang.t("direct.portApply"))
        applyButton.onClick = { [weak self] in self?.submitDraft() }

        let inputRow = HubTheme.makeStack([textField, applyButton], orientation: .horizontal, alignment: .centerY, spacing: 8)
        footnoteLabel.stringValue = lang.t("direct.portHint")
        footnoteLabel.preferredMaxLayoutWidth = 196

        let stack = HubTheme.makeStack([titleLabel, inputRow, footnoteLabel], orientation: .vertical, alignment: .leading, spacing: 10)
        container.addSubview(stack)
        container.pinSize(width: 224)
        stack.pinEdges(to: container, inset: 14)

        self.view = container
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        applyGen &+= 1
    }

    func setError(_ message: String?) {
        if let message {
            footnoteLabel.stringValue = message
            footnoteLabel.textColor = .systemOrange
        } else {
            footnoteLabel.stringValue = AppLanguage.shared.t("direct.portHint")
            footnoteLabel.textColor = .secondaryLabelColor
        }
    }

    @objc private func submitDraftAction(_ sender: Any?) {
        submitDraft()
    }

    private func submitDraft() {
        guard !isApplying else { return }
        let lang = AppLanguage.shared
        let trimmed = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let num = Int(trimmed), (1024...65535).contains(num),
              num != Int(TSAccess.localPort), num != TSAccess.remotePort else {
            setError(lang.t("direct.portInvalid"))
            return
        }
        isApplying = true
        applyButton.isEnabled = false
        applyGen &+= 1
        let gen = applyGen
        onApplyPort(UInt16(num)) { [weak self] err in
            guard let self else { return }
            self.isApplying = false
            self.applyButton.isEnabled = true
            guard self.applyGen == gen, self.isViewLoaded, self.view.window != nil else { return }
            if let err {
                self.setError(err)
            } else {
                self.setError(nil)
                self.onDismiss()
            }
        }
    }
}

// MARK: - Tailscale Share Card

@MainActor
final class TailscaleShareCard {
    let view = NSView()
    var onCopyLink: (() -> Void)? {
        get { copyButton.onClick }
        set { copyButton.onClick = newValue }
    }
    var onCopyErrorForAI: (() -> Void)? {
        get { aiCopyButton.onClick }
        set { aiCopyButton.onClick = newValue }
    }

    private let deviceNameLabel = HubTheme.wrappingLabel(size: 15, weight: .semibold)
    private let subtitleLabel = HubTheme.makeLabel("", size: 12.5, color: .secondaryLabelColor)
    private let consoleButton = ModernButton(variant: .secondary, compact: true, title: AppLanguage.shared.t("tailscale.openConsole"))
    private let aiCopyButton = ModernButton(variant: .secondary, compact: true, title: AppLanguage.shared.t("ai.copy"))
    private let copyButton = ModernButton(variant: .primary, compact: false)
    private var qrBadge = QRCodeBadge()

    init() {
        let iconBadge = IconBadge(
            size: 40,
            cornerRadius: 11,
            symbol: HostController.localDeviceType == "desktop" ? "desktopcomputer" : "laptopcomputer",
            symbolSize: 18,
            symbolWeight: .medium,
            tone: .accent
        )
        view.translatesAutoresizingMaskIntoConstraints = false
        deviceNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = HubTheme.makeStack([deviceNameLabel, subtitleLabel], orientation: .vertical, alignment: .leading, spacing: 2)
        let headerRow = HubTheme.makeStack([iconBadge.view, titleStack], orientation: .horizontal, alignment: .centerY, spacing: 12)

        consoleButton.onClick = {
            if let url = URL(string: "https://login.tailscale.com/admin/dns") {
                NSWorkspace.shared.open(url)
            }
        }
        aiCopyButton.isHidden = true

        let leftStack = HubTheme.makeStack([headerRow, consoleButton, aiCopyButton, copyButton], orientation: .vertical, alignment: .leading, spacing: 12)
        let spacer = HubTheme.makeSpacer(minWidth: 8, priority: .init(1))
        let mainRow = HubTheme.makeStack([leftStack, spacer, qrBadge.view], orientation: .horizontal, alignment: .centerY, spacing: 14)
        view.addSubview(mainRow)
        mainRow.pinEdges(to: view)
    }

    func update(state: HubState, lang: AppLanguage) {
        let httpsRequired = state.networkError?.contains("login.tailscale.com/admin/dns") == true
        let showAI = state.networkError.map { !AITroubleshoot.isSimpleTailscalePrerequisite($0) } ?? false

        deviceNameLabel.toolTip = state.deviceName
        deviceNameLabel.stringValue = state.deviceName
        if let error = state.networkError {
            let tunRequired = error == TSAccess.AccessError.tunRequired.errorDescription
            subtitleLabel.stringValue = httpsRequired
                ? lang.t("tailscale.httpsRequired")
                : (tunRequired ? lang.t("tailscale.tunRequired") : (showAI ? lang.t("ai.tailscaleFailed") : error))
            subtitleLabel.textColor = .systemOrange
        } else if state.remoteURL != nil {
            subtitleLabel.stringValue = lang.t("share.scanOrCopy")
            subtitleLabel.textColor = .secondaryLabelColor
        } else {
            subtitleLabel.stringValue = lang.t("share.connecting")
            subtitleLabel.textColor = .secondaryLabelColor
        }

        consoleButton.isHidden = !httpsRequired
        if httpsRequired {
            consoleButton.configure(title: lang.t("tailscale.openConsole"), leadingSymbol: "arrow.up.right")
        }

        aiCopyButton.isHidden = !showAI
        if showAI {
            configureAICopyButton(aiCopyButton, copied: state.aiCopiedTarget == .tailscale, lang: lang)
        }

        let hasURL = state.remoteURL != nil
        copyButton.isHidden = !hasURL
        if hasURL {
            configureShareCopyButton(copyButton, copied: state.copied, lang: lang)
        }
        qrBadge.update(url: state.remoteURL)
    }
}

// MARK: - Direct Share Card

@MainActor
final class DirectShareCard: NSObject {
    let view = NSView()
    var onToggleEnabled: ((Bool) -> Void)?
    var onCopyLink: ((DirectNetworkInterface, UInt16) -> Bool)?
    var onManage: (() -> Void)?
    var vpnPolicy: ((String) -> String?)?
    var onCode: (() -> Void)?
    var onTemporary: (() -> Void)?
    var onSessions: (() -> Void)?
    var onIdle: (() -> Void)?
    var onRenew: ((String) -> Void)?
    var onSetPort: ((UInt16, @escaping @MainActor (String?) -> Void) -> Void)?
    var onCopyErrorForAI: (() -> Void)? {
        get { aiCopyButton.onClick }
        set { aiCopyButton.onClick = newValue }
    }

    private let iconBadge = IconBadge(
        size: 40,
        cornerRadius: 11,
        symbol: "macmini",
        symbolSize: 18,
        symbolWeight: .medium,
        tone: .accent
    )
    private let titleLabel = HubTheme.wrappingLabel(size: 15, weight: .semibold)
    let portPill = HubActionControl()
    private let portLabel = HubTheme.makeLabel("", size: 11, weight: .medium, monospaced: true, color: .secondaryLabelColor)
    private let subtitleLabel = HubTheme.makeLabel("", size: 12.5, color: .secondaryLabelColor)
    private let enableSwitch = NSSwitch()

    private let expandedStack = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 11)
    private let noInterfaceLabel = HubTheme.makeLabel("", size: 12, color: .secondaryLabelColor)
    private let networks = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 10)
    private let qrDetail = HubTheme.makeStack(orientation: .horizontal, alignment: .centerY, spacing: 14)
    private let qrAddress = HubTheme.makeLabel("", size: 12, weight: .medium, monospaced: true)
    private let qrHint = HubTheme.makeLabel("", size: 11, color: .secondaryLabelColor)
    let issues = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 8)
    private let manage = ModernButton(variant: .secondary, compact: true)
    private(set) var expandedOrigin: String?
    private var lastState: HubState?
    private var rowKeys: [String] = []
    private let codeButton = ModernButton(variant: .secondary, compact: true, fillsWidth: true)
    private let temporaryButton = ModernButton(variant: .secondary, compact: true, fillsWidth: true)
    private let sessionsButton = ModernButton(variant: .secondary, compact: true, fillsWidth: true)
    private let idleButton = ModernButton(variant: .secondary, compact: true, fillsWidth: true)
    private let timerButton = ModernButton(variant: .secondary, compact: true)
    private var expiry: Date?
    private var countdown: Timer?
    deinit { countdown?.invalidate() }

    private func tick() {
        guard let expiry else { return }
        let left = max(0, Int(ceil(expiry.timeIntervalSinceNow)))
        timerButton.configure(title: String(format: "%02d:%02d", left / 60, left % 60), leadingSymbol: "arrow.clockwise")
        if left == 0 {
            countdown?.invalidate()
            countdown = nil
            if view.window?.isVisible == true, let origin = expandedOrigin { onRenew?(origin) }
        }
    }

    private let aiCopyButton = ModernButton(variant: .secondary, compact: true, title: AppLanguage.shared.t("ai.copy"))
    private let aiRow = HubTheme.makeStack(orientation: .horizontal, alignment: .centerY, spacing: 8)
    private var qrBadge = QRCodeBadge()

    private var currentPort: UInt16 = DirectNetworkConfig.defaultPort
    private var portPopover: NSPopover?

    override init() {
        super.init()
        view.translatesAutoresizingMaskIntoConstraints = false

        portPill.wantsLayer = true
        portPill.translatesAutoresizingMaskIntoConstraints = false
        portPill.isPill = true
        portPill.tracksHover = true
        portPill.customAccessibilityLabel = AppLanguage.shared.t("direct.portTitle")
        portLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        portPill.addSubview(portLabel)
        portLabel.pinEdges(to: portPill, horizontal: 7, vertical: 2)
        portPill.hoverLabel = portLabel
        portPill.hoverFill = (.labelColor, 0.06, 0.11)
        portPill.onClick = { [weak self] in self?.togglePortPopover() }

        titleLabel.identifier = NSUserInterfaceItemIdentifier("direct.device")
        subtitleLabel.identifier = NSUserInterfaceItemIdentifier("direct.protocol")
        subtitleLabel.setContentCompressionResistancePriority(.init(999), for: .horizontal)
        let protocolRow = HubTheme.makeStack([subtitleLabel, portPill, HubTheme.makeSpacer(priority: .init(1))],
                                             orientation: .horizontal, alignment: .centerY, spacing: 6)
        let headerTextStack = HubTheme.makeStack([titleLabel, protocolRow], orientation: .vertical, alignment: .width, spacing: 3)
        headerTextStack.setContentHuggingPriority(.init(1), for: .horizontal)
        enableSwitch.controlSize = .small
        enableSwitch.translatesAutoresizingMaskIntoConstraints = false
        enableSwitch.target = self
        enableSwitch.action = #selector(switchToggled(_:))

        manage.onClick = { [weak self] in self?.onManage?() }
        let topRow = HubTheme.makeStack([iconBadge.view, headerTextStack, manage, enableSwitch],
                                        orientation: .horizontal, alignment: .centerY, spacing: 10)
        enableSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
        codeButton.onClick = { [weak self] in self?.onCode?() }
        temporaryButton.onClick = { [weak self] in self?.onTemporary?() }
        sessionsButton.onClick = { [weak self] in self?.onSessions?() }
        idleButton.onClick = { [weak self] in self?.onIdle?() }
        timerButton.onClick = { [weak self] in if let origin = self?.expandedOrigin { self?.onRenew?(origin) } }
        qrAddress.setContentCompressionResistancePriority(.init(999), for: .horizontal)
        let qrText = HubTheme.makeStack([qrAddress, qrHint, timerButton], orientation: .vertical, alignment: .leading, spacing: 6)
        qrDetail.addArrangedSubview(qrBadge.view)
        qrDetail.addArrangedSubview(qrText)
        qrDetail.isHidden = true
        func actionPair(_ first: ModernButton, _ second: ModernButton) -> NSStackView {
            let pair = HubTheme.makeStack([first, second], orientation: .horizontal, alignment: .centerY, spacing: 10)
            pair.distribution = .fillEqually
            return pair
        }
        expandedStack.addArrangedSubview(HubTheme.makeDivider())
        expandedStack.addArrangedSubview(noInterfaceLabel)
        expandedStack.addArrangedSubview(networks)
        expandedStack.addArrangedSubview(issues)
        expandedStack.addArrangedSubview(qrDetail)
        expandedStack.addArrangedSubview(HubTheme.makeDivider())
        expandedStack.addArrangedSubview(actionPair(temporaryButton, sessionsButton))
        expandedStack.addArrangedSubview(actionPair(codeButton, idleButton))
        aiRow.addArrangedSubview(aiCopyButton)
        aiRow.addArrangedSubview(HubTheme.makeSpacer(priority: .init(1)))
        aiRow.isHidden = true

        let rootStack = HubTheme.makeStack([topRow, aiRow, expandedStack], orientation: .vertical, alignment: .width, spacing: 12)
        view.addSubview(rootStack)
        rootStack.pinEdges(to: view)
    }

    func update(state: HubState, lang: AppLanguage) {
        lastState = state
        titleLabel.stringValue = state.deviceName.isEmpty ? "Mac" : state.deviceName
        titleLabel.toolTip = state.deviceName
        enableSwitch.setAccessibilityLabel(lanText("直连网络", "Direct network"))
        timerButton.toolTip = lanText("刷新一次性二维码", "Refresh single-use QR code")
        manage.configure(title: lanText("管理网络", "Networks"), leadingSymbol: "slider.horizontal.3")
        manage.isEnabled = state.directEnabled
        currentPort = state.directPort
        let https = state.directInterfaces.first?.httpsPort
        portPill.isHidden = !GatewayOptions.httpEnabled
        portLabel.stringValue = (https == nil ? "" : "HTTP ") + ":\(state.directPort)"
        portPill.customAccessibilityLabel = "\(lang.t("direct.portTitle")) :\(state.directPort)"
        portPill.toolTip = lang.t("direct.portTooltip")
        iconBadge.configure(symbol: "macmini", tone: state.directEnabled ? .accent : .muted)

        if state.directError != nil {
            subtitleLabel.stringValue = lang.t("ai.directFailed")
            subtitleLabel.textColor = .systemOrange
            aiRow.isHidden = false
            configureAICopyButton(aiCopyButton, copied: state.aiCopiedTarget == .direct, lang: lang)
        } else {
            aiRow.isHidden = true
            if state.directEnabled {
                subtitleLabel.stringValue = https.map { "HTTPS · :\($0)" } ?? lang.t("direct.active")
                subtitleLabel.textColor = .secondaryLabelColor
            } else {
                subtitleLabel.stringValue = lang.t("direct.inactive")
                subtitleLabel.textColor = .secondaryLabelColor
            }
        }

        subtitleLabel.toolTip = subtitleLabel.stringValue
        enableSwitch.state = state.directEnabled ? .on : .off
        expandedStack.isHidden = !state.directEnabled

        updateRows(state)
        guard state.directEnabled else { return }
        temporaryButton.configure(title: lanText("临时授权码", "Temporary code"), leadingSymbol: "number", trailingSymbol: "chevron.right")
        sessionsButton.configure(title: lanText("会话管理", "Sessions") + " · " + String(state.loginCount), leadingSymbol: "desktopcomputer", trailingSymbol: "chevron.right")
        let method = state.directToken.hasPrefix(DirectNetworkConfig.disabledPrefix) ? lanText("停用", "Off") :
            state.directToken.hasPrefix("tr-argon2id-") ? lanText("已设置", "Set") : lanText("兼容码", "Legacy")
        codeButton.configure(title: lanText("固定码", "Fixed") + " · " + method, leadingSymbol: "key", trailingSymbol: "chevron.right")
        let idle = state.idle.minutes == 0 ? lanText("关闭", "Off") : String(state.idle.minutes) + lanText(" 分钟", " min")
        idleButton.configure(title: lanText("空闲锁定", "Idle lock") + " · " + idle, leadingSymbol: "timer", trailingSymbol: "chevron.right")
    }

    private func action(_ symbol: String, _ label: String, _ ip: String) -> ModernButton {
        let button = ModernButton(variant: .icon, compact: true, minWidth: 32, leadingSymbol: symbol)
        button.customAccessibilityLabel = label + " · " + ip
        button.toolTip = label
        return button
    }

    private func copied(_ button: ModernButton?, symbol: String) {
        guard let button else { return }
        button.configure(title: "", leadingSymbol: "checkmark")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak button] in
            button?.configure(title: "", leadingSymbol: symbol)
        }
    }

    private func addressRow(_ item: DirectNetworkInterface, state: HubState, names: [String: String]) -> NSView {
        let port = state.directPort
        let origin = item.base(port: port)
        let tunnel = VPNPolicy.tunnelName(item.name)
        let label = tunnel ? "VPN" : (names[item.name] ?? lanText("局域网", "LAN"))
        let name = HubTheme.makeLabel(label, size: 13, weight: .semibold)
        let bsd = HubTheme.makeLabel(item.name, size: 11, color: .secondaryLabelColor)
        let status = item.httpsPort == nil ? "HTTP" : (tunnel ? (vpnPolicy?(item.address) ?? "HTTPS") : lanText("正常", "Ready"))
        name.toolTip = label
        let badge = HubTheme.makeLabel(status, size: 11, color: .secondaryLabelColor)
        for field in [bsd, badge] { field.setContentCompressionResistancePriority(.init(999), for: .horizontal) }
        let dot = HubTheme.makeDot(size: 6, color: item.httpsPort == nil ? .systemOrange : .systemGreen)
        let title = HubTheme.makeStack([name, bsd, dot, badge, HubTheme.makeSpacer(priority: .init(1))],
                                       orientation: .horizontal, alignment: .centerY, spacing: 7)
        let url = HubTheme.makeLabel(origin, size: 12, monospaced: true, color: .secondaryLabelColor)
        url.identifier = NSUserInterfaceItemIdentifier("address." + item.address)
        url.setContentCompressionResistancePriority(.required, for: .horizontal)
        url.isSelectable = true
        url.toolTip = origin
        let info = HubTheme.makeStack([title, url], orientation: .vertical, alignment: .width, spacing: 3)
        info.setContentHuggingPriority(.init(1), for: .horizontal)
        let copy = action("doc.on.doc", lanText("复制地址", "Copy address"), item.address)
        let qr = action("qrcode", lanText("显示或收起二维码", "Show or hide QR code"), item.address)
        qr.identifier = NSUserInterfaceItemIdentifier("qr." + item.address)
        let link = action("link", item.httpsPort == nil ? AppLanguage.shared.t("share.copyLink") :
                          lanText("复制一次性邀请链接", "Copy single-use invite"), item.address)
        copy.onClick = { [weak self, weak copy] in
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(origin, forType: .string) { self?.copied(copy, symbol: "doc.on.doc") }
        }
        link.isEnabled = !state.directToken.isEmpty && (item.httpsPort == nil || item.invitation != nil)
        qr.isEnabled = link.isEnabled
        link.onClick = { [weak self, weak link] in
            if self?.onCopyLink?(item, port) == true { self?.copied(link, symbol: "link") }
            else { NSSound.beep() }
        }
        qr.onClick = { [weak self] in
            guard let self, let current = self.lastState else { return }
            self.expandedOrigin = self.expandedOrigin == origin ? nil : origin
            self.updateQR(current)
            self.onResize?()
        }
        let icon = HubTheme.makeSymbolView(tunnel ? "lock.shield" : (label.lowercased().contains("wi-fi") ? "wifi" : "network"),
                                           size: 16, tint: .systemBlue)
        icon.pinSize(width: 18, height: 18)
        return HubTheme.makeStack([icon, info, copy, qr, link],
                                  orientation: .horizontal, alignment: .centerY, spacing: 7)
    }

    var onResize: (() -> Void)?
    var visibleAddressCount: Int { rowKeys.count }

    private func updateRows(_ state: HubState) {
        let items = state.directEnabled ? state.directInterfaces : []
        noInterfaceLabel.stringValue = AppLanguage.shared.t("direct.noInterface")
        noInterfaceLabel.isHidden = !items.isEmpty || !issues.isHidden
        networks.isHidden = items.isEmpty
        let keys = items.map { item in
            [state.languageCode, item.name, item.base(port: state.directPort), String(item.invitation != nil),
             String(state.directToken.isEmpty), vpnPolicy?(item.address) ?? ""].joined(separator: "|")
        }
        if keys != rowKeys {
            rowKeys = keys
            for row in networks.arrangedSubviews {
                networks.removeArrangedSubview(row)
                row.removeFromSuperview()
            }
            let names = LANNames.names()
            for (index, item) in items.enumerated() {
                if index > 0 { networks.addArrangedSubview(HubTheme.makeDivider()) }
                networks.addArrangedSubview(addressRow(item, state: state, names: names))
            }
        }
        updateQR(state)
    }

    func hideQR() {
        expandedOrigin = nil
        countdown?.invalidate()
        countdown = nil
        expiry = nil
        qrBadge.update(url: nil)
        qrDetail.isHidden = true
    }

    private func updateQR(_ state: HubState) {
        countdown?.invalidate()
        countdown = nil
        guard state.directEnabled, !state.directToken.isEmpty, let origin = expandedOrigin,
              let item = state.directInterfaces.first(where: { $0.base(port: state.directPort) == origin }),
              item.httpsPort == nil || item.invitation != nil else { hideQR(); return }
        expiry = item.invitation.flatMap { GatewayViewModel.sessions?.invitationExpiry($0) }
        if item.httpsPort != nil && expiry == nil { hideQR(); return }
        qrAddress.stringValue = origin
        qrHint.stringValue = expiry == nil ? lanText("扫码连接，请勿分享截图", "Scan to connect. Keep this code private.") :
            lanText("一次性邀请 · 最长 120 秒", "Single use · Up to 120 seconds")
        qrBadge.update(url: item.share(port: state.directPort, token: state.directToken, qr: true))
        qrDetail.isHidden = false
        timerButton.isHidden = expiry == nil
        guard expiry != nil else { return }
        countdown = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.view.window?.isVisible == true else { timer.invalidate(); return }
                self.tick()
            }
        }
        tick()
    }

    @objc private func switchToggled(_ sender: NSSwitch) {
        onToggleEnabled?(sender.state == .on)
    }

    func togglePortPopover() {
        if let popover = portPopover, popover.isShown {
            popover.close()
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = PortEditorViewController(
            initialPort: currentPort,
            onApplyPort: { [weak self] port, done in
                guard let self, let handler = self.onSetPort else { done(nil); return }
                handler(port, done)
            },
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.show(relativeTo: portPill.bounds, of: portPill, preferredEdge: .maxY)
        portPopover = popover
    }

    func closePortPopover() {
        portPopover?.close()
    }
}
