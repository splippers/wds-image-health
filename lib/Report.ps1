# Markdown and HTML report writers. Reports are self-contained and require no external assets.

function ConvertTo-WdsMarkdownCell {
    param([AllowNull()]$Text)
    if ($null -eq $Text) { return '' }
    $s = [string]$Text
    $s = $s -replace "`r?`n", ' '
    $s = $s -replace '\|', '\|'
    return $s
}

function ConvertTo-WdsHtml {
    param([AllowNull()]$Text)
    if ($null -eq $Text) { return '' }
    return [System.Net.WebUtility]::HtmlEncode([string]$Text)
}

function Format-WdsSeverityLabel {
    param([AllowNull()][string]$Severity)
    switch ($Severity) {
        'fail' { return 'FAIL' }
        'warn' { return 'WARN' }
        'info' { return 'INFO' }
        'pass' { return 'PASS' }
        default { return ([string]$Severity).ToUpperInvariant() }
    }
}

function Get-WdsBadgeClass {
    param([AllowNull()][string]$Severity)
    switch ($Severity) {
        'fail' { return 'fail' }
        'warn' { return 'warn' }
        'warning' { return 'warn' }
        'pass' { return 'pass' }
        default { return 'info' }
    }
}

function Format-WdsSnapshotSummaryLine {
    param([AllowNull()]$Ref)
    if ($null -eq $Ref) { return 'not present' }
    $parts = @()
    foreach ($value in @(
            (Get-WdsField $Ref 'product_name'),
            (Get-WdsField $Ref 'display_version'),
            (Get-WdsField $Ref 'full_build'),
            (Get-WdsField $Ref 'architecture'))) {
        if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) { $parts += [string]$value }
    }
    if ($parts.Count -eq 0) { return 'unknown' }
    return ($parts -join ' ')
}

function Format-WdsSnapshotLabel {
    param([AllowNull()]$Ref)
    if ($null -eq $Ref) { return 'not present' }
    $label = [string](Get-WdsField $Ref 'label' '')
    $captured = ConvertTo-WdsUtcText (Get-WdsField $Ref 'captured_utc') ''
    $id = [string](Get-WdsField $Ref 'snapshot_id' '')
    if (-not $label) { $label = $id }
    if ($captured) { return "$label ($captured)" }
    return $label
}

function Format-WdsUpdateChangeList {
    param([AllowNull()]$ChangeSection, [ValidateSet('added', 'removed')][string]$Direction)
    $kbs = @(Get-WdsList (Get-WdsField $ChangeSection ("$Direction" + '_kbs')))
    if ($kbs.Count -gt 0) { return (Format-WdsPreviewList -Items $kbs -Max 20) }
    $names = @(Get-WdsList (Get-WdsField $ChangeSection $Direction))
    return (Format-WdsPreviewList -Items $names -Max 20)
}

function Get-WdsDirectoryChangeRows {
    param([AllowNull()]$FootprintChange)
    $rows = @()
    $dirs = Get-WdsField $FootprintChange 'directories'
    if ($null -eq $dirs) { return $rows }
    $names = @()
    if ($dirs -is [System.Collections.IDictionary]) { $names = @($dirs.Keys | ForEach-Object { [string]$_ }) }
    else { $names = @($dirs.PSObject.Properties | ForEach-Object { $_.Name }) }
    foreach ($name in @($names | Sort-Object)) {
        $entry = Get-WdsField $dirs $name
        $rows += [ordered]@{
            name   = $name
            before = Get-WdsField $entry 'reference_bytes'
            after  = Get-WdsField $entry 'current_bytes'
            delta  = Get-WdsField $entry 'delta_bytes'
            percent = Get-WdsField $entry 'percent'
        }
    }
    return $rows
}

