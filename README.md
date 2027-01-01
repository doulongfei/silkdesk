<div align="center">
  <img src="web/icon.svg" width="78" height="78" alt="轻梭远控图标">
  <h1>SilkDesk · 轻梭远控</h1>
  <p><strong>在浏览器里操作你的 Mac，单屏笔记本也能用好远端的双屏桌面。</strong></p>
  <p>
    <a href="https://silkdesk.doufei.eu.org/">项目官网</a> ·
    <a href="https://github.com/doulongfei/silkdesk/releases/download/v1.14.1/SilkDesk-1.14.1-arm64.dmg"><strong>Apple 芯片版</strong></a> ·
    <a href="https://github.com/doulongfei/silkdesk/releases/download/v1.14.1/SilkDesk-1.14.1-x86_64.dmg"><strong>Intel 版</strong></a> ·
    <a href="docs/Guide.md">安装指南</a> ·
    <a href="https://github.com/doulongfei/silkdesk/issues">反馈问题</a>
  </p>
</div>

![双屏切换示意。控制端在浏览器里查看被控 Mac 的第二块屏幕，可用组合键切回第一块屏幕。](docs/assets/silkdesk-displays.svg)

**正式版 [1.14.1](https://github.com/doulongfei/silkdesk/releases/tag/v1.14.1)**　被控端支持 Apple 芯片和 Intel Mac，需要 macOS 13 或更高版本。控制端推荐使用 Windows 或 Mac 上的 Chrome，无需安装专用客户端。

> 已安装 SilkDesk 正式版或 Beta 版的用户可直接在线升级。首次安装请下载 DMG。应用采用固定自签名证书，未经 Apple 公证。安装前请核对对应机型的校验值（[Apple 芯片](https://github.com/doulongfei/silkdesk/releases/download/v1.14.1/SilkDesk-1.14.1-arm64.dmg.sha256) / [Intel](https://github.com/doulongfei/silkdesk/releases/download/v1.14.1/SilkDesk-1.14.1-x86_64.dmg.sha256)）。

在被控 Mac 上打开「关于本机」。Apple M 系列芯片选 arm64，Intel 处理器选 x86_64。Windows 或 Mac 控制端用浏览器即可。

## v1.14.1 VPN 重连

同一网卡、IP 和前缀只显示一条 VPN 记录。局域网可用而 VPN 离线或待确认时，主窗口会显示「部分可用」。原隧道恢复并通过 HTTPS 检查后，入口自动恢复。身份发生变化时，请在「管理网络」中核对组网和地址，点「重新确认」，检查访问限制后再应用。[升级后检查](docs/Permissions-Upgrade.zh-CN.md#从-v1140-升级后检查-vpn-重连)

## 自动画质

通过 LAN 或 VPN 直连 Mac 时，选择「自动」，浏览器会根据网络和画面表现调整串流分辨率、帧率与码率上限。打开「网络与性能」可查看当前上限，详细诊断会说明最近一次调整的原因。更新前请先完成文件传输，升级后刷新浏览器。[升级后检查](docs/Permissions-Upgrade.zh-CN.md#从-v1131-升级后检查自动画质)

## 画质与响应

平时用「自动」。需要查看小字时，点滑杆选择「高画质」，从 60 FPS 和自动码率上限开始。网络波动时，浏览器会调整缓冲。视频发送积压时，主机会合并中间画面并让文件传输减速。点信号图标展开「网络与性能」，可查看采集等待、发送耗时和最近一次快速切屏的首帧确认时间。[画质和诊断指南](docs/Guide.md#画质与延迟)

## 主窗口

被控 Mac 主窗口默认宽度为 560 pt，可拖动左右边缘调整到 500–760 pt。设备名过长时会换行，方便对照连接数、完整 IPv4 地址和端口。应用重启后会记住手动调整的尺寸。在「设置 → 通用」中点「恢复主窗口默认尺寸」，即可恢复默认宽度和自动高度。

## 常用入口

控制端点信号图标查看延迟、丢包与帧率，点滑杆图标调整画质。原「局域网」模式改名为「高画质」，每块屏幕沿用原来的参数。键盘设置集中在键盘图标下。点剪贴板图标可上传文件、查看传输任务或调整同步方向。

Mac 主窗口集中显示局域网与 VPN 地址的状态。点「会话管理」可单独锁定或结束一个登录，底部的全局操作需确认。升级后请刷新控制端网页。

## 快速上手

- **控制端**　单击短横线打开图标工具栏，拖动短横线可停靠四边。悬停查看按钮含义，点「显示器」选择目标屏幕。点「更多」可固定工具栏、恢复顶部居中、切换外观或锁定直连会话。
- **被控 Mac**　在「LAN / VPN」找到要使用的地址。每行可复制固定网址、展开二维码或复制邀请链接。通过齿轮进入「设置 → 通用」，核对开机自启和锁屏输入。升级后请刷新浏览器。
- **隐私屏**　进入「设置 → 隐私屏 → 编辑策略与遮罩图片」调整自动遮挡。远程操作前仍需确认遮挡状态和显示器数量。关闭自动开启开关会保留当前遮挡。

## 用一块屏幕操作两块桌面

在显示器菜单选择屏幕或使用快捷键时，兼容的实体屏幕可沿用当前连接。切换期间保留上一幅画面，确认目标屏画面后恢复键鼠。升级后请刷新浏览器。VPN 自检已改为在本机验证对应的 HTTPS 入口。若此前显示 tls-check，请保留现有根证书，升级后从另一台组网设备验证访问。

工作室的 Mac 上，一块屏幕放编辑器，另一块放预览。外出时，你只带了一台笔记本。打开 SilkDesk，按快捷键选中要看的那块屏幕，再进入全屏。两边的窗口可以留在原位，切屏时无需重新连接。

| 操作 | Mac 控制端 | Windows 控制端 |
| --- | --- | --- |
| 选择屏幕 1 / 2 | <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>1</kbd> / <kbd>2</kbd> | <kbd>Ctrl</kbd> <kbd>Alt</kbd> <kbd>1</kbd> / <kbd>2</kbd> |
| 上一屏 / 下一屏 | ⌃ ⌥ ← / → | Ctrl + Alt + ← / → |
| 进入或退出网页全屏 | ⌃ ⌥ F | Ctrl + Alt + F |
| 打开键盘设置 | ⌃ ⌥ M | Ctrl + Alt + M |
| 向远端发送 Esc | ⌃ ⌥ E | Ctrl + Alt + E |

可以分别设置左右修饰键，给容易被本机截获的组合键指定替代按法。浏览器或系统保留的快捷键仍可能留在本机。[查看键盘预设与自定义方法](docs/Chrome-LAN.zh-CN.md)

## 远程工作时的常用功能

切屏会先释放原有按键。新画面和控制通道都就绪后才恢复键鼠输入，切换期间的点击不会补发。如果拖放文件后取消时提示结果未确认，先检查目标位置，再决定是否粘贴。

### 让两块本地屏幕一起遮挡

点浏览器工具栏里的盾牌，即可遮挡被控 Mac 的本地桌面，远端仍能查看画面。两块扩展屏应显示 **2/2**。切屏、退出全屏或短暂断线时保留遮挡要求，恢复连接后重新核对显示器状态。

在被控 Mac 的**物理键盘**按 **Control + Option + Shift + P** 可结束当前远程连接并请求锁屏。隐私屏采用软件遮罩，系统级窗口仍可能显示在上方。首次使用请在本机旁逐屏确认。[了解断线保护和本机接管](docs/Privacy-Screen.zh-CN.md)

### 自己用固定码，访客用一次性邀请

**局域网和 VPN 可以同时开启 HTTPS。** 在「设置 → 网络 → 管理网络与 HTTPS」中保留原 Wi-Fi 或有线入口，再单独开启 VPN。新隧道默认关闭。勾选后可沿用 NetBird 等组网工具的访问策略，无需重复填写 IP。若多个历史身份的白名单有冲突，请重新填写允许的控制端 IP。取消勾选再应用可撤销该地址的所有旧授权。请核对控制端组可访问被控端 TCP 7445 和 UDP 45000–45100（默认值），再从已就绪的 VPN 行复制网址，在控制端打开并登录。沿用已信任的根证书。[NetBird 配置与重连](docs/LAN-Gateway.zh-CN.md#netbird-与其他-vpn)

在直连模式下，可以收藏固定地址，自己用固定码登录。临时协作时可以单独生成临时码，或发送 **120 秒内有效、只能兑换一次** 的 HTTPS 邀请链接或二维码。主机端可以单独锁定或结束某次登录。[查看访问方式和空闲锁定规则](docs/LAN-Gateway.zh-CN.md)

### 在两台电脑之间复制粘贴

在本机复制文字或截图，点进远程应用后用 Windows 的 **Ctrl + V** 或 Mac 的 **⌘ V** 粘贴。在远程应用里复制，也可以回本机粘贴。桌面工具栏的「剪贴板」可分别控制传输方向和内容类型，也能手动收发。建议使用受信任的 HTTPS 地址。

**把本机文件粘到 Mac。** 在资源管理器或访达中复制一个或多个文件，点进远程访达的目标文件夹，按 **Ctrl + V** 或 **⌘ V**。能确认前台目录时，SilkDesk 直接把文件写进该目录。同名文件自动改名。浏览器只提供文件名时，从「剪贴板」点「选择文件」或「选择文件夹」，也可以直接拖入。

远程访达中复制文件后，点「下载」才会开始传输，文件夹以 ZIP 取回。浏览器无法直接把远程文件粘进本机资源管理器或访达。[查看快捷键、限制和验证方法](docs/Chrome-LAN.zh-CN.md#跨设备复制粘贴)

### 切屏继续传，断网接着传

在受信任的 HTTPS 页面上传文件或文件夹，切换远程显示器、重建画面或普通锁定个人固定码会话，已登记的任务会继续。断网后保留原标签页，重连或解锁后自动核对进度并续传。需要停下时选「暂停」或「锁定并暂停传输」。切屏后若需粘贴到应用，请先确认目标窗口。

从 Mac 取回大文件时，桌面 Chrome 可选「可续传下载」，一次保存一个文件或一个文件夹 ZIP。普通下载由浏览器管理。请在关页、刷新或升级主机前完成传输。[适用条件和断线验证](docs/Chrome-LAN.zh-CN.md#文件传输与断点续传)

## 三步开始使用

1. **安装并授权。** 打开 DMG，把 SilkDesk 拖到「应用程序」，推出磁盘映像后再启动。按系统提示允许屏幕录制和辅助功能，使用局域网时还要允许本地网络访问。
2. **选择连接方式。** 在被控 Mac 上选择下表中的一种方式，复制应用显示的访问地址。
3. **打开远程桌面。** 在另一台设备用 Chrome 打开该地址。先验证画面、键盘和鼠标，再试双屏切换和隐私屏。

| 使用场景 | 连接方式 | 首次设置 |
| --- | --- | --- |
| 在家访问办公室的 Mac | Tailscale | 让两端加入可互访的网络，在管理控制台开启 HTTPS |
| 同一局域网 | 内置 HTTPS 网关 | 选择可信网卡和子网，核对根证书指纹后在控制端信任 |
| NetBird 等 VPN | 内置 HTTPS 网关 | 在「管理网络与 HTTPS」勾选被控 Mac 的 VPN 地址，沿用组网策略或额外限定控制端 IP |

[官网](https://silkdesk.doufei.eu.org/)用于下载和查阅说明。**远控时请打开被控 Mac 给出的地址**，不要将直连端口暴露到公网。

## 安装与升级

**自动 HTTPS 从 v1.3.0 起使用本地密钥文件。** 已完成迁移的 Mac 会直接复用本地密钥。首次从钥匙串迁移时，macOS 可能要求允许读取一次「SilkDesk LAN」钥匙串项目。迁移沿用原根证书和指纹。请在被控 Mac 旁完成更新，网关未就绪时点「设置 → 证书 → 校验、导出与恢复 → 修复 HTTPS」。[核对密钥迁移](docs/Permissions-Upgrade.zh-CN.md#升级后的钥匙串提示) · [本地密钥与备份](docs/LAN-Gateway.zh-CN.md#本地密钥文件)

**当前实机稳定基线为 v1.13.1。** 已授权的 Mac 在线升级成功，屏幕录制、辅助功能、开机自启和锁屏输入四项授权均保留。长时间锁定后可正常解锁并重新连接。[实机验证记录](docs/Permissions-Upgrade.zh-CN.md#实机验证) · [权限继承方案](docs/Maintenance.md#权限继承的稳定基线)

- **从 TailRemote 切换**　先关闭旧应用的登录启动和远程解锁，再退出它。SilkDesk 使用独立身份，需重新授权、设置访问码和核对局域网证书。
- **已安装 SilkDesk**　先结束远程会话，点击窗口左下角的版本号或向上箭头，确认版本后选择「立即更新」。重启后请核对「开机自启」和「允许在 Mac 锁屏时输入」的状态。若两项同时待批准，请先检查系统设置中的后台活动。[权限与升级说明](docs/Permissions-Upgrade.zh-CN.md)
- **遇到黑屏或无法输入**　先确认运行的是「应用程序」里的副本，再检查录屏和辅助功能授权。[安装与排错](docs/Guide.md) · [安全说明](SECURITY.md)

## 开发与贡献

欢迎提交[问题报告](https://github.com/doulongfei/silkdesk/issues)和[合并请求](https://github.com/doulongfei/silkdesk/pulls)。请注明系统版本、浏览器、显示器布局和复现步骤，移除日志中的访问码、邀请链接和个人信息。

[构建与发布](docs/Maintenance.md) · [版本记录](CHANGELOG.md) · [传输核心](tailrtc/README.md) · [Windows 被控端](windows/README.md) · [Linux 被控端](linux/README.md) · [英文说明](docs/README.en.md)

公开安装包覆盖 Apple 芯片（arm64）和 Intel（x86_64）Mac。Windows 和 Linux **被控端**保留源码和构建测试，暂未发布安装包。

SilkDesk 由 doulongfei 在 [Lewis Orton 的 TailRemote](https://github.com/LewisOrton/tailremote) 基础上独立维护，保留[上游历史](https://github.com/LewisOrton/tailremote/commit/f35f2523b973c085f096e1505306072e11428e99)和[原分支的改进](https://github.com/doulongfei/tailremote/commit/245e217c9e733623562e0c662d6f71584590cab5)。自 2026 年 12 月 24 日起以 SilkDesk 名义发布，与 TailRemote 和 Tailscale 无官方隶属关系。遵循 [GNU AGPL v3](LICENSE)，保留原作者版权及[第三方许可声明](THIRD_PARTY_LICENSES.md)，不提供任何担保。
