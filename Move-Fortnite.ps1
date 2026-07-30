<#
.SYNOPSIS
    Updates Epic Games Launcher manifests after moving a game to a new drive/folder.
.DESCRIPTION
    After physically moving an Epic game installation directory, the Epic Games Launcher
    still points at the old path in its .item manifest files and in LauncherInstalled.dat.
    This script locates those files (via the launcher's own registry settings, falling back
    to the ProgramData location) and rewrites every occurrence of the old path, so the
    launcher finds the game without requiring a re-download.

    Paths inside these files are JSON-encoded, so a directory separator may appear as an
    escaped backslash ("C:\\Games"), a forward slash ("C:/Games"), or a plain backslash.
    All three forms are matched, and each replacement is written back using the same
    separator style it replaced.

    Despite the name, this works for any Epic game, not just Fortnite.
.PARAMETER OldPath
    The original (old) installation path, e.g. "I:\Games\PC\Fortnite\Fortnite"
.PARAMETER NewPath
    The new installation path, e.g. "G:\Games\PC\Fortnite"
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
    Skip writing backup copies of the files that are modified.
.PARAMETER Force
    Proceed even if the Epic Games Launcher is running or the new path does not exist.
.EXAMPLE
    .\Move-Fortnite.ps1 -OldPath "I:\Games\PC\Fortnite\Fortnite" -NewPath "G:\Games\PC\Fortnite"
.EXAMPLE
    .\Move-Fortnite.ps1 -OldPath "I:\Games\PC\Fortnite" -NewPath "G:\Games\PC\Fortnite" -WhatIf
.NOTES
    Run this script as Administrator. The Epic Games Launcher must NOT be running.
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param (
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$OldPath,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$NewPath,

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

if (-not (Test-IsAdministrator)) {
    Stop-WithMessage "This script must be run as Administrator -- the launcher's manifests live in a protected directory."
}

$launcherProcesses = @(Get-Process -Name "EpicGamesLauncher", "EpicWebHelper" -ErrorAction SilentlyContinue)
if ($launcherProcesses.Count -gt 0) {
    if ($Force) {
        Write-Warning "Epic Games Launcher is running. Continuing because -Force was specified; it may overwrite these edits on exit."
    }
    else {
        Stop-WithMessage "Epic Games Launcher is running (check the system tray). Quit it first, or pass -Force to override."
    }
}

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
