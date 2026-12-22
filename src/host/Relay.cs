using System;
using System.IO;
using System.Net;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text;
using System.Threading;

internal sealed class Relay
{
    [DataContract]
    sealed class Notice
    {
        [DataMember(Name="event")] public string Kind { get; set; }
        [DataMember(Name="message")] public string Message { get; set; }
    }

    readonly string url;
    readonly Action<string> log, receive;
    readonly Action connected;
    internal volatile bool Online;
    volatile bool stopped;
    volatile HttpWebRequest subscription;

    internal void Stop()
    {
        stopped = true;
        Online = false;
        var current = subscription;
        if (current != null) current.Abort();
    }

    internal Relay(string url, Action<string> log, Action<string> receive, Action connected)
    {
        this.url = url;
        this.log = log;
        this.receive = receive;
        this.connected = connected;
    }

    static HttpWebRequest Request(string address)
    {
        var req = (HttpWebRequest)WebRequest.Create(address);
        req.UserAgent = "PSChat/1.0";
        req.AllowAutoRedirect = false;
        req.Timeout = 15000;
        req.ReadWriteTimeout = 15000;
        return req;
    }

    static string Reason(Exception ex)
    {
        var err = ex as WebException;
        if (err == null) return "连接中断";
        using (var res = err.Response as HttpWebResponse)
        {
            if (res == null) return "网络异常 (" + err.Status + ")";
            if ((int)res.StatusCode == 429) return "中转服务已限流，请稍后再试";
            return "中转服务返回 HTTP " + (int)res.StatusCode;
        }
    }

    internal string Post(string encrypted)
    {
        try
        {
            var req = Request(url);
            req.Method = "POST";
            req.ContentType = "text/plain";
            req.Headers["X-Cache"] = "no";
            req.Headers["X-Firebase"] = "no";
            byte[] data = Encoding.ASCII.GetBytes(encrypted);
            req.ContentLength = data.Length;
            using (var stream = req.GetRequestStream()) stream.Write(data, 0, data.Length);
            using (var res = (HttpWebResponse)req.GetResponse())
            {
                if (res.StatusCode != HttpStatusCode.OK) return "中转服务未确认";
                using (var reader = new StreamReader(res.GetResponseStream()))
                {
                    var notice = Decode(reader.ReadLine());
                    if (notice == null || notice.Kind != "message" || notice.Message != encrypted)
                        return "中转回复异常";
                }
            }
            return null;
        }
        catch (Exception ex) { return Reason(ex); }
    }

    static Notice Decode(string line)
    {
        if (String.IsNullOrEmpty(line) || line.Length > 16384) return null;
        var serializer = new DataContractJsonSerializer(typeof(Notice));
        using (var buffer = new MemoryStream(Encoding.UTF8.GetBytes(line)))
            return (Notice)serializer.ReadObject(buffer);
    }

    internal void Exchange(string request, Action sent, Func<string,bool> accept)
    {
        var req = Request(url + "/json");
        req.ReadWriteTimeout = 100000;
        try
        {
            using (var res = (HttpWebResponse)req.GetResponse())
            using (var reader = new StreamReader(res.GetResponseStream(), Encoding.UTF8))
            using (var deadline = new Timer(_ => req.Abort(), null, 95000, Timeout.Infinite))
            {
                if (res.StatusCode != HttpStatusCode.OK || Decode(reader.ReadLine()).Kind != "open") return;
                string err = Post(request);
                if (err != null) { log(err); return; }
                sent();
                string line;
                while ((line = reader.ReadLine()) != null)
                {
                    var n = Decode(line);
                    if (n != null && n.Kind == "message" && accept(n.Message)) return;
                }
            }
        }
        catch (Exception ex) { log("申请未完成：" + Reason(ex)); }
    }

    internal void Listen()
    {
        int delay = 2;
        while (!stopped)
        {
            try
            {
                var req = Request(url + "/json");
                subscription = req;
                if (stopped) return;
                req.ReadWriteTimeout = 100000;
                using (var res = (HttpWebResponse)req.GetResponse())
                using (var reader = new StreamReader(res.GetResponseStream(), Encoding.UTF8))
                {
                    if (res.StatusCode != HttpStatusCode.OK) throw new IOException();
                    string line;
                    while ((line = reader.ReadLine()) != null)
                    {
                        var n = Decode(line);
                        if (n == null) continue;
                        if (n.Kind == "open")
                        {
                            delay = 2;
                            Online = true;
                            connected();
                        }
                        else if (n.Kind == "message" && Online) receive(n.Message);
                    }
                    throw new EndOfStreamException();
                }
            }
            catch (Exception ex)
            {
                Online = false;
                if (stopped) return;
                log(Reason(ex) + "，" + delay + " 秒后重连。断线期间可能漏收消息。");
                Thread.Sleep(delay * 1000);
                delay = Math.Min(60, delay * 2);
            }
        }
    }
}
