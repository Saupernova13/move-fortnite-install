<#
.SYNOPSIS
    Updates Epic Games Launcher manifests after moving Fortnite to a new drive/folder.
.DESCRIPTION
    After physically moving the Fortnite installation directory, the Epic Games Launcher
    still points to the old path in its .item manifest files. This script locates the
    correct manifest in ProgramData and updates all paths to the new location, so the
    launcher finds the game without requiring a re-download.
.PARAMETER OldPath
    The original (old) installation path of Fortnite, e.g. "I:\Games\PC\Fortnite\Fortnite"
.PARAMETER NewPath
    The new installation path of Fortnite, e.g. "G:\Games\PC\Fortnite"
.EXAMPLE
    .\Move-Fortnite.ps1 -OldPath "I:\Games\PC\Fortnite\Fortnite" -NewPath "G:\Games\PC\Fortnite"
.NOTES
    Run this script as Administrator. The Epic Games Launcher must NOT be running.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $true)]
    [string]$OldPath,

    [Parameter(Mandatory = $true)]
    [string]$NewPath
)

$ErrorActionPreference = "Stop"

$manifestDir = "$env:ProgramData\Epic\EpicGamesLauncher\Data\Manifests"

if (-not (Test-Path -LiteralPath $manifestDir)) {
    Write-Error "Manifest directory not found: $manifestDir"
    exit 1
}

$itemFiles = Get-ChildItem -Path $manifestDir -Filter "*.item"

$updated = $false

foreach ($file in $itemFiles) {
    $content = Get-Content -LiteralPath $file.FullName -Raw

    if ($content -notmatch [regex]::Escape($OldPath)) {
        continue
    }

    Write-Host "Updating manifest: $($file.Name)"

    $updatedContent = $content -replace [regex]::Escape($OldPath), $NewPath

    Set-Content -LiteralPath $file.FullName -Value $updatedContent -NoNewline -Encoding UTF8

    Write-Host "  Done - $($file.Name)"
    $updated = $true
}

if (-not $updated) {
    Write-Warning "No manifests found containing the old path '$OldPath'."
    Write-Warning "Make sure the path matches exactly what appears in the Epic manifest (check $manifestDir)."
    exit 0
}

Write-Host ""
Write-Host "All manifests updated. You can now start Epic Games Launcher."
Write-Host "It may show 'Verify' on first launch - let it verify the files in-place."
