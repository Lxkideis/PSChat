# Interactive test. Run in a Windows PowerShell or pwsh terminal.
# Use "Guest" as nickname or /name Guest. Send a message, wait for echo and type /q.
param([switch]$Inline,[switch]$Prompt,[switch]$LocalGuest,[switch]$Approve)
if ($LocalGuest) { $Prompt = $true }
$root = Split-Path -Parent $PSScriptRoot
$ErrorActionPreference = 'Stop'
$encoding = [Text.UTF8Encoding]::new($false)
$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = Join-Path $root 'PSChat.exe'
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardInput = $true
$start.RedirectStandardOutput = $true
$start.StandardOutputEncoding = $encoding
$process = [Diagnostics.Process]::Start($start)
$worker = [powershell]::Create()
try {
    $process.StandardInput.WriteLine("Host")
    $process.StandardInput.WriteLine("")
    $process.StandardInput.WriteLine($(if ($Approve) {'2'} else {''}))
    if ($Inline) { $process.StandardInput.WriteLine("/inline") }
    elseif ($Prompt) { $process.StandardInput.WriteLine("/launcher") }
    else { $process.StandardInput.WriteLine("/command") }
    do {
        $line = $process.StandardOutput.ReadLine()
        if ($null -eq $line) { throw 'No invitation' }
        if ($line -cmatch '\u516d\u4f4d\u9080\u8bf7\u7801  ([0-9]{6})') { $testInvite = $Matches[1] }
        if ($line.StartsWith('& {') -or $line.StartsWith("'") -or $line.StartsWith('irm ')) { $command = $line }
    } until ($command -and (!$Prompt -or $testInvite))
    $line = $command
    if (!$Inline) {
        $url = 'https://raw.githubusercontent.com/Lxkideis/PSChat/05cc6c9f73cb82bd6b40de4fcb14220466801468/src/powershell/PSChat.ps1'
        $expected = "'|%{irm $url|iex}"
        if ($Prompt) {
            $url = 'https://is.gd/psfun'
            if ($line -cne "irm $url|iex" -or $line.Length -ne 27) { throw 'Unexpected short command' }
        } elseif (!$line.EndsWith($expected) -or $line.Length -ne 23+$expected.Length -or $line.Substring(0,23) -cnotmatch "^'[a-zA-Z0-9_-]{22}$") {
            throw 'Unexpected command'
        }
        $local = [IO.File]::ReadAllText((Join-Path $root 'src\powershell\PSChat.ps1'))
        if (!$LocalGuest) {
            $remote = Invoke-RestMethod -Uri $url -TimeoutSec 20
            if ($remote -cne $local.Replace("`r`n","`n")) { throw 'Public script differs from checked-in copy' }
        }
        if ($Prompt) {
            # Supply the invitation locally instead of echoing the room secret.
            function Read-Host($Prompt) {
                if ($Prompt.Trim() -match '^\u8bf7\u9009\u62e9$') { return '2' }
                if ($Prompt.Trim() -match '^\u516d\u4f4d\u9080\u8bf7\u7801') { return $testInvite }
                Microsoft.PowerShell.Utility\Read-Host -Prompt $Prompt
            }
        }
    } else {
        $template = Get-Content -LiteralPath (Join-Path $root 'src\powershell\PSChat.ps1') -Encoding UTF8
        $expected = ''
        $inside = $false
        foreach ($row in $template) {
            $row = $row.Trim()
            if ($row -eq '# BEGIN INLINE GUEST') { $inside = $true; continue }
            if ($row -eq '# END INLINE GUEST') { break }
            if (!$inside) { continue }
            if (!$row -or $row.StartsWith('#')) { continue }
            if ($expected -and !$expected.EndsWith('{') -and !$row.StartsWith('}') -and !$row.StartsWith('else')) { $expected += ';' }
            $expected += $row
        }
        if ($line -cnotmatch " 'https://ntfy\.sh/psc1-[a-zA-Z0-9_-]{26}' '[a-zA-Z0-9+/]{43}=' '[a-zA-Z0-9+/]{43}='$") { throw 'Bad room parameters' }
        if ($line.Substring(0,$line.Length-$Matches[0].Length) -cne ($expected+'}')) { throw 'Template mismatch' }
    }
    Write-Host "Invitation matches local template ($($line.Length) chars)"
    $null = $worker.AddScript({
        param($child,$approve)
        while ($null -ne ($row = $child.StandardOutput.ReadLine())) {
            if ($approve -and $row -cmatch '\u5165\u623f\u7533\u8bf7 ([A-F0-9]{8})') {
                $child.StandardInput.WriteLine("/ok " + $Matches[1])
                $approve = $false
            }
            if ($row.Contains("Guest  >  ")) {
                $child.StandardInput.WriteLine("echo OK")
                return $row
            }
        }
    }).AddArgument($process).AddArgument([bool]$Approve)
    $task = $worker.BeginInvoke()
    if ($LocalGuest) { & ([scriptblock]::Create($local)) }
    else { & ([scriptblock]::Create($line)) }
    if (!$task.IsCompleted) { throw 'No message from guest' }
    $worker.EndInvoke($task)
} finally {
    if (!$process.HasExited) {
        $process.StandardInput.WriteLine('/quit')
        if (!$process.WaitForExit(6000)) { $process.Kill() }
    }
    $worker.Dispose()
    $process.Dispose()
}
