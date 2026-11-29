# Offline tests for the engine's pure parts. Run: powershell -NoProfile -File tests\Test-PcSetup.ps1
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\lib\PcSetup.psm1') -Force

$script:failures = 0
function Check([string]$Name, [scriptblock]$Test) {
    try {
        if (& $Test) { Write-Host "ok   $Name" } else { Write-Host "FAIL $Name" -ForegroundColor Red; $script:failures++ }
    } catch { Write-Host "FAIL $Name : $($_.Exception.Message)" -ForegroundColor Red; $script:failures++ }
}
function Throws([scriptblock]$Block, [string]$Like) {
    try { & $Block; return $false } catch { return ($_.Exception.Message -like $Like) }
}

$tmp = Join-Path $env:TEMP ('pc-setup-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    # --- selection
    $none = [bool[]]::new(5)
    Check 'toggle numbers and ranges' { $r = Update-Selection '1 3-4' $none; ($r.Selected -join ',') -eq 'True,False,True,True,False' -and $r.Action -eq 'continue' }
    Check 'toggling twice deselects'   { $r = Update-Selection '2,2' $none; $r.Selected -notcontains $true }
    Check 'reversed range'            { $r = Update-Selection '3-1' $none; ($r.Selected -join ',') -eq 'True,True,True,False,False' }
    Check 'a then n'                  { (Update-Selection 'a' $none).Selected -notcontains $false -and (Update-Selection 'a n' $none).Selected -notcontains $true }
    Check 'empty means install'       { (Update-Selection '  ' $none).Action -eq 'install' }
    Check 'q means quit'              { (Update-Selection 'q' $none).Action -eq 'quit' }
    Check 'out of range is rejected'  { $r = Update-Selection '1 9' $none; $r.Error -like '*out of range*' -and $r.Selected -notcontains $true }
    Check 'garbage is rejected'       { (Update-Selection 'x' $none).Error -like "*'x'*" }

    # --- manifests
    $apps = @(Read-AppManifests (Join-Path $PSScriptRoot '..\apps'))
    Check 'sample manifests load'     { $apps.Count -ge 1 -and ($apps | Where-Object { -not $_.Name }).Count -eq 0 }

    # --- repo contents: the repo is public, and configs/ must match the manifests
    $configRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\configs')).Path
    $configFiles = @(Get-ChildItem $configRoot -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($configRoot.Length + 1) })
    $secretNames = 'service.json', 'RobloxCookies.dat', 'appStorage.json'   # OBS stream key, Roblox login
    $secrets = @($configFiles | Where-Object { ($secretNames -contains (Split-Path -Leaf $_)) -or ($_ -split '\\' -contains 'leveldb') })   # Discord token
    Check 'no secret files in configs/' { if ($secrets) { Write-Host "  secret: $($secrets -join ', ')" }; -not $secrets }
    $referenced = @($apps | ForEach-Object { $_.ConfigFiles } | ForEach-Object { $_.Source -replace '/', '\' })
    $missing = @($referenced | Where-Object { $configFiles -notcontains $_ })
    Check 'every Config File source exists' { if ($missing) { Write-Host "  missing: $($missing -join ', ')" }; -not $missing }
    $orphans = @($configFiles | Where-Object { $referenced -notcontains $_ })
    Check 'every file in configs/ is used' { if ($orphans) { Write-Host "  unused: $($orphans -join ', ')" }; -not $orphans }

    # --- manifest layout: same field order and formatting in every App Manifest
    $fieldOrder = 'name', 'source', 'installer', 'detect', 'configFiles', 'startup', 'sha256', 'allowUnsigned'
    $layout = @(Get-ChildItem (Join-Path $PSScriptRoot '..\apps') -Filter *.json | ForEach-Object {
        $raw = [IO.File]::ReadAllText($_.FullName)
        $keys = @(($raw | ConvertFrom-Json).PSObject.Properties.Name)
        $known = @($fieldOrder | Where-Object { $keys -contains $_ })
        if (($keys -join ',') -ne ($known -join ',')) { "$($_.Name): fields $($keys -join ', ')" }
        if ($raw -notmatch '\n$') { "$($_.Name): no trailing newline" }
        if ($raw -match '(?m)^(  )*( |\t)\S') { "$($_.Name): indent is not 2 spaces" }
    })
    Check 'manifests share one layout' { if ($layout) { $layout | ForEach-Object { Write-Host "  $_" } }; -not $layout }

    $bad = Join-Path $tmp 'bad'; New-Item -ItemType Directory $bad | Out-Null
    Set-Content (Join-Path $bad 'p.json') '{ "name": "Some Tool", "source": { "type": "direct", "url": "https://e/p.zip" }, "installer": { "type": "portable", "exe": "bin\\tool.exe" } }'
    Check 'portable detect path'      { (Read-AppManifest (Join-Path $bad 'p.json')).DetectPath -eq (Join-Path $env:ProgramFiles 'Some Tool\bin\tool.exe') }
    Set-Content (Join-Path $bad 'x.json') '{ "name": "X", "source": { "type": "direct", "url": "https://e/x" }, "installer": { "type": "exe" }, "detect": "C:\\x.exe" }'
    Check 'exe without args rejected' { Throws { Read-AppManifest (Join-Path $bad 'x.json') } "*needs 'args'*" }
    Set-Content (Join-Path $bad 'y.json') '{ "name": "Y", "source": { "type": "ftp" }, "installer": { "type": "msi" }, "detect": "C:\\y.exe" }'
    Check 'unknown source rejected'   { Throws { Read-AppManifest (Join-Path $bad 'y.json') } "*source.type*" }
    Set-Content (Join-Path $bad 'z.json') '{ "name": "Z", "source": { "type": "direct", "url": "https://e/z" }, "installer": { "type": "msi" } }'
    Check 'msi without detect rejected' { Throws { Read-AppManifest (Join-Path $bad 'z.json') } "*'detect' is required*" }
    Set-Content (Join-Path $bad 'h.json') '{ "name": "H", "source": { "type": "direct", "url": "https://e/h" }, "installer": { "type": "msi" }, "detect": "%WINDIR%\\h.exe", "startup": { "args": "-m" } }'
    Set-Content (Join-Path $bad 'h.hook.ps1') '# hook'
    Check 'hook found, env expanded'  { $h = Read-AppManifest (Join-Path $bad 'h.json'); $h.HookPath -and $h.DetectPath -eq "$env:WINDIR\h.exe" -and $h.Startup.args -eq '-m' }

    # --- GitHub assets and checksums
    $assets = @([pscustomobject]@{ name = 'tool-1.0-x64.msi' }, [pscustomobject]@{ name = 'tool-1.0-arm64.msi' }, [pscustomobject]@{ name = 'tool-1.0-x64.zip' })
    Check 'asset pattern picks one'   { (Select-ReleaseAsset $assets '*-x64.msi').name -eq 'tool-1.0-x64.msi' }
    Check 'ambiguous pattern throws'  { Throws { Select-ReleaseAsset $assets '*.msi' } '*matches 2 assets*' }
    Check 'no match throws'           { Throws { Select-ReleaseAsset $assets '*.exe' } '*no release asset*' }
    $h1 = 'a' * 64; $h2 = 'B' * 64
    Check 'checksum line by name'     { (Find-ChecksumInText "$h1  other.zip`n$h2 *tool.zip`n" 'tool.zip') -eq ('b' * 64) }
    Check 'asset-specific lone hash'  { (Find-ChecksumInText "$h1`n" 'tool.zip' -AssetSpecific) -eq $h1 }
    Check 'certutil format'           { (Find-ChecksumInText "SHA256 hash of tool.zip:`r`n$h1`r`nCertUtil: -hashfile command completed successfully.`r`n" 'tool.zip' -AssetSpecific) -eq $h1 }
    Check 'lone hash ignored in shared file' { $null -eq (Find-ChecksumInText "$h1`n" 'tool.zip') }
    Check 'missing name gives null'   { $null -eq (Find-ChecksumInText "$h1  a.zip`n$h2  b.zip" 'c.zip') }

    Check 'url template {version}'    { (Expand-SourceUrl 'https://h/DDU%20v{version}_setup.exe' 'v18.1.6.3') -eq 'https://h/DDU%20v18.1.6.3_setup.exe' }
    Check 'url template {tag}'        { (Expand-SourceUrl 'https://h/{tag}/x.zip' 'v2.0') -eq 'https://h/v2.0/x.zip' }
    Set-Content (Join-Path $bad 'g.json') '{ "name": "G", "source": { "type": "github", "repo": "o/r", "asset": "*.exe", "url": "https://h/{version}" }, "installer": { "type": "exe", "args": "" }, "detect": "C:\\g.exe" }'
    Check 'asset and url both rejected' { Throws { Read-AppManifest (Join-Path $bad 'g.json') } "*either 'asset' or*" }
    # --- startup command parsing
    Check 'quoted command'            { (Get-CommandExecutable '"C:\Program Files\A\a.exe" --min') -eq 'C:\Program Files\A\a.exe' }
    Check 'unquoted with spaces'      { (Get-CommandExecutable 'C:\Program Files\A\a.exe --min') -eq 'C:\Program Files\A\a.exe' }
    Check 'env var command'           { (Get-CommandExecutable '%WINDIR%\x.exe') -eq "$env:WINDIR\x.exe" }
    Check 'path inside dir'           { (Test-PathInside 'C:\Apps\Foo\bin\a.exe' 'C:\Apps\Foo') -and -not (Test-PathInside 'C:\Apps\FooBar\a.exe' 'C:\Apps\Foo') }

    # --- archive flattening
    $one = Join-Path $tmp 'one'; New-Item -ItemType Directory "$one\tool-1.0" -Force | Out-Null; Set-Content "$one\tool-1.0\t.exe" ''
    $flat = Join-Path $tmp 'flat'; New-Item -ItemType Directory $flat | Out-Null; Set-Content "$flat\t.exe" ''; Set-Content "$flat\README" ''
    Check 'single top folder unwrapped' { (Get-Item (Get-ArchiveRoot $one)).FullName -eq (Get-Item "$one\tool-1.0").FullName }   # FullName: CI's TEMP is an 8.3 short path
    Check 'flat archive left as is'     { (Get-ArchiveRoot $flat) -eq $flat }

    # --- Config Files
    $configs = Join-Path $tmp 'configs'; New-Item -ItemType Directory "$configs\app" -Force | Out-Null
    Set-Content "$configs\app\settings.json" 'new'
    $target = Join-Path $tmp 'target\sub\settings.json'
    $app = [pscustomobject]@{ ConfigFiles = @([pscustomobject]@{ Source = 'app\settings.json'; Target = $target }) }
    Install-ConfigFiles $app $configs
    Check 'config placed, parent created' { (Get-Content $target) -eq 'new' -and -not (Test-Path "$target.bak") }
    Set-Content $target 'old'
    Install-ConfigFiles $app $configs
    Check 'differing file backed up'  { (Get-Content $target) -eq 'new' -and (Get-Content "$target.bak") -eq 'old' }
    Remove-Item "$target.bak"
    Install-ConfigFiles $app $configs
    Check 'identical file not backed up' { -not (Test-Path "$target.bak") }

    # --- Startup Setting parsing
    $j = { param($s) ConvertTo-StartupSetting ($s | ConvertFrom-Json) 'x' }
    Check 'startup omitted'           { $null -eq (ConvertTo-StartupSetting $null 'x') }
    Check 'startup true'              { $s = & $j 'true'; $s.Mode -eq 'on' -and $s.Args -eq '' }
    Check 'startup false'             { $s = & $j 'false'; $s.Mode -eq 'off' -and $s.Disable.Count -eq 0 }
    Check 'startup with args'         { $s = & $j '{ "args": "--min" }'; $s.Mode -eq 'on' -and $s.Args -eq '--min' }
    Check 'startup with disable'      { $s = & $j '{ "disable": ["Discord"] }'; $s.Mode -eq 'off' -and $s.Disable[0] -eq 'Discord' }
    Check 'args and disable rejected' { Throws { & $j '{ "args": "", "disable": [] }' } "*not both*" }
    Check 'startup string rejected'   { Throws { & $j '"yes"' } "*'startup' must be*" }

    # --- script installers and installers inside archives
    Set-Content (Join-Path $bad 's.json') '{ "name": "S", "source": { "type": "direct", "url": "https://e/run.ps1" }, "installer": { "type": "script", "args": "-x" }, "detect": "C:\\s.exe" }'
    Check 'script installer accepted' { (Read-AppManifest (Join-Path $bad 's.json')).InstallerType -eq 'script' }
    Set-Content (Join-Path $bad 'e.json') '{ "name": "E", "source": { "type": "direct", "url": "https://e/e.zip" }, "installer": { "type": "portable", "exe": "e.exe", "extract": "*.exe" } }'
    Check 'extract rejected for portable' { Throws { Read-AppManifest (Join-Path $bad 'e.json') } "*'extract' only applies*" }
    Set-Content (Join-Path $bad 'c.json') '{ "name": "C", "source": { "type": "direct", "url": "https://e/c.exe" }, "installer": { "type": "custom" }, "detect": "C:\\c.exe" }'
    Check 'custom without install script rejected' { Throws { Read-AppManifest (Join-Path $bad 'c.json') } "*needs apps/c.install.ps1*" }
    Set-Content (Join-Path $bad 'c.install.ps1') 'param($Installer)'
    Check 'custom install script found' { (Read-AppManifest (Join-Path $bad 'c.json')).InstallScript -eq (Join-Path $bad 'c.install.ps1') }
    $zsrc = Join-Path $tmp 'zsrc'; New-Item -ItemType Directory "$zsrc\inner" -Force | Out-Null
    Set-Content "$zsrc\inner\tool.1.0.install.x64.exe" 'x'; Set-Content "$zsrc\readme.txt" 'r'
    Compress-Archive -Path "$zsrc\*" -DestinationPath "$tmp\w.zip"
    $wd = Join-Path $tmp 'wd'; New-Item -ItemType Directory $wd | Out-Null
    Check 'installer found inside archive' { (Split-Path -Leaf (Expand-Installer "$tmp\w.zip" 'tool.*.install.x64.exe' $wd)) -eq 'tool.1.0.install.x64.exe' }
    $wd2 = Join-Path $tmp 'wd2'; New-Item -ItemType Directory $wd2 | Out-Null
    Check 'missing installer in archive throws' { Throws { Expand-Installer "$tmp\w.zip" '*.msi' $wd2 } '*0 files matching*' }

    # --- Startup scan (read-only)
    Check 'startup scan of unrelated dir is empty' { @(Find-StartupEntries $tmp).Count -eq 0 }
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force
}

if ($script:failures) { Write-Host "$script:failures failed" -ForegroundColor Red; exit 1 }
Write-Host 'all passed'
