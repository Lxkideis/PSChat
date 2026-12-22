# 构建与测试

在 Windows 10 或 11 上使用 .NET Framework 4.8，从仓库根目录运行命令。工具使用系统自带的 C# 编译器，运行聊天客户端无需安装 .NET SDK。

## 直接运行 PowerShell 版

在两个独立终端中分别运行下方命令。显式指定 UTF-8 可兼容 Windows PowerShell 5.1。请先检查本地源码。

```powershell
Get-Content -Raw -Encoding UTF8 .\src\powershell\PSChat.ps1 | Invoke-Expression
```

一个窗口选 1 创建，另一个选 2 输入六位码。测试时先用免审批模式收发中文消息，再由房主输入 `/mode approve`，用新码重新加入并核对编号。README 中的展示图来自两份真实的 PowerShell 伪终端会话，用 xterm.js 解析实际终端输出后并排渲染。示例对话不包含个人聊天记录或邀请码。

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
| [PSChat.ps1](../src/powershell/PSChat.ps1) | 统一的建房和入房脚本，也是备用长命令的来源 |

## 离线测试

在 PowerShell 中运行 `.\tests\Test-Social.ps1`。测试直接读取客户端中的名单和游戏函数，用内存消息检查同名区分、改名、掉线超时、手动核对、名单分包、中途观战、越界输入、过期回合和抢答唯一赢家。还会检查海龟汤指定主持人、编号回复、汤底揭晓、身份限制以及题库重洗。无需联网，不会占用中转额度。

默认交互式 exe 使用内嵌的 PowerShell 客户端。`--classic`、`--server` 和重定向输入输出时使用原 C# 客户端。聊天、名单与游戏共用消息通道。房主保存数字游戏答案和出手顺序，广播公开局面，并通过每回合的随机编号过滤过期操作。成员共享房间密钥，无法保证其他成员不会伪造消息。

新增的 24 点测试会核对 100 组随机牌和对应解法，另测分数、非法表达式、除零、抢答判定及两位玩家的猜词视角。游戏测试不会建立真实网络连接。

运行 `.\tests\Test-Direct.ps1` 会临时在 127.0.0.1 的 TCP 37621 端口启动同一套直连转发器。先验证免审批和手动审批的六位码密钥交接，再连续转发 300 条数据并逐条核对两位接收者的顺序。测试结束自动关闭，不占用公共额度。

## 私人 WebSocket 中转

[部署说明](private.md)涵盖新建与更换授权。用 `node --test tests/worker.test.mjs` 检查空名单、未授权请求、房间隔离入口、无效消息和撤销逻辑。使用模拟对象，不需要账号。用 `.\tests\Test-Direct.ps1 -PrivateRelay` 在自己的云中转上测试 WebSocket 和两种审批流程。仅使用本机已加密的授权，不输出授权。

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

第一条使用本地 PowerShell 源码。两条带 `-Prompt` 的命令会测试短链，最后两条分别测试专属命令和备用长命令。六位码由测试脚本自动填写。进入房间后输入 `/name Guest`，若先询问昵称则填写 `Guest`。发送一条测试消息，确认收到 `echo OK` 后输入 `/q`。

## 更新统一入口

1. 编辑 `src/powershell/PSChat.ps1`，保留内嵌段的起止注释。编译时整份文件作为资源嵌入 exe。生成备用命令时只取标记之间的内容。
2. 构建并运行本地访客与备用命令测试。公开访客脚本后，用指向完整提交 ID 的 GitHub 原始文件地址核对内容。
3. 为新版本创建独立短链，同时更新 `Room.cs`、访客测试及说明中的链接。旧短链指向旧提交，不会随主分支变化。
4. 重新构建，验证两个入房模式及线上入口，运行打包脚本。不要提交邀请码、聊天记录或本地编译产物。
