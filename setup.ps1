<#
.SYNOPSIS
    Installs Apps straight from their publishers and applies their Config Files.
.DESCRIPTION
    With no arguments, shows a menu of the App Manifests in apps/ to pick from.
    Relaunches itself as administrator if needed.
.EXAMPLE
    .\setup.ps1
.EXAMPLE
    .\setup.ps1 -Only firefox,vscode
.EXAMPLE
    .\setup.ps1 -All
#>
[CmdletBinding()]
param(
    [switch]$All,
    [string[]]$Only,
    # Internal: set when this script relaunched itself elevated, so the window waits before closing.
    [switch]$Relaunched
)

$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Relaunched')
    if ($All) { $argList += '-All' }
    if ($Only) { $argList += @('-Only', ($Only -join ',')) }
    $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argList -Wait -PassThru
    exit $p.ExitCode
}

Import-Module (Join-Path $PSScriptRoot 'lib\PcSetup.psm1') -Force

$exitCode = 0
try {
    $apps = @(Read-AppManifests (Join-Path $PSScriptRoot 'apps'))
    if ($apps.Count -eq 0) { throw 'No App Manifests found in apps/.' }

    if ($Only) {
        $ids = @($Only | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $unknown = @($ids | Where-Object { $_ -notin $apps.Id })
        if ($unknown) { throw "Unknown App(s): $($unknown -join ', '). Available: $($apps.Id -join ', ')" }
        $chosen = @($apps | Where-Object { $_.Id -in $ids })
    } elseif ($All) {
        $chosen = $apps
    } elseif ([Console]::IsInputRedirected) {
        throw 'No interactive console for the menu. Run setup.ps1 from a PowerShell window, or pass -All or -Only <ids>.'
    } else {
        $chosen = @(Show-AppMenu $apps)
    }

    if ($chosen.Count -gt 0) {
        $results = @(Invoke-PcSetup $chosen (Join-Path $PSScriptRoot 'configs'))
        Write-Host ''
        $results | Format-Table -AutoSize -Wrap | Out-Host
        if ($results | Where-Object { $_.Result -ne 'OK' }) { $exitCode = 1 }
    }
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    $exitCode = 1
}

if ($Relaunched) { Read-Host 'Press Enter to close' | Out-Null }
exit $exitCode
