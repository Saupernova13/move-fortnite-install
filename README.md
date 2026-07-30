# Move-Fortnite

A PowerShell script to update Epic Games Launcher manifests after moving a game to a new drive or folder, avoiding a full re-download.

Despite the name, it works for any Epic game -- it matches on paths, not on titles.

## Usage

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

## Parameters

| Parameter | Description |
| --- | --- |
| `-OldPath` | Required. The original installation path. |
| `-NewPath` | Required. The new installation path. |
| `-ManifestDirectory` | Override the launcher's `Manifests` directory. Auto-detected by default. |
| `-LauncherInstalledDat` | Override the path to `LauncherInstalled.dat`. Auto-detected by default. |
| `-BackupDirectory` | Where to save original copies. Defaults to a timestamped folder under `%LOCALAPPDATA%`. |
| `-NoBackup` | Skip writing backups. |
| `-Force` | Proceed even if the launcher is running or the new path does not exist. |
| `-WhatIf` | Show what would change without modifying anything. |

## How it works

The launcher records a game's install path in two places, and both are updated:

- the `.item` manifests in its `Manifests` directory
- `LauncherInstalled.dat`, which backs the library view

Neither location is hardcoded. The `Manifests` directory is read from the launcher's own `AppDataPath` registry value (`HKLM:\SOFTWARE\Epic Games\EpicGamesLauncher`, and the `WOW6432Node` variant), falling back to `%ProgramData%`. `LauncherInstalled.dat` is then resolved relative to that same Epic data directory. Both can be overridden if your install is unusual.

These files are JSON, so a separator can appear as an escaped backslash (`D:\\Games`), a forward slash (`D:/Games`), or a plain backslash -- and Epic mixes styles within a single value. All three are matched, and each replacement is written back in the style it replaced, so the file's existing formatting survives. Matches must land on a path boundary, so `...\Fortnite` will not corrupt a sibling `...\FortniteBackup`.

Files are written as UTF-8 with no BOM, matching what Epic writes. (Windows PowerShell's `-Encoding UTF8` adds a BOM, which can break the launcher's parser.)

## Requirements

- Windows PowerShell 5.1 or later
- Administrator rights (the manifests live under a protected directory)
- Epic Games Launcher must not be running
