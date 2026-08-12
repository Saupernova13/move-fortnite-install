<#
.SYNOPSIS
    Repoints, removes or recreates a game's Epic Games Launcher records.
.DESCRIPTION
    Three modes. None of them ever moves or deletes game files -- they only edit the
    launcher's own bookkeeping.

    MOVE (default). After physically moving an Epic game installation directory, the
    launcher still points at the old path in its .item manifest files and in
    LauncherInstalled.dat. This locates those files (via the launcher's own registry
    settings, falling back to the ProgramData location) and rewrites every occurrence of
    the old path, so the launcher finds the game without requiring a re-download.

    Paths inside these files are JSON-encoded, so a directory separator may appear as an
    escaped backslash ("C:\\Games"), a forward slash ("C:/Games"), or a plain backslash.
    All three forms are matched, and each replacement is written back using the same
    separator style it replaced.

    PURGE (-Purge). Removes every record the launcher holds for one title, so the launcher
    stops believing it was ever installed and offers a clean "Install" instead of "Repair".
    Delete the game folder yourself first (or leave it -- purge does not care and will not
    touch it).

    Purge exists because deleting the .item manifests is not enough. Launcher builds with
    LauncherUsingEOSH = true delegate install tracking to the Epic Online Services helper,
    which keeps its own records as .egi files under
    <EpicRoot>\EpicOnlineServicesShared\InstallHelper\InstalledItems. Those survive a
    manifest deletion, and on the next start the launcher reads them, finds the files gone,
    re-downloads a manifest from Epic and rebuilds the entry in a "Repair" state. The .egi
    records are the real source of truth and must go too.

    Purge deliberately leaves alone: the install directory and its .egstore, the game's own
    user data (e.g. %LOCALAPPDATA%\FortniteGame), the EOS component records
    (overlay/service/support .egi), and the launcher-wide EMS config, store Catalog and
    ContentCache artwork -- none of which record an installation.

    MERGE (-Merge <path>). The inverse of purge: takes a copy of a game you already have on
    disk and registers it, so a launcher that has no record of it -- a fresh install, or one
    just purged -- shows it as installed rather than offering to download it.

    Merge depends on the hidden .egstore folder inside the copy. It holds the build manifest
    the launcher identifies an install by, and it cannot be reconstructed from the game files,
    so a copy made without hidden files cannot be merged. Identity is read from the manifest
    (app name, build version, launch executable) and from the .mancpn beside it (the catalog
    ids that tie the install to the account entitlement). From those, merge writes the .item
    manifest, the .egi record and the LauncherInstalled.dat entry.

    Records rebuilt this way carry what the copy knows, not everything Epic's own records held
    (install tags, components and CDN URLs are not in the manifest), so the launcher may run a
    verification pass. Passing -FromBackup with a folder written by -Purge avoids that
    entirely, restoring the original records verbatim.

    Despite the name, all three modes work for any Epic game, not just Fortnite.
.PARAMETER OldPath
    Move mode. The original (old) installation path, e.g. "I:\Games\PC\Fortnite\Fortnite"
.PARAMETER NewPath
    Move mode. The new installation path, e.g. "G:\Games\PC\Fortnite"
.PARAMETER Purge
    Purge mode. Remove every launcher record for -AppName. Game files are never touched.
.PARAMETER AppName
    Purge mode. The title to purge. Matched case-insensitively against the display name,
    app name, artifact id, build version and manifest URLs of each record. Defaults to
    "Fortnite".
.PARAMETER InstallHelperDirectory
    Purge mode. Optional override for the EOS InstallHelper "InstalledItems" directory
    holding the .egi records. Auto-discovered by default; may be passed more than once.
.PARAMETER ClearWebCache
    Purge mode. Also delete the launcher's webcache folders. Off by default because the
    cache is launcher-wide and clearing it can sign you out; use it only if the library
    tile still shows the purged game after a restart.
.PARAMETER Merge
    Merge mode. Register an existing copy of a game with the launcher. Pass the install
    folder, or any file inside it (the game executable is the obvious one) -- the folder is
    found by walking up to the hidden .egstore directory.
.PARAMETER FromBackup
    Merge mode. A backup folder written by -Purge. Its .item and .egi records are restored
    verbatim and repointed at the new location, which is exact where synthesis has to guess.
.PARAMETER DisplayName
    Merge mode. Library name to record. Defaults to the app name inside the build manifest,
    which for some titles is an opaque id.
.PARAMETER AllowDuplicate
    Merge mode. Register even though the launcher already has a record for the game. Not
    covered by -Force on purpose: two records for one game is what wedges the launcher into
    a stuck "Repair". Purge the old record instead unless you know why you want both.
.PARAMETER ManifestDirectory
    Optional override for the launcher's Manifests directory. By default it is read from
    the launcher's AppDataPath registry value, falling back to %ProgramData%.
.PARAMETER LauncherInstalledDat
    Optional override for the LauncherInstalled.dat path. By default it is derived from
    the discovered Epic data directory, falling back to %ProgramData%.
.PARAMETER BackupDirectory
    Optional override for where original copies are saved. Defaults to a timestamped
    folder under %LOCALAPPDATA%, falling back to the system temp directory.
.PARAMETER NoBackup
    Skip writing backup copies of the files that are modified or removed.
.PARAMETER Force
    Proceed even if the Epic Games Launcher is running or the new path does not exist.
.EXAMPLE
    .\Move-Fortnite.ps1 -OldPath "I:\Games\PC\Fortnite\Fortnite" -NewPath "G:\Games\PC\Fortnite"
.EXAMPLE
    .\Move-Fortnite.ps1 -OldPath "I:\Games\PC\Fortnite" -NewPath "G:\Games\PC\Fortnite" -WhatIf
.EXAMPLE
    .\Move-Fortnite.ps1 -Purge
.EXAMPLE
    .\Move-Fortnite.ps1 -Purge -WhatIf
.EXAMPLE
    .\Move-Fortnite.ps1 -Purge -AppName "Rocket League"
.EXAMPLE
    .\Move-Fortnite.ps1 -Merge "G:\Games\PC\Fortnite\FortniteGame\Binaries\Win64\FortniteClient-Win64-Shipping.exe"
.EXAMPLE
    .\Move-Fortnite.ps1 -Merge "G:\Games\PC\Fortnite" -WhatIf
.EXAMPLE
    .\Move-Fortnite.ps1 -Merge "G:\Games\PC\Fortnite" -FromBackup "$env:LOCALAPPDATA\Move-Fortnite\Purge\20260812-131500"
.NOTES
    Run this script as Administrator. The Epic Games Launcher must NOT be running in any
    mode: the check covers EpicGamesLauncher, EpicWebHelper and EpicOnlineServicesUserHelper,
    that last one because it owns the .egi records and rewrites them as it exits.
#>

[CmdletBinding(SupportsShouldProcess = $true, DefaultParameterSetName = "Move")]
param (
    [Parameter(Mandatory = $true, ParameterSetName = "Move")]
    [ValidateNotNullOrEmpty()]
    [string]$OldPath,

    [Parameter(Mandatory = $true, ParameterSetName = "Move")]
    [ValidateNotNullOrEmpty()]
    [string]$NewPath,

    [Parameter(Mandatory = $true, ParameterSetName = "Purge")]
    [switch]$Purge,

    [Parameter(ParameterSetName = "Purge")]
    [ValidateNotNullOrEmpty()]
    [string]$AppName = "Fortnite",

    [Parameter(Mandatory = $true, ParameterSetName = "Merge")]
    [ValidateNotNullOrEmpty()]
    [string]$Merge,

    [Parameter(ParameterSetName = "Merge")]
    [string]$FromBackup,

    [Parameter(ParameterSetName = "Merge")]
    [string]$DisplayName,

    [Parameter(ParameterSetName = "Merge")]
    [switch]$AllowDuplicate,

    [Parameter(ParameterSetName = "Purge")]
    [Parameter(ParameterSetName = "Merge")]
    [string[]]$InstallHelperDirectory,

    [Parameter(ParameterSetName = "Purge")]
    [switch]$ClearWebCache,

    [string]$ManifestDirectory,

    [string]$LauncherInstalledDat,

    [string]$BackupDirectory,

    [switch]$NoBackup,

    [switch]$Force
)

$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Stop-WithMessage {
    # Write-Error under "ErrorActionPreference = Stop" terminates immediately and buries
    # the message in a stack trace, so guidance the user needs to act on is printed
    # plainly to the error stream instead.
    param ([string]$Message)

    [Console]::Error.WriteLine("ERROR: $Message")
    exit 1
}

function Get-CommonAppDataPath {
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramData)) {
        return $env:ProgramData
    }
    return [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
}

