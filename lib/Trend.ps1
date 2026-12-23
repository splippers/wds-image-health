# Historical trend across baseline and stored release snapshots.

function Get-WdsImageHealthTrend {
    <#
    .SYNOPSIS
    Builds a chronological trend from baseline.json and snapshots\*.json under a store directory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$StorePath,
        [string]$PolicyPath
    )
    $store = Resolve-WdsFullPath -Path $StorePath
    if (-not (Test-Path -LiteralPath $store -PathType Container)) { throw "Health store not found: $store" }
    $policy = Get-WdsImageHealthPolicy -PolicyPath $PolicyPath
    $loadErrors = New-Object System.Collections.ArrayList

    $baseline = $null
    $baselinePath = Join-Path $store 'baseline.json'
    if (Test-Path -LiteralPath $baselinePath -PathType Leaf) {
        try { $baseline = Read-WdsImageHealthSnapshot -Path $baselinePath } catch {
            [void]$loadErrors.Add([ordered]@{ file = $baselinePath; message = [string]$_.Exception.Message })
        }
    }
    $baselineId = if ($baseline) { [string](Get-WdsField $baseline 'snapshot_id' '') } else { '' }

    $all = New-Object System.Collections.ArrayList
    if ($baseline) { [void]$all.Add($baseline) }

    $snapshotsDir = Join-Path $store 'snapshots'
    if (Test-Path -LiteralPath $snapshotsDir -PathType Container) {
        foreach ($file in @(Get-ChildItem -LiteralPath $snapshotsDir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            try {
                $snap = Read-WdsImageHealthSnapshot -Path $file.FullName
                $id = [string](Get-WdsField $snap 'snapshot_id' '')
                if ($baselineId -and $id -eq $baselineId) { continue }
                [void]$all.Add($snap)
            } catch {
                [void]$loadErrors.Add([ordered]@{ file = $file.FullName; message = [string]$_.Exception.Message })
            }
        }
    }
    if ($all.Count -eq 0) {
        throw "No baseline.json or snapshots\*.json files could be loaded from $store."
    }

    $ordered = @($all | Sort-Object -Property @{ Expression = { ConvertTo-WdsUtcText (Get-WdsField $_ 'captured_utc') '' } }, @{ Expression = { [string](Get-WdsField $_ 'snapshot_id' '') } })
    $rows = New-Object System.Collections.ArrayList
    foreach ($snap in $ordered) {
        $id = [string](Get-WdsField $snap 'snapshot_id' '')
        $isBaseline = ($baselineId -and $id -eq $baselineId)
        $metrics = Get-WdsSnapshotMetrics -Snapshot $snap
        $captureSummary = Get-WdsField $snap 'summary'
        $rowStatus = $null
        $rowCounts = $null
        $rowBasis = $null
        $topFindings = @()
        if ($isBaseline) {
            $rowStatus = 'baseline'
            $rowBasis = 'baseline'
            $rowCounts = [ordered]@{ fail = 0; warn = 0; info = 0; pass = 0 }
        } elseif ($baseline) {
            $pair = Compare-WdsCorePair -Reference $baseline -Current $snap -Policy $policy
            $rowStatus = $pair.summary.result
            $rowCounts = $pair.summary.counts
            $rowBasis = 'vs_baseline'
            $topFindings = @($pair.findings | Where-Object { $_.severity -in @('fail', 'warn') } | Select-Object -First 5 | ForEach-Object { [ordered]@{ severity = $_.severity; title = $_.title } })
        } else {
            $rowStatus = [string](Get-WdsField $captureSummary 'result' 'pass')
            $rowCounts = Get-WdsField $captureSummary 'counts'
            $rowBasis = 'capture_checks'
            $topFindings = @((Get-WdsList (Get-WdsField $snap 'checks')) | Where-Object { [string](Get-WdsField $_ 'severity') -in @('fail', 'warn') } | Select-Object -First 5 | ForEach-Object { [ordered]@{ severity = [string](Get-WdsField $_ 'severity'); title = [string](Get-WdsField $_ 'title') } })
        }
        $build = [string](Get-WdsField $snap 'windows.build' '')
        $ubr = Get-WdsField $snap 'windows.ubr'
        $fullBuild = if ($build -and $null -ne $ubr) { "$build.$ubr" } elseif ($build) { $build } else { [string](Get-WdsField $snap 'windows.full_build' '') }
        [void]$rows.Add([ordered]@{
                snapshot_id      = $id
                label            = Get-WdsField $snap 'label'
                kind             = Get-WdsField $snap 'kind'
                captured_utc     = ConvertTo-WdsUtcText (Get-WdsField $snap 'captured_utc') ''
                status           = $rowStatus
                basis            = $rowBasis
                counts           = $rowCounts
                capture_status   = Get-WdsField $captureSummary 'overall'
                product_name     = Get-WdsField $snap 'windows.product_name'
                display_version  = Get-WdsField $snap 'windows.display_version'
                full_build       = $fullBuild
                architecture     = Get-WdsField $snap 'windows.architecture'
                image_state      = Get-WdsField $snap 'windows.image_state'
                mounted_from     = Get-WdsField $snap 'source.mounted_from'
                computer_name    = Get-WdsField $snap 'source.computer_name'
                deep_scan_status = Get-WdsField $snap 'component_store.scan_health.status'
                collection_errors = @(Get-WdsList (Get-WdsField $snap 'collection.errors')).Count
                wim_sha256       = Get-WdsField $snap 'source.wim_sha256'
                metrics          = $metrics
                top_findings     = $topFindings
            })
    }

    $latest = if ($rows.Count -gt 0) { $rows[$rows.Count - 1] } else { $null }
    return [ordered]@{
        schema        = $script:WdsHealthTrendSchema
        generated_utc = Get-WdsUtcTimestamp
        tool          = [ordered]@{ name = $script:WdsHealthToolName; version = $script:WdsHealthVersion }
        policy_source = $policy.source
        baseline      = Get-WdsSnapshotReference -Snapshot $baseline
        baseline_present = [bool]($null -ne $baseline)
        snapshots     = @($rows)
        summary       = [ordered]@{
            snapshot_count      = $rows.Count
            baseline_present    = [bool]($null -ne $baseline)
            baseline_snapshot_id = if ($baseline) { $baselineId } else { $null }
            latest_snapshot_id  = if ($latest) { $latest.snapshot_id } else { $null }
            latest_label        = if ($latest) { $latest.label } else { $null }
            latest_status       = if ($latest) { $latest.status } else { $null }
            latest_counts       = if ($latest) { $latest.counts } else { $null }
            load_errors         = @($loadErrors)
        }
    }
}

