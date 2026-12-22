# Build the public, standalone PowerShell script from local sources only.
$ErrorActionPreference = 'Stop'
$prefix = @'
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
            Write-Host "核对码 $id，请告诉房主核对后输入 /ok。等待最多 90 秒…" -ForegroundColor Cyan
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while ($clock.Elapsed.TotalSeconds -lt 90) {
                $task = $reader.ReadLineAsync()
                while (!$task.Wait(200)) { if ($clock.Elapsed.TotalSeconds -ge 90) { return } }
                $line = $task.GetAwaiter().GetResult()
                if (!$line) { return }
                $eventData = $line | ConvertFrom-Json
                $wire = [string]$eventData.message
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
    if ($secret -isnot [string] -or $secret -cnotmatch '^[A-Za-z0-9_-]{22}([A-Za-z0-9_-]{10})?$') {
        do {
            $invite = (Read-Host 'PSChat invite 输入六位邀请码或长码，/q 退出').Trim()
            if ($invite -eq '/q') { return }
            if ($invite -cmatch '^[0-9]{6}$') {
                try { $invite = RequestRoom $invite }
                catch { $invite = ''; Write-Warning '邀请通道连接失败，请检查网络。' }
                if (!$invite) { Write-Warning '未收到批准，请核对数字和房主在线状态。' }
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
'@
$template = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Guest.ps1'))
$body = $template.Substring($template.IndexOf('& {')).TrimEnd()
$body = $body.Replace("'__URL__' '__KEY__' '__MAC__'", '$address $encryption $authentication')
$script = $prefix + "`n" + $body + "`n" + '} $_' + "`n"
[void][scriptblock]::Create($script)
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'j'), $script.Replace("`r`n","`n"), [Text.UTF8Encoding]::new($false))
