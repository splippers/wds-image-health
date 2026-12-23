#requires -Version 5.1
<#
.SYNOPSIS
Offline test suite for the WDS Image Health scripts (compare, report, trend, workflow, capture helpers).

.DESCRIPTION
Runs on any platform with PowerShell 5.1+ or PowerShell 7. Image capture itself requires Windows
and DISM; this suite exercises fixtures, mocked workflow capture, policy handling, report/trend
generation, and the platform-neutral capture helpers.

.EXAMPLE
pwsh -File .\tests\Invoke-WdsImageHealthTests.ps1
#>
[CmdletBinding()]
param(
    [switch]$KeepTestOutput
)

$ErrorActionPreference = 'Stop'
$script:Passed = 0
$script:Failed = 0
$script:Failures = New-Object 'System.Collections.Generic.List[string]'

function Invoke-TestCase {
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][scriptblock]$Body)
    try {
        & $Body
        $script:Passed++
        Write-Host ("PASS  {0}" -f $Name) -ForegroundColor Green
    } catch {
        $script:Failed++
        $message = "{0}: {1}" -f $Name, $_.Exception.Message
        $script:Failures.Add($message)
        Write-Host ("FAIL  {0}" -f $message) -ForegroundColor Red
    }
}

function Assert-True {
    param([AllowNull()]$Condition, [string]$Message = 'Expected condition to be true.')
    if (-not $Condition) { throw $Message }
}

function Assert-False {
    param([AllowNull()]$Condition, [string]$Message = 'Expected condition to be false.')
    if ($Condition) { throw $Message }
}

function Assert-Equal {
    param([AllowNull()]$Expected, [AllowNull()]$Actual, [string]$Message = '')
    if ($Expected -ne $Actual) {
        $detail = "Expected '$Expected' but got '$Actual'."
        if ($Message) { $detail = "$Message $detail" }
        throw $detail
    }
}

function Assert-Match {
    param([AllowNull()][string]$Text, [string]$Pattern, [string]$Message = '')
    if ($Text -notmatch $Pattern) {
        $detail = "Text did not match pattern '$Pattern'."
        if ($Message) { $detail = "$Message $detail" }
        throw $detail
    }
}

function Assert-Throws {
    param([Parameter(Mandatory = $true)][scriptblock]$Body, [string]$Pattern = '')
    $threw = $false
    $message = ''
    try { & $Body } catch { $threw = $true; $message = $_.Exception.Message }
    if (-not $threw) { throw 'Expected script block to throw, but it completed normally.' }
    if ($Pattern -and $message -notmatch $Pattern) { throw "Expected exception matching '$Pattern' but got '$message'." }
}

function Assert-File {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Expected file not found: $Path" }
    if ((Get-Item -LiteralPath $Path -Force).Length -le 0) { throw "Expected non-empty file: $Path" }
}

$projectRoot = Split-Path -Parent $PSScriptRoot
if (-not $projectRoot) { $projectRoot = (Get-Location).Path }
$modulePath = Join-Path $projectRoot 'WdsImageHealth.psm1'
$fixtureDir = Join-Path $PSScriptRoot 'fixtures'
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('WdsImageHealthTests_' + [guid]::NewGuid().ToString('N').Substring(0, 10))
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

