# Registers mpv's file associations so it shows up in Settings > Default apps. Windows won't let a
# script make it the default player, so pick it there once. Safe to re-run; the install folder never moves.
# mpv.com (the console build) so PowerShell waits for it and gets its exit code.
& "$env:ProgramFiles\mpv\mpv.com" --register
if ($LASTEXITCODE -ne 0) { throw "mpv --register exited with code $LASTEXITCODE" }