function Get-EpicDataPath {
    # The launcher records its own data directory here; treat it as authoritative so a
    # relocated or non-default install is still found. Both registry views are opened
    # explicitly: a 32-bit PowerShell host is silently redirected to WOW6432Node, so
    # reading "HKLM:\SOFTWARE\..." through the provider would miss a 64-bit-only key.
    $views = @(
        [Microsoft.Win32.RegistryView]::Registry64,
        [Microsoft.Win32.RegistryView]::Registry32
    )

    foreach ($view in $views) {
        $baseKey = $null
        $subKey = $null
        try {
            $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
                [Microsoft.Win32.RegistryHive]::LocalMachine, $view)
            $subKey = $baseKey.OpenSubKey("SOFTWARE\Epic Games\EpicGamesLauncher")

            if ($subKey) {
                $value = $subKey.GetValue("AppDataPath")
                if ($value -is [string] -and -not [string]::IsNullOrWhiteSpace($value)) {
                    return $value.TrimEnd("\", "/")
                }
            }
        }
        catch {
            # Fall through to the next view, then to the ProgramData default.
        }
        finally {
            if ($subKey) { $subKey.Close() }
            if ($baseKey) { $baseKey.Close() }
        }
    }

    $commonAppData = Get-CommonAppDataPath
    if ([string]::IsNullOrWhiteSpace($commonAppData)) {
        return $null
    }

    return (Join-Path $commonAppData "Epic\EpicGamesLauncher\Data")
}

function Get-LauncherInstalledDatPath {
    param ([string]$EpicDataPath)

    $candidates = New-Object System.Collections.Generic.List[string]

    # <EpicRoot>\EpicGamesLauncher\Data -> <EpicRoot>\UnrealEngineLauncher
    if (-not [string]::IsNullOrWhiteSpace($EpicDataPath)) {
        $launcherDir = Split-Path -Path $EpicDataPath -Parent
        if ($launcherDir) {
            $epicRoot = Split-Path -Path $launcherDir -Parent
            if ($epicRoot) {
                $candidates.Add((Join-Path $epicRoot "UnrealEngineLauncher\LauncherInstalled.dat"))
            }
        }
    }

    $commonAppData = Get-CommonAppDataPath
    if (-not [string]::IsNullOrWhiteSpace($commonAppData)) {
        $candidates.Add((Join-Path $commonAppData "Epic\UnrealEngineLauncher\LauncherInstalled.dat"))
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }

    return $null
}

function Split-IntoSegments {
    param ([string]$Path)
    return @($Path -split '[\\/]+' | Where-Object { $_ -ne "" })
}

function New-PathPattern {
    # Matches the path in any separator style, but only when it ends on a real path
    # boundary. The boundary deliberately excludes whitespace: allowing it would let a
    # truncated "I:\Games\Rocket" match inside "I:\Games\Rocket League" and silently
    # rewrite an unrelated game. Failing to match is the safer outcome, because the
    # caller is then shown the install locations actually on record.
    param ([string[]]$Segments)

    $escaped = @($Segments | ForEach-Object { [regex]::Escape($_) })
    $separator = '(?<sep>\\{1,2}|/)'
    $boundary = '(?=\\{1,2}|/|"|$)'

    return (($escaped -join $separator) + $boundary)
}

