# PSChat

在 Windows 终端里和朋友聊天。房主可以用六位码开放房间，也可以逐个批准访客。朋友只需要 Windows PowerShell 5.1 或 PowerShell 7。

## 房主建房

1. [从源码构建](#从源码构建)后，运行 `PSChat.exe`，输入昵称，在邀请码处直接回车。
2. 选择入房模式。按回车使用免审批模式，输入 `2` 开启审批。
3. 等待显示六位邀请码。输入 `/invite` 复制访客命令，输入 `/copy` 复制六位码，分别私发给朋友。

| 入房方式 | 朋友输入六位码后 | 有效期 |
| --- | --- | --- |
| 免审批（默认） | 自动进入，分配临时昵称 | 30 分钟，房主需在线 |
| 需要审批 | 双方核对屏幕上的申请编号，房主输入 `/ok` | 房主在线期间有效，每次申请等待 90 秒 |

在聊天中输入 `/mode auto` 或 `/mode approve` 切换。切换模式会换码。输入 `/renew` 主动换码，`/close` 停用六位码。现有成员可以继续聊天。

## 朋友加入

确认来源可信后，将以下命令输入 PowerShell。它经 is.gd 跳转到 GitHub，立即执行下载的[访客脚本](https://github.com/Lxkideis/PSChat/blob/60d19c1dedaa42c497f72dacd0ae00a9eddafcc8/src/guest/Join.ps1)。如不使用短链，向房主要 `/github` 显示的直连命令。

```powershell
irm https://is.gd/psgo6|iex
```

输入六位数字，保留开头的零。看到“已加入房间”后，回车发送，`/name 小林` 改名，`/q` 退出。请用本页的新版入口，旧版会显示不同的入房提示。

**请私发邀请码。** 免审批模式下，知道或猜中有效六位码的人都能加入。短码可能重号，中转服务能看到它。长期密钥和专属命令可以直接进入房间。切换模式、关闭邀请和换码都不会撤销已发出的长期密钥。若有陌生人进入，请新建房间。

[命令、隐私与常见问题](docs/usage.md) · [构建与测试](docs/development.md)

## 从源码构建

在装有 .NET Framework 4.8 的 Windows 10 或 11 上，在仓库根目录的 PowerShell 中运行以下命令。

```powershell
.\scripts\Build.ps1
.\PSChat.exe
```

## 文件导航

| 目录 | 内容 |
| --- | --- |
| [src/host](src/host) | 终端客户端、房间密钥、六位码和网络中转 |
| [src/guest](src/guest) | PowerShell 访客脚本，同时用于生成备用命令 |
| [scripts](scripts) | 编译和打包 |
| [tests](tests) | 多客户端和访客交互测试 |
| [docs](docs) | 使用指南和开发说明 |
