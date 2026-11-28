# Engine for pc-setup: reads App Manifests and installs Apps from their Sources.
# Windows PowerShell 5.1 compatible. See GLOSSARY.md for terms.

Set-StrictMode -Version 2.0

$script:TarExe = Join-Path $env:SystemRoot 'System32\tar.exe'
$script:StartMenuDir = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'

# ---------------------------------------------------------------- helpers

function Get-Prop($Object, [string]$Name, $Default = $null) {
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    return $Default
}

function Expand-PathVariables([string]$Path) {
    return [Environment]::ExpandEnvironmentVariables($Path)
}

function Test-PathInside([string]$Path, [string]$Dir) {
    if (-not $Path -or -not $Dir) { return $false }
    $p = $Path.TrimEnd('\') + '\'
    $d = $Dir.TrimEnd('\') + '\'
    return $p.StartsWith($d, [StringComparison]::OrdinalIgnoreCase)
}

# ---------------------------------------------------------------- App Manifests

function Read-AppManifest([string]$Path) {
    $id = [IO.Path]::GetFileNameWithoutExtension($Path)
    try { $json = Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json }
    catch { throw "${id}: invalid JSON: $($_.Exception.Message)" }

    $name = Get-Prop $json 'name'
    if (-not $name) { throw "${id}: 'name' is required" }

    $source = Get-Prop $json 'source'
    $sourceType = Get-Prop $source 'type'
    switch ($sourceType) {
        'direct' { if (-not (Get-Prop $source 'url')) { throw "${id}: direct source needs 'url'" } }
        'github' {
            if (-not (Get-Prop $source 'repo')) { throw "${id}: github source needs 'repo'" }
            $hasAsset = [bool](Get-Prop $source 'asset'); $hasUrl = [bool](Get-Prop $source 'url')
            if ($hasAsset -eq $hasUrl) { throw "${id}: github source needs either 'asset' or a 'url' template with {version}" }
        }
        default { throw "${id}: source.type must be 'direct' or 'github'" }
    }

    $installer = Get-Prop $json 'installer'
    $installerType = Get-Prop $installer 'type'
    $detect = Get-Prop $json 'detect'
    switch ($installerType) {
        'msi' { }
        'exe' { if ($null -eq (Get-Prop $installer 'args')) { throw "${id}: exe installer needs 'args' (its silent switches)" } }
        'portable' { if (-not (Get-Prop $installer 'exe')) { throw "${id}: portable installer needs 'exe'" } }
        'script' { }
        'custom' { }
        default { throw "${id}: installer.type must be 'msi', 'exe', 'portable', 'script' or 'custom'" }
    }
    $installScript = Join-Path (Split-Path -Parent $Path) "$id.install.ps1"
    if ($installerType -eq 'custom' -and -not (Test-Path -LiteralPath $installScript)) {
        throw "${id}: custom installer needs apps/$id.install.ps1"
    }
    if ((Get-Prop $installer 'extract') -and $installerType -notin 'msi', 'exe') {
        throw "${id}: 'extract' only applies to msi and exe installers"
    }

    $installDir = $null
    if ($installerType -eq 'portable') {
        $installDir = Join-Path $env:ProgramFiles $name
        $detectPath = Join-Path $installDir (Get-Prop $installer 'exe')
    } else {
        if (-not $detect) { throw "${id}: 'detect' is required for $installerType installers" }
        $detectPath = Expand-PathVariables $detect
        $installDir = Split-Path -Parent $detectPath
    }

    $configFiles = @()
    foreach ($cf in @(Get-Prop $json 'configFiles' @())) {
        if (-not (Get-Prop $cf 'source') -or -not (Get-Prop $cf 'target')) {
            throw "${id}: each configFiles entry needs 'source' and 'target'"
        }
        $configFiles += [pscustomobject]@{ Source = $cf.source; Target = $cf.target }
    }

    $startup = ConvertTo-StartupSetting (Get-Prop $json 'startup') $id

    $hook = Join-Path (Split-Path -Parent $Path) "$id.hook.ps1"

    [pscustomobject]@{
        Id            = $id
        Name          = $name
        Source        = $source
        Installer     = $installer
        InstallerType = $installerType
        DetectPath    = $detectPath
        InstallDir    = $installDir
        ConfigFiles   = $configFiles
        Startup       = $startup
        Sha256        = Get-Prop $json 'sha256'
        AllowUnsigned = [bool](Get-Prop $json 'allowUnsigned' $false)
        HookPath      = $(if (Test-Path -LiteralPath $hook) { $hook } else { $null })
        InstallScript = $(if ($installerType -eq 'custom') { $installScript } else { $null })
    }
}

# Normalises a manifest's 'startup' value to $null (leave alone) or @{ Mode = 'on'|'off'; Args; Disable }.
#   true | { "args": "..." }        -> on
#   false | { "disable": ["Name"] } -> off, also pre-disabling the named Run entries
function ConvertTo-StartupSetting($Value, [string]$Id) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) {
        return [pscustomobject]@{ Mode = $(if ($Value) { 'on' } else { 'off' }); Args = ''; Disable = @() }
    }
    if ($Value -is [pscustomobject]) {
        $args_ = Get-Prop $Value 'args'
        $disable = Get-Prop $Value 'disable'
        if ($null -ne $args_ -and $null -ne $disable) { throw "${Id}: 'startup' can have 'args' or 'disable', not both" }
        if ($null -ne $disable) { return [pscustomobject]@{ Mode = 'off'; Args = ''; Disable = @($disable) } }
        return [pscustomobject]@{ Mode = 'on'; Args = [string]$args_; Disable = @() }
    }
    throw "${Id}: 'startup' must be true, false, { `"args`": `"...`" } or { `"disable`": [...] }"
}

