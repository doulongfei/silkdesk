# Windows HTTP/1.1 接口测试

这组测试通过 Python 的 TCP 套接字访问 `tv::serve(test=true)` 和实际路由，直接构造并检查 HTTP 字节流。每个用例启动独立进程，使用系统分配的回环端口、独立网页样本、传输目录、内存直连配置和鉴权限流状态。直连监听器也只绑定回环地址。

## 运行方法

准备 Python 3 和 [Windows 构建环境](../../windows/README.md)，在仓库根目录用 PowerShell 执行。

```powershell
.\windows\build.ps1 -Architecture x64 -HttpTests
$launcher = Join-Path $env:LOCALAPPDATA 'SilkDeskBuild\build-x64\Release\silkdesk-http-test.exe'
python tests/windows/test_http_contract.py --host "$launcher"
```

`--host` 接受测试程序的绝对路径。省略参数时，脚本查找旧构建目录 `%LOCALAPPDATA%\SilkDeskBuild-tailrtc\build-x64\Release`。无需额外的 Python 包、浏览器或屏幕采集会话。

## 覆盖范围

| 模块 | 检查内容 |
| --- | --- |
| 连接与请求 | 分段请求头、大小写、连续连接、HEAD 响应边界、Expect/Continue、合并请求和 20 个并发混合请求 |
| 上传与下载 | 空文件、定长和分块传输、逐字节比对、文件名冲突与清理、长 UTF-8 文件名、下载阻塞和文件句柄释放 |
| 异常退出 | 部分数据写入后发生 FIN、RST、分块提前结束或格式错误时的资源清理 |
| 访问控制 | Host、Origin、转发头、Funnel、直连初始化、授权 Cookie 与轮换、文件令牌、限流和配置切换、回退及停用 |
| 静态文件与接口 | MIME 类型、HEAD 长度、路径边界、请求体大小、无效 JSON 和不完整的消息帧 |

拒绝 Expect 请求时应立即返回最终响应。遇到语义不清的消息帧或拒绝后仍有未读请求体时，连接应关闭。无填充的连续请求用于确认提前读入的字节能保留到下一个请求。

## 测试隔离

- 使用 `SO_EXCLUSIVEADDRUSE` 独占预留端口。启动器通过标准输入配合关闭，超时只终止本次测试进程，不操作已安装的 SilkDesk 服务。
- `HostTestOptions` 只在测试模式生效。它允许覆盖网页目录和本地端口、读取实际绑定端口、隔离文件传输并在内存中修改 `/api/direct`。
- 独立传输目录绕开系统已知文件夹和正式剪贴板文件清理，并为样本 `文件 café.png` 配置固定测试令牌 `known`。测试不改动用户剪贴板。
- 本组测试使用回环监听，不能验证生产环境 SYSTEM 身份的 tailscaled 对端检查。

[返回项目首页](../../README.md)
