# Package only the documented files. Local sessions and editor files stay out.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = Split-Path -Parent $PSScriptRoot
$files = @(
    'PSChat.exe', 'README.md', 'docs/usage.md', 'docs/development.md', 'docs/images/chat.png',
    'scripts/Build.ps1', 'scripts/Package.ps1', 'scripts/Deploy-Private.ps1',
    'relay/worker.mjs', 'relay/wrangler.json', 'tests/worker.test.mjs', 'docs/private.md',
    'src/host/PSChat.cs', 'src/host/Room.cs', 'src/host/Gate.cs', 'src/host/Relay.cs',
    'src/powershell/PSChat.ps1', 'tests/Test-Guest.ps1', 'tests/Test-Online.ps1', 'tests/Test-Social.ps1', 'tests/Test-Direct.ps1'
)
Push-Location -LiteralPath $root
try {
    & .\scripts\Build.ps1
    foreach ($name in $files) {
        if (!(Test-Path -LiteralPath $name -PathType Leaf)) { throw "Missing file $name" }
    }
    $tempFile = Join-Path $root ([guid]::NewGuid().ToString('N') + '.zip')
    $zip = [IO.Compression.ZipFile]::Open($tempFile, 'Create')
    try {
        foreach ($name in $files) {
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $root $name), $name)
        }
    } finally { $zip.Dispose() }
    Move-Item -LiteralPath $tempFile -Destination (Join-Path $root 'PSChat.zip') -Force
    Write-Host 'Built PSChat.exe and PSChat.zip'
} finally { Pop-Location }
