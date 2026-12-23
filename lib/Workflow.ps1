# High-level baseline and release workflows used by the command-line scripts.

function Get-WdsComparisonGateExitCode {
    param([Parameter(Mandatory = $true)]$Comparison, [switch]$FailOnWarning)
    $result = [string](Get-WdsField $Comparison 'summary.result' 'pass')
    if ($result -eq 'fail') { return 2 }
    if ($result -eq 'warning' -and $FailOnWarning) { return 2 }
    return 0
}

function Invoke-WdsImageBaseline {
    <#
    .SYNOPSIS
    Captures a baseline snapshot and stores it as baseline.json in the health store. Old baselines are archived.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Wim')]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'Wim')][string]$WimPath,
        [Parameter(ParameterSetName = 'Wim')][ValidateRange(1, 9999)][int]$ImageIndex = 1,
        [Parameter(ParameterSetName = 'Wim')][string]$ImageName,
        [Parameter(Mandatory = $true, ParameterSetName = 'Mounted')][string]$MountedPath,
        [Parameter(Mandatory = $true, ParameterSetName = 'Online')][switch]$Online,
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
    $store = Resolve-WdsFullPath -Path $StorePath
    $baselinePath = Join-Path $store 'baseline.json'
    if ((Test-Path -LiteralPath $baselinePath -PathType Leaf) -and -not $Force) {
        throw "A baseline already exists at $baselinePath. Use -Force to replace it; the old baseline will be archived under archive\."
    }
    if ([string]::IsNullOrWhiteSpace($Label)) { $Label = 'baseline' }

    $capture = @{
        Label               = $Label
        Kind                = 'baseline'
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

    # A critical capture must not silently become (or replace) the golden baseline:
    # every later gate would be measured against an unhealthy reference. Refuse to
    # install it unless the caller explicitly opts in; any existing baseline is
    # left untouched and unarchived in that case.
    $overall = [string](Get-WdsField $snapshot 'summary.overall' '')
    if ($overall -eq 'critical' -and -not $AllowUnhealthyBaseline) {
        return [ordered]@{
            action         = 'baseline'
            snapshot       = $snapshot
            baseline_path  = $null
            archived_path  = $null
            saved          = $false
            exit_code      = 2
            refused_reason = 'critical'
        }
    }

    if (-not (Test-Path -LiteralPath $store)) { New-Item -ItemType Directory -Path $store -Force | Out-Null }
    $archivedPath = $null
    if ((Test-Path -LiteralPath $baselinePath -PathType Leaf) -and $Force) {
        $archiveDir = Join-Path $store 'archive'
        if (-not (Test-Path -LiteralPath $archiveDir)) { New-Item -ItemType Directory -Path $archiveDir -Force | Out-Null }
        $oldStamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        $oldStem = 'old'
        try {
            $oldSnapshot = Read-WdsImageHealthSnapshot -Path $baselinePath
            $oldStamp = [datetime]::Parse((ConvertTo-WdsUtcText (Get-WdsField $oldSnapshot 'captured_utc') ''), [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime().ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture)
            $oldLabel = [string](Get-WdsField $oldSnapshot 'label' '')
            if (-not $oldLabel) { $oldLabel = 'baseline' }
            $oldId = [string](Get-WdsField $oldSnapshot 'snapshot_id' '')
            $oldShort = if ($oldId.Length -gt 8) { $oldId.Substring($oldId.Length - 8) } else { $oldId }
            $oldStem = '{0}__{1}__{2}' -f $oldStamp, (ConvertTo-WdsSafeName -Text $oldLabel -Fallback 'baseline'), (ConvertTo-WdsSafeName -Text $oldShort -Fallback 'old')
        } catch {
            $oldStem = 'unreadable__' + $oldStamp
        }
        $archivedPath = Join-Path $archiveDir ("baseline_$oldStem.json")
        $suffix = 2
        while (Test-Path -LiteralPath $archivedPath) {
            $archivedPath = Join-Path $archiveDir ("baseline_${oldStem}_$suffix.json")
            $suffix++
        }
        Copy-Item -LiteralPath $baselinePath -Destination $archivedPath -Force -ErrorAction Stop
    }

    $savedPath = Save-WdsImageHealthSnapshot -Snapshot $snapshot -Path $baselinePath
    return [ordered]@{
        action         = 'baseline'
        snapshot       = $snapshot
        baseline_path  = $savedPath
        archived_path  = $archivedPath
        saved          = $true
        exit_code      = 0
        refused_reason = $null
    }
}

function Invoke-WdsImageReleaseCheck {
    <#
    .SYNOPSIS
    Captures a release snapshot, stores it, compares it with baseline.json and the previous release, and writes reports.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Wim')]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'Wim')][string]$WimPath,
        [Parameter(ParameterSetName = 'Wim')][ValidateRange(1, 9999)][int]$ImageIndex = 1,
        [Parameter(ParameterSetName = 'Wim')][string]$ImageName,
        [Parameter(Mandatory = $true, ParameterSetName = 'Mounted')][string]$MountedPath,
        [Parameter(Mandatory = $true, ParameterSetName = 'Online')][switch]$Online,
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
    $store = Resolve-WdsFullPath -Path $StorePath
    $baselinePath = Join-Path $store 'baseline.json'
    if (-not (Test-Path -LiteralPath $baselinePath -PathType Leaf)) {
        throw "No baseline found at $baselinePath. Capture one first with New-WdsImageBaseline.ps1."
    }
    $baseline = Read-WdsImageHealthSnapshot -Path $baselinePath
    $policy = Get-WdsImageHealthPolicy -PolicyPath $PolicyPath
    if ([string]::IsNullOrWhiteSpace($Label)) {
        $Label = 'release-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    # Find the previous release before saving the current one.
    $snapshotsDir = Join-Path $store 'snapshots'
    $previous = $null
    $previousPath = $null
    if (Test-Path -LiteralPath $snapshotsDir -PathType Container) {
        $bestStamp = ''
        foreach ($file in @(Get-ChildItem -LiteralPath $snapshotsDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            try {
                $candidate = Read-WdsImageHealthSnapshot -Path $file.FullName
                $candidateId = [string](Get-WdsField $candidate 'snapshot_id' '')
                $baselineId = [string](Get-WdsField $baseline 'snapshot_id' '')
                if ($candidateId -and $candidateId -eq $baselineId) { continue }
                $stamp = ConvertTo-WdsUtcText (Get-WdsField $candidate 'captured_utc') ''
                if ($stamp -gt $bestStamp) {
                    $bestStamp = $stamp
                    $previous = $candidate
                    $previousPath = $file.FullName
                }
            } catch {
                Write-Warning "Skipping unreadable snapshot '$($file.FullName)': $($_.Exception.Message)"
            }
        }
    }

    $capture = @{
        Label               = $Label
        Kind                = 'release'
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

    if (-not (Test-Path -LiteralPath $snapshotsDir)) { New-Item -ItemType Directory -Path $snapshotsDir -Force | Out-Null }
    $snapshotFile = (Get-WdsSnapshotFileStem -Snapshot $snapshot) + '.json'
    $snapshotPath = Save-WdsImageHealthSnapshot -Snapshot $snapshot -Path (Join-Path $snapshotsDir $snapshotFile)

    $comparison = Compare-WdsImageHealthSnapshot -BaselineSnapshot $baseline -CurrentSnapshot $snapshot -PreviousSnapshot $previous -Policy $policy
    $exitCode = Get-WdsComparisonGateExitCode -Comparison $comparison -FailOnWarning:$FailOnWarning
    $comparison.summary['exit_code'] = $exitCode
    $comparison.summary['fail_on_warning'] = [bool]$FailOnWarning

    $reportDir = Join-Path $store 'reports'
    $nameBase = 'release_' + (Get-WdsSnapshotFileStem -Snapshot $snapshot)
    $report = New-WdsImageHealthReport -Comparison $comparison -OutputDirectory $reportDir -NameBase $nameBase

    return [ordered]@{
        action           = 'release'
        snapshot         = $snapshot
        snapshot_path    = $snapshotPath
        baseline_path    = $baselinePath
        previous_path    = $previousPath
        comparison       = $comparison
        report           = $report
        exit_code        = $exitCode
        fail_on_warning  = [bool]$FailOnWarning
    }
}