try {
    $module = Import-Module $modulePath -Force -PassThru

    Invoke-TestCase 'All scripts parse without syntax errors' {
        $files = @(Get-ChildItem -LiteralPath $projectRoot -Recurse -File |
            Where-Object { $_.Extension -in @('.ps1', '.psm1') -and $_.FullName -notmatch '[\\/]\.git[\\/]' })
        Assert-True ($files.Count -ge 12) 'Expected project scripts and lib files to be present.'
        foreach ($file in $files) {
            $errors = $null
            $tokens = $null
            [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors) | Out-Null
            if ($errors.Count -gt 0) {
                throw ("Parse error in {0}: {1}" -f $file.FullName, $errors[0].Message)
            }
        }
    }

    Invoke-TestCase 'Command wrappers: present, CRLF, and wired to expected scripts' {
        $wrappers = [ordered]@{
            'update.cmd'   = 'Update-WdsImageHealth.ps1'
            'baseline.cmd' = 'New-WdsImageBaseline.ps1'
            'check.cmd'    = 'Test-WdsImageRelease.ps1'
            'snapshot.cmd' = 'Get-WdsImageHealthSnapshot.ps1'
            'compare.cmd'  = 'Compare-WdsLatestSnapshot.ps1'
            'trend.cmd'    = 'Get-WdsImageHealthTrend.ps1'
        }
        foreach ($name in $wrappers.Keys) {
            $path = Join-Path $projectRoot $name
            Assert-File $path
            $text = [System.IO.File]::ReadAllText($path)
            Assert-True ($text.Contains("`r`n")) "$name should use CRLF line endings."
            Assert-False ($text -match "(?<!`r)`n") "$name should not contain bare LF line endings."
            Assert-Match $text ([regex]::Escape($wrappers[$name])) "$name should invoke its expected script."
            Assert-Match $text 'powershell\.exe -NoProfile -ExecutionPolicy Bypass -File' "$name should invoke Windows PowerShell with bypass."
        }
        Assert-Match ([System.IO.File]::ReadAllText((Join-Path $projectRoot 'baseline.cmd'))) '-Online' 'baseline.cmd should use online capture.'
        Assert-Match ([System.IO.File]::ReadAllText((Join-Path $projectRoot 'check.cmd'))) '-FailOnWarning' 'check.cmd should use a strict gate.'
        Assert-Match ([System.IO.File]::ReadAllText((Join-Path $projectRoot 'trend.cmd'))) 'WDS_HEALTH_STORE' 'trend.cmd should use the shared store.'
        Assert-Match ([System.IO.File]::ReadAllText((Join-Path $projectRoot 'baseline.cmd'))) 'allow-unhealthy' 'baseline.cmd should expose the allow-unhealthy opt-in.'
        Assert-Match ([System.IO.File]::ReadAllText((Join-Path $projectRoot 'update.cmd'))) '-Channel' 'update.cmd should pass the update channel through.'

        $updater = [System.IO.File]::ReadAllText((Join-Path $projectRoot 'tools/Update-WdsImageHealth.ps1'))
        Assert-Match $updater "ValidateSet\('Main', 'Release'\)" 'Updater should offer Main and Release channels.'
        Assert-Match $updater 'releases/latest' 'Updater Release channel should resolve the latest GitHub release.'
        $preSyncTestAt = $updater.IndexOf('before syncing')
        $robocopyAt = $updater.IndexOf('robocopy.exe')
        Assert-True ($preSyncTestAt -ge 0 -and $robocopyAt -gt $preSyncTestAt) 'Updater must run the test suite against the downloaded tree before robocopy syncs it.'
        Assert-Match $updater 'Nothing was synced' 'Updater should leave the existing tree untouched when pre-sync tests fail.'

        $ciWorkflow = Join-Path $projectRoot '.github/workflows/tests.yml'
        Assert-File $ciWorkflow
        $ciText = [System.IO.File]::ReadAllText($ciWorkflow)
        Assert-Match $ciText 'windows-latest' 'CI should run the suite on Windows.'
        Assert-Match $ciText 'shell: powershell' 'CI should use in-box Windows PowerShell 5.1, as on the Windows 11 VM.'
        Assert-File (Join-Path $projectRoot '.github/workflows/release.yml')
        Assert-File (Join-Path $projectRoot '.gitattributes')
    }

    Invoke-TestCase 'Policy: default file loads and validates' {
        $policy = Get-WdsImageHealthPolicy
        Assert-Equal 'wds-image-health-policy/1' $policy.schema
        Assert-True ($policy.source -like '*wds-health-policy.json') 'Expected policy source to point at the bundled policy file.'
        Assert-Equal 8 $policy.thresholds.wimGrowthWarnPercent
        Assert-Equal 15 $policy.thresholds.wimGrowthFailPercent
        Assert-True ($policy.protectedServices -contains 'WinDefend') 'Expected WinDefend to be protected by default.'
        Assert-True ($policy.protectedFeatures -contains 'BitLocker') 'Expected BitLocker to be protected by default.'
        Assert-True ($policy.protectedKeyComponents -contains 'windows_defender_engine') 'Expected Defender engine to be protected by default.'
        Assert-True ($policy.expectedOnlineImageStates -contains 'IMAGE_STATE_COMPLETE') 'Expected IMAGE_STATE_COMPLETE to be accepted for online captures.'
        Assert-Equal 268435456 $policy.thresholds.cacheDirectoryWarnBytes['Windows\SoftwareDistribution\Download']
        Assert-Equal 2 $policy.thresholds.userProfileCountWarn
    }

    Invoke-TestCase 'Policy: custom overlay, ignored apps, and validation errors' {
        $customPath = Join-Path $tempRoot 'custom-policy.json'
        $custom = [ordered]@{
            schema = 'wds-image-health-policy/1'
            thresholds = [ordered]@{
                wimGrowthWarnPercent = 4
                wimGrowthFailPercent = 9
                appIncreaseWarn = 2
                appIncreaseFail = 4
                tempDirectoryWarnBytes = 1073741824
                watchedDirectoryGrowthPercent = [ordered]@{ 'Windows\WinSxS' = 50 }
            }
            ignoredProvisionedApps = @('Microsoft.WindowsTerminal')
            protectedServices = @('WinDefend')
            expectedOnlineImageStates = @('IMAGE_STATE_COMPLETE')
        }
        Write-WdsJsonFile -Path $customPath -InputObject $custom
        $policy = Get-WdsImageHealthPolicy -PolicyPath $customPath
        Assert-Equal 4 $policy.thresholds.wimGrowthWarnPercent
        Assert-Equal 9 $policy.thresholds.wimGrowthFailPercent
        Assert-Equal 2 $policy.thresholds.appIncreaseWarn
        Assert-Equal 50 $policy.thresholds.watchedDirectoryGrowthPercent['Windows\WinSxS']
        Assert-Equal 1 @($policy.ignoredProvisionedApps).Count
        Assert-Equal 1 @($policy.protectedServices).Count
        Assert-Equal 10 $policy.thresholds.imageGrowthWarnPercent
        Assert-Equal 1 @($policy.expectedOnlineImageStates).Count
        Assert-Equal 'IMAGE_STATE_COMPLETE' (@($policy.expectedOnlineImageStates)[0])

        $badSchema = Join-Path $tempRoot 'bad-schema.json'
        Write-WdsJsonFile -Path $badSchema -InputObject ([ordered]@{ schema = 'something-else/1' })
        Assert-Throws { Get-WdsImageHealthPolicy -PolicyPath $badSchema } 'Unsupported policy schema'

        $badThresholds = Join-Path $tempRoot 'bad-thresholds.json'
        Write-WdsJsonFile -Path $badThresholds -InputObject ([ordered]@{ schema = 'wds-image-health-policy/1'; thresholds = [ordered]@{ wimGrowthWarnPercent = 20; wimGrowthFailPercent = 10 } })
        Assert-Throws { Get-WdsImageHealthPolicy -PolicyPath $badThresholds } 'must not exceed'

        $badWatched = Join-Path $tempRoot 'bad-watched.json'
        Write-WdsJsonFile -Path $badWatched -InputObject ([ordered]@{ schema = 'wds-image-health-policy/1'; thresholds = [ordered]@{ watchedDirectoryGrowthPercent = [ordered]@{ 'Windows\WinSxS' = -1 } } })
        Assert-Throws { Get-WdsImageHealthPolicy -PolicyPath $badWatched } 'cannot be negative'
    }

    Invoke-TestCase 'Comparison: pass, warning, and fail fixture scenarios' {
        $baseline = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'baseline.json')
        $previous = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'previous-2026.11.json')
        $curPass = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-pass.json')
        $curWarn = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-warn.json')
        $curFail = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-fail.json')

        $prevPair = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $previous
        Assert-Equal 'pass' $prevPair.summary.result
        Assert-Equal 0 $prevPair.summary.counts.fail
        Assert-Equal 0 $prevPair.summary.counts.warn
        Assert-True ($null -eq $prevPair.previous_comparison) 'First release should not have a previous comparison.'
        Assert-True (@($prevPair.findings | Where-Object { $_.id -eq 'identity.ubr_advanced' }).Count -eq 1) 'Expected UBR advanced info finding.'
        Assert-True (@($prevPair.findings | Where-Object { $_.id -eq 'updates.removed_superseded' }).Count -eq 1) 'Expected superseded update info finding.'
        Assert-True ($prevPair.changes.updates.added_kbs -contains 'KB5050000') 'Expected KB5050000 in added updates.'

        $passPair = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curPass -PreviousSnapshot $previous
        Assert-Equal 'pass' $passPair.summary.result
        Assert-True ($null -ne $passPair.previous_comparison) 'Expected previous release comparison.'
        Assert-Equal 'warning' $passPair.previous_comparison.summary.result
        Assert-Equal 'warning' $passPair.summary.previous_result
        Assert-Equal '26100.1000' $passPair.baseline.full_build
        Assert-Equal '26100.1100' $passPair.current.full_build
        Assert-Equal 1 $passPair.metrics.update_count.reference
        Assert-True ($passPair.metrics.update_count.current -eq 1) 'Expected current update count 1.'
        Assert-True ($passPair.metrics.wim_size_bytes.delta -eq 200000000) 'Expected WIM delta of 200,000,000 bytes.'
        Assert-Equal 4 $passPair.metrics.wim_size_bytes.percent

        $warnPair = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curWarn -PreviousSnapshot $previous
        Assert-Equal 'warning' $warnPair.summary.result
        Assert-Equal 0 $warnPair.summary.counts.fail
        Assert-Equal 5 $warnPair.summary.counts.warn
        Assert-Equal 0 $warnPair.summary.exit_code
        foreach ($id in @('drivers.added', 'apps.added', 'readiness.unattend_changed', 'services.disabled_increase', 'updates.pending_state')) {
            Assert-True (@($warnPair.findings | Where-Object { $_.id -eq $id }).Count -eq 1) "Expected warning finding '$id'."
        }
        Assert-True ($warnPair.changes.drivers.added -contains 'oem3.inf (Contoso Wireless)') 'Expected newly added driver in change summary.'
        Assert-True ($warnPair.changes.provisioned_apps.added -contains 'Microsoft.WindowsTerminal') 'Expected newly added app in change summary.'

        $failPair = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curFail
        Assert-Equal 'fail' $failPair.summary.result
        Assert-Equal 2 $failPair.summary.exit_code
        Assert-Equal 11 $failPair.summary.counts.fail
        Assert-Equal 6 $failPair.summary.counts.warn
        foreach ($id in @(
                'drivers.removed_boot_critical', 'footprint.image_growth', 'footprint.wim_growth',
                'identity.ubr_decreased', 'components.protected_missing', 'features.protected_disabled',
                'apps.added', 'readiness.pending_reboot', 'readiness.unattend_invalid',
                'services.protected_disabled', 'updates.removed_without_replacement')) {
            Assert-True (@($failPair.findings | Where-Object { $_.id -eq $id -and $_.severity -eq 'fail' }).Count -eq 1) "Expected fail finding '$id'."
        }
        Assert-True ($failPair.changes.services.protected_newly_disabled -contains 'WinDefend') 'Expected WinDefend newly disabled.'
        Assert-True ($failPair.changes.services.newly_disabled_non_protected -contains 'Spooler') 'Expected Spooler newly disabled.'
        Assert-True (@($failPair.changes.services.protected_changed | Where-Object { $_.name -eq 'EventLog' }).Count -eq 1) 'Expected EventLog protected start mode change.'
        Assert-True ($failPair.changes.key_components.protected_removed -contains 'windows_defender_engine') 'Expected protected component missing.'
        Assert-Equal 3 @($failPair.changes.provisioned_apps.added).Count
        Assert-True (@($failPair.findings | Where-Object { $_.id -eq 'footprint.directory_growth' }).Count -eq 2) 'Expected two watched directory growth warnings.'

        $same = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $baseline -PreviousSnapshot $baseline
        Assert-Equal 'pass' $same.summary.result
        Assert-Equal 0 @($same.findings).Count
        Assert-True ($null -eq $same.previous_comparison) 'Previous comparison should be skipped when previous == baseline/current.'
    }

    Invoke-TestCase 'Comparison: schema validation rejects unsupported snapshots' {
        $baseline = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'baseline.json')
        $bad = [pscustomobject]@{ schema = 'wrong/1'; snapshot_id = 'x' }
        Assert-Throws { Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $bad } 'Unsupported snapshot schema'
        Assert-Throws { Compare-WdsImageHealthSnapshot -BaselineSnapshot $bad -CurrentSnapshot $baseline } 'Unsupported snapshot schema'
    }

    Invoke-TestCase 'Comparison: capture-mode mismatch is informational, not a gate failure' {
        $baseline = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'baseline.json')
        $curOnline = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-pass.json')
        $curOnline.source.mounted_from = 'online'
        $curOnline.windows.image_state = 'IMAGE_STATE_COMPLETE'

        $pair = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curOnline
        Assert-Equal 'pass' $pair.summary.result
        Assert-Equal 0 $pair.summary.counts.warn
        $modeFindings = @($pair.findings | Where-Object { $_.id -eq 'identity.capture_mode_changed' })
        Assert-Equal 1 $modeFindings.Count
        Assert-Equal 'info' $modeFindings[0].severity
        Assert-True ($pair.changes.capture_mode.changed -eq $true) 'Capture-mode change should be recorded in changes.'
        Assert-Equal 'wim' $pair.changes.capture_mode.reference
        Assert-Equal 'online' $pair.changes.capture_mode.current

        $curWim = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-pass.json')
        $sameMode = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curWim
        Assert-Equal 0 @($sameMode.findings | Where-Object { $_.id -eq 'identity.capture_mode_changed' }).Count
        Assert-False $sameMode.changes.capture_mode.changed
    }

    Invoke-TestCase 'Comparison: custom policy overrides ignored apps and protected services' {
        $baseline = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'baseline.json')
        $curWarn = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-warn.json')
        $curFail = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-fail.json')
        $customPath = Join-Path $tempRoot 'compare-policy.json'
        $custom = [ordered]@{
            schema = 'wds-image-health-policy/1'
            thresholds = [ordered]@{ appIncreaseWarn = 2; appIncreaseFail = 4 }
            ignoredProvisionedApps = @('Microsoft.WindowsTerminal')
            protectedServices = @('MpsSvc', 'EventLog')
        }
        Write-WdsJsonFile -Path $customPath -InputObject $custom
        $policy = Get-WdsImageHealthPolicy -PolicyPath $customPath
        $pair = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curWarn -Policy $policy
        Assert-Equal 'warning' $pair.summary.result
        Assert-Equal 4 $pair.summary.counts.warn
        Assert-True (@($pair.findings | Where-Object { $_.id -eq 'apps.added' }).Count -eq 0) 'Ignored app addition should not produce apps.added.'
        Assert-True ($pair.changes.provisioned_apps.ignored_added -contains 'Microsoft.WindowsTerminal') 'Ignored app should be listed in ignored_added.'
        $pairFail = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curFail -Policy $policy
        Assert-True (@($pairFail.findings | Where-Object { $_.id -eq 'services.protected_disabled' }).Count -eq 0) 'Unprotected WinDefend should not produce protected-services finding.'
        Assert-True ($pairFail.changes.services.newly_disabled_non_protected -contains 'WinDefend') 'WinDefend should be tracked as non-protected disabled service.'
        Assert-True ($pairFail.changes.services.protected_newly_disabled.Count -eq 0) 'No protected service newly disabled under custom policy.'
    }

    Invoke-TestCase 'Reports: Markdown, HTML, JSON for pass/warn/fail/empty comparisons' {
        $baseline = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'baseline.json')
        $curWarn = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-warn.json')
        $curFail = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-fail.json')
        $reportDir = Join-Path $tempRoot 'reports'

        $warnComparison = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curWarn
        $warnComparison.summary['fail_on_warning'] = $true
        $warnReport = New-WdsImageHealthReport -Comparison $warnComparison -OutputDirectory $reportDir -NameBase 'fixture-warn'
        Assert-File $warnReport.json_path
        Assert-File $warnReport.markdown_path
        Assert-File $warnReport.html_path
        $warnJson = Read-WdsJsonFile -Path $warnReport.json_path
        Assert-Equal 'wds-image-health-comparison/1' $warnJson.schema
        Assert-Equal 'warning' $warnJson.summary.result
        Assert-True ($warnJson.summary.fail_on_warning -eq $true) 'Expected fail_on_warning in report JSON.'
        $warnMd = Get-Content -LiteralPath $warnReport.markdown_path -Raw
        Assert-Match $warnMd '^# WDS Windows Image Health Comparison'
        Assert-Match $warnMd '\*\*Result vs baseline: WARNING\*\*'
        Assert-Match $warnMd '2026-11-01T10:00:00Z'
        Assert-Match $warnMd ([regex]::Escape('Windows\WinSxS size')) 'Expected single-backslash WinSxS metric label in Markdown.'
        Assert-False ($warnMd -match 'Windows\\\\WinSxS size') 'Unexpected doubled backslash in WinSxS metric label.'
        Assert-Match $warnMd 'drivers\.added|Third-party drivers were added'
        $warnHtml = Get-Content -LiteralPath $warnReport.html_path -Raw
        Assert-Match $warnHtml '^<!DOCTYPE html>'
        Assert-Match $warnHtml '</html>\s*$'
        Assert-Match $warnHtml 'badge warn'
        Assert-Match $warnHtml '-&gt;'
        Assert-Match $warnHtml '2026-11-01T10:00:00Z'
        Assert-False ($warnHtml -match '<script') 'HTML report should not include scripts.'

        $failComparison = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $curFail
        $failComparison.summary['exit_code'] = 2
        $failReport = New-WdsImageHealthReport -Comparison $failComparison -OutputDirectory $reportDir -NameBase 'fixture-fail'
        $failMd = Get-Content -LiteralPath $failReport.markdown_path -Raw
        Assert-Match $failMd '\*\*Result vs baseline: FAIL\*\*'
        Assert-Match $failMd '11 failure\(s\)'
        $failHtml = Get-Content -LiteralPath $failReport.html_path -Raw
        Assert-Match $failHtml 'badge fail'

        $empty = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $baseline
        $emptyReport = New-WdsImageHealthReport -Comparison $empty -OutputDirectory $reportDir -NameBase 'fixture-empty'
        Assert-File $emptyReport.markdown_path
        $emptyMd = Get-Content -LiteralPath $emptyReport.markdown_path -Raw
        Assert-Match $emptyMd 'No baseline regressions, warnings, or informational changes were found\.'
        $emptyHtml = Get-Content -LiteralPath $emptyReport.html_path -Raw
        Assert-Match $emptyHtml 'No baseline regressions, warnings, or informational changes were found\.'

        # Verify HTML escaping of arbitrary finding text.
        $escaping = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $baseline
        $escaping.findings = @([ordered]@{ severity = 'warn'; category = 'Test<script>'; title = 'A & B'; detail = '<img src=x> | pipe' })
        $escaping.summary.result = 'warning'
        $escaping.summary.counts.warn = 1
        $escapeReport = New-WdsImageHealthReport -Comparison $escaping -OutputDirectory $reportDir -NameBase 'fixture-escape'
        $escapeHtml = Get-Content -LiteralPath $escapeReport.html_path -Raw
        Assert-False ($escapeHtml -match '<img src=x>') 'HTML finding detail must be encoded.'
        Assert-Match $escapeHtml '&lt;img src=x&gt;'
        Assert-Match $escapeHtml 'Test&lt;script&gt;'
        $escapeMd = Get-Content -LiteralPath $escapeReport.markdown_path -Raw
        Assert-Match $escapeMd 'pipe' 'Markdown escaping report should contain detail text.'
    }

    Invoke-TestCase 'Trend: chronological statuses, SVG charts, and report files' {
        $store = Join-Path $tempRoot 'trend-store'
        $snapDir = Join-Path $store 'snapshots'
        New-Item -ItemType Directory -Path $snapDir -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $fixtureDir 'baseline.json') -Destination (Join-Path $store 'baseline.json')
        Copy-Item -LiteralPath (Join-Path $fixtureDir 'previous-2026.11.json') -Destination (Join-Path $snapDir 'a-previous.json')
        Copy-Item -LiteralPath (Join-Path $fixtureDir 'current-warn.json') -Destination (Join-Path $snapDir 'b-warn.json')
        Copy-Item -LiteralPath (Join-Path $fixtureDir 'current-pass.json') -Destination (Join-Path $snapDir 'c-pass.json')

        $trend = Get-WdsImageHealthTrend -StorePath $store
        Assert-Equal 'wds-image-health-trend/1' $trend.schema
        Assert-True ($trend.baseline_present -eq $true) 'Expected baseline present.'
        Assert-Equal 4 $trend.summary.snapshot_count
        Assert-Equal 'baseline' $trend.snapshots[0].status
        Assert-Equal '2026-11-15T10:00:00Z' $trend.snapshots[1].captured_utc
        Assert-Equal 'pass' $trend.snapshots[1].status
        Assert-Equal 'pass' $trend.snapshots[2].status
        Assert-Equal 'warning' $trend.snapshots[3].status
        Assert-Equal 'warning' $trend.summary.latest_status
        Assert-Equal '2026.12-warn' $trend.summary.latest_label
        Assert-Equal 5 $trend.snapshots[3].counts.warn
        Assert-Equal 0 $trend.snapshots[3].collection_errors
        Assert-True ($trend.snapshots[2].top_findings.Count -eq 0) 'Expected no top fail/warn findings for pass snapshot.'

        $trendReportDir = Join-Path $store 'reports'
        $report = New-WdsImageHealthTrendReport -Trend $trend -OutputDirectory $trendReportDir
        Assert-File $report.json_path
        Assert-File $report.markdown_path
        Assert-File $report.html_path
        $trendJson = Read-WdsJsonFile -Path $report.json_path
        Assert-Equal 4 @($trendJson.snapshots).Count
        $trendHtml = Get-Content -LiteralPath $report.html_path -Raw
        Assert-Match $trendHtml '^<!DOCTYPE html>'
        Assert-Match $trendHtml '<svg viewBox="0 0 560 200"'
        Assert-Match $trendHtml '<polyline '
        Assert-Match $trendHtml 'WIM file size'
        Assert-Match $trendHtml ([regex]::Escape('Windows\WinSxS size'))
        Assert-Match $trendHtml '2026.12-warn'
        $trendMd = Get-Content -LiteralPath $report.markdown_path -Raw
        Assert-Match $trendMd '^# WDS Windows Image Health Trend'
        Assert-Match $trendMd '\| 2026-12-10T10:00:00Z \| 2026\.12-warn \| WARNING \|'
    }

    Invoke-TestCase 'Trend: no baseline, corrupt snapshot warning, single snapshot, and missing store' {
        $store = Join-Path $tempRoot 'trend-nobase'
        $snapDir = Join-Path $store 'snapshots'
        New-Item -ItemType Directory -Path $snapDir -Force | Out-Null
        $snap = Read-WdsJsonFile -Path (Join-Path $fixtureDir 'current-pass.json')
        $snap.summary.result = 'warning'
        $snap.summary.overall = 'warning'
        Write-WdsJsonFile -Path (Join-Path $snapDir 'release-pass.json') -InputObject $snap
        Set-Content -LiteralPath (Join-Path $snapDir 'broken.json') -Value '{not valid json' -Encoding UTF8
        $trend = Get-WdsImageHealthTrend -StorePath $store
        Assert-True ($trend.baseline_present -eq $false) 'Expected baseline_present false without baseline.json.'
        Assert-Equal 1 $trend.summary.snapshot_count
        Assert-Equal 'capture_checks' $trend.snapshots[0].basis
        Assert-Equal 'warning' $trend.snapshots[0].status
        Assert-Equal 1 @($trend.summary.load_errors).Count
        $report = New-WdsImageHealthTrendReport -Trend $trend -OutputDirectory (Join-Path $store 'reports')
        $html = Get-Content -LiteralPath $report.html_path -Raw
        Assert-Match $html 'Load warnings'
        Assert-Match $html 'broken\.json'
        Assert-Match $html 'No baseline\.json'
        $md = Get-Content -LiteralPath $report.markdown_path -Raw
        Assert-Match $md 'baseline missing'

        $singleStore = Join-Path $tempRoot 'trend-single'
        New-Item -ItemType Directory -Path $singleStore -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $fixtureDir 'baseline.json') -Destination (Join-Path $singleStore 'baseline.json')
        $single = Get-WdsImageHealthTrend -StorePath $singleStore
        Assert-Equal 1 $single.summary.snapshot_count
        $singleReport = New-WdsImageHealthTrendReport -Trend $single -OutputDirectory (Join-Path $tempRoot 'trend-single-reports')
        Assert-File $singleReport.html_path
        $singleHtml = Get-Content -LiteralPath $singleReport.html_path -Raw
        Assert-Match $singleHtml '<circle '
        Assert-Throws { Get-WdsImageHealthTrend -StorePath (Join-Path $tempRoot 'does-not-exist') } 'Health store not found'
        $emptyStore = Join-Path $tempRoot 'empty-store'
        New-Item -ItemType Directory -Path $emptyStore -Force | Out-Null
        Assert-Throws { Get-WdsImageHealthTrend -StorePath $emptyStore } 'No baseline\.json or snapshots'
    }

    Invoke-TestCase 'Workflow: baseline, release checks, previous selection, archiving, and exit codes (mocked capture)' {
        $store = Join-Path $tempRoot 'workflow-store'
        & $module {
            param($FixtureRoot)
            $script:WdsTestFixtureRoot = $FixtureRoot
            Set-Item -Path function:Get-WdsImageHealthSnapshot -Value {
                param(
                    [string]$WimPath,
                    [int]$ImageIndex = 1,
                    [string]$ImageName = $null,
                    [string]$MountedPath = $null,
                    [string]$Label = $null,
                    [string]$Kind = 'snapshot',
                    [switch]$Deep,
                    [switch]$IncludeInboxDrivers,
                    [switch]$SkipHash,
                    [switch]$SkipFootprintScan,
                    [string]$ScratchPath = $null,
                    [string]$PolicyPath = $null
                )
                $fileName = [System.IO.Path]::GetFileName($WimPath)
                $map = @{
                    'baseline.wim'      = @('baseline.json', 'WIH-20261101T100000Z-base0001', '2026-11-01T10:00:00Z')
                    'baseline2.wim'     = @('baseline.json', 'WIH-20261221T120000Z-base0002', '2026-12-21T12:00:00Z')
                    'release-pass.wim'  = @('current-pass.json', 'WIH-20261201T100000Z-pass0001', '2026-12-01T10:00:00Z')
                    'release-warn.wim'  = @('current-warn.json', 'WIH-20261210T100000Z-warn0001', '2026-12-10T10:00:00Z')
                    'release-fail.wim'  = @('current-fail.json', 'WIH-20261220T100000Z-fail0001', '2026-12-20T10:00:00Z')
                }
                if (-not $map.ContainsKey($fileName)) { throw "Mock capture: unknown WIM '$WimPath'." }
                $entry = $map[$fileName]
                $snapshot = Read-WdsJsonFile -Path (Join-Path $script:WdsTestFixtureRoot $entry[0])
                $snapshot.snapshot_id = $entry[1]
                $snapshot.captured_utc = $entry[2]
                $snapshot.kind = $Kind
                if ($Label) { $snapshot.label = $Label }
                return $snapshot
            }
        } $fixtureDir

        Assert-Throws { Invoke-WdsImageReleaseCheck -WimPath 'release-pass.wim' -StorePath $store } 'No baseline found'

        $baselineResult = Invoke-WdsImageBaseline -WimPath 'baseline.wim' -Label '2026.11-baseline' -StorePath $store
        Assert-Equal 'baseline' $baselineResult.action
        Assert-True ($null -eq $baselineResult.archived_path) 'First baseline should not archive anything.'
        $baselinePath = Join-Path $store 'baseline.json'
        Assert-File $baselinePath
        Assert-Equal $baselinePath $baselineResult.baseline_path
        $storedBaseline = Read-WdsImageHealthSnapshot -Path $baselinePath
        Assert-Equal 'WIH-20261101T100000Z-base0001' $storedBaseline.snapshot_id
        Assert-Equal 'baseline' $storedBaseline.kind

        Assert-Throws { Invoke-WdsImageBaseline -WimPath 'baseline.wim' -StorePath $store } 'already exists'

        $passResult = Invoke-WdsImageReleaseCheck -WimPath 'release-pass.wim' -Label '2026.12' -StorePath $store
        Assert-Equal 'release' $passResult.action
        Assert-Equal 0 $passResult.exit_code
        Assert-False $passResult.fail_on_warning
        Assert-True ($null -eq $passResult.previous_path) 'First release should not have previous snapshot path.'
        Assert-True ($null -eq $passResult.comparison.previous_comparison) 'First release should not have previous comparison.'
        Assert-Equal 'pass' $passResult.comparison.summary.result
        Assert-Equal 0 $passResult.comparison.summary.exit_code
        Assert-True ($passResult.snapshot_path -like '*\snapshots\*' -or $passResult.snapshot_path -like '*/snapshots/*') 'Snapshot should be stored under snapshots.'
        Assert-File $passResult.snapshot_path
        Assert-File $passResult.report.json_path
        Assert-File $passResult.report.markdown_path
        Assert-File $passResult.report.html_path
        Assert-True ((Split-Path -Leaf $passResult.snapshot_path) -like '20261201T100000Z__2026.12__pass0001.json') 'Unexpected snapshot file name.'

        $warnResult = Invoke-WdsImageReleaseCheck -WimPath 'release-warn.wim' -Label '2026.12-warn' -StorePath $store
        Assert-Equal 0 $warnResult.exit_code
        Assert-Equal 'warning' $warnResult.comparison.summary.result
        Assert-True ($null -ne $warnResult.previous_path) 'Second release should have a previous snapshot.'
        Assert-Equal 'WIH-20261201T100000Z-pass0001' (Read-WdsImageHealthSnapshot -Path $warnResult.previous_path).snapshot_id
        Assert-True ($null -ne $warnResult.comparison.previous_comparison) 'Second release should include previous comparison.'
        Assert-Equal 'warning' $warnResult.comparison.previous_comparison.summary.result
        Assert-File $warnResult.report.html_path

        $warnComparison = $warnResult.comparison
        $gateWarnDefault = & $module { param($c) Get-WdsComparisonGateExitCode -Comparison $c } $warnComparison
        $gateWarnStrict = & $module { param($c) Get-WdsComparisonGateExitCode -Comparison $c -FailOnWarning } $warnComparison
        Assert-Equal 0 $gateWarnDefault
        Assert-Equal 2 $gateWarnStrict
        $failComparisonDummy = Compare-WdsImageHealthSnapshot -BaselineSnapshot (Read-WdsImageHealthSnapshot (Join-Path $fixtureDir 'baseline.json')) -CurrentSnapshot (Read-WdsImageHealthSnapshot (Join-Path $fixtureDir 'current-fail.json'))
        $gateFail = & $module { param($c) Get-WdsComparisonGateExitCode -Comparison $c -FailOnWarning } $failComparisonDummy
        Assert-Equal 2 $gateFail

        $failResult = Invoke-WdsImageReleaseCheck -WimPath 'release-fail.wim' -Label '2026.12-fail' -StorePath $store
        Assert-Equal 2 $failResult.exit_code
        Assert-Equal 'fail' $failResult.comparison.summary.result
        Assert-Equal 'WIH-20261210T100000Z-warn0001' (Read-WdsImageHealthSnapshot -Path $failResult.previous_path).snapshot_id
        Assert-Equal 'fail' $failResult.comparison.summary.previous_result
        Assert-Equal 2 $failResult.comparison.summary.exit_code
        Assert-File $failResult.report.markdown_path
        Assert-True ((Get-Content -LiteralPath $failResult.report.markdown_path -Raw) -match '\*\*Result vs baseline: FAIL\*\*') 'Release report should record FAIL result.'

        $oldBaselineBytes = Get-Content -LiteralPath $baselinePath -Raw
        $baseline2 = Invoke-WdsImageBaseline -WimPath 'baseline2.wim' -Label '2026.12-baseline-v2' -StorePath $store -Force
        Assert-True ($null -ne $baseline2.archived_path) 'Forced re-baseline should archive the old baseline.'
        Assert-File $baseline2.archived_path
        Assert-True ($baseline2.archived_path -like '*archive*') 'Archived baseline should be under archive\.'
        Assert-Equal $oldBaselineBytes (Get-Content -LiteralPath $baseline2.archived_path -Raw)
        $newBaseline = Read-WdsImageHealthSnapshot -Path $baselinePath
        Assert-Equal 'WIH-20261221T120000Z-base0002' $newBaseline.snapshot_id
        Assert-Equal '2026.12-baseline-v2' $newBaseline.label
        Assert-True ((Get-Content -LiteralPath $baseline2.archived_path -Raw) -match 'base0001') 'Archived baseline should keep old snapshot id.'

        $trend = Get-WdsImageHealthTrend -StorePath $store
        Assert-Equal 4 $trend.summary.snapshot_count
        Assert-Equal 'WIH-20261221T120000Z-base0002' $trend.baseline.snapshot_id
        Assert-Equal 'baseline' $trend.summary.latest_status
        Assert-Equal 'baseline' $trend.snapshots[-1].status
    }

    Invoke-TestCase 'Workflow: online baseline and release checks inspect live VM (mocked capture)' {
        $onlineStore = Join-Path $tempRoot 'online-workflow-store'
        & $module {
            param($FixtureRoot)
            $script:WdsTestFixtureRoot = $FixtureRoot
            $script:WdsOnlineCaptureCount = 0
            Set-Item -Path function:Get-WdsImageHealthSnapshot -Value {
                param(
                    [string]$WimPath,
                    [int]$ImageIndex = 1,
                    [string]$ImageName = $null,
                    [string]$MountedPath = $null,
                    [switch]$Online,
                    [string]$Label = $null,
                    [string]$Kind = 'snapshot',
                    [switch]$Deep,
                    [switch]$IncludeInboxDrivers,
                    [switch]$SkipHash,
                    [switch]$SkipFootprintScan,
                    [string]$ScratchPath = $null,
                    [string]$PolicyPath = $null
                )
                if (-not $Online) { throw 'Expected online capture for this test.' }
                $map = @{
                    'online-baseline' = @('baseline.json', 'WIH-20261222T090000Z-onl00001', '2026-12-22T09:00:00Z')
                    'online-release'  = @('current-pass.json', 'WIH-20261222T100000Z-onl00002', '2026-12-22T10:00:00Z')
                }
                if (-not $Label -or -not $map.ContainsKey($Label)) { throw "Unexpected online capture label '$Label'." }
                $entry = $map[$Label]
                $snapshot = Read-WdsJsonFile -Path (Join-Path $script:WdsTestFixtureRoot $entry[0])
                $snapshot.snapshot_id = $entry[1]
                $snapshot.captured_utc = $entry[2]
                $snapshot.kind = $Kind
                $snapshot.label = $Label
                $snapshot.source.mounted_from = 'online'
                Add-Member -InputObject $snapshot.source -NotePropertyName online -NotePropertyValue $true -Force
                Add-Member -InputObject $snapshot.source -NotePropertyName computer_name -NotePropertyValue 'TEST-VM01' -Force
                Add-Member -InputObject $snapshot.source -NotePropertyName system_drive -NotePropertyValue 'C:' -Force
                $snapshot.source.mounted_path = 'C:\'
                $snapshot.source.mount_read_only = $null
                $snapshot.source.mount_seconds = $null
                $snapshot.source.image_name = 'Live online system'
                $snapshot.source.image_description = 'Online inspection of TEST-VM01'
                $snapshot.source.architecture = 'x64'
                $snapshot.source.wim_path = $null
                $snapshot.source.wim_file_name = $null
                $snapshot.source.image_index = $null
                $snapshot.source.wim_size_bytes = $null
                $snapshot.source.wim_last_write_utc = $null
                $snapshot.source.wim_sha256 = $null
                $snapshot.source.image_size_bytes = $null
                $snapshot.source.languages = @()
                $snapshot.source.default_language = $null
                $snapshot.windows.image_state = 'IMAGE_STATE_COMPLETE'
                $script:WdsOnlineCaptureCount++
                return $snapshot
            }
        } $fixtureDir

        $baselineResult = Invoke-WdsImageBaseline -Online -Label 'online-baseline' -StorePath $onlineStore
        Assert-Equal 'baseline' $baselineResult.action
        Assert-Equal 'online' $baselineResult.snapshot.source.mounted_from
        Assert-Equal 'TEST-VM01' $baselineResult.snapshot.source.computer_name
        Assert-True ($baselineResult.snapshot.source.online -eq $true) 'Expected online flag in snapshot source.'
        Assert-Equal 'C:' $baselineResult.snapshot.source.system_drive
        Assert-Equal 1 (& $module { $script:WdsOnlineCaptureCount })
        Assert-File $baselineResult.baseline_path

        $releaseResult = Invoke-WdsImageReleaseCheck -Online -Label 'online-release' -StorePath $onlineStore
        Assert-Equal 'release' $releaseResult.action
        Assert-Equal 0 $releaseResult.exit_code
        Assert-Equal 'pass' $releaseResult.comparison.summary.result
        Assert-Equal 'online' $releaseResult.snapshot.source.mounted_from
        Assert-Equal 'TEST-VM01' $releaseResult.snapshot.source.computer_name
        Assert-Equal 2 (& $module { $script:WdsOnlineCaptureCount })
        Assert-File $releaseResult.report.markdown_path
        $releaseMd = Get-Content -LiteralPath $releaseResult.report.markdown_path -Raw
        Assert-Match $releaseMd '\| Capture mode \| online \| online \|' 'Expected online capture mode in comparison report.'
        Assert-Match $releaseMd '\| Computer \| TEST-VM01 \| TEST-VM01 \|' 'Expected computer name in comparison report.'
    }

    Invoke-TestCase 'Workflow: critical baseline is refused unless explicitly allowed (mocked capture)' {
        $criticalStore = Join-Path $tempRoot 'critical-baseline-store'
        & $module {
            param($FixtureRoot)
            $script:WdsTestFixtureRoot = $FixtureRoot
            Set-Item -Path function:Get-WdsImageHealthSnapshot -Value {
                param(
                    [string]$WimPath,
                    [int]$ImageIndex = 1,
                    [string]$ImageName = $null,
                    [string]$MountedPath = $null,
                    [switch]$Online,
                    [string]$Label = $null,
                    [string]$Kind = 'snapshot',
                    [switch]$Deep,
                    [switch]$IncludeInboxDrivers,
                    [switch]$SkipHash,
                    [switch]$SkipFootprintScan,
                    [string]$ScratchPath = $null,
                    [string]$PolicyPath = $null
                )
                $snapshot = Read-WdsJsonFile -Path (Join-Path $script:WdsTestFixtureRoot 'baseline.json')
                $snapshot.snapshot_id = 'WIH-20261223T120000Z-crit0001'
                $snapshot.captured_utc = '2026-12-23T12:00:00Z'
                $snapshot.kind = $Kind
                if ($Label) { $snapshot.label = $Label }
                $snapshot.summary.overall = 'critical'
                $snapshot.summary.result = 'fail'
                $snapshot.summary.counts.fail = 1
                return $snapshot
            }
        } $fixtureDir

        $refused = Invoke-WdsImageBaseline -WimPath 'critical.wim' -Label 'critical-baseline' -StorePath $criticalStore
        Assert-False $refused.saved
        Assert-Equal 2 $refused.exit_code
        Assert-Equal 'critical' $refused.refused_reason
        Assert-True ($null -eq $refused.baseline_path) 'Refused baseline should not report a baseline path.'
        Assert-False (Test-Path -LiteralPath (Join-Path $criticalStore 'baseline.json')) 'Critical baseline must not be installed without the opt-in.'

        $allowed = Invoke-WdsImageBaseline -WimPath 'critical.wim' -Label 'critical-baseline' -StorePath $criticalStore -AllowUnhealthyBaseline
        Assert-True $allowed.saved
        Assert-Equal 0 $allowed.exit_code
        Assert-File $allowed.baseline_path
        $installedBytes = Get-Content -LiteralPath $allowed.baseline_path -Raw

        $refusedForce = Invoke-WdsImageBaseline -WimPath 'critical.wim' -Label 'critical-v2' -StorePath $criticalStore -Force
        Assert-False $refusedForce.saved
        Assert-Equal 2 $refusedForce.exit_code
        Assert-Equal $installedBytes (Get-Content -LiteralPath $allowed.baseline_path -Raw)
        Assert-False (Test-Path -LiteralPath (Join-Path $criticalStore 'archive')) 'Refused re-baseline must not archive the existing baseline.'

        $allowedForce = Invoke-WdsImageBaseline -WimPath 'critical.wim' -Label 'critical-v2' -StorePath $criticalStore -Force -AllowUnhealthyBaseline
        Assert-True $allowedForce.saved
        Assert-True ($null -ne $allowedForce.archived_path) 'Allowed forced re-baseline should archive the old baseline.'
        Assert-File $allowedForce.archived_path
    }

    Invoke-TestCase 'Capture readiness: caches, component-store analysis, profiles and WSUS identity' {
        $analysisText = @'
Deployment Image Servicing and Management tool
Version: 10.0.26100.1

Component Store (WinSxS) information:

Windows Explorer Reported Size of Component Store : 14.20 GB
Actual Size of Component Store : 13.10 GB
    Shared with Windows : 7.00 GB
    Backups and Disabled Features : 5.60 GB
    Cache and Temporary Data : 0.50 GB
Date of Last Cleanup : 2026-12-01 09:30:00
Number of Reclaimable Packages : 7
Component Store Cleanup Recommended : Yes

The operation completed successfully.
'@
        $analysis = & $module { param($t) ConvertFrom-WdsComponentStoreAnalysis -Text $t } $analysisText
        Assert-Equal 7 $analysis.reclaimable_packages
        Assert-True ($analysis.cleanup_recommended -eq $true) 'Expected cleanup recommended to parse as true.'
        Assert-True ($analysis.cache_temporary_bytes -gt 500MB -and $analysis.cache_temporary_bytes -lt 600MB) 'Expected cache/temporary bytes near 0.50 GB.'
        Assert-True ($analysis.actual_size_bytes -gt 13GB) 'Expected actual component store size over 13 GB.'
        Assert-Match $analysis.date_last_cleanup '2026-12-01'

        $profileRoot = Join-Path $tempRoot 'profile-root'
        foreach ($name in @('Administrator', 'builder', 'Public', 'Default')) {
            New-Item -ItemType Directory -Path (Join-Path (Join-Path $profileRoot 'Users') $name) -Force | Out-Null
        }
        $profiles = & $module { param($p) Get-WdsUserProfileSummary -MountedPath $p } $profileRoot
        Assert-Equal 2 $profiles.count

        $policy = Get-WdsImageHealthPolicy
        $bloated = Read-WdsJsonFile -Path (Join-Path $fixtureDir 'baseline.json')
        $downloadStats = [pscustomobject]@{ present = $true; bytes = 2147483648; files = 10; directories = 2; errors = 0 }
        Add-Member -InputObject $bloated.footprint.directories -NotePropertyName 'Windows\SoftwareDistribution\Download' -NotePropertyValue $downloadStats -Force
        $oldStats = [pscustomobject]@{ present = $true; bytes = 5368709120; files = 100; directories = 20; errors = 0 }
        Add-Member -InputObject $bloated.footprint.directories -NotePropertyName 'Windows.old' -NotePropertyValue $oldStats -Force
        Add-Member -InputObject $bloated.footprint -NotePropertyName 'user_profiles' -NotePropertyValue ([pscustomobject]@{ count = 5 }) -Force
        Add-Member -InputObject $bloated.readiness -NotePropertyName 'clone_identity' -NotePropertyValue ([pscustomobject]@{ wsus_client_id_present = $true; wsus_policy_configured = $true }) -Force
        Add-Member -InputObject $bloated.component_store -NotePropertyName 'analysis' -NotePropertyValue ([pscustomobject]@{
            cleanup_recommended = $true; reclaimable_packages = 7; cache_temporary_bytes = 536870912
            backups_disabled_features_bytes = 6012954214; date_last_cleanup = '2026-12-01'
        }) -Force

        $checks = @(& $module { param($s, $p) Get-WdsSnapshotChecks -Snapshot $s -Policy $p } $bloated $policy)
        foreach ($id in @('footprint.cache_directory', 'component_store.cleanup_recommended', 'footprint.user_profiles', 'readiness.wsus_client_id')) {
            Assert-True (@($checks | Where-Object { $_.id -eq $id -and $_.severity -eq 'warn' }).Count -ge 1) "Expected readiness warning check '$id'."
        }
        Assert-Equal 2 @($checks | Where-Object { $_.id -eq 'footprint.cache_directory' -and $_.severity -eq 'warn' }).Count

        $baseline = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'baseline.json')
        $pair = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $bloated
        Assert-Equal 'warning' $pair.summary.result
        Assert-Equal 0 $pair.summary.counts.fail
        foreach ($id in @('footprint.cache_directory', 'component_store.cleanup_recommended', 'footprint.user_profiles', 'readiness.wsus_client_id')) {
            Assert-True (@($pair.findings | Where-Object { $_.id -eq $id -and $_.severity -eq 'warn' }).Count -ge 1) "Expected readiness warning finding '$id' to gate the release check."
        }
        Assert-Equal 5368709120 $pair.changes.footprint.directories['Windows.old'].current_bytes
    }

    Invoke-TestCase 'Helpers: UTC normalization, formatting, list handling, file hashing' {
        $dtUtc = [datetime]::SpecifyKind([datetime]'2026-12-10T10:00:00', [System.DateTimeKind]::Utc)
        Assert-Equal '2026-12-10T10:00:00Z' (ConvertTo-WdsUtcText $dtUtc)
        Assert-Equal '2026-12-10T10:00:00Z' (ConvertTo-WdsUtcText '2026-12-10T10:00:00Z')
        Assert-Equal 'fallback' (ConvertTo-WdsUtcText $null 'fallback')
        $snap = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'baseline.json')
        Assert-Equal '2026-11-01T10:00:00Z' (Get-WdsSnapshotReference $snap).captured_utc
        Assert-Equal '20261101T100000Z__2026.11-baseline__base0001' (Get-WdsSnapshotFileStem $snap)
        Assert-Equal '4.66 GB' (Format-WdsBytes -Bytes 5000000000)
        Assert-Equal '+238.42 MB' (Format-WdsDelta -MetricKey 'wim_size_bytes' -Delta 250000000)
        Assert-Equal '+5%' (Format-WdsPercent 5)
        Assert-Equal 0 @(Get-WdsList $null).Count
        Assert-Equal 1 @(Get-WdsList 'one').Count
        Assert-Equal 3 @(Get-WdsList @(1, 2, 3)).Count

        $hashFile = Join-Path $tempRoot 'hash-me.txt'
        Set-Content -LiteralPath $hashFile -Value 'wds-image-health' -Encoding UTF8
        $expectedHash = (Get-FileHash -LiteralPath $hashFile -Algorithm SHA256).Hash.ToLowerInvariant()
        $actualHash = & $module { param($p) Get-WdsFileSha256 -Path $p } $hashFile
        Assert-Equal $expectedHash $actualHash
        Assert-Equal 'Automatic' (& $module { param($s) Get-WdsOfflineServiceStartMode -Start $s } 2)
        Assert-Equal 'Disabled' (& $module { param($s) Get-WdsOfflineServiceStartMode -Start $s } 4)
        Assert-Equal 'Unknown(9)' (& $module { param($s) Get-WdsOfflineServiceStartMode -Start $s } 9)
        Assert-Equal 'x64' (& $module { param($a) ConvertTo-WdsOnlineArchitecture -Architecture $a } 'AMD64')
        Assert-Equal 'x64' (& $module { param($a) ConvertTo-WdsOnlineArchitecture -Architecture $a } 'x64')
        Assert-Equal 'arm64' (& $module { param($a) ConvertTo-WdsOnlineArchitecture -Architecture $a } 'ARM64')
        Assert-Equal 'x86' (& $module { param($a) ConvertTo-WdsOnlineArchitecture -Architecture $a } 'x86')
        Assert-Equal 'arm64' (& $module { param($a) ConvertTo-WdsOnlineArchitecture -Architecture $a } 'arm64')
        Assert-True ($null -eq (& $module { param($a) ConvertTo-WdsOnlineArchitecture -Architecture $a } '')) 'Expected empty architecture to stay null.'
    }

    Invoke-TestCase 'Capture helpers: footprint tree stats, version directory, metadata, checks' {
        $treeRoot = Join-Path $tempRoot 'tree-root'
        New-Item -ItemType Directory -Path (Join-Path $treeRoot 'sub') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $treeRoot 'a.bin'), ('x' * 100))
        [System.IO.File]::WriteAllText((Join-Path $treeRoot 'sub\b.bin'), ('y' * 50))
        $stats = & $module { param($p) Get-WdsTreeStats -Root $p } $treeRoot
        Assert-True ($stats.present -eq $true) 'Expected present tree.'
        Assert-Equal 150 $stats.bytes
        Assert-Equal 2 $stats.files
        Assert-Equal 1 $stats.directories
        $missingStats = & $module { param($p) Get-WdsTreeStats -Root $p } (Join-Path $tempRoot 'missing-tree')
        Assert-True ($missingStats.present -eq $false) 'Expected missing tree present=false.'
        Assert-Equal 0 $missingStats.bytes

        $versionRoot = Join-Path $tempRoot 'versions'
        New-Item -ItemType Directory -Path (Join-Path $versionRoot '1.2.3'), (Join-Path $versionRoot '1.10.0'), (Join-Path $versionRoot '9.0.0') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $versionRoot '1.2.3\app.exe') -Value 'a'
        Set-Content -LiteralPath (Join-Path $versionRoot '1.10.0\app.exe') -Value 'b'
        $highest = & $module { param($root) Get-WdsHighestVersionDirectory -Root $root -ChildFile 'app.exe' } $versionRoot
        Assert-Match $highest '1\.10\.0' 'Expected semantic highest version directory containing the child file.'

        # Build files using the same path strings the capture helpers use, so the tests work on Linux and Windows.
        $mountRoot = Join-Path $tempRoot 'mount-root'
        New-Item -ItemType Directory -Path $mountRoot -Force | Out-Null
        function New-TestFileUnderRoot {
            param([string]$Root, [string]$RelativePath, [string]$Content)
            $full = Join-Path $Root $RelativePath
            $parent = Split-Path -Parent $full
            if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            [System.IO.File]::WriteAllText($full, $Content)
            return $full
        }

        $unattendXml = @'
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup">
      <ComputerName>WDS-CLIENT01</ComputerName>
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>cmd /c echo a</Path></RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add"><Order>2</Order><Path>cmd /c echo b</Path></RunSynchronousCommand>
      </RunSynchronous>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-Shell-Setup">
      <AutoLogon><Username>Administrator</Username></AutoLogon>
      <UserAccounts><AdministratorPassword><Value>secret</Value></AdministratorPassword></UserAccounts>
      <ProductKey><Key>AAAAA-BBBBB-CCCCC-DDDDD-EEEEE</Key></ProductKey>
    </component>
  </settings>
