import AppKit

@MainActor
extension HubViewController {
    private func permissionMessage(_ title: String, _ body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        NonModalAlert.present(alert, tag: "permission-message")
    }

    private func mayMaintainPermissions() -> Bool {
        guard model.permissionMaintenanceAllowed else {
            permissionMessage(lanText("请先在本机结束远程会话", "Finish the remote session first"),
                lanText("远程连接、隐私保护或更新仍在进行。请等操作结束后重试。",
                        "Wait until connections, protection and updates have finished."))
            return false
        }
        return true
    }

    func showPermissionRepair() {
        guard let window = view.window else { return }
        model.recheckPermissions()
        let history = model.permissions
        let missing = history.status.missing
        guard !missing.isEmpty else { return }
        let identity = history.identity
        let name = { (kind: MacPermission) in
            AppLanguage.shared.t(kind == .screen ? "perm.screenName" : "perm.accessibilityName")
        }
        var details = ["TailRemote \(identity.build)", identity.path]
        for kind in missing {
            if let grant = history.lastGrant(kind) {
                details.append(name(kind) + lanText(" 上次可用版本 ", " last working build ") + grant.build)
                if grant.path != identity.path { details.append(grant.path) }
            }
        }
        let other = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identity.bundleID)
            .map { $0.resolvingSymlinksInPath().path }
            .filter { $0 != identity.path && FileManager.default.fileExists(atPath: $0) }
        if !other.isEmpty {
            details.append(lanText("另有同名副本，请核对路径", "Check other installed copies"))
            details.append(contentsOf: Set(other).sorted().prefix(2))
        }
        let alert = NSAlert()
        alert.messageText = lanText("修复 TailRemote 权限", "Repair TailRemote permissions")
        alert.informativeText = details.joined(separator: "\n") + "\n\n" + lanText(
            "1. 在「隐私与安全性」核对上方应用。若开关已打开，请尝试移除旧项目并添加当前副本。\n2. 重新启动 TailRemote 并检测。\n3. 若仍失败，可复制下方所选权限的重置命令。退出应用，在本机终端运行，再打开应用并选择「重新请求」。",
            "1. Check the path in Privacy & Security. If already enabled, try removing the old entry and adding this app.\n2. Restart TailRemote and check again.\n3. If needed, copy the reset command for the selected permission. Quit, run it in Terminal on this Mac, reopen, then choose Request Again.")
        let choice = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 290, height: 28), pullsDown: false)
        for kind in missing { choice.addItem(withTitle: name(kind)) }
        alert.accessoryView = choice
        for title in [lanText("打开设置", "Settings"), lanText("重新请求", "Request Again"),
                      lanText("复制重置命令", "Copy Reset Command"), lanText("取消", "Cancel")] {
            alert.addButton(withTitle: title)
        }
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, missing.indices.contains(choice.indexOfSelectedItem) else { return }
            let kind = missing[choice.indexOfSelectedItem]
            self.model.recheckPermissions()
            guard history.status.missing.contains(kind) else { return }
            switch response {
            case .alertFirstButtonReturn: NSWorkspace.shared.open(kind.settings)
            case .alertSecondButtonReturn: self.model.requestPermission(kind, retry: true)
            case .alertThirdButtonReturn:
                guard self.mayMaintainPermissions() else { return }
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(kind.resetCommand, forType: .string) {
                    self.permissionMessage(lanText("已复制命令，尚未重置", "Command copied, no permissions changed"),
                        kind.resetCommand + "\n\n" + lanText(
                            "执行后将清除 TailRemote 的这项授权。请在本机退出应用后执行，并重新授权。只需处理失效的权限。",
                            "Running this clears that permission for TailRemote. Quit first, run locally and grant it again. Only reset affected permissions."))
                }
            default: break
            }
        }
    }

    func confirmPermissionRestart() {
        guard let window = view.window, mayMaintainPermissions() else { return }
        let url = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard Bundle.main.bundleIdentifier == "com.reddawn.tailremote", url.pathExtension == "app",
              !url.path.hasPrefix("/Volumes/"), !url.path.contains("/AppTranslocation/") else {
            permissionMessage(lanText("请先安装应用", "Install TailRemote first"),
                              lanText("将应用拖入「应用程序」，再从该位置打开。", "Open the installed copy in Applications."))
            return
        }
        let alert = NSAlert()
        alert.messageText = lanText("重新启动 TailRemote？", "Restart TailRemote?")
        alert.informativeText = lanText("将暂时停止共享服务，再打开以下应用。", "Sharing will stop briefly. Reopening this app.") + "\n" + url.path
        alert.addButton(withTitle: lanText("重新启动", "Restart"))
        alert.addButton(withTitle: lanText("取消", "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .alertFirstButtonReturn, self.mayMaintainPermissions() else { return }
            // Wait for the normal app teardown. Pass the exact path as data.
            let opener = Process()
            opener.executableURL = URL(fileURLWithPath: "/bin/sh")
            opener.arguments = ["-c", """
                i=0
                while [ "$i" -lt 150 ]; do
                    i=$((i+1))
                    if ! kill -0 "$1" 2>/dev/null; then exec /usr/bin/open "$2"; fi
                    /bin/sleep 0.2
                done
                """, "TailRemote-reopen", String(ProcessInfo.processInfo.processIdentifier), url.path]
            do {
                try opener.run()
                NSApp.terminate(nil)
            } catch {
                self.permissionMessage(lanText("请手动重新启动", "Please restart manually"), error.localizedDescription)
            }
        }
    }
}