function Get-WdsComparisonFileBase {
    param([Parameter(Mandatory = $true)]$Comparison)
    $cur = Get-WdsField $Comparison 'current'
    $base = Get-WdsField $Comparison 'baseline'
    $captured = ConvertTo-WdsUtcText (Get-WdsField $cur 'captured_utc') ''
    $stamp = 'unknown-date'
    try {
        $stamp = [datetime]::Parse($captured, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime().ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    } catch { }
    $curLabel = [string](Get-WdsField $cur 'label' '')
    if (-not $curLabel) { $curLabel = [string](Get-WdsField $cur 'snapshot_id' 'current') }
    $baseLabel = [string](Get-WdsField $base 'label' '')
    if (-not $baseLabel) { $baseLabel = [string](Get-WdsField $base 'snapshot_id' 'baseline') }
    return ('compare_{0}_{1}__vs__{2}' -f $stamp, (ConvertTo-WdsSafeName -Text $curLabel -Fallback 'current'), (ConvertTo-WdsSafeName -Text $baseLabel -Fallback 'baseline'))
}

function ConvertTo-WdsComparisonMarkdown {
    param([Parameter(Mandatory = $true)]$Comparison)
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $summary = Get-WdsField $Comparison 'summary'
    $result = [string](Get-WdsField $summary 'result' 'unknown')
    $counts = Get-WdsField $summary 'counts'
    $cur = Get-WdsField $Comparison 'current'
    $base = Get-WdsField $Comparison 'baseline'
    $prev = Get-WdsField $Comparison 'previous'
    $prevComp = Get-WdsField $Comparison 'previous_comparison'
    $hasPrev = ($null -ne $prevComp)

    $lines.Add('# WDS Windows Image Health Comparison')
    $lines.Add('')
    $lines.Add(('**Result vs baseline: {0}** - {1} failure(s), {2} warning(s), {3} informational change(s).' -f (Format-WdsSeverityLabel $result), (Get-WdsField $counts 'fail' 0), (Get-WdsField $counts 'warn' 0), (Get-WdsField $counts 'info' 0)))
    if ($hasPrev) {
        $lines.Add('')
        $pc = Get-WdsField $prevComp 'summary.counts'
        $lines.Add(('Previous release comparison: **{0}** - {1} failure(s), {2} warning(s) since the previous snapshot.' -f (Format-WdsSeverityLabel ([string](Get-WdsField $prevComp 'summary.result' 'unknown'))), (Get-WdsField $pc 'fail' 0), (Get-WdsField $pc 'warn' 0)))
    }
    $lines.Add('')
    $lines.Add(('Generated {0} (UTC) by {1} {2}. Baseline: {3}. Current: {4}.' -f (Get-WdsField $Comparison 'generated_utc'), (Get-WdsField $Comparison 'tool.name'), (Get-WdsField $Comparison 'tool.version'), (Format-WdsSnapshotLabel $base), (Format-WdsSnapshotLabel $cur)))
    $lines.Add('')
    $lines.Add('## Snapshots')
    $lines.Add('')
    if ($hasPrev) {
        $lines.Add('| Field | Baseline | Previous | Current |')
        $lines.Add('| --- | --- | --- | --- |')
    } else {
        $lines.Add('| Field | Baseline | Current |')
        $lines.Add('| --- | --- | --- |')
    }
    $refRows = @(
        @('Label', 'label'),
        @('Captured (UTC)', 'captured_utc'),
        @('Snapshot ID', 'snapshot_id'),
        @('Kind', 'kind'),
        @('Capture mode', 'mounted_from'),
        @('Computer', 'computer_name'),
        @('WIM', 'wim_file_name'),
        @('Image index', 'image_index'),
        @('Image name', 'image_name'),
        @('Windows', 'product_name'),
        @('Edition ID', 'edition_id'),
        @('Display version', 'display_version'),
        @('Build', 'full_build'),
        @('Architecture', 'architecture'),
        @('ImageState', 'image_state'),
        @('WIM SHA256', 'wim_sha256')
    )
    foreach ($row in $refRows) {
        $baseVal = if ($row[1] -eq 'captured_utc') { ConvertTo-WdsUtcText (Get-WdsField $base $row[1] '') '' } else { [string](Get-WdsField $base $row[1] '') }
        if ($row[1] -eq 'wim_sha256' -and $baseVal.Length -gt 16) { $baseVal = $baseVal.Substring(0, 16) + '...' }
        $curVal = if ($row[1] -eq 'captured_utc') { ConvertTo-WdsUtcText (Get-WdsField $cur $row[1] '') '' } else { [string](Get-WdsField $cur $row[1] '') }
        if ($row[1] -eq 'wim_sha256' -and $curVal.Length -gt 16) { $curVal = $curVal.Substring(0, 16) + '...' }
        if ($hasPrev) {
            $prevVal = if ($row[1] -eq 'captured_utc') { ConvertTo-WdsUtcText (Get-WdsField $prev $row[1] '') '' } else { [string](Get-WdsField $prev $row[1] '') }
            if ($row[1] -eq 'wim_sha256' -and $prevVal.Length -gt 16) { $prevVal = $prevVal.Substring(0, 16) + '...' }
            $lines.Add(('| {0} | {1} | {2} | {3} |' -f $row[0], (ConvertTo-WdsMarkdownCell $baseVal), (ConvertTo-WdsMarkdownCell $prevVal), (ConvertTo-WdsMarkdownCell $curVal)))
        } else {
            $lines.Add(('| {0} | {1} | {2} |' -f $row[0], (ConvertTo-WdsMarkdownCell $baseVal), (ConvertTo-WdsMarkdownCell $curVal)))
        }
    }
    $lines.Add('')

    $lines.Add('## Key metrics')
    $lines.Add('')
    $defs = Get-WdsMetricDefinitions
    $metrics = Get-WdsField $Comparison 'metrics'
    $prevMetrics = if ($hasPrev) { Get-WdsField $prevComp 'metrics' } else { $null }
    if ($hasPrev) {
        $lines.Add('| Metric | Baseline | Previous | Current | Delta vs baseline | Delta % vs baseline | Delta vs previous |')
        $lines.Add('| --- | --- | --- | --- | --- | --- | --- |')
    } else {
        $lines.Add('| Metric | Baseline | Current | Delta vs baseline | Delta % vs baseline |')
        $lines.Add('| --- | --- | --- | --- | --- |')
    }
    if ($null -ne $metrics) {
        $metricKeys = @()
        if ($metrics -is [System.Collections.IDictionary]) { $metricKeys = @($metrics.Keys | ForEach-Object { [string]$_ }) }
        else { $metricKeys = @($metrics.PSObject.Properties | ForEach-Object { $_.Name }) }
        foreach ($key in $metricKeys) {
            $m = Get-WdsField $metrics $key
            $def = $defs[$key]
            $label = if ($def) { $def.label } else { $key }
            $baseText = Format-WdsMetricValue -MetricKey $key -Value (Get-WdsField $m 'reference')
            $curText = Format-WdsMetricValue -MetricKey $key -Value (Get-WdsField $m 'current')
            $deltaText = Format-WdsDelta -MetricKey $key -Delta (Get-WdsField $m 'delta')
            $pctText = Format-WdsPercent (Get-WdsField $m 'percent')
            if ($hasPrev) {
                $pm = Get-WdsField $prevMetrics $key
                $prevText = Format-WdsMetricValue -MetricKey $key -Value (Get-WdsField $pm 'reference')
                $prevDelta = Format-WdsDelta -MetricKey $key -Delta (Get-WdsField $pm 'delta')
                $lines.Add(('| {0} | {1} | {2} | {3} | {4} | {5} | {6} |' -f (ConvertTo-WdsMarkdownCell $label), $baseText, $prevText, $curText, $deltaText, $pctText, $prevDelta))
            } else {
                $lines.Add(('| {0} | {1} | {2} | {3} | {4} |' -f (ConvertTo-WdsMarkdownCell $label), $baseText, $curText, $deltaText, $pctText))
            }
        }
    }
    $lines.Add('')

    $lines.Add('## Findings vs baseline')
    $lines.Add('')
    $findings = @(Get-WdsList (Get-WdsField $Comparison 'findings'))
    if ($findings.Count -eq 0) {
        $lines.Add('No baseline regressions, warnings, or informational changes were found.')
    } else {
        $lines.Add('| Severity | Category | Finding | Detail |')
        $lines.Add('| --- | --- | --- | --- |')
        foreach ($finding in $findings) {
            $lines.Add(('| {0} | {1} | {2} | {3} |' -f (Format-WdsSeverityLabel ([string](Get-WdsField $finding 'severity'))), (ConvertTo-WdsMarkdownCell (Get-WdsField $finding 'category')), (ConvertTo-WdsMarkdownCell (Get-WdsField $finding 'title')), (ConvertTo-WdsMarkdownCell (Get-WdsField $finding 'detail'))))
        }
    }
    $lines.Add('')

    $lines.Add('## What changed since baseline')
    $lines.Add('')
    $changes = Get-WdsField $Comparison 'changes'
    $upd = Get-WdsField $changes 'updates'
    $lines.Add('### Updates and packages')
    $lines.Add('')
    $lines.Add(('- Update packages: {0} -> {1}.' -f (Get-WdsField $upd 'reference_count' 0), (Get-WdsField $upd 'current_count' 0)))
    $lines.Add(('- Added updates: {0}.' -f (Format-WdsUpdateChangeList -ChangeSection $upd -Direction 'added')))
    $lines.Add(('- Removed updates: {0}.' -f (Format-WdsUpdateChangeList -ChangeSection $upd -Direction 'removed')))
    $pkg = Get-WdsField $changes 'packages'
    $lines.Add(('- OS package churn: +{0} / -{1} / {2} state change(s) (total {3} -> {4}).' -f (Get-WdsField $pkg 'added_count' 0), (Get-WdsField $pkg 'removed_count' 0), (Get-WdsField $pkg 'state_changed_count' 0), (Get-WdsField $pkg 'reference_total' 0), (Get-WdsField $pkg 'current_total' 0)))
    $lines.Add('')

    $feat = Get-WdsField $changes 'features'
    $caps = Get-WdsField $changes 'capabilities'
    $lines.Add('### Features and capabilities')
    $lines.Add('')
    $lines.Add(('- Optional features enabled: {0} -> {1}.' -f (Get-WdsField $feat 'reference_enabled' 0), (Get-WdsField $feat 'current_enabled' 0)))
    $lines.Add(('- Features newly enabled: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $feat 'enabled_added')) -Max 20)))
    $lines.Add(('- Features disabled/removed: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $feat 'enabled_removed')) -Max 20)))
    $lines.Add(('- Capabilities installed: {0} -> {1}.' -f (Get-WdsField $caps 'reference_installed' 0), (Get-WdsField $caps 'current_installed' 0)))
    $lines.Add(('- Capabilities newly installed: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $caps 'installed_added')) -Max 20)))
    $lines.Add(('- Capabilities removed: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $caps 'installed_removed')) -Max 20)))
    $lines.Add('')

    $drv = Get-WdsField $changes 'drivers'
    $lines.Add('### Third-party drivers')
    $lines.Add('')
    $lines.Add(('- Third-party drivers: {0} -> {1}.' -f (Get-WdsField $drv 'third_party_reference_count' 0), (Get-WdsField $drv 'third_party_current_count' 0)))
    $lines.Add(('- Added: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $drv 'added')) -Max 20)))
    $lines.Add(('- Removed: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $drv 'removed')) -Max 20)))
    $drvChanged = @(Get-WdsList (Get-WdsField $drv 'changed'))
    $lines.Add(('- Version changed: {0}.' -f (Format-WdsPreviewList -Items @($drvChanged | ForEach-Object { '{0} {1} -> {2}' -f (Get-WdsField $_ 'driver'), (Get-WdsField $_ 'reference_version'), (Get-WdsField $_ 'current_version') }) -Max 20)))
    $lines.Add('')

    $apps = Get-WdsField $changes 'provisioned_apps'
    $lines.Add('### Provisioned apps')
    $lines.Add('')
    $lines.Add(('- Provisioned apps: {0} -> {1}.' -f (Get-WdsField $apps 'reference_count' 0), (Get-WdsField $apps 'current_count' 0)))
    $lines.Add(('- Added: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $apps 'added')) -Max 20)))
    $ignoredAdded = @(Get-WdsList (Get-WdsField $apps 'ignored_added'))
    if ($ignoredAdded.Count -gt 0) { $lines.Add(('- Ignored/allow-listed additions: {0}.' -f (Format-WdsPreviewList -Items $ignoredAdded -Max 20))) }
    $lines.Add(('- Removed: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $apps 'removed')) -Max 20)))
    $appChanged = @(Get-WdsList (Get-WdsField $apps 'version_changed'))
    $lines.Add(('- Version changed: {0}.' -f (Format-WdsPreviewList -Items @($appChanged | ForEach-Object { '{0} {1} -> {2}' -f (Get-WdsField $_ 'display_name'), (Get-WdsField $_ 'reference_version'), (Get-WdsField $_ 'current_version') }) -Max 20)))
    $lines.Add('')

    $svc = Get-WdsField $changes 'services'
    $lines.Add('### Services')
    $lines.Add('')
    $lines.Add(('- Services/drivers registered: {0} -> {1}; disabled: {2} -> {3}.' -f (Get-WdsField $svc 'reference_total' 0), (Get-WdsField $svc 'current_total' 0), (Get-WdsField $svc 'reference_disabled_count' 0), (Get-WdsField $svc 'current_disabled_count' 0)))
    $lines.Add(('- Protected services removed: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $svc 'protected_removed')) -Max 20)))
    $lines.Add(('- Protected services newly disabled: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $svc 'protected_newly_disabled')) -Max 20)))
    $lines.Add(('- Protected services changed: {0}.' -f (Format-WdsPreviewList -Items @(@(Get-WdsList (Get-WdsField $svc 'protected_changed')) | ForEach-Object { '{0}: {1} -> {2}' -f (Get-WdsField $_ 'name'), (Get-WdsField $_ 'reference'), (Get-WdsField $_ 'current') }) -Max 20)))
    $lines.Add(('- Non-protected services removed: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $svc 'removed_non_protected')) -Max 20)))
    $lines.Add(('- Non-protected services newly disabled: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $svc 'newly_disabled_non_protected')) -Max 20)))
    $lines.Add(('- Services added: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $svc 'added')) -Max 20)))
    $lines.Add(('- Non-disabled service configuration changes: re-enabled {0}; start mode changed {1}; metadata changed {2}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $svc 'reenabled_non_protected')) -Max 10), (@(Get-WdsList (Get-WdsField $svc 'other_start_changed'))).Count, (@(Get-WdsList (Get-WdsField $svc 'other_metadata_changed'))).Count))
    $lines.Add('')

    $comp = Get-WdsField $changes 'key_components'
    $lines.Add('### Key component versions')
    $lines.Add('')
    $compChanged = @(Get-WdsList (Get-WdsField $comp 'changed'))
    $lines.Add(('- Changed: {0}.' -f (Format-WdsPreviewList -Items @($compChanged | ForEach-Object { '{0} {1} -> {2}' -f (Get-WdsField $_ 'name'), (Get-WdsField $_ 'reference'), (Get-WdsField $_ 'current') }) -Max 20)))
    $lines.Add(('- Missing/not detected: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $comp 'removed')) -Max 20)))
    $lines.Add(('- Newly detected: {0}.' -f (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $comp 'added')) -Max 20)))
    $lines.Add('')

    $lines.Add('### Directory footprint')
    $lines.Add('')
    $dirRows = @(Get-WdsDirectoryChangeRows -FootprintChange (Get-WdsField $changes 'footprint'))
    if ($dirRows.Count -eq 0) {
        $lines.Add('Footprint scan data was not available for both snapshots.')
    } else {
        $lines.Add('| Directory | Baseline | Current | Delta | Delta % |')
        $lines.Add('| --- | --- | --- | --- | --- |')
        foreach ($row in $dirRows) {
            $lines.Add(('| {0} | {1} | {2} | {3} | {4} |' -f (ConvertTo-WdsMarkdownCell $row.name), (Format-WdsBytes -Bytes $row.before), (Format-WdsBytes -Bytes $row.after), (Format-WdsBytes -Bytes $row.delta -Signed), (Format-WdsPercent $row.percent)))
        }
    }
    $lines.Add('')

    if ($hasPrev) {
        $lines.Add('## Previous release trend')
        $lines.Add('')
        $lines.Add(('Comparing {0} -> {1}: **{2}**.' -f (Format-WdsSnapshotLabel $prev), (Format-WdsSnapshotLabel $cur), (Format-WdsSeverityLabel ([string](Get-WdsField $prevComp 'summary.result' 'unknown')))))
        $lines.Add('')
        $prevFindings = @(Get-WdsList (Get-WdsField $prevComp 'findings'))
        if ($prevFindings.Count -eq 0) {
            $lines.Add('No changes were detected against the previous snapshot.')
        } else {
            $lines.Add('| Severity | Category | Finding | Detail |')
            $lines.Add('| --- | --- | --- | --- |')
            foreach ($finding in $prevFindings) {
                $lines.Add(('| {0} | {1} | {2} | {3} |' -f (Format-WdsSeverityLabel ([string](Get-WdsField $finding 'severity'))), (ConvertTo-WdsMarkdownCell (Get-WdsField $finding 'category')), (ConvertTo-WdsMarkdownCell (Get-WdsField $finding 'title')), (ConvertTo-WdsMarkdownCell (Get-WdsField $finding 'detail'))))
            }
        }
        $lines.Add('')
    }

    $lines.Add('## Notes')
    $lines.Add('')
    $lines.Add('- The image was inspected read-only; the WIM was mounted with -ReadOnly and discarded after capture.')
    $lines.Add('- Full structured change data (including lists not shown in this summary) is in the companion JSON report and snapshot.')
    $lines.Add('- Policy source: ' + [string](Get-WdsField $Comparison 'policy.source' 'built-in defaults'))
    $lines.Add('')
    return (($lines.ToArray()) -join [Environment]::NewLine)
}

function ConvertTo-WdsHtmlList {
    param([AllowNull()]$Items, [int]$Max = 20)
    $list = @(Get-WdsList $Items | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($list.Count -eq 0) { return '<span class="muted">None</span>' }
    $itemsHtml = New-Object 'System.Collections.Generic.List[string]'
    foreach ($item in @($list | Select-Object -First $Max)) {
        $itemsHtml.Add('<li>' + (ConvertTo-WdsHtml $item) + '</li>')
    }
    if ($list.Count -gt $Max) { $itemsHtml.Add('<li class="muted">+' + ($list.Count - $Max) + ' more</li>') }
    return '<ul>' + ($itemsHtml -join '') + '</ul>'
}

function ConvertTo-WdsComparisonHtml {
    param([Parameter(Mandatory = $true)]$Comparison)
    $summary = Get-WdsField $Comparison 'summary'
    $result = [string](Get-WdsField $summary 'result' 'unknown')
    $counts = Get-WdsField $summary 'counts'
    $cur = Get-WdsField $Comparison 'current'
    $base = Get-WdsField $Comparison 'baseline'
    $prev = Get-WdsField $Comparison 'previous'
    $prevComp = Get-WdsField $Comparison 'previous_comparison'
    $hasPrev = ($null -ne $prevComp)
    $defs = Get-WdsMetricDefinitions
    $metrics = Get-WdsField $Comparison 'metrics'
    $prevMetrics = if ($hasPrev) { Get-WdsField $prevComp 'metrics' } else { $null }

    $mb = New-Object System.Text.StringBuilder
    [void]$mb.AppendLine('<!DOCTYPE html>')
    [void]$mb.AppendLine('<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">')
    [void]$mb.AppendLine('<title>WDS Image Health - ' + (ConvertTo-WdsHtml (Format-WdsSnapshotLabel $cur)) + '</title>')
    [void]$mb.AppendLine(@'
<style>
:root { --bg:#f3f5fa; --card:#ffffff; --ink:#172033; --muted:#667085; --line:#dce2ed; --accent:#2557d6; --pass:#087443; --pass-bg:#e5f6ee; --warn:#9a5b00; --warn-bg:#fff1d6; --fail:#b42318; --fail-bg:#fde7e5; --info:#344054; --info-bg:#eef2f7; }
* { box-sizing: border-box; }
body { margin:0; background:var(--bg); color:var(--ink); font-family: "Segoe UI", Tahoma, Arial, sans-serif; line-height:1.45; }
.wrap { max-width:1180px; margin:0 auto; padding:28px 20px 60px; }
.hero { background:linear-gradient(135deg,#172033,#24345f); color:#fff; border-radius:16px; padding:26px 28px; margin-bottom:20px; }
.hero .eyebrow { margin:0 0 6px; font-size:12px; letter-spacing:.12em; text-transform:uppercase; opacity:.72; }
.hero h1 { margin:0 0 8px; font-size:28px; line-height:1.2; }
.hero p { margin:4px 0; opacity:.86; }
.badge { display:inline-block; padding:4px 10px; border-radius:999px; font-size:12px; font-weight:700; letter-spacing:.04em; text-transform:uppercase; }
.badge.pass { background:var(--pass-bg); color:var(--pass); }
.badge.warn { background:var(--warn-bg); color:var(--warn); }
.badge.fail { background:var(--fail-bg); color:var(--fail); }
.badge.info { background:var(--info-bg); color:var(--info); }
.hero .badge { margin-top:10px; font-size:13px; }
.cards { display:grid; grid-template-columns:repeat(auto-fit,minmax(165px,1fr)); gap:12px; margin:0 0 20px; }
.card { background:var(--card); border:1px solid var(--line); border-radius:12px; padding:14px 16px; }
.card .k { font-size:12px; color:var(--muted); text-transform:uppercase; letter-spacing:.06em; }
.card .v { font-size:22px; font-weight:700; margin-top:3px; }
.card .d { font-size:12px; color:var(--muted); margin-top:2px; }
section { background:var(--card); border:1px solid var(--line); border-radius:12px; padding:20px 22px; margin-bottom:18px; }
h2 { font-size:19px; margin:0 0 12px; }
h3 { font-size:15px; margin:18px 0 8px; }
.table-wrap { overflow-x:auto; }
table { width:100%; border-collapse:collapse; font-size:13.5px; }
th, td { text-align:left; vertical-align:top; padding:8px 10px; border-bottom:1px solid var(--line); }
th { color:var(--muted); font-size:12px; text-transform:uppercase; letter-spacing:.04em; white-space:nowrap; }
tr:last-child td { border-bottom:0; }
td.num, th.num { text-align:right; white-space:nowrap; }
.muted { color:var(--muted); }
.mono { font-family: Consolas, "Courier New", monospace; font-size:12.5px; word-break:break-all; }
.cols { display:grid; grid-template-columns:repeat(auto-fit,minmax(280px,1fr)); gap:14px; }
.panel { border:1px solid var(--line); border-radius:10px; padding:14px 16px; background:#fbfcfe; }
.panel h3 { margin-top:0; }
.panel p { margin:6px 0; font-size:13.5px; }
.panel ul { margin:4px 0 8px 18px; padding:0; font-size:13px; }
.note { font-size:12.5px; color:var(--muted); }
footer { font-size:12px; color:var(--muted); margin-top:14px; }
@media (max-width:640px) { .hero h1 { font-size:22px; } .wrap { padding:14px 10px 40px; } section { padding:14px; } }
</style>
'@)
    [void]$mb.AppendLine('</head><body><div class="wrap">')
    [void]$mb.AppendLine('<header class="hero">')
    [void]$mb.AppendLine('<p class="eyebrow">WDS Image Health</p>')
    [void]$mb.AppendLine('<h1>Windows image health comparison</h1>')
    [void]$mb.AppendLine('<p>Current: ' + (ConvertTo-WdsHtml (Format-WdsSnapshotLabel $cur)) + '</p>')
    [void]$mb.AppendLine('<p>Baseline: ' + (ConvertTo-WdsHtml (Format-WdsSnapshotLabel $base)) + '</p>')
    [void]$mb.AppendLine('<span class="badge ' + (Get-WdsBadgeClass $result) + '">' + (ConvertTo-WdsHtml (Format-WdsSeverityLabel $result)) + ' vs baseline</span>')
    [void]$mb.AppendLine('</header>')

    # Summary cards
    $wimMetric = Get-WdsField $metrics 'wim_size_bytes'
    $imgMetric = Get-WdsField $metrics 'image_size_bytes'
    [void]$mb.AppendLine('<div class="cards">')
    [void]$mb.AppendLine('<div class="card"><div class="k">Result vs baseline</div><div class="v">' + (ConvertTo-WdsHtml (Format-WdsSeverityLabel $result)) + '</div><div class="d">' + (Get-WdsField $counts 'fail' 0) + ' fail / ' + (Get-WdsField $counts 'warn' 0) + ' warn / ' + (Get-WdsField $counts 'info' 0) + ' info</div></div>')
    [void]$mb.AppendLine('<div class="card"><div class="k">Failures</div><div class="v">' + (Get-WdsField $counts 'fail' 0) + '</div><div class="d">blocking regressions</div></div>')
    [void]$mb.AppendLine('<div class="card"><div class="k">Warnings</div><div class="v">' + (Get-WdsField $counts 'warn' 0) + '</div><div class="d">review before release</div></div>')
    [void]$mb.AppendLine('<div class="card"><div class="k">WIM delta</div><div class="v">' + (ConvertTo-WdsHtml (Format-WdsPercent (Get-WdsField $wimMetric 'percent'))) + '</div><div class="d">' + (ConvertTo-WdsHtml (Format-WdsDelta -MetricKey 'wim_size_bytes' -Delta (Get-WdsField $wimMetric 'delta'))) + ' vs baseline</div></div>')
    [void]$mb.AppendLine('<div class="card"><div class="k">Image delta</div><div class="v">' + (ConvertTo-WdsHtml (Format-WdsPercent (Get-WdsField $imgMetric 'percent'))) + '</div><div class="d">' + (ConvertTo-WdsHtml (Format-WdsDelta -MetricKey 'image_size_bytes' -Delta (Get-WdsField $imgMetric 'delta'))) + ' uncompressed</div></div>')
    if ($hasPrev) {
        $pResult = [string](Get-WdsField $prevComp 'summary.result' 'unknown')
        $pCounts = Get-WdsField $prevComp 'summary.counts'
        [void]$mb.AppendLine('<div class="card"><div class="k">Since previous</div><div class="v">' + (ConvertTo-WdsHtml (Format-WdsSeverityLabel $pResult)) + '</div><div class="d">' + (Get-WdsField $pCounts 'fail' 0) + ' fail / ' + (Get-WdsField $pCounts 'warn' 0) + ' warn</div></div>')
    }
    [void]$mb.AppendLine('</div>')

    # Snapshots
    [void]$mb.AppendLine('<section><h2>Snapshots</h2><div class="table-wrap"><table><thead><tr><th>Field</th><th>Baseline</th>')
    if ($hasPrev) { [void]$mb.AppendLine('<th>Previous</th>') }
    [void]$mb.AppendLine('<th>Current</th></tr></thead><tbody>')
    $refRows = @(
        @('Label', 'label'), @('Captured (UTC)', 'captured_utc'), @('Snapshot ID', 'snapshot_id'), @('Kind', 'kind'),
        @('Capture mode', 'mounted_from'), @('Computer', 'computer_name'),
        @('WIM', 'wim_file_name'), @('Image index', 'image_index'), @('Image name', 'image_name'), @('Windows', 'product_name'),
        @('Edition ID', 'edition_id'), @('Display version', 'display_version'), @('Build', 'full_build'), @('Architecture', 'architecture'),
        @('ImageState', 'image_state'), @('WIM SHA256', 'wim_sha256')
    )
    foreach ($row in $refRows) {
        $baseVal = if ($row[1] -eq 'captured_utc') { ConvertTo-WdsUtcText (Get-WdsField $base $row[1] '') '' } else { Get-WdsField $base $row[1] '' }
        $curVal = if ($row[1] -eq 'captured_utc') { ConvertTo-WdsUtcText (Get-WdsField $cur $row[1] '') '' } else { Get-WdsField $cur $row[1] '' }
        [void]$mb.AppendLine('<tr><td class="muted">' + (ConvertTo-WdsHtml $row[0]) + '</td>')
        [void]$mb.AppendLine('<td class="mono">' + (ConvertTo-WdsHtml $baseVal) + '</td>')
        if ($hasPrev) {
            $prevVal = if ($row[1] -eq 'captured_utc') { ConvertTo-WdsUtcText (Get-WdsField $prev $row[1] '') '' } else { Get-WdsField $prev $row[1] '' }
            [void]$mb.AppendLine('<td class="mono">' + (ConvertTo-WdsHtml $prevVal) + '</td>')
        }
        [void]$mb.AppendLine('<td class="mono">' + (ConvertTo-WdsHtml $curVal) + '</td></tr>')
    }
    [void]$mb.AppendLine('</tbody></table></div></section>')

    # Metrics
    [void]$mb.AppendLine('<section><h2>Key metrics</h2><div class="table-wrap"><table><thead><tr><th>Metric</th><th class="num">Baseline</th>')
    if ($hasPrev) { [void]$mb.AppendLine('<th class="num">Previous</th>') }
    [void]$mb.AppendLine('<th class="num">Current</th><th class="num">Delta vs baseline</th><th class="num">Delta %</th>')
    if ($hasPrev) { [void]$mb.AppendLine('<th class="num">Delta vs previous</th>') }
    [void]$mb.AppendLine('</tr></thead><tbody>')
    if ($null -ne $metrics) {
        $metricKeys = @()
        if ($metrics -is [System.Collections.IDictionary]) { $metricKeys = @($metrics.Keys | ForEach-Object { [string]$_ }) }
        else { $metricKeys = @($metrics.PSObject.Properties | ForEach-Object { $_.Name }) }
        foreach ($key in $metricKeys) {
            $m = Get-WdsField $metrics $key
            $def = $defs[$key]
            $label = if ($def) { $def.label } else { $key }
            [void]$mb.AppendLine('<tr><td>' + (ConvertTo-WdsHtml $label) + '</td>')
            [void]$mb.AppendLine('<td class="num">' + (ConvertTo-WdsHtml (Format-WdsMetricValue -MetricKey $key -Value (Get-WdsField $m 'reference'))) + '</td>')
            if ($hasPrev) {
                $pm = Get-WdsField $prevMetrics $key
                [void]$mb.AppendLine('<td class="num">' + (ConvertTo-WdsHtml (Format-WdsMetricValue -MetricKey $key -Value (Get-WdsField $pm 'reference'))) + '</td>')
            }
            [void]$mb.AppendLine('<td class="num"><strong>' + (ConvertTo-WdsHtml (Format-WdsMetricValue -MetricKey $key -Value (Get-WdsField $m 'current'))) + '</strong></td>')
            [void]$mb.AppendLine('<td class="num">' + (ConvertTo-WdsHtml (Format-WdsDelta -MetricKey $key -Delta (Get-WdsField $m 'delta'))) + '</td>')
            [void]$mb.AppendLine('<td class="num">' + (ConvertTo-WdsHtml (Format-WdsPercent (Get-WdsField $m 'percent'))) + '</td>')
            if ($hasPrev) {
                $pm = Get-WdsField $prevMetrics $key
                [void]$mb.AppendLine('<td class="num">' + (ConvertTo-WdsHtml (Format-WdsDelta -MetricKey $key -Delta (Get-WdsField $pm 'delta'))) + '</td>')
            }
            [void]$mb.AppendLine('</tr>')
        }
    }
    [void]$mb.AppendLine('</tbody></table></div></section>')

    # Findings
    [void]$mb.AppendLine('<section><h2>Findings vs baseline</h2>')
    $findings = @(Get-WdsList (Get-WdsField $Comparison 'findings'))
    if ($findings.Count -eq 0) {
        [void]$mb.AppendLine('<p>No baseline regressions, warnings, or informational changes were found.</p>')
    } else {
        [void]$mb.AppendLine('<div class="table-wrap"><table><thead><tr><th>Severity</th><th>Category</th><th>Finding</th><th>Detail</th></tr></thead><tbody>')
        foreach ($finding in $findings) {
            $sev = [string](Get-WdsField $finding 'severity')
            [void]$mb.AppendLine('<tr><td><span class="badge ' + (Get-WdsBadgeClass $sev) + '">' + (ConvertTo-WdsHtml (Format-WdsSeverityLabel $sev)) + '</span></td>')
            [void]$mb.AppendLine('<td>' + (ConvertTo-WdsHtml (Get-WdsField $finding 'category')) + '</td>')
            [void]$mb.AppendLine('<td><strong>' + (ConvertTo-WdsHtml (Get-WdsField $finding 'title')) + '</strong></td>')
            [void]$mb.AppendLine('<td>' + (ConvertTo-WdsHtml (Get-WdsField $finding 'detail')) + '</td></tr>')
        }
        [void]$mb.AppendLine('</tbody></table></div>')
    }
    [void]$mb.AppendLine('</section>')

    # Changes
    $changes = Get-WdsField $Comparison 'changes'
    $upd = Get-WdsField $changes 'updates'
    $pkg = Get-WdsField $changes 'packages'
    $feat = Get-WdsField $changes 'features'
    $caps = Get-WdsField $changes 'capabilities'
    $drv = Get-WdsField $changes 'drivers'
    $apps = Get-WdsField $changes 'provisioned_apps'
    $svc = Get-WdsField $changes 'services'
    $comp = Get-WdsField $changes 'key_components'

    [void]$mb.AppendLine('<section><h2>What changed since baseline</h2><div class="cols">')
    [void]$mb.AppendLine('<div class="panel"><h3>Updates</h3>')
    [void]$mb.AppendLine('<p><strong>' + (Get-WdsField $upd 'reference_count' 0) + ' -> ' + (Get-WdsField $upd 'current_count' 0) + '</strong> update package(s).</p>')
    [void]$mb.AppendLine('<p>Added: ' + (ConvertTo-WdsHtml (Format-WdsUpdateChangeList -ChangeSection $upd -Direction 'added')) + '</p>')
    [void]$mb.AppendLine('<p>Removed: ' + (ConvertTo-WdsHtml (Format-WdsUpdateChangeList -ChangeSection $upd -Direction 'removed')) + '</p>')
    [void]$mb.AppendLine('<p class="note">Package churn: +' + (Get-WdsField $pkg 'added_count' 0) + ' / -' + (Get-WdsField $pkg 'removed_count' 0) + ' / ' + (Get-WdsField $pkg 'state_changed_count' 0) + ' state changes.</p></div>')

    [void]$mb.AppendLine('<div class="panel"><h3>Features &amp; capabilities</h3>')
    [void]$mb.AppendLine('<p><strong>Features enabled:</strong> ' + (Get-WdsField $feat 'reference_enabled' 0) + ' -> ' + (Get-WdsField $feat 'current_enabled' 0) + '</p>')
    [void]$mb.AppendLine('<p>Newly enabled:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $feat 'enabled_added') -Max 15))
    [void]$mb.AppendLine('<p>Disabled/removed:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $feat 'enabled_removed') -Max 15))
    [void]$mb.AppendLine('<p><strong>Capabilities installed:</strong> ' + (Get-WdsField $caps 'reference_installed' 0) + ' -> ' + (Get-WdsField $caps 'current_installed' 0) + '</p>')
    [void]$mb.AppendLine('<p>Installed added:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $caps 'installed_added') -Max 15))
    [void]$mb.AppendLine('<p>Removed:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $caps 'installed_removed') -Max 15) + '</div>')

    [void]$mb.AppendLine('<div class="panel"><h3>Third-party drivers</h3>')
    [void]$mb.AppendLine('<p><strong>' + (Get-WdsField $drv 'third_party_reference_count' 0) + ' -> ' + (Get-WdsField $drv 'third_party_current_count' 0) + '</strong> driver(s).</p>')
    [void]$mb.AppendLine('<p>Added:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $drv 'added') -Max 15))
    [void]$mb.AppendLine('<p>Removed:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $drv 'removed') -Max 15))
    [void]$mb.AppendLine('<p>Version changed:</p>' + (ConvertTo-WdsHtmlList -Items @(@(Get-WdsList (Get-WdsField $drv 'changed')) | ForEach-Object { '{0}: {1} -> {2}' -f (Get-WdsField $_ 'driver'), (Get-WdsField $_ 'reference_version'), (Get-WdsField $_ 'current_version') }) -Max 15) + '</div>')

    [void]$mb.AppendLine('<div class="panel"><h3>Provisioned apps</h3>')
    [void]$mb.AppendLine('<p><strong>' + (Get-WdsField $apps 'reference_count' 0) + ' -> ' + (Get-WdsField $apps 'current_count' 0) + '</strong> provisioned app(s).</p>')
    [void]$mb.AppendLine('<p>Added:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $apps 'added') -Max 15))
    [void]$mb.AppendLine('<p>Removed:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $apps 'removed') -Max 15))
    [void]$mb.AppendLine('<p>Version changed:</p>' + (ConvertTo-WdsHtmlList -Items @(@(Get-WdsList (Get-WdsField $apps 'version_changed')) | ForEach-Object { '{0}: {1} -> {2}' -f (Get-WdsField $_ 'display_name'), (Get-WdsField $_ 'reference_version'), (Get-WdsField $_ 'current_version') }) -Max 15) + '</div>')

    [void]$mb.AppendLine('<div class="panel"><h3>Services</h3>')
    [void]$mb.AppendLine('<p><strong>Registered:</strong> ' + (Get-WdsField $svc 'reference_total' 0) + ' -> ' + (Get-WdsField $svc 'current_total' 0) + '; <strong>disabled:</strong> ' + (Get-WdsField $svc 'reference_disabled_count' 0) + ' -> ' + (Get-WdsField $svc 'current_disabled_count' 0) + '</p>')
    [void]$mb.AppendLine('<p>Protected removed:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $svc 'protected_removed') -Max 15))
    [void]$mb.AppendLine('<p>Protected newly disabled:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $svc 'protected_newly_disabled') -Max 15))
    [void]$mb.AppendLine('<p>Non-protected newly disabled:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $svc 'newly_disabled_non_protected') -Max 15))
    [void]$mb.AppendLine('<p>Removed (non-protected):</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $svc 'removed_non_protected') -Max 15))
    [void]$mb.AppendLine('<p class="note">Added: ' + (ConvertTo-WdsHtml (Format-WdsPreviewList -Items @(Get-WdsList (Get-WdsField $svc 'added')) -Max 15)) + '</p></div>')

    [void]$mb.AppendLine('<div class="panel"><h3>Key component versions</h3>')
    [void]$mb.AppendLine('<p>Changed:</p>' + (ConvertTo-WdsHtmlList -Items @(@(Get-WdsList (Get-WdsField $comp 'changed')) | ForEach-Object { '{0}: {1} -> {2}' -f (Get-WdsField $_ 'name'), (Get-WdsField $_ 'reference'), (Get-WdsField $_ 'current') }) -Max 15))
    [void]$mb.AppendLine('<p>Missing/not detected:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $comp 'removed') -Max 15))
    [void]$mb.AppendLine('<p>Newly detected:</p>' + (ConvertTo-WdsHtmlList -Items (Get-WdsField $comp 'added') -Max 15) + '</div>')

    [void]$mb.AppendLine('</div>')

    # Directory footprint
    $dirRows = @(Get-WdsDirectoryChangeRows -FootprintChange (Get-WdsField $changes 'footprint'))
    [void]$mb.AppendLine('<h3>Directory footprint</h3>')
    if ($dirRows.Count -eq 0) {
        [void]$mb.AppendLine('<p class="muted">Footprint scan data was not available for both snapshots.</p>')
    } else {
        [void]$mb.AppendLine('<div class="table-wrap"><table><thead><tr><th>Directory</th><th class="num">Baseline</th><th class="num">Current</th><th class="num">Delta</th><th class="num">Delta %</th></tr></thead><tbody>')
        foreach ($row in $dirRows) {
            [void]$mb.AppendLine('<tr><td class="mono">' + (ConvertTo-WdsHtml $row.name) + '</td><td class="num">' + (ConvertTo-WdsHtml (Format-WdsBytes -Bytes $row.before)) + '</td><td class="num">' + (ConvertTo-WdsHtml (Format-WdsBytes -Bytes $row.after)) + '</td><td class="num">' + (ConvertTo-WdsHtml (Format-WdsBytes -Bytes $row.delta -Signed)) + '</td><td class="num">' + (ConvertTo-WdsHtml (Format-WdsPercent $row.percent)) + '</td></tr>')
        }
        [void]$mb.AppendLine('</tbody></table></div>')
    }
    [void]$mb.AppendLine('</section>')

    if ($hasPrev) {
        $pResult = [string](Get-WdsField $prevComp 'summary.result' 'unknown')
        $pFindings = @(Get-WdsList (Get-WdsField $prevComp 'findings'))
        [void]$mb.AppendLine('<section><h2>Previous release trend</h2>')
        [void]$mb.AppendLine('<p>Comparing ' + (ConvertTo-WdsHtml (Format-WdsSnapshotLabel $prev)) + ' to ' + (ConvertTo-WdsHtml (Format-WdsSnapshotLabel $cur)) + ': <span class="badge ' + (Get-WdsBadgeClass $pResult) + '">' + (ConvertTo-WdsHtml (Format-WdsSeverityLabel $pResult)) + '</span></p>')
        if ($pFindings.Count -eq 0) {
            [void]$mb.AppendLine('<p>No changes were detected against the previous snapshot.</p>')
        } else {
            [void]$mb.AppendLine('<div class="table-wrap"><table><thead><tr><th>Severity</th><th>Category</th><th>Finding</th><th>Detail</th></tr></thead><tbody>')
            foreach ($finding in $pFindings) {
                $sev = [string](Get-WdsField $finding 'severity')
                [void]$mb.AppendLine('<tr><td><span class="badge ' + (Get-WdsBadgeClass $sev) + '">' + (ConvertTo-WdsHtml (Format-WdsSeverityLabel $sev)) + '</span></td><td>' + (ConvertTo-WdsHtml (Get-WdsField $finding 'category')) + '</td><td><strong>' + (ConvertTo-WdsHtml (Get-WdsField $finding 'title')) + '</strong></td><td>' + (ConvertTo-WdsHtml (Get-WdsField $finding 'detail')) + '</td></tr>')
            }
            [void]$mb.AppendLine('</tbody></table></div>')
        }
        [void]$mb.AppendLine('</section>')
    }

    [void]$mb.AppendLine('<footer>Generated ' + (ConvertTo-WdsHtml (Get-WdsField $Comparison 'generated_utc')) + ' by ' + (ConvertTo-WdsHtml (Get-WdsField $Comparison 'tool.name')) + ' ' + (ConvertTo-WdsHtml (Get-WdsField $Comparison 'tool.version')) + '. Read-only inspection; full structured data is in the companion JSON snapshot and report. Policy: ' + (ConvertTo-WdsHtml (Get-WdsField $Comparison 'policy.source' 'built-in defaults')) + '.</footer>')
    [void]$mb.AppendLine('</div></body></html>')
    return $mb.ToString()
}

function New-WdsImageHealthReport {
    <#
    .SYNOPSIS
    Writes JSON, Markdown and HTML report files for a comparison object. Returns their paths.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Comparison,
        [Parameter(Mandatory = $true)][string]$OutputDirectory,
        [string]$NameBase
    )
    $outDir = Resolve-WdsFullPath -Path $OutputDirectory
    if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
    if ([string]::IsNullOrWhiteSpace($NameBase)) { $NameBase = Get-WdsComparisonFileBase -Comparison $Comparison }
    $base = ConvertTo-WdsSafeName -Text $NameBase -Fallback 'comparison'
    $jsonPath = Join-Path $outDir ($base + '.json')
    $mdPath = Join-Path $outDir ($base + '.md')
    $htmlPath = Join-Path $outDir ($base + '.html')
    Write-WdsJsonFile -Path $jsonPath -InputObject $Comparison
    Write-WdsTextFile -Path $mdPath -Content (ConvertTo-WdsComparisonMarkdown -Comparison $Comparison)
    Write-WdsTextFile -Path $htmlPath -Content (ConvertTo-WdsComparisonHtml -Comparison $Comparison)
    return [ordered]@{
        name_base     = $base
        json_path     = $jsonPath
        markdown_path = $mdPath
        html_path     = $htmlPath
    }
}
