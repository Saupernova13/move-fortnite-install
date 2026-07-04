# Move-Fortnite

A PowerShell script to update Epic Games Launcher manifests after moving Fortnite to a new drive or folder, avoiding a full re-download.

## Usage

1. Quit Epic Games Launcher (check system tray).
2. Move the Fortnite folder to the new drive/location.
3. Run the script **as Administrator**:

```powershell
.\Move-Fortnite.ps1 -OldPath "C:\Games\PC\Fortnite" -NewPath "D:\Games\PC\Fortnite"
```

4. Launch Epic Games Launcher. It may show "Verify" the first time -- let it verify the files in-place.

## How it works

The script finds `.item` manifest files in `C:\ProgramData\Epic\EpicGamesLauncher\Data\Manifests\` that reference the old path and replaces every occurrence with the new path.
