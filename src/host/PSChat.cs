using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Globalization;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

internal static class PSChat
{
    const string Help = "/invite 短命令   /copy 六位码   /code 查看   /mode 模式   /renew 换码   /quit 退出";
    static volatile Gate gate;
    static string pin;
    static string server = "https://ntfy.sh";
    static Room room;
    static Relay relay;
    static string name;
    static readonly string session = Guid.NewGuid().ToString("N");
    static readonly HashSet<string> seen = new HashSet<string>();
    static readonly Queue<string> history = new Queue<string>();
    static readonly BlockingCollection<Tuple<string,string>> outgoing =
        new BlockingCollection<Tuple<string,string>>(24);
    static readonly object screen = new object();
    static bool interactive, editing;
    static string draft = "";
    static DateTime lastHello;

    static string Clean(string text)
    {
        // Do not let remote input move the cursor, issue terminal commands or reorder labels.
        return Regex.Replace(text, @"[\p{Cc}\p{Zl}\p{Zp}\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]", " ").Trim();
    }

    static void Wipe()
    {
        if (!editing) return;
        Console.Write("\r" + new string(' ', Math.Max(0, Console.WindowWidth - 1)) + "\r");
    }

    static void Draw()
    {
        if (!editing) return;
        // Keep a single input row, allowing two cells for each non-ASCII character.
        int roomLeft = Console.WindowWidth - 7;
        int start = draft.Length;
        while (start > 0)
        {
            roomLeft -= draft[start - 1] < 128 ? 1 : 2;
            if (roomLeft < 0) break;
            start--;
        }
        if (start < draft.Length && Char.IsLowSurrogate(draft[start])) start++;
        Console.ForegroundColor = ConsoleColor.Green;
        Console.Write(start > 0 ? "> ... " : "> ");
        Console.ResetColor();
        Console.Write(draft.Substring(start));
    }

    static void Print(string line, ConsoleColor color)
    {
        lock (screen)
        {
            Wipe();
            if (interactive) Console.ForegroundColor = color;
            Console.WriteLine(line);
            if (interactive) Console.ResetColor();
            Draw();
        }
    }

    static void Info(string line) { Print("  · " + line, ConsoleColor.Cyan); }
    static void Warn(string line) { Print("  ! " + line, ConsoleColor.Yellow); }
    static void Chat(string who, string text, bool mine)
    {
        Print(DateTime.Now.ToString("HH:mm") + "  " + who + "  >  " + text,
            mine ? ConsoleColor.Green : ConsoleColor.White);
    }

    static string ReadMessage()
    {
        if (!interactive) return Console.ReadLine();
        lock (screen) { editing = true; Draw(); }
        while (true)
        {
            var key = Console.ReadKey(true);
            lock (screen)
            {
                if (key.Key == ConsoleKey.Enter || key.KeyChar == '\r')
                {
                    Wipe();
                    editing = false;
                    var result = draft;
                    draft = "";
                    return result;
                }
                if (key.Key == ConsoleKey.Escape) draft = "";
                else if (key.Key == ConsoleKey.Backspace && draft.Length > 0)
                {
                    int[] elements = StringInfo.ParseCombiningCharacters(draft);
                    draft = draft.Substring(0, elements[elements.Length - 1]);
                }
                else if (!Char.IsControl(key.KeyChar))
                {
                    if (draft.Length >= 4096)
                    {
                        Warn("输入过长。按 Esc 清空，再拆成几条发送。");
                        continue;
                    }
                    draft += key.KeyChar;
                }
                else continue;
                // KeyAvailable can discard Alt-key records used for surrogate pairs in ConPTY.
                if (!Char.IsHighSurrogate(key.KeyChar)) { Wipe(); Draw(); }
            }
        }
    }

    static bool QueueSend(string kind, string text)
    {
        try { return outgoing.TryAdd(Tuple.Create(kind, text)); }
        catch (InvalidOperationException) { return false; }
    }

