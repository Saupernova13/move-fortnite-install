<#
.SYNOPSIS
    Repoints Epic Games Launcher records after a game is moved, or purges a game's records outright.
.DESCRIPTION
    Two modes. Neither ever reads, moves or deletes game files -- both only edit the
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

    Despite the name, both modes work for any Epic game, not just Fortnite.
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
.NOTES
    Run this script as Administrator. The Epic Games Launcher must NOT be running -- for
    purge that includes EpicOnlineServicesUserHelper, which owns the .egi records and
    rewrites them on exit.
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

    [Parameter(ParameterSetName = "Purge")]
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

    $path = Join-Path $Directory "Revision.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $false
    }

    $number = 0
    try {
        $current = (Read-TextFileWithBom -Path $path).Text | ConvertFrom-Json
        if ($current -and $null -ne $current.number) {
            $number = [int64]$current.number
        }
    }
    catch {
        $number = 0
    }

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
