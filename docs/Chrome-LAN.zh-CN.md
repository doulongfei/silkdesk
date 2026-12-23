# 用 Windows Chrome 操作局域网中的双屏 Mac

只在 Mac 上运行 TailRemote。Windows 可以直接用 Chrome 标签页。想单独开窗口时，在 Chrome 菜单选择“投放、保存和分享 → 将网页安装为应用”。安装网页不会增加按键权限。

## 首次连接

1. 退出旧版 TailRemote，把 DMG 里的 TailRemote.app 拖到“应用程序”中替换原程序，从该目录启动。检查屏幕录制和辅助功能权限，确认授权对象是新程序。覆盖前请保留一份可回退的旧程序。测试包使用临时签名，macOS 可能再次要求授权。
2. 在 Mac 上开启直连网络。原有 HTTP 端口（通常为 7444）和连接码仍可用。HTTPS 默认关闭。启用后两个入口共用直连连接码，分别使用独立会话 Cookie。不要将端口暴露到公网，也不要在不可信网络使用 HTTP 入口。曾在不可信网络通过 HTTP 连接过时，先更换连接码。
3. 点 **Mac 顶部菜单栏的 TailRemote 图标 → 局域网 HTTPS**。优先导入已有、Windows 信任且 SAN 与访问地址一致的服务器证书（含私钥的 .p12 或 .pfx 文件仅在 Mac 导入）。没有现成证书时，选“生成局域网证书”，填写 **Mac 的局域网 IPv4 或域名** 和独立端口（建议 7445），检查地址无误。建议在路由器保留该 IP。私钥保存在 Mac 登录钥匙串。
4. 若使用自行生成的证书，按下节完成核验。用 Windows Chrome 打开菜单中显示的地址，如 `https://192.168.1.20:7445`，确认无证书警告，再输入原直连连接码。必须使用配置时相同的主机名或 IP。HTTP 和 HTTPS 的网页设置按来源分别保存，第一次使用新地址需重新选择画质、快捷键等偏好。
5. 在远程画面点一下，按 **Ctrl + Alt + F** 或点 TailRemote 全屏按钮，按 Chrome 提示允许键盘捕获。若之前按过 F11，先按 F11 退出浏览器全屏。打开键盘面板查看状态。显示“已请求”时仍要实测，浏览器可能保留部分快捷键。

## 仅对本机生成的自签证书执行

- 在 Mac 的“局域网 HTTPS”菜单中选“导出公有证书”，记下独立显示的 SHA-256。仅把导出的 **.cer** 传给自己的 Windows 电脑。不要传送私钥、.p12 或 .pfx。
- 在 Windows PowerShell 中运行 `Get-FileHash -Algorithm SHA256 .\TailRemote-192.168.1.20.cer`，替换成实际文件名。与 Mac 上的 64 位十六进制指纹逐位比较。任何不一致都应停止。
- 在个人电脑上双击已核对的 .cer，选“安装证书 → 当前用户 → 将所有的证书都放入下列存储 → 受信任的根证书颁发机构”。此操作会修改当前用户的系统信任设置，影响使用该存储的其他应用。只信任自己生成并核对的证书。公司电脑应使用管理员签发的证书，遵循组织策略。
- 完全退出再打开 Chrome，检查证书和地址。不要跳过证书警告。有效期 180 天，地址变更或到期后需重新生成并核对。停用或换证后，在 Windows 的 `certmgr.msc` 按证书详情确认并移除对应的旧证书。Mac 菜单关闭 HTTPS 会停止监听，保留 HTTP 和钥匙串中的身份。关闭直连网络会同时停止两个入口。

## 键盘与切屏

Windows 新来源默认打开 Ctrl/Cmd 互换。旧来源保留显式开关与逐键覆盖。点工具栏键盘图标的“双侧预设”可清除六个自定义覆盖并打开互换。左右侧在传输中分开保留。

| Windows 实体键 | 左侧发送 | 右侧发送 |
| --- | --- | --- |
| Ctrl | 左 ⌘ Command | 右 ⌘ Command |
| Win | 左 ⌃ Control | 右 ⌃ Control |
| Alt | 左 ⌥ Option | 右 ⌥ Option |

| 默认快捷键 | 功能 |
| --- | --- |
| Ctrl + Alt + F | 进入或退出网页全屏 |
| Ctrl + Alt + M | 打开键盘面板 |
| Ctrl + Alt + K | 申请或释放键盘捕获，必要时进入网页全屏 |
| Ctrl + Alt + Z | 释放按键并退出网页全屏 |
| Ctrl + Alt + E | 给 Mac 发送一次 Esc，HTTP 也可用 |
| Ctrl + Alt + A | 给 Mac 发送一次 ⌘ Tab，切回上一应用 |
| Ctrl + Alt + 1 / 2 | 选择列表中的第一或第二个显示器 |
| Ctrl + Alt + ← / → | 循环切屏 |

快捷键先按实体键识别，再执行映射。前缀可改为 Ctrl + Shift 或关闭。涉及 Alt 的前缀请用左 Alt，避免占用 AltGr。组合键被本机占用时，用面板直接发送。按下单独的前缀修饰键最多暂存约 130 毫秒，下一个普通按键或鼠标操作会立即触发发送。

## 验证与排查

- **Esc**。在 Mac 打开菜单，短按 Esc 应关闭远端菜单并保留全屏。Chrome 长按 Esc 约两秒可强制退出。普通局域网 HTTP 或捕获被拒绝时，用工具栏 Esc 或 Ctrl + Alt + E。
- **Win 和 Alt**。键盘面板内点本地测试按钮，再按修饰键。这里仅显示网页收到的修饰键、Tab 或 Esc，不记录文本。Win 弹出开始菜单或 Alt + Tab 切走本机，表示本机仍处理了该键。网页无法保证接管系统保留键。键盘面板提供 ⌃ ← / →、⌃ ↑、⌃ C 等直发按钮，适合切桌面、调度中心和终端中断。
- **切换应用**。按住左 Alt 连按 Tab，释放左 Alt 后确认。仅当 Chrome 把组合键交给网页且左 Alt 未单独覆盖时生效。可在键盘面板关闭该转换。也可尝试 Ctrl + Tab 或使用 Ctrl + Alt + A。
- **编辑与终端**。Ctrl + C/V 应映射为 ⌘ C/V。给 Mac 发送原生 ⌃ C 可使用面板按钮，不触发剪贴板复制。切出窗口再回来，确认没有残留的修饰键。
- **双屏**。先后按 Ctrl + Alt + 1 和 2，检查画面和鼠标都指向对应显示器。切屏后再次测试 Esc。

参考 [Chrome 键盘捕获](https://developer.chrome.com/docs/capabilities/web-apis/keyboard-lock)、[Fullscreen API](https://developer.mozilla.org/en-US/docs/Web/API/Element/requestFullscreen)、[Chrome 网页应用](https://support.google.com/chrome/answer/9658361?hl=zh-Hans)。
