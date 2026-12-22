# Default and -LocalWorker stay on loopback. -PrivateRelay explicitly tests the deployed Worker.
param([switch]$LocalWorker,[switch]$PrivateRelay)
if($LocalWorker -and $PrivateRelay){throw 'Choose one mode'}
$ErrorActionPreference='Stop'
$source=[IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\src\powershell\PSChat.ps1'))
$functions=$source.Substring($source.IndexOf('    function Url64'),$source.IndexOf("    $([char]36)invite = ''")-$source.IndexOf('    function Url64'))
if ($LocalWorker) { $functions=$functions.Replace("StartsWith('wss://')","StartsWith('ws://127.0.0.1:18787/')") }
. ([scriptblock]::Create($functions))
if (!(PrivateAddress '100.64.0.1') -or (PrivateAddress '8.8.8.8') -or (PrivateAddress '0.0.0.0')) { throw 'Bad address check' }
$relayBase='tcp://127.0.0.1:37621'
$topic='psc1-'+(Url64 (RandomBytes 20)).Substring(0,26)
$gate=@{key='PS2-'+(Url64 (RandomBytes 20)).Substring(0,26)}
if ($PrivateRelay) {
    $cloud=ReadPrivateFile $profilePath
    if (!(CheckProfile $cloud)) { throw 'Invalid profile' }
    $relayBase='wss://'+$cloud.site
} elseif ($LocalWorker) {
    $cloud=@{site='127.0.0.1';key=('A'*43)}
    $relayBase='ws://127.0.0.1:18787'
} else { $hub=StartHub '127.0.0.1' $topic }
$clients=@()
try {
    foreach($approval in @($false,$true)) {
        $null=OpenGate $approval
        if (!$gate.request) { throw 'Gate did not open' }
        $guest=[PowerShell]::Create()
        try {
            $null=$guest.AddScript($functions).AddScript('param($endpoint,$code,$profileData); $relayBase=$endpoint; $cloud=$profileData; RequestRoom $code').AddArgument($relayBase).AddArgument($gate.pin).AddArgument($cloud)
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
    if($cloud){
        & {
            $cloud=@{site=$cloud.site;key=(Url64 (RandomBytes 32))}
            $rejected=$false
            try { $test=OpenLink "$relayBase/$topic" } catch { $rejected=$true }
            if(!$rejected){CloseLink $test;throw 'Bad ticket was accepted'}
        }
        foreach($n in 1..3){$clients+=OpenLink "$relayBase/$topic"}
        $msg=[Convert]::ToBase64String((RandomBytes 3024))
        SendSocket $clients[0] $msg
        foreach($c in $clients[1..2]){
            $read=NextPacket $c
            if(!$read.Wait(6000) -or ((FinishPacket $c $read)|ConvertFrom-Json).message -cne $msg){throw 'Broadcast mismatch'}
        }
        Write-Host 'PASS  WebSocket, private access, both gate modes, 4032 byte fan-out'
        return
    }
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
