# PC Setup

Sets up a Windows machine by installing apps straight from their publishers and applying the configuration that goes with them. It is safe to re-run on a machine that's already set up.

## Language

**App**:
A program this setup installs, described by exactly one App Manifest.
_Avoid_: Package, program, software

**App Manifest**:
The JSON file that describes one App: where to get it, how to install it, and which Config Files go with it.
_Avoid_: App config, package definition, recipe

**Source**:
Where an App's installer is fetched from: either a Direct URL or a GitHub Release.
_Avoid_: Origin, feed, repository

**Direct URL**:
A Source that is a stable publisher download link, either one that always points at the latest version or one pinned to a specific version.

**GitHub Release**:
A Source that is the latest release of a GitHub repository, with one asset picked from it by a filename pattern.

**Installer Type**:
The format of what a Source delivers, which determines how it is installed: MSI, EXE, Portable, Script, or Custom. An MSI or EXE may arrive wrapped in an archive.

**Script Install**:
An App installed by running a publisher's PowerShell script rather than an installer program.

**Custom Install**:
An App whose verified download is handed to an install script kept in this repo, for an App whose own installer can't be told where to install.

**Portable App**:
An App delivered as an archive that is extracted into its own folder under Program Files and given a Start Menu shortcut, rather than run as an installer.

**Config File**:
A file kept in this repo that is placed at a target path on the machine after its App is installed.
_Avoid_: Dotfile, settings, config (unqualified)

**Hook**:
An optional script belonging to one App that runs after the App is installed and its Config Files are placed, for setup a manifest can't describe.
_Avoid_: Post-install script, plugin

**Startup Setting**:
Whether an App launches when the user logs in: on, off (including any entries its installer added), or left untouched.
_Avoid_: Autostart, autorun, startup app

**Run**:
One execution of the setup against a machine.
