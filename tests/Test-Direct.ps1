# Loopback only. Exercise the production transport, gate and key handoff.
$ErrorActionPreference='Stop'
$source=[IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\src\powershell\PSChat.ps1'))
$functions=$source.Substring($source.IndexOf('    function Url64'),$source.IndexOf("    $([char]36)invite = ''")-$source.IndexOf('    function Url64'))
. ([scriptblock]::Create($functions))
if (!(PrivateAddress '100.64.0.1') -or (PrivateAddress '8.8.8.8') -or (PrivateAddress '0.0.0.0')) { throw 'Bad address check' }
$relayBase='tcp://127.0.0.1:37621'
$topic='psc1-'+(Url64 (RandomBytes 20)).Substring(0,26)
$gate=@{key='PS2-'+(Url64 (RandomBytes 20)).Substring(0,26)}
$hub=StartHub '127.0.0.1' $topic
$clients=@()
try {
    foreach($approval in @($false,$true)) {
        $null=OpenGate $approval
        if (!$gate.request) { throw 'Gate did not open' }
        $guest=[PowerShell]::Create()
        try {
            $null=$guest.AddScript($functions).AddScript('param($endpoint,$code); $relayBase=$endpoint; RequestRoom $code').AddArgument($relayBase).AddArgument($gate.pin)
            $task=$guest.BeginInvoke()
            $timer=[Diagnostics.Stopwatch]::StartNew()
            while (!$task.IsCompleted -and $timer.Elapsed.TotalSeconds -lt 12) {
                $null=PollGate
                if ($approval -and $gate.pending.Count) { $null=Grant '' }
                Start-Sleep -Milliseconds 20
            }
            if (!$task.IsCompleted) { throw 'Invitation timeout' }
            $result=$guest.EndInvoke($task)
            if ($result[-1] -cne $gate.key) { throw "Handoff failed $($guest.Streams.Error)" }
        } finally { $guest.Dispose() }
    }
    CloseGate
    foreach($n in 1..3) { $clients+=OpenLink "$relayBase/$topic" }
    foreach($n in 1..300) { $clients[0].writer.WriteLine(('x'*24)+$n) }
    foreach($c in $clients[1..2]) {
        foreach($n in 1..300) {
            $line=$c.reader.ReadLineAsync()
            if (!$line.Wait(3000) -or ($line.Result | ConvertFrom-Json).message -cne (('x'*24)+$n)) { throw "Bad packet $n" }
        }
    }
    Write-Host 'PASS  direct auto and manual approval, 300 packets, two recipients'
} finally {
    foreach($c in $clients) { CloseLink $c }
    CloseGate
    StopHub $hub
}
