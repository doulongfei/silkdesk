# SilkDesk 维护指南

## 仓库与提交

日常开发只使用 [doulongfei/silkdesk](https://github.com/doulongfei/silkdesk)。保留 [原 fork](https://github.com/doulongfei/tailremote) 的历史用于比对。源代码基线为 245e217c，包含原作者 f35f2523 及后续 44 次提交。产品名称、Bundle ID、渠道、版本和更新验证公钥见 [brand/product.json](../brand/product.json)。内部 Swift Target、TailRTC、TailHTTP 及网关握手协议使用既有标识，减少上游合并范围。

上游追踪每天 01:17 UTC 运行，支持手动触发。检查 LewisOrton/tailremote 的 main。当共同祖先已是上游最新提交时直接退出。存在新提交则在单独分支尝试合并，冲突或上游改动 GitHub 工作流时提交 Issue。干净合并创建草稿 PR，不自动批准或合入。使用合并提交保留上游 ancestry。拒绝未审查的工作流和发布配置。使用只读测试作业验证 PR，发布任务只接受本仓库 main。

在带完整历史的本地工作区执行以下检查。

```sh
bash scripts/sync-upstream.sh --check
python3 scripts/brand.py --check
node --test tests/*.test.mjs
python3 scripts/minify-web.py --check web
python3 tests/web_smoke.py
```

浏览器测试需要 Chrome 或 Chromium。更新版本时先修改 brand 下的产品和发行说明，再运行生成器并提交生成结果。

## macOS 构建

通过 Xcode 命令行工具、Python 3、Go 1.26.12、Node.js 和 esbuild 0.28.2 构建。Mbed TLS 由仓库脚本获取固定版本。以下为 Apple Silicon 开发构建，签名与公开测试版不同，避免覆盖已安装的 Beta。

```sh
./tailrtc/scripts/build_mbedtls_min.sh
python3 scripts/brand.py
ARCH=arm64 ./macos/build.sh --release
TAILREMOTE_SKIP_WEBRTC=1 swift test --package-path macos --filter HostHTTPServerTests
```

构建结果位于 macos/.build/SilkDesk.app。应用内置从源码编译的 Caddy 网关、隐私辅助程序及浏览器语言包。首次启动需要在本机配置权限。Windows 和 Linux 源码继续纳入构建检查，本期不发布相应二进制包。

## 签名、发布与回退

- SilkDesk macOS Beta 在 GitHub 托管的 macOS 运行器构建。main 专用环境 silkdesk-signing 保存 PREVIEW_P12、PREVIEW_P12_PASSWORD 及 SILKDESK_UPDATE_KEY。前两项用于验证了证书指纹的临时钥匙串。最后一项仅用于签署更新元数据。源码库只保存证书摘要和公钥。
- macOS 签名使用固定自签名证书。构建、签名、DMG 挂载、升级包解压与验证分步进行。签名材料缺失或证书指纹不一致必须失败。未经 Apple 公证，不应将此包描述为 Developer ID 正式发行版。
- 只对已验证的提交发布 Beta。先创建 GitHub 预发布，校验远端 DMG、ZIP 和签名清单，再发布 Pages。不要复用标签或覆盖已公开的二进制文件。README、应用内源码链接及发布标签需对应同一版源代码。
- Beta 清单包含原始 JSON 的 Base64 字节与 Ed25519 签名。客户端使用 CryptoKit 验证签名、产品、渠道、版本与下载来源，再核对安装包摘要和代码签名。仅提供比本机版本新的候选包。稳定渠道没有发行版本时不提供下载。
- 按版本回退时先停止有问题的更新发布，保留已签名的旧包。手工在本机退出应用并重新安装经过验证的旧包，必要时重新授权。不得削弱签名校验或允许任意降级。
