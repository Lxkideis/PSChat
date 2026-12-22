$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
Push-Location -LiteralPath $PSScriptRoot
try {
    & $compiler /nologo /target:exe /platform:anycpu /optimize+ /codepage:65001 /r:System.Runtime.Serialization.dll /r:System.Windows.Forms.dll /resource:Guest.ps1,Guest.ps1 /out:PSChat.exe Room.cs Relay.cs Gate.cs PSChat.cs
    if ($LASTEXITCODE -ne 0) { throw "Build failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}
