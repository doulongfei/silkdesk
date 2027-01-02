# SilkDesk 维护指南

## 仓库与提交

**当前实机回归基线为 [SilkDesk v1.14.2](https://github.com/doulongfei/silkdesk/releases/tag/v1.14.2)。** 标签指向源码提交 [1b694c7](https://github.com/doulongfei/silkdesk/commit/1b694c73f4a6ac4125fcd3e272322afa2d95c7ab)，对应[发布批准记录](https://github.com/doulongfei/silkdesk/blob/974a13ce5f96b18310eefd04d943ba0913f53c7f/releases/approved-stable.json)。后续升级回归使用该版公开安装包，核对[四项授权、全屏锁定和解锁恢复](Permissions-Upgrade.zh-CN.md#实机验证)。涉及签名、安装器或后台服务的改动，请对照[权限继承方案](#权限继承的稳定基线)。调整剪贴板或会话逻辑时，请复查[跨设备复制粘贴](Chrome-LAN.zh-CN.md#实机验收)。

**v1.14.3 锁定页恢复。** 手动重连优先于未完成的自动检查。回归时让旧请求延迟返回，确认它不会覆盖新结果，也不会重发授权码或误注销其他标签页的登录。选择「仅退出本页」后应停止本页传输、退出全屏并返回登录页，明确提示被控 Mac 未确认注销。恢复网络后检查原页面不会自动恢复控制。[实机复测步骤](Chrome-LAN.zh-CN.md#全屏锁定与解锁)

**v1.14.2 全屏锁定。** 直连会话锁定和临时核验期间释放按键与鼠标，暂停键盘捕获。检查焦点变化、旧通道关闭和迟到的权限响应，确保它们不会提前恢复输入。会话核验通过、页面可见且聚焦、输入通道就绪后，按原偏好恢复捕获。自动化回归应覆盖主动退出、登录失效及键盘锁与全屏绑定时的退出路径。后续调整时，在 Windows 和 Mac 浏览器上分别复测[全屏锁定与解锁](Chrome-LAN.zh-CN.md#全屏锁定与解锁)。

**v1.14.1 VPN 重连。** 网卡、IP 和前缀只用于归并展示和定位历史记录。恢复监听仍需完整隧道身份匹配，入口通过 HTTPS 检查后才可分享。回归时用两条历史授权和同地址的新身份检查「待确认」、来源限制冲突、确认替换及离线撤销。面板打开后若隧道再次变化，不能把授权转给新实例。自动化测试与[NetBird 实机验收](LAN-Gateway.zh-CN.md#netbird-实机验收)分开记录。

**v1.14.0 自动串流。** 仅对声明 adaptiveStream 能力的直连 Mac 启用。浏览器按屏幕和解码能力协商上限，按当前视图维护临时档位。LAN 最高从 1440p、VPN 从 1080p 起步。每秒复用 WebRTC 与发送端统计，先预热 5 次，连续 3 次拥塞降档，严重时 2 次，连续 20 次健康且有余量时试升。10 秒内回退后，30 秒内不再升档。码率由 TailRTC 在上限内控制。

主机通过会话的 stream 接口串行更新采集参数。调档携带当前切屏序号，保留原始采集上限和协商的编码限制。响应未确认时暂停调档，不重试旧请求。回归时分别检查静止桌面与连续滚动、切屏期间迟到的请求、音频、隐私屏、文件续传、锁定与重连。模拟数据不能代替 LAN 和 NetBird 实机测试。

**v1.13.1 锁定恢复。** 基于 v1.13.0。锁定页每 10 秒检查状态。请求失败后按 1、2、4、8 秒退避，约 30 秒后提示排查网络与证书，继续每 15 秒尝试。状态查询限时 5 秒，手动解锁限时 12 秒。每次解锁生成独立标记，仅在已验证的 Cookie 和访问范围内核对结果，不能用该标记登录。原登录结束时取消旧任务。回归检查覆盖模拟时钟、断网、响应丢失、标签页切换登录和文件续传。实机已确认在线升级、四项授权继承和长时间锁定后的重连。VPN 断网后恢复可按 [NetBird 验收步骤](LAN-Gateway.zh-CN.md#netbird-实机验收)单独复测。

**v1.13.0 增量审查。** [Issue #2](https://github.com/doulongfei/silkdesk/issues/2) 覆盖 [f26fd49 之后至 aeb64bb 的 29 个提交](https://github.com/LewisOrton/tailremote/compare/f26fd495fafb93035d0df947ee6b66746742189a...aeb64bb4d9c464598ba08d858b5579ca5a609117)。保留原签名、更新、网络授权、界面和采集同步边界。上游审查截止点仅表示已逐项决策。

| 来源 | 采用范围 | 验证 |
| --- | --- | --- |
| 207b2a3、9b6e46e、7337215 | SCTP 位图跟踪与有序数据分开，按包合并确认并按定时器唤醒。保留输入通道和批量通道的区分。 | `test_sctp` 覆盖乱序、回绕、窗口恢复、分片、跳过丢包与重复确认。 |
| d445749 | 视频每 8 包检查音频，重传前优先处理音频。仅在低延迟、无拥塞且最近 100 ms 发过音频时限制单轮视频突发。 | `test_session` 用本地 UDP 检查分批发送、音频先于重传、静音恢复与帧计数。保留弱网码率控制。 |
| 6214f30、8e0b6d2 | 增加浏览器禁用存储回归与分项剪贴板读取。 | `tests/web_smoke.py` 验证启动，`tests/clipboard-sync.test.mjs` 检查文本和文件。对已授权测试主机另用 `tests/e2e/release_smoke.py --block-storage` 验证解码。 |

后续传输改动请与 v1.14.2 对比。分别在 LAN 和 NetBird 中播放音频、快速切屏、拖动并同步传输文件，观察按键释放、首帧时间、音频断续和断点续传。模拟测试无法证明真实设备延迟或四项权限继承。

**v1.12.0 选择性移植。** 以 [9d9b6bb](https://github.com/doulongfei/silkdesk/commit/9d9b6bb665c2302bb679161a8f57ccb6a557e836) 为起点，按 [Issue #1](https://github.com/doulongfei/silkdesk/issues/1) 评审 [TailRemote 至 1ee59df 的差异](https://github.com/LewisOrton/tailremote/compare/f35f2523b973c085f096e1505306072e11428e99...1ee59df171ee3bb47fc11d02872c69a93b304280)。以下短哈希均指上游。后续同步按实际差异去重，不能把整个上游分支标记为已合并。

| 范围 | 上游提交 | SilkDesk 回归重点 |
| --- | --- | --- |
| 输入与连接 | 8283338、70270bd、033b56a、f1f1583、0ae0731、2d5a133、ccd3e86 | 保留按键映射、切屏序号、锁定和授权租约。检查断线后旧通道事件。 |
| 监听和传输 | f9a9526、4e3c673 | 端口冲突不得覆盖本机密钥。单连接取消不得删除已确认分块。 |
| 数据通道与带宽 | 524a712、62beed9、c670f89、485451f、5bdfc58 | 仅交互通道及时确认。保留起始码率、排队降载和弱网回归。 |
| 音视频和采集 | 94b95cf、1d443e2、092f195、c014751、407adfc | 共用时钟，保留动态缓冲与每 32 包音频优先。预热不能替换正在工作的编码器，峰值窗口按本会话上限初始化。 |
| 端到端检查 | d9a6ca5、4b57387 | 真实浏览器检查帧间隔、分辨率及音频补偿采样。后续回归按[输入与传输检查步骤](Permissions-Upgrade.zh-CN.md#从-v1110-升级后检查输入与传输)复测。 |

保留现有发布工作流、签名身份、更新通道、界面和编码器选择。未引入上游 HDR、运行中调整分辨率或改变最大刷新率协商。以 [663ba61](https://github.com/doulongfei/silkdesk/commit/663ba61a3c1ee2b87b7809f75b3965e6549a21ff) 为准，下载断线回归同时覆盖等待网络发送和限速等待，不延长原测试超时。

模拟对照仅用于回归。单个鼠标事件的 SCTP 确认不再等待 20 ms 定时器。每秒 125 个独立移动包时，回传确认从每秒 1,764 字节增至 3,500 字节，不含下层封装。往返 35 ms、带宽 45 Mbps 的无丢包模拟中，静止 6 秒后恢复运动，第 4 秒目标码率由 25.56 升至 34.33 Mbps，队列峰值由 5.5 增至 8.8 ms。这些数值不能直接推算真实输入延迟或画质。

**v1.11.0 媒体回归。** 以 [240c476](https://github.com/doulongfei/silkdesk/commit/240c476232e5f5e069f71e6b021550e0c30ae600) 为起点。已在[实机上确认](Permissions-Upgrade.zh-CN.md#实机验证)远程控制和画面显示正常。后续按[画质与控制检查步骤](Permissions-Upgrade.zh-CN.md#从-v1101-升级后检查画质与控制)复测局域网与 VPN、文件传输并发、音频和切屏。比较延迟时，在相同工作负载下记录采集、编码、排队至发完、缓冲和解码时间。

TailRTC 保留原有入队计数 `frames_sent`。Mac 端诊断使用 `frames_transmitted`，重传不重复计帧。检查 `test_video_backpressure_stats`、`VideoPressureTests` 和 `tests/lan-performance.test.mjs`。遇到发送积压，优先合并尚未编码的运动帧，保留关键帧、最终静止画面和原有续传授权边界。

**v1.10.1 主窗口回归。** 开发起点为 [452f018](https://github.com/doulongfei/silkdesk/commit/452f018a132487bfa16cb1f819673e846c2b83c8)。主窗口以内容区的点数保存尺寸。默认宽 560 pt，宽度范围 500–760 pt。只有手动改变高度后才保存高度，自动布局和屏幕高度限制不得覆盖手动偏好。恢复默认尺寸只清除主窗口尺寸设置。

用 `testWindowSizeRemembersOnlyManualDimensions` 检查尺寸范围、屏幕高度限制和重置。用 `testHubWindowKeepsReadableAddressesAndRestoresAfterResize` 检查实际 AppKit 窗口、连接数、设备名、IPv4 地址、端口和尺寸恢复。验收时按[主窗口检查步骤](Permissions-Upgrade.zh-CN.md#从-v1100-升级后检查主窗口)复核真实设备。

v1.10.0 基于 [6d67173](https://github.com/doulongfei/silkdesk/commit/6d671735f1f6814751eaca1f51c39273abf12cee)。验证分支只用于 CI，主分支按相同文件树独立提交。控制端复用现有采样、快捷键路由、切屏和传输队列。新增面板应在关闭时释放订阅，并忽略已关闭面板的异步结果。回归时检查画质与网络职责、键盘四页、工具栏和隐私屏。Mac 测试覆盖七页固定窗口、无地址与部分可用、Tailscale 故障时直连可用、撤销重登访客和对锁定会话暂停传输。

v1.9.1 基于 v1.9.0 发布后的 [bddb649](https://github.com/doulongfei/silkdesk/commit/bddb649cf1939eb7750699ec72dd03f6eb25d61f)。使用 `testPreferencesKeepFixedGeometryAcrossAllSections` 检查七个分类、地址宽度和设备名换行。发布后核对官网版本说明里的源码链接是否指向打包提交，并按[升级检查](Permissions-Upgrade.zh-CN.md#从-v190-升级后检查两端)单独记录已授权设备的结果。

v1.9.0 以 v1.8.0 的发布后提交 [a047f8a](https://github.com/doulongfei/silkdesk/commit/a047f8a851626d39bd9713bdbb95e697936ed584) 为基线。签名构建期间保留已批准版本及更新清单。对照 `tests/toolbar.test.mjs`、`tests/web_smoke.py` 和 `StatusBadgeAppearanceTests` 复查四边停靠、显示器入口、登录页对比度和动态地址。使用 [v1.8.0 升级检查](Permissions-Upgrade.zh-CN.md#从-v180-升级后检查两端) 记录设备验收，自动化通过不更改实机基线。

v1.8.0 的开发起点是 [v1.7.1](https://github.com/doulongfei/silkdesk/commit/69ee19dd6896d45744a69e4175c4d3ce0113774e)。发布前保留 v1.7.1 的批准记录和更新清单，用于两种架构的签名对照。发布后用公开包检查在线升级。已授权 Mac 的权限继承与 [NetBird 实机验收](LAN-Gateway.zh-CN.md#netbird-实机验收)单独记录。自动化通过不更新实机基线。

日常开发只使用 [doulongfei/silkdesk](https://github.com/doulongfei/silkdesk)。[原 fork](https://github.com/doulongfei/tailremote) 的提交 245e217c 是独立维护时的起点，包含原作者 f35f2523 及后续 44 次提交，保留其历史用于比对。产品名称、Bundle ID、渠道、版本和更新验证公钥见 [brand/product.json](../brand/product.json)。内部 Swift Target、TailRTC、TailHTTP 及网关握手协议使用既有标识，减少上游合并范围。

[上游追踪](../.github/workflows/upstream-sync.yml)每天 01:17 UTC（北京时间 09:17）检查 TailRemote 的 main，也可手动运行。以[审查进度](../maintenance/upstream.json)中的 `reviewedThrough` 为起点，只报告此后尚未审查的提交。主分支上的机制或进度变更仅触发测试和预览。工作流只读仓库内容，不执行上游代码，不创建分支、PR 或合并提交。详见[人工审核步骤](#上游变更的人工审核)。

在带完整历史的本地工作区执行以下检查。

```sh
bash scripts/sync-upstream.sh --check
python3 tests/maintenance/test_upstream_sync.py
python3 scripts/brand.py --check
node --test tests/*.test.mjs
python3 scripts/minify-web.py --check web
python3 tests/web_smoke.py
```

浏览器测试需要 Chrome 或 Chromium。更新版本时先修改 brand 下的产品和发行说明，再运行生成器并提交生成结果。

## macOS 构建

通过 Xcode 命令行工具、Python 3、Go 1.26.12、Node.js 和 esbuild 0.28.2 构建。Mbed TLS 由仓库脚本获取固定版本。以下为本机架构 开发构建，签名与公开发行版不同，避免覆盖已安装的应用。

```sh
./tailrtc/scripts/build_mbedtls_min.sh
python3 scripts/brand.py
ARCH="$(uname -m)" ./macos/build.sh --release
TAILREMOTE_SKIP_WEBRTC=1 swift test --package-path macos --filter HostHTTPServerTests
```

构建结果位于 macos/.build/SilkDesk.app。应用内置从源码编译的 Caddy 网关、隐私辅助程序及浏览器语言包。首次启动需要在本机配置权限。Windows 和 Linux 源码继续纳入构建检查，本期不发布相应二进制包。

## 签名、发布与回退

- SilkDesk macOS 在 GitHub 托管的 macOS 运行器构建。main 专用环境 silkdesk-signing 保存 PREVIEW_P12、PREVIEW_P12_PASSWORD 及 SILKDESK_UPDATE_KEY。前两项用于验证了证书指纹的临时钥匙串。最后一项仅用于签署更新元数据。源码库只保存证书摘要和公钥。
- macOS 签名使用固定自签名证书。构建、签名、DMG 挂载、升级包解压与验证分步进行。签名材料缺失或证书指纹不一致必须失败。未经 Apple 公证，不应将此包描述为 Developer ID 正式发行版。
- 只发布已验证的提交。先创建 GitHub Release，校验远端 DMG、ZIP 和签名清单，再发布 Pages。不要复用标签或覆盖已公开的二进制文件。README、官网版本说明及发布标签需对应同一版源代码。发布前检查远程用户能否找到并免费下载所用版本的对应源码。
- 更新清单包含原始 JSON 的 Base64 字节与 Ed25519 签名。客户端使用 CryptoKit 验证签名、产品、渠道、版本与下载来源，再核对安装包摘要和代码签名。仅提供比本机版本新的候选包。正式版只接受正式通道及正式版本号。
- 按版本回退时先停止有问题的更新发布，保留已签名的旧包。手工在本机退出应用并重新安装经过验证的旧包，必要时重新授权。不得削弱签名校验或允许任意降级。

## 发布 macOS 正式版

1. 更新 `brand/product.json`、`brand/notes.json` 和 `CHANGELOG.md`，执行 `python3 scripts/brand.py` 并提交到 main。此时官网继续指向上一正式版。构建流程自动从已批准的正式版清单中读取上一版 ZIP 和摘要，对比签名要求及后台服务配置。
2. 确认该提交的 SilkDesk macOS、CI Checks、Verify macOS service continuity 全部成功，且两项 Verify native 均通过。下载并解压该次构建的 `SilkDesk-macOS` 到仓库外的目录。双包测试构建不用于发布。
3. 在与构建相同的干净提交上执行下方命令。将目录与运行编号换成本次构建值。脚本核对更新清单签名、代码提交、版本和文件摘要，生成批准记录、官网、更新清单、中英文 README 和升级指南。它只写入工作区，不提交或发布。

   ```sh
   python3 scripts/prepare-stable.py ../dist --run 51548692138
   git diff --stat
   ```

4. 人工核对差异，将 `releases/approved-stable.json`、`site/index.html`、`site/updates/`、`README.md`、`docs/README.en.md`、`docs/Guide.md` 和 `docs/Permissions-Upgrade.zh-CN.md` 一起提交到 main。发布任务复用已签名的构建产物。官网任务等待对应版本及提交成为 GitHub Latest，下载公开文件，核对签名、摘要和官网内容后部署。等待超时或内容不符时保留线上原版本。修复后可在 Actions 手动运行 Project website。
5. 查看官网任务结果，确认新旧域名返回相同内容。部署后的 Mac 检查使用批准记录中上一正式版的 DMG 和摘要。若需要核对已生成的文件，可在相同版本执行 `python3 scripts/prepare-stable.py ../dist --check`。不要重新签名或覆盖已发布的文件。

### 双架构发布与恢复

- 在 Apple Silicon 和 Intel 原生运行器分别打包主程序、隐私屏和网关。两套 DMG 和 ZIP 在同一次运行内汇总。只有汇总步骤读取更新签名密钥。旧版本要求 `platforms` 只含一个条目，因此保留其中的 `macos-arm64`，在签名载荷的 `additionalPlatforms.macos-x86_64` 中提供 Intel ZIP。两个安装镜像各有独立摘要。
- 发布任务要求同一提交通过常规 CI、服务继承矩阵和两种架构的原生安装验证。网络问题导致发布后复核中断时，从相同批准提交重跑 Publish approved macOS release。标签已存在时只核对提交、公开状态、完整资产集、逐文件内容和 Latest。任一项冲突都停止，需要人工核查，不能重打标签。
- 由 v1.2.0 或后续版本发起的更新会记录本次操作、版本与应用路径。新进程在本地服务开始监听后写回确认。25 秒内确认成功并复核签名后清理备份。若已确认新进程早退且没有其他活动副本，只尝试回换一次并复核原版。无法确认时保留应用旁的隐藏目录 `.silkdesk-*/` 与 `recovery.json`。停止再次更新，退出所有副本，备份现场并核对记录及签名。必要时从对应正式版重新安装，不手动改后台服务或权限数据库。v1.1.0 首次升级仍执行 v1.1.0 的替换逻辑。
- 发布完成后核对两架构首次安装、上一 ARM 正式版与 Beta 2 升级。自动化只证明测试机当时具备的授权状态。完整授权的实机结论单独记录。

## 权限继承的稳定基线

从 Beta 2 升至 v1.0.0 时，曾出现录屏和辅助功能正常、开机自启和锁屏输入同时待批准的情况。系统设置中可以同时出现同名的已允许和待批准项目。仅凭显示名称无法判断是否重复注册。排查时分开核对两组状态。屏幕录制和辅助功能由 macOS 隐私权限系统（TCC）管理，开机自启和锁屏输入分别读取 `SMAppService` 的登录项和守护进程状态。

### 升级时如何保留授权

1. **保持签名身份。** 应用标识保持为 `org.eu.doufei.silkdesk`。主程序、网关和隐私屏辅助程序使用同一张固定自签名证书，仓库只保存[证书指纹](../macos/Packaging/PreviewSigning.sha256)。[签名检查脚本](../macos/preview-verify.sh)核对证书指纹，并让新旧版本的对应组件相互验证代码签名要求。锁屏输入的[守护进程配置](../macos/Packaging/org.eu.doufei.silkdesk.daemon.plist)沿用标签 `org.eu.doufei.silkdesk.daemon` 和程序路径 `Contents/MacOS/SilkDesk`。更新清单的 Ed25519 签名另行校验。
2. **保留应用目录。** [v1.0.1 引入的更新器](https://github.com/doulongfei/silkdesk/commit/b4d3a094c2232c672fa97b6153aad95158ca5f44)在原应用退出后，通过 `renamex_np` 的 `RENAME_SWAP` 标志在同一卷上原子交换新旧 `Contents` 目录，保留 `SilkDesk.app` 的路径和目录标识。交换后若版本、签名校验或启动命令失败，[安装程序](../macos/Sources/TailRemote/UpdateReplacement.swift)尝试换回旧内容。回退失败时保留备份。本机已安装的版本负责执行升级。v1.0.0 和 Beta 版仍会替换整个应用目录。
3. **限制自动注册。** [首次启动逻辑](../macos/Sources/TailRemote/Platform/ServiceContinuity.swift)用 `host.lastBuild` 和 `ConfiguredLoginItem` 判断是否已有启动记录。仅在首次启动、应用位于系统或用户的「应用程序」目录且登录项为 `notRegistered` 时自动尝试注册一次。调用前先写入标记，避免系统已受理但返回错误时下次启动再次请求。升级不会自动注册锁屏输入服务。
4. **按系统状态处理请求。** [服务状态判断逻辑](../macos/Sources/TailRemote/Platform/PlatformPermissions.swift)会忽略对已启用服务的重复开启请求。状态为 `requiresApproval` 时只引导用户进入系统设置。[界面](../macos/Sources/TailRemote/UI/HubViewModel.swift)按服务阻止并发请求。注册成功后若状态尚未刷新，5 秒内不重复提交开启请求。升级前快照只供 `doctor` 对照，不用于恢复授权或覆盖用户的关闭操作。

## 后台服务升级测试

**2027-01-01，v1.14.2 通过实机验收。** 已授权的 Mac 在线升级成功，屏幕录制、辅助功能、开机自启和锁屏输入四项授权均保留。会话锁定时控制端保持全屏，解锁后恢复正常操作。四项授权继承的结论来自[实机反馈](Permissions-Upgrade.zh-CN.md#实机验证)。自动化升级使用的临时账户未预先获得这四项授权。

| v1.14.2 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/53118743341) | Apple 芯片版和 Intel 版均通过签名构建和原生验证。 |
| [8 项 CI 检查](https://github.com/doulongfei/silkdesk/actions/runs/53118743379) | 全部通过。[Mac 测试](https://github.com/doulongfei/silkdesk/actions/runs/53118743379/job/164488980134)包括 328 项主机测试和 5 项发布流程测试。[控制端测试](https://github.com/doulongfei/silkdesk/actions/runs/53118743379/job/164488980191)涵盖 232 项 JavaScript 测试，另在 Chromium 中模拟键盘捕获，验证全屏锁定、授权码隔离、后台唤醒核验、解锁恢复及主动退出全屏。 |
| [后台服务连续性](https://github.com/doulongfei/silkdesk/actions/runs/53118743333) | macOS 15 和 26 的登录项及待批准场景共四组，全部通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/53119869817) | Apple 芯片测试机分别从 [v1.14.1](https://github.com/doulongfei/silkdesk/actions/runs/53119869817/job/164492921504) 和 [Beta 2](https://github.com/doulongfei/silkdesk/actions/runs/53119869817/job/164492921600) 在线升级，重启后均确认运行 v1.14.2。两个架构的全新安装测试均通过。 |

### 历史回归记录

**2026-12-28，v1.13.1 通过实机验收。** 已授权的 Mac 在线升级成功，屏幕录制、辅助功能、开机自启和锁屏输入四项授权均保留。长时间锁定后可正常解锁并重新连接。四项授权继承的结论来自[实机反馈](Permissions-Upgrade.zh-CN.md#实机验证)。自动化升级使用的临时账户未预先获得这四项授权。

| v1.13.1 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/52267117683) | Apple 芯片版和 Intel 版均通过签名构建和原生验证。 |
| [8 项 CI 检查](https://github.com/doulongfei/silkdesk/actions/runs/52267117681) | 全部通过。[macOS 主机测试](https://github.com/doulongfei/silkdesk/actions/runs/52267117681/job/161634859160)用模拟时钟检查长时间锁定和登录到期。[浏览器测试](https://github.com/doulongfei/silkdesk/actions/runs/52267117681/job/161634859099)模拟解锁响应丢失和原页续传。 |
| [后台服务连续性](https://github.com/doulongfei/silkdesk/actions/runs/52267119113) | macOS 15 和 26 的登录项及待批准场景共四组，全部通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/52269823121) | Apple 芯片测试机分别从 [v1.13.0](https://github.com/doulongfei/silkdesk/actions/runs/52269823121/job/161644355023) 和 [Beta 2](https://github.com/doulongfei/silkdesk/actions/runs/52269823121/job/161644355035) 在线升级，重启后均确认运行 v1.13.1。两个架构的全新安装测试均通过。 |

**2026-12-26，v1.12.0 通过实机验收。** 已授权的 Mac 在线升级成功，屏幕录制、辅助功能、开机自启和锁屏输入四项授权均保留。远程控制和画面显示均正常。四项授权继承的结论来自[实机反馈](Permissions-Upgrade.zh-CN.md#实机验证)。自动化升级使用的临时账户未预先获得这四项授权。

| v1.12.0 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51909001607) | Apple 芯片版和 Intel 版均通过签名构建和原生验证。 |
| [8 项 CI 检查](https://github.com/doulongfei/silkdesk/actions/runs/51909001618) | 全部通过，包括 [318 项 macOS 主机测试和 5 项发布流程测试](https://github.com/doulongfei/silkdesk/actions/runs/51909001618/job/160489732060)及 [210 项 JavaScript 测试](https://github.com/doulongfei/silkdesk/actions/runs/51909001618/job/160489732094)。 |
| [后台服务连续性](https://github.com/doulongfei/silkdesk/actions/runs/51909001639) | macOS 15 和 26 的登录项及待批准场景共四组，全部通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51915273833) | Apple 芯片测试机分别从 [v1.11.0](https://github.com/doulongfei/silkdesk/actions/runs/51915273833/job/160509913787) 和 [Beta 2](https://github.com/doulongfei/silkdesk/actions/runs/51915273833/job/160509913750) 在线升级，重启后均确认运行 v1.12.0。两个架构的全新安装测试均通过。 |

**2026-12-26，v1.11.0 通过实机验收。** 已授权的 Mac 在线升级成功，屏幕录制、辅助功能、开机自启和锁屏输入四项授权均保留。远程控制和画面显示均正常。四项授权继承的结论来自[实机反馈](Permissions-Upgrade.zh-CN.md#实机验证)。公开包升级测试使用的临时账户未预先获得这四项授权。

| v1.11.0 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51818404005) | Apple 芯片版和 Intel 版均通过签名构建和原生验证。 |
| [8 项 CI 检查](https://github.com/doulongfei/silkdesk/actions/runs/51818403985) | 全部通过，包括 [309 项 macOS 主机测试和 5 项发布流程测试](https://github.com/doulongfei/silkdesk/actions/runs/51818403985/job/160199513826)及 [206 项 JavaScript 测试](https://github.com/doulongfei/silkdesk/actions/runs/51818403985/job/160199513840)。 |
| [后台服务连续性](https://github.com/doulongfei/silkdesk/actions/runs/51818403977) | macOS 15 和 26 的登录项及待批准场景共四组，全部通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51826882194) | Apple 芯片测试机分别从 [v1.10.1](https://github.com/doulongfei/silkdesk/actions/runs/51826882194/job/160226878583) 和 [Beta 2](https://github.com/doulongfei/silkdesk/actions/runs/51826882194/job/160226878637) 在线升级，重启后均确认运行 v1.11.0。两个架构的全新安装测试均通过。 |

**2026-12-26，v1.10.1 通过实机验收。** 已授权的 Mac 在线升级成功，屏幕录制、辅助功能、开机自启和锁屏输入四项授权均保留。主窗口布局和尺寸记忆均正常。四项授权继承的结论来自[实机反馈](Permissions-Upgrade.zh-CN.md#实机验证)。公开包升级测试使用的临时账户未预先获得这四项授权。

| v1.10.1 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51812234707) | Apple 芯片版和 Intel 版均通过签名构建和原生验证。 |
| [8 项 CI 检查](https://github.com/doulongfei/silkdesk/actions/runs/51812234780) | 全部通过，包括 [305 项 macOS 主机测试和 5 项发布流程测试](https://github.com/doulongfei/silkdesk/actions/runs/51812234780/job/160179837119)及 [204 项 JavaScript 测试](https://github.com/doulongfei/silkdesk/actions/runs/51812234780/job/160179837056)。 |
| [后台服务连续性](https://github.com/doulongfei/silkdesk/actions/runs/51812234703) | macOS 15 和 26 的登录项及待批准场景共四组，全部通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51813956017) | Apple 芯片测试机分别从 [v1.10.0](https://github.com/doulongfei/silkdesk/actions/runs/51813956017/job/160185685967) 和 [Beta 2](https://github.com/doulongfei/silkdesk/actions/runs/51813956017/job/160185685939) 在线升级，重启后均确认运行 v1.10.1。两个架构的全新安装测试均通过。 |

**2026-12-25，v1.10.0 通过实机验收。** 已授权 Mac 在线升级成功，屏幕录制、辅助功能、开机自启和锁屏输入四项授权均保留，浏览器控制端与被控 Mac 界面均正常。授权继承的结论来自[实机反馈](Permissions-Upgrade.zh-CN.md#实机验证)。以下自动化升级在临时账户执行，未预先授予这四项权限。

| v1.10.0 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51805420819) | Apple 芯片版与 Intel 版均通过原生安装和签名检查，与 v1.9.1 的签名要求兼容。 |
| [macOS 测试](https://github.com/doulongfei/silkdesk/actions/runs/51805420795/job/160158062575) | 303 项主机测试和 5 项发布流程测试通过。 |
| [浏览器测试](https://github.com/doulongfei/silkdesk/actions/runs/51805420795/job/160158062663) | 204 项 JavaScript 测试和 Chromium 冒烟测试通过。 |
| [后台服务连续性](https://github.com/doulongfei/silkdesk/actions/runs/51805420832) | macOS 15 和 26 的登录项及待批准场景共四组，全部通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51807406283/job/160164838323) | Apple 芯片测试机从 v1.9.1 在线升级，重启后确认运行 v1.10.0。 |

**2026-12-25，v1.9.1 通过实机验收。** 已授权 Mac 在线升级成功，屏幕录制、辅助功能、开机自启和锁屏输入均保留，浏览器控制端与被控 Mac 界面均正常。四项授权继承的结论来自[实机反馈](Permissions-Upgrade.zh-CN.md#实机验证)。公开包升级测试使用的临时账户未预先获得这四项授权。

| v1.9.1 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51799073667) | Apple 芯片版与 Intel 版均通过原生安装和签名检查。 |
| [macOS 测试](https://github.com/doulongfei/silkdesk/actions/runs/51799073684/job/160137867757) | 300 项测试通过，包括切换七个设置分类时窗口尺寸和位置不变、长设备名换行及网络地址宽度检查。 |
| [浏览器测试](https://github.com/doulongfei/silkdesk/actions/runs/51799073684/job/160137867889) | 204 项 JavaScript 测试和 Chromium 冒烟测试通过。 |
| [后台服务连续性](https://github.com/doulongfei/silkdesk/actions/runs/51799073709) | macOS 15 和 26 的登录项及待批准场景共四组，全部通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51800388821/job/160142292607) | Apple 芯片测试机从 v1.9.0 在线升级到 v1.9.1，重启后再次检查显示已是最新版本。 |

**2026-12-24，[v1.4.0](https://github.com/doulongfei/silkdesk/commit/3351daf1cb08f09af3ed8b50a0dd4ced893b59b4) 通过已授权 Mac 的实机验收。** Apple 芯片 Mac 从 v1.3.1 在线升级到 v1.4.0 后，屏幕录制、辅助功能、开机自启和锁屏输入均保留，未再出现「SilkDesk LAN」钥匙串授权提示，远程复制粘贴正常。详见[实机记录](Permissions-Upgrade.zh-CN.md#实机验证)与[网关密钥说明](#网关密钥的跨版本访问)。

| v1.4.0 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51609222239) | Apple 芯片版与 Intel 版均通过原生启动和签名检查。与各自的 v1.3.1 对比，主程序、网关和隐私屏组件的签名要求双向兼容，守护进程配置一致。 |
| [macOS 测试](https://github.com/doulongfei/silkdesk/actions/runs/51609222088/job/159517131959) | 268 项主机测试和 5 项发布测试通过，覆盖 PNG 读写、会话校验、多个文件夹并发下载及撤销访问。 |
| [浏览器测试](https://github.com/doulongfei/silkdesk/actions/runs/51609222088/job/159517131926) | 163 项 JavaScript 测试通过。Chromium 在模拟主机上验证了同步开关、富文本过滤和写入确认后只发送一次粘贴键。 |
| [服务状态与后台记录](https://github.com/doulongfei/silkdesk/actions/runs/51609222062) | macOS 15 和 26 上分别验证登录项已启用、后台服务待批准两种场景，四组均通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51611113172/job/159523916327) | Apple 芯片测试机从 v1.3.1 升至 v1.4.0，重新检查显示已是最新版本。临时账户未预先授予四项权限，权限继承和弹窗情况以实机记录为准。 |

v1.3.1 已验证从 v1.3.0 在线升级后四项权限均保留，未再出现「SilkDesk LAN」钥匙串授权提示。

| v1.3.1 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51599139886) | Apple 芯片和 Intel 均通过原生安装与启动检查。与各自的 v1.3.0 对比，主程序、网关和隐私屏组件的签名要求双向兼容，守护进程配置一致。 |
| [macOS 测试](https://github.com/doulongfei/silkdesk/actions/runs/51599139869/job/159483379665) | 266 项应用测试和 5 项发布测试通过。网关集成测试验证了迁移后可在不访问钥匙串的情况下用原证书恢复 HTTPS。 |
| [服务状态与后台记录](https://github.com/doulongfei/silkdesk/actions/runs/51599139929) | macOS 15 和 26 上分别验证登录项已启用、后台服务待批准两种场景，四组均通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51601432808/job/159491337315) | Apple 芯片测试机从 v1.3.0 升至 v1.3.1，重新检查显示已是最新版本。临时账户未预先授予四项权限，权限继承和弹窗情况以实机记录为准。 |

v1.3.0 已验证从 v1.2.0 在线升级后四项权限均保留，自动 HTTPS 存储密钥迁移成功，重启后未再出现钥匙串提示。

| v1.3.0 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51595988577) | Apple 芯片和 Intel 均通过原生安装与启动检查。与各自的 v1.2.0 对比，三个组件的签名要求双向兼容，守护进程配置一致。 |
| [macOS 测试](https://github.com/doulongfei/silkdesk/actions/runs/51595988575/job/159472836496) | 266 项测试和 5 项发布测试通过。覆盖临时钥匙串项目迁移、保留旧项目、校验证书和备份、只读诊断及恢复。 |
| [服务状态与后台记录](https://github.com/doulongfei/silkdesk/actions/runs/51595988719) | macOS 15 和 26 上分别检查登录项已启用、后台服务待批准两种场景，四组均通过。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51597734717/job/159479325787) | 在临时账户从 v1.2.0 升至 v1.3.0 后再次检查，显示已是最新版本。该账户没有预先授予四项权限，授权继承结论来自上述实机反馈。 |

v1.2.0 已验证四项授权继承。该版本升级时另有登录钥匙串提示，后续在 v1.3.0 完成存储密钥迁移。

| v1.2.0 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51580558783) | Apple 芯片和 Intel 均通过原生验证。Apple 芯片版与 v1.1.0 的三个组件签名要求双向兼容，守护进程配置逐字节相同。 |
| [macOS 测试](https://github.com/doulongfei/silkdesk/actions/runs/51580558609/job/159421391746) | 257 项测试通过，另有 5 项发布测试通过。 |
| [服务状态与后台记录](https://github.com/doulongfei/silkdesk/actions/runs/51580558642) | macOS 15 和 26 的登录项已启用、后台服务待批准两组场景均通过，包括新进程提前退出时的恢复及目录与服务记录核验。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51582418717/job/159428132108) | 从 v1.1.0 升至 v1.2.0，复查已是最新版本。临时账户升级前后均无 SilkDesk 后台记录，四项授权继承以实机反馈为准。 |

| v1.1.0 自动化记录 | 覆盖范围和结果 |
| --- | --- |
| [安装包与签名](https://github.com/doulongfei/silkdesk/actions/runs/51551100364) | 对照公开的 v1.0.2，三个组件的签名要求双向兼容，守护进程配置逐字节相同。 |
| [macOS 测试](https://github.com/doulongfei/silkdesk/actions/runs/51550430744/job/159321005782) | 252 项通过，涵盖首次注册、状态延迟、避免重复请求、目录标识保留以及校验或启动失败后的回退。 |
| [服务状态与后台记录](https://github.com/doulongfei/silkdesk/actions/runs/51550430370) | 在 macOS 15 和 26 上各验证两种场景。登录项已启用时记录保持 1 条，后台服务待批准时保持 3 条。各组升级前后的记录标识、应用目录标识及服务状态均一致。 |
| [公开包在线升级](https://github.com/doulongfei/silkdesk/actions/runs/51551264891/job/159324498468) | v1.0.2 在线升级至 v1.1.0，重启后再次检查显示已是最新版。临时账户升级前后均无 SilkDesk 后台记录，未覆盖已获批准的服务。 |

[服务测试脚本](../tests/macos/test-service-update.sh)仅在 GitHub 托管的临时 Mac 上使用独立测试身份和正式安装逻辑。上表中的条数只描述测试场景。后续回归应按同一身份比较升级前后的记录标识、数量和服务状态，避免按名称去重或清空系统记录。

在已授权设备上复核时，升级前后都从同一安装位置通过 macOS 打开应用，避免将终端直接启动的进程与系统启动的应用混在一起比较。先记录 `permissions` 的四项状态，再处理系统提示。原先关闭的服务应保持关闭，待批准的服务仍由用户或管理员决定。若有异常，保留版本号和状态变化，避免反复注册或全局重置权限。

## 网关密钥的跨版本访问

**迁移前的行为。** v1.1.0 和 v1.2.0 使用相同的[钥匙串读取逻辑](https://github.com/doulongfei/silkdesk/blob/v1.2.0/macos/Sources/TailRemote/GatewayCertificateManager.swift)。自动 HTTPS 通过 `kSecClassGenericPassword` 保存 32 字节的存储密钥，服务名为 `org.eu.doufei.silkdesk.gateway`，账户为网关身份 UUID。缓存只在当前进程内有效。新进程在匹配已批准网络后需要重新读取原项目。[网关协调器](../macos/Sources/TailRemote/GatewayCoordinator.swift)在常规启动时请求无交互读取，失败后暂停该轮自动重试。界面中的「修复 HTTPS」允许交互。`keychain-locked` 对应 `errSecInteractionNotAllowed`，单凭这个状态无法断定钥匙串已锁定。

**正式包对照。** 核对两个正式版的 arm64 更新 ZIP，主程序的签名证书和内嵌签名要求相同，均无 Team ID。主程序 CDHash 前缀从 `ed240435ba75` 变为 `89cddc26a8aa`。这是应用代码的标识，与网关根证书指纹和钥匙串项目编号无关。

**v1.2.0 弹窗的可能原因。** v1.2.0 沿用 [macOS 文件型钥匙串](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)。[Apple 公开的 securityd 实现](https://github.com/apple-oss-distributions/Security/blob/db15acbe6a7f257a859ad9a3bb86097bfe0679d9/securityd/src/clientid.cpp#L187-L288)会对无法归入已知签名类别的已签名程序使用 CDHash 区分访问分区。固定自签名证书能保持代码签名要求兼容，仍可能因新构建的 CDHash 改变而再次询问。实机反馈只确认升级时出现提示，尚未确认该项目此前的授权方式、钥匙串锁定状态及具体触发路径。参见[用户排查步骤](LAN-Gateway.zh-CN.md#lan-钥匙串访问)。

### v1.3.0 自动 HTTPS 存储密钥迁移

自 v1.3.0 起，SilkDesk 以[独立的本地密钥文件](LAN-Gateway.zh-CN.md#本地密钥文件)替代自动 HTTPS 对登录钥匙串的长期依赖。`GatewayKeyFile` 复用已有私有文件写入逻辑，以独占方式原子提交并读回核对。文件由用户权限保护，内容为原始密钥。`settings.json` 不包含此密钥，`local.key` 仍随进程退出删除。每个身份只在偏好设置中增加一个标记，用来区分未迁移和已丢失密钥的情况。

旧身份可在授权后继续使用原钥匙串密钥。网关核对原 CA、HTTPS 监听和备份后才提交迁移，保留旧项目用于回退。只读诊断不提交迁移。已迁移的密钥丢失、文件不安全或内容错误时，保留原数据，禁止自动生成替代密钥或更换根证书。

回归测试见 [GatewayKeyFileTests](../macos/Tests/HostHTTPServerTests/GatewayKeyFileTests.swift) 和 [Caddy 集成测试](../macos/Tests/HostHTTPServerTests/DirectShortTokenTests.swift)。请分别记录首次迁移和每次跨版本升级的结果，参见[网关实机记录](LAN-Gateway.zh-CN.md#lan-钥匙串访问)。

1. **首次迁移**。在被控 Mac 旁从 v1.2.0 在线更新，核对原根证书指纹和控制端信任状态。完成迁移后，完全退出再启动，确认自动 HTTPS 可用且不再请求旧密钥。
2. **迁移后跨版本升级**。保留网关身份、本地密钥和旧钥匙串项目，在同一台 Mac 上再次在线更新。核对四项权限、原 HTTPS 地址和指纹。升级后的第一次启动和完全退出再启动都应复用本地密钥。将此次结果单独记录，避免把同版本重启当作跨版本验证。

排查时仅记录状态和故障码，不要上传密钥或含有密钥的备份。

## 上游变更的人工审核

[Issue #1](https://github.com/doulongfei/silkdesk/issues/1) 涵盖的 105 个提交已审查，v1.12.0 选择性移植其中 21 个提交的相关改动。之后的 [f26fd49](https://github.com/LewisOrton/tailremote/commit/f26fd495fafb93035d0df947ee6b66746742189a) 只补充 Linux X11 文档，已审查并跳过。首次增量比较从该提交之后开始，见 [Issue #2](https://github.com/doulongfei/silkdesk/issues/2)。审查进度独立于 SilkDesk 发布版本及 Git 共同祖先。

1. 运行 `bash scripts/sync-upstream.sh --check` 预览，或查看机器人维护的「上游更新」Issue。无新增时不写 Issue。报告按文件路径统计模块，跨模块提交会分别计数。提交与文件各最多列 100 条，超出时查看完整比较链接。
2. 在评论中记录移植、已有等效实现或跳过的理由。需延期的功能单列待办并引用上游 SHA。对工作流、签名、下载域名和授权逻辑单独核对。需要移植时按功能修改并运行相关测试。
3. 确认连续一段提交均已处理后，手动更新 `maintenance/upstream.json` 的完整 40 位 `reviewedThrough`、审查日期 `reviewedAt` 和对应的 `silkdeskVersion`。只推进到实际审完的提交。即使整批跳过，也应提交进度，无需发布新版。
4. 进度进入主分支后再次预览。仍有新增时保留原 Issue，手动运行或等待下次定时任务刷新。全部处理完再关闭。关闭不会推进进度，同一起点误关后会重新打开。自动区域之外的备注和评论会保留。

若找不到截止提交，或该提交已不是上游最新提交的祖先，工作流会提示核对并停止。先核查上游历史和已审清单，再人工修正进度。禁止直接跳到最新提交。

## 官网与兼容入口

[SilkDesk 官网](https://silkdesk.doufei.eu.org/)是主要入口。[原有 Pages 地址](https://git.doufei.eu.org/silkdesk/)保留给既有链接和 Beta 1。不要直接撤下旧站或将整个旧域名重定向。两个入口都从仓库的 site 目录发布，安装文件仍由 GitHub Releases 提供。

Cloudflare Worker `silkdesk-site` 仅从旧站读取首页、图标和两份更新清单。它只允许 GET 与 HEAD，不转发访客查询参数、Cookie 或 Authorization。远控会话直接连接被控端，不使用官网域名。网站内容更新只需发布 Pages。修改 [Worker 源码](../infra/website/worker.mjs)时，先运行 `node --test infra/website/worker.test.mjs`，再用 [部署配置](../infra/website/metadata.json)单独部署 Worker，保持自定义域名绑定。仓库不保存 Cloudflare 访问凭据。