</unattend>
'@
        $unattendPath = New-TestFileUnderRoot -Root $mountRoot -RelativePath 'Windows\Panther\unattend.xml' -Content $unattendXml
        $unattend = & $module { param($p) Get-WdsUnattendMetadata -MountedPath $p } $mountRoot
        Assert-True ($unattend.present -eq $true) 'Expected unattend present.'
        Assert-True ($unattend.valid_xml -eq $true) 'Expected unattend valid XML.'
        Assert-Equal 'Windows\Panther\unattend.xml' $unattend.relative_path
        Assert-True ($unattend.bytes -gt 0) 'Expected unattend byte count.'
        Assert-Equal (Get-FileHash -LiteralPath $unattendPath -Algorithm SHA256).Hash.ToLowerInvariant() $unattend.sha256
        Assert-Equal 2 $unattend.run_synchronous_commands
        Assert-True ($unattend.passes -contains 'specialize' -and $unattend.passes -contains 'oobeSystem') 'Expected passes to include specialize and oobeSystem.'
        Assert-True ($unattend.autologon_configured -eq $true) 'Expected AutoLogon detected.'
        Assert-True ($unattend.product_key_configured -eq $true) 'Expected ProductKey detected.'
        Assert-True ($unattend.computer_name_configured -eq $true) 'Expected ComputerName detected.'
        $unattendJson = $unattend | ConvertTo-Json -Depth 8
        Assert-False ($unattendJson -match 'secret|AAAAA-BBBBB|WDS-CLIENT01|cmd /c echo') 'Unattend metadata must not contain answer-file values.'

        $invalidRoot = Join-Path $tempRoot 'mount-invalid'
        New-Item -ItemType Directory -Path $invalidRoot -Force | Out-Null
        New-TestFileUnderRoot -Root $invalidRoot -RelativePath 'Windows\Panther\unattend.xml' -Content '<unattend><broken' | Out-Null
        $invalid = & $module { param($p) Get-WdsUnattendMetadata -MountedPath $p } $invalidRoot
        Assert-True ($invalid.present -eq $true) 'Expected invalid unattend to be present.'
        Assert-True ($invalid.valid_xml -eq $false) 'Expected invalid XML to be detected.'
        Assert-False ([string]::IsNullOrWhiteSpace([string]$invalid.error)) 'Expected XML error detail.'

        $missingRoot = Join-Path $tempRoot 'mount-nothing'
        New-Item -ItemType Directory -Path $missingRoot -Force | Out-Null
        $missing = & $module { param($p) Get-WdsUnattendMetadata -MountedPath $p } $missingRoot
        Assert-True ($missing.present -eq $false) 'Expected missing unattend present=false.'
        $missingSetup = & $module { param($p) Get-WdsSetupCompleteMetadata -MountedPath $p } $missingRoot
        Assert-True ($missingSetup.present -eq $false) 'Expected missing SetupComplete present=false.'
        New-TestFileUnderRoot -Root $missingRoot -RelativePath 'Windows\Setup\Scripts\SetupComplete.cmd' -Content 'echo setup complete' | Out-Null
        $setup = & $module { param($p) Get-WdsSetupCompleteMetadata -MountedPath $p } $missingRoot
        Assert-True ($setup.present -eq $true) 'Expected SetupComplete present=true.'
        Assert-False ([string]::IsNullOrWhiteSpace([string]$setup.sha256)) 'Expected SetupComplete hash.'

        $policy = Get-WdsImageHealthPolicy
        $baseline = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'baseline.json')
        $checks = @(& $module { param($s, $p) Get-WdsSnapshotChecks -Snapshot $s -Policy $p } $baseline $policy)
        Assert-True ($checks.Count -ge 8) 'Expected snapshot checks to be produced.'
        Assert-True (@($checks | Where-Object { $_.severity -in @('fail', 'warn') }).Count -eq 0) 'Baseline fixture checks should be clean.'
        Assert-True (@($checks | Where-Object { $_.id -eq 'readiness.unattend' -and $_.severity -eq 'pass' }).Count -eq 1) 'Expected unattend check pass.'
        $onlineBaseline = Read-WdsJsonFile -Path (Join-Path $fixtureDir 'baseline.json')
        $onlineBaseline.source.mounted_from = 'online'
        Add-Member -InputObject $onlineBaseline.source -NotePropertyName online -NotePropertyValue $true -Force
        Add-Member -InputObject $onlineBaseline.source -NotePropertyName computer_name -NotePropertyValue 'TEST-VM01' -Force
        $onlineBaseline.windows.image_state = 'IMAGE_STATE_COMPLETE'
        $onlineChecks = @(& $module { param($s, $p) Get-WdsSnapshotChecks -Snapshot $s -Policy $p } $onlineBaseline $policy)
        Assert-True (@($onlineChecks | Where-Object { $_.id -eq 'readiness.sysprep' -and $_.severity -eq 'pass' }).Count -eq 1) 'Expected online IMAGE_STATE_COMPLETE to pass online readiness check.'
        $failSnapshot = Read-WdsImageHealthSnapshot -Path (Join-Path $fixtureDir 'current-fail.json')
        $failChecks = @(& $module { param($s, $p) Get-WdsSnapshotChecks -Snapshot $s -Policy $p } $failSnapshot $policy)
        Assert-True (@($failChecks | Where-Object { $_.severity -eq 'fail' }).Count -ge 1) 'Expected fail checks for current-fail fixture.'
        Assert-True (@($failChecks | Where-Object { $_.id -eq 'readiness.unattend' -and $_.severity -eq 'warn' }).Count -eq 1) 'Expected invalid unattend warning.'
        Assert-True (@($failChecks | Where-Object { $_.id -eq 'services.protected' -and $_.severity -eq 'warn' }).Count -eq 1) 'Expected protected service warning.'

        $components = & $module { param($p) Get-WdsKeyComponents -MountedPath $p -RegistryComponents ([ordered]@{ dotnet_framework_release = '533320'; dotnet_framework_version = '4.8.9181.0' }) } $missingRoot
        foreach ($key in @('windows_kernel', 'windows_powershell', 'dotnet_framework_release', 'dotnet_framework_version', 'dotnet_runtimes', 'edge', 'webview2', 'windows_defender_engine')) {
            Assert-True ($components.Contains($key)) "Expected key component '$key' in result."
        }
        Assert-Equal '533320' $components.dotnet_framework_release
        Assert-Equal '4.8.9181.0' $components.dotnet_framework_version
    }
} finally {
    & $module { Remove-Variable -Name WdsTestFixtureRoot -Scope Script -ErrorAction SilentlyContinue }
    if (-not $KeepTestOutput -and (Test-Path -LiteralPath $tempRoot)) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    } elseif ($KeepTestOutput) {
        Write-Host ("Test output kept at: {0}" -f $tempRoot)
    }
}

Write-Host ''
Write-Host ("Tests passed: {0}; failed: {1}" -f $script:Passed, $script:Failed)
if ($script:Failed -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host ("  - " + $failure) -ForegroundColor Red }
    exit 1
}
exit 0
