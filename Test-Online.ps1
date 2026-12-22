# Starts two local clients in a fresh private room. Uses only synthetic data.
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$clients = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
function Start-ChatClient([string]$nickname, [string]$invite) {
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path $PSScriptRoot 'PSChat.exe'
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
        Write-Host ($line -replace 'PS[12]-[A-Za-z0-9_-]{26,36}', '[private]')
        if ($line.Contains($needle)) { return $line }
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Missing $needle"
}
try {
    $first = Start-ChatClient '测试甲' ''
    $line = Wait-ChatLine $first 'PS2-'
    $code = [regex]::Match($line, 'PS2-[A-Za-z0-9_-]{26}').Value
    if (!$code) { throw 'Missing invite' }
    $null = Wait-ChatLine $first '已连接中转'
    $second = Start-ChatClient '测试乙' $code
    $null = Wait-ChatLine $second '已连接中转'
    $null = Wait-ChatLine $first '测试乙 加入了房间'
    $null = Wait-ChatLine $second '测试甲 也在房间里'
    $first.StandardInput.WriteLine('中文测试 🌙 123')
    $null = Wait-ChatLine $second '测试甲  >  中文测试 🌙 123'
    $second.StandardInput.WriteLine('收到！$x = 42')
    $null = Wait-ChatLine $first '测试乙  >  收到！$x = 42'
    foreach ($p in $clients) {
        $p.StandardInput.WriteLine('/quit')
        if (!$p.WaitForExit(8000) -or $p.ExitCode -ne 0) { throw 'Exit failed' }
    }
    Write-Host 'PASS  two-way messaging'
} finally {
    foreach ($p in $clients) {
        if (!$p.HasExited) { $p.Kill() }
        $p.Dispose()
    }
}