function ConvertTo-WdsSvgLineChart {
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string]$MetricKey,
        [Parameter(Mandatory = $true)]$Rows
    )
    $defs = Get-WdsMetricDefinitions
    $def = $defs[$MetricKey]
    $titleText = if ($def) { $def.label } else { $Title }

    $labels = @()
    $values = @()
    foreach ($row in (Get-WdsList $Rows)) {
        $label = [string](Get-WdsField $row 'label' '')
        if ([string]::IsNullOrWhiteSpace($label)) {
            $captured = ConvertTo-WdsUtcText (Get-WdsField $row 'captured_utc') ''
            $label = if ($captured.Length -ge 10) { $captured.Substring(0, 10) } else { $captured }
        }
        if ($label.Length -gt 18) { $label = $label.Substring(0, 17) + '...' }
        $labels += $label
        $values += [double](Get-WdsField $row ("metrics." + $MetricKey) 0)
    }
    $count = $values.Count
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $width = 560.0; $height = 200.0; $left = 70.0; $right = 18.0; $top = 18.0; $bottom = 38.0
    $plotW = $width - $left - $right
    $plotH = $height - $top - $bottom
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<div class="chart"><h3>' + (ConvertTo-WdsHtml $titleText) + '</h3>')
    if ($count -eq 0) {
        [void]$sb.Append('<p class="muted">No data.</p></div>')
        return $sb.ToString()
    }
    $minVal = ($values | Measure-Object -Minimum).Minimum
    $maxVal = ($values | Measure-Object -Maximum).Maximum
    $span = $maxVal - $minVal
    if ($span -le 0) { $span = [Math]::Max([Math]::Abs($maxVal) * 0.1, 1.0) }
    $pad = $span * 0.12
    $yMin = [Math]::Max(0.0, $minVal - $pad)
    $yMax = $maxVal + $pad
    if ($yMax -le $yMin) { $yMax = $yMin + 1.0 }
    $range = $yMax - $yMin

    [void]$sb.Append('<svg viewBox="0 0 560 200" role="img" aria-label="' + (ConvertTo-WdsHtml $titleText) + ' trend">')
    for ($tick = 0; $tick -le 2; $tick++) {
        $frac = $tick / 2.0
        $y = $top + ($plotH * $frac)
        $val = $yMax - ($range * $frac)
        [void]$sb.Append(('<line x1="{0}" y1="{1}" x2="{2}" y2="{1}" stroke="#e3e8f0" stroke-width="1"/>' -f $left.ToString('0.##', $inv), $y.ToString('0.##', $inv), ($width - $right).ToString('0.##', $inv)))
        [void]$sb.Append(('<text x="{0}" y="{1}" text-anchor="end" font-size="10" fill="#667085">{2}</text>' -f ($left - 8).ToString('0.##', $inv), ($y + 3).ToString('0.##', $inv), (ConvertTo-WdsHtml (Format-WdsMetricValue -MetricKey $MetricKey -Value $val))))
    }
    $pointParts = New-Object 'System.Collections.Generic.List[string]'
    $coords = @()
    for ($i = 0; $i -lt $count; $i++) {
        if ($count -eq 1) { $x = $left + ($plotW / 2.0) } else { $x = $left + (($i / [double]($count - 1)) * $plotW) }
        $y = $top + (($yMax - $values[$i]) / $range) * $plotH
        $coords += [pscustomobject]@{ X = $x; Y = $y; Value = $values[$i]; Label = $labels[$i] }
        $pointParts.Add(('{0},{1}' -f $x.ToString('0.##', $inv), $y.ToString('0.##', $inv)))
    }
    if ($count -gt 1) {
        [void]$sb.Append('<polyline fill="none" stroke="#2557d6" stroke-width="2.5" stroke-linejoin="round" stroke-linecap="round" points="' + ($pointParts -join ' ') + '"/>')
    }
    foreach ($pt in $coords) {
        $tip = '{0}: {1}' -f $pt.Label, (Format-WdsMetricValue -MetricKey $MetricKey -Value $pt.Value)
        [void]$sb.Append(('<circle cx="{0}" cy="{1}" r="4" fill="#ffffff" stroke="#2557d6" stroke-width="2"><title>{2}</title></circle>' -f $pt.X.ToString('0.##', $inv), $pt.Y.ToString('0.##', $inv), (ConvertTo-WdsHtml $tip)))
    }
    $labelIndexes = @()
    if ($count -le 4) { $labelIndexes = @(0..($count - 1)) }
    else { $labelIndexes = @(0, [int][Math]::Floor(($count - 1) / 2.0), ($count - 1)) }
    foreach ($idx in @($labelIndexes | Sort-Object -Unique)) {
        $pt = $coords[$idx]
        $anchor = 'middle'
        if ($idx -eq 0 -and $count -gt 1) { $anchor = 'start' }
        elseif ($idx -eq ($count - 1) -and $count -gt 1) { $anchor = 'end' }
        [void]$sb.Append(('<text x="{0}" y="{1}" text-anchor="{2}" font-size="10" fill="#667085">{3}</text>' -f $pt.X.ToString('0.##', $inv), ($height - 12).ToString('0.##', $inv), $anchor, (ConvertTo-WdsHtml $pt.Label)))
    }
    [void]$sb.Append('</svg></div>')
    return $sb.ToString()
}

