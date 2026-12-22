using System;
using System.Collections.Generic;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

// A public six-digit rendezvous is only an address. No chat key is derived from it.
internal sealed class Gate
{
    internal readonly string Pin;
    internal readonly bool Approval;
    internal string Mode { get { return Approval ? "需要审批" : "免审批"; } }
    internal bool Active { get { return !closed && DateTime.UtcNow < until; } }
    volatile bool closed;
    readonly DateTime until;
    Timer expiry;
    readonly Dictionary<string,DateTime> recent = new Dictionary<string,DateTime>();
    readonly Relay channel;
    readonly Room room;
    readonly Action<string> log;
    readonly Dictionary<string,Request> pending = new Dictionary<string,Request>();
    sealed class Request
    {
        internal byte[] Modulus;
        internal DateTime Until;
    }

    static string Generate()
    {
        byte[] bytes = new byte[4];
        uint n;
        using (var rng = RandomNumberGenerator.Create())
        {
            do { rng.GetBytes(bytes); n = BitConverter.ToUInt32(bytes, 0); } while (n >= 4294000000u);
        }
        return (n % 1000000u).ToString("D6", CultureInfo.InvariantCulture);
    }

    static string Address(string server, string pin) { return server + "/pschat-door-v1-" + pin; }
    static string Fingerprint(byte[] modulus)
    {
        using (var h = SHA256.Create()) return BitConverter.ToString(h.ComputeHash(modulus), 0, 4).Replace("-", "");
    }

    internal Gate(string server, Room room, Action<string> log, bool approval, string previous)
    {
        do { Pin = Generate(); } while (Pin == previous);
        Approval = approval;
        until = approval ? DateTime.MaxValue : DateTime.UtcNow.AddMinutes(30);
        this.room = room;
        this.log = log;
        channel = new Relay(Address(server, Pin), msg => log("邀请通道：" + msg), Receive, Show);
    }

    internal void Show()
    {
        if (!Active) { log("六位码已停用。输入 /renew 生成新码。"); return; }
        log("六位邀请码  " + Pin + "   " + Mode + (Approval ? "，房主在线时有效。" :
            "，有效至 " + until.ToLocalTime().ToString("HH:mm:ss") + "。知道或猜中此码即可加入。"));
    }

    internal void Start()
    {
        if (!Approval) expiry = new Timer(_ => {
            if (closed) return;
            Stop();
            log("免审批邀请码已过期，现有聊天不受影响。输入 /renew 生成新码。");
        }, null, 30 * 60 * 1000, Timeout.Infinite);
        new Thread(channel.Listen) { IsBackground = true }.Start();
    }

    internal void Stop()
    {
        closed = true;
        if (expiry != null) expiry.Dispose();
        channel.Stop();
        lock (pending) pending.Clear();
    }

    void Expire()
    {
        foreach (var id in new List<string>(pending.Keys))
            if (pending[id].Until <= DateTime.UtcNow) pending.Remove(id);
    }

    void Receive(string wire)
    {
        if (!Active || wire == null || wire.Length != 349 || !wire.StartsWith("ask1.", StringComparison.Ordinal)) return;
        byte[] key;
        try { key = Convert.FromBase64String(wire.Substring(5)); }
        catch (FormatException) { return; }
        if (key.Length != 256 || key[0] < 128 || (key[255] & 1) == 0) return;
        string id = Fingerprint(key);
        lock (pending)
        {
            Expire();
            foreach (var previous in new List<string>(recent.Keys))
                if (recent[previous] <= DateTime.UtcNow) recent.Remove(previous);
            if (!Active || recent.ContainsKey(id) || recent.Count >= 24 || pending.Count >= 12) return;
            recent.Add(id, DateTime.UtcNow.AddSeconds(90));
            pending.Add(id, new Request { Modulus = key, Until = DateTime.UtcNow.AddSeconds(90) });
        }
        if (!Approval) { Allow(id); return; }
        log("入房申请 " + id + "。请和朋友核对这 8 位，确认一致后输入 /ok，多人时用 /ok " + id + "。不认识请忽略。");
        string error = channel.Post("wait1." + id);
        if (error != null && Active) log("审批提示发送失败：" + error);
    }

    internal void Allow(string id)
    {
        Request request;
        lock (pending)
        {
            if (!Active) return;
            Expire();
            if (id.Length == 0 && pending.Count == 1)
                foreach (string candidate in pending.Keys) id = candidate;
            if (!pending.TryGetValue(id, out request))
            {
                log(pending.Count == 0 ? "没有有效申请，请让朋友重新申请。" : "请用 /ok 加空格和对应的 8 位核对码。");
                return;
            }
            pending.Remove(id);
        }
        try
        {
            using (var rsa = new RSACng())
            {
                rsa.ImportParameters(new RSAParameters { Modulus = request.Modulus, Exponent = new byte[] {1,0,1} });
                var cipher = rsa.Encrypt(Encoding.ASCII.GetBytes(room.Invite), RSAEncryptionPadding.OaepSHA256);
                if (!Active) return;
                string err = channel.Post("give1." + id + "." + Convert.ToBase64String(cipher));
                if (err != null) log("邀请回复未确认：" + err);
                else if (Approval) log("已批准 " + id + "。");
            }
        }
        catch (CryptographicException) { log("申请无效，请让朋友重新申请。"); }
    }

    internal static Room Join(string server, string pin, Action<string> log)
    {
        using (var rsa = new RSACng(2048))
        {
            byte[] key = rsa.ExportParameters(false).Modulus;
            string id = Fingerprint(key);
            string prefix = "give1." + id + ".";
            Room result = null;
            string url = Address(server, pin);
            var relay = new Relay(url, log, null, null);
            relay.Exchange("ask1." + Convert.ToBase64String(key), () =>
                log("正在加入房间…"), wire => {
                if (wire == "wait1." + id) log("核对码 " + id + "，请告诉房主核对后输入 /ok，等待最多 90 秒。");
                if (wire == null || !wire.StartsWith(prefix, StringComparison.Ordinal)) return false;
                try
                {
                    byte[] clear = rsa.Decrypt(Convert.FromBase64String(wire.Substring(prefix.Length)), RSAEncryptionPadding.OaepSHA256);
                    result = Room.Parse(Encoding.ASCII.GetString(clear));
                    return result != null;
                }
                catch (CryptographicException) { return false; }
                catch (FormatException) { return false; }
            });
            return result;
        }
    }
}
