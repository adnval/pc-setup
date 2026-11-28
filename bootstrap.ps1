# Downloads this repo, runs setup.ps1, then deletes the download.
#   irm https://raw.githubusercontent.com/adnval/pc-setup/main/bootstrap.ps1 | iex
# With arguments:
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/adnval/pc-setup/main/bootstrap.ps1))) -All
param([switch]$All, [string[]]$Only, [string]$Branch = 'main')

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$work = Join-Path $env:TEMP ('pc-setup-bootstrap-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $zip = Join-Path $work 'repo.zip'
    Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/adnval/pc-setup/archive/refs/heads/$Branch.zip" -OutFile $zip
    Expand-Archive -LiteralPath $zip -DestinationPath $work
    $setup = Join-Path (Get-ChildItem -LiteralPath $work -Directory | Select-Object -First 1).FullName 'setup.ps1'

    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$setup`"")
    if ($All) { $argList += '-All' }
    if ($Only) { $argList += @('-Only', ($Only -join ',')) }
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -NoNewWindow -Wait -PassThru
    if ($p.ExitCode -ne 0) { Write-Host "pc-setup finished with exit code $($p.ExitCode)" -ForegroundColor Yellow }
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