    static void SendLoop()
    {
        foreach (var msg in outgoing.GetConsumingEnumerable())
        {
            string raw = String.Join("\n", session, Guid.NewGuid().ToString("N"), msg.Item1, name, msg.Item2);
            string err = relay.Post(room.Seal(raw));
            if (err != null)
            {
                Warn(err + (msg.Item1 == "say" ? "，发送未确认：" + msg.Item2 : "，上线提示未确认。"));
            }
            else if (msg.Item1 == "say") Chat("我", msg.Item2, true);
        }
    }

    static void Receive(string wire)
    {
        var plain = room.Open(wire);
        if (plain == null) return;
        string[] p = plain.Split('\n');
        if (p.Length != 5 || p[0] == session || p[0].Length != 32 || p[1].Length != 32) return;
        if (!seen.Add(p[1])) return;
        history.Enqueue(p[1]);
        if (history.Count > 2048) seen.Remove(history.Dequeue());
        var who = Clean(p[3]);
        if (who.Length == 0 || who.Length > 24) return;
        if (who == name || who == "我") who += "（对方）";
        if (p[2] == "say") Chat(who, Clean(p[4]), false);
        else if (p[2] == "hello")
        {
            Info(who + " 加入了房间");
            if (gate != null && (DateTime.UtcNow - lastHello).TotalSeconds > 3)
            {
                lastHello = DateTime.UtcNow;
                QueueSend("here", p[0]);
            }
        }
        else if (p[2] == "here" && p[4] == session) Info(who + " 也在房间里");
    }

    static void Connected()
    {
        Info("已连接中转。好友上线后再发消息，绿色表示中转已接收。");
        QueueSend("hello", "");
    }

    static void CopyCode()
    {
        if (gate == null) { Info("请向房主索取当前邀请码。"); return; }
        if (!gate.Active) { gate.Show(); return; }
        try { Clipboard.SetText(pin); Info("六位邀请码已复制，请私下发给好友。"); }
        catch (Exception) { Warn("无法写入剪贴板。输入 /code 查看邀请码。"); }
    }

    static void StartGate(bool approval)
    {
        if (gate != null) gate.Stop();
        gate = new Gate(server, room, Info, approval, pin);
        pin = gate.Pin;
        gate.Start();
    }

    static bool ChooseMode()
    {
        while (true)
        {
            Console.WriteLine("  1  免审批（默认）  知道或猜中六位码即可加入，30 分钟有效");
            Console.WriteLine("  2  需要审批        核对后由房主输入 /ok 放行");
            Console.Write("  入房模式 [1/2] > ");
            string choice = Console.ReadLine();
            if (choice == null) return false;
            choice = choice.Trim();
            if (choice != "" && choice != "1" && choice != "2") continue;
            StartGate(choice == "2");
            return true;
        }
    }

    static void CopyLauncher()
    {
        try
        {
            Clipboard.SetText(Room.ShortLauncher);
            Info("已复制通用命令。先发送命令，再输入 /copy 私发六位邀请码。");
        }
        catch (Exception) { Warn("无法写入剪贴板。请复制下方命令，再用 /code 查看邀请码。"); }
        Print(Room.ShortLauncher, ConsoleColor.Cyan);
        Info("短链会跳转至 GitHub 并执行脚本。请核对拼写。用 /direct 可绕开短链。");
    }

    static void CopyCommand(bool inline)
    {
        try
        {
            string line = room.GuestCommand(server, inline);
            Clipboard.SetText(line);
            Info("已复制 " + line.Length + " 字符入房命令。私发给好友，粘贴到 PowerShell，回车后输入昵称。");
            if (!inline && server == "https://ntfy.sh")
                Info("命令从 GitHub 获取并运行访客脚本。若无法访问，请用 /long 复制备用命令。");
            Info("命令含房间密钥，可能留在剪贴板和命令历史中。");
        }
        catch (Exception) { Warn("无法写入剪贴板。输入 /command 显示整行命令，仅供私发。"); }
    }