function Read-AppManifests([string]$AppsDir) {
    Get-ChildItem -LiteralPath $AppsDir -Filter '*.json' | Sort-Object Name | ForEach-Object { Read-AppManifest $_.FullName }
}

function Test-AppInstalled($App) {
    return (Test-Path -LiteralPath $App.DetectPath)
}

# ---------------------------------------------------------------- menu selection

# Applies one line of menu input to a selection. Returns
# @{ Action = 'install'|'quit'|'continue'; Selected = bool[]; Error = string }.
function Update-Selection([string]$InputText, [bool[]]$Selected) {
    $sel = [bool[]]$Selected.Clone()
    $count = $sel.Length
    $text = $InputText.Trim()
    if ($text -eq '') { return @{ Action = 'install'; Selected = $sel; Error = $null } }
    if ($text -eq 'q') { return @{ Action = 'quit'; Selected = $sel; Error = $null } }

    foreach ($token in ($text -split '[\s,]+' | Where-Object { $_ })) {
        if ($token -eq 'a') { for ($i = 0; $i -lt $count; $i++) { $sel[$i] = $true }; continue }
        if ($token -eq 'n') { for ($i = 0; $i -lt $count; $i++) { $sel[$i] = $false }; continue }
        if ($token -match '^(\d+)(?:-(\d+))?$') {
            $from = [int]$Matches[1]
            $to = $(if ($Matches[2]) { [int]$Matches[2] } else { $from })
            if ($from -gt $to) { $from, $to = $to, $from }
            if ($from -lt 1 -or $to -gt $count) {
                return @{ Action = 'continue'; Selected = $Selected; Error = "'$token' is out of range 1-$count" }
            }
            for ($i = $from; $i -le $to; $i++) { $sel[$i - 1] = -not $sel[$i - 1] }
            continue
        }
        return @{ Action = 'continue'; Selected = $Selected; Error = "'$token' is not a number, range, a, n or q" }
    }
    return @{ Action = 'continue'; Selected = $sel; Error = $null }
}

function Show-AppMenu($Apps) {
    $selected = [bool[]]::new(@($Apps).Count)
    $installed = @($Apps | ForEach-Object { Test-AppInstalled $_ })
    $message = $null
    while ($true) {
        Clear-Host
        Write-Host 'pc-setup: toggle Apps by number (e.g. 1 3 5-7), a = all, n = none'
        Write-Host 'Enter = install selected, q = quit'
        Write-Host ''
        for ($i = 0; $i -lt $selected.Length; $i++) {
            $mark = $(if ($selected[$i]) { '[x]' } else { '[ ]' })
            $state = $(if ($installed[$i]) { ' (installed, will reinstall)' } else { '' })
            if (-not $selected[$i] -and $installed[$i]) { $state = ' (installed)' }
            Write-Host ('{0,3}. {1} {2}{3}' -f ($i + 1), $mark, $Apps[$i].Name, $state)
        }
        Write-Host ''
        if ($message) { Write-Host $message -ForegroundColor Yellow }
        $line = Read-Host 'Selection'
        if ($null -eq $line) { return @() }   # input closed
        $result = Update-Selection $line $selected
        $selected = $result.Selected
        $message = $result.Error
        if ($result.Action -eq 'quit') { return @() }
        if ($result.Action -eq 'install') {
            if ($selected -notcontains $true) { $message = 'Nothing selected.'; continue }
            return @(for ($i = 0; $i -lt $selected.Length; $i++) { if ($selected[$i]) { $Apps[$i] } })
        }
    }
}