function ConvertTo-WdsTrendMarkdown {
    param([Parameter(Mandatory = $true)]$Trend)
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $rows = @(Get-WdsList (Get-WdsField $Trend 'snapshots'))
    $summary = Get-WdsField $Trend 'summary'
    $lines.Add('# WDS Windows Image Health Trend')
    $lines.Add('')
    $lines.Add(('Generated {0} (UTC). {1} snapshot(s) in the store; baseline {2}.' -f (Get-WdsField $Trend 'generated_utc'), (Get-WdsField $summary 'snapshot_count' 0), $(if (Get-WdsField $summary 'baseline_present' $false) { 'present' } else { 'missing (statuses fall back to capture checks)' })))
    $lines.Add('')
    $lines.Add('| Captured (UTC) | Label | Status | Build | WIM | Image | Updates | Apps | Drivers | Disabled svcs | WinSxS | Fail / Warn |')
    $lines.Add('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |')
    foreach ($row in $rows) {
        $metrics = Get-WdsField $row 'metrics'
        $counts = Get-WdsField $row 'counts'
        $status = [string](Get-WdsField $row 'status' '')
        if ($status -eq 'baseline') { $statusText = 'BASELINE' } else { $statusText = Format-WdsSeverityLabel $status }
        $lines.Add(('| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} | {10} | {11} / {12} |' -f
                (ConvertTo-WdsMarkdownCell (Get-WdsField $row 'captured_utc')), (ConvertTo-WdsMarkdownCell (Get-WdsField $row 'label')), $statusText,
                (ConvertTo-WdsMarkdownCell (Get-WdsField $row 'full_build')), (Format-WdsMetricValue 'wim_size_bytes' (Get-WdsField $metrics 'wim_size_bytes')),
                (Format-WdsMetricValue 'image_size_bytes' (Get-WdsField $metrics 'image_size_bytes')), (Get-WdsField $metrics 'update_count' 0),
                (Get-WdsField $metrics 'provisioned_app_count' 0), (Get-WdsField $metrics 'third_party_driver_count' 0), (Get-WdsField $metrics 'disabled_service_count' 0),
                (Format-WdsMetricValue 'winSxS_bytes' (Get-WdsField $metrics 'winSxS_bytes')), (Get-WdsField $counts 'fail' 0), (Get-WdsField $counts 'warn' 0)))
    }
    $lines.Add('')
    $lines.Add('## Notes')
    $lines.Add('')
    $lines.Add('- Status compares each non-baseline snapshot with baseline.json using the active policy. Re-baselining archives the old baseline; run the trend before re-baselining if you want the old reference in the chart.')
    $lines.Add('- The full timeline, including per-snapshot top findings, is in the companion trend.json and trend.html files.')
    $loadErrors = @(Get-WdsList (Get-WdsField $summary 'load_errors'))
    if ($loadErrors.Count -gt 0) {
        $lines.Add('')
        $lines.Add(('Warning: {0} snapshot file(s) could not be loaded: {1}' -f $loadErrors.Count, ((@($loadErrors | ForEach-Object { Get-WdsField $_ 'file' })) -join ', ')))
    }
    $lines.Add('')
    return (($lines.ToArray()) -join [Environment]::NewLine)
}

