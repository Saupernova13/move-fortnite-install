# Move-Fortnite

A PowerShell script for Epic Games Launcher bookkeeping. It has three modes:

- **Move** -- update the launcher's records after you relocate a game, avoiding a full re-download.
- **Purge** -- remove every record the launcher holds for a game, so it stops believing the game was ever installed.
- **Merge** -- the inverse: register a copy of a game you already have, so the launcher shows it as installed instead of offering to download it.

No mode ever moves or deletes game files. Despite the name, all three work for any Epic game -- move matches on paths, purge matches on the title, merge reads the identity out of the copy itself.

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

## Merge

Use this when you have the game on disk but the launcher does not know about it -- a fresh launcher install, a copy restored from a backup or another PC, or the state left behind by `-Purge`.

Point it at the install folder, or at any file inside it. The game executable is the obvious thing to hand it:

```powershell
.\Move-Fortnite.ps1 -Merge "G:\Games\PC\Fortnite\FortniteGame\Binaries\Win64\FortniteClient-Win64-Shipping.exe"
```

Either of these does the same thing -- the install root is found by walking up to the `.egstore` folder:

```powershell
.\Move-Fortnite.ps1 -Merge "G:\Games\PC\Fortnite"
.\Move-Fortnite.ps1 -Merge "G:\Games\PC\Fortnite" -WhatIf
```

Afterwards, start the launcher: the title shows as installed and the button reads **Launch**.

### .egstore is required

Merge reads the copy's own `.egstore` folder -- the hidden directory Epic writes inside every install. It contains:

- `<id>.manifest` -- the build manifest, which is how the launcher identifies an install. It carries the app name, the exact build version and the launch executable.
- `<id>.mancpn` -- the catalog namespace and item id that tie the install to your account's entitlement.

**Neither can be reconstructed from the game files.** A copy made without hidden files cannot be merged, and the script says so rather than writing a broken record. If that happens, copy the folder again with hidden files included.

Because `.egstore` is hidden, it is the thing most often lost when people copy a game folder by hand -- which is also why a moved install so often triggers a surprise re-download.

### Round-tripping a purge

`-Purge` writes a backup of every record it removes. Hand that folder back to merge and the original records are restored verbatim and repointed at wherever the game now lives:

```powershell
.\Move-Fortnite.ps1 -Merge "G:\Games\PC\Fortnite" -FromBackup "$env:LOCALAPPDATA\Move-Fortnite\Purge\20260812-131500"
```

This is strictly better than synthesis when it is available. The build manifest does not carry everything Epic's records held -- install tags, install components, CDN base URLs, ignored process names, DLC expectations -- so a synthesised record is a good reconstruction rather than a byte-perfect one, and the launcher may run a verification pass before letting you play. A restore from backup keeps all of it, including content entries like "Fortnite Save the World" whose catalog identity is not recoverable from the copy alone (they ship without a `.mancpn`).

### What merge writes

| Record | Location |
| --- | --- |
| Launcher manifest | `Data\Manifests\<id>.item` |
| EOS install record | `EpicOnlineServicesShared\InstallHelper\InstalledItems\<id>.egi` |
| Library entry | `LauncherInstalled.dat` |
| Helper revision | `...\InstalledItems\Revision.json`, created if absent |

All three records are stamped with the same revision value, in the format Epic uses: a 16-hex tick count followed by the 16-hex revision number. Only the application itself is added to the library list -- content entries are registered but not listed, matching what Epic does.

### Guard rails

- Merge **refuses** if the launcher already has a record for the game, because two records for one title is precisely what wedges the launcher into a stuck "Repair". Purge the old record first. This is deliberately *not* covered by `-Force`, which only overrides the process and path checks; the dedicated `-AllowDuplicate` exists if you really mean it.
- If the launch executable named by the manifest is missing from the folder, merge warns that the copy looks incomplete.

## Parameters

