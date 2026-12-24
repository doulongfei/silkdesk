# TailRTC 传输核心

TailRTC 是 [Lewis Orton](https://lewiso.com/about) 为 [TailRemote](https://github.com/LewisOrton/tailremote) 开发的 C11 WebRTC 主机端引擎。SilkDesk 沿用这套传输核心，让 Mac、Windows 和 Linux 被控端把桌面画面与系统声音发给浏览器，并接收键鼠输入和剪贴板数据。

## 在远程桌面中的职责

| 数据 | 处理方式 |
| --- | --- |
| 建立会话 | 解析 SDP 和 BUNDLE，使用双栈 ICE / STUN 建立传输，通过 DTLS 协商 SRTP |
| 桌面画面 | 接收平台编码器输出的 H.264 或 HEVC，按 RTP 分包发送。编码可使用 VideoToolbox、Media Foundation、NVENC 或 VA-API |
| 系统声音 | 通过优先音频队列发送 Opus。macOS 使用 AudioToolbox，Windows 与 Linux 使用 TailOpus |
| 键鼠和剪贴板 | 通过 SCTP、DCEP 建立可靠有序的数据通道，支持消息分片与重传 |
| 弱网处理 | 通过 NACK、RTX、PLI / FIR 和 TWCC 反馈处理丢包、关键帧请求与码率调整，使用发送节奏控制减少突发 |
| 网络边界 | 按主机选择的访问模式约束传输。仅 Tailscale 模式由引擎检查候选地址，局域网直连遵循主机的网络配置 |

这个模块面向点对点远程桌面。它不提供视频会议混流、TURN 中继、远端视频解码、麦克风回声消除或通用的双向音视频客户端。

## 源码导航

| 入口 | 适合从这里了解 |
| --- | --- |
| [公共接口](include/tailrtc.h) | Swift、C++ 和 C 调用的跨平台接口 |
| [会话](src/tailrtc.c) · [传输](src/tailrtc_transport.c) · [发送](src/tailrtc_send.c) | 会话生命周期、UDP 收发与调度 |
| [SDP 解析](src/sdp.c) · [应答](src/sdp_answer.c) · [ICE 与 STUN](src/ice_stun.c) | 浏览器协商与连通性检查 |
| [Mbed TLS](src/dtls.c) · [OpenSSL](src/dtls_openssl.c) · [SRTP](src/srtp_wrap.c) | 两种后端及媒体包保护 |
| [RTP 与 RTCP](src/rtp_rtcp.c) · [带宽估计](src/bwe.c) | 封包、接收端反馈与码率调整 |
| [SCTP](src/sctp.c) · [数据通道](src/sctp_data.c) · [缓冲区](src/slab.c) | 消息传递和发送队列 |

## 构建与验证

需要 CMake 3.16 以上版本和 C11 编译器。从仓库根目录运行以下命令。默认使用 Mbed TLS 3，也可切换为系统 OpenSSL 3。

**Mbed TLS 调试构建**

```sh
./tailrtc/scripts/build_mbedtls_min.sh
cmake -S tailrtc -B /tmp/tailrtc-dbg -DCMAKE_BUILD_TYPE=Debug -DTAILRTC_ENABLE_SANITIZERS=ON
cmake --build /tmp/tailrtc-dbg --parallel
UBSAN_OPTIONS=halt_on_error=1 ctest --test-dir /tmp/tailrtc-dbg --output-on-failure
```

**OpenSSL 3 发布构建**

```sh
cmake -S tailrtc -B /tmp/tailrtc-rel -DCMAKE_BUILD_TYPE=Release -DTAILRTC_CRYPTO_BACKEND=openssl
cmake --build /tmp/tailrtc-rel --parallel
ctest --test-dir /tmp/tailrtc-rel --output-on-failure
```

[测试目录](tests/)覆盖 SDP、STUN、RTP 分包、DTLS / SRTP、带宽估计、网络波动、SCTP、会话与双栈传输。

## 如何解读历史测试

[上游的原始对照结果](https://github.com/LewisOrton/tailremote/blob/f35f2523b973c085f096e1505306072e11428e99/tailrtc/README.md)记录了 Apple M3 Pro 上的 4K60、1440p120、模拟丢包与带宽变化等场景。它们用于了解传输引擎在特定条件下的表现。SilkDesk 的实际帧率、延迟和安装包大小还受采集路径、硬件编码器、网络、浏览器及内置网关影响。

[返回 SilkDesk 首页](../README.md) · [GNU AGPL v3](../LICENSE) · [第三方许可](../THIRD_PARTY_LICENSES.md)
