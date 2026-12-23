<#
.SYNOPSIS
Capture a read-only health snapshot of a WDS Windows image or a live Windows VM without
comparing it to a baseline.

.DESCRIPTION
Useful for ad-hoc inspection (WIM, mounted image, or -Online live VM) or for collecting a snapshot
file that can later be passed to Compare-WdsImageHealth.ps1. Use -Online on the VM to check prep
steps directly before image capture. To track releases against a baseline, use
New-WdsImageBaseline.ps1 once and Test-WdsImageRelease.ps1 for every prep check or release.

.PARAMETER WimPath
Path to the WIM file. The image is mounted read-only during capture.

.PARAMETER ImageIndex
Image index inside the WIM. Defaults to 1.

.PARAMETER ImageName
Image name inside the WIM. Overrides -ImageIndex when supplied.

.PARAMETER MountedPath
Root directory of an already-mounted Windows image.

.PARAMETER Online
Inspect the currently running Windows VM directly with no WIM mount. Use this for pre-capture prep
checks or for collecting a live snapshot to compare later. Requires elevated PowerShell on Windows.

.PARAMETER Label
Human-readable label stored in the snapshot.

.PARAMETER StorePath
Health store directory used when -OutputPath is not supplied. Defaults to .\WdsImageHealth.

.PARAMETER OutputPath
Explicit JSON file path for the snapshot.

.PARAMETER Deep
Also run DISM /Cleanup-Image /ScanHealth.

.PARAMETER IncludeInboxDrivers
Include Microsoft inbox drivers in the driver inventory.

.PARAMETER SkipHash
Skip SHA256 hashing of the WIM file.

.PARAMETER SkipFootprintScan
Skip directory size and file-count scanning.

.PARAMETER ScratchPath
Optional empty local directory used as the mount point.

.PARAMETER PolicyPath
Optional policy JSON.

.EXAMPLE
.\Get-WdsImageHealthSnapshot.ps1 -WimPath D:\Images\Win11-24H2.wim -ImageIndex 1 -Label 'ad-hoc-check' -Deep

.EXAMPLE
.\Get-WdsImageHealthSnapshot.ps1 -Online -Label 'prep-check-before-capture' -StorePath C:\WdsImageHealth -Deep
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

    [string]$Label,
    [string]$StorePath = '.\WdsImageHealth',
    [string]$OutputPath,
    [switch]$Deep,
    [switch]$IncludeInboxDrivers,
    [switch]$SkipHash,
    [switch]$SkipFootprintScan,
    [string]$ScratchPath,
    [string]$PolicyPath
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'WdsImageHealth.psm1') -Force

try {
    $capture = @{
        Label               = $Label
        Kind                = 'snapshot'
        Deep                = [bool]$Deep
        IncludeInboxDrivers = [bool]$IncludeInboxDrivers
        SkipHash            = [bool]$SkipHash
        SkipFootprintScan   = [bool]$SkipFootprintScan
        PolicyPath          = $PolicyPath
    }
    if ($PSCmdlet.ParameterSetName -eq 'Wim') {
        $capture['WimPath'] = $WimPath
        $capture['ImageIndex'] = $ImageIndex
        if ($ImageName) { $capture['ImageName'] = $ImageName }
    } elseif ($PSCmdlet.ParameterSetName -eq 'Online') {
        $capture['Online'] = $true
    } else {
        $capture['MountedPath'] = $MountedPath
    }
    $snapshot = Get-WdsImageHealthSnapshot @capture
    if ([string]::IsNullOrWhiteSpace($Label)) {
        $snapshot.label = 'snapshot-' + $snapshot.captured_utc.Replace('-', '').Replace(':', '').Replace('T', '-').Replace('Z', '')
    }

    if ($OutputPath) {
        $fullOutput = if ([System.IO.Path]::IsPathRooted($OutputPath)) { [System.IO.Path]::GetFullPath($OutputPath) } else { [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $OutputPath)) }
    } else {
        $store = if ([System.IO.Path]::IsPathRooted($StorePath)) { [System.IO.Path]::GetFullPath($StorePath) } else { [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $StorePath)) }
        $snapshotsDir = Join-Path $store 'snapshots'
        $stem = Get-WdsSnapshotFileStem -Snapshot $snapshot
        $fullOutput = Join-Path $snapshotsDir ($stem + '.json')
    }
    $savedPath = Save-WdsImageHealthSnapshot -Snapshot $snapshot -Path $fullOutput
    $summary = $snapshot.summary
    Write-Host ''
    Write-Host 'WDS image health snapshot saved' -ForegroundColor Cyan
    Write-Host ("  Snapshot : {0} ({1})" -f $snapshot.snapshot_id, $snapshot.label)
    Write-Host ("  Captured : {0}" -f $snapshot.captured_utc)
    if ($snapshot.source.mounted_from -eq 'online') {
        Write-Host ("  Source   : online ({0}, {1})" -f $snapshot.source.computer_name, $snapshot.source.system_drive)
    }
    Write-Host ("  Health   : {0} - {1} fail, {2} warn, {3} info" -f $summary.overall.ToUpperInvariant(), $summary.counts.fail, $summary.counts.warn, $summary.counts.info)
    Write-Host ("  File     : {0}" -f $savedPath)
    Write-Host ''
    exit 0
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    exit 1
}
