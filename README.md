# PSChat

在 Windows PowerShell 5.1 或 PowerShell 7 里创建和加入聊天室。双方使用同一条命令，无需安装客户端或手动下载文件。

![同一间聊天室的两个真实 PowerShell 会话，左侧为房主，右侧为成员](docs/images/chat.png)

*实测会话回放。左侧为 Windows PowerShell 5.1，右侧为 PowerShell 7。图片由两个终端的实际输出并排渲染，使用示例昵称和对话，测试邀请已关闭。*

## 快速开始

房主和朋友都在 Windows 的 PowerShell 终端运行这条命令。它通过 is.gd 从 GitHub 读取并立即执行[固定版本的脚本](https://github.com/Lxkideis/PSChat/blob/a491133059c51fa44556740403313b1e7c30e944/src/powershell/PSChat.ps1)。请先核对拼写和来源，只执行你信任的代码。

```powershell
irm https://is.gd/psduo|iex
```

| 选项 | 操作 |
| --- | --- |
| **1 创建聊天室** | 按回车选择免审批，或输入 `2` 开启审批。输入昵称，等待显示六位邀请码，输入 `/copy` 复制后私发给朋友。 |
| **2 加入聊天室** | 输入六位数字，保留开头的零。免审批时直接进入，审批模式下请与房主核对申请编号。 |
| **Q 退出** | 回到 PowerShell。 |

聊天时，按回车发送，`/name 小林` 改名，`/clear` 清屏，`/q` 退出。看到 PowerShell 提示符后，输入的文字将被当作命令执行。

**不使用短链时**，双方可以改用 GitHub 直连命令。两种入口打开同一份脚本。

```powershell
irm https://raw.githubusercontent.com/Lxkideis/PSChat/a491133059c51fa44556740403313b1e7c30e944/src/powershell/PSChat.ps1|iex
```

## 谁能进房

- **默认免审批**。六位码有效期 30 分钟，知道或猜中有效码的人都能加入。房主输入 `/renew` 换码，`/close` 停用邀请。
- **需要审批**。通过私聊或电话核对 8 位申请编号，在 90 秒内输入 `/ok` 放行。多人同时申请时用 `/ok 申请编号`。
- 用 `/mode auto` 或 `/mode approve` 切换模式。切换会换码，已加入的成员可以继续聊天。六位码需要房主在线，停用六位码不会撤销长期密钥。请勿公开密钥和专属命令。

聊天通过 ntfy.sh 中转。双方需同时在线。脚本在本机加密消息，中转能看到网络地址、流量和六位码。此工具适合日常闲聊。

## 文档和源码

- [使用指南](docs/usage.md) · [开发、测试和打包](docs/development.md)
- [统一 PowerShell 脚本](src/powershell/PSChat.ps1) · [可选的 Windows 客户端](src/host)
- [构建脚本](scripts) · [联网测试](tests)
