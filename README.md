# Move-Fortnite

A PowerShell script for Epic Games Launcher bookkeeping. It has two modes:

- **Move** -- update the launcher's records after you relocate a game, avoiding a full re-download.
- **Purge** -- remove every record the launcher holds for a game, so it stops believing the game was ever installed.

Neither mode reads, moves or deletes game files. Despite the name, both work for any Epic game -- move matches on paths, purge matches on the title.

## Move

1. Quit Epic Games Launcher (check the system tray).
2. Move the game folder to the new drive/location.
3. Run the script **as Administrator**:

```powershell
.\Move-Fortnite.ps1 -OldPath "C:\Games\PC\Fortnite" -NewPath "D:\Games\PC\Fortnite"
```

4. Launch Epic Games Launcher. It may show "Verify" the first time -- let it verify the files in-place.

Preview the changes without writing anything:

```powershell
.\Move-Fortnite.ps1 -OldPath "C:\Games\PC\Fortnite" -NewPath "D:\Games\PC\Fortnite" -WhatIf
```

If you are not sure what the old path is, run it with any guess -- when nothing matches, the script lists every install location the launcher currently has on record.

## Purge

Use this when the launcher's records are broken: it offers "Repair" for a game whose files are gone, refuses to uninstall, or keeps pointing at a drive letter that no longer exists.

```powershell
.\Move-Fortnite.ps1 -Purge
```

That is the whole command -- it defaults to Fortnite. Delete the game folder yourself first if you want the disk space back; purge will not touch it either way.

Always worth previewing first, since purge is destructive to launcher state:

```powershell
.\Move-Fortnite.ps1 -Purge -WhatIf
```

Another title:

```powershell
.\Move-Fortnite.ps1 -Purge -AppName "Rocket League"
```

Afterwards, start the launcher: the game should offer **Install**, not Repair.

### Why deleting the manifests is not enough

This is the part that catches people out. Removing the `.item` manifests looks like it works, but the entry comes straight back on the next launch, usually in a "Repair" state and sometimes pointing at a path you never chose.

Launcher builds with `LauncherUsingEOSH = true` (check `HKCU:\SOFTWARE\Epic Games\EpicGamesLauncher`) delegate install tracking to the Epic Online Services helper, which keeps its **own** records as `.egi` files under:

```
<EpicRoot>\EpicOnlineServicesShared\InstallHelper\InstalledItems\
```

Each is named for its installation id and holds the authoritative state:

```json
{"v4":{"installationId":"1C4577...","state":"Installed","dir":"I:\\Games\\PC\\Fortnite\\Fortnite", ...}}
```

Those survive a manifest deletion. On the next start the launcher reads them, finds the files missing, downloads a fresh manifest from Epic and rebuilds the entry. The `.egi` records are the real source of truth, and purge removes them.

### What purge removes

| Record | Location |
| --- | --- |
| Launcher manifests | `Data\Manifests\*.item` |
| Pending (interrupted) manifests | `Data\Manifests\Pending\*.item` |
| EOS install records | `EpicOnlineServices*\InstallHelper\InstalledItems\*.egi` |
| Cached build manifests | `...\InstalledItems\ManifestCache\` |
| Staged manifests | `Data\ManifestTemp\` |
| Selective-download metadata | `Data\SDMeta\` |
| Library entry | `LauncherInstalled.dat` (that entry only) |
| Queued download state | `Data\DownloadManager\*.json` (those entries only) |
| User registry | `HKCU:\SOFTWARE\Epic Games\<AppName>`, plus values naming the app under shared keys |

`LauncherInstalled.dat` and the download state are **edited, not deleted** -- other games' entries are preserved. After removing `.egi` records the helper's `Revision.json` is bumped so the removal is not masked by a cached count.

### What purge deliberately leaves alone

- The install directory and its hidden `.egstore` -- **game files are never touched**
- The game's own user data (settings, keybinds, replays), e.g. `%LOCALAPPDATA%\FortniteGame`
- EOS component records (`overlay.egi`, `service.egi`, `support.egi`)
- Launcher-wide `EMS` config, store `Catalog` and `ContentCache` artwork -- none of these record an installation
- The account's owned-library cache, which reflects what you own rather than what is installed

### Caveats

- `-AppName` is matched literally and case-insensitively against display names, app names, artifact ids, build versions and manifest URLs. A single-word title like `Fortnite` matches everywhere. For a multi-word title, the spaced display name will not match a squashed path form (`Rocket League` vs `RocketLeague/Binaries/...`), so preview with `-WhatIf` and check the list.
- Content and DLC entries carry opaque ids that name nothing. They are claimed by association -- anything sharing a matched install location or installation id is included -- which is how "Fortnite Save the World Content" gets caught.

## Parameters

| Parameter | Mode | Description |
| --- | --- | --- |
| `-OldPath` | Move | Required. The original installation path. |
| `-NewPath` | Move | Required. The new installation path. |
| `-Purge` | Purge | Required. Remove all launcher records for `-AppName`. |
| `-AppName` | Purge | Title to purge. Defaults to `Fortnite`. |
| `-InstallHelperDirectory` | Purge | Override the EOS `InstalledItems` directory holding the `.egi` records. Accepts more than one. Auto-discovered by default. |
| `-ClearWebCache` | Purge | Also delete the launcher's webcache folders. Off by default -- the cache is launcher-wide and clearing it can sign you out. Use it only if the library tile still shows the game after a restart. |
| `-ManifestDirectory` | Both | Override the launcher's `Manifests` directory. Auto-detected by default. In purge mode the sibling caches resolve from it. |
| `-LauncherInstalledDat` | Both | Override the path to `LauncherInstalled.dat`. Auto-detected by default. |
| `-BackupDirectory` | Both | Where to save original copies. Defaults to a timestamped folder under `%LOCALAPPDATA%`. |
| `-NoBackup` | Both | Skip writing backups. |
| `-Force` | Both | Proceed even if the launcher is running, or (move) if the new path does not exist. |
| `-WhatIf` | Both | Show what would change without modifying anything. |

## How it works

Nothing is hardcoded. The `Manifests` directory is read from the launcher's own `AppDataPath` registry value (`HKLM:\SOFTWARE\Epic Games\EpicGamesLauncher`, and the `WOW6432Node` variant), falling back to `%ProgramData%`. `LauncherInstalled.dat` and the EOS `InstallHelper` directories are resolved relative to that same Epic root. All can be overridden if your install is unusual.

For move, the launcher records a game's install path in the `.item` manifests and in `LauncherInstalled.dat`, and both are updated. These files are JSON, so a separator can appear as an escaped backslash (`D:\\Games`), a forward slash (`D:/Games`), or a plain backslash -- and Epic mixes styles within a single value. All three are matched, and each replacement is written back in the style it replaced, so the file's existing formatting survives. Matches must land on a path boundary, so `...\Fortnite` will not corrupt a sibling `...\FortniteBackup`.

Files are written as UTF-8 with no BOM, matching what Epic writes. (Windows PowerShell's `-Encoding UTF8` adds a BOM, which can break the launcher's parser.)

Both modes back up every file they change or remove before touching it, unless `-NoBackup` is passed.

## Requirements

- Windows PowerShell 5.1 or later
- Administrator rights (the records live under protected directories)
- Epic Games Launcher must not be running. For purge this includes `EpicOnlineServicesUserHelper`, which owns the `.egi` records and rewrites them on exit -- the script checks for it and refuses to run until it is gone.