function Read-TextFileWithBom {
    param ([string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF

    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    if ($hasBom) {
        $text = $text.Substring(1)
    }

    return [pscustomobject]@{
        Text   = $text
        HasBom = $hasBom
    }
}

function Write-TextFileWithBom {
    # Epic writes these files as UTF-8 without a BOM. Windows PowerShell's
    # "-Encoding UTF8" would add one, which can break the launcher's parser, so write
    # the bytes explicitly and preserve whatever the file already had.
    param (
        [string]$Path,
        [string]$Text,
        [bool]$HasBom
    )

    $encoding = New-Object System.Text.UTF8Encoding($HasBom)
    [System.IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function ConvertFrom-ManifestJson {
    # Returns $null instead of throwing, so one unreadable manifest cannot abort the run.
    param ([string]$Path)

    try {
        return (Read-TextFileWithBom -Path $Path).Text | ConvertFrom-Json
    }
    catch {
        return $null
    }
}

function Assert-Administrator {
    if (-not (Test-IsAdministrator)) {
        Stop-WithMessage "This script must be run as Administrator -- the launcher's records live in protected directories."
    }
}

function Assert-LauncherNotRunning {
    # EpicOnlineServicesUserHelper owns the .egi install records and rewrites them as it
    # exits, so leaving it running would undo a purge the moment the launcher is quit.
    param ([bool]$AllowRunning)

    $running = @(Get-Process -Name "EpicGamesLauncher", "EpicWebHelper", "EpicOnlineServicesUserHelper" -ErrorAction SilentlyContinue)
    if ($running.Count -eq 0) {
        return
    }

    $names = (($running | Select-Object -ExpandProperty ProcessName -Unique) -join ", ")
    if ($AllowRunning) {
        Write-Warning "Epic is running ($names). Continuing because -Force was specified; it may overwrite these edits on exit."
        return
    }

    Stop-WithMessage "Epic is running ($names). Quit the launcher (check the system tray) and let it fully exit, or pass -Force to override."
}

# ---------------------------------------------------------------------------
# Purge helpers
# ---------------------------------------------------------------------------

function Get-EpicRootPath {
    # <EpicRoot>\EpicGamesLauncher\Data -> <EpicRoot>
    param ([string]$EpicDataPath)

    if (-not [string]::IsNullOrWhiteSpace($EpicDataPath)) {
        $launcherDir = Split-Path -Path $EpicDataPath -Parent
        if ($launcherDir) {
            $root = Split-Path -Path $launcherDir -Parent
            if ($root -and (Test-Path -LiteralPath $root -PathType Container)) {
                return $root
            }
        }
    }

    $commonAppData = Get-CommonAppDataPath
    if (-not [string]::IsNullOrWhiteSpace($commonAppData)) {
        return (Join-Path $commonAppData "Epic")
    }

    return $null
}

function Get-InstallHelperDirectories {
    # Both helpers share the InstalledItems layout. "Shared" holds game installs; the other
    # holds EOS's own components (overlay/service/support), which never match an app name
    # and are therefore scanned but left in place.
    param ([string]$EpicRoot)

    $found = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($EpicRoot)) {
        return $found.ToArray()
    }

    foreach ($leaf in @("EpicOnlineServicesShared", "EpicOnlineServices")) {
        $candidate = Join-Path $EpicRoot "$leaf\InstallHelper\InstalledItems"
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            $found.Add($candidate)
        }
    }

    return $found.ToArray()
}

function Get-EgiPayload {
    # The record is wrapped in a schema-version key ("v4" at time of writing). Read whichever
    # one is present rather than hardcoding it, so a future bump does not silently stop matching.
    param ([string]$Path)

    try {
        $json = (Read-TextFileWithBom -Path $Path).Text | ConvertFrom-Json
    }
    catch {
        return $null
    }

    if (-not $json) {
        return $null
    }

    $versioned = @($json.PSObject.Properties | Where-Object { $_.Name -match '^v\d+$' })
    if ($versioned.Count -gt 0) {
        return $versioned[0].Value
    }

    return $json
}

function ConvertTo-NormalizedPathText {
    # Collapses JSON-escaped and forward-slash separators to a single plain backslash so a
    # path read from one file can be compared against a path embedded in another.
    param ([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) {
        return ""
    }

    return ($Text -replace '\\{1,2}|/', '\')
}

function Test-AnyReference {
    param ([string[]]$Values, [string]$Token)

    $needle = [regex]::Escape($Token)
    foreach ($value in $Values) {
        if ([string]::IsNullOrWhiteSpace($value)) {
            continue
        }
        if ($value -match $needle) {
            return $true
        }
    }

    return $false
}

function Test-PathIsAtOrUnder {
    param ([string]$Path, [string]$Root)

    $p = (ConvertTo-NormalizedPathText -Text $Path).TrimEnd('\')
    $r = (ConvertTo-NormalizedPathText -Text $Root).TrimEnd('\')

    if ([string]::IsNullOrWhiteSpace($p) -or [string]::IsNullOrWhiteSpace($r)) {
        return $false
    }

    if ($p -eq $r) {
        return $true
    }

    return $p.StartsWith($r + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Test-FileReferencesToken {
    # Cached build manifests are binary, but they store their file paths as text, so a raw
    # scan still identifies the owning title. Both encodings are tried because the launcher
    # mixes them, and oversized files are skipped rather than read into memory.
    param ([string]$Path, [string]$Token, [int]$MaxBytes = 67108864)

    try {
        $info = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($info.Length -gt $MaxBytes) {
            return $false
        }
        $bytes = [System.IO.File]::ReadAllBytes($Path)
    }
    catch {
        return $false
    }

    $needle = [regex]::Escape($Token)
    if ([System.Text.Encoding]::UTF8.GetString($bytes) -match $needle) {
        return $true
    }

    return ([System.Text.Encoding]::Unicode.GetString($bytes) -match $needle)
}

function Select-SurvivingEntries {
    # Drops the entries of a JSON collection that name the app or sit under one of its
    # install locations, keeping everything else. Each entry is re-serialised and tested as
    # text, which keeps the check working regardless of the surrounding schema.
    param ($Entries, [string]$Token, [string[]]$Locations)

    $kept = New-Object System.Collections.Generic.List[object]
    $dropped = 0

    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) {
            continue
        }

        try {
            $text = ($entry | ConvertTo-Json -Depth 20 -Compress)
        }
        catch {
            $text = "$entry"
        }

        $drop = Test-AnyReference -Values @($text) -Token $Token
        if (-not $drop) {
            $normalized = ConvertTo-NormalizedPathText -Text $text
            foreach ($location in $Locations) {
                if ([string]::IsNullOrWhiteSpace($location)) {
                    continue
                }
                if (Test-AnyReference -Values @($normalized) -Token (ConvertTo-NormalizedPathText -Text $location)) {
                    $drop = $true
                    break
                }
            }
        }

        if ($drop) {
            $dropped++
        }
        else {
            $kept.Add($entry)
        }
    }

    # Returned as a plain array: Windows PowerShell 5.1 throws "Argument types do not match"
    # when @() wraps a generic List reached through a property.
    return [pscustomobject]@{
        Kept    = $kept.ToArray()
        Dropped = $dropped
    }
}

function Update-InstallHelperRevision {
    # The helper compares this against its cached view of InstalledItems. Bumping it makes a
    # removal visible instead of leaving a stale count behind.
    param ([string]$Directory)

    # Created when absent, not just updated: a launcher that has never installed a game has no
    # Revision.json, and merge still needs one for the helper's view to agree with the
    # revision stamped into the .egi it just wrote.
    $path = Join-Path $Directory "Revision.json"
    $number = Get-InstallHelperRevisionNumber -Directory $Directory

    $text = '{"timestamp":' + [DateTime]::UtcNow.Ticks + ',"number":' + ($number + 1) + '}'
    Write-TextFileWithBom -Path $path -Text $text -HasBom $false
    return $true
}

function Save-BackupCopy {
    param ([string]$Path, [string]$BackupDirectory, [string]$Category)

    $target = Join-Path $BackupDirectory $Category
    if (-not (Test-Path -LiteralPath $target -PathType Container)) {
        New-Item -Path $target -ItemType Directory -Force | Out-Null
    }

    Copy-Item -LiteralPath $Path -Destination (Join-Path $target (Split-Path -Path $Path -Leaf)) -Force -Recurse
}

function New-RemovalItem {
    param ([string]$Path, [string]$Category, [string]$Reason)

    return [pscustomobject]@{
        Path     = $Path
        Category = $Category
        Reason   = $Reason
    }
}

function Invoke-Purge {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [string]$AppName,
        [string]$EpicDataPath,
        [string]$ManifestDirectory,
        [string]$LauncherInstalledDat,
        [string[]]$InstallHelperDirectories,
        [string]$BackupDirectory,
        [bool]$NoBackup,
        [bool]$ClearWebCache
    )

    # --- collect every record that could belong to the app ---------------------------
    $records = New-Object System.Collections.Generic.List[object]

    $manifestDirs = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($ManifestDirectory) -and (Test-Path -LiteralPath $ManifestDirectory -PathType Container)) {
        $manifestDirs.Add($ManifestDirectory)
        $pendingDir = Join-Path $ManifestDirectory "Pending"
        if (Test-Path -LiteralPath $pendingDir -PathType Container) {
            $manifestDirs.Add($pendingDir)
        }
    }

    foreach ($dir in $manifestDirs) {
        # A pending manifest shares its filename with the active one, so it is filed under its
        # own category -- otherwise the two would collide in the backup folder and the second
        # copy would silently overwrite the first.
        $category = "Manifests"
        $reason = "launcher manifest"
        if ((Split-Path -Path $dir -Leaf) -eq "Pending") {
            $category = "Pending"
            $reason = "pending (interrupted) manifest"
        }

        foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter "*.item" -File -Force -ErrorAction SilentlyContinue)) {
            $manifest = ConvertFrom-ManifestJson -Path $file.FullName
            $identity = @()
            $location = ""
            if ($manifest) {
                $identity = @($manifest.DisplayName, $manifest.AppName, $manifest.AppVersionString, $manifest.MainGameAppName)
                $location = $manifest.InstallLocation
            }

            $records.Add([pscustomobject]@{
                Path     = $file.FullName
                Category = $category
                Reason   = $reason
                Id       = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                Location = $location
                Identity = $identity
                Matched  = $false
            })
        }
    }

    foreach ($dir in $InstallHelperDirectories) {
        foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter "*.egi" -File -Force -ErrorAction SilentlyContinue)) {
            $payload = Get-EgiPayload -Path $file.FullName
            $identity = @()
            $location = ""
            if ($payload) {
                $identity = @($payload.artifactId, $payload.itemId)
                if ($payload.manifestData) {
                    $identity += $payload.manifestData.version
                }
                if ($payload.manifestUris) {
                    $identity += (@($payload.manifestUris) -join " ")
                }
                $location = $payload.dir
            }

            $records.Add([pscustomobject]@{
                Path     = $file.FullName
                Category = "InstalledItems"
                Reason   = "EOS install record"
                Id       = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                Location = $location
                Identity = $identity
                Matched  = $false
            })
        }
    }

    foreach ($record in $records) {
        if (Test-AnyReference -Values $record.Identity -Token $AppName) {
            $record.Matched = $true
        }
    }

    # A title's content/DLC entry carries an opaque app id that names nothing, but it shares
    # the install folder and its manifest id matches its .egi. Claim those by association,
    # repeating until nothing new is claimed since one pass can expose another's location.
    for ($pass = 0; $pass -lt 8; $pass++) {
        $knownLocations = @($records | Where-Object { $_.Matched } | ForEach-Object { $_.Location } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $knownIds = @($records | Where-Object { $_.Matched } | ForEach-Object { $_.Id })

        $claimed = 0
        foreach ($record in $records) {
            if ($record.Matched) {
                continue
            }

            $hit = ($knownIds -contains $record.Id)
            if (-not $hit) {
                foreach ($location in $knownLocations) {
                    if (Test-PathIsAtOrUnder -Path $record.Location -Root $location) {
                        $hit = $true
                        break
                    }
                }
            }

            if ($hit) {
                $record.Matched = $true
                $claimed++
            }
        }

        if ($claimed -eq 0) {
            break
        }
    }

    $matched = @($records | Where-Object { $_.Matched })
    $locations = @($matched | ForEach-Object { $_.Location } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)

    $removals = New-Object System.Collections.Generic.List[object]
    foreach ($record in $matched) {
        $removals.Add((New-RemovalItem -Path $record.Path -Category $record.Category -Reason $record.Reason))
    }

    # --- caches and staging that name the app ----------------------------------------
    foreach ($dir in $InstallHelperDirectories) {
        $cacheDir = Join-Path $dir "ManifestCache"
        if (-not (Test-Path -LiteralPath $cacheDir -PathType Container)) {
            continue
        }
        foreach ($file in @(Get-ChildItem -LiteralPath $cacheDir -File -Force -ErrorAction SilentlyContinue)) {
            if (Test-FileReferencesToken -Path $file.FullName -Token $AppName) {
                $removals.Add((New-RemovalItem -Path $file.FullName -Category "ManifestCache" -Reason "cached build manifest"))
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($EpicDataPath)) {
        foreach ($area in @(
                @{ Name = "ManifestTemp"; Reason = "staged manifest" },
                @{ Name = "SDMeta"; Reason = "selective-download metadata" }
            )) {
            $dir = Join-Path $EpicDataPath $area.Name
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
                continue
            }
            foreach ($file in @(Get-ChildItem -LiteralPath $dir -File -Force -Recurse -ErrorAction SilentlyContinue)) {
                if (Test-FileReferencesToken -Path $file.FullName -Token $AppName) {
                    $removals.Add((New-RemovalItem -Path $file.FullName -Category $area.Name -Reason $area.Reason))
                }
            }
        }
    }

    if ($ClearWebCache -and -not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $savedDir = Join-Path $env:LOCALAPPDATA "EpicGamesLauncher\Saved"
        if (Test-Path -LiteralPath $savedDir -PathType Container) {
            foreach ($dir in @(Get-ChildItem -LiteralPath $savedDir -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "webcache*" })) {
                $removals.Add((New-RemovalItem -Path $dir.FullName -Category "WebCache" -Reason "launcher web cache"))
            }
        }
    }

    # --- files that are edited rather than deleted -----------------------------------
    $edits = New-Object System.Collections.Generic.List[object]

    if (-not [string]::IsNullOrWhiteSpace($LauncherInstalledDat) -and (Test-Path -LiteralPath $LauncherInstalledDat -PathType Leaf)) {
        $content = Read-TextFileWithBom -Path $LauncherInstalledDat
        try {
            $parsed = $content.Text | ConvertFrom-Json
        }
        catch {
            $parsed = $null
        }

        if ($parsed) {
            $result = Select-SurvivingEntries -Entries $parsed.InstallationList -Token $AppName -Locations $locations
            if ($result.Dropped -gt 0) {
                $edits.Add([pscustomobject]@{
                    Path    = $LauncherInstalledDat
                    Kind    = "InstallationList"
                    Dropped = $result.Dropped
                    Kept    = $result.Kept
                    HasBom  = $content.HasBom
                })
            }
        }
    }

    $downloadDir = ""
    if (-not [string]::IsNullOrWhiteSpace($EpicDataPath)) {
        $downloadDir = Join-Path $EpicDataPath "DownloadManager"
    }
    if ($downloadDir -and (Test-Path -LiteralPath $downloadDir -PathType Container)) {
        foreach ($file in @(Get-ChildItem -LiteralPath $downloadDir -Filter "*.json" -File -Force -ErrorAction SilentlyContinue)) {
            $content = Read-TextFileWithBom -Path $file.FullName
            try {
                $parsed = $content.Text | ConvertFrom-Json
            }
            catch {
                $parsed = $null
            }

            if ($null -eq $parsed) {
                continue
            }

            # Download state is per-account and can hold other titles' queued work, so the
            # app's entries are filtered out instead of deleting the whole file.
            $result = Select-SurvivingEntries -Entries $parsed -Token $AppName -Locations $locations
            if ($result.Dropped -gt 0) {
                $edits.Add([pscustomobject]@{
                    Path    = $file.FullName
                    Kind    = "DownloadState"
                    Dropped = $result.Dropped
                    Kept    = $result.Kept
                    HasBom  = $content.HasBom
                })
            }
        }
    }

    # --- user-scope registry ----------------------------------------------------------
    $registryKeys = New-Object System.Collections.Generic.List[string]
    $registryValues = New-Object System.Collections.Generic.List[object]

    $appKey = "HKCU:\SOFTWARE\Epic Games\$AppName"
    if (Test-Path -LiteralPath $appKey) {
        $registryKeys.Add($appKey)
    }

    # Shared keys keep their other values; only the ones naming the app are removed.
    $sharedKey = "HKCU:\SOFTWARE\Epic Games\GPUAnalytics"
    if (Test-Path -LiteralPath $sharedKey) {
        $properties = Get-ItemProperty -LiteralPath $sharedKey -ErrorAction SilentlyContinue
        if ($properties) {
            foreach ($property in @($properties.PSObject.Properties | Where-Object { $_.Name -notlike "PS*" })) {
                if (Test-AnyReference -Values @("$($property.Value)") -Token $AppName) {
                    $registryValues.Add([pscustomobject]@{ Key = $sharedKey; Name = $property.Name })
                }
            }
        }
    }

    # --- report and apply -------------------------------------------------------------
    $totalActions = $removals.Count + $edits.Count + $registryKeys.Count + $registryValues.Count
    if ($totalActions -eq 0) {
        Write-Warning "Nothing references '$AppName'. The launcher already has no record of it."

        $onRecord = @($records | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Location) })
        if ($onRecord.Count -gt 0) {
            Write-Warning "Titles currently on record:"
            foreach ($record in $onRecord) {
                Write-Warning ("  {0,-38} {1}" -f (Split-Path -Path $record.Path -Leaf), $record.Location)
            }
            Write-Warning "Re-run with -AppName set to one of these."
        }
        return
    }

    foreach ($item in $removals) {
        Write-Host ("Remove  [{0}] {1}  ({2})" -f $item.Category, (Split-Path -Path $item.Path -Leaf), $item.Reason)
    }
    foreach ($edit in $edits) {
        Write-Host ("Edit    [{0}] {1}  (drop {2} entr{3})" -f $edit.Kind, (Split-Path -Path $edit.Path -Leaf), $edit.Dropped, $(if ($edit.Dropped -eq 1) { "y" } else { "ies" }))
    }
    foreach ($key in $registryKeys) {
        Write-Host ("Remove  [Registry] {0}" -f $key)
    }
    foreach ($value in $registryValues) {
        Write-Host ("Edit    [Registry] {0} -> value '{1}'" -f $value.Key, $value.Name)
    }

    if ($WhatIfPreference) {
        Write-Host ""
        Write-Host "Would apply $totalActions change(s). No changes were made."
        return
    }

    if (-not $PSCmdlet.ShouldProcess("Epic Games Launcher records for '$AppName'", "Purge $totalActions record(s)")) {
        return
    }

    $touchedHelperDirs = New-Object System.Collections.Generic.List[string]

    foreach ($item in $removals) {
        if (-not (Test-Path -LiteralPath $item.Path)) {
            continue
        }
        if (-not $NoBackup) {
            Save-BackupCopy -Path $item.Path -BackupDirectory $BackupDirectory -Category $item.Category
        }
        Remove-Item -LiteralPath $item.Path -Force -Recurse -ErrorAction Stop

        if ($item.Category -eq "InstalledItems") {
            $parent = Split-Path -Path $item.Path -Parent
            if (-not $touchedHelperDirs.Contains($parent)) {
                $touchedHelperDirs.Add($parent)
            }
        }
    }

    foreach ($edit in $edits) {
        if (-not $NoBackup) {
            Save-BackupCopy -Path $edit.Path -BackupDirectory $BackupDirectory -Category "Edited"
        }

        # -InputObject rather than the pipeline: piping a single-element collection into
        # ConvertTo-Json unwraps it and would turn a one-entry list into a bare object,
        # changing the shape of a file the launcher expects to be an array.
        $survivors = [object[]]$edit.Kept

        if ($edit.Kind -eq "InstallationList") {
            if ($survivors.Count -eq 0) {
                # PowerShell 5.1 serialises an empty collection as null, which the launcher
                # will not parse, so the empty case is written out literally.
                $text = "{" + [Environment]::NewLine + "`t`"InstallationList`": []" + [Environment]::NewLine + "}"
            }
            else {
                $text = ConvertTo-Json -InputObject ([pscustomobject]@{ InstallationList = $survivors }) -Depth 20
            }
        }
        else {
            if ($survivors.Count -eq 0) {
                $text = "[]"
            }
            else {
                $text = ConvertTo-Json -InputObject $survivors -Depth 20
            }
        }

        Write-TextFileWithBom -Path $edit.Path -Text $text -HasBom $edit.HasBom
    }

    foreach ($key in $registryKeys) {
        Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction Stop
    }
    foreach ($value in $registryValues) {
        Remove-ItemProperty -LiteralPath $value.Key -Name $value.Name -Force -ErrorAction SilentlyContinue
    }

    foreach ($dir in $touchedHelperDirs) {
        if (Update-InstallHelperRevision -Directory $dir) {
            Write-Verbose "Bumped revision in $dir"
        }
    }

    Write-Host ""
    Write-Host "Purged $totalActions record(s) for '$AppName'. Game files were not touched."

    if (-not $NoBackup -and (Test-Path -LiteralPath $BackupDirectory)) {
        Write-Host "Backups saved to: $BackupDirectory"
    }

    Write-Host "Start the Epic Games Launcher -- the title should now offer 'Install', not 'Repair'."
    if (-not $ClearWebCache) {
        Write-Host "If the library tile still shows it as installed, re-run with -ClearWebCache."
    }
}

# ---------------------------------------------------------------------------
# Merge helpers
# ---------------------------------------------------------------------------

function Resolve-InstallRoot {
    # Accepts the install folder itself, or any file or subfolder inside it -- pointing at the
    # game executable is the natural thing to do -- and walks up to the .egstore marker.
    param ([string]$Path)

    $current = $Path
    if (Test-Path -LiteralPath $current -PathType Leaf) {
        $current = Split-Path -Path $current -Parent
    }

    for ($depth = 0; $depth -lt 32; $depth++) {
        if ([string]::IsNullOrWhiteSpace($current)) {
            break
        }
        if (Test-Path -LiteralPath (Join-Path $current ".egstore") -PathType Container) {
            return $current
        }

        $parent = Split-Path -Path $current -Parent
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) {
            break
        }
        $current = $parent
    }

    return $null
}

function Expand-ZlibBytes {
    # A zlib stream is a 2-byte header, raw deflate, then an adler32 checksum. .NET only
    # exposes raw deflate, so the header is skipped and the trailing checksum ignored.
    param ([byte[]]$Bytes)

    if ($Bytes.Length -lt 3) {
        return $null
    }

    $source = $null
    $deflate = $null
    $output = $null
    try {
        $source = New-Object System.IO.MemoryStream(, $Bytes)
        $source.Position = 2
        $deflate = New-Object System.IO.Compression.DeflateStream($source, [System.IO.Compression.CompressionMode]::Decompress)
        $output = New-Object System.IO.MemoryStream
        $deflate.CopyTo($output)
        return $output.ToArray()
    }
    catch {
        return $null
    }
    finally {
        if ($deflate) { $deflate.Dispose() }
        if ($output) { $output.Dispose() }
        if ($source) { $source.Dispose() }
    }
}

function Read-FString {
    # Unreal string: int32 count then the characters, the count including the terminating
    # null. A negative count means the payload is UTF-16 rather than UTF-8.
    param ([byte[]]$Buffer, [ref]$Position)

    $p = $Position.Value
    if (($p + 4) -gt $Buffer.Length) {
        return $null
    }

    $length = [BitConverter]::ToInt32($Buffer, $p)
    $p += 4

    if ($length -eq 0) {
        $Position.Value = $p
        return ""
    }

    if ($length -gt 0) {
        if (($p + $length) -gt $Buffer.Length) {
            return $null
        }
        $text = [System.Text.Encoding]::UTF8.GetString($Buffer, $p, $length - 1)
        $p += $length
    }
    else {
        $count = -$length
        if (($p + ($count * 2)) -gt $Buffer.Length) {
            return $null
        }
        $text = [System.Text.Encoding]::Unicode.GetString($Buffer, $p, ($count - 1) * 2)
        $p += $count * 2
    }

    $Position.Value = $p
    return $text
}

function Read-BuildManifestMeta {
    # Reads the identity block out of the manifest that ships inside .egstore. Only the
    # leading metadata is needed (app name, build version, launch executable), so the chunk
    # and file lists that follow it are left unread.
    param ([string]$Path)

    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
    }
    catch {
        return $null
    }

    if ($bytes.Length -lt 8) {
        return $null
    }

    # Manifests predating the binary format are plain JSON.
    if ($bytes[0] -eq 0x7B) {
        try {
            $json = [System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
        }
        catch {
            return $null
        }
        return [pscustomobject]@{
            AppName       = $json.AppNameString
            BuildVersion  = $json.BuildVersionString
            LaunchExe     = $json.LaunchExeString
            LaunchCommand = $json.LaunchCommand
        }
    }

    if ([BitConverter]::ToUInt32($bytes, 0) -ne 0x44BEC00C) {
        return $null
    }

    $headerSize = [BitConverter]::ToUInt32($bytes, 4)
    if ($headerSize -lt 37 -or $headerSize -gt $bytes.Length) {
        return $null
    }

    $storedAs = $bytes[36]
    $payload = New-Object byte[] ($bytes.Length - $headerSize)
    [Array]::Copy($bytes, $headerSize, $payload, 0, $payload.Length)

    if (($storedAs -band 0x01) -ne 0) {
        $payload = Expand-ZlibBytes -Bytes $payload
        if ($null -eq $payload) {
            return $null
        }
    }

    if ($payload.Length -lt 14) {
        return $null
    }

    # ManifestMeta: uint32 size, uint8 version, int32 feature level, uint8 bIsFileData,
    # uint32 AppID, then the strings.
    $position = 14
    $appName = Read-FString -Buffer $payload -Position ([ref]$position)
    $buildVersion = Read-FString -Buffer $payload -Position ([ref]$position)
    $launchExe = Read-FString -Buffer $payload -Position ([ref]$position)
    $launchCommand = Read-FString -Buffer $payload -Position ([ref]$position)

    if ([string]::IsNullOrWhiteSpace($appName)) {
        return $null
    }

    return [pscustomobject]@{
        AppName       = $appName
        BuildVersion  = $buildVersion
        LaunchExe     = $launchExe
        LaunchCommand = $launchCommand
    }
}

function Read-ManifestCompanion {
    # The .mancpn beside each manifest carries the catalog identity that ties the install to
    # the account's entitlement. Without it the launcher cannot match the folder to a title.
    param ([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }

    try {
        $json = (Read-TextFileWithBom -Path $Path).Text | ConvertFrom-Json
    }
    catch {
        return $null
    }

    if (-not $json -or [string]::IsNullOrWhiteSpace($json.CatalogItemId)) {
        return $null
    }

    return [pscustomobject]@{
        AppName          = $json.AppName
        CatalogItemId    = $json.CatalogItemId
        CatalogNamespace = $json.CatalogNamespace
    }
}

function Get-InstallHelperRevisionNumber {
    param ([string]$Directory)

    $path = Join-Path $Directory "Revision.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return 0
    }

    try {
        $current = (Read-TextFileWithBom -Path $path).Text | ConvertFrom-Json
        if ($current -and $null -ne $current.number) {
            return [int64]$current.number
        }
    }
    catch {
        return 0
    }

    return 0
}

function New-EoshRevision {
    # Epic stores this as a 16-hex .NET tick count followed by the 16-hex revision number
    # that the helper's Revision.json carries.
    param ([int64]$Number)

    return ("{0:X16}{1:X16}" -f [DateTime]::UtcNow.Ticks, $Number)
}

function Measure-InstallSize {
    param ([string]$InstallRoot)

    $total = 0
    foreach ($file in @(Get-ChildItem -LiteralPath $InstallRoot -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        if ($file.FullName -match '\\\.egstore\\') {
            continue
        }
        $total += $file.Length
    }
    return $total
}

function Set-JsonProperty {
    # ConvertFrom-Json objects only accept assignment to properties that already exist, so a
    # missing one is added rather than silently dropped.
    param ($Object, [string]$Name, $Value)

    if ($Object.PSObject.Properties.Name -contains $Name) {
        $Object.$Name = $Value
    }
    else {
        Add-Member -InputObject $Object -MemberType NoteProperty -Name $Name -Value $Value -Force
    }
}

# ---------------------------------------------------------------------------
# Purge mode
# ---------------------------------------------------------------------------

if ($PSCmdlet.ParameterSetName -eq "Purge") {
    Assert-Administrator
    Assert-LauncherNotRunning -AllowRunning $Force.IsPresent

    $epicDataPath = Get-EpicDataPath

    if ([string]::IsNullOrWhiteSpace($ManifestDirectory)) {
        if (-not [string]::IsNullOrWhiteSpace($epicDataPath)) {
            $ManifestDirectory = Join-Path $epicDataPath "Manifests"
        }
    }
    else {
        # An explicit Manifests directory implies the data tree around it, so the sibling
        # caches (SDMeta, ManifestTemp, DownloadManager) resolve from there rather than from
        # the registry -- otherwise an override would silently purge the live install.
        $manifestParent = Split-Path -Path $ManifestDirectory -Parent
        if ($manifestParent) {
            $epicDataPath = $manifestParent
        }
    }

    if ([string]::IsNullOrWhiteSpace($LauncherInstalledDat)) {
        $LauncherInstalledDat = Get-LauncherInstalledDatPath -EpicDataPath $epicDataPath
    }

    if ($InstallHelperDirectory) {
        $helperDirectories = @($InstallHelperDirectory | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
        if ($helperDirectories.Count -eq 0) {
            Stop-WithMessage "None of the -InstallHelperDirectory paths exist."
        }
    }
    else {
        $helperDirectories = @(Get-InstallHelperDirectories -EpicRoot (Get-EpicRootPath -EpicDataPath $epicDataPath))
    }

    if ($helperDirectories.Count -eq 0) {
        Write-Warning "No EOS InstallHelper directory found. If the launcher keeps restoring the title, pass -InstallHelperDirectory explicitly."
    }

    if (-not $NoBackup -and [string]::IsNullOrWhiteSpace($BackupDirectory)) {
        $backupRoot = $env:LOCALAPPDATA
        if ([string]::IsNullOrWhiteSpace($backupRoot)) {
            $backupRoot = [System.IO.Path]::GetTempPath()
        }
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $BackupDirectory = Join-Path $backupRoot "Move-Fortnite\Purge\$stamp"
    }

    Invoke-Purge -AppName $AppName -EpicDataPath $epicDataPath -ManifestDirectory $ManifestDirectory `
        -LauncherInstalledDat $LauncherInstalledDat -InstallHelperDirectories $helperDirectories `
        -BackupDirectory $BackupDirectory -NoBackup $NoBackup.IsPresent -ClearWebCache $ClearWebCache.IsPresent

    exit 0
}

# ---------------------------------------------------------------------------
# Merge mode
# ---------------------------------------------------------------------------

function Invoke-Merge {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [string]$InstallRoot,
        [string]$ManifestDirectory,
        [string]$LauncherInstalledDat,
        [string]$InstallHelperDirectory,
        [string]$FromBackup,
        [string]$DisplayNameOverride,
        [string]$BackupDirectory,
        [bool]$NoBackup,
        [bool]$AllowExisting
    )

    $egstore = Join-Path $InstallRoot ".egstore"
    $manifestFiles = @(Get-ChildItem -LiteralPath $egstore -Filter "*.manifest" -File -Force -ErrorAction SilentlyContinue)
    if ($manifestFiles.Count -eq 0) {
        Stop-WithMessage "No build manifest inside '$egstore'. The copy is missing the file the launcher identifies an install by."
    }

    $backupItems = @()
    $backupEgis = @()
    if (-not [string]::IsNullOrWhiteSpace($FromBackup)) {
        if (-not (Test-Path -LiteralPath $FromBackup -PathType Container)) {
            Stop-WithMessage "Backup directory not found: $FromBackup"
        }
        $backupItems = @(Get-ChildItem -LiteralPath (Join-Path $FromBackup "Manifests") -Filter "*.item" -File -Force -ErrorAction SilentlyContinue)
        $backupEgis = @(Get-ChildItem -LiteralPath (Join-Path $FromBackup "InstalledItems") -Filter "*.egi" -File -Force -ErrorAction SilentlyContinue)
        if ($backupItems.Count -eq 0 -and $backupEgis.Count -eq 0) {
            Stop-WithMessage "No .item or .egi records under '$FromBackup'. Point -FromBackup at a folder written by -Purge."
        }
    }

    $installSize = Measure-InstallSize -InstallRoot $InstallRoot
    $revisionNumber = (Get-InstallHelperRevisionNumber -Directory $InstallHelperDirectory) + 1
    $revision = New-EoshRevision -Number $revisionNumber

    $planned = New-Object System.Collections.Generic.List[object]
    $skipped = New-Object System.Collections.Generic.List[string]

    foreach ($manifestFile in $manifestFiles) {
        $id = [System.IO.Path]::GetFileNameWithoutExtension($manifestFile.Name)

        $backupItem = @($backupItems | Where-Object { [System.IO.Path]::GetFileNameWithoutExtension($_.Name) -eq $id })
        $backupEgi = @($backupEgis | Where-Object { [System.IO.Path]::GetFileNameWithoutExtension($_.Name) -eq $id })

        if ($backupItem.Count -gt 0 -or $backupEgi.Count -gt 0) {
            # Exact restore: the records Epic itself wrote, repointed at this folder. Anything
            # synthesis has to guess (tags, components, CDN URLs) survives intact.
            $itemObject = $null
            $egiObject = $null
            $appName = $id
            $version = ""

            if ($backupItem.Count -gt 0) {
                $itemObject = (Read-TextFileWithBom -Path $backupItem[0].FullName).Text | ConvertFrom-Json
                Set-JsonProperty -Object $itemObject -Name "InstallLocation" -Value $InstallRoot
                Set-JsonProperty -Object $itemObject -Name "ManifestLocation" -Value $egstore
                Set-JsonProperty -Object $itemObject -Name "CompleteManifestPath" -Value (Join-Path $egstore "$id.manifest")
                Set-JsonProperty -Object $itemObject -Name "PendingManifestPath" -Value (Join-Path $egstore "Pending\$id.manifest")
                Set-JsonProperty -Object $itemObject -Name "StagingLocation" -Value (Join-Path $egstore "bps")
                Set-JsonProperty -Object $itemObject -Name "bIsIncompleteInstall" -Value $false
                Set-JsonProperty -Object $itemObject -Name "MandatoryAppFolderName" -Value (Split-Path -Path $InstallRoot -Leaf)
                $appName = $itemObject.AppName
                $version = $itemObject.AppVersionString
            }

            if ($backupEgi.Count -gt 0) {
                $egiObject = (Read-TextFileWithBom -Path $backupEgi[0].FullName).Text | ConvertFrom-Json
                $payloadProperty = @($egiObject.PSObject.Properties | Where-Object { $_.Name -match '^v\d+$' })
                if ($payloadProperty.Count -gt 0) {
                    $payload = $payloadProperty[0].Value
                    Set-JsonProperty -Object $payload -Name "dir" -Value $InstallRoot
                    Set-JsonProperty -Object $payload -Name "metaDir" -Value $egstore
                    Set-JsonProperty -Object $payload -Name "manifestPath" -Value (Join-Path $egstore "$id.manifest")
                    Set-JsonProperty -Object $payload -Name "pendingManifestPath" -Value (Join-Path $egstore "Pending\$id.manifest")
                    Set-JsonProperty -Object $payload -Name "state" -Value "Installed"
                    Set-JsonProperty -Object $payload -Name "revision" -Value $revision
                    if ([string]::IsNullOrWhiteSpace($appName)) { $appName = $payload.artifactId }
                    if ([string]::IsNullOrWhiteSpace($version) -and $payload.manifestData) { $version = $payload.manifestData.version }
                }
            }

            # Only the application itself belongs in the library list -- Epic does not list a
            # title's content entries there, and adding them would show phantom library tiles.
            $libraryEntry = $null
            $namespace = ""
            $catalogItemId = ""
            if ($itemObject) {
                $namespace = $itemObject.CatalogNamespace
                $catalogItemId = $itemObject.CatalogItemId
            }
            if ([string]::IsNullOrWhiteSpace($namespace) -and $egiObject) {
                $payloadProperty = @($egiObject.PSObject.Properties | Where-Object { $_.Name -match '^v\d+$' })
                if ($payloadProperty.Count -gt 0) {
                    $namespace = $payloadProperty[0].Value.sandboxId
                    $catalogItemId = $payloadProperty[0].Value.itemId
                }
            }

            if (($null -eq $itemObject -or $itemObject.bIsApplication) -and -not [string]::IsNullOrWhiteSpace($catalogItemId)) {
                $libraryEntry = [pscustomobject]@{
                    InstallLocation = $InstallRoot
                    NamespaceId     = $namespace
                    ItemId          = $catalogItemId
                    ArtifactId      = $appName
                    AppVersion      = $version
                    AppName         = $appName
                }
            }

            $planned.Add([pscustomobject]@{
                Id      = $id
                AppName = $appName
                Version = $version
                Source  = "backup"
                Item    = $itemObject
                Egi     = $egiObject
                Entry   = $libraryEntry
            })
            continue
        }

        # Synthesis: rebuild the records from what the copy itself carries.
        $meta = Read-BuildManifestMeta -Path $manifestFile.FullName
        if ($null -eq $meta) {
            $skipped.Add("$id (build manifest could not be read)")
            continue
        }

        $companion = Read-ManifestCompanion -Path (Join-Path $egstore "$id.mancpn")
        if ($null -eq $companion) {
            # Content and DLC entries ship without a .mancpn, so their catalog identity is
            # unknown. The launcher offers those separately once the base game is adopted.
            $skipped.Add("$($meta.AppName) (no .mancpn -- catalog identity unknown)")
            continue
        }

        $displayText = $DisplayNameOverride
        if ([string]::IsNullOrWhiteSpace($displayText)) {
            $displayText = $meta.AppName
        }

        $item = [ordered]@{
            FormatVersion               = 0
            EoshRevision                = $revision
            bIsIncompleteInstall        = $false
            LaunchCommand               = $meta.LaunchCommand
            LaunchExecutable            = $meta.LaunchExe
            ManifestLocation            = $egstore
            CompleteManifestPath        = (Join-Path $egstore "$id.manifest")
            PendingManifestPath         = (Join-Path $egstore "Pending\$id.manifest")
            ManifestHash                = ""
            bIsApplication              = $true
            bIsExecutable               = $true
            bIsManaged                  = $false
            bNeedsValidation            = $false
            bRequiresAuth               = $true
            bAllowMultipleInstances     = $false
            bCanRunOffline              = $false
            bAllowUriCmdArgs            = $false
            bLaunchElevated             = $false
            BaseURLs                    = @()
            BuildLabel                  = ""
            AppCategories               = @("games", "applications")
            ChunkDbs                    = @()
            CompatibleApps              = @()
            DisplayName                 = $displayText
            InstallationGuid            = $id
            InstallLocation             = $InstallRoot
            InstallSessionId            = ([Guid]::NewGuid().ToString("N").ToUpperInvariant())
            InstallTags                 = @()
            InstallComponents           = @()
            HostInstallationGuid        = ""
            PrereqSHA1Hash              = ""
            LastPrereqSucceededSHA1Hash = ""
            StagingLocation             = (Join-Path $egstore "bps")
            TechnicalType               = "games,applications"
            InstallSize                 = $installSize
            MainWindowProcessName       = ""
            ProcessNames                = @()
            BackgroundProcessNames      = @()
            IgnoredProcessNames         = @()
            DlcProcessNames             = @()
            MandatoryAppFolderName      = (Split-Path -Path $InstallRoot -Leaf)
            OwnershipToken              = "false"
            SidecarConfigRevision       = 0
            SidecarDeploymentId         = ""
            PreloadState                = 0
            CatalogNamespace            = $companion.CatalogNamespace
            CatalogItemId               = $companion.CatalogItemId
            AppName                     = $meta.AppName
            AppVersionString            = $meta.BuildVersion
            MainGameCatalogNamespace    = ""
            MainGameCatalogItemId       = ""
            MainGameAppName             = ""
            AllowedUriEnvVars           = @()
        }

        $egi = [ordered]@{
            v4 = [ordered]@{
                installationId      = $id
                state               = "Installed"
                revision            = $revision
                dir                 = $InstallRoot
                metaDir             = $egstore
                manifestPath        = (Join-Path $egstore "$id.manifest")
                pendingManifestPath = (Join-Path $egstore "Pending\$id.manifest")
                platform            = "Windows"
                sandboxId           = $companion.CatalogNamespace
                itemId              = $companion.CatalogItemId
                artifactId          = $meta.AppName
                tags                = @()
                pendingTags         = @()
                stagedVersion       = ""
                manifestData        = [ordered]@{
                    version        = $meta.BuildVersion
                    launchCommand  = $meta.LaunchCommand
                    launchExe      = $meta.LaunchExe
                    prereqSHA1Hash = ""
                    buildSize      = $installSize
                }
                pendingManifestData = [ordered]@{
                    version        = ""
                    launchCommand  = ""
                    launchExe      = ""
                    prereqSHA1Hash = ""
                    buildSize      = 0
                }
                manifestUris        = @()
            }
        }

        $planned.Add([pscustomobject]@{
            Id      = $id
            AppName = $meta.AppName
            Version = $meta.BuildVersion
            Source  = "synthesised"
            Item    = $item
            Egi     = $egi
            Entry   = [pscustomobject]@{
                InstallLocation = $InstallRoot
                NamespaceId     = $companion.CatalogNamespace
                ItemId          = $companion.CatalogItemId
                ArtifactId      = $meta.AppName
                AppVersion      = $meta.BuildVersion
                AppName         = $meta.AppName
            }
            LaunchExe = $meta.LaunchExe
        })
    }

    foreach ($note in $skipped) {
        Write-Warning "Skipped $note"
    }

    if ($planned.Count -eq 0) {
        Stop-WithMessage "Nothing in '$egstore' could be turned into a launcher record. Run with -Verbose for detail."
    }

    # --- refuse to stack a second record on top of an existing one --------------------
    if (-not $AllowExisting -and (Test-Path -LiteralPath $ManifestDirectory -PathType Container)) {
        foreach ($existing in @(Get-ChildItem -LiteralPath $ManifestDirectory -Filter "*.item" -File -Force -ErrorAction SilentlyContinue)) {
            $current = ConvertFrom-ManifestJson -Path $existing.FullName
            if (-not $current) {
                continue
            }
            foreach ($entry in $planned) {
                if ($current.AppName -eq $entry.AppName -or $current.InstallationGuid -eq $entry.Id) {
                    # Deliberately not covered by -Force: two records for one game is the exact
                    # state that wedges the launcher into a stuck "Repair", so overriding it
                    # takes its own switch rather than riding along with a process-check bypass.
                    Stop-WithMessage "The launcher already has a record for '$($entry.AppName)' ($($existing.Name), installed at '$($current.InstallLocation)'). Merging on top would leave two records for one game -- the state that causes a stuck 'Repair'. Purge it first with -Purge -AppName '$($entry.AppName)', or pass -AllowDuplicate if you are certain."
                }
            }
        }
    }

    foreach ($entry in $planned) {
        $label = $entry.AppName
        if ([string]::IsNullOrWhiteSpace($label)) { $label = $entry.Id }
        Write-Host ("Adopt   {0}  version '{1}'  [{2}]" -f $label, $entry.Version, $entry.Source)

        if ($entry.LaunchExe) {
            $exePath = Join-Path $InstallRoot ($entry.LaunchExe -replace '/', '\')
            if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) {
                Write-Warning "${label}: launch executable not found at $exePath -- the copy may be incomplete, and the launcher will want to repair it."
            }
        }
    }

    Write-Host ("Install location: {0}  ({1:N2} GB on disk)" -f $InstallRoot, ($installSize / 1GB))

    if ($WhatIfPreference) {
        Write-Host ""
        Write-Host "Would write $($planned.Count) record(s). No changes were made."
        return
    }

    if (-not $PSCmdlet.ShouldProcess($InstallRoot, "Register $($planned.Count) install record(s) with the Epic Games Launcher")) {
        return
    }

    foreach ($directory in @($ManifestDirectory, $InstallHelperDirectory)) {
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
            New-Item -Path $directory -ItemType Directory -Force | Out-Null
        }
    }

    foreach ($entry in $planned) {
        if ($entry.Item) {
            $itemPath = Join-Path $ManifestDirectory "$($entry.Id).item"
            Write-TextFileWithBom -Path $itemPath -Text (ConvertTo-Json -InputObject $entry.Item -Depth 20) -HasBom $false
        }
        if ($entry.Egi) {
            $egiPath = Join-Path $InstallHelperDirectory "$($entry.Id).egi"
            Write-TextFileWithBom -Path $egiPath -Text (ConvertTo-Json -InputObject $entry.Egi -Depth 20) -HasBom $false
        }
    }

    # --- library entry ----------------------------------------------------------------
    if (-not [string]::IsNullOrWhiteSpace($LauncherInstalledDat)) {
        $existingList = @()
        $hasBom = $false

        if (Test-Path -LiteralPath $LauncherInstalledDat -PathType Leaf) {
            if (-not $NoBackup) {
                Save-BackupCopy -Path $LauncherInstalledDat -BackupDirectory $BackupDirectory -Category "Edited"
            }
            $content = Read-TextFileWithBom -Path $LauncherInstalledDat
            $hasBom = $content.HasBom
            try {
                $parsed = $content.Text | ConvertFrom-Json
                if ($parsed -and $parsed.InstallationList) {
                    $existingList = @($parsed.InstallationList)
                }
            }
            catch {
                $existingList = @()
            }
        }

        foreach ($entry in $planned) {
            if ($null -eq $entry.Entry) {
                continue
            }
            $existingList = @($existingList | Where-Object { $_.AppName -ne $entry.Entry.AppName })
            $existingList += $entry.Entry
        }

        $text = ConvertTo-Json -InputObject ([pscustomobject]@{ InstallationList = [object[]]$existingList }) -Depth 20
        Write-TextFileWithBom -Path $LauncherInstalledDat -Text $text -HasBom $hasBom
    }

    Update-InstallHelperRevision -Directory $InstallHelperDirectory | Out-Null

    Write-Host ""
    Write-Host "Registered $($planned.Count) record(s). Start the Epic Games Launcher -- the title should show as installed."
    if (@($planned | Where-Object { $_.Source -eq "synthesised" }).Count -gt 0) {
        Write-Host "Records were rebuilt from the copy, so the launcher may run one verification pass before it lets you play."
    }
}

if ($PSCmdlet.ParameterSetName -eq "Merge") {
    Assert-Administrator
    Assert-LauncherNotRunning -AllowRunning $Force.IsPresent

    if (-not (Test-Path -LiteralPath $Merge)) {
        Stop-WithMessage "Path not found: $Merge"
    }

    $installRoot = Resolve-InstallRoot -Path $Merge
    if (-not $installRoot) {
        Stop-WithMessage "No .egstore folder at or above '$Merge'. That hidden folder is what the launcher identifies an install by, and its build manifest cannot be recreated from the game files. Copy the install again including hidden files, or reinstall through the launcher."
    }

    $epicDataPath = Get-EpicDataPath

    if ([string]::IsNullOrWhiteSpace($ManifestDirectory)) {
        if ([string]::IsNullOrWhiteSpace($epicDataPath)) {
            Stop-WithMessage "Could not determine the Epic Games Launcher data directory. Pass -ManifestDirectory explicitly."
        }
        $ManifestDirectory = Join-Path $epicDataPath "Manifests"
    }

    if ([string]::IsNullOrWhiteSpace($LauncherInstalledDat)) {
        $LauncherInstalledDat = Get-LauncherInstalledDatPath -EpicDataPath $epicDataPath
        if ([string]::IsNullOrWhiteSpace($LauncherInstalledDat)) {
            $commonAppData = Get-CommonAppDataPath
            if (-not [string]::IsNullOrWhiteSpace($commonAppData)) {
                $LauncherInstalledDat = Join-Path $commonAppData "Epic\UnrealEngineLauncher\LauncherInstalled.dat"
            }
        }
    }

    if ($InstallHelperDirectory) {
        $mergeHelperDirectory = $InstallHelperDirectory[0]
    }
    else {
        # Game installs are tracked by the "Shared" helper; the other one is EOS's own
        # components. Fall back to creating it, since a launcher that has never installed a
        # game may not have the directory yet.
        $epicRoot = Get-EpicRootPath -EpicDataPath $epicDataPath
        if ([string]::IsNullOrWhiteSpace($epicRoot)) {
            Stop-WithMessage "Could not determine the Epic root directory. Pass -InstallHelperDirectory explicitly."
        }
        $mergeHelperDirectory = Join-Path $epicRoot "EpicOnlineServicesShared\InstallHelper\InstalledItems"
    }

    if (-not $NoBackup -and [string]::IsNullOrWhiteSpace($BackupDirectory)) {
        $backupRoot = $env:LOCALAPPDATA
        if ([string]::IsNullOrWhiteSpace($backupRoot)) {
            $backupRoot = [System.IO.Path]::GetTempPath()
        }
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $BackupDirectory = Join-Path $backupRoot "Move-Fortnite\Merge\$stamp"
    }

    Invoke-Merge -InstallRoot $installRoot -ManifestDirectory $ManifestDirectory `
        -LauncherInstalledDat $LauncherInstalledDat -InstallHelperDirectory $mergeHelperDirectory `
        -FromBackup $FromBackup -DisplayNameOverride $DisplayName `
        -BackupDirectory $BackupDirectory -NoBackup $NoBackup.IsPresent -AllowExisting $AllowDuplicate.IsPresent

    exit 0
}

# ---------------------------------------------------------------------------
# Validate input paths
# ---------------------------------------------------------------------------

$OldPath = $OldPath.Trim().TrimEnd("\", "/")
$NewPath = $NewPath.Trim().TrimEnd("\", "/")

foreach ($pathInfo in @(@{ Name = "OldPath"; Value = $OldPath }, @{ Name = "NewPath"; Value = $NewPath })) {
    if ($pathInfo.Value -match '^[\\/]{2}') {
        Stop-WithMessage "$($pathInfo.Name) is a UNC path. The Epic Games Launcher does not support network installs, and rewriting one here would corrupt the manifest."
    }

    if (-not [System.IO.Path]::IsPathRooted($pathInfo.Value)) {
        Stop-WithMessage "$($pathInfo.Name) must be a full rooted path (e.g. 'G:\Games\PC\Fortnite'), got '$($pathInfo.Value)'."
    }
}

$oldSegments = Split-IntoSegments -Path $OldPath
$newSegments = Split-IntoSegments -Path $NewPath

if ($oldSegments.Count -lt 2) {
    Stop-WithMessage "OldPath must point at a folder, not a drive root: '$OldPath'."
}

if ($newSegments.Count -lt 2) {
    Stop-WithMessage "NewPath must point at a folder, not a drive root: '$NewPath'."
}

if ($OldPath -eq $NewPath) {
    Write-Warning "OldPath and NewPath are identical -- nothing to do."
    exit 0
}

# ---------------------------------------------------------------------------
# Pre-flight checks
# ---------------------------------------------------------------------------

Assert-Administrator
Assert-LauncherNotRunning -AllowRunning $Force.IsPresent

if (-not (Test-Path -LiteralPath $NewPath -PathType Container)) {
    if ($Force) {
        Write-Warning "New path does not exist: $NewPath (continuing because -Force was specified)."
    }
    else {
        Stop-WithMessage "New path does not exist: $NewPath. Move the game folder there first, or pass -Force to override."
    }
}

# ---------------------------------------------------------------------------
# Locate the launcher's files
# ---------------------------------------------------------------------------

$epicDataPath = Get-EpicDataPath

if ([string]::IsNullOrWhiteSpace($ManifestDirectory)) {
    if ([string]::IsNullOrWhiteSpace($epicDataPath)) {
        Stop-WithMessage "Could not determine the Epic Games Launcher data directory. Pass -ManifestDirectory explicitly."
    }
    $ManifestDirectory = Join-Path $epicDataPath "Manifests"
}

if (-not (Test-Path -LiteralPath $ManifestDirectory -PathType Container)) {
    Stop-WithMessage "Manifest directory not found: $ManifestDirectory"
}

if ([string]::IsNullOrWhiteSpace($LauncherInstalledDat)) {
    $LauncherInstalledDat = Get-LauncherInstalledDatPath -EpicDataPath $epicDataPath
}
elseif (-not (Test-Path -LiteralPath $LauncherInstalledDat -PathType Leaf)) {
    Stop-WithMessage "LauncherInstalled.dat not found: $LauncherInstalledDat"
}

Write-Verbose "Manifest directory: $ManifestDirectory"
Write-Verbose "LauncherInstalled.dat: $LauncherInstalledDat"

$manifestFiles = @(Get-ChildItem -LiteralPath $ManifestDirectory -Filter "*.item" -File)

$targetFiles = New-Object System.Collections.Generic.List[string]
foreach ($manifestFile in $manifestFiles) {
    $targetFiles.Add($manifestFile.FullName)
}

if ($LauncherInstalledDat) {
    $targetFiles.Add($LauncherInstalledDat)
}
else {
    Write-Warning "LauncherInstalled.dat was not found; the launcher library may still show the old location."
}

# ---------------------------------------------------------------------------
# Rewrite the paths
# ---------------------------------------------------------------------------

$pattern = New-PathPattern -Segments $oldSegments
Write-Verbose "Match pattern: $pattern"

$regex = New-Object System.Text.RegularExpressions.Regex(
    $pattern,
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)

# Rebuild the new path using the same separator style as the text being replaced, so a
# JSON-escaped value stays JSON-escaped and a forward-slash value stays forward-slashed.
$evaluator = [System.Text.RegularExpressions.MatchEvaluator] {
    param ($match)

    $separator = "\\"
    $sepGroup = $match.Groups["sep"]
    if ($sepGroup.Success -and $sepGroup.Captures.Count -gt 0) {
        $separator = $sepGroup.Captures[0].Value
    }

    return ($newSegments -join $separator)
}

if (-not $NoBackup -and [string]::IsNullOrWhiteSpace($BackupDirectory)) {
    $backupRoot = $env:LOCALAPPDATA
    if ([string]::IsNullOrWhiteSpace($backupRoot)) {
        $backupRoot = [System.IO.Path]::GetTempPath()
    }
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $BackupDirectory = Join-Path $backupRoot "Move-Fortnite\Backups\$stamp"
}

$updatedFiles = 0
$totalReplacements = 0
$affected = New-Object System.Collections.Generic.List[object]

foreach ($file in $targetFiles) {
    $fileContent = Read-TextFileWithBom -Path $file

    $matchCount = $regex.Matches($fileContent.Text).Count
    if ($matchCount -eq 0) {
        continue
    }

    $name = Split-Path -Path $file -Leaf

    # Capture what the manifest claimed before the rewrite, for the post-move checks.
    if ([System.IO.Path]::GetExtension($file) -eq ".item") {
        $manifest = ConvertFrom-ManifestJson -Path $file
        if ($manifest -and -not [string]::IsNullOrWhiteSpace($manifest.InstallLocation)) {
            $affected.Add([pscustomobject]@{
                DisplayName        = $manifest.DisplayName
                OldInstallLocation = $manifest.InstallLocation
                NewInstallLocation = $regex.Replace($manifest.InstallLocation, $evaluator)
                MandatoryFolder    = $manifest.MandatoryAppFolderName
            })
        }
    }

    if (-not $PSCmdlet.ShouldProcess($file, "Replace $matchCount path reference(s)")) {
        Write-Host "Would update: $name ($matchCount reference(s))"
        $updatedFiles++
        $totalReplacements += $matchCount
        continue
    }

    if (-not $NoBackup) {
        if (-not (Test-Path -LiteralPath $BackupDirectory -PathType Container)) {
            New-Item -Path $BackupDirectory -ItemType Directory -Force | Out-Null
        }
        Copy-Item -LiteralPath $file -Destination (Join-Path $BackupDirectory $name) -Force
    }

    Write-Host "Updating: $name ($matchCount reference(s))"

    $updatedText = $regex.Replace($fileContent.Text, $evaluator)
    Write-TextFileWithBom -Path $file -Text $updatedText -HasBom $fileContent.HasBom

    $updatedFiles++
    $totalReplacements += $matchCount
}

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------

if ($updatedFiles -eq 0) {
    Write-Warning "No files reference the old path '$OldPath'."
    Write-Warning "Install locations currently recorded in $ManifestDirectory :"

    foreach ($manifestFile in $manifestFiles) {
        $manifest = ConvertFrom-ManifestJson -Path $manifestFile.FullName
        if ($manifest) {
            Write-Warning ("  {0,-24} {1}" -f $manifest.DisplayName, $manifest.InstallLocation)
        }
        else {
            Write-Warning "  $($manifestFile.Name) (could not be parsed)"
        }
    }

    Write-Warning "Re-run with -OldPath set to one of the paths listed above."
    exit 0
}

foreach ($entry in $affected) {
    $oldLeaf = Split-Path -Path $entry.OldInstallLocation -Leaf
    $newLeaf = Split-Path -Path $entry.NewInstallLocation -Leaf

    # MandatoryAppFolderName only constrains the install folder when it already matched
    # it. DLC entries store an unrelated catalog id there, so comparing blindly would
    # produce a false warning on every move.
    if (-not [string]::IsNullOrWhiteSpace($entry.MandatoryFolder) -and
        $entry.MandatoryFolder -eq $oldLeaf -and
        $entry.MandatoryFolder -ne $newLeaf) {
        Write-Warning "$($entry.DisplayName) was installed in a folder named '$oldLeaf', but the new path ends in '$newLeaf'. Rename the folder to '$oldLeaf' or the launcher may not find the install."
    }

    # .egstore is hidden, so copy tools routinely skip it -- and without it the launcher
    # treats the install as absent and re-downloads.
    $egstore = Join-Path $entry.NewInstallLocation ".egstore"
    if (-not $WhatIfPreference -and -not (Test-Path -LiteralPath $egstore -PathType Container)) {
        Write-Warning "$($entry.DisplayName): no .egstore folder at $($entry.NewInstallLocation). It is hidden and often missed when copying -- without it the launcher will re-download."
    }
}

Write-Host ""

if ($WhatIfPreference) {
    Write-Host "Would update $totalReplacements reference(s) across $updatedFiles file(s). No changes were made."
    exit 0
}

Write-Host "Updated $totalReplacements reference(s) across $updatedFiles file(s)."

if (-not $NoBackup -and (Test-Path -LiteralPath $BackupDirectory)) {
    Write-Host "Backups saved to: $BackupDirectory"
}

Write-Host "You can now start the Epic Games Launcher."
Write-Host "It may show 'Verify' on first launch - let it verify the files in-place."