    static bool Setup()
    {
        while (true)
        {
            Console.Write("  你的昵称 > ");
            string input = Console.ReadLine();
            if (input == null) return false;
            name = Clean(input);
            if (name.Length >= 1 && name.Length <= 24 && name != "我") break;
            Warn("请输入 1 到 24 个字符的昵称，避开“我”。");
        }
        while (true)
        {
            Console.Write("  输入六位邀请码或旧长码，直接回车新建房间 > ");
            string input = Console.ReadLine();
            if (input == null) return false;
            input = input.Trim();
            if (input == "")
            {
                room = Room.Create();
                break;
            }
            if (Regex.IsMatch(input, @"\A[0-9]{6}\z"))
            {
                room = Gate.Join(server, input, Info);
                if (room == null) { Warn("未能加入，请检查邀请码是否有效、房主是否在线。"); continue; }
                pin = input;
                break;
            }
            room = Room.Parse(input);
            if (room != null) break;
            Warn("请输入六位数字或完整的 PS2-、PS1- 长码。");
        }
        return true;
    }

    // Share the interactive client with the short link. Read this executable's
    // embedded UTF-8 source directly, without a network bootstrap or temp file.
    static int RunInteractive()
    {
        var shell = System.IO.Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        var start = new System.Diagnostics.ProcessStartInfo(shell);
        start.UseShellExecute = false;
        // pwsh can pass its own incompatible Security module to Windows PowerShell.
        // Limit this child process to the inbox modules shipped with its host.
        start.EnvironmentVariables["PSModulePath"] =
            System.IO.Path.Combine(System.IO.Path.GetDirectoryName(shell), "Modules");
        start.EnvironmentVariables["PSCHAT_EXE"] = typeof(PSChat).Assembly.Location;
        start.Arguments = "-NoProfile -Command \""
            + "Import-Module Microsoft.PowerShell.Security -ErrorAction Stop;"
            + "$assembly = [Reflection.Assembly]::LoadFile($env:PSCHAT_EXE);"
            + "$reader = [IO.StreamReader]::new($assembly.GetManifestResourceStream('Join.ps1'));"
            + "try { $source = $reader.ReadToEnd() } finally { $reader.Dispose() };"
            + "& ([scriptblock]::Create($source))\"";
        using (var client = System.Diagnostics.Process.Start(start))
        {
            client.WaitForExit();
            return client.ExitCode;
        }
    }

