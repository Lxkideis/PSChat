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

    internal Gate(string server, Room room, Action<string> log)
    {
        Pin = Generate();
        this.room = room;
        this.log = log;
        channel = new Relay(Address(server, Pin), msg => log("邀请通道：" + msg), Receive,
            () => log("六位邀请码  " + Pin + "   本窗口在线时有效。用 /copy 复制。"));
    }

    internal void Start() { new Thread(channel.Listen) { IsBackground = true }.Start(); }

    void Expire()
    {
        foreach (var id in new List<string>(pending.Keys))
            if (pending[id].Until <= DateTime.UtcNow) pending.Remove(id);
    }

    void Receive(string wire)
    {
        if (wire == null || wire.Length != 349 || !wire.StartsWith("ask1.", StringComparison.Ordinal)) return;
        byte[] key;
        try { key = Convert.FromBase64String(wire.Substring(5)); }
        catch (FormatException) { return; }
        if (key.Length != 256 || key[0] < 128 || (key[255] & 1) == 0) return;
        string id = Fingerprint(key);
        lock (pending)
        {
            Expire();
            if (pending.ContainsKey(id) || pending.Count >= 12) return;
            pending.Add(id, new Request { Modulus = key, Until = DateTime.UtcNow.AddSeconds(90) });
        }
        log("入房申请 " + id + "。请和朋友核对这 8 位，确认一致后输入 /ok，多人时用 /ok " + id + "。不认识请忽略。");
    }

    internal void Allow(string id)
    {
        Request request;
        lock (pending)
        {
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
                string err = channel.Post("give1." + id + "." + Convert.ToBase64String(cipher));
                log(err == null ? "已批准 " + id + "，请核对双方房间编号。" : "批准未确认：" + err);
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
                log("核对码 " + id + "，请告诉房主核对后输入 /ok，等待最多 90 秒。"), wire => {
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
