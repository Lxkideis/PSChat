# PSChat for Windows PowerShell 5.1 and PowerShell 7.
# The room secret is passed locally by the invitation, never in a URL.
& {
    param($secret)
    $ErrorActionPreference = 'Stop'
    function Url64([byte[]]$bytes) {
        [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+','-').Replace('/','_')
    }
    function DeriveKey([string]$label) {
        $hmac.ComputeHash([Text.Encoding]::ASCII.GetBytes("PSChat/v1/$label"))
    }
    function RandomBytes([int]$length) {
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        $bytes = [byte[]]::new($length)
        try { $rng.GetBytes($bytes); return ,$bytes } finally { $rng.Dispose() }
    }
    # Optional, host-bound line relay. Only two active topics, no disk storage.
    function PrivateAddress($ipText) {
        if ($ipText -notmatch '^[0-9]{1,3}(\.[0-9]{1,3}){3}$') { return $false }
        $ip = $ipText -as [Net.IPAddress]
        if (!$ip -or $ip.ToString() -ne $ipText) { return $false }
        $b = $ip.GetAddressBytes()
        return ($b[0] -in 10,127 -or ($b[0] -eq 192 -and $b[1] -eq 168) -or
            ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or
            ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127))
    }
    function StartHub($ipText,$roomTopic) {
        $state = [hashtable]::Synchronized(@{running=$true;room=$roomTopic;door=''})
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Parse($ipText),37621)
        $listener.ExclusiveAddressUse = $true
        $listener.Start(32)
        $worker = [PowerShell]::Create()
        $loop = {
            param($server,$state)
            $ErrorActionPreference='Stop'
            $clients = [Collections.ArrayList]::new()
            $bytes = [byte[]]::new(8192)
            $ascii = [Text.Encoding]::ASCII
            function DropPeer($c) {
                $c.socket.Close()
                $clients.Remove($c)
            }
            function WriteFrame($c,$frame) {
                $data=$ascii.GetBytes($frame+[char]10)
                $c.stream.Write($data,0,$data.Length)
            }
            try {
                while ($state.running) {
                    if ($server.Pending()) {
                        $socket=$server.AcceptTcpClient()
                        if ($clients.Count -ge 64) { $socket.Close() }
                        else {
                            $socket.SendTimeout=800
                            $socket.NoDelay=$true
                            $null=$clients.Add(@{socket=$socket;stream=$socket.GetStream();topic='';buffer='';since=[DateTime]::UtcNow})
                        }
                    }
                    foreach ($c in $clients.ToArray()) {
                        try {
                            if (!$c.topic -and ([DateTime]::UtcNow-$c.since).TotalSeconds -gt 10) { DropPeer $c; continue }
                            if ($c.topic -and $c.topic -cnotin $state.room,$state.door) { DropPeer $c; continue }
                            if (!$c.socket.Client.Poll(0,[Net.Sockets.SelectMode]::SelectRead)) { continue }
                            $n=$c.stream.Read($bytes,0,$bytes.Length)
                            if (!$n) { DropPeer $c; continue }
                            $c.buffer+=$ascii.GetString($bytes,0,$n)
                            while (($e=$c.buffer.IndexOf([char]10)) -ge 0) {
                                $frame=$c.buffer.Substring(0,$e).TrimEnd([char]13)
                                $c.buffer=$c.buffer.Substring($e+1)
                                if (!$c.topic) {
                                    if (!$frame -or $frame -cnotin $state.room,$state.door) { throw 'No such room' }
                                    $c.topic=$frame
                                    WriteFrame $c '{"event":"open"}'
                                    continue
                                }
                                if ($frame.Length -gt 4096 -or $frame -cnotmatch '^[A-Za-z0-9.+/=]{12,}$') { throw 'Bad frame' }
                                $json='{"event":"message","message":"'+$frame+'"}'
                                foreach ($other in $clients.ToArray()) {
                                    if ($other.topic -ceq $c.topic -and $other.socket -ne $c.socket) {
                                        try { WriteFrame $other $json } catch { DropPeer $other }
                                    }
                                }
                            }
                            if ($c.buffer.Length -gt 4096) { DropPeer $c }
                        } catch { DropPeer $c }
                    }
                    [Threading.Thread]::Sleep(12)
                }
            } finally {
                foreach ($c in $clients.ToArray()) { $c.socket.Close() }
                $server.Stop()
            }
        }
        try {
            $null=$worker.AddScript($loop.ToString()).AddArgument($listener).AddArgument($state)
            return @{state=$state;listener=$listener;worker=$worker;task=$worker.BeginInvoke()}
        } catch { $listener.Stop(); $worker.Dispose(); throw }
    }
    function StopHub($hub) {
        if (!$hub) { return }
        $hub.state.running=$false
        try { $null=$hub.worker.EndInvoke($hub.task) }
        finally { $hub.listener.Stop(); $hub.worker.Dispose() }
    }
    # Private relay settings live only in the current Windows user's profile.
    function ReadPrivateFile($path) {
        $value=ConvertTo-SecureString ([IO.File]::ReadAllText($path))
        try { return [Net.NetworkCredential]::new('',$value).Password | ConvertFrom-Json }
        finally { $value.Dispose() }
    }
    function CheckProfile($profileData) {
        return ($profileData.site -cmatch '^[a-z0-9-]{1,63}\.[a-z0-9-]{1,63}\.workers\.dev$' -and $profileData.key -cmatch '^[A-Za-z0-9_-]{43}$')
    }
    function ImportPrivate($text) {
        if ($text -cnotmatch '^PSCF1\|([^|]+)\|([A-Za-z0-9_-]{43})$') { throw 'invalid ticket' }
        $p=@{site=$Matches[1];key=$Matches[2]}
        if (!(CheckProfile $p)) { throw 'invalid profile' }
        $check=Invoke-WebRequest -UseBasicParsing -Uri ("https://"+$p.site+'/verify') -Headers @{'X-PSChat-Key'=$p.key} -TimeoutSec 12 -MaximumRedirection 0
        if ($check.StatusCode -ne 204) { throw 'unverified' }
        $null=[IO.Directory]::CreateDirectory($settings)
        $v=ConvertTo-SecureString ($p|ConvertTo-Json -Compress) -AsPlainText -Force
        try { [IO.File]::WriteAllText($profilePath,(ConvertFrom-SecureString $v)) }
        finally { $v.Dispose() }
        return $p
    }
    function CopyFriend([int]$slot) {
        try {
            $config=ReadPrivateFile (Join-Path $settings 'owner.dpapi')
            if (!$cloud -or $config.site -cne $cloud.site -or $config.keys[0] -cne $cloud.key) { throw 'owner only' }
            if ($slot -lt 1 -or $slot -ge $config.keys.Count) { return "可用编号 1–$($config.keys.Count-1)" }
            Set-Clipboard -Value ("PSCF1|"+$config.site+'|'+$config.keys[$slot])
            return "已复制好友 $slot 的私人授权，请单独私发。对方首次启动后选 A 导入，勿公开。"
        } catch { return '请在部署者的电脑上使用 /friend 编号。' }
    }
    function NextPacket($link) {
        if (!$link.ws) { return $link.reader.ReadLineAsync() }
        return $link.ws.ReceiveAsync([ArraySegment[byte]]::new($link.bytes,$link.offset,$link.bytes.Length-$link.offset),[Threading.CancellationToken]::None)
    }
    function FinishPacket($link,$task) {
        $part=$task.GetAwaiter().GetResult()
        if (!$link.ws) { return $part }
        $limit=[DateTime]::UtcNow.AddSeconds(10)
        while ($true) {
            if ($part.MessageType -ne [Net.WebSockets.WebSocketMessageType]::Text) { throw 'WebSocket closed' }
            $link.offset+=$part.Count
            if ($part.EndOfMessage) {
                $line=[Text.Encoding]::UTF8.GetString($link.bytes,0,$link.offset)
                $link.offset=0
                return $line
            }
            if ($link.offset -ge $link.bytes.Length -or [DateTime]::UtcNow -gt $limit) { throw 'Invalid frame' }
            $more=NextPacket $link
            if (!$more.Wait(5000)) { throw 'Frame timeout' }
            $part=$more.GetAwaiter().GetResult()
        }
    }
    function SendSocket($link,[string]$packet) {
        $deadline=[Threading.CancellationTokenSource]::new(8000)
        try {
            $buf=[ArraySegment[byte]]::new([Text.Encoding]::UTF8.GetBytes($packet))
            $task=$link.ws.SendAsync($buf,[Net.WebSockets.WebSocketMessageType]::Text,$true,$deadline.Token)
            [void]$task.GetAwaiter().GetResult()
        } finally { $deadline.Dispose() }
    }
    function OpenSocket($link,$endpoint) {
        $link.ws=[Net.WebSockets.ClientWebSocket]::new()
        $link.ws.Options.SetRequestHeader('X-PSChat-Key',$cloud.key)
        $link.bytes=[byte[]]::new(8192)
        $link.offset=0
        $deadline=[Threading.CancellationTokenSource]::new(15000)
        try { [void]$link.ws.ConnectAsync([uri]$endpoint,$deadline.Token).GetAwaiter().GetResult() }
        finally { $deadline.Dispose() }
        $opening=NextPacket $link
        if (!$opening.Wait(10000) -or ((FinishPacket $link $opening) | ConvertFrom-Json).event -ne 'open') { throw '订阅失败' }
    }
    function OpenLink([string]$endpoint) {
        $link=@{}
        try {
            if ($endpoint.StartsWith('wss://')) {
                if (!$cloud -or ([uri]$endpoint).Host -cne $cloud.site) { throw 'Invalid relay' }
                OpenSocket $link $endpoint
                return $link
            }
            if ($endpoint.StartsWith('tcp://')) {
                $uri=[uri]$endpoint
                $link.socket=[Net.Sockets.TcpClient]::new()
                if (!$link.socket.ConnectAsync($uri.Host,$uri.Port).Wait(7000)) { throw '连接超时' }
                $link.socket.NoDelay=$true
                $link.socket.SendTimeout=5000
                $stream=$link.socket.GetStream()
                $link.writer=[IO.StreamWriter]::new($stream,[Text.Encoding]::ASCII)
                $link.writer.AutoFlush=$true
                $link.writer.WriteLine($uri.AbsolutePath.TrimStart('/'))
            } else {
                $link.web=[Net.WebRequest]::Create($endpoint+'/json')
                $link.web.AllowAutoRedirect=$false
                $link.web.Timeout=15000
                $stream=$link.web.GetResponse().GetResponseStream()
            }
            $link.reader=[IO.StreamReader]::new($stream)
            $opening=$link.reader.ReadLineAsync()
            if (!$opening.Wait(10000) -or ($opening.Result | ConvertFrom-Json).event -ne 'open') { throw '订阅失败' }
            return $link
        } catch { CloseLink $link; throw }
    }
    function CloseLink($link) {
        if ($link.ws) { $link.ws.Dispose() }
        if ($link.socket) { $link.socket.Close() }
        if ($link.web) { $link.web.Abort() }
        if ($link.reader) { $link.reader.Dispose() }
    }
    $cloud=$null
    $settings=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PSChat'
    $profilePath=Join-Path $settings 'private.dpapi'
    $relayBase='https://ntfy.sh'
    $hub=$null
    $privateIP=''
    function CloseGate {
        if ($gate.request) {
            CloseLink $gate.request
            $gate.request = $null
            if ($hub) { $hub.state.door='' }
        }
        $gate.reader = $null
        $gate.read = $null
        $gate.pending = @{}
        $gate.recent = @{}
    }
    function ShowGate {
        if (!$gate.request) { return '六位码已停用，输入 /renew 重新开启。' }
        $mode = if ($gate.manual) { '需要审批' } else { '免审批 · 有效至 '+$gate.until.ToString('HH:mm') }
        "六位邀请码  $($gate.pin)  ·  $mode"
    }
    function OpenGate([bool]$approval) {
        CloseGate
        $gate.manual = $approval
        do {
            $n = [uint64][BitConverter]::ToUInt32((RandomBytes 4),0)
            $candidate = ($n % 1000000).ToString('D6',[Globalization.CultureInfo]::InvariantCulture)
        } while ($n -ge 4294000000L -or $candidate -eq $gate.pin)
        $gate.pin = $candidate
        $gate.url = "$relayBase/pschat-door-v1-$candidate"
        $gate.until = if ($approval) { [DateTime]::MaxValue } else { [DateTime]::Now.AddMinutes(30) }
        try {
            if ($hub) { $hub.state.door="pschat-door-v1-$candidate" }
            $gate.request = OpenLink $gate.url
            $gate.reader = $gate.request.reader
            $gate.read = NextPacket $gate.request
            ShowGate
        } catch {
            CloseGate
            '邀请通道未连上，请用 /renew 重试。'
        }
    }
    function SendGate([string]$packet) {
        if ($gate.request.ws) { SendSocket $gate.request $packet; return }
        if ($gate.request.writer) { $gate.request.writer.WriteLine($packet); return }
        $headers = @{'X-Cache'='no';'X-Firebase'='no'}
        $r = Invoke-RestMethod -UseBasicParsing -Uri $gate.url -Method Post -Body $packet -Headers $headers -MaximumRedirection 0 -TimeoutSec 15
        if ($r.message -cne $packet) { throw '未确认' }
    }
    function Grant([string]$tag) {
        if (!$tag -and $gate.pending.Count -eq 1) { $tag = @($gate.pending.Keys)[0] }
        if (!$tag -or !$gate.pending.ContainsKey($tag)) { return '请用 /ok 加申请编号批准有效申请。' }
        $entry = $gate.pending[$tag]
        $gate.pending.Remove($tag)
        if ($entry.until -le [DateTime]::Now -or $gate.until -le [DateTime]::Now) { return '申请已过期。' }
        $rsa = [Security.Cryptography.RSACng]::new()
        try {
            $params = [Security.Cryptography.RSAParameters]::new()
            $params.Modulus = $entry.bytes
            $params.Exponent = [byte[]]@(1,0,1)
            $rsa.ImportParameters($params)
            $cipher = $rsa.Encrypt([Text.Encoding]::ASCII.GetBytes($gate.key),[Security.Cryptography.RSAEncryptionPadding]::OaepSHA256)
            SendGate ("give1.$tag." + [Convert]::ToBase64String($cipher))
            if ($gate.manual) { "已批准 $tag" }
        } catch { '入房回复失败，请让朋友重试。' }
        finally { $rsa.Dispose() }
    }
    function PollGate {
        if (!$gate.request) { return }
        $now = [DateTime]::Now
        if ($gate.until -le $now) { CloseGate; return '六位码已过期，输入 /renew 换码。' }
        if (!$gate.read.IsCompleted) { return }
        try {
            $raw = FinishPacket $gate.request $gate.read
            if (!$raw) { throw '中转断开' }
            $gate.read = NextPacket $gate.request
            $eventData = $raw | ConvertFrom-Json
        } catch { CloseGate; return '邀请通道中断，输入 /renew 换码重连。' }
        if ($eventData.event -ne 'message' -or $eventData.message -cnotmatch '^ask1\.([a-zA-Z0-9+/]{342}==)$') { return }
        $bytes = [Convert]::FromBase64String($Matches[1])
        if ($bytes.Length -ne 256 -or $bytes[0] -lt 128 -or !($bytes[255] -band 1)) { return }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $tag = [BitConverter]::ToString($sha.ComputeHash($bytes),0,4).Replace('-','') }
        finally { $sha.Dispose() }
        foreach ($old in @($gate.recent.Keys)) {
            if ($gate.recent[$old] -le $now) { $gate.recent.Remove($old); $gate.pending.Remove($old) }
        }
        if ($gate.recent.ContainsKey($tag) -or $gate.recent.Count -ge 24 -or $gate.pending.Count -ge 12) { return }
        $gate.recent[$tag] = $now.AddSeconds(90)
        $gate.pending[$tag] = @{bytes=$bytes;until=$gate.recent[$tag]}
        if (!$gate.manual) { Grant $tag; return }
        try { SendGate "wait1.$tag" }
        catch { $gate.pending.Remove($tag); return '申请通知未送达，请让朋友重试。' }
        "入房申请 $tag  ·  核对一致后输入 /ok $tag"
    }
    function OwnerCommand([string]$text) {
        switch -Regex ($text) {
            '^/friend ([1-9][0-9]?)$' { CopyFriend ([int]$Matches[1]); return }
            '^/(mode|code|invite)$' {
                ShowGate
                if ($cloud) { '仅已授权的好友可以加入。部署者用 /friend 1 复制第一位好友的授权。' }
                else { "请私发启动命令和六位码，使用相同中转 $relayBase 加入。" }
                return
            }
            '^/copy$' {
                if (!$gate.request) { ShowGate; return }
                try { Set-Clipboard -Value $gate.pin; '已复制六位邀请码。' } catch { ShowGate }
                return
            }
            '^/key$' { '长期密钥，请保密  ' + $gate.key; return }
            '^/close$' { CloseGate; '六位码已停用，当前聊天不受影响。'; return }
            '^/renew$' { OpenGate $gate.manual; return }
            '^/mode (auto|approve)$' {
                $manual = $Matches[1] -eq 'approve'
                if ($gate.request -and $gate.manual -eq $manual) { ShowGate } else { OpenGate $manual }
                return
            }
            '^/ok(?:\s+([a-f0-9]{8}))?$' {
                if (!$gate.manual) { return '当前为免审批模式。' }
                Grant ([string]$Matches[1]).ToUpperInvariant()
                return
            }
            default { '房主命令  /code  /copy  /renew  /close  /mode auto  /mode approve  /ok  /key' }
        }
    }
    function RequestRoom([string]$pin) {
        $rsa = [Security.Cryptography.RSACng]::new(2048)
        $sha = [Security.Cryptography.SHA256]::Create()
        $url = "$relayBase/pschat-door-v1-$pin"
        $req = $null
        $reader = $null
        try {
            $public = $rsa.ExportParameters($false).Modulus
            $id = [BitConverter]::ToString($sha.ComputeHash($public),0,4).Replace('-','')
            $prefix = "give1.$id."
            $req = OpenLink $url
            $reader = $req.reader
            $ask = 'ask1.' + [Convert]::ToBase64String($public)
            $headers = @{'X-Cache'='no';'X-Firebase'='no'}
            if ($req.ws) { SendSocket $req $ask }
            elseif ($req.writer) { $req.writer.WriteLine($ask) }
            else {
                $res = Invoke-RestMethod -UseBasicParsing -Uri $url -Method Post -Body $ask -Headers $headers -TimeoutSec 15 -MaximumRedirection 0
                if ($res.message -cne $ask) { throw '申请未发出' }
            }
            Write-Host '正在加入房间…' -ForegroundColor Cyan
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while ($clock.Elapsed.TotalSeconds -lt 90) {
                $task = NextPacket $req
                while (!$task.Wait(200)) { if ($clock.Elapsed.TotalSeconds -ge 90) { return } }
                $line = FinishPacket $req $task
                if (!$line) { return }
                $eventData = $line | ConvertFrom-Json
                $wire = [string]$eventData.message
                if ($wire -ceq "wait1.$id") {
                    Write-Host "房主已开启审批。核对码 $id，请告诉房主核对后输入 /ok，等待最多 90 秒。" -ForegroundColor Cyan
                    continue
                }
                if ($eventData.event -ne 'message' -or !$wire.StartsWith($prefix,[StringComparison]::Ordinal)) { continue }
                try {
                    $cipher = [Convert]::FromBase64String($wire.Substring($prefix.Length))
                    $plain = $rsa.Decrypt($cipher,[Security.Cryptography.RSAEncryptionPadding]::OaepSHA256)
                    $reply = [Text.Encoding]::ASCII.GetString($plain)
                    if ($reply -cmatch '^(PS2-[a-zA-Z0-9_-]{26}|PS1-[a-zA-Z0-9_-]{36})$') { return $reply }
                } catch { continue }
            }
        } finally {
            CloseLink $req
            $sha.Dispose()
            $rsa.Dispose()
        }
    }
    $invite = ''
    $quick = $false
    $gate = $null
    $choice = 'direct'
    if ($secret -isnot [string] -or $secret -cnotmatch '^[A-Za-z0-9_-]{22}([A-Za-z0-9_-]{10})?$') {
        Write-Host '  PSChat  /  小窗聊天' -ForegroundColor Cyan
        if (Test-Path -LiteralPath $profilePath) {
            try {
                $cloud=ReadPrivateFile $profilePath
                if (!(CheckProfile $cloud)) { throw 'invalid' }
            } catch { $cloud=$null; Write-Warning '私人配置无法读取。请选 A 重新导入。' }
        }
        while ($true) {
            if ($cloud) { Write-Host '  私人云中转  [1] 创建聊天室    [2] 加入聊天室' -ForegroundColor Green }
            else { Write-Host '  公共中转    [1] 创建聊天室    [2] 加入聊天室' }
            Write-Host '  好友直连    [3] 建房          [4] 加入'
            Write-Host '  [A] 导入私人授权   [5] 自建 HTTPS 中转   [Q] 退出'
            do { $choice = (Read-Host '  请选择').Trim() } while ($choice -notin '1','2','3','4','5','a','q')
            if ($choice -eq 'q') { return }
            if ($choice -ne 'a') { break }
            $secure=Read-Host '  私人授权（粘贴后回车，不显示内容）' -AsSecureString
            try {
                $cloud=ImportPrivate ([Net.NetworkCredential]::new('',$secure).Password.Trim())
                Write-Host '  已验证并保存到当前 Windows 用户。以后选 1 或 2 即可。' -ForegroundColor Green
            } catch { Write-Warning '未能验证，原配置不变。请检查授权或网络。' }
            finally { $secure.Dispose() }
        }
        if ($cloud -and $choice -in '1','2') { $relayBase='wss://'+$cloud.site }
        else { $cloud=$null }
        if ($choice -in '3','4') {
            Write-Host '  仅限可信局域网或虚拟组网。房主使用 TCP 37621，请勿映射至公网。'
            if ($choice -eq '3') {
                $addresses=@([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.OperationalStatus -eq 'Up' } | ForEach-Object { $_.GetIPProperties().UnicastAddresses } | ForEach-Object { $_.Address.ToString() } | Where-Object { PrivateAddress $_ } | Sort-Object -Unique)
                for ($i=0;$i -lt $addresses.Count;$i++) { Write-Host "  [$($i+1)] $($addresses[$i])" }
                do {
                    $pick=(Read-Host '  选择监听地址编号，127.0.0.1 仅供本机测试，Q 退出').Trim()
                    if ($pick -eq 'q') { return }
                } while ($pick -notmatch '^[1-9][0-9]?$' -or [int]$pick -gt $addresses.Count)
                $privateIP=$addresses[([int]$pick-1)]
                $choice='1'
            } else {
                do {
                    $privateIP=(Read-Host '  房主的内网或组网 IPv4，Q 退出').Trim()
                    if ($privateIP -eq 'q') { return }
                } while (!(PrivateAddress $privateIP))
                $choice='2'
            }
            $relayBase="tcp://$($privateIP):37621"
        } elseif ($choice -eq '5') {
            do {
                $relayBase=(Read-Host '  自建 ntfy 地址，如 https://chat.example.org，Q 退出').Trim().TrimEnd('/')
                if ($relayBase -eq 'q') { return }
            } while ($relayBase -notmatch '^https://[a-z0-9.-]+(:[0-9]{1,5})?$' -or ![uri]::IsWellFormedUriString($relayBase,[UriKind]::Absolute))
            do { $choice=(Read-Host '  [1] 创建  [2] 加入  [Q] 退出').Trim() } while ($choice -notin '1','2','q')
            if ($choice -eq 'q') { return }
        }
    }
    if ($choice -eq '1') {
        $secret = Url64 (RandomBytes 16)
        Write-Host '  [1] 免审批 · 30 分钟内凭码加入    [2] 需要审批'
        do { $mode = (Read-Host '  入房模式 [默认 1]').Trim() } while ($mode -notin '','1','2')
        $gate = @{ manual=($mode -eq '2') }
    } elseif ($choice -eq '2') {
        do {
            $invite = (Read-Host '  六位邀请码或长码，/q 退出').Trim()
            if ($invite -eq '/q') { return }
            if ($invite -cmatch '^[0-9]{6}$') {
                try { $invite = RequestRoom $invite }
                catch { $invite = ''; Write-Warning '邀请通道连接失败，请检查网络。' }
                if (!$invite) { Write-Warning '未能加入，请检查邀请码是否有效、房主是否在线。' }
                else { $quick = $true }
            } elseif ($invite -cnotmatch '^(PS2-[a-zA-Z0-9_-]{26}|PS1-[a-zA-Z0-9_-]{36})$') {
                Write-Warning '请输入六位纯数字或完整长码。'
                $invite = ''
            }
        } while (!$invite)
        $secret = $invite.Substring(4,$invite.Length-8)
    }
    $base64 = $secret.Replace('-','+').Replace('_','/')
    if ($secret.Length -eq 22) { $base64 += '==' }
    $master = [Convert]::FromBase64String($base64)
    if ((Url64 $master) -cne $secret) { throw 'Invalid room key' }
    $hmac = [Security.Cryptography.HMACSHA256]::new($master)
    try {
        if ($invite -and !$invite.EndsWith((Url64 (DeriveKey 'check')).Substring(0,4))) {
            throw 'Please check the invitation'
        }
        $address = $relayBase + '/psc1-' + (Url64 (DeriveKey 'topic')).Substring(0,26)
        $encryption = [Convert]::ToBase64String((DeriveKey 'encryption'))
        $authentication = [Convert]::ToBase64String((DeriveKey 'authentication'))
        if ($gate) { $gate.key = 'PS2-' + $secret + (Url64 (DeriveKey 'check')).Substring(0,4) }
    } finally {
        $hmac.Dispose()
    }
    if ($gate -and $privateIP) {
        try { $hub=StartHub $privateIP ([uri]$address).AbsolutePath.TrimStart('/') }
        catch { Write-Warning '直连监听启动失败，请检查网卡地址或端口 37621 是否被占用。';return }
    }
    try {
# BEGIN INLINE GUEST
& {
    param($url,$key,$token,$quick=$false,$owner=$null,$lan='',$privateCloud=$false)
    $ErrorActionPreference='Stop'
    $utf=[Text.Encoding]::UTF8
    $id=[guid]::NewGuid().ToString('N')
    $aes=[Security.Cryptography.Aes]::Create()
    $aes.Key=[Convert]::FromBase64String($key)
    $mac=[Security.Cryptography.HMACSHA256]::new([Convert]::FromBase64String($token))
    $nl=[char]10
    $bad='[\p{Cc}\p{Zl}\p{Zp}\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]'
    $live=@{members=[ordered]@{};leader='';board=$null;round=$null;sent=[DateTime]::UtcNow}
    if($owner){$live.leader=$id}
    function SendChat($kind,$text){
        $data=$utf.GetBytes((($id,[guid]::NewGuid().ToString('N'),$kind,$name,$text)-join $nl))
        $aes.GenerateIV()
        [byte[]]$body=$aes.IV+$aes.CreateEncryptor().TransformFinalBlock($data,0,$data.Length)
        $packet=[Convert]::ToBase64String($body+$mac.ComputeHash($body))
        if($privateCloud){SendSocket $req $packet;$live.sent=[DateTime]::UtcNow;return}
        if($lan){$req.writer.WriteLine($packet);$live.sent=[DateTime]::UtcNow;return}
        $res=Invoke-RestMethod -UseBasicParsing -Method Post -Uri $url -Body $packet -Headers @{'X-Cache'='no';'X-Firebase'='no'} -TimeoutSec 15 -MaximumRedirection 0
        if($res.message -cne $packet){throw '发送未确认'}
        $live.sent=[DateTime]::UtcNow
    }
    function ReceiveChat($wire){
        try{
            $p=[Convert]::FromBase64String($wire)
            $n=$p.Length-32
            if($n -lt 32 -or $n%16){return}
            $tag=$mac.ComputeHash($p,0,$n)
            $diff=0
            for($i=0;$i -lt 32;$i++){$diff=$diff -bor ($tag[$i] -bxor $p[$n+$i])}
            if($diff){return}
            $aes.IV=$p[0..15]
            $parts=$utf.GetString($aes.CreateDecryptor().TransformFinalBlock($p,16,($n-16))).Split($nl)
            if($parts.Count -ne 5 -or $parts[0] -eq $id -or !$seen.Add($parts[1])){return}
            $who=$parts[3] -replace $bad
            if(!$who -or $who.Length -gt 24){return}
            if($parts[0] -cmatch '^[a-f0-9]{32}$'){return @{peer=$parts[0];who=$who;kind=$parts[2];text=$parts[4]}}
        }catch{}
    }
    # BEGIN SOCIAL
    function Label($peer){
        $nick=$live.members[$peer].nick
        if(!$nick){return '成员#'+$peer.Substring(0,4)}
        foreach($other in $live.members.Keys){
            if($other -ne $peer -and $live.members[$other].nick -eq $nick){return $nick+'#'+$peer.Substring(0,4)}
        }
        return $nick
    }
    function ListPeople {
        $names=foreach($person in $live.members.Keys){
            $tag=Label $person
            if($person -eq $live.leader){$tag+='(房主)'}
            if($person -eq $id){$tag+='(我)'}
            $tag
        }
        Note ("在线 $($live.members.Count) 人  ·  "+($names -join '、'))
    }
    # Restricted 24-point grammar. Fractions are integer pairs, including
    # intermediate results. Do not evaluate input using the PowerShell parser.
    function ReadPart($cursor,[int]$level){
        $t=$cursor.tokens[$cursor.i]
        $cursor.i++
        if($t -eq '('){
            $left=ReadPart $cursor 0
            if($cursor.tokens[$cursor.i] -ne ')'){throw 'parenthesis'}
            $cursor.i++
        }elseif($t -cmatch '^(?:[1-9]|1[0-3])$'){
            $left=@{n=[long]$t;d=1L}
        }else{throw 'operand'}
        while($cursor.i -lt $cursor.tokens.Count){
            $op=$cursor.tokens[$cursor.i]
            $prec=if($op -in '+','-'){1}elseif($op -in '*','/'){2}else{0}
            if($prec -le $level){break}
            $cursor.i++
            $right=ReadPart $cursor $prec
            if($op -eq '*'){$left.n*=$right.n;$left.d*=$right.d}
            elseif($op -eq '/'){
                if(!$right.n){throw 'zero'}
                $left.n*=$right.d;$left.d*=$right.n
            }else{
                $sign=if($op -eq '+'){1}else{-1}
                $left.n=$left.n*$right.d+$sign*$right.n*$left.d
                $left.d*=$right.d
            }
        }
        return $left
    }
    function IsTwentyFour([string]$expr,$cards){
        if($expr.Length -gt 64 -or $expr -cmatch '[^0-9 +*/()×÷-]|[0-9] +[0-9]'){return $false}
        $compact=$expr.Replace(' ','').Replace('×','*').Replace('÷','/')
        $tokens=@([regex]::Matches($compact,'[0-9]+|.') | ForEach-Object {$_.Value})
        $digits=@($tokens | Where-Object {$_ -match '^[0-9]'} | Sort-Object)
        if($digits.Count -ne 4 -or ($digits -join ',') -ne (($cards.Split(' ') | Sort-Object) -join ',')){return $false}
        $cursor=@{tokens=$tokens;i=0}
        try{
            $v=ReadPart $cursor 0
            return $cursor.i -eq $tokens.Count -and $v.n -eq 24*$v.d
        }catch{return $false}
    }
    function Deal24 {
        # Construct a solution first, then shuffle the four cards.
        $family=Get-Random -Maximum 5
        if($family -eq 0){
            $solution=Get-Random -InputObject @('8/(3-8/3)','6/(1-3/4)','(5-1/5)*5','(7-4)*8/1','(9-1)*(6-3)','(13-1)*4/2','(12+4)*(3/2)','(10-2)*(9-6)','(11-3)*(5-2)','(8-6/3)*4')
        }elseif($family -eq 1){
            $a=Get-Random -Minimum 3 -Maximum 10
            $b=Get-Random -Minimum 2 -Maximum 9
            $solution="($a-$($a-2))*($b+$(12-$b))"
        }elseif($family -eq 2){
            $a=Get-Random -Minimum 1 -Maximum 10
            $b=Get-Random -Minimum 1 -Maximum 8
            $solution="($($a+3)-$a)*($b+$(8-$b))"
        }elseif($family -eq 3){
            $a=Get-Random -Minimum 1 -Maximum 7
            $b=Get-Random -Minimum 1 -Maximum 9
            $solution="($($a+6)-$a)*($($b+4)-$b)"
        }else{
            $a=Get-Random -Minimum 1 -Maximum 8
            $b=Get-Random -Minimum 1 -Maximum 10
            $solution="($a+$(8-$a))*($($b+3)-$b)"
        }
        $deck=@([regex]::Matches($solution,'[0-9]+') | ForEach-Object {$_.Value} | Get-Random -Count 4)
        return @{hint=($deck -join ' ');answer=$solution}
    }
    function HeadCards($hint){
        $cards=[ordered]@{}
        foreach($pair in $hint.Split(',')){
            if($pair -cmatch '^([0-9a-f]{32})=([\u4e00-\u9fff]{1,8})$'){$cards[$Matches[1]]=$Matches[2]}
        }
        return $cards
    }
    function ShowHeads($hint){
        $cards=HeadCards $hint
        Note '我是谁  ·  问大家能用是或否回答的问题，先猜中自己的词获胜。'
        foreach($peer in $cards.Keys){
            if($peer -eq $id){Note '你头顶的词  [？]'}
            else{Note ((Label $peer)+'  ·  '+$cards[$peer])}
        }
        if($cards.Contains($id)){Note '/ask 我是动物吗？  ·  /yes  /no  ·  /guess 词语  ·  /cards 看牌'}
        else{Note '你在观战，可以回答问题，下一局再猜。'}
    }
    function RevealRound {
        $r=$live.round
        if($r.mode -eq '24'){return '  一种解法  '+$r.answer+' = 24'}
        if($r.mode -eq 'head'){
            $cards=HeadCards $r.hint
            $pairs=foreach($peer in $cards.Keys){(Label $peer)+'＝'+$cards[$peer]}
            return '  揭晓  '+($pairs -join '、')
        }
        return ''
    }
    function SubmitAnswer($player,$seq,[string]$answer){
        $b=$live.board
        if(!$b -or $seq -cne $b.seq){return}
        $actor=Label $player
        if($b.mode -eq '24'){
            if(!(IsTwentyFour $answer $b.hint)){
                if($player -eq $id){Note '算式未通过。每张牌恰好用一次，只用加减乘除和括号，结果必须等于 24。'}
                return
            }
            $news="$actor 算出了 24！  $answer = 24"
        }elseif($b.mode -eq 'head'){
            $cards=HeadCards $b.hint
            if(!$cards.Contains($player)){if($player -eq $id){Note '观战中，下一局再猜。'};return}
            if($answer -cnotmatch '^[\u4e00-\u9fff]{1,8}$'){if($player -eq $id){Note '请用 /guess 加中文词语。'};return}
            if($owner -and $cards[$player] -cne $answer){PublishRound $live.round "$actor 猜自己是「$answer」，没猜中，继续提问！";return}
            $news="$actor 猜中了「$answer」，获胜！"
        }else{return}
        if(!$owner){
            try{SendChat answer "$seq $answer";Note '已交给房主判定。'}catch{Note '提交失败，请重试。'}
            return
        }
        if($b.mode -eq 'head'){$news+=RevealRound}
        PublishRound $null $news
    }
    # The selected moderator draws locally. Only the prompt is sent at first.
    function DrawSoup {
        $deck=@('最后一排|电影开场后，最后一排的六个人一直背对银幕。散场时导演跑过去，问他们最精彩的是哪一幕。|导演想知道的是观众的反应。|这是喜剧试映会。六位工作人员分区观察观众，记下哪些桥段让人发笑，导演要据此调整剪辑。','双份雨伞|晴空万里，店长却给每位端着餐盘的顾客发一把打开的伞。几分钟后，大家把干燥的伞交还给他，没有一个人走出店门。|他们刚刚走过的路上，有人正在头顶施工。|店里举办儿童彩纸派对，二楼会往下撒彩纸。店长让去另一侧餐厅用餐的顾客撑伞穿过中庭，避免碎纸落进食物里。','停电以后|整条街突然停电。便利店老板把冰柜里的冰棍全送了出去，却谢绝了来帮忙修电的邻居。通电后，他马上去买了一大袋冰。|需要降温的东西已经不在店里。|台风吹断了街上的供电线路，邻居修不了。老板怕冰棍融化浪费就送给避难的人。通电后他买冰送到临时安置点，给没有冰箱的居民保存药品。','反向寻人|寻人启事贴出来不到一小时，照片里的人就站在了公告栏前。她看完笑了笑，离开了。贴启事的人也看到了她，却没有上去拦。|被寻找的人没有出现在照片里。|她在找多年前给自己拍下这张照片的陌生摄影师。启事是她委托店主贴的，照片是给摄影师辨认的线索。','不肯开门|店员隔着玻璃看见一个男人不断敲门。她明明认出了他，却先锁紧门，拿出手机拍他。男人竖起大拇指走了。|照片会交给负责检查的人。|男人是商店的安全检查员。打烊后他扮作要求破例进店的人，测试员工是否会给熟人开门。店员按规定锁门并拍照记录，通过了检查。','无人签收|快递员每天把一封没有收件人姓名的信塞进同一扇门。今天他发现昨天的信还在，马上打了求救电话。|他们事先约好了一个不用说话的报平安办法。|这是独居老人和邻居的约定。邻居每天上班送快递前把一张空信封夹在老人门缝里。老人取下表示平安，今天旧信封没动，邻居便叫人救援。','全班满分|老师把所有试卷都倒扣在桌上，告诉全班今天没有人及格。十分钟后，一笔也没有改，所有人都得了满分。|试卷考的内容发生了变化吗？想想是谁在接受考验。|这是一次紧急疏散演练。第一次学生们仍坐着等发卷，没人按警报要求撤离。老师讲评后再次拉响警报，全班按要求疏散。两次成绩都指演练，和试卷无关。','迟到的掌声|演奏结束后，一名观众站起来拼命挥手。台上的乐手看不见他。乐手转过身后，全场的人才开始鼓掌，全程却几乎没有声音。|想想掌声一定得用耳朵听吗。|这是面向听障社群的演出。第一位观众用手语示意指挥请乐手转身。观众随后举起双手摆动，用无声的掌声向他们致意。','门口的雪|小何出差前请朋友每天去他家门口走两圈，却不准进屋。下了三天大雪后，朋友打来电话，说这次要多走几趟。|只有走完后留下的东西有用。|小何不希望空屋被盯上，请朋友在雪地里留下进出的脚印。雪一直下，旧脚印很快被盖住，只好多走几趟。','空白的邀请|每次聚餐，阿禾都会给一个从不来的人留一张空椅子。今天那人真的来了，她却把椅子搬走了。大家都很高兴。|她留的是一个位置。|朋友一直在外地做康复训练。阿禾每次都为他预留位置。他这次坐轮椅来，搬走餐椅刚好能让他靠近餐桌。')
        if(!$live.soupDeck -or !$live.soupDeck.Count){$live.soupDeck=[Collections.Queue]::new();foreach($item in ($deck | Get-Random -Count $deck.Count)){$live.soupDeck.Enqueue($item)}}
        return $live.soupDeck.Dequeue().Split('|')
    }
    function SoupEvent($peer,$seq,$action,$body){
        $b=$live.board
        if($b.mode -ne 'soup' -or $b.seq -cne $seq -or !$body){return}
        $body=$body -replace $bad
        if($action -in 'ask','guess'){
            if($peer -eq $b.turn -or $body.Length -gt 160){return}
            $tag=if($action -eq 'ask'){'提问'}else{'推理'}
            $label=Label $peer
            if($b.turn -eq $id -and $live.soup.seq -eq $seq){
                $live.soup.num++
                $n=$live.soup.num
                $live.soup.log[$n]=@{actor=$label;action=$action;body=$body}
                $live.soup.log.Remove(($n-50))
                $tag="#$n $tag"
            }
            Note "$tag  ·  $label  ·  $body"
            return
        }
        if($peer -ne $b.turn){return}
        if($action -eq 'deal' -and $body.Length -le 350){
            $b.hint=$body
            if($owner){$live.round.hint=$body}
            Note "汤面  ·  $body"
        }elseif($action -eq 'reply'){Note "主持人  ·  $body"}
        elseif($action -eq 'end'){
            Note $body
            $live.round=$null
            $live.board=$null
            $live.soup=$null
            $live.finished=[DateTime]::UtcNow
        }
    }
    function PostSoup($action,$body){
        $seq=$live.board.seq
        try{SendChat soup "$seq $action $body"}catch{Note '未发送，请重试。';return}
        SoupEvent $id $seq $action $body
    }
    function ShowSoup {
        $b=$live.board
        Note ('海龟汤  ·  主持人 '+(Label $b.turn))
        if($b.turn -eq $id){
            if($live.soup.seq -ne $b.seq){
                $d=DrawSoup
                $live.soup=@{seq=$b.seq;prompt="《$($d[0])》$($d[1])";tip=$d[2];truth=$d[3];num=0;log=@{}}
            }
            if($b.hint -eq '?'){PostSoup deal $live.soup.prompt}
            else{Note ('汤面  ·  '+$b.hint)}
            Note ('仅主持人可见  ·  汤底  '+$live.soup.truth)
            Note ('备选提示  ·  '+$live.soup.tip)
            Note '/yes 是  /no 否  /skip 无关  /correct 猜中  ·  可加编号  ·  /hint 提示  /truth 揭晓'
        }else{
            if($b.hint -eq '?'){Note '等待主持人出题…'}else{Note ('汤面  ·  '+$b.hint)}
            Note '/ask 问题  ·  /guess 你的推理  ·  /game 重看汤面'
        }
    }
    function SoupCommand($cmd,$arg){
        $b=$live.board
        if($cmd -in 'ask','guess','solve'){
            if($b.turn -eq $id){Note '本局由你主持，请回答玩家问题。';return}
            if(!$arg -or $arg.Length -gt 160){Note '请输入 1 至 160 个字符。';return}
            if($cmd -eq 'solve'){$cmd='guess'}
            PostSoup $cmd $arg
            return
        }
        if($id -ne $b.turn){Note '只有本局主持人能操作。';return}
        $s=$live.soup
        if($cmd -eq 'hint'){PostSoup reply ('提示  ·  '+$s.tip);return}
        if($cmd -eq 'truth'){PostSoup end ('本局结束  ·  汤底  '+$s.truth);return}
        $num=$s.num
        if($arg -match '^#?([0-9]{1,8})$'){$num=[int]$Matches[1]}
        elseif($arg){Note '请填写问题编号。';return}
        $entry=$s.log[$num]
        if(!$entry){Note '请先等玩家提问或提交推理，编号保留最近 50 条。';return}
        if($cmd -eq 'correct'){
            if($entry.action -ne 'guess'){Note '请用 /correct 加推理编号。';return}
            PostSoup end ("$($entry.actor) 猜中了！  ·  汤底  "+$s.truth)
        }else{
            $result=@{yes='是';no='否';skip='无关'}[$cmd]
            PostSoup reply "$($entry.actor)「$($entry.body)」  ·  $result"
        }
    }
    function GameHelp {
        Note '房主开局  /bomb 数字炸弹  ·  /31 抢 31  ·  /math 口算抢答  ·  /stop 结束'
        Note '/24 二十四点  ·  /head 我是谁  ·  /soup [主持人昵称] 海龟汤  ·  /game 查看进度'
        Note '数字游戏直接输入数字，24 点输入算式，猜词用 /guess 词语。'
        Note '/stop 房主结束本局，成员退出本局并保留聊天。'
        ShowBoard
    }
    function ShowBoard {
        $b=$live.board
        if(!$b){return}
        if($b.mode -eq 'soup'){ShowSoup;return}
        if($b.mode -eq '24'){Note ("24 点  ·  "+$b.hint+'  ·  直接输入算式，四数各用一次，支持 + - * / ( )');return}
        if($b.mode -eq 'head'){ShowHeads $b.hint;return}
        if($b.turn -eq '*'){Note ("口算抢答  ·  "+$b.hint+'  ·  全员抢答，先答对获胜');return}
        $rule=if($b.mode -eq 'bomb'){'数字炸弹  ·  猜中就输'}else{'抢 31  ·  先到 31 获胜'}
        $next=if($b.turn -eq $id){'你'}else{Label $b.turn}
        Note ("$rule  ·  $($b.hint)  ·  轮到$next，输入 $($b.low)–$($b.high)")
    }
    # Hidden words are shared room state, masked by the UI. Other games keep solutions on the host.
    function BoardWire($b){
        if(!$b){return '-'}
        return ($b.seq,$b.mode,$b.turn,$b.low,$b.high,$b.hint) -join ':'
    }
    function ReadBoard($wire){
        if($wire -eq '-'){
            $live.sittingOut=$false
            if($live.board){$live.finished=[DateTime]::UtcNow}
            $live.board=$null
            $live.soup=$null
            return
        }
        if($live.sittingOut){return}
        if($wire -cmatch '^([a-f0-9]{32}):(bomb|31|math|24|head|soup):([a-f0-9]{32}|\*):([0-9]{1,3}):([0-9]{1,3}):(.{1,1100})$'){
            $live.board=@{seq=$Matches[1];mode=$Matches[2];turn=$Matches[3];low=[int]$Matches[4];high=[int]$Matches[5];hint=($Matches[6] -replace $bad)}
            ShowBoard
        }
    }
    function StopGame {
        if(!$live.board){Note '当前没有游戏。';return}
        if($owner){PublishRound $null ('房主结束了游戏。'+(RevealRound));return}
        $seq=$live.board.seq
        ReadBoard '-'
        $live.sittingOut=$true
        Note '你已退出本局，仍在聊天室。'
        try{SendChat withdraw $seq}catch{Note '退出通知未送达，请提醒房主结束本局。'}
    }
    function PublishRound($r,$news){
        $b=$null
        if($r){
            $b=@{seq=[guid]::NewGuid().ToString('N');mode=$r.mode;turn=$r.players[$r.index];low=$r.low;high=$r.high;hint=$r.hint}
            if($r.mode -in 'math','24','head'){
                $b.turn='*'
                if($live.board){$b.seq=$live.board.seq}
            }
        }
        # Always honor a local stop, even when the relay rejects the broadcast.
        if(!$b){
            $live.round=$null
            ReadBoard '-'
        }
        try{SendChat board ((BoardWire $b)+[char]9+$news)}catch{
            if(!$b){Note '本机已结束游戏，通知未确认。网络恢复后用 /sync 同步，其他人也可用 /stop 退出。'}
            else{Note '游戏更新未确认，输入 /sync 重新同步。'}
            return
        }
        $live.round=$r
        $live.board=$b
        if(!$b){$live.finished=[DateTime]::UtcNow}
        Note $news
        ShowBoard
    }
    function StartRound($mode,$presenter=''){
        if(!$owner){Note '请让房主开局。';return}
        if($live.board){Note '已有游戏进行中。房主可用 /stop 结束。';ShowBoard;return}
        if($live.members.Count -lt 2){Note '至少需要两人在线。';return}
        $r=@{mode=$mode;players=@($live.members.Keys);index=0;low=1;high=100;hint='范围含两端'}
        if($mode -eq 'soup'){
            if($presenter){
                $candidates=@($live.members.Keys | Where-Object {(Label $_) -eq $presenter})
                if($candidates.Count -ne 1){Note '请用 /who 查看昵称，同名时请带上 #编号。';return}
                $r.index=[array]::IndexOf($r.players,$candidates[0])
            }
            $r.hint='?'
        }elseif($mode -eq '24'){
            $deal=Deal24
            $r.hint=$deal.hint
            $r.answer=$deal.answer
        }elseif($mode -eq 'head'){
            if($r.players.Count -gt 16){Note '我是谁支持 2–16 人。';return}
            $words='熊猫 老虎 袋鼠 斑马 企鹅 猫头鹰 兔子 海豚 长颈鹿 章鱼 蝴蝶 乌龟 蜜蜂 狐狸 考拉 骆驼 恐龙 鲨鱼 螃蟹 变色龙 西瓜 草莓 香蕉 柠檬 火锅 披萨 饺子 薯条 棉花糖 爆米花 汉堡 冰淇淋 月亮 太阳 彩虹 雪人 火山 沙漠 仙人掌 向日葵 竹子 雨伞 电冰箱 枕头 吉他 牙刷 闹钟 风筝 口罩 滑板 摩天轮 潜水艇 飞机 火箭 自行车 机器人 宇航员 厨师 魔术师 侦探 消防员 快递员 画家 医生'.Split(' ')
            $picked=@($words | Get-Random -Count $r.players.Count)
            $pairs=for($j=0;$j -lt $r.players.Count;$j++){$r.players[$j]+'='+$picked[$j]}
            $r.hint=$pairs -join ','
        }elseif($mode -eq 'bomb'){$r.answer=Get-Random -Minimum 1 -Maximum 101}
        elseif($mode -eq '31'){$r.high=3;$r.total=0;$r.hint='当前 0，轮流累加'}
        else{
            $x=Get-Random -Minimum 3 -Maximum 13
            $y=Get-Random -Minimum 4 -Maximum 16
            $z=Get-Random -Minimum 1 -Maximum 50
            $r.answer=$x*$y+$z
            $r.hint="$x × $y + $z = ?"
            $r.high=999
        }
        PublishRound $r '游戏开始！/game 查看玩法。'
    }
    function PlayMove($player,$seq,[int]$value){
        $b=$live.board
        if(!$b -or $seq -cne $b.seq){if($player -eq $id){Note '当前没有游戏。输入 /game 查看玩法。'};return}
        if($b.mode -in '24','head','soup'){if($player -eq $id){ShowBoard};return}
        if($b.turn -notin '*',$player){if($player -eq $id){Note '还没轮到你。';ShowBoard};return}
        if($value -lt $b.low -or $value -gt $b.high){if($player -eq $id){Note "请在 $($b.low)–$($b.high) 之间输入数字。"};return}
        if(!$owner){
            try{SendChat play "$seq $value";Note "已提交 $value，等待房主判定。"}catch{Note '提交失败，请重试。'}
            return
        }
        $r=$live.round.Clone()
        $actor=Label $player
        if($r.mode -eq 'math'){
            if($value -eq $r.answer){PublishRound $null "$actor 抢答成功！答案是 $value。"}
            else{PublishRound $r "$actor 答了 $value，没猜对，继续抢答！"}
            return
        }
        if($r.mode -eq 'bomb'){
            if($value -eq $r.answer){PublishRound $null "砰！$actor 踩中了数字炸弹 $value，本局结束。";return}
            if($value -lt $r.answer){$r.low=$value+1}else{$r.high=$value-1}
            $news="$actor 猜了 $value，安全！"
        }else{
            $r.total+=$value
            if($r.total -eq 31){PublishRound $null "$actor 加了 $value，抢到 31，获胜！";return}
            $r.high=[Math]::Min(3,31-$r.total)
            $r.hint="当前 $($r.total)，轮流累加"
            $news="$actor 加了 $value。"
        }
        $r.index=($r.index+1)%$r.players.Count
        PublishRound $r $news
    }
    function RemovePerson($peer,$reason){
        if(!$live.members.Contains($peer)){return}
        $tag=Label $peer
        $live.members.Remove($peer)
        Note "$tag $reason"
        if($live.leader -eq $peer){
            $live.leader=''
            $live.board=$null
            if($lan){Note '房主离线，直连房间已关闭。'}else{Note '房主离线，游戏和六位码暂停使用，仍可聊天。'}
        }
        if($owner -and $live.round -and ($live.members.Count -lt 2 -or ($live.round.mode -eq 'soup' -and $peer -eq $live.board.turn) -or ($live.round.mode -notin 'math','24','soup' -and $peer -in $live.round.players))){
            PublishRound $null '玩家离开，本局结束。'
        }
        ListPeople
    }
    # One host response per arrival in small rooms. Carry ages so that joining
    # cannot extend a disconnected participant's lifetime on other clients.
    function SendRoster($peer){
        $head=$peer+[char]9+(BoardWire $live.board)
        $body=$head
        foreach($person in $live.members.Keys){
            if($person -in $id,$peer){continue}
            $entry=$live.members[$person]
            $age=[Math]::Max(0,[int]([DateTime]::UtcNow-$entry.at).TotalSeconds)
            $item=([string][char]9)+$person+':'+$age+':'+$entry.nick
            if($utf.GetByteCount($body+$item) -gt 2700){SendChat roster $body;$body=$head}
            $body+=$item
        }
        SendChat roster $body
    }
    function HandleChat($msg){
        $peer=$msg.peer
        $kind=$msg.kind
        $value=$msg.text
        if($kind -eq 'leave'){RemovePerson $peer '退出了房间';return}
        if($kind -notin 'say','hello','here','roster','pulse','rename','play','board','check','answer','soup','withdraw'){return}
        $old=$live.members[$peer]
        $live.members[$peer]=@{nick=$msg.who;at=[DateTime]::UtcNow}
        $changed=!$old
        if(!$old -and $kind -ne 'roster'){Note ((Label $peer)+' 加入了房间')}
        if($old -and $old.nick -cne $msg.who){Note ($old.nick+' 改名为 '+(Label $peer));$changed=$true}
        if($kind -eq 'hello'){
            try{
                if($owner){SendRoster $peer}
                elseif(!$live.leader){SendChat here $peer}
            }catch{Note '名单发送失败，可稍后用 /sync 重试。'}
        }
        if($kind -eq 'roster' -and !$owner -and (!$live.leader -or $peer -eq $live.leader)){
            $fields=$value.Split([char]9)
            $live.leader=$peer
            if($fields.Count -ge 2 -and $fields[0] -in $id,'*'){
                foreach($row in ($fields | Select-Object -Skip 2)){
                    if($row -cmatch '^([a-f0-9]{32}):([0-9]{1,4}):(.{1,24})$'){
                        $other=$Matches[1]
                        $nick=$Matches[3] -replace $bad
                        $age=[int]$Matches[2]
                        if($nick -and !$live.members.Contains($other) -and $age -lt 1260){$live.members[$other]=@{nick=$nick;at=[DateTime]::UtcNow.AddSeconds(-$age)}}
                    }
                }
                ReadBoard $fields[1]
                $changed=$true
            }
        }
        if($changed){ListPeople}
        if($kind -eq 'withdraw' -and $owner -and $live.round -and $value -ceq $live.board.seq){
            $mode=$live.round.mode
            if($live.members.Count -le 2 -or ($mode -eq 'soup' -and $live.board.turn -eq $peer) -or ($mode -in 'bomb','31','head' -and $live.round.players -contains $peer)){
                PublishRound $null ((Label $peer)+' 退出游戏，本局结束。')
            }else{Note ((Label $peer)+' 退出本局。')}
        }
        if($kind -eq 'check' -and !$owner -and $peer -eq $live.leader){BeginCheck}
        if($kind -eq 'say'){PrintChat (Label $peer) ($value -replace $bad) $false}
        if($kind -eq 'soup' -and $value -cmatch '^([a-f0-9]{32}) (deal|ask|guess|reply|end) (.{1,420})$'){SoupEvent $peer $Matches[1] $Matches[2] $Matches[3]}
        if($kind -eq 'answer' -and $owner -and $value -cmatch '^([a-f0-9]{32}) (.{1,64})$'){SubmitAnswer $peer $Matches[1] $Matches[2]}
        if($kind -eq 'play' -and $owner -and $value -cmatch '^([a-f0-9]{32}) ([0-9]{1,3})$'){PlayMove $peer $Matches[1] ([int]$Matches[2])}
        if($kind -eq 'board' -and !$owner -and $peer -eq $live.leader){
            $fields=$value.Split([char]9)
            if($fields.Count -eq 2){
                if($fields[1].StartsWith('游戏开始！')){$live.sittingOut=$false}
                if(!$live.sittingOut){Note ($fields[1] -replace $bad)}
                ReadBoard $fields[0]
            }
        }
    }
    function BeginCheck {
        $start=[DateTime]::UtcNow
        if($live.checked -and ($start-$live.checked).TotalSeconds -lt 60){
            if($owner){Note '每分钟可以核对一次名单。'}
            return
        }
        try{
            if($owner){SendChat check ''}else{SendChat pulse ''}
        }catch{Note '在线核对未发送，请检查中转额度。';return}
        $live.checked=$start
        $live.checking=$true
        Note '房主正在核对在线名单，约 30 秒后更新。'
    }
    function CheckPresence {
        $now=[DateTime]::UtcNow
        $due=$live.checking -and ($now-$live.checked).TotalSeconds -ge 30
        foreach($person in @($live.members.Keys)){
            if($person -eq $id){continue}
            $last=$live.members[$person].at
            if(($now-$last).TotalMinutes -ge 21 -or ($due -and $person -ne $live.leader -and $last -lt $live.checked)){RemovePerson $person '连接超时，已离线'}
        }
        if($due){$live.checking=$false;ListPeople}
        if($live.members.Count -gt 1 -and ($now-$live.sent).TotalMinutes -ge 10){
            $live.sent=$now
            try{SendChat pulse ''}catch{Note '在线状态发送失败，请检查网络或中转额度。'}
        }
    }
    # END SOCIAL
    if($quick){$name='访客'+$id.Substring(0,4)}
    else{do{$name=(Read-Host '  你的昵称（1 至 24 个字符，不能用“我”）').Trim() -replace $bad}while(!$name -or $name.Length -gt 24 -or $name -eq '我')}
    $live.members[$id]=@{nick=$name;at=[DateTime]::UtcNow}
    $connected=$false
    $seen=[Collections.Generic.HashSet[string]]::new()
    $req=$null
    $line=''
    function WipeLine {
        $cr=[string][char]13
        [Console]::Write($cr+(' '*([Console]::WindowWidth-1))+$cr)
    }
    function PromptLine {
        $limit=[Math]::Max(1,[int]([Console]::WindowWidth/2)-12)
        $show=$line
        if($show.Length -gt $limit){$show='...'+$show.Substring($show.Length-$limit)}
        [Console]::Write("  [$($live.members.Count)人] > "+$show)
    }
    function Banner {
        $role=if($owner){'房主'}else{'成员'}
        Write-Host ('  PSChat   /   '+$role+'  '+$name) -ForegroundColor Cyan
        Write-Host ('  房间 '+$url.Substring($url.Length-26,6)+'   ·   /who 成员   /game 游戏   /help 帮助   /q 退出') -ForegroundColor DarkCyan
        Write-Host ''
    }
    function PrintChat($who,$text,$mine){
        $color=if($mine){'Green'}else{'Cyan'}
        Write-Host ('  '+[DateTime]::Now.ToString('HH:mm')+'  ') -ForegroundColor DarkGray -NoNewline
        Write-Host ($who+'  ') -ForegroundColor $color -NoNewline
        Write-Host $text
    }
    function Note($message){Write-Host ('  · '+$message) -ForegroundColor Yellow}
    $point=$null
    $keyboard=$null
    $nextKey=$null
    $ctrlMode=[Console]::TreatControlCAsInput
    try{
        if(!$lan -and !$privateCloud -and $owner -and $PSVersionTable.PSEdition -eq 'Desktop'){
            $point=[Net.ServicePointManager]::FindServicePoint([uri]$url)
            $oldLimit=$point.ConnectionLimit
            $point.ConnectionLimit=[Math]::Max($oldLimit,6)
        }
        if($lan -or $privateCloud){$req=OpenLink $url;$reader=$req.reader}
        else{
            $req=[Net.WebRequest]::Create($url+'/json')
            $req.AllowAutoRedirect=$false
            $req.Timeout=15000
            $reader=[IO.StreamReader]::new($req.GetResponse().GetResponseStream())
            if(($reader.ReadLine()|ConvertFrom-Json).event -ne 'open'){throw '连接失败'}
        }
        Banner
        if($owner){
            Note (OpenGate $owner.manual)
            if($privateCloud){Note '好友首次选 A 导入授权，以后选 2 输入六位码。部署者可用 /friend 1 复制授权。'}
            elseif($lan){Note "朋友选 4，输入 $lan 和六位码。/copy 复制六位码"}
            elseif($url.StartsWith('https://ntfy.sh/')){Note '朋友运行同一命令，选择 2 加入。/copy 复制六位码'}
            else{Note "朋友选 5，填写 $relayBase 后选 2 加入。"}
        }else{SendChat hello '';Note '已加入房间，输入 /name 新昵称 可改名'}
        $connected=$true
        if($owner){ListPeople}
        $nextCheck=[DateTime]::UtcNow.AddSeconds(5)
        $read=if($privateCloud){NextPacket $req}else{$reader.ReadLineAsync()}
        # ReadKey preserves UTF-16 pairs. A key release can wake RawUI before
        # the next character, so keep that potentially blocking read off the receive loop.
        $keyboard=[PowerShell]::Create()
        [Console]::TreatControlCAsInput=$true
        $null=$keyboard.AddScript('[Console]::ReadKey($true)')
        PromptLine
        while($true){
            if([DateTime]::UtcNow -ge $nextCheck){
                $nextCheck=[DateTime]::UtcNow.AddSeconds(5)
                WipeLine;CheckPresence;PromptLine
            }
            if($owner){
                $notice=PollGate
                if($notice){WipeLine;Note $notice;PromptLine}
            }
            if($read.IsCompleted){
                $raw=if($privateCloud){FinishPacket $req $read}else{$read.GetAwaiter().GetResult()}
                if(!$raw){throw '断开'}
                $read=if($privateCloud){NextPacket $req}else{$reader.ReadLineAsync()}
                $msg=ReceiveChat ($raw|ConvertFrom-Json).message
                if($msg){
                    WipeLine
                    HandleChat $msg
                    PromptLine
                }
            }
            if(!$nextKey){
                if(!$Host.UI.RawUI.KeyAvailable){Start-Sleep -Milliseconds 30;continue}
                $nextKey=$keyboard.BeginInvoke()
            }
            if(!$nextKey.AsyncWaitHandle.WaitOne(30)){continue}
            $k=$keyboard.EndInvoke($nextKey)[0]
            $nextKey=$null
            if(!$k){throw '无法读取终端键盘'}
            if($k.KeyChar -eq [char]3){break}
            if($k.Key -eq 'Enter' -or $k.KeyChar -eq [char]13){
                WipeLine
                $line=$line.Trim()
                if($line -match 'PSCF1\|' -or ($privateCloud -and $line.Contains($cloud.key))){
                    Note '检测到私人授权，已阻止发送。'
                    $line='';PromptLine;continue
                }
                if($line -in '/q','/quit'){break}
                if($live.board.mode -eq 'head'){
                    if($line -match '^/ask\s+(.+)$'){$line='提问  '+$Matches[1]}
                    elseif($line -eq '/yes'){$line='是的！'}
                    elseif($line -eq '/no'){$line='不是。'}
                }
                if($line -eq '/clear'){Clear-Host;Banner;ListPeople;ShowBoard}
                elseif($line -in '/who','/list','/online'){ListPeople}
                elseif($line -eq '/check'){
                    if($owner){BeginCheck}else{Note '请让房主核对在线名单。'}
                }
                elseif($line -eq '/sync'){
                    try{if($owner){SendRoster '*'}else{SendChat hello ''};Note '已请求同步。'}catch{Note '同步失败。'}
                }
                elseif($line -in '/game','/games'){GameHelp}
                elseif($line -match '^/soup(?:\s+(.+))?$'){StartRound 'soup' ([string]$Matches[1]).Trim()}
                elseif($live.board.mode -eq 'soup' -and $line -match '^/(yes|no|skip|correct|hint|truth|ask|guess|solve)(?:\s+(.+))?$'){
                    SoupCommand $Matches[1].ToLowerInvariant() ([string]$Matches[2]).Trim()
                }
                elseif($line -in '/bomb','/31','/math','/24','/head'){StartRound $line.Substring(1).ToLowerInvariant()}
                elseif($line -in '/whoami','/stuckonme'){StartRound 'head'}
                elseif($line -eq '/cards'){ShowBoard}
                elseif($line -match '^/(guess|solve)(?:\s+(.*))?$'){
                    $reply=([string]$Matches[2]).Trim()
                    if($live.board.mode -in 'head','24'){SubmitAnswer $id $live.board.seq $reply}
                    else{Note '请先开始 24 点或我是谁。'}
                }
                elseif($live.board.mode -eq '24' -and $line -cmatch '^[0-9(][0-9 ()+*/×÷-]*$'){SubmitAnswer $id $live.board.seq $line}
                elseif($line -eq '/stop'){StopGame}
                elseif($line -match '^/play\s+([0-9]{1,3})$' -or ($live.board -and $line -match '^([0-9]{1,3})$')){
                    PlayMove $id $live.board.seq ([int]$Matches[1])
                }
                elseif($line -match '^[0-9]{1,3}$' -and $live.finished -and ([DateTime]::UtcNow-$live.finished).TotalSeconds -lt 3){
                    Note '本局刚结束，数字未发送。'
                }
                elseif($line -eq '/help'){
                    Note '/who 名单   /sync 同步   /game 游戏   /stop 退出本局   /name 改名   /clear 清屏   /q 退出'
                    if($owner){Note (OwnerCommand '/help');Note '/check 核对在线名单（每人发送一次）'}
                }
                elseif($line -match '^/name(?:\s|$)'){
                    $newName=$line.Substring(5).Trim() -replace $bad
                    if($newName -and $newName.Length -le 24 -and $newName -ne '我'){
                        $previous=$name
                        $name=$newName
                        try{SendChat rename ''; $live.members[$id].nick=$name;Note "昵称已改为 $name";ListPeople}catch{$name=$previous;Note '改名未确认。'}
                    }
                    else{Note '请使用 1 到 24 个字符，不能用“我”。'}
                }
                elseif($line.StartsWith('/') -and !$line.StartsWith('//')){
                    if($owner){foreach($status in (OwnerCommand $line)){Note $status}}
                    else{Note '输入 /help 查看命令'}
                }
                elseif($line){
                    if($line.StartsWith('//')){$line=$line.Substring(1)}
                    if($utf.GetByteCount($line) -gt 2600 -or $line.Contains($key) -or $line -match 'PSCF1\|' -or $line -match 'PS[12]-[\w-]{26}|[\w-]{22}''\|%\{irm' -or ($owner -and $line -eq $owner.pin)){Note '消息过长或含邀请信息'}
                    else{
                        try{SendChat say $line;PrintChat '我' $line $true}catch{
                            if($privateCloud){Note '私人中转发送失败，请检查网络和授权。'}
                            elseif($lan){Note '直连发送失败，请检查与房主的连接。'}
                            elseif($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 429){Note '中转限流或当日额度已用完，/stop 仍可退出本局。'}
                            else{Note '发送未确认，请检查网络或中转额度。'}
                        }
                    }
                }
                $line=''
                PromptLine
            }elseif([int]$k.Key -in 8,27 -and $line.Length){
                if([int]$k.Key -eq 27){$line=''}else{$line=$line.Substring(0,([Globalization.StringInfo]::ParseCombiningCharacters($line)[-1]))}
                WipeLine
                PromptLine
            }elseif(![char]::IsControl($k.KeyChar)){
                $line+=$k.KeyChar
                if(![char]::IsHighSurrogate($k.KeyChar)){WipeLine;PromptLine}
            }
        }
    }catch{
        if($connected){try{SendChat leave ''}catch{};$connected=$false}
        if($nextKey -and !$nextKey.IsCompleted){Write-Warning '已断开，按回车结束输入。';$null=$keyboard.EndInvoke($nextKey)}
        if($privateCloud){Write-Warning '私人中转连接中断。请核对授权和网络，未切换至公共中转。'}elseif($lan){Write-Warning '直连已断开，请检查房主是否在线及组网连接。'}else{Write-Warning '连接或发送失败，请检查网络后重新加入'}
        while((Read-Host '输入 /q 退出') -notin '/q','/quit'){}
    }finally{
        [Console]::TreatControlCAsInput=$ctrlMode
        if($connected -and (!$owner -or $live.members.Count -gt 1)){try{SendChat leave ''}catch{Note '退出通知未送达，对方将在超时后更新名单。'}}
        if($keyboard){$keyboard.Dispose()}
        if($owner){CloseGate}
        if($point){$point.ConnectionLimit=$oldLimit}
        if($lan -or $privateCloud){CloseLink $req}elseif($req){$req.Abort()}
        $mac.Dispose()
        $aes.Dispose()
        Write-Host '聊天结束，已返回 PowerShell'
    }
# END INLINE GUEST
} $address $encryption $authentication $quick $gate $privateIP ([bool]$cloud)
    } finally { StopHub $hub }
} $_
