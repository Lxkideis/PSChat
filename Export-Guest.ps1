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
    $invite = ''
    if ($secret -isnot [string] -or $secret -cnotmatch '^[A-Za-z0-9_-]{22}([A-Za-z0-9_-]{10})?$') {
        $invite = (Read-Host 'PSChat invite (PS2- or PS1-)').Trim()
        if ($invite -cnotmatch '^(PS2-[a-zA-Z0-9_-]{26}|PS1-[a-zA-Z0-9_-]{36})$') {
            throw 'Invalid invitation'
        }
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
