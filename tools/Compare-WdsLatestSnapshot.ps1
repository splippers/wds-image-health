#requires -Version 5.1
<#
.SYNOPSIS
Compare the latest saved snapshot (or explicit snapshot paths) against the health baseline.

.DESCRIPTION
When -Current is omitted, reads snapshots\*.json from the health store, selects the newest
captured snapshot as current and the one before it as previous, then delegates to
Compare-WdsImageHealth.ps1. When -Current is supplied, -Previous is used only if explicitly given.

.PARAMETER Current
Current snapshot JSON path. Defaults to the newest snapshot in the store.

.PARAMETER Previous
Optional previous release snapshot JSON path.

.PARAMETER Baseline
Baseline snapshot JSON path. Defaults to <StorePath>\baseline.json.

.PARAMETER StorePath
Health store directory. Defaults to C:\WdsImageHealth.

.PARAMETER PolicyPath
Optional policy JSON override.

.PARAMETER OutputDirectory
Report output directory. Defaults to <StorePath>\reports.

.PARAMETER FailOnWarning
Treat warnings as gate failures (exit code 2).
#>
[CmdletBinding()]
param(
    [string]$Current,
    [string]$Previous,
    [string]$Baseline,
    [string]$StorePath = 'C:\WdsImageHealth',
    [string]$PolicyPath,
    [string]$OutputDirectory,
    [switch]$FailOnWarning
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $projectRoot 'WdsImageHealth.psm1') -Force

try {
    $store = if ([System.IO.Path]::IsPathRooted($StorePath)) {
        [System.IO.Path]::GetFullPath($StorePath)
    } else {
        [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $StorePath))
    }
    if ([string]::IsNullOrWhiteSpace($Baseline)) {
        $Baseline = Join-Path $store 'baseline.json'
    }
    if (-not (Test-Path -LiteralPath $Baseline -PathType Leaf)) {
        throw "No baseline found at $Baseline. Run baseline.cmd first."
    }

    if ([string]::IsNullOrWhiteSpace($Current)) {
        $snapshotsDir = Join-Path $store 'snapshots'
        if (-not (Test-Path -LiteralPath $snapshotsDir -PathType Container)) {
            throw "No snapshots found at $snapshotsDir. Run check.cmd or snapshot.cmd first."
        }
        $baselineId = ''
        try {
            $baselineSnapshot = Read-WdsImageHealthSnapshot -Path $Baseline
            $baselineId = [string]$baselineSnapshot.snapshot_id
        } catch {
        }

        $candidates = New-Object 'System.Collections.Generic.List[object]'
        foreach ($file in @(Get-ChildItem -LiteralPath $snapshotsDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            try {
                $snapshot = Read-WdsImageHealthSnapshot -Path $file.FullName
                $snapshotId = [string]$snapshot.snapshot_id
                if ($snapshotId -and $baselineId -and $snapshotId -eq $baselineId) { continue }
                $stamp = [string]$snapshot.captured_utc
                if ([string]::IsNullOrWhiteSpace($stamp)) {
                    $stamp = [System.IO.File]::GetLastWriteTimeUtc($file.FullName).ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
                }
                $candidates.Add([pscustomobject]@{ Path = $file.FullName; Stamp = $stamp })
            } catch {
                Write-Warning ("Skipping unreadable snapshot '{0}': {1}" -f $file.FullName, $_.Exception.Message)
            }
        }
        $ordered = @($candidates | Sort-Object -Property Stamp)
        if ($ordered.Count -eq 0) {
            throw "No valid snapshots found under $snapshotsDir. Run check.cmd or snapshot.cmd first."
        }
        $Current = $ordered[$ordered.Count - 1].Path
        if ([string]::IsNullOrWhiteSpace($Previous) -and $ordered.Count -ge 2) {
            $Previous = $ordered[$ordered.Count - 2].Path
        }
    }

    if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
        $OutputDirectory = Join-Path $store 'reports'
    }

    $compareParams = @{
        Baseline         = $Baseline
        Current          = $Current
        OutputDirectory  = $OutputDirectory
    }
    if (-not [string]::IsNullOrWhiteSpace($Previous)) { $compareParams['Previous'] = $Previous }
    if (-not [string]::IsNullOrWhiteSpace($PolicyPath)) { $compareParams['PolicyPath'] = $PolicyPath }
    if ($FailOnWarning) { $compareParams['FailOnWarning'] = $true }

    & (Join-Path $projectRoot 'Compare-WdsImageHealth.ps1') @compareParams
    exit $LASTEXITCODE
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    exit 1
}