# ---------------------------------------------------------------- download + verification

function Get-GitHubHeaders {
    $h = @{ 'User-Agent' = 'pc-setup'; 'Accept' = 'application/vnd.github+json' }
    if ($env:GITHUB_TOKEN) { $h['Authorization'] = "Bearer $env:GITHUB_TOKEN" }
    return $h
}

# Picks the single asset matching a wildcard pattern, or throws.
function Select-ReleaseAsset($Assets, [string]$Pattern) {
    $matched = @($Assets | Where-Object { $_.name -like $Pattern })
    if ($matched.Count -eq 1) { return $matched[0] }
    $names = ($Assets | ForEach-Object { $_.name }) -join ', '
    if ($matched.Count -eq 0) { throw "no release asset matches '$Pattern' (assets: $names)" }
    throw "'$Pattern' matches $($matched.Count) assets: $(($matched | ForEach-Object { $_.name }) -join ', ')"
}

# Reads a sha256 for $FileName out of checksum-file text: a "<hash>  <name>" line, or, when the
# file is specific to this asset (e.g. tool.zip.sha256, any format such as CertUtil output), its only hash.
function Find-ChecksumInText([string]$Text, [string]$FileName, [switch]$AssetSpecific) {
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$' -and [IO.Path]::GetFileName($Matches[2]) -eq $FileName) {
            return $Matches[1].ToLower()
        }
    }
    if ($AssetSpecific) {
        $hashes = @([regex]::Matches($Text, '(?<![0-9a-fA-F])[0-9a-fA-F]{64}(?![0-9a-fA-F])') | ForEach-Object { $_.Value.ToLower() } | Select-Object -Unique)
        if ($hashes.Count -eq 1) { return $hashes[0] }
    }
    return $null
}

# Fills a URL template from a release tag: {tag} is the tag as-is, {version} drops a leading "v".
function Expand-SourceUrl([string]$Template, [string]$Tag) {
    return $Template.Replace('{tag}', $Tag).Replace('{version}', ($Tag -replace '^[vV]', ''))
}

