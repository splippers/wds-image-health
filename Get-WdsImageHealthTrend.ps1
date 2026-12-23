<#
.SYNOPSIS
Build a chronological health trend across baseline and stored release snapshots.

.DESCRIPTION
Reads baseline.json and snapshots\*.json from the health store, compares each release snapshot
with the baseline, and writes trend.json, trend.md and a self-contained trend.html with charts.

.PARAMETER StorePath
Health store directory. Defaults to .\WdsImageHealth.

.PARAMETER OutputDirectory
Directory for trend reports. Defaults to <StorePath>\reports.

.PARAMETER PolicyPath
Optional policy JSON used for status comparisons. Defaults to wds-health-policy.json next to the module.

.PARAMETER NameBase
Base file name (without extension) for trend reports. Defaults to trend.

.EXAMPLE
.\Get-WdsImageHealthTrend.ps1

.EXAMPLE
.\Get-WdsImageHealthTrend.ps1 -StorePath D:\WDS\ImageHealth -OutputDirectory D:\WDS\ImageHealth\reports
#>
[CmdletBinding()]
param(
    [string]$StorePath = '.\WdsImageHealth',
    [string]$OutputDirectory,
    [string]$PolicyPath,
    [string]$NameBase = 'trend'
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'WdsImageHealth.psm1') -Force

try {
    $script:WdsTrendStore = if ([System.IO.Path]::IsPathRooted($StorePath)) { [System.IO.Path]::GetFullPath($StorePath) } else { [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $StorePath)) }
    if (-not $OutputDirectory) { $OutputDirectory = Join-Path $script:WdsTrendStore 'reports' }
    $trendParams = @{ StorePath = $StorePath }
    if ($PolicyPath) { $trendParams['PolicyPath'] = $PolicyPath }
    $trend = Get-WdsImageHealthTrend @trendParams
    $report = New-WdsImageHealthTrendReport -Trend $trend -OutputDirectory $OutputDirectory -NameBase $NameBase
    Write-Host ''
    Write-Host 'WDS image health trend' -ForegroundColor Cyan
    Write-Host ("  Snapshots : {0}" -f $trend.summary.snapshot_count)
    Write-Host ("  Baseline  : {0}" -f $(if ($trend.baseline_present) { $trend.baseline.label } else { 'missing (statuses use capture checks)' }))
    Write-Host ("  Latest    : {0} - {1}" -f $trend.summary.latest_label, ([string]$trend.summary.latest_status).ToUpperInvariant())
    $loadErrors = @($trend.summary.load_errors)
    if ($loadErrors.Count -gt 0) { Write-Host ("  Load warnings : {0}" -f $loadErrors.Count) -ForegroundColor Yellow }
    Write-Host ''
    Write-Host ("  HTML      : {0}" -f $report.html_path)
    Write-Host ("  Markdown  : {0}" -f $report.markdown_path)
    Write-Host ("  JSON      : {0}" -f $report.json_path)
    Write-Host ''
    exit 0
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    exit 1
}
