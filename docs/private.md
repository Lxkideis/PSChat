# Cloudflare 私人中转

公开仓库提供客户端、Worker 源码与空访问名单。下载仓库或运行通用短命令不会连接维护者的 Cloudflare 账号。每位部署者使用自己的账号、随机生成的独立地址和访问名单。

## 日常使用

1. 部署者在自己的 Windows 账号启动新版 PSChat，确认菜单写着“私人云中转”，选择 `1` 建房。把六位邀请码通过聊天以外的渠道私发给对方。
2. 首次授权时，部署者在自己的房间输入 `/friend 1`，私发剪贴板中的整段授权。给下一位好友使用 `/friend 2`，依次类推，最多 16 个独立编号。记录好发给了谁。授权会留在剪贴板中，分享后请清理剪贴板和同步历史。
3. 好友首次启动后选 `A`，在隐藏输入框粘贴授权，回车验证。确认显示“私人云中转”，选 `2`，输入六位码。以后在同一台电脑、同一 Windows 用户下只需启动命令和六位码。好友也可以在这套中转上建房。
4. 房主用 `/stop` 结束游戏，成员用 `/stop` 退出本局。发送失败也会清除本地游戏状态。若房主的结束通知没能送达，恢复后由房主输入 `/sync`。退出整个聊天室用 `/q`。

同一份授权可重复导入。它相当于这套私人中转的钥匙。不要放进网址、命令行、公开短链、截图、工单或 GitHub。获得授权的人可以使用中转额度，转发给第三方也会生效。它与六位邀请码、长期房间密钥和 Cloudflare 账号登录相互独立。好友无法通过授权获取部署权限。敏感聊天请使用审批模式并另行确认身份。

## 部署自己的中转

需要 Windows、PowerShell 7、当前 Wrangler 支持的 Node.js 和 npm，以及已开通 Workers 的 Cloudflare 账号。首次使用时在 Cloudflare 控制台设置自己的 workers.dev 子域。无需为这个示例启用付费服务。

在项目根目录运行以下命令。登录时确认账号正确，优先只授予所需权限。

```powershell
npx.cmd --yes wrangler@4.176.2 login --scopes account:read user:read workers_scripts:write
.\scripts\Deploy-Private.ps1 -DryRun
.\scripts\Deploy-Private.ps1
.\tests\Test-Direct.ps1 -PrivateRelay
```

最后一条会使用你的私人中转测试临时房间、正确和错误的授权、免审批和手动审批以及向两名接收者转发数据。不会发送给现实联系人。脚本会在本机生成随机服务名和 17 个随机凭据，一个归部署者，其余分配给朋友。后续部署复用本机保存的服务名和名单。请使用相同的 Windows 用户与 Cloudflare 账号。

| 位置 | 内容 |
| --- | --- |
| `%LOCALAPPDATA%\PSChat\private.dpapi` | 当前用户的授权和服务地址 |
| `%LOCALAPPDATA%\PSChat\owner.dpapi` | 部署者的管理副本，含所有好友授权 |
| `relay/wrangler.json` | 可公开的空配置，直接部署默认拒绝所有请求 |
| `relay/deploy.private.json` | 自动生成和清理的部署配置，仅含随机服务名及授权指纹，已排除出 Git 和压缩包 |

前两个文件用当前 Windows 用户的数据保护机制保存。不要上传或转交文件。同一用户权限运行的程序可以解密，所以请只运行你信任的代码。普通好友需要更换中转时，用 `A` 导入新的授权覆盖旧配置。

## 撤销好友授权

例如，替换编号 3 的授权并重新部署。

```powershell
.\scripts\Deploy-Private.ps1 -Rotate 3
```

部署生效后旧密钥不能重新连接，已有连接在下次收发时检查。要重新授权，再用 `/friend 3` 私发替换后的授权。其他编号不变。对方已掌握的旧房间密钥不会随之改变，如有需要请新建聊天室。

## 额度和边界

Worker 先核对授权，再连接 Durable Object。每个话题独立转发，最多同时 64 条 WebSocket 连接，每个连接每 10 秒最多 60 条消息，每条最多 4096 字节。客户端使用加密的聊天消息，Worker 不写入聊天历史。断线不会补发。邀请通道会向中转暴露六位码。每个授权持有人都应可信。

免费方案仍有请求和计算时长配额。地址若泄漏，拒绝访问的请求也可能计入 Workers 用量。可以进一步在 [Cloudflare Access](https://developers.cloudflare.com/workers/configuration/routing/workers-dev/) 前置限制，不过当前客户端只发送 PSChat 授权，额外的 Access 策略需要相应的客户端认证支持。详见 [Durable Objects 计费](https://developers.cloudflare.com/durable-objects/platform/pricing/)。
