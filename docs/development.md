# 构建与测试

在 Windows 10 或 11 上使用 .NET Framework 4.8，从仓库根目录运行命令。工具使用系统自带的 C# 编译器，运行聊天客户端无需安装 .NET SDK。

## 编译与打包

```powershell
.\scripts\Build.ps1
.\PSChat.exe
```

运行 `.\scripts\Package.ps1` 会重新编译并生成 `PSChat.zip`，其中包含客户端、源码、说明和测试。两份本地构建产物均由 Git 忽略。程序没有代码签名。

## 项目结构

| 路径 | 职责 |
| --- | --- |
| [PSChat.cs](../src/host/PSChat.cs) | 终端输入、消息和房间命令 |
| [Gate.cs](../src/host/Gate.cs) | 六位码、时限、审批和密钥分发 |
| [Relay.cs](../src/host/Relay.cs) | 中转服务的订阅、发布和连接管理 |
| [Room.cs](../src/host/Room.cs) | 房间密钥、消息封装和访客命令生成 |
| [Join.ps1](../src/guest/Join.ps1) | 独立访客脚本，也是备用长命令的来源 |

## 联网测试

测试会创建临时房间、启动本机客户端并使用 ntfy.sh 的消息额度。仅在合成测试房间运行。审批测试会自动批准测试请求。

用 PowerShell 7 运行以下测试。第一条验证四个客户端在切换模式、关闭邀请和换码后仍能群聊。第二条验证建房时直接选择审批模式。

```powershell
.\tests\Test-Online.ps1 -Count 4 -SwitchMode
.\tests\Test-Online.ps1 -Approve
```

在 Windows PowerShell 5.1 或 PowerShell 7 的交互终端用以下命令分别测试访客入口。

```powershell
.\tests\Test-Guest.ps1 -LocalGuest
.\tests\Test-Guest.ps1 -Prompt
.\tests\Test-Guest.ps1 -Prompt -Approve
.\tests\Test-Guest.ps1
.\tests\Test-Guest.ps1 -Inline
```

前一条使用本地访客源码。两条带 `-Prompt` 的命令会测试短链，最后两条分别测试专属命令和备用长命令。六位码由测试脚本自动填写。进入房间后输入 `/name Guest`，若先询问昵称则填写 `Guest`。发送一条测试消息，确认收到 `echo OK` 后输入 `/q`。

## 更新访客版本

1. 编辑 `src/guest/Join.ps1`，保留内嵌段的起止注释。编译时整份文件作为资源嵌入 exe。生成备用命令时只取标记之间的内容。
2. 构建并运行本地访客与备用命令测试。公开访客脚本后，用指向完整提交 ID 的 GitHub 原始文件地址核对内容。
3. 为新版本创建独立短链，同时更新 `Room.cs`、访客测试及说明中的链接。旧短链指向旧提交，不会随主分支变化。
4. 重新构建，验证两个入房模式及线上入口，运行打包脚本。不要提交邀请码、聊天记录或本地编译产物。
