# SilkDesk Windows 被控端

> 当前从 Windows 控制 Mac，直接使用 Chrome 打开 Mac 给出的地址即可。[查看键盘设置](../docs/Chrome-LAN.zh-CN.md)。本目录供构建 Windows **被控端**的开发者使用，当前 Beta 只发布 Mac 安装包。

## 在 Windows 上运行

在已登录的桌面会话中运行 `SilkDesk.exe`。可通过系统托盘打开原生 Win32 面板或退出。使用 Tailscale 时，请确认主机已加入相应网络并开启 HTTPS。也可在可信网络选择 LAN / VPN。用另一台设备的浏览器访问面板给出的地址。

## 从源码构建

准备 PowerShell、CMake 3.24 以上版本、Visual Studio 2022 C++ 生成工具和 Windows 10 或 11 SDK。无需安装完整 IDE。在仓库根目录执行以下命令。

```powershell
.\windows\build.ps1 -Architecture x64
```

脚本构建传输依赖，将结果写入 `%LOCALAPPDATA%\SilkDeskBuild\build-x64\Release`。使用 `-Cache` 可以更换构建目录。发布工具可另外生成安装程序或便携压缩包。

## 画面、声音和显示器

- **采集**　优先使用桌面复制 API。Windows 10 1903 及以上版本提供 Windows Graphics Capture 窗口或显示器采集备用路径。
- **编码**　通过 Media Foundation 探测低延迟硬件编码器。验证通过后可在 H.264 和 HEVC 之间选择。当采集所在显卡无法及时完成编码时，代码会检查其他适配器。缺少硬件 HEVC 时使用 H.264，必要时改用软件编码。Windows N 版本需具备相应媒体组件。
- **传输**　使用仓库内的 [TailRTC](../tailrtc/README.md)，通过 WASAPI 回环采集系统声音并用 TailOpus 编码。无需安装 MSYS2、MinGW 或 FFmpeg。
- **显示器**　可以选择物理分辨率或匹配控制端像素尺寸，保留当前 DPI 缩放。点恢复可还原原始模式，最后一个控制端关闭后有 3 秒宽限期。虚拟屏功能需单独安装虚拟显示驱动，安装引导会校验下载摘要。

## 验证

```powershell
.\windows\build.ps1 -Architecture x64 -UnitTests -HttpTests
ctest --test-dir "$env:LOCALAPPDATA\SilkDeskBuild\build-x64" -C Release --output-on-failure
python tests/windows/test_http_contract.py --host "$env:LOCALAPPDATA\SilkDeskBuild\build-x64\Release\silkdesk-http-test.exe"
```

单元测试也可用 `-Tests` 启用。[HTTP 接口测试说明](../tests/windows/README.md)介绍了测试环境和覆盖范围。需要交互桌面的原生面板测试见 [windows_ui_smoke.ps1](../tests/gui/windows_ui_smoke.ps1)。

[返回项目首页](../README.md)
