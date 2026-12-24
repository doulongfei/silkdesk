# SilkDesk Linux 被控端

> 本目录提供 Wayland 被控端的开发源码。当前公开 Beta 只提供 Apple 芯片 Mac 安装包。Linux 构建通过不代表所有显卡、桌面环境和发行版组合都经过了实机验证。

Linux 被控端采用 C11，使用 Wayland 或桌面门户采集屏幕并接收输入。通过 PipeWire 采集系统声音，可使用 NVENC、VA-API 硬件编码或 x264、OpenH264 软件编码。还提供原生控制面板、剪贴板同步、阻止休眠和局域网唤醒。

## 桌面环境

| 环境 | 采集与输入 | 虚拟显示器 |
| --- | --- | --- |
| Hyprland、Sway | Wayland 和 wlroots 协议 | 通过合成器管理，支持显示器唤醒 |
| GNOME Wayland | 桌面门户与 PipeWire | 需在本机授权并保持会话解锁，可跟随控制端调整尺寸 |
| KDE Plasma 6 Wayland | 桌面门户与 PipeWire | 虚拟屏需 Plasma 6.5 以上版本，实时调整尺寸需 6.8 以上版本，需本机授权 |

其他合成器需要支持桌面门户的 ScreenCast、RemoteDesktop 和 PipeWire，或对应的 wlroots 屏幕复制、虚拟指针与键盘协议。具体表现依赖桌面环境和驱动。当前不支持 X11 会话。

## 从源码构建

准备 CMake 3.20 以上版本、Ninja、pkg-config、C11 编译器、OpenSSL 3、Wayland 开发文件、`wayland-protocols` 和 `wayland-scanner`。在仓库根目录执行。

```sh
cmake -S linux -B linux/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=ON
cmake --build linux/build
ctest --test-dir linux/build --output-on-failure
```

按需安装以下组件，发行版之间的包名可能不同。

| 功能 | 相关依赖 |
| --- | --- |
| 系统音频和门户采集 | `libpipewire-0.3-dev`、PipeWire |
| 桌面门户 | `libsystemd-dev`、`xdg-desktop-portal` 和桌面对应的后端 |
| 虚拟屏输入与剪贴板 | `libei-dev`、`libxkbcommon`、`wl-clipboard` |

## 安装本地构建的软件包

下面的命令需要先取得与系统和架构匹配的本地构建产物。安装前请核对文件来源和实际名称。

**Arch Linux / Omarchy（x86_64）**

```sh
sudo pacman -U ./silkdesk-*.pkg.tar.zst
```

**Ubuntu 24.04 及以上版本或 Debian（amd64 / arm64）**

```sh
sudo apt install ./silkdesk_*_"$(dpkg --print-architecture)".deb
```

在图形桌面会话中启动当前用户的服务。

```sh
systemctl --user enable --now silkdesk-host.service
silkdesk status
```

运行 `silkdesk` 打开控制面板。使用 Tailscale 时先在[管理控制台](https://login.tailscale.com/admin/dns)启用 HTTPS，也可在可信网络切换至 LAN / VPN。请使用主机显示的地址连接。

[返回项目首页](../README.md) · [反馈发行版或桌面环境问题](https://github.com/doulongfei/silkdesk/issues)
