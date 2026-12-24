<div align="center">
  <img src="web/icon.svg" width="90" alt="SilkDesk">
  <h1>SilkDesk · 轻梭远控</h1>
  <p><b>在浏览器里操作你的 Mac，让双屏切换、键盘快捷键和本地隐私都在掌控之中。</b></p>
  <p>Control your Mac in a browser over a private network.</p>
  <p><a href="https://git.doufei.eu.org/silkdesk/">项目主页</a> · <a href="https://github.com/doulongfei/silkdesk/releases">Beta 下载</a> · <a href="docs/Guide.md">安装与排错</a> · <a href="docs/README.en.md">English</a> · <a href="LICENSE">AGPL-3.0</a></p>
</div>

## [下载 SilkDesk 1.0.0-beta.1 · macOS arm64](https://github.com/doulongfei/silkdesk/releases/download/v1.0.0-beta.1/SilkDesk-1.0.0-beta.1-arm64.dmg)

[版本说明](https://github.com/doulongfei/silkdesk/releases/tag/v1.0.0-beta.1) · [SHA-256 校验文件](https://github.com/doulongfei/silkdesk/releases/download/v1.0.0-beta.1/SilkDesk-1.0.0-beta.1-arm64.dmg.sha256) · [签名与权限](docs/Permissions-Upgrade.zh-CN.md)

## 第一次使用

本期发布的是 **macOS 13 及以上、Apple Silicon（arm64）** 的自签名测试版。Windows 和 Linux 被控端保留源码及测试，暂未发布 SilkDesk 安装包。控制端推荐使用 Mac 或 Windows 上的 Chrome。

1. 在被控 Mac 上退出旧的 TailRemote，关闭旧版登录启动和远程解锁。把 SilkDesk.app 拖入「应用程序」后从那里打开。两个应用使用独立的系统身份和设置。
2. 在系统设置中允许 SilkDesk 录屏与辅助功能，按系统提示重新打开应用。测试版未经 Apple 公证，先按[安装指南](docs/Guide.md)核对下载来源和校验值。
3. 选择 Tailscale，或在可信局域网启用内置 HTTPS。用另一台设备的浏览器打开主机给出的地址，按所选访问方式连接。请勿把直连端口暴露到公网。

## 日常操作

| 需要做什么 | 怎样操作 |
| --- | --- |
| 从笔记本控制双屏 Mac | 用工具栏切换被控显示器。Mac 控制端默认按 ⌃ ⌥ 1 或 2，Windows 控制端按 Ctrl + Alt + 1 或 2。详见[快捷键](docs/Chrome-LAN.zh-CN.md) |
| 保护本机画面 | 在浏览器里点击盾牌，核对每块屏幕的遮挡状态。断线、空闲与重新连接遵循[隐私屏策略](docs/Privacy-Screen.zh-CN.md) |
| 给访客临时访问 | 从固定码、单次临时码和一次性邀请中选择。通过可信渠道发送凭据。详见[局域网 HTTPS](docs/LAN-Gateway.zh-CN.md) |
| 安装下一版 | 使用应用内检查更新。系统验证发布清单签名、包摘要、版本和应用签名，用户确认后安装 |

隐私屏是软件遮罩。系统级窗口和本机异常仍可能暴露画面。初次使用先用无敏感信息的页面逐屏验证，保留本机接管途径。

## 开发与来源

- [构建、上游同步和发布流程](docs/Maintenance.md) · [版本记录](CHANGELOG.md) · [安全报告](SECURITY.md)
- 接受问题报告与 Pull Request。请标明平台、测试范围和复现步骤，删掉凭据和私密截图。
- 基于 [Lewis Orton 的 TailRemote](https://github.com/LewisOrton/tailremote) 独立维护。上游基线为 [v2.4.0 后的 f35f252](https://github.com/LewisOrton/tailremote/commit/f35f2523b973c085f096e1505306072e11428e99)，包含 [doulongfei/tailremote 的改动](https://github.com/doulongfei/tailremote/commit/245e217c9e733623562e0c662d6f71584590cab5)。
- 2026-12-24 起的 SilkDesk 修改由 doulongfei 维护。保留原有版权及第三方声明。按 [GNU AGPL v3](LICENSE) 提供源码，无任何担保。SilkDesk 独立发行，与 TailRemote、Tailscale 无官方隶属关系。参见[第三方许可](THIRD_PARTY_LICENSES.md)。
