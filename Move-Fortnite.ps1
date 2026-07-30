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

function Get-CommonAppDataPath {
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramData)) {
        return $env:ProgramData
    }
    return [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
}

function Get-EpicDataPath {
    # The launcher records its own data directory here; treat it as authoritative so a
    # relocated or non-default install is still found.
    $registryKeys = @(
        "HKLM:\SOFTWARE\Epic Games\EpicGamesLauncher",
        "HKLM:\SOFTWARE\WOW6432Node\Epic Games\EpicGamesLauncher"
    )

    foreach ($key in $registryKeys) {
        try {
            $value = (Get-ItemProperty -Path $key -Name "AppDataPath" -ErrorAction Stop).AppDataPath
        }
        catch {
            continue
        }

        if (-not [string]::IsNullOrWhiteSpace($value)) {
            return $value.TrimEnd("\", "/")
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
    # Matches the path with any separator style, but only when it ends on a real path
    # boundary so "...\Fortnite" does not match inside "...\FortniteBackup".
    param ([string[]]$Segments)

    $escaped = @($Segments | ForEach-Object { [regex]::Escape($_) })
    $separator = '(?<sep>\\{1,2}|/)'
    $boundary = '(?=\\{1,2}|/|"|\s|$)'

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

# ---------------------------------------------------------------------------
# Validate input paths
# ---------------------------------------------------------------------------

$OldPath = $OldPath.Trim().TrimEnd("\", "/")
$NewPath = $NewPath.Trim().TrimEnd("\", "/")

foreach ($pathInfo in @(@{ Name = "OldPath"; Value = $OldPath }, @{ Name = "NewPath"; Value = $NewPath })) {
    if ($pathInfo.Value -match '^[\\/]{2}') {
        Write-Error "$($pathInfo.Name) is a UNC path. The Epic Games Launcher does not support network installs, and rewriting one here would corrupt the manifest."
        exit 1
    }

    if (-not [System.IO.Path]::IsPathRooted($pathInfo.Value)) {
        Write-Error "$($pathInfo.Name) must be a full rooted path (e.g. 'G:\Games\PC\Fortnite'), got '$($pathInfo.Value)'."
        exit 1
    }
}

$oldSegments = Split-IntoSegments -Path $OldPath
$newSegments = Split-IntoSegments -Path $NewPath

if ($oldSegments.Count -lt 2) {
    Write-Error "OldPath must point at a folder, not a drive root: '$OldPath'."
    exit 1
}

if ($newSegments.Count -lt 2) {
    Write-Error "NewPath must point at a folder, not a drive root: '$NewPath'."
    exit 1
}

if ($OldPath -eq $NewPath) {
    Write-Warning "OldPath and NewPath are identical -- nothing to do."
    exit 0
}

# ---------------------------------------------------------------------------
# Pre-flight checks
# ---------------------------------------------------------------------------

if (-not (Test-IsAdministrator)) {
    Write-Error "This script must be run as Administrator -- the launcher's manifests live in a protected directory."
    exit 1
}

$launcherProcesses = @(Get-Process -Name "EpicGamesLauncher", "EpicWebHelper" -ErrorAction SilentlyContinue)
if ($launcherProcesses.Count -gt 0) {
    if ($Force) {
        Write-Warning "Epic Games Launcher is running. Continuing because -Force was specified; it may overwrite these edits on exit."
    }
    else {
        Write-Error "Epic Games Launcher is running (check the system tray). Quit it first, or pass -Force to override."
        exit 1
    }
}

if (-not (Test-Path -LiteralPath $NewPath -PathType Container)) {
    if ($Force) {
        Write-Warning "New path does not exist: $NewPath (continuing because -Force was specified)."
    }
    else {
        Write-Error "New path does not exist: $NewPath. Move the game folder there first, or pass -Force to override."
        exit 1
    }
}

# ---------------------------------------------------------------------------
# Locate the launcher's files
# ---------------------------------------------------------------------------

$epicDataPath = Get-EpicDataPath

if ([string]::IsNullOrWhiteSpace($ManifestDirectory)) {
    if ([string]::IsNullOrWhiteSpace($epicDataPath)) {
        Write-Error "Could not determine the Epic Games Launcher data directory. Pass -ManifestDirectory explicitly."
        exit 1
    }
    $ManifestDirectory = Join-Path $epicDataPath "Manifests"
}

if (-not (Test-Path -LiteralPath $ManifestDirectory -PathType Container)) {
    Write-Error "Manifest directory not found: $ManifestDirectory"
    exit 1
}

if ([string]::IsNullOrWhiteSpace($LauncherInstalledDat)) {
    $LauncherInstalledDat = Get-LauncherInstalledDatPath -EpicDataPath $epicDataPath
}
elseif (-not (Test-Path -LiteralPath $LauncherInstalledDat -PathType Leaf)) {
    Write-Error "LauncherInstalled.dat not found: $LauncherInstalledDat"
    exit 1
}

Write-Verbose "Manifest directory: $ManifestDirectory"
Write-Verbose "LauncherInstalled.dat: $LauncherInstalledDat"

$targetFiles = New-Object System.Collections.Generic.List[string]
Get-ChildItem -LiteralPath $ManifestDirectory -Filter "*.item" -File |
    ForEach-Object { $targetFiles.Add($_.FullName) }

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

foreach ($file in $targetFiles) {
    $fileContent = Read-TextFileWithBom -Path $file

    $matchCount = $regex.Matches($fileContent.Text).Count
    if ($matchCount -eq 0) {
        continue
    }

    $name = Split-Path -Path $file -Leaf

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

    Get-ChildItem -LiteralPath $ManifestDirectory -Filter "*.item" -File | ForEach-Object {
        try {
            $manifest = (Read-TextFileWithBom -Path $_.FullName).Text | ConvertFrom-Json
            Write-Warning ("  {0,-24} {1}" -f $manifest.DisplayName, $manifest.InstallLocation)
        }
        catch {
            Write-Warning "  $($_.Name) (could not be parsed)"
        }
    }

    Write-Warning "Re-run with -OldPath set to one of the paths listed above."
    exit 0
}

# The launcher refuses to load a game whose folder name no longer matches the manifest.
$expectedFolder = $newSegments[-1]
Get-ChildItem -LiteralPath $ManifestDirectory -Filter "*.item" -File | ForEach-Object {
    try {
        $manifest = (Read-TextFileWithBom -Path $_.FullName).Text | ConvertFrom-Json
    }
    catch {
        return
    }

    if ($manifest.InstallLocation -notmatch [regex]::Escape($NewPath)) {
        return
    }

    $mandatory = $manifest.MandatoryAppFolderName
    if (-not [string]::IsNullOrWhiteSpace($mandatory) -and $mandatory -ne $expectedFolder) {
        Write-Warning "$($manifest.DisplayName) expects its folder to be named '$mandatory', but the new path ends in '$expectedFolder'. Rename the folder or the launcher may not find the install."
    }
}

Write-Host ""
Write-Host "Updated $totalReplacements reference(s) across $updatedFiles file(s)."

if (-not $NoBackup -and (Test-Path -LiteralPath $BackupDirectory)) {
    Write-Host "Backups saved to: $BackupDirectory"
}

Write-Host "You can now start the Epic Games Launcher."
Write-Host "It may show 'Verify' on first launch - let it verify the files in-place."
