<#
.SYNOPSIS
Capture the baseline health snapshot of a WDS Windows image.

.DESCRIPTION
Mounts a WIM read-only, inspects an already-mounted image, or inspects the running Windows VM
directly with -Online. Collects OS, readiness, servicing, driver, app, service and footprint health
data and saves the result as baseline.json in the health store. Run this once, then use
Test-WdsImageRelease.ps1 for each pre-capture VM check or new image release.

The source image and online system are never modified. A baseline capture takes several minutes;
-Deep adds a full component-store ScanHealth pass.

.PARAMETER WimPath
Path to install.wim (or another WIM). The image is mounted read-only during capture.

.PARAMETER ImageIndex
Image index inside the WIM. Defaults to 1. Use Get-WindowsImage -ImagePath <wim> to list indexes.

.PARAMETER ImageName
Image name inside the WIM. Overrides -ImageIndex when supplied.

.PARAMETER MountedPath
Root directory of an already-mounted Windows image. WIM metadata and file hash are not available
in this mode.

.PARAMETER Online
Inspect the currently running Windows system directly (no WIM mount). Use this on the VM after
prep steps and before image capture. Requires an elevated PowerShell session on Windows.

.PARAMETER Label
Human-readable label stored in the snapshot.

.PARAMETER StorePath
Health store directory. Defaults to .\WdsImageHealth relative to the current directory.

.PARAMETER Deep
Also run DISM /Cleanup-Image /ScanHealth. Slower, but gives a stronger component-store baseline.

.PARAMETER IncludeInboxDrivers
Include Microsoft inbox drivers in the driver inventory. By default only third-party drivers are tracked.

.PARAMETER SkipHash
Skip SHA256 hashing of the WIM file.

.PARAMETER SkipFootprintScan
Skip directory size and file-count scanning.

.PARAMETER ScratchPath
Optional empty local directory used as the mount point. Must be empty.

.PARAMETER PolicyPath
Optional policy JSON. Defaults to wds-health-policy.json next to the module.

.PARAMETER Force
Replace an existing baseline. The old baseline.json is copied to archive\ first.

.PARAMETER AllowUnhealthyBaseline
Install the baseline even when the capture health is CRITICAL. Without this switch a
critical capture is refused: baseline.json is not created or replaced, any existing
baseline is left untouched, and the script exits 2. Use only when the critical finding
is understood and intentional.

.EXAMPLE
.\New-WdsImageBaseline.ps1 -WimPath D:\Images\Win11-24H2-Baseline.wim -ImageIndex 1 -Label '2026.11-baseline' -Deep

.EXAMPLE
.\New-WdsImageBaseline.ps1 -Online -Label 'prep-baseline' -StorePath C:\WdsImageHealth -Deep

.EXAMPLE
.\New-WdsImageBaseline.ps1 -WimPath D:\Images\Win11-24H2-2027.01.wim -ImageIndex 1 -Label '2027.01-baseline' -Deep -Force
#>
[CmdletBinding(DefaultParameterSetName = 'Wim')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Wim', Position = 0)]
    [string]$WimPath,

    [Parameter(ParameterSetName = 'Wim')]
    [ValidateRange(1, 9999)]
    [int]$ImageIndex = 1,

    [Parameter(ParameterSetName = 'Wim')]
    [string]$ImageName,

    [Parameter(Mandatory = $true, ParameterSetName = 'Mounted')]
    [string]$MountedPath,

    [Parameter(Mandatory = $true, ParameterSetName = 'Online')]
    [switch]$Online,

    [string]$Label = 'baseline',
    [string]$StorePath = '.\WdsImageHealth',
    [switch]$Deep,
    [switch]$IncludeInboxDrivers,
    [switch]$SkipHash,
    [switch]$SkipFootprintScan,
    [string]$ScratchPath,
    [string]$PolicyPath,
    [switch]$Force,
    [switch]$AllowUnhealthyBaseline
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'WdsImageHealth.psm1') -Force

try {
    $result = Invoke-WdsImageBaseline @PSBoundParameters
    $snapshot = $result.snapshot
    $summary = $snapshot.summary
    Write-Host ''
    Write-Host 'WDS image health baseline captured' -ForegroundColor Cyan
    Write-Host ("  Snapshot   : {0} ({1})" -f $snapshot.snapshot_id, $snapshot.label)
    Write-Host ("  Captured   : {0}" -f $snapshot.captured_utc)
    $identity = @($snapshot.windows.product_name, $snapshot.windows.display_version, $snapshot.windows.full_build, $snapshot.windows.architecture) | Where-Object { $_ }
    Write-Host ("  Windows    : {0}" -f ($identity -join ' '))
    if ($snapshot.source.mounted_from -eq 'online') {
        Write-Host ("  Source     : online ({0}, {1})" -f $snapshot.source.computer_name, $snapshot.source.system_drive)
    } else {
        Write-Host ("  Image      : {0} (index {1})" -f $snapshot.source.image_name, $snapshot.source.image_index)
        Write-Host ("  WIM SHA256 : {0}" -f $(if ($snapshot.source.wim_sha256) { $snapshot.source.wim_sha256 } else { 'skipped/unavailable' }))
    }
    Write-Host ("  Health     : {0} - {1} fail, {2} warn, {3} info" -f $summary.overall.ToUpperInvariant(), $summary.counts.fail, $summary.counts.warn, $summary.counts.info)
    if ($result.saved) {
        Write-Host ("  Baseline   : {0}" -f $result.baseline_path)
    } else {
        Write-Host '  Baseline   : NOT SAVED - capture health is CRITICAL.' -ForegroundColor Red
        Write-Host '               Any existing baseline.json was left untouched.'
        Write-Host '               Fix the VM/image and re-capture, or rerun with -AllowUnhealthyBaseline'
        Write-Host '               only if the critical finding is understood and intentional.'
    }
    if ($result.archived_path) { Write-Host ("  Archived   : {0}" -f $result.archived_path) }
    foreach ($check in @($snapshot.checks | Where-Object { $_.severity -in @('fail', 'warn') })) {
        Write-Host ("    [{0}] {1}: {2}" -f $check.severity.ToUpperInvariant(), $check.title, $check.detail)
    }
    Write-Host ''
    exit $result.exit_code
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    exit 1
}
