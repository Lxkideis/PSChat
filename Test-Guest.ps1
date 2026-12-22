# Interactive test. Run in a Windows PowerShell or pwsh terminal.
# Use "Guest" as nickname. Send one message, wait for the echo, then type /q.
param([switch]$Inline,[switch]$Prompt)
$ErrorActionPreference = 'Stop'
$encoding = [Text.UTF8Encoding]::new($false)
$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = Join-Path $PSScriptRoot 'PSChat.exe'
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
    if ($Inline) { $process.StandardInput.WriteLine("/inline") }
    elseif ($Prompt) { $process.StandardInput.WriteLine("/launcher") }
    else { $process.StandardInput.WriteLine("/command") }
    do {
        $line = $process.StandardOutput.ReadLine()
        if ($null -eq $line) { throw 'No invitation' }
        if ($line -cmatch 'PS2-[a-zA-Z0-9_-]{26}') { $testInvite = $Matches[0] }
    } until ($line.StartsWith('& {') -or $line.StartsWith("'") -or $line.StartsWith('irm '))
    if (!$Inline) {
        $url = 'https://raw.githubusercontent.com/Lxkideis/PSChat/ab1dad20bcf/j'
        $expected = "'|%{irm $url|iex}"
        if ($Prompt) {
            $url = 'https://is.gd/pssay'
            if ($line -cne "irm $url|iex" -or $line.Length -ne 27) { throw 'Unexpected short command' }
        } elseif (!$line.EndsWith($expected) -or $line.Length -ne 99 -or $line.Substring(0,23) -cnotmatch "^'[a-zA-Z0-9_-]{22}$") {
            throw 'Unexpected command'
        }
        $remote = Invoke-RestMethod -Uri $url -TimeoutSec 20
        $local = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'j'))
        if ($remote -cne $local.Replace("`r`n","`n")) { throw 'Public script differs from checked-in copy' }
        if ($Prompt) {
            # Supply the invitation locally instead of echoing the room secret.
            function Read-Host($Prompt) {
                if ($Prompt -like 'PSChat invite*') { return $testInvite }
                Microsoft.PowerShell.Utility\Read-Host -Prompt $Prompt
            }
        }
    } else {
        $template = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Guest.ps1') -Encoding UTF8
        $expected = ''
        foreach ($row in $template) {
            $row = $row.Trim()
            if (!$row -or $row.StartsWith('#')) { continue }
            if ($expected -and !$expected.EndsWith('{') -and !$row.StartsWith('}')) { $expected += ';' }
            $expected += $row
        }
        if ($line -cnotmatch " 'https://ntfy\.sh/psc1-[a-zA-Z0-9_-]{26}' '[a-zA-Z0-9+/]{43}=' '[a-zA-Z0-9+/]{43}='$") { throw 'Bad room parameters' }
        if ($line.Replace($Matches[0]," '__URL__' '__KEY__' '__MAC__'") -cne $expected) { throw 'Template mismatch' }
    }
    Write-Host "Invitation matches local template ($($line.Length) chars)"
    $null = $worker.AddScript({
        param($child)
        while ($null -ne ($row = $child.StandardOutput.ReadLine())) {
            if ($row.Contains("Guest  >  ")) {
                $child.StandardInput.WriteLine("echo OK")
                return $row
            }
        }
    }).AddArgument($process)
    $task = $worker.BeginInvoke()
    & ([scriptblock]::Create($line))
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
