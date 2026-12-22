# Run the production rules offline in both Windows PowerShell and pwsh.
$ErrorActionPreference = 'Stop'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\src\powershell\PSChat.ps1'))
if ($source -notmatch '(?s)# BEGIN SOCIAL(.+?)# END SOCIAL') { throw 'Missing social functions' }
. ([scriptblock]::Create($Matches[1]))
function AssertState($condition,$message) { if (!$condition) { throw $message } }
function Note($message) { $events.Add($message) }
function SendChat($kind,$text) {
    AssertState ($utf.GetByteCount($text) -le 2700) 'oversize payload'
    $packets.Add(@{kind=$kind;text=$text;peer=$id;who=$name})
}
function NewClient($peer,$nick) {
    $members=[ordered]@{}
    $members[$peer]=@{nick=$nick;at=[DateTime]::UtcNow}
    return @{members=$members;leader='';sent=[DateTime]::UtcNow}
}
$utf=[Text.Encoding]::UTF8
$bad='[\p{Cc}]'
$events=[Collections.Generic.List[string]]::new()
$packets=[Collections.Generic.List[object]]::new()
$id='a'*32
$second='b'*32
$third='c'*32
$owner=$true
$name='Alex'
$live=NewClient $id $name
$live.leader=$id
StartRound bomb
AssertState (!$live.board) 'solo game'
HandleChat @{peer=$second;who='Alex';kind='hello'}
AssertState ((Label $id) -ne (Label $second)) 'same name'
HandleChat @{peer=$second;who='Bo';kind='rename'}
AssertState ((Label $second) -eq 'Bo') 'rename'
StartRound bomb
$live.round.answer=47
$seq=$live.board.seq
PlayMove $second $seq 47
PlayMove $id $seq 101
AssertState ($live.board.seq -eq $seq) 'turn and limits'
PlayMove $id $seq 46
PlayMove $second $seq 47
AssertState ($live.board.low -eq 47 -and $live.board.turn -eq $second) 'stale move'
HandleChat @{peer=$third;who='C';kind='hello'}
& {
    $welcome=$packets[-1]
    $owner=$false
    $id=$third
    $live=NewClient $id 'C'
    HandleChat $welcome
    AssertState ($live.members.Count -eq 3 -and $live.board.turn -eq $second) 'late join'
    AssertState (!$live.round -and !$live.board.answer) 'private answer leaked'
    HandleChat @{peer=$live.leader;kind='leave'}
    AssertState (!$live.board -and !$live.leader) 'host departure'
}
PlayMove $second $live.board.seq 48
AssertState ($live.board.turn -eq $id -and $live.board.high -eq 47) 'spectator took a turn'
PlayMove $id $live.board.seq 47
AssertState (!$live.board) 'bomb did not finish'
StartRound 31
for ($i=0;$i -lt 10;$i++) { PlayMove $live.board.turn $live.board.seq 3 }
AssertState ($live.board.high -eq 1) 'overshoot 31'
PlayMove $live.board.turn $live.board.seq 1
AssertState (!$live.board) '31 did not finish'
StartRound math
$seq=$live.board.seq
$answer=$live.round.answer
PlayMove $id $seq 1
PlayMove $second $seq $answer
$count=$packets.Count
PlayMove $third $seq $answer
AssertState (!$live.board -and $packets.Count -eq $count -and $packets[-1].text.Contains('Bo')) 'multiple winners'
StartRound bomb
HandleChat @{peer=$second;kind='leave'}
AssertState (!$live.board -and $live.members.Count -eq 2) 'player departure'
$live.sent=[DateTime]::UtcNow.AddMinutes(-11)
CheckPresence
AssertState ($packets[-1].kind -eq 'pulse') 'missing idle pulse'
$live.members[$third].at=[DateTime]::UtcNow.AddMinutes(-22)
CheckPresence
AssertState ($live.members.Count -eq 1) 'stale member'
HandleChat @{peer=$second;who='Bo';kind='hello'}
HandleChat @{peer=$third;who='C';kind='hello'}
$live.members[$third].at=[DateTime]::UtcNow.AddMinutes(-2)
BeginCheck
HandleChat @{peer=$second;who='Bo';kind='pulse'}
$live.checked=[DateTime]::UtcNow.AddSeconds(-32)
CheckPresence
AssertState ($live.members.Count -eq 2 -and $live.members.Contains($second)) 'manual check'
for($i=0;$i -lt 55;$i++) {
    $live.members[[guid]::NewGuid().ToString('N')]=@{nick=([string][char]0x6797)*24;at=[DateTime]::UtcNow}
}
SendRoster $second
AssertState ($packets[-2].kind -eq 'roster') 'roster chunking'
Write-Host 'PASS  roster, rename, presence, exits, turns, spectators and three games'
