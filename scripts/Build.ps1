$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
Push-Location -LiteralPath (Split-Path -Parent $PSScriptRoot)
try {
    $guest = [IO.File]::ReadAllText((Resolve-Path .\src\powershell\PSChat.ps1))
    [void][scriptblock]::Create($guest)
    if ($guest -notmatch '(?s)# BEGIN INLINE GUEST.*# END INLINE GUEST') { throw 'Missing inline guest markers' }
    & $compiler /nologo /target:exe /platform:anycpu /optimize+ /codepage:65001 /r:System.Runtime.Serialization.dll /r:System.Windows.Forms.dll /resource:src\powershell\PSChat.ps1,Join.ps1 /out:PSChat.exe src\host\*.cs
    if ($LASTEXITCODE -ne 0) { throw "Build failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}
