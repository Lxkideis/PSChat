# PSChat

Windows 终端文字聊天室。房主运行 PSChat.exe，朋友用 Windows PowerShell 5.1 或 PowerShell 7 加入。双方需要同时在线。

## 加入聊天

1. 房主输入昵称，邀请码留空新建房间。连接后输入 `/invite`，私发生成的专属命令。
2. 朋友确认命令来自可信来源后，整行粘贴到 PowerShell，输入昵称。默认中转的新房间命令为 99 个字符。
3. 核对房间编号，回车发送，`/q` 退出。GitHub 无法访问时，房主可用 `/long` 获取完整脚本命令。

**专属命令含房间密钥，可能留在命令历史中。** 想单独输入邀请码时，向房主要 `/copy` 复制的邀请码，自己运行下面这条通用命令。它从 GitHub 获取并立即执行[指定版本的访客脚本](https://github.com/Lxkideis/PSChat/blob/ab1dad20bcf5b13dec5764b0c0034b98ee352fbf/j)，请先检查脚本并确认信任该来源。

```powershell
irm https://raw.githubusercontent.com/Lxkideis/PSChat/ab1dad20bcf/j|iex
```

## 隐私和限制

昵称和聊天文字在客户端加密，默认通过 ntfy.sh 中转。中转可见 IP、房间标识、时间及流量。程序请求关闭中转缓存，没有离线收件箱。房间采用共享密钥，持有者可以自行选择昵称。请勿公开邀请码、专属命令或聊天记录。此工具未经独立安全审计，适合日常闲聊。

## 从源码构建

在装有 .NET Framework 4.8 的 Windows 电脑上，进入项目目录运行 `.\Build.ps1`，然后启动 `.\PSChat.exe`。本仓库发布源码，编译产物不纳入版本控制。

`Export-Guest.ps1` 从 `Guest.ps1` 生成公开脚本 `j`。修改访客脚本后需要重新生成并发布，再更新启动链接的版本。测试请使用独立房间，`Test-Online.ps1` 需要 PowerShell 7，`Test-Guest.ps1` 可交互测试短命令、`-Prompt` 通用命令和 `-Inline` 备用命令。详见[使用说明](使用说明.txt)。
