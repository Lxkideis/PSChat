# Interactive test. Run in a Windows PowerShell or pwsh terminal.
# Use "Guest" as nickname. Send one message, wait for the echo, then type /q.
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
    $process.StandardInput.WriteLine("/command")
    do {
        $line = $process.StandardOutput.ReadLine()
        if ($null -eq $line) { throw 'No invitation' }
    } until ($line.StartsWith('& {'))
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
