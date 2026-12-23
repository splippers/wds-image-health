#requires -Version 5.1
Set-StrictMode -Version Latest

$script:WdsHealthToolName = 'WdsImageHealth'
$script:WdsHealthVersion = '1.1.0'
$script:WdsHealthSchema = 'wds-image-health/1'
$script:WdsHealthComparisonSchema = 'wds-image-health-comparison/1'
$script:WdsHealthTrendSchema = 'wds-image-health-trend/1'
$script:WdsHealthModuleRoot = $PSScriptRoot

$libRoot = Join-Path $PSScriptRoot 'lib'
foreach ($file in @('Common.ps1', 'Capture.ps1', 'Compare.ps1', 'Report.ps1', 'Trend.ps1', 'Workflow.ps1')) {
    . (Join-Path $libRoot $file)
}

Export-ModuleMember -Function @(
    'ConvertTo-WdsUtcText',
    'Read-WdsJsonFile',
    'Write-WdsJsonFile',
    'Get-WdsList',
    'Format-WdsBytes',
    'Format-WdsDelta',
    'Format-WdsPercent',
    'Get-WdsImageHealthPolicy',
    'Get-WdsImageHealthSnapshot',
    'Save-WdsImageHealthSnapshot',
    'Read-WdsImageHealthSnapshot',
    'Get-WdsSnapshotReference',
    'Get-WdsSnapshotFileStem',
    'Compare-WdsImageHealthSnapshot',
    'New-WdsImageHealthReport',
    'Get-WdsImageHealthTrend',
    'New-WdsImageHealthTrendReport',
    'Invoke-WdsImageBaseline',
    'Invoke-WdsImageReleaseCheck'
)
