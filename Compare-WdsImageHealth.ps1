<#
.SYNOPSIS
Compare two saved WDS image health snapshots and optionally include a previous release snapshot.

.DESCRIPTION
Reads a baseline snapshot and a current snapshot (JSON files created by the capture scripts),
optionally reads a previous snapshot for release-over-release trend analysis, and writes
Markdown, HTML and JSON comparison reports.

Exit codes:
  0  no fail-level findings (warnings are allowed unless -FailOnWarning is used)
  2  at least one fail-level finding, or any warning when -FailOnWarning is used
  1  runtime error

.PARAMETER Baseline
Path to the baseline snapshot JSON (usually <StorePath>\baseline.json).

.PARAMETER Current
Path to the current/release snapshot JSON.

.PARAMETER Previous
Optional path to the previous release snapshot JSON for release-over-release findings.

.PARAMETER PolicyPath
Optional policy JSON. Defaults to wds-health-policy.json next to the module.

.PARAMETER OutputDirectory
Directory for report files. Defaults to a reports\ directory next to the current snapshot.

.PARAMETER NameBase
Optional base file name (without extension) for the report files.

.PARAMETER FailOnWarning
Treat warnings as a gate failure (exit code 2).

.EXAMPLE
.\Compare-WdsImageHealth.ps1 -Baseline .\WdsImageHealth\baseline.json -Current .\WdsImageHealth\snapshots\release-a.json

.EXAMPLE
.\Compare-WdsImageHealth.ps1 -Baseline .\WdsImageHealth\baseline.json -Previous .\WdsImageHealth\snapshots\2026-11.json -Current .\WdsImageHealth\snapshots\2026-12.json -OutputDirectory .\Reports -FailOnWarning
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Baseline,

    [Parameter(Mandatory = $true)]
    [string]$Current,

    [string]$Previous,
    [string]$PolicyPath,
    [string]$OutputDirectory,
    [string]$NameBase,
    [switch]$FailOnWarning
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'WdsImageHealth.psm1') -Force

try {
    $baselineSnapshot = Read-WdsImageHealthSnapshot -Path $Baseline
    $currentSnapshot = Read-WdsImageHealthSnapshot -Path $Current
    $previousSnapshot = $null
    if ($Previous) { $previousSnapshot = Read-WdsImageHealthSnapshot -Path $Previous }
    $policy = Get-WdsImageHealthPolicy -PolicyPath $PolicyPath
    $comparison = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baselineSnapshot -CurrentSnapshot $currentSnapshot -PreviousSnapshot $previousSnapshot -Policy $policy

    $result = [string]$comparison.summary.result
    $exitCode = 0
    if ($result -eq 'fail' -or ($result -eq 'warning' -and $FailOnWarning)) { $exitCode = 2 }
    $comparison.summary['exit_code'] = $exitCode
    $comparison.summary['fail_on_warning'] = [bool]$FailOnWarning

    if (-not $OutputDirectory) {
        $currentFull = (Resolve-Path -LiteralPath $Current).Path
        $OutputDirectory = Join-Path (Split-Path -Parent $currentFull) 'reports'
    }
    $reportParams = @{ Comparison = $comparison; OutputDirectory = $OutputDirectory }
    if ($NameBase) { $reportParams['NameBase'] = $NameBase }
    $report = New-WdsImageHealthReport @reportParams

    $summary = $comparison.summary
    Write-Host ''
    Write-Host 'WDS image health comparison' -ForegroundColor Cyan
    Write-Host ("  Baseline : {0}" -f $Baseline)
    Write-Host ("  Current  : {0}" -f $Current)
    if ($comparison.previous_comparison) { Write-Host ("  Previous : {0}" -f $Previous) }
    Write-Host ("  Result   : {0} - {1} fail, {2} warn, {3} info" -f $summary.result.ToUpperInvariant(), $summary.counts.fail, $summary.counts.warn, $summary.counts.info)
    foreach ($finding in @($comparison.findings | Where-Object { $_.severity -eq 'fail' -or ($FailOnWarning -and $_.severity -eq 'warn') })) {
        Write-Host ("    [{0}] {1}: {2}" -f $finding.severity.ToUpperInvariant(), $finding.title, $finding.detail)
    }
    Write-Host ''
    Write-Host ("  HTML     : {0}" -f $report.html_path)
    Write-Host ("  Markdown : {0}" -f $report.markdown_path)
    Write-Host ("  JSON     : {0}" -f $report.json_path)
    Write-Host ''
    exit $exitCode
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    exit 1
}
