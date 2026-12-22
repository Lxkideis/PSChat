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
    function CloseGate {
        if ($gate.request) {
            $gate.request.Abort()
            $gate.request = $null
            if ($gate.reader) { $gate.reader.Dispose() }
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
        $gate.url = "https://ntfy.sh/pschat-door-v1-$candidate"
        $gate.until = if ($approval) { [DateTime]::MaxValue } else { [DateTime]::Now.AddMinutes(30) }
        try {
            $gate.request = [Net.WebRequest]::Create($gate.url + '/json')
            $gate.request.AllowAutoRedirect = $false
            $gate.request.Timeout = 15000
            $gate.reader = [IO.StreamReader]::new($gate.request.GetResponse().GetResponseStream())
            if (($gate.reader.ReadLine() | ConvertFrom-Json).event -ne 'open') { throw '订阅失败' }
            $gate.read = $gate.reader.ReadLineAsync()
            ShowGate
        } catch {
            CloseGate
            '邀请通道未连上，请用 /renew 重试。'
        }
    }
    function SendGate([string]$packet) {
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
            $raw = $gate.read.GetAwaiter().GetResult()
            if (!$raw) { throw '中转断开' }
            $gate.read = $gate.reader.ReadLineAsync()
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
            '^/(mode|code|invite)$' { ShowGate; '把启动命令和六位码私发给朋友，选择 2 加入。'; return }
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
        $url = "https://ntfy.sh/pschat-door-v1-$pin"
        $req = [Net.WebRequest]::Create($url + '/json')
        $req.AllowAutoRedirect = $false
        $req.Timeout = 15000
        $reader = $null
        try {
            $public = $rsa.ExportParameters($false).Modulus
            $id = [BitConverter]::ToString($sha.ComputeHash($public),0,4).Replace('-','')
            $prefix = "give1.$id."
            $reader = [IO.StreamReader]::new($req.GetResponse().GetResponseStream())
            if (($reader.ReadLine() | ConvertFrom-Json).event -ne 'open') { throw '连接失败' }
            $ask = 'ask1.' + [Convert]::ToBase64String($public)
            $headers = @{'X-Cache'='no';'X-Firebase'='no'}
            $res = Invoke-RestMethod -UseBasicParsing -Uri $url -Method Post -Body $ask -Headers $headers -TimeoutSec 15 -MaximumRedirection 0
            if ($res.message -cne $ask) { throw '申请未发出' }
            Write-Host '正在加入房间…' -ForegroundColor Cyan
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while ($clock.Elapsed.TotalSeconds -lt 90) {
                $task = $reader.ReadLineAsync()
                while (!$task.Wait(200)) { if ($clock.Elapsed.TotalSeconds -ge 90) { return } }
                $line = $task.GetAwaiter().GetResult()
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
            $req.Abort()
            if ($reader) { $reader.Dispose() }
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
        Write-Host '  [1] 创建聊天室    [2] 加入聊天室    [Q] 退出'
        do { $choice = (Read-Host '  请选择').Trim() } while ($choice -notin '1','2','q')
        if ($choice -eq 'q') { return }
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
        $address = 'https://ntfy.sh/psc1-' + (Url64 (DeriveKey 'topic')).Substring(0,26)
        $encryption = [Convert]::ToBase64String((DeriveKey 'encryption'))
        $authentication = [Convert]::ToBase64String((DeriveKey 'authentication'))
        if ($gate) { $gate.key = 'PS2-' + $secret + (Url64 (DeriveKey 'check')).Substring(0,4) }
    } finally {
        $hmac.Dispose()
    }
# BEGIN INLINE GUEST
& {
    param($url,$key,$token,$quick=$false,$owner=$null)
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
    function GameHelp {
        Note '房主开局  /bomb 数字炸弹  ·  /31 抢 31  ·  /math 口算抢答  ·  /stop 结束'
        Note '直接输入数字或 /play 数字  ·  /game 查看进度  ·  其他文字照常聊天'
        ShowBoard
    }
    function ShowBoard {
        $b=$live.board
        if(!$b){return}
        if($b.turn -eq '*'){Note ("口算抢答  ·  "+$b.hint+'  ·  全员抢答，先答对获胜');return}
        $rule=if($b.mode -eq 'bomb'){'数字炸弹  ·  猜中就输'}else{'抢 31  ·  先到 31 获胜'}
        $next=if($b.turn -eq $id){'你'}else{Label $b.turn}
        Note ("$rule  ·  $($b.hint)  ·  轮到$next，输入 $($b.low)–$($b.high)")
    }
    # Serialize only public fields. The answer and player order stay on the host.
    function BoardWire($b){
        if(!$b){return '-'}
        return ($b.seq,$b.mode,$b.turn,$b.low,$b.high,$b.hint) -join ':'
    }
    function ReadBoard($wire){
        if($wire -eq '-'){
            if($live.board){$live.finished=[DateTime]::UtcNow}
            $live.board=$null
            return
        }
        if($wire -cmatch '^([a-f0-9]{32}):(bomb|31|math):([a-f0-9]{32}|\*):([0-9]{1,3}):([0-9]{1,3}):(.{1,64})$'){
            $live.board=@{seq=$Matches[1];mode=$Matches[2];turn=$Matches[3];low=[int]$Matches[4];high=[int]$Matches[5];hint=($Matches[6] -replace $bad)}
            ShowBoard
        }
    }
    function PublishRound($r,$news){
        $b=$null
        if($r){
            $b=@{seq=[guid]::NewGuid().ToString('N');mode=$r.mode;turn=$r.players[$r.index];low=$r.low;high=$r.high;hint=$r.hint}
            if($r.mode -eq 'math'){
                $b.turn='*'
                if($live.board){$b.seq=$live.board.seq}
            }
        }
        try{SendChat board ((BoardWire $b)+[char]9+$news)}catch{Note '游戏更新未确认，输入 /sync 重新同步。';return}
        $live.round=$r
        $live.board=$b
        if(!$b){$live.finished=[DateTime]::UtcNow}
        Note $news
        ShowBoard
    }
    function StartRound($mode){
        if(!$owner){Note '请让房主开局。';return}
        if($live.board){Note '已有游戏进行中。房主可用 /stop 结束。';ShowBoard;return}
        if($live.members.Count -lt 2){Note '至少需要两人在线。';return}
        $r=@{mode=$mode;players=@($live.members.Keys);index=0;low=1;high=100;hint='范围含两端'}
        if($mode -eq 'bomb'){$r.answer=Get-Random -Minimum 1 -Maximum 101}
        elseif($mode -eq '31'){$r.high=3;$r.total=0;$r.hint='当前 0，轮流累加'}
        else{
            $x=Get-Random -Minimum 3 -Maximum 13
            $y=Get-Random -Minimum 4 -Maximum 16
            $z=Get-Random -Minimum 1 -Maximum 50
            $r.answer=$x*$y+$z
            $r.hint="$x × $y + $z = ?"
            $r.high=999
        }
        PublishRound $r '游戏开始！直接输入数字，/game 查看玩法。'
    }
    function PlayMove($player,$seq,[int]$value){
        $b=$live.board
        if(!$b -or $seq -cne $b.seq){if($player -eq $id){Note '当前没有游戏。输入 /game 查看玩法。'};return}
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
            Note '房主离线，游戏和六位码暂停使用，仍可聊天。'
        }
        if($owner -and $live.round -and ($live.members.Count -lt 2 -or ($live.round.mode -ne 'math' -and $peer -in $live.round.players))){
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
        if($kind -notin 'say','hello','here','roster','pulse','rename','play','board','check'){return}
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
        if($kind -eq 'check' -and !$owner -and $peer -eq $live.leader){BeginCheck}
        if($kind -eq 'say'){PrintChat (Label $peer) ($value -replace $bad) $false}
        if($kind -eq 'play' -and $owner -and $value -cmatch '^([a-f0-9]{32}) ([0-9]{1,3})$'){PlayMove $peer $Matches[1] ([int]$Matches[2])}
        if($kind -eq 'board' -and !$owner -and $peer -eq $live.leader){
            $fields=$value.Split([char]9)
            if($fields.Count -eq 2){Note ($fields[1] -replace $bad);ReadBoard $fields[0]}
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
    $req=[Net.WebRequest]::Create($url+'/json')
    $req.AllowAutoRedirect=$false
    $req.Timeout=15000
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
        if($owner -and $PSVersionTable.PSEdition -eq 'Desktop'){
            $point=[Net.ServicePointManager]::FindServicePoint([uri]$url)
            $oldLimit=$point.ConnectionLimit
            $point.ConnectionLimit=[Math]::Max($oldLimit,6)
        }
        $reader=[IO.StreamReader]::new($req.GetResponse().GetResponseStream())
        if(($reader.ReadLine()|ConvertFrom-Json).event -ne 'open'){throw '连接失败'}
        Banner
        if($owner){
            Note (OpenGate $owner.manual)
            Note '朋友运行同一命令，选择 2 加入。/copy 复制六位码'
        }else{SendChat hello '';Note '已加入房间，输入 /name 新昵称 可改名'}
        $connected=$true
        if($owner){ListPeople}
        $nextCheck=[DateTime]::UtcNow.AddSeconds(5)
        $read=$reader.ReadLineAsync()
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
                $raw=$read.GetAwaiter().GetResult()
                if(!$raw){throw '断开'}
                $read=$reader.ReadLineAsync()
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
                if($line -in '/q','/quit'){break}
                if($line -eq '/clear'){Clear-Host;Banner;ListPeople;ShowBoard}
                elseif($line -in '/who','/list','/online'){ListPeople}
                elseif($line -eq '/check'){
                    if($owner){BeginCheck}else{Note '请让房主核对在线名单。'}
                }
                elseif($line -eq '/sync'){
                    try{if($owner){SendRoster '*'}else{SendChat hello ''};Note '已请求同步。'}catch{Note '同步失败。'}
                }
                elseif($line -in '/game','/games'){GameHelp}
                elseif($line -in '/bomb','/31','/math'){StartRound $line.Substring(1).ToLowerInvariant()}
                elseif($line -eq '/stop'){
                    if(!$owner){Note '只有房主可以结束游戏。'}
                    elseif(!$live.board){Note '当前没有游戏。'}
                    else{PublishRound $null '房主结束了游戏。'}
                }
                elseif($line -match '^/play\s+([0-9]{1,3})$' -or ($live.board -and $line -match '^([0-9]{1,3})$')){
                    PlayMove $id $live.board.seq ([int]$Matches[1])
                }
                elseif($line -match '^[0-9]{1,3}$' -and $live.finished -and ([DateTime]::UtcNow-$live.finished).TotalSeconds -lt 3){
                    Note '本局刚结束，数字未发送。'
                }
                elseif($line -eq '/help'){
                    Note '/who 名单   /sync 同步   /game 游戏   /name 改名   /clear 清屏   /q 退出'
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
                    if($utf.GetByteCount($line) -gt 2600 -or $line.Contains($key) -or $line -match 'PS[12]-[\w-]{26}|[\w-]{22}''\|%\{irm' -or ($owner -and $line -eq $owner.pin)){Note '消息过长或含邀请信息'}
                    else{try{SendChat say $line;PrintChat '我' $line $true}catch{Note '发送未确认，请检查网络或中转额度。'}}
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
        Write-Warning '连接或发送失败，请检查网络后重新加入'
        while((Read-Host '输入 /q 退出') -notin '/q','/quit'){}
    }finally{
        [Console]::TreatControlCAsInput=$ctrlMode
        if($connected -and (!$owner -or $live.members.Count -gt 1)){try{SendChat leave ''}catch{Note '退出通知未送达，对方将在超时后更新名单。'}}
        if($keyboard){$keyboard.Dispose()}
        if($owner){CloseGate}
        if($point){$point.ConnectionLimit=$oldLimit}
        $req.Abort()
        $mac.Dispose()
        $aes.Dispose()
        Write-Host '聊天结束，已返回 PowerShell'
    }
# END INLINE GUEST
} $address $encryption $authentication $quick $gate
} $_
