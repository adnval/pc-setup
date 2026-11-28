# Fishstrap's -quiet install always goes to %LOCALAPPDATA%\Fishstrap. But Fishstrap installs itself
# into the folder it runs from when that folder holds only Fishstrap.exe, Settings.json and State.json
# (its "portable run" check in App.xaml.cs), so stage it in C:\Games\Fishstrap and run it there.
# On a PC where it's already installed there, the uninstall entry points at this folder and the
# run just replaces Fishstrap.exe with the verified download.
param([Parameter(Mandatory)][string]$Installer)

$dir = 'C:\Games\Fishstrap'
$exe = Join-Path $dir 'Fishstrap.exe'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
foreach ($name in 'Settings.json', 'State.json') {
    $path = Join-Path $dir $name
    if (-not (Test-Path -LiteralPath $path)) { [IO.File]::WriteAllText($path, '{}') }
}
Copy-Item -LiteralPath $Installer -Destination $exe -Force
$p = Start-Process -FilePath $exe -ArgumentList '-quiet' -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "Fishstrap exited with code $($p.ExitCode)" }
