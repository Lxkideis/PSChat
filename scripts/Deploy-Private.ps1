# Run under the Windows account that will use PSChat.
# All profile material stays outside the checkout. No API token on the command line.
param(
    [ValidateRange(0,16)][int]$Rotate = 0,
    [string]$WranglerJs = '',
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$env:WRANGLER_SEND_METRICS='false'
$env:NODE_USE_SYSTEM_CA='1'
$dir=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PSChat'
$relay=Join-Path (Split-Path -Parent $PSScriptRoot) 'relay'
$ownerPath=Join-Path $dir 'owner.dpapi'
$profilePath=Join-Path $dir 'private.dpapi'
function SaveProtected($path,$object) {
    $s=ConvertTo-SecureString ($object | ConvertTo-Json -Depth 5 -Compress) -AsPlainText -Force
    try { [IO.File]::WriteAllText($path,(ConvertFrom-SecureString $s)) }
    finally { $s.Dispose() }
}
function NewTicket {
    $bytes=[byte[]]::new(32)
    $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+','-').Replace('/','_')
}
function Fingerprint([string]$ticket) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($ticket))).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
if ($WranglerJs) { $WranglerJs=(Resolve-Path $WranglerJs).Path }
if (!$DryRun -and (Test-Path -LiteralPath $ownerPath)) {
    $s=ConvertTo-SecureString ([IO.File]::ReadAllText($ownerPath))
    try { $owner=[Net.NetworkCredential]::new('',$s).Password | ConvertFrom-Json }
    finally { $s.Dispose() }
    if ($owner.name -cnotmatch '^pschat-[0-9a-f]{20}$' -or $owner.keys.Count -ne 17) { throw 'Invalid private state' }
} else {
    if ($Rotate) { throw 'No active deployment' }
    $owner=[pscustomobject]@{name='pschat-'+[guid]::NewGuid().ToString('N').Substring(0,20);keys=@(0..16 | ForEach-Object {NewTicket});site=''}
}
if ($Rotate) { $owner.keys[$Rotate]=NewTicket }
$config=Get-Content -Raw -LiteralPath (Join-Path $relay 'wrangler.json') | ConvertFrom-Json
$config.name=$owner.name
$config.vars.ALLOWED=@($owner.keys | ForEach-Object { Fingerprint $_ })
$file=Join-Path $relay 'deploy.private.json'
if (Test-Path -LiteralPath $file) { throw 'Private deployment already in progress' }
Push-Location -LiteralPath $relay
try {
    [IO.File]::WriteAllText($file,($config | ConvertTo-Json -Depth 8))
    $options=@('deploy','--config',$file)
    if ($DryRun) { $options+='--dry-run' }
    if ($WranglerJs) { $result = & node $WranglerJs @options 2>&1 }
    else { $result = & npx.cmd --yes wrangler@4.176.2 @options 2>&1 }
    $report=($result | Out-String)
    if ($LASTEXITCODE -ne 0) {
        $message=$report.Replace($owner.name,'[private-worker]') -replace '[a-fA-F0-9]{32,}','[id]'
        throw "Deployment failed. $message"
    }
    if ($DryRun) { Write-Host 'Worker dry run OK';return }
    if ($report -notmatch ('https://('+[regex]::Escape($owner.name)+'\.[a-z0-9-]+\.workers\.dev)')) { throw 'Missing workers.dev URL. Confirm the account subdomain is enabled.' }
    $owner.site=$Matches[1]
    $null=[IO.Directory]::CreateDirectory($dir)
    SaveProtected $ownerPath $owner
    $url='https://'+$owner.site+'/verify'
    $verified=$false
    foreach ($attempt in 1..10) {
        try {
            $response=Invoke-WebRequest -UseBasicParsing -Uri $url -Headers @{'X-PSChat-Key'=$owner.keys[0]} -MaximumRedirection 0 -TimeoutSec 10
            if ($response.StatusCode -eq 204) { $verified=$true; break }
        } catch { Start-Sleep -Seconds 4 }
    }
    if (!$verified) { throw 'Cannot verify the deployed worker. Private owner state is saved for retry.' }
    $denied=$false
    try { $null=Invoke-WebRequest -UseBasicParsing -Uri $url -MaximumRedirection 0 -TimeoutSec 10 }
    catch { $denied=([int]$_.Exception.Response.StatusCode -eq 403) }
    if (!$denied) { throw 'Anonymous access check failed' }
    SaveProtected $profilePath @{site=$owner.site;key=$owner.keys[0]}
    Write-Host 'Private relay verified. Anonymous access denied. Owner profile saved.'
} finally {
    if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    Pop-Location
}
