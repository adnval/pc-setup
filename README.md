# pc-setup

Sets up a Windows machine by installing Apps straight from their publishers, without package managers (see [ADR 0001](docs/adr/0001-install-from-source-without-package-managers.md)), and placing their Config Files. It's safe to re-run. Terms are defined in [GLOSSARY.md](GLOSSARY.md).

## Running

On a fresh machine:

```powershell
irm https://raw.githubusercontent.com/adnval/pc-setup/main/bootstrap.ps1 | iex
```

From a copy of the repo:

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1             # menu
powershell -ExecutionPolicy Bypass -File .\setup.ps1 -All
powershell -ExecutionPolicy Bypass -File .\setup.ps1 -Only 7zip,mpv
```

In the menu, type numbers to toggle Apps (`1 3 5-7`; `a` selects all, `n` none), press Enter to install, or `q` to quit. Selecting an App that's already installed reinstalls it from the latest Source. The script relaunches itself as administrator. Downloads go to a temporary folder that's deleted when the Run ends.

## Adding an App

Add `apps/<id>.json`. The `<id>` is what `-Only` takes, and Apps install in alphabetical order by id.

```jsonc
{
  "name": "mpv",                                  // display name; Portable Apps use it for their folder and shortcut
  "source": { "type": "github", "repo": "shinchiro/mpv-winbuild-cmake", "asset": "mpv-x86_64-2*-git-*.7z" },   // wildcard must match exactly one asset
  //        { "type": "direct", "url": "https://..." }
  //        { "type": "github", "repo": "owner/repo", "url": "https://publisher/app-{version}.exe" }   release gives the version; file comes from the publisher
  "installer": { "type": "portable", "exe": "mpv.exe", "path": true },  // zip/7z/tar extracted to Program Files\<name>
  //           { "type": "exe", "args": "/VERYSILENT" }
  //           { "type": "msi", "args": "OPTIONAL=PROPS" }                      always run with /qn /norestart
  //           { "type": "script", "args": "-flag" }                            a publisher's .ps1, run with powershell -File
  //           { "type": "exe", "extract": "*.install.exe", "args": "/auto" }   msi/exe that ships inside an archive
  //           { "type": "custom" }                                             apps/<id>.install.ps1 -Installer <verified download> does the install
  // "detect": "%ProgramFiles%\\App\\app.exe",    // required for msi/exe/script/custom; proves the App is installed (Portable Apps don't need it)
  "configFiles": [ { "source": "mpv/mpv.conf", "target": "%APPDATA%\\mpv\\mpv.conf" } ],   // source is under configs/
  "startup": false,                               // true | { "args": "..." } | false | { "disable": ["RunName"] } | omit to leave alone
  "sha256": "…",                                  // optional, for a pinned Direct URL
  "allowUnsigned": false                          // set to true to accept installers without a valid Authenticode signature
}
```

- **Verification:** an msi or exe must have a valid Authenticode signature. For a Portable App, the named exe is checked after extraction. GitHub Release downloads are also checked against GitHub's asset digest and any published checksum file. Set `GITHUB_TOKEN` if you hit the API rate limit. To decide on `allowUnsigned`, download the file and run `Get-AuthenticodeSignature <file>`: leave it off when the status is `Valid`.
- **Install folder:** Inno Setup installers (`/VERYSILENT` style) that aren't built for 64-bit land in `Program Files (x86)`. Pass `/DIR="C:\Program Files\<name>"` so `detect` stays predictable.
- **Config Files:** the `source` path is relative to `configs/`. When an existing target file differs, it's saved as `<target>.bak` first. This repo is public: copy only settings files, never ones holding logins or keys (`.gitignore` lists the known ones, and the tests fail on them).
- **Startup:** `false` disables, the same way Task Manager does, every Run-key entry and Startup-folder shortcut that points into the App's folder. `{ "disable": [...] }` does the same, and also disables those Run-key names ahead of time, for Apps that only register themselves the first time they launch (Discord, Spotify). `true` or `{ "args": ... }` first enables any startup entry the App already registered. If there is none, it creates `<name>.lnk` in your Startup folder, with the working directory set to the exe's folder, which OBS needs.
- **Hook:** an optional `apps/<id>.hook.ps1` runs last, for anything else, such as extensions, registry tweaks or scheduled tasks. Write it so it's safe to re-run, and call console executables (such as `mpv.com`, not `mpv.exe`) so PowerShell waits and sees the exit code. A scheduled task must not point at files in this repo, because the bootstrap's copy of the repo is deleted after the Run.

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-PcSetup.ps1
```

CI runs them on every PR, and they must pass before merging to main. Besides the engine, they check that every App Manifest has the same field order and formatting as the example above, and that `configs/` holds exactly the Config Files the manifests name.