    [STAThread]
    static int Main(string[] args)
    {
        interactive = !Console.IsInputRedirected && !Console.IsOutputRedirected;
        if (interactive && args.Length == 0) return RunInteractive();
        if (args.Length == 1 && args[0] == "--classic") args = new string[0];
        if (Console.IsInputRedirected) Console.InputEncoding = new UTF8Encoding(false);
        Console.OutputEncoding = Console.IsOutputRedirected ? (Encoding)new UTF8Encoding(false) : Encoding.Unicode;
        if (args.Length != 0)
        {
            Uri uri;
            if (args.Length != 2 || args[0] != "--server" ||
                !Uri.TryCreate(args[1], UriKind.Absolute, out uri) || uri.Scheme != "https" ||
                uri.UserInfo != "" || uri.PathAndQuery != "/" || uri.Fragment != "")
            {
                Console.WriteLine("用法  .\\PSChat.exe  [--classic | --server https://ntfy.example.com]");
                return args.Length == 1 && args[0] == "--help" ? 0 : 1;
            }
            server = uri.GetLeftPart(UriPartial.Authority);
            if (!Regex.IsMatch(server, @"\Ahttps://[A-Za-z0-9.:\[\]-]+\z")) {
                Console.WriteLine("请使用 HTTPS 地址和 ASCII 域名。");
                return 1;
            }
        }
        Print("\n  PSChat   /   小窗聊天", ConsoleColor.Green);
        Info("通过 " + server + " 中转加密消息，仅在线接收。");
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
        ServicePointManager.DefaultConnectionLimit = 8;
        ServicePointManager.Expect100Continue = false;
        if (!Setup()) return 0;
        if (pin == null)
        {
            if (!ChooseMode()) return 0;
            Info(server == "https://ntfy.sh" ? "用 /invite 复制新版短命令，再用 /copy 私发六位邀请码。" : "使用相同中转的客户端可输入六位码；命令行访客请用 /long。");
        }
        Info(gate == null ? "回车发送，/quit 退出。" : Help);
        Info("正在连接房间 " + room.Topic.Substring(5, 6) + " …");
        relay = new Relay(server + "/" + room.Topic, Warn, Receive, Connected);
        var sender = new Thread(SendLoop) { IsBackground = true };
        sender.Start();
        new Thread(relay.Listen) { IsBackground = true }.Start();
        while (true)
        {
            var input = ReadMessage();
            if (input == null) break;
            string text = Clean(input);
            if (text == "") continue;
            if (text == "/quit" || text == "/q") break;
            if (text == "/help") {
                if (gate != null) { Info(Help); Info("/mode auto 免审批   /mode approve 需审批   /ok 批准   /close 停用六位码"); }
                Info("/clear 清屏   /quit 退出"); continue;
            }
            if (text == "/clear") { lock (screen) { if (interactive) Console.Clear(); } continue; }
            if (gate == null && text.StartsWith("/") && !text.StartsWith("//"))
            { Warn("请让房主管理邀请。输入 /help 查看可用命令。"); continue; }
            if (text == "/mode" || text == "/code")
            {
                gate.Show();
                if (text == "/mode") Info("/mode auto 免审批   /mode approve 需审批   切换会更换六位码。");
                continue;
            }
            if (text == "/mode auto" || text == "/mode approve" || text == "/renew")
            {
                bool approval = text == "/renew" ? gate.Approval : text == "/mode approve";
                if (text != "/renew" && gate.Active && approval == gate.Approval) gate.Show();
                else { StartGate(approval); Info("旧码已停用，正在生成新邀请码…"); }
                continue;
            }
            if (text == "/close") { gate.Stop(); Info("六位码已停用，现有聊天不受影响。"); continue; }
            if (text == "/invite" && server == "https://ntfy.sh") { CopyLauncher(); continue; }
            if (text == "/invite" || text == "/direct" || text == "/long") { CopyCommand(text == "/long"); continue; }
            if (text == "/launcher" && server == "https://ntfy.sh") { Print(Room.ShortLauncher, ConsoleColor.Cyan); continue; }
            if (text == "/github" && server == "https://ntfy.sh") { Print(Room.Launcher, ConsoleColor.Cyan); continue; }
            if (text == "/inline") { Print(room.GuestCommand(server, true), ConsoleColor.Yellow); continue; }
            if (text == "/command") { Print(room.GuestCommand(server), ConsoleColor.Yellow); continue; }
            if (text == "/copy") { CopyCode(); continue; }
            if (text == "/key") { Info("长期密钥（可直接入房，请保密）  " + room.Invite); continue; }
            if (text == "/ok" || text.StartsWith("/ok "))
            {
                if (!gate.Active || !gate.Approval) Warn("当前没有开启审批。");
                else gate.Allow(text.Substring(3).Trim().ToUpperInvariant());
                continue;
            }
            if (text.StartsWith("//")) text = text.Substring(1);
            else if (text.StartsWith("/")) { Warn("未知命令。输入 /help 查看，发斜杠请用 // 开头。"); continue; }
            if (text.Contains(room.Secret) || text.Contains(room.Topic) || text == pin) { Warn("请通过其他私密渠道分享邀请。"); continue; }
            if (Encoding.UTF8.GetByteCount(text) > 2600)
            {
                Warn("单条消息最多 2600 个 UTF-8 字节，请拆开发送。");
                if (interactive) draft = text;
                continue;
            }
            if (!relay.Online || !QueueSend("say", text))
            {
                Warn("尚未连上或发送队列已满，消息未发出。请稍后按回车重试。");
                if (interactive) draft = text;
            }
        }
        if (gate != null) gate.Stop();
        outgoing.CompleteAdding();
        if (!sender.Join(5000)) Warn("仍有发送结果未确认。");
        Info("已退出房间。");
        return 0;
    }
}
