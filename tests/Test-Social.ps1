# Run the production rules offline in both Windows PowerShell and pwsh.
$ErrorActionPreference = 'Stop'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\src\powershell\PSChat.ps1'))
if ($source -notmatch '(?s)# BEGIN SOCIAL(.+?)# END SOCIAL') { throw 'Missing social functions' }
. ([scriptblock]::Create($Matches[1]))
function AssertState($condition,$message) { if (!$condition) { throw $message } }
function Note($message) { $events.Add($message) }
function SendChat($kind,$text) {
    if($offline){throw 'simulated relay failure'}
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
foreach($case in @(@('8/(3-8/3)','8 8 3 3'),@('(1+2)*8/1','1 2 1 8'),@('6/(1-3/4)','1 3 4 6'))) {
    AssertState (IsTwentyFour $case[0] $case[1]) "fraction $case"
}
foreach($badExpr in @('1+2+3+4','1*2*3*4+0','12+3*4','24','(1+3)*(4+2);exit','1*2*3*4)','1 2*3*4','1+2*3/0')) {
    AssertState (!(IsTwentyFour $badExpr '1 2 3 4')) "accepted invalid expression $badExpr"
}
AssertState (!(IsTwentyFour '8/(3-3)*8' '3 3 8 8')) 'division by zero'
foreach($n in 1..100) {
    $sample=Deal24
    AssertState (IsTwentyFour $sample.answer $sample.hint) "bad puzzle $($sample.answer) $($sample.hint)"
}
StartRound '24'
$seq=$live.board.seq
PlayMove $second $seq 2
AssertState ($seq -eq $live.board.seq) 'numeric move changed 24'
HandleChat @{peer=$second;who='Bo';kind='answer';text=($seq+' '+$live.round.answer)}
AssertState (!$live.board -and $packets[-1].text.Contains('Bo')) '24 winner'
StartRound 'head'
$seq=$live.board.seq
$cards=HeadCards $live.board.hint
AssertState ($cards.Count -eq 2 -and $cards[$id] -ne $cards[$second]) 'cards'
foreach($who in @($id,$second)) {
    & {
        $id=$who
        $events.Clear()
        ReadBoard (BoardWire $live.board)
        AssertState (!(($events -join ' ').Contains($cards[$id]))) 'own card shown'
        $other=@($cards.Keys | Where-Object {$_ -ne $id})[0]
        AssertState (($events -join ' ').Contains($cards[$other])) 'missing other card'
    }
}
SubmitAnswer $third $seq $cards[$second]
SubmitAnswer $second $seq $cards[$id]
AssertState ($live.board.seq -eq $seq) 'invalid head winner'
SubmitAnswer $second $seq $cards[$second]
AssertState (!$live.board -and $packets[-1].text.Contains($cards[$id])) 'missing reveal'
StartRound soup 'Missing'
AssertState (!$live.board) 'unknown moderator'
StartRound soup 'Bo'
AssertState ($live.board.turn -eq $second -and !$live.soup) 'guest nomination'
$seq=$live.board.seq
$n=$packets.Count
SoupCommand 'truth' ''
AssertState ($packets.Count -eq $n) 'owner bypassed moderator'
$room=$live
& {
    $owner=$false
    $leader=$id
    $id=$second
    $name='Bo'
    $live=NewClient $id $name
    $live.members=$room.members
    $live.leader=$leader
    ReadBoard (BoardWire $room.board)
    AssertState ($live.soup.truth -and $packets[-1].text.Contains(' deal ') -and !$packets[-1].text.Contains($live.soup.truth)) 'soup leak'
    SoupEvent $leader $seq 'end' 'forged'
    AssertState ($live.board.seq -eq $seq) 'forged end'
    SoupEvent $leader $seq 'ask' 'A'
    SoupEvent $leader $seq 'guess' 'B'
    SoupCommand 'no' '1'
    AssertState ($packets[-1].text.Contains('A')) 'reply index'
    SoupCommand 'correct' '1'
    AssertState ($live.board.seq -eq $seq) 'question marked as win'
    SoupCommand 'correct' '2'
    AssertState (!$live.board -and $packets[-1].text.Contains('Alex')) 'guest verdict'
}
HandleChat $packets[$n]
AssertState ($live.board.hint -ne '?' -and !$live.soup) 'guest prompt'
HandleChat $packets[-1]
AssertState (!$live.board -and !$live.round) 'owner cleanup'
StartRound soup
AssertState ($live.board.turn -eq $id -and $live.soup.truth) 'owner moderator'
SoupCommand 'truth' ''
AssertState (!$live.board) 'owner reveal'
foreach($k in 1..22){$pick=DrawSoup; AssertState ($pick.Count -eq 4) 'deck rollover'}
for($i=0;$i -lt 55;$i++) {
    $live.members[[guid]::NewGuid().ToString('N')]=@{nick=([string][char]0x6797)*24;at=[DateTime]::UtcNow}
}
SendRoster $second
AssertState ($packets[-2].kind -eq 'roster') 'roster chunking'
StartRound bomb
$offline=$true
StopGame
AssertState (!$live.board -and !$live.round -and $live.members.Count -gt 1) 'offline host stop'
$offline=$false
StartRound math
$guestBoard=BoardWire $live.board
& {
    $owner=$false
    $live=NewClient $second 'Bo'
    ReadBoard $guestBoard
    $offline=$true
    StopGame
    ReadBoard $guestBoard
    AssertState (!$live.board -and $live.sittingOut) 'offline guest stop'
    ReadBoard '-'
    ReadBoard $guestBoard
    AssertState ($live.board.mode -eq 'math') 'new game after stop'
}
Write-Host 'PASS  roster, six games, offline host and guest stop, 100 hands and guest moderation'
