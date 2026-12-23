<#
.SYNOPSIS
Capture a release snapshot, compare it to the baseline and previous release, and write health reports.

.DESCRIPTION
Captures a read-only snapshot of the supplied WIM, a mounted image, or the running VM with -Online.
Use -Online directly on a prepared VM to check that prep steps are complete before image capture.
The snapshot is stored under snapshots\, compared with baseline.json and with the most recent
previous snapshot, and written as Markdown, HTML and JSON reports under reports\.

Exit codes:
  0  no fail-level findings (warnings are allowed unless -FailOnWarning is used)
  2  at least one fail-level finding, or any warning when -FailOnWarning is used
  1  runtime or capture error

.PARAMETER WimPath
Path to the release WIM (for example install.wim). The image is mounted read-only.

.PARAMETER ImageIndex
Image index inside the WIM. Defaults to 1.

.PARAMETER ImageName
Image name inside the WIM. Overrides -ImageIndex when supplied.

.PARAMETER MountedPath
Root directory of an already-mounted Windows image.

.PARAMETER Online
Inspect the currently running Windows VM directly with no WIM mount. Use this to verify that all
prep steps are complete on the live VM before sysprep/image capture. Requires elevated PowerShell
on Windows.

.PARAMETER Label
Release label, for example '2026.12'. Defaults to release-<UTC timestamp>.

.PARAMETER StorePath
Health store directory containing baseline.json. Defaults to .\WdsImageHealth.

.PARAMETER Deep
Also run DISM /Cleanup-Image /ScanHealth. Recommended for release gates and essential if the baseline was captured with -Deep.

.PARAMETER IncludeInboxDrivers
Include Microsoft inbox drivers in the snapshot. Comparisons still focus findings on third-party drivers.

.PARAMETER SkipHash
Skip SHA256 hashing of the WIM file.

.PARAMETER SkipFootprintScan
Skip directory size and file-count scanning.

.PARAMETER ScratchPath
Optional empty local directory used as the mount point.

.PARAMETER PolicyPath
Optional policy JSON overriding the default thresholds and protected lists.

.PARAMETER FailOnWarning
Treat warnings as a gate failure (exit code 2).

.EXAMPLE
.\Test-WdsImageRelease.ps1 -WimPath D:\Images\Win11-24H2-2026.12.wim -ImageIndex 1 -Label '2026.12' -Deep

.EXAMPLE
.\Test-WdsImageRelease.ps1 -WimPath D:\Images\Win11-24H2-2027.01.wim -Label '2027.01' -Deep -FailOnWarning

.EXAMPLE
.\Test-WdsImageRelease.ps1 -Online -Label 'vm01-precapture' -StorePath C:\WdsImageHealth -Deep -FailOnWarning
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
    [switch]$Deep,
    [switch]$IncludeInboxDrivers,
    [switch]$SkipHash,
    [switch]$SkipFootprintScan,
    [string]$ScratchPath,
    [string]$PolicyPath,
    [switch]$FailOnWarning
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'WdsImageHealth.psm1') -Force

try {
    $result = Invoke-WdsImageReleaseCheck @PSBoundParameters
    $comparison = $result.comparison
    $summary = $comparison.summary
    $current = $comparison.current
    Write-Host ''
    Write-Host 'WDS image health release check' -ForegroundColor Cyan
    Write-Host ("  Release        : {0} ({1})" -f $current.label, $current.snapshot_id)
    if ($current.mounted_from -eq 'online') {
        Write-Host ("  Source         : online ({0})" -f $current.computer_name)
    }
    Write-Host ("  Baseline       : {0} ({1})" -f $comparison.baseline.label, $comparison.baseline.snapshot_id)
    if ($comparison.previous) {
        Write-Host ("  Previous       : {0} ({1})" -f $comparison.previous.label, $comparison.previous.snapshot_id)
    } else {
        Write-Host '  Previous       : none (first release against this baseline)'
    }
    Write-Host ("  Snapshot saved : {0}" -f $result.snapshot_path)
    Write-Host ("  Result vs baseline : {0} - {1} fail, {2} warn, {3} info" -f $summary.result.ToUpperInvariant(), $summary.counts.fail, $summary.counts.warn, $summary.counts.info)
    if ($comparison.previous_comparison) {
        $p = $comparison.previous_comparison.summary
        Write-Host ("  Result vs previous : {0} - {1} fail, {2} warn, {3} info" -f $p.result.ToUpperInvariant(), $p.counts.fail, $p.counts.warn, $p.counts.info)
    }
    $blocking = @($comparison.findings | Where-Object { $_.severity -eq 'fail' -or ($FailOnWarning -and $_.severity -eq 'warn') })
    foreach ($finding in $blocking) {
        Write-Host ("    [{0}] {1}: {2}" -f $finding.severity.ToUpperInvariant(), $finding.title, $finding.detail)
    }
    Write-Host ''
    Write-Host '  Reports:'
    Write-Host ("    HTML     : {0}" -f $result.report.html_path)
    Write-Host ("    Markdown : {0}" -f $result.report.markdown_path)
    Write-Host ("    JSON     : {0}" -f $result.report.json_path)
    Write-Host ''
    if ($result.exit_code -eq 0) {
        if ($summary.counts.warn -gt 0) {
            Write-Host 'Gate passed with warnings (use -FailOnWarning to block on warnings).' -ForegroundColor Yellow
        } else {
            Write-Host 'Gate passed.' -ForegroundColor Green
        }
    } else {
        Write-Host 'Gate failed.' -ForegroundColor Red
    }
    exit $result.exit_code
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    exit 1
}