function ConvertTo-WdsTrendHtml {
    param([Parameter(Mandatory = $true)]$Trend)
    $rows = @(Get-WdsList (Get-WdsField $Trend 'snapshots'))
    $summary = Get-WdsField $Trend 'summary'
    $mb = New-Object System.Text.StringBuilder
    [void]$mb.AppendLine('<!DOCTYPE html>')
    [void]$mb.AppendLine('<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">')
    [void]$mb.AppendLine('<title>WDS Image Health Trend</title>')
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
.badge.info, .badge.baseline { background:var(--info-bg); color:var(--info); }
.cards { display:grid; grid-template-columns:repeat(auto-fit,minmax(165px,1fr)); gap:12px; margin:0 0 20px; }
.card { background:var(--card); border:1px solid var(--line); border-radius:12px; padding:14px 16px; }
.card .k { font-size:12px; color:var(--muted); text-transform:uppercase; letter-spacing:.06em; }
.card .v { font-size:22px; font-weight:700; margin-top:3px; }
.card .d { font-size:12px; color:var(--muted); margin-top:2px; }
section { background:var(--card); border:1px solid var(--line); border-radius:12px; padding:20px 22px; margin-bottom:18px; }
h2 { font-size:19px; margin:0 0 12px; }
h3 { font-size:14px; margin:0 0 8px; }
.table-wrap { overflow-x:auto; }
table { width:100%; border-collapse:collapse; font-size:13.5px; }
th, td { text-align:left; vertical-align:top; padding:8px 10px; border-bottom:1px solid var(--line); }
th { color:var(--muted); font-size:12px; text-transform:uppercase; letter-spacing:.04em; white-space:nowrap; }
tr:last-child td { border-bottom:0; }
td.num, th.num { text-align:right; white-space:nowrap; }
.muted { color:var(--muted); }
.mono { font-family:Consolas,"Courier New",monospace; font-size:12.5px; }
.charts { display:grid; grid-template-columns:repeat(auto-fit,minmax(320px,1fr)); gap:14px; }
.chart { border:1px solid var(--line); border-radius:10px; padding:12px 14px 8px; background:#fbfcfe; }
.chart h3 { font-size:13px; color:var(--muted); text-transform:uppercase; letter-spacing:.05em; }
.chart svg { width:100%; height:auto; display:block; }
.note { font-size:12.5px; color:var(--muted); }
footer { font-size:12px; color:var(--muted); margin-top:14px; }
@media (max-width:640px) { .hero h1 { font-size:22px; } .wrap { padding:14px 10px 40px; } section { padding:14px; } }
</style>
'@)
    [void]$mb.AppendLine('</head><body><div class="wrap">')
    [void]$mb.AppendLine('<header class="hero"><p class="eyebrow">WDS Image Health</p><h1>Image health over time</h1>')
    [void]$mb.AppendLine('<p>' + (Get-WdsField $summary 'snapshot_count' 0) + ' snapshot(s) in the store. Generated ' + (ConvertTo-WdsHtml (Get-WdsField $Trend 'generated_utc')) + '.</p>')
    if (Get-WdsField $summary 'baseline_present' $false) {
        [void]$mb.AppendLine('<span class="badge baseline">Baseline present</span>')
    } else {
        [void]$mb.AppendLine('<span class="badge warn">No baseline.json</span>')
    }
    [void]$mb.AppendLine('</header>')

    [void]$mb.AppendLine('<div class="cards">')
    [void]$mb.AppendLine('<div class="card"><div class="k">Snapshots</div><div class="v">' + (Get-WdsField $summary 'snapshot_count' 0) + '</div><div class="d">including baseline</div></div>')
    $latestStatus = [string](Get-WdsField $summary 'latest_status' '')
    $latestBadgeClass = if ($latestStatus -eq 'baseline') { 'baseline' } else { Get-WdsBadgeClass $latestStatus }
    [void]$mb.AppendLine('<div class="card"><div class="k">Latest status</div><div class="v"><span class="badge ' + $latestBadgeClass + '">' + (ConvertTo-WdsHtml (Format-WdsSeverityLabel $latestStatus)) + '</span></div><div class="d">' + (ConvertTo-WdsHtml (Get-WdsField $summary 'latest_label' 'unlabelled')) + '</div></div>')
    $latestCounts = Get-WdsField $summary 'latest_counts'
    [void]$mb.AppendLine('<div class="card"><div class="k">Latest fail / warn</div><div class="v">' + (Get-WdsField $latestCounts 'fail' 0) + ' / ' + (Get-WdsField $latestCounts 'warn' 0) + '</div><div class="d">vs baseline</div></div>')
    $latestRow = if ($rows.Count -gt 0) { $rows[$rows.Count - 1] } else { $null }
    [void]$mb.AppendLine('<div class="card"><div class="k">Latest WIM</div><div class="v">' + (ConvertTo-WdsHtml (Format-WdsMetricValue 'wim_size_bytes' (Get-WdsField $latestRow 'metrics.wim_size_bytes'))) + '</div><div class="d">' + (ConvertTo-WdsHtml ([string](Get-WdsField $latestRow 'full_build' ''))) + '</div></div>')
    [void]$mb.AppendLine('<div class="card"><div class="k">Latest apps</div><div class="v">' + (Get-WdsField $latestRow 'metrics.provisioned_app_count' 0) + '</div><div class="d">provisioned AppX packages</div></div>')
    [void]$mb.AppendLine('</div>')

    [void]$mb.AppendLine('<section><h2>Snapshots</h2><div class="table-wrap"><table><thead><tr>')
    [void]$mb.AppendLine('<th>#</th><th>Captured (UTC)</th><th>Label</th><th>Status</th><th>Build</th><th class="num">WIM</th><th class="num">Image</th><th class="num">Updates</th><th class="num">Apps</th><th class="num">Drivers</th><th class="num">Disabled svcs</th><th class="num">WinSxS</th><th class="num">Fail / Warn</th><th>Top findings</th>')
    [void]$mb.AppendLine('</tr></thead><tbody>')
    $index = 0
    foreach ($row in $rows) {
        $index++
        $metrics = Get-WdsField $row 'metrics'
        $counts = Get-WdsField $row 'counts'
        $status = [string](Get-WdsField $row 'status' '')
        $statusClass = if ($status -eq 'baseline') { 'baseline' } else { Get-WdsBadgeClass $status }
        $topText = @()
        foreach ($f in @(Get-WdsList (Get-WdsField $row 'top_findings'))) { $topText += ('{0}: {1}' -f (Format-WdsSeverityLabel ([string](Get-WdsField $f 'severity'))), [string](Get-WdsField $f 'title')) }
        $topHtml = if ($topText.Count -gt 0) { ConvertTo-WdsHtml ($topText -join '; ') } else { '<span class="muted">' + $(if ($status -eq 'baseline') { 'reference snapshot' } else { 'none' }) + '</span>' }
        [void]$mb.AppendLine('<tr>')
        [void]$mb.AppendLine('<td>' + $index + '</td>')
        [void]$mb.AppendLine('<td class="mono">' + (ConvertTo-WdsHtml (Get-WdsField $row 'captured_utc')) + '</td>')
        [void]$mb.AppendLine('<td>' + (ConvertTo-WdsHtml (Get-WdsField $row 'label')) + '</td>')
        [void]$mb.AppendLine('<td><span class="badge ' + $statusClass + '">' + (ConvertTo-WdsHtml (Format-WdsSeverityLabel $status)) + '</span></td>')
        [void]$mb.AppendLine('<td>' + (ConvertTo-WdsHtml (Get-WdsField $row 'full_build')) + '</td>')
        [void]$mb.AppendLine('<td class="num">' + (ConvertTo-WdsHtml (Format-WdsMetricValue 'wim_size_bytes' (Get-WdsField $metrics 'wim_size_bytes'))) + '</td>')
        [void]$mb.AppendLine('<td class="num">' + (ConvertTo-WdsHtml (Format-WdsMetricValue 'image_size_bytes' (Get-WdsField $metrics 'image_size_bytes'))) + '</td>')
        [void]$mb.AppendLine('<td class="num">' + (Get-WdsField $metrics 'update_count' 0) + '</td>')
        [void]$mb.AppendLine('<td class="num">' + (Get-WdsField $metrics 'provisioned_app_count' 0) + '</td>')
        [void]$mb.AppendLine('<td class="num">' + (Get-WdsField $metrics 'third_party_driver_count' 0) + '</td>')
        [void]$mb.AppendLine('<td class="num">' + (Get-WdsField $metrics 'disabled_service_count' 0) + '</td>')
        [void]$mb.AppendLine('<td class="num">' + (ConvertTo-WdsHtml (Format-WdsMetricValue 'winSxS_bytes' (Get-WdsField $metrics 'winSxS_bytes'))) + '</td>')
        [void]$mb.AppendLine('<td class="num">' + (Get-WdsField $counts 'fail' 0) + ' / ' + (Get-WdsField $counts 'warn' 0) + '</td>')
        [void]$mb.AppendLine('<td>' + $topHtml + '</td>')
        [void]$mb.AppendLine('</tr>')
    }
    [void]$mb.AppendLine('</tbody></table></div></section>')

    [void]$mb.AppendLine('<section><h2>Trends</h2><div class="charts">')
    foreach ($metricKey in @('wim_size_bytes', 'image_size_bytes', 'update_count', 'provisioned_app_count', 'third_party_driver_count', 'disabled_service_count', 'winSxS_bytes', 'windows_bytes')) {
        [void]$mb.AppendLine((ConvertTo-WdsSvgLineChart -Title $metricKey -MetricKey $metricKey -Rows $rows))
    }
    [void]$mb.AppendLine('</div></section>')

    $loadErrors = @(Get-WdsList (Get-WdsField $summary 'load_errors'))
    if ($loadErrors.Count -gt 0) {
        [void]$mb.AppendLine('<section><h2>Load warnings</h2><ul>')
        foreach ($err in $loadErrors) { [void]$mb.AppendLine('<li>' + (ConvertTo-WdsHtml (Get-WdsField $err 'file')) + ': ' + (ConvertTo-WdsHtml (Get-WdsField $err 'message')) + '</li>') }
        [void]$mb.AppendLine('</ul></section>')
    }
    [void]$mb.AppendLine('<footer>Status compares each non-baseline snapshot with baseline.json using the active policy. Snapshots are read-only captures; their JSON files remain the source of truth. Policy: ' + (ConvertTo-WdsHtml (Get-WdsField $Trend 'policy_source' '')) + '.</footer>')
    [void]$mb.AppendLine('</div></body></html>')
    return $mb.ToString()
}

function New-WdsImageHealthTrendReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Trend,
        [Parameter(Mandatory = $true)][string]$OutputDirectory,
        [string]$NameBase = 'trend'
    )
    $outDir = Resolve-WdsFullPath -Path $OutputDirectory
    if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
    $base = ConvertTo-WdsSafeName -Text $NameBase -Fallback 'trend'
    $jsonPath = Join-Path $outDir ($base + '.json')
    $mdPath = Join-Path $outDir ($base + '.md')
    $htmlPath = Join-Path $outDir ($base + '.html')
    Write-WdsJsonFile -Path $jsonPath -InputObject $Trend
    Write-WdsTextFile -Path $mdPath -Content (ConvertTo-WdsTrendMarkdown -Trend $Trend)
    Write-WdsTextFile -Path $htmlPath -Content (ConvertTo-WdsTrendHtml -Trend $Trend)
    return [ordered]@{
        name_base     = $base
        json_path     = $jsonPath
        markdown_path = $mdPath
        html_path     = $htmlPath
    }
}
