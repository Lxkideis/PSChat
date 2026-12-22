# PSChat

Windows 终端文字聊天室。房主运行 PSChat.exe，朋友用 Windows PowerShell 5.1 或 PowerShell 7 加入。双方需要同时在线。

## 加入聊天

1. 房主输入昵称，邀请码留空新建房间。连接后用 `/invite` 复制短命令，发给朋友。再输入 `/copy` 单独复制并私发邀请码。
2. 朋友在 PowerShell 里运行下方 27 个字符的命令，再按提示粘贴邀请码、输入昵称。
3. 核对房间编号，回车发送，`/q` 退出。

**请核对拼写和来源。** `irm` 跟随 is.gd 短链获取脚本，`iex` 立即执行返回内容。请先核对[预期的访客脚本](https://github.com/Lxkideis/PSChat/blob/ab1dad20bcf5b13dec5764b0c0034b98ee352fbf/j)，只在信任短链服务和脚本来源时运行。短链不含邀请码。

```powershell
irm https://is.gd/pssay|iex
```

房主也可以用 `/github` 查看不经过短链的 GitHub 直连命令，或用 `/direct` 复制含密钥的专属命令，朋友只需输入昵称。专属命令可能留在命令历史中，请仅私发。GitHub 无法访问或使用自定义中转时，用 `/long` 获取完整脚本命令。

## 隐私和限制

昵称和聊天文字在客户端加密，默认通过 ntfy.sh 中转。中转可见 IP、房间标识、时间及流量。程序请求关闭中转缓存，没有离线收件箱。房间采用共享密钥，持有者可以自行选择昵称。请勿公开邀请码、专属命令或聊天记录。此工具未经独立安全审计，适合日常闲聊。

## 从源码构建

在装有 .NET Framework 4.8 的 Windows 电脑上，进入项目目录运行 `.\Build.ps1`，然后启动 `.\PSChat.exe`。本仓库发布源码，编译产物不纳入版本控制。

`Export-Guest.ps1` 从 `Guest.ps1` 生成公开脚本 `j`。修改访客脚本后需要重新生成并发布，再更新启动链接和短链。测试请使用独立房间，`Test-Online.ps1` 需要 PowerShell 7，`Test-Guest.ps1` 可交互测试专属命令、`-Prompt` 短命令和 `-Inline` 备用命令。详见[使用说明](使用说明.txt)。
