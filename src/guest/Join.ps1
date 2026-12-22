# PSChat guest for Windows PowerShell 5.1 and PowerShell 7.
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
    if ($secret -isnot [string] -or $secret -cnotmatch '^[A-Za-z0-9_-]{22}([A-Za-z0-9_-]{10})?$') {
        do {
            $invite = (Read-Host 'PSChat invite 输入六位邀请码或长码，/q 退出').Trim()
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
    } finally {
        $hmac.Dispose()
    }
# BEGIN INLINE GUEST
& {
    param($url,$key,$token,$quick=$false)
    $ErrorActionPreference='Stop'
    $utf=[Text.Encoding]::UTF8
    $id=[guid]::NewGuid().ToString('N')
    $aes=[Security.Cryptography.Aes]::Create()
    $aes.Key=[Convert]::FromBase64String($key)
    $mac=[Security.Cryptography.HMACSHA256]::new([Convert]::FromBase64String($token))
    $nl=[char]10
    $bad='[\p{Cc}\p{Zl}\p{Zp}\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]'
    function SendChat($kind,$text){
        $data=$utf.GetBytes((($id,[guid]::NewGuid().ToString('N'),$kind,$name,$text)-join $nl))
        $aes.GenerateIV()
        [byte[]]$body=$aes.IV+$aes.CreateEncryptor().TransformFinalBlock($data,0,$data.Length)
        $packet=[Convert]::ToBase64String($body+$mac.ComputeHash($body))
        $res=Invoke-RestMethod -UseBasicParsing -Method Post -Uri $url -Body $packet -Headers @{'X-Cache'='no';'X-Firebase'='no'} -TimeoutSec 15 -MaximumRedirection 0
        if($res.message -cne $packet){throw '发送未确认'}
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
            if($parts[2] -eq 'say'){$who+' > '+($parts[4] -replace $bad)}
            if($parts[2] -eq 'hello' -or ($parts[2] -eq 'here' -and $parts[4] -eq $id)){$who+' 已在线'}
        }catch{}
    }
    if($quick){$name='访客'+$id.Substring(0,4)}
    else{do{$name=(Read-Host 'PSChat 昵称 (1-24 字，不能用“我”)').Trim() -replace $bad}while(!$name -or $name.Length -gt 24 -or $name -eq '我')}
    $seen=[Collections.Generic.HashSet[string]]::new()
    $req=[Net.WebRequest]::Create($url+'/json')
    $req.AllowAutoRedirect=$false
    $req.Timeout=15000
    $line=''
    try{
        $reader=[IO.StreamReader]::new($req.GetResponse().GetResponseStream())
        if(($reader.ReadLine()|ConvertFrom-Json).event -ne 'open'){throw '连接失败'}
        SendChat hello ''
        Write-Host '已加入房间' $url.Substring($url.Length-26,6) '回车发送，/q 退出' -ForegroundColor Cyan
        Write-Host "当前昵称 $name，输入 /name 新昵称 可改名" -ForegroundColor Cyan
        $read=$reader.ReadLineAsync()
        while($true){
            if($read.IsCompleted){
                $raw=$read.GetAwaiter().GetResult()
                if(!$raw){throw '断开'}
                $read=$reader.ReadLineAsync()
                $msg=ReceiveChat ($raw|ConvertFrom-Json).message
                if($msg){[Console]::WriteLine();Write-Host $msg -ForegroundColor Cyan;[Console]::Write($line)}
            }
            if(!$Host.UI.RawUI.KeyAvailable){Start-Sleep -Milliseconds 40;continue}
            $k=[Console]::ReadKey($true)
            if($k.Key -eq 'Enter'){
                [Console]::WriteLine()
                if($line -in '/q','/quit'){break}
                if($line -match '^/name(?:\s|$)'){
                    $newName=$line.Substring(5).Trim() -replace $bad
                    if($newName -and $newName.Length -le 24 -and $newName -ne '我'){$name=$newName;Write-Host "昵称已改为 $name"}
                    else{Write-Warning '请使用 1 到 24 个字符，不能用“我”。'}
                    $line=''
                    continue
                }
                if($line.Trim()){
                    if($utf.GetByteCount($line) -le 2600 -and !$line.Contains($key) -and $line -notmatch 'PS[12]-[\w-]{26}|[\w-]{22}''\|%\{irm'){SendChat say $line}else{Write-Warning '消息过长或含密钥'}
                }
                $line=''
            }elseif($k.Key -in 'Backspace','Escape' -and $line.Length){
                if($k.Key -eq 'Escape'){$line=''}else{$line=$line.Substring(0,([Globalization.StringInfo]::ParseCombiningCharacters($line)[-1]))}
                $cr=[string][char]13
                [Console]::Write($cr+(' '*([Console]::WindowWidth-1))+$cr+$line)
            }elseif(![char]::IsControl($k.KeyChar)){
                $line+=$k.KeyChar
                [Console]::Write($k.KeyChar)
            }
        }
    }catch{Write-Warning '连接或发送失败，请检查网络后重新加入';while((Read-Host '输入 /q 退出') -notin '/q','/quit'){}}finally{
        $req.Abort()
        $mac.Dispose()
        $aes.Dispose()
        Write-Host '聊天结束，已返回 PowerShell'
    }
# END INLINE GUEST
} $address $encryption $authentication $quick
} $_
