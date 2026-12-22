# Embedded as one line in the private invitation. Only the last three
# arguments are replaced by the host. Incoming messages are data only.
& {
    param($url,$key,$token)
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
    do{$name=(Read-Host 'PSChat 昵称 (1-24 字，不能用“我”)').Trim() -replace $bad}while(!$name -or $name.Length -gt 24 -or $name -eq '我')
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
} '__URL__' '__KEY__' '__MAC__'