# Returns @{ Url; FileName; Expected = @(@{ Hash; From }) }.
function Resolve-Download($App) {
    $src = $App.Source
    if ($src.type -eq 'direct') {
        $ext = @{ msi = '.msi'; exe = '.exe'; portable = ''; script = '.ps1' }[$App.InstallerType]
        $leaf = [IO.Path]::GetFileName(([Uri]$src.url).AbsolutePath)
        $archive = $App.InstallerType -eq 'portable' -or (Get-Prop $App.Installer 'extract')
        $fileName = $(if ($archive -and $leaf) { $leaf } else { "$($App.Id)$ext" })
        return @{ Url = $src.url; FileName = $fileName; Expected = @() }
    }

    $release = Invoke-RestMethod -UseBasicParsing -Headers (Get-GitHubHeaders) `
        -Uri "https://api.github.com/repos/$($src.repo)/releases/latest"
    $template = Get-Prop $src 'url'
    if ($template) {
        # The release only says which version is current; the file comes from the publisher's own host.
        $url = Expand-SourceUrl $template $release.tag_name
        $ext = @{ msi = '.msi'; exe = '.exe'; portable = ''; script = '.ps1' }[$App.InstallerType]
        $leaf = [Uri]::UnescapeDataString([IO.Path]::GetFileName(([Uri]$url).AbsolutePath))
        return @{ Url = $url; FileName = $(if ($leaf) { $leaf } else { "$($App.Id)$ext" }); Expected = @() }
    }
    $asset = Select-ReleaseAsset $release.assets $src.asset
    $expected = @()
    $digest = Get-Prop $asset 'digest'
    if ($digest -and $digest -like 'sha256:*') {
        $expected += @{ Hash = $digest.Substring(7).ToLower(); From = 'GitHub asset digest' }
    }
    $checksumAsset = $release.assets | Where-Object {
        $_.name -in @("$($asset.name).sha256", "$($asset.name).sha256sum") -or
        ($_.name -match '(?i)(sha256sums?|checksums?)' -and $_.name -notmatch '(?i)\.(sig|asc|minisig|pem)$')
    }
    foreach ($ca in @($checksumAsset)) {
        $text = (Invoke-WebRequest -UseBasicParsing -Headers @{ 'User-Agent' = 'pc-setup' } -Uri $ca.browser_download_url).Content
        if ($text -is [byte[]]) { $text = [Text.Encoding]::UTF8.GetString($text) }
        $specific = $ca.name -like "$($asset.name).*"
        $hash = Find-ChecksumInText $text $asset.name -AssetSpecific:$specific
        if ($hash) { $expected += @{ Hash = $hash; From = $ca.name } }
    }
    return @{ Url = $asset.browser_download_url; FileName = $asset.name; Expected = $expected }
}

function Assert-Hashes([string]$File, $Expected) {
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $File).Hash.ToLower()
    foreach ($e in $Expected) {
        if ($actual -ne $e.Hash.ToLower()) { throw "SHA-256 mismatch against $($e.From): expected $($e.Hash), got $actual" }
    }
}

function Assert-Signature([string]$File, $App) {
    if ($App.AllowUnsigned) { return }
    $sig = Get-AuthenticodeSignature -LiteralPath $File
    if ($sig.Status -ne 'Valid') {
        throw "$([IO.Path]::GetFileName($File)) signature is $($sig.Status) (set allowUnsigned in the manifest to accept it)"
    }
}

# ---------------------------------------------------------------- installers

function Invoke-Installer([string]$FilePath, [string]$Arguments) {
    $p = $(if ($Arguments) { Start-Process -FilePath $FilePath -ArgumentList $Arguments -Wait -PassThru } else { Start-Process -FilePath $FilePath -Wait -PassThru })
    if ($p.ExitCode -notin 0, 1641, 3010) { throw "installer exited with code $($p.ExitCode)" }
}

# Moves a single top-level folder's contents up, so archives like tool-1.0/tool.exe extract flat.
function Get-ArchiveRoot([string]$Dir) {
    $items = @(Get-ChildItem -LiteralPath $Dir -Force)
    if ($items.Count -eq 1 -and $items[0].PSIsContainer) { return $items[0].FullName }
    return $Dir
}

# Extracts an archive and returns the single file in it matching $Pattern (searched recursively).
function Expand-Installer([string]$Archive, [string]$Pattern, [string]$WorkDir) {
    $out = Join-Path $WorkDir 'installer-extract'
    New-Item -ItemType Directory -Path $out | Out-Null
    & $script:TarExe -xf $Archive -C $out
    if ($LASTEXITCODE -ne 0) { throw "tar could not extract $([IO.Path]::GetFileName($Archive))" }
    $found = @(Get-ChildItem -LiteralPath $out -Recurse -File | Where-Object { $_.Name -like $Pattern })
    if ($found.Count -ne 1) { throw "archive has $($found.Count) files matching '$Pattern' (need exactly 1)" }
    return $found[0].FullName
}

function Install-PortableApp($App, [string]$Archive, [string]$WorkDir) {
    $staging = Join-Path $WorkDir "$($App.Id)-extract"
    New-Item -ItemType Directory -Path $staging | Out-Null
    & $script:TarExe -xf $Archive -C $staging
    if ($LASTEXITCODE -ne 0) { throw "tar could not extract $([IO.Path]::GetFileName($Archive))" }
    $root = Get-ArchiveRoot $staging

    $exeRel = $App.Installer.exe
    $stagedExe = Join-Path $root $exeRel
    if (-not (Test-Path -LiteralPath $stagedExe)) { throw "archive has no '$exeRel'" }
    Assert-Signature $stagedExe $App

    if (Test-Path -LiteralPath $App.InstallDir) { Remove-Item -LiteralPath $App.InstallDir -Recurse -Force }
    New-Item -ItemType Directory -Path $App.InstallDir | Out-Null
    Copy-Item -Path (Join-Path $root '*') -Destination $App.InstallDir -Recurse -Force

    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut((Join-Path $script:StartMenuDir "$($App.Name).lnk"))
    $lnk.TargetPath = $App.DetectPath
    $lnk.WorkingDirectory = $App.InstallDir
    $lnk.Save()

    if (Get-Prop $App.Installer 'path' $false) { Add-UserPath $App.InstallDir }
}

function Add-UserPath([string]$Dir) {
    $current = [Environment]::GetEnvironmentVariable('Path', 'User')
    $entries = @($current -split ';' | Where-Object { $_ })
    if ($entries | Where-Object { $_.TrimEnd('\') -ieq $Dir.TrimEnd('\') }) { return }
    [Environment]::SetEnvironmentVariable('Path', (($entries + $Dir) -join ';'), 'User')
    $env:Path = "$env:Path;$Dir"
}

# ---------------------------------------------------------------- Config Files

function Install-ConfigFiles($App, [string]$ConfigsDir) {
    foreach ($cf in $App.ConfigFiles) {
        $src = Join-Path $ConfigsDir $cf.Source
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { throw "Config File source '$($cf.Source)' not found in configs/" }
        $target = Expand-PathVariables $cf.Target
        $parent = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        if (Test-Path -LiteralPath $target) {
            if ((Get-FileHash -LiteralPath $target).Hash -eq (Get-FileHash -LiteralPath $src).Hash) { continue }
            Copy-Item -LiteralPath $target -Destination "$target.bak" -Force
        }
        Copy-Item -LiteralPath $src -Destination $target -Force
    }
}

# ---------------------------------------------------------------- Startup Setting

$script:RunLocations = @(
    @{ Run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
    @{ Run = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
    @{ Run = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
)

# Extracts the executable path from a Run-key command line.
function Get-CommandExecutable([string]$Command) {
    $c = Expand-PathVariables $Command.Trim()
    if ($c.StartsWith('"')) { return $c.Substring(1, $c.IndexOf('"', 1) - 1) }
    $i = $c.IndexOf('.exe', [StringComparison]::OrdinalIgnoreCase)
    if ($i -ge 0) { return $c.Substring(0, $i + 4) }
    return ($c -split ' ')[0]
}

function Set-StartupApproved([string]$Key, [string]$ValueName, [bool]$Enabled) {
    if (-not (Test-Path $Key)) { New-Item -Path $Key -Force | Out-Null }
    $flag = $(if ($Enabled) { [byte]2 } else { [byte]3 })
    $bytes = [byte[]](@($flag, 0, 0, 0) + [BitConverter]::GetBytes([DateTime]::UtcNow.ToFileTimeUtc()))
    New-ItemProperty -Path $Key -Name $ValueName -PropertyType Binary -Value $bytes -Force | Out-Null
}

# Lists startup entries whose target is inside $Dir, as @{ Approved; Name }.
function Find-StartupEntries([string]$Dir) {
    $found = @()
    foreach ($loc in $script:RunLocations) {
        if (-not (Test-Path $loc.Run)) { continue }
        $key = Get-Item $loc.Run
        foreach ($name in $key.GetValueNames()) {
            $exe = Get-CommandExecutable ([string]$key.GetValue($name))
            if (Test-PathInside $exe $Dir) { $found += @{ Approved = $loc.Approved; Name = $name } }
        }
    }
    $folders = @(
        @{ Dir = [Environment]::GetFolderPath('Startup'); Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' },
        @{ Dir = [Environment]::GetFolderPath('CommonStartup'); Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
    )
    $shell = New-Object -ComObject WScript.Shell
    foreach ($f in $folders) {
        if (-not (Test-Path -LiteralPath $f.Dir)) { continue }
        foreach ($item in Get-ChildItem -LiteralPath $f.Dir -File) {
            $target = $(if ($item.Extension -eq '.lnk') { $shell.CreateShortcut($item.FullName).TargetPath } else { $item.FullName })
            if (Test-PathInside $target $Dir) { $found += @{ Approved = $f.Approved; Name = $item.Name } }
        }
    }
    return $found
}

$script:UserStartupApproved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'

function Set-AppStartup($App) {
    $startup = $App.Startup
    if ($null -eq $startup) { return }
    if ($startup.Mode -eq 'off') {
        foreach ($entry in Find-StartupEntries $App.InstallDir) { Set-StartupApproved $entry.Approved $entry.Name $false }
        foreach ($name in $startup.Disable) { Set-StartupApproved $script:RunLocations[0].Approved $name $false }
        return
    }
    # On: enable the App's own startup entries if it registered any; otherwise use our Startup-folder shortcut.
    $ours = "$($App.Name).lnk"
    $theirs = @(Find-StartupEntries $App.InstallDir | Where-Object { -not ($_.Approved -eq $script:UserStartupApproved -and $_.Name -eq $ours) })
    if ($theirs.Count) {
        foreach ($entry in $theirs) { Set-StartupApproved $entry.Approved $entry.Name $true }
        return
    }
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Startup')) $ours))
    $lnk.TargetPath = $App.DetectPath
    $lnk.Arguments = $startup.Args
    $lnk.WorkingDirectory = Split-Path -Parent $App.DetectPath
    $lnk.Save()
    Set-StartupApproved $script:UserStartupApproved $ours $true
}

# ---------------------------------------------------------------- one App, end to end

function Install-App($App, [string]$ConfigsDir, [string]$WorkDir) {
    $dl = Resolve-Download $App
    $appDir = Join-Path $WorkDir $App.Id
    New-Item -ItemType Directory -Path $appDir | Out-Null
    $file = Join-Path $appDir $dl.FileName
    Write-Host "  downloading $($dl.Url)"
    Invoke-WebRequest -UseBasicParsing -Uri $dl.Url -OutFile $file

    $expected = @($dl.Expected)
    if ($App.Sha256) { $expected += @{ Hash = $App.Sha256; From = 'manifest sha256' } }
    Assert-Hashes $file $expected

    $pattern = Get-Prop $App.Installer 'extract'
    if ($pattern) { $file = Expand-Installer $file $pattern $appDir }

    Write-Host "  installing ($($App.InstallerType))"
    switch ($App.InstallerType) {
        'script' {
            Assert-Signature $file $App
            $scriptArgs = Get-Prop $App.Installer 'args' ''
            Invoke-Installer 'powershell.exe' ('-NoProfile -ExecutionPolicy Bypass -File "{0}" {1}' -f $file, $scriptArgs).Trim()
        }
        'msi' {
            Assert-Signature $file $App
            Invoke-Installer 'msiexec.exe' ('/i "{0}" /qn /norestart {1}' -f $file, (Get-Prop $App.Installer 'args' ''))
        }
        'exe' {
            Assert-Signature $file $App
            Invoke-Installer $file $App.Installer.args
        }
        'portable' { Install-PortableApp $App $file $appDir }
        'custom' {
            Assert-Signature $file $App
            & $App.InstallScript -Installer $file
        }
    }
    if (-not (Test-AppInstalled $App)) { throw "installer finished but '$($App.DetectPath)' does not exist" }

    if ($App.ConfigFiles.Count) { Write-Host '  placing Config Files'; Install-ConfigFiles $App $ConfigsDir }
    if ($null -ne $App.Startup) { Write-Host '  applying Startup Setting'; Set-AppStartup $App }
    if ($App.HookPath) { Write-Host '  running Hook'; & $App.HookPath }
}

function Invoke-PcSetup($Apps, [string]$ConfigsDir) {
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $workDir = Join-Path $env:TEMP ("pc-setup-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $workDir | Out-Null
    $results = @()
    try {
        foreach ($app in $Apps) {
            Write-Host "==> $($app.Name)" -ForegroundColor Cyan
            try {
                Install-App $app $ConfigsDir $workDir
                $results += [pscustomobject]@{ App = $app.Name; Result = 'OK'; Detail = '' }
            } catch {
                Write-Host "  FAILED: $($_.Exception.Message)" -ForegroundColor Red
                $results += [pscustomobject]@{ App = $app.Name; Result = 'FAILED'; Detail = $_.Exception.Message }
            }
        }
    } finally {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    return $results
}

Export-ModuleMember -Function Expand-SourceUrl, ConvertTo-StartupSetting, Expand-Installer, Read-AppManifest, Read-AppManifests, Test-AppInstalled, Update-Selection, Show-AppMenu,
    Select-ReleaseAsset, Find-ChecksumInText, Get-CommandExecutable, Test-PathInside, Get-ArchiveRoot,
    Find-StartupEntries, Install-ConfigFiles, Install-App, Invoke-PcSetup
