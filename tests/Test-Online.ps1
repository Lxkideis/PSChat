# Starts local clients in one fresh private room using synthetic data.
param([ValidateRange(2,8)][int]$Count = 2,[switch]$Approve,[switch]$SwitchMode)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$clients = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
function Start-ChatClient([string]$nickname, [string]$invite) {
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path (Split-Path -Parent $PSScriptRoot) 'PSChat.exe'
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.StandardOutputEncoding = $utf8
    $start.StandardInputEncoding = $utf8
    $client = [System.Diagnostics.Process]::Start($start)
    $clients.Add($client)
    $client.StandardInput.WriteLine($nickname)
    $client.StandardInput.WriteLine($invite)
    return $client
}
function Wait-ChatLine($client, [string]$needle) {
    $deadline = [DateTime]::UtcNow.AddSeconds(35)
    do {
        $pending = $client.StandardOutput.ReadLineAsync()
        if (!$pending.Wait(20000)) { throw "Timed out waiting for $needle" }
        $line = $pending.Result
        if ($null -eq $line) { throw 'Unexpected exit' }
        Write-Host ($line -replace 'PS[12]-[A-Za-z0-9_-]{26,36}|[0-9]{6}|[A-F0-9]{8}', '[private]')
        if ($line.Contains($needle)) { return $line }
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Missing $needle"
}
try {
    $first = Start-ChatClient 'Host' ''
    $first.StandardInput.WriteLine($(if ($Approve) {'2'} else {''}))
    $line = Wait-ChatLine $first '六位邀请码  '
    $code = [regex]::Match($line, '[0-9]{6}').Value
    if (!$code) { throw 'Missing PIN' }
    $manual = [bool]$Approve
    for ($i=1; $i -lt $Count; $i++) {
        if ($SwitchMode -and $i -gt 1) {
            $manual = !$manual
            $first.StandardInput.WriteLine($(if ($manual) {'/mode approve'} else {'/mode auto'}))
            $line = Wait-ChatLine $first '六位邀请码  '
            $next = [regex]::Match($line,'[0-9]{6}').Value
            if (!$next -or $next -eq $code) { throw 'PIN was not rotated' }
            $code = $next
        }
        $guest = Start-ChatClient "Guest$i" $code
        if ($manual) {
            $screen = Wait-ChatLine $guest '核对码 '
            $fingerprint = [regex]::Match($screen, '[A-F0-9]{8}').Value
            if (!$fingerprint) { throw 'No fingerprint' }
            $null = Wait-ChatLine $first "入房申请 $fingerprint"
            $first.StandardInput.WriteLine('/ok INVALID')
            $null = Wait-ChatLine $first '对应的 8 位核对码'
            if ($i -eq 1) { $first.StandardInput.WriteLine('/ok') }
            else { $first.StandardInput.WriteLine("/ok $fingerprint") }
            $null = Wait-ChatLine $first "已批准 $fingerprint"
        }
        $null = Wait-ChatLine $guest '已连接中转'
        $null = Wait-ChatLine $first "Guest$i 加入了房间"
    }
    $first.StandardInput.WriteLine('/close')
    $null = Wait-ChatLine $first '六位码已停用'
    $first.StandardInput.WriteLine('/renew')
    $renewed = Wait-ChatLine $first '六位邀请码  '
    if ($renewed.Contains($code)) { throw 'PIN did not change' }
    $first.StandardInput.WriteLine('中文测试 🌙 123')
    for ($i=1; $i -lt $Count; $i++) {
        $null = Wait-ChatLine $clients[$i] 'Host  >  中文测试 🌙 123'
    }
    $clients[$Count-1].StandardInput.WriteLine('收到！$x = 42')
    for ($i=0; $i -lt $Count-1; $i++) {
        $null = Wait-ChatLine $clients[$i] ("Guest"+($Count-1)+'  >  收到！$x = 42')
    }
    foreach ($p in $clients) {
        $p.StandardInput.WriteLine('/quit')
        if (!$p.WaitForExit(8000) -or $p.ExitCode -ne 0) { throw 'Exit failed' }
    }
    Write-Host "PASS  $Count clients, all received both broadcasts except own echo"
} finally {
    foreach ($p in $clients) {
        if (!$p.HasExited) { $p.Kill() }
        $p.Dispose()
    }
}
