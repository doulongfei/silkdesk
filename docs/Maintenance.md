# SilkDesk 维护指南

## 仓库与提交

日常开发只使用 [doulongfei/silkdesk](https://github.com/doulongfei/silkdesk)。保留 [原 fork](https://github.com/doulongfei/tailremote) 的历史用于比对。源代码基线为 245e217c，包含原作者 f35f2523 及后续 44 次提交。产品名称、Bundle ID、渠道、版本和更新验证公钥见 [brand/product.json](../brand/product.json)。内部 Swift Target、TailRTC、TailHTTP 及网关握手协议使用既有标识，减少上游合并范围。

上游追踪每天 01:17 UTC 运行，支持手动触发。检查 LewisOrton/tailremote 的 main。当共同祖先已是上游最新提交时直接退出。存在新提交则在单独分支尝试合并，冲突或上游改动 GitHub 工作流时提交 Issue。干净合并创建草稿 PR，不自动批准或合入。使用合并提交保留上游 ancestry。拒绝未审查的工作流和发布配置。使用只读测试作业验证 PR，发布任务只接受本仓库 main。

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

通过 Xcode 命令行工具、Python 3、Go 1.26.12、Node.js 和 esbuild 0.28.2 构建。Mbed TLS 由仓库脚本获取固定版本。以下为 Apple Silicon 开发构建，签名与公开发行版不同，避免覆盖已安装的应用。

```sh
./tailrtc/scripts/build_mbedtls_min.sh
python3 scripts/brand.py
ARCH=arm64 ./macos/build.sh --release
TAILREMOTE_SKIP_WEBRTC=1 swift test --package-path macos --filter HostHTTPServerTests
```

构建结果位于 macos/.build/SilkDesk.app。应用内置从源码编译的 Caddy 网关、隐私辅助程序及浏览器语言包。首次启动需要在本机配置权限。Windows 和 Linux 源码继续纳入构建检查，本期不发布相应二进制包。

## 签名、发布与回退

- SilkDesk macOS 在 GitHub 托管的 macOS 运行器构建。main 专用环境 silkdesk-signing 保存 PREVIEW_P12、PREVIEW_P12_PASSWORD 及 SILKDESK_UPDATE_KEY。前两项用于验证了证书指纹的临时钥匙串。最后一项仅用于签署更新元数据。源码库只保存证书摘要和公钥。
- macOS 签名使用固定自签名证书。构建、签名、DMG 挂载、升级包解压与验证分步进行。签名材料缺失或证书指纹不一致必须失败。未经 Apple 公证，不应将此包描述为 Developer ID 正式发行版。
- 只发布已验证的提交。先创建 GitHub Release，校验远端 DMG、ZIP 和签名清单，再发布 Pages。不要复用标签或覆盖已公开的二进制文件。README、应用内源码链接及发布标签需对应同一版源代码。
- 更新清单包含原始 JSON 的 Base64 字节与 Ed25519 签名。客户端使用 CryptoKit 验证签名、产品、渠道、版本与下载来源，再核对安装包摘要和代码签名。仅提供比本机版本新的候选包。正式版只接受正式通道及正式版本号。
- 按版本回退时先停止有问题的更新发布，保留已签名的旧包。手工在本机退出应用并重新安装经过验证的旧包，必要时重新授权。不得削弱签名校验或允许任意降级。

## 发布 macOS 正式版

1. 更新 `brand/product.json` 和 `brand/notes.json`，运行 `python3 scripts/brand.py`。提交版本改动后，确认同一 main 提交的 CI Checks、SilkDesk macOS 和 Verify macOS service continuity 全部成功。需要在 Intel 运行器交叉编译时，在提交消息中加入 `[cross-arm64]`。后续 Verify Apple Silicon installer 会独立检查原生启动与本机权限诊断。发布前把 `verify-arm64.yml` 的对照 ZIP 和 `pages.yml` 的 previous 对照 DMG 更新为上一正式版，固定各自的 SHA-256。原生验证会对比两版的签名要求和后台服务配置。
2. 从该次构建下载 `SilkDesk-macOS-arm64` 产物。核对运行编号、代码提交和 SHA-256，在解压目录的上一级执行 `EXPECTED_COMMIT=完整提交号 node scripts/sign-feed.mjs verify dist`。签名清单和两个包必须一致。仅测试权限继承时用手动构建的 pair 选项，这组镜像不用于发布。
3. 等待原生启动与签名兼容检查通过。审查后单独提交 `releases/approved-stable.json`。记录 `version`、40 位 `commit`、数字 `buildRun`、`dmgSHA256` 和以清单文件名为键的 `feedSHA256` 对象。摘要来自同一份 SHA256SUMS。工作流核对主分支、提交、测试及签名，使用原产物发布 GitHub Latest 并回读验证。发布作业没有签名密钥。
4. 在线确认 Release 的 DMG 和 ZIP 可下载，再把同一构建的 `stable.json`、`beta.json` 原样放入 `site/updates/`，更新首页版本号、下载链接及摘要。Beta 客户端仅接受签名内容标明 Beta 通道的清单。两份清单各自签名并指向同一个正式版 ZIP。Pages 部署前核对公开文件和签名，部署后从新旧域名回读，在临时 Mac 上验证正式版全新安装、上一正式版及 Beta 2 的在线升级。
5. 通过现有设备检查更新。在可现场操作的 Mac 上确认重启后的版本、录屏、辅助功能、HTTPS 和双屏切换，再扩大测试。证书或签名密钥遗失时，先停发更新，明确新的信任方式与人工重装步骤。

## 后台服务升级测试

`tests/macos/test-service-update.sh` 仅在 GitHub 托管的临时 Mac 上运行。它使用单独生成的测试身份和实际安装代码，在 macOS 15 与 26 分别验证登录项已启用、后台服务等待批准两种状态。测试会比较应用目录标识、服务状态、后台记录的标识和数量，并确认新版启动。不会调用重置命令，也不代替管理员批准。

官网部署后的在线测试使用公开安装包。临时账户若没有既有授权，日志会标注该项未覆盖。真实设备还需确认已批准的锁屏输入、登录自启和录屏。请记录重启后的原始状态再处理系统提示，避免覆盖现场。

## 上游变更的人工审核

每日检查相当于北京时间 09:17，GitHub 的任务队列可能延后运行。如果 PR 未触发自动测试，先对合并结果执行测试并检查输出。审查时尤其注意上游应用标识、下载域名、用户授权和签名相关脚本。同步工作流只创建草稿，不调用批准、自动合并或发布操作。冲突或工作流变动会保留对照链接供维护者处理。

## 官网与兼容入口

[SilkDesk 官网](https://silkdesk.doufei.eu.org/)是主要入口。[原有 Pages 地址](https://git.doufei.eu.org/silkdesk/)保留给既有链接和 Beta 1。不要直接撤下旧站或将整个旧域名重定向。两个入口都从仓库的 site 目录发布，安装文件仍由 GitHub Releases 提供。

Cloudflare Worker `silkdesk-site` 仅从旧站读取首页、图标和两份更新清单。它只允许 GET 与 HEAD，不转发访客查询参数、Cookie 或 Authorization。远控会话直接连接被控端，不使用官网域名。网站内容更新只需发布 Pages。修改 [Worker 源码](../infra/website/worker.mjs)时，先运行 `node --test infra/website/worker.test.mjs`，再用 [部署配置](../infra/website/metadata.json)单独部署 Worker，保持自定义域名绑定。仓库不保存 Cloudflare 访问凭据。