| Parameter | Mode | Description |
| --- | --- | --- |
| `-OldPath` | Move | Required. The original installation path. |
| `-NewPath` | Move | Required. The new installation path. |
| `-Purge` | Purge | Required. Remove all launcher records for `-AppName`. |
| `-AppName` | Purge | Title to purge. Defaults to `Fortnite`. |
| `-ClearWebCache` | Purge | Also delete the launcher's webcache folders. Off by default -- the cache is launcher-wide and clearing it can sign you out. Use it only if the library tile still shows the game after a restart. |
| `-Merge` | Merge | Required. Install folder, or any file inside it. The root is found by walking up to `.egstore`. |
| `-FromBackup` | Merge | A backup folder written by `-Purge`. Restores the original records verbatim instead of synthesising them. |
| `-DisplayName` | Merge | Library name to record. Defaults to the app name in the build manifest, which for some titles is an opaque id. |
| `-AllowDuplicate` | Merge | Register even though a record already exists. Not covered by `-Force`, on purpose. |
| `-InstallHelperDirectory` | Purge, Merge | Override the EOS `InstalledItems` directory holding the `.egi` records. Purge accepts more than one and scans them all; merge writes to the first. Auto-discovered by default. |
| `-ManifestDirectory` | All | Override the launcher's `Manifests` directory. Auto-detected by default. In purge mode the sibling caches (`SDMeta`, `ManifestTemp`, `DownloadManager`) resolve from it too, so an override cannot reach the live install. |
| `-LauncherInstalledDat` | All | Override the path to `LauncherInstalled.dat`. Auto-detected by default. |
| `-BackupDirectory` | All | Where to save original copies. Defaults to a timestamped folder under `%LOCALAPPDATA%\Move-Fortnite\`, in a `Backups`, `Purge` or `Merge` subfolder per mode. |
| `-NoBackup` | All | Skip writing backups. |
| `-Force` | All | Proceed even if Epic is running, or (move) if the new path does not exist. Does **not** bypass merge's duplicate-record guard -- that is `-AllowDuplicate`. |
| `-WhatIf` | All | Show what would change without modifying anything. |

## How it works

Nothing is hardcoded. The `Manifests` directory is read from the launcher's own `AppDataPath` registry value (`HKLM:\SOFTWARE\Epic Games\EpicGamesLauncher`, and the `WOW6432Node` variant), falling back to `%ProgramData%`. `LauncherInstalled.dat` and the EOS `InstallHelper` directories are resolved relative to that same Epic root. All can be overridden if your install is unusual.

For move, the launcher records a game's install path in the `.item` manifests and in `LauncherInstalled.dat`, and both are updated. These files are JSON, so a separator can appear as an escaped backslash (`D:\\Games`), a forward slash (`D:/Games`), or a plain backslash -- and Epic mixes styles within a single value. All three are matched, and each replacement is written back in the style it replaced, so the file's existing formatting survives. Matches must land on a path boundary, so `...\Fortnite` will not corrupt a sibling `...\FortniteBackup`.

For merge, the build manifest inside `.egstore` is read directly. Modern ones are Epic's binary BPS format (magic `0x44BEC00C`, optionally zlib-compressed); older ones are plain JSON. Both are handled, and only the leading metadata block is parsed -- the chunk and file lists that make up the bulk of the file are never read.

Files are written as UTF-8 with no BOM, matching what Epic writes. (Windows PowerShell's `-Encoding UTF8` adds a BOM, which can break the launcher's parser.)

Every mode backs up each file it changes or removes before touching it, unless `-NoBackup` is passed.

## Requirements

- Windows PowerShell 5.1 or later
- Administrator rights (the records live under protected directories)
- Epic Games Launcher must not be running, in any mode. The check covers `EpicGamesLauncher`, `EpicWebHelper` and `EpicOnlineServicesUserHelper` -- that last one owns the `.egi` records and rewrites them as it exits, so leaving it running would quietly undo the edits the moment you quit the launcher. The script refuses to run until all three are gone.
