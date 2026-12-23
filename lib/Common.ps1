# Shared helpers for the WDS Image Health suite.

function Get-WdsUtcTimestamp {
    return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-WdsUtcText {
    <#
    .SYNOPSIS
    Normalizes timestamps that ConvertFrom-Json may have materialized as DateTime into ISO 8601 UTC text.
    #>
    param([AllowNull()]$Value, [string]$Fallback = '')
    if ($null -eq $Value) { return $Fallback }
    if ($Value -is [datetime]) {
        $dt = [datetime]$Value
        if ($dt.Kind -eq [System.DateTimeKind]::Unspecified) { $dt = [datetime]::SpecifyKind($dt, [System.DateTimeKind]::Utc) }
        return $dt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    if ($Value -is [datetimeoffset]) {
        return ([datetimeoffset]$Value).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $Fallback }
    return $text
}

function Resolve-WdsFullPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    return [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $Path))
}

function ConvertTo-WdsSafeName {
    param([AllowNull()][AllowEmptyString()][string]$Text, [string]$Fallback = 'item')
    if ([string]::IsNullOrWhiteSpace($Text)) { return $Fallback }
    $safe = [regex]::Replace($Text.Trim(), '[^A-Za-z0-9._-]+', '-')
    $safe = $safe.Trim('-', '.')
    if ([string]::IsNullOrWhiteSpace($safe)) { return $Fallback }
    if ($safe.Length -gt 64) { $safe = $safe.Substring(0, 64).TrimEnd('-', '.') }
    return $safe
}

function Get-WdsField {
    <#
    .SYNOPSIS
    Null-safe dotted-path lookup that works on both PSCustomObject (from JSON) and hashtables.
    #>
    param(
        [AllowNull()]$Object,
        [Parameter(Mandatory = $true)][string]$Path,
        [AllowNull()]$Default = $null
    )
    if ($null -eq $Object) { return $Default }
    $current = $Object
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $current) { return $Default }
        if ($current -is [System.Collections.IDictionary]) {
            if ($current.Contains($part)) {
                $current = $current[$part]
            } else {
                $found = $false
                foreach ($key in $current.Keys) {
                    if ([string]$key -ieq $part) { $current = $current[$key]; $found = $true; break }
                }
                if (-not $found) { return $Default }
            }
        } else {
            $prop = $current.PSObject.Properties[$part]
            if ($null -eq $prop) { return $Default }
            $current = $prop.Value
        }
    }
    if ($null -eq $current) { return $Default }
    return $current
}

function Get-WdsList {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return @() }
    if ($Value -is [string]) { return @($Value) }
    return @($Value)
}

function Write-WdsTextFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8)
}

function Write-WdsJsonFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$InputObject
    )
    $json = $InputObject | ConvertTo-Json -Depth 20
    Write-WdsTextFile -Path $Path -Content ($json + [Environment]::NewLine)
}

function Read-WdsJsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "File not found: $Path"
    }
    $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) { throw "File is empty: $Path" }
    return ($raw | ConvertFrom-Json -ErrorAction Stop)
}

function Format-WdsNumber {
    param([AllowNull()]$Value, [string]$Format = '0.##')
    if ($null -eq $Value) { return '' }
    return ([double]$Value).ToString($Format, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Format-WdsBytes {
    param([AllowNull()]$Bytes, [switch]$Signed)
    if ($null -eq $Bytes) { return '' }
    $value = [double]$Bytes
    $sign = ''
    if ($value -lt 0) { $sign = '-'; $value = -$value }
    elseif ($Signed -and $value -gt 0) { $sign = '+' }
    $units = @('B', 'KB', 'MB', 'GB', 'TB')
    $unit = 0
    while ($value -ge 1024 -and $unit -lt ($units.Count - 1)) {
        $value = $value / 1024
        $unit++
    }
    $format = if ($unit -eq 0) { '0' } else { '0.##' }
    return ('{0}{1} {2}' -f $sign, $value.ToString($format, [System.Globalization.CultureInfo]::InvariantCulture), $units[$unit])
}

function Get-WdsPercentChange {
    param([AllowNull()]$Reference, [AllowNull()]$Current)
    if ($null -eq $Reference -or $null -eq $Current) { return $null }
    $ref = [double]$Reference
    if ($ref -eq 0) { return $null }
    return [math]::Round((([double]$Current - $ref) / $ref) * 100, 2)
}

function Get-WdsFootprintDirectoryBytes {
    # Direct property access (not dotted-path) so names like 'Windows.old' work.
    param([AllowNull()]$Snapshot, [Parameter(Mandatory = $true)][string]$Directory)
    $directories = Get-WdsField $Snapshot 'footprint.directories'
    if ($null -eq $directories) { return $null }
    $entry = Get-WdsObjectProperty -Object $directories -Name $Directory
    if ($null -eq $entry) { return $null }
    return Get-WdsObjectProperty -Object $entry -Name 'bytes'
}

function Get-WdsCacheDirectoryBreaches {
    # Absolute cache/setup-leftover limits: these matter even when the baseline
    # had the same bloat, because every byte is cloned to every deployed machine.
    param([AllowNull()]$Snapshot, [AllowNull()]$Policy)
    $breaches = New-Object System.Collections.ArrayList
    $checked = 0
    if ($null -ne $Policy) {
        $limits = $Policy.thresholds.cacheDirectoryWarnBytes
        if ($null -ne $limits -and $limits -is [System.Collections.IDictionary]) {
            foreach ($dirName in @($limits.Keys | Sort-Object)) {
                $bytes = Get-WdsFootprintDirectoryBytes -Snapshot $Snapshot -Directory ([string]$dirName)
                if ($null -eq $bytes) { continue }
                $checked++
                $limit = [double]$limits[$dirName]
                if ([double]$bytes -gt $limit) {
                    [void]$breaches.Add([ordered]@{ directory = [string]$dirName; bytes = [long]$bytes; limit_bytes = [long]$limit })
                }
            }
        }
    }
    return [ordered]@{ checked = $checked; breaches = @($breaches) }
}

function Get-WdsDefaultPolicy {
    return [ordered]@{
        schema                   = 'wds-image-health-policy/1'
        source                   = 'built-in defaults'
        thresholds               = [ordered]@{
            wimGrowthWarnPercent             = 8
            wimGrowthFailPercent             = 15
            imageGrowthWarnPercent           = 10
            imageGrowthFailPercent           = 20
            appIncreaseWarn                  = 1
            appIncreaseFail                  = 3
            driverIncreaseWarn               = 2
            driverIncreaseFail               = 5
            disabledServiceIncreaseWarn      = 1
            disabledServiceIncreaseFail      = 3
            tempDirectoryWarnBytes           = 536870912
            componentStoreCacheWarnBytes     = 536870912
            userProfileCountWarn             = 2
            cacheDirectoryWarnBytes          = [ordered]@{
                'Windows\SoftwareDistribution'                    = 1073741824
                'Windows\SoftwareDistribution\Download'          = 268435456
                'Windows\SoftwareDistribution\DeliveryOptimization' = 268435456
                'Windows\Logs'                                    = 268435456
                'Windows\Panther'                                 = 104857600
                'Windows\Minidump'                                = 1048576
                'Windows\servicing\LCU'                          = 268435456
                'Windows.old'                                     = 1048576
                'ProgramData\Microsoft\Windows Defender\Scans\History' = 52428800
                'ProgramData\Microsoft\Windows Defender\Quarantine'    = 1048576
                'ProgramData\Package Cache'                       = 1073741824
                'Users'                                           = 2147483648
            }
            watchedDirectoryGrowthPercent    = [ordered]@{
                'Windows\WinSxS'     = 15
                'Windows\Installer'  = 30
            }
        }
        expectedImageStates      = @('IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE')
        expectedOnlineImageStates = @('IMAGE_STATE_COMPLETE', 'IMAGE_STATE_SPECIALIZE_RESEAL_TO_AUDIT', 'IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE', 'IMAGE_STATE_GENERALIZE_RESEAL_TO_AUDIT')
        protectedServices        = @('WinDefend', 'MpsSvc', 'BFE', 'EventLog', 'CryptSvc', 'TrustedInstaller', 'wuauserv', 'RpcSs', 'DcomLaunch')
        protectedFeatures        = @('BitLocker', 'Windows-Defender')
        ignoredProvisionedApps   = @()
        protectedKeyComponents   = @('windows_defender_engine')
    }
}

function Get-WdsObjectProperty {
    param([AllowNull()]$Object, [Parameter(Mandatory = $true)][string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Get-WdsImageHealthPolicy {
    <#
    .SYNOPSIS
    Loads the default policy and overlays a policy JSON file (explicit path, or wds-health-policy.json next to the module).
    #>
    [CmdletBinding()]
    param([string]$PolicyPath)

    $policy = Get-WdsDefaultPolicy
    $path = $PolicyPath
    if (-not $path) {
        $candidate = Join-Path $script:WdsHealthModuleRoot 'wds-health-policy.json'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { $path = $candidate }
    }

    if ($path) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Policy file not found: $path" }
        $fullPath = Resolve-WdsFullPath -Path $path
        $raw = Read-WdsJsonFile -Path $fullPath
        $schema = Get-WdsObjectProperty -Object $raw -Name 'schema'
        if ($schema -and $schema -ne 'wds-image-health-policy/1') {
            throw "Unsupported policy schema '$schema' in $fullPath (expected wds-image-health-policy/1)."
        }
        $policy.source = $fullPath

        $rawThresholds = Get-WdsObjectProperty -Object $raw -Name 'thresholds'
        if ($null -ne $rawThresholds) {
            foreach ($name in @(
                'wimGrowthWarnPercent', 'wimGrowthFailPercent',
                'imageGrowthWarnPercent', 'imageGrowthFailPercent',
                'appIncreaseWarn', 'appIncreaseFail',
                'driverIncreaseWarn', 'driverIncreaseFail',
                'disabledServiceIncreaseWarn', 'disabledServiceIncreaseFail',
                'tempDirectoryWarnBytes', 'componentStoreCacheWarnBytes', 'userProfileCountWarn')) {
                $value = Get-WdsObjectProperty -Object $rawThresholds -Name $name
                if ($null -ne $value) { $policy.thresholds[$name] = [double]$value }
            }
            $cacheRaw = Get-WdsObjectProperty -Object $rawThresholds -Name 'cacheDirectoryWarnBytes'
            if ($null -ne $cacheRaw) {
                $cache = [ordered]@{}
                if ($cacheRaw -is [System.Collections.IDictionary]) {
                    foreach ($k in $cacheRaw.Keys) { $cache[[string]$k] = [double]$cacheRaw[$k] }
                } else {
                    foreach ($p in $cacheRaw.PSObject.Properties) { $cache[$p.Name] = [double]$p.Value }
                }
                $policy.thresholds.cacheDirectoryWarnBytes = $cache
            }
            $watchedRaw = Get-WdsObjectProperty -Object $rawThresholds -Name 'watchedDirectoryGrowthPercent'
            if ($null -ne $watchedRaw) {
                $watched = [ordered]@{}
                if ($watchedRaw -is [System.Collections.IDictionary]) {
                    foreach ($k in $watchedRaw.Keys) { $watched[[string]$k] = [double]$watchedRaw[$k] }
                } else {
                    foreach ($p in $watchedRaw.PSObject.Properties) { $watched[$p.Name] = [double]$p.Value }
                }
                $policy.thresholds.watchedDirectoryGrowthPercent = $watched
            }
        }

        foreach ($name in @('expectedImageStates', 'expectedOnlineImageStates', 'protectedServices', 'protectedFeatures', 'ignoredProvisionedApps', 'protectedKeyComponents')) {
            $value = Get-WdsObjectProperty -Object $raw -Name $name
            if ($null -ne $value) {
                $items = @()
                foreach ($item in @($value)) { if ($null -ne $item) { $items += [string]$item } }
                $policy[$name] = $items
            }
        }
    }

    foreach ($pair in @(
            @('wimGrowthWarnPercent', 'wimGrowthFailPercent'),
            @('imageGrowthWarnPercent', 'imageGrowthFailPercent'))) {
        $warn = [double]$policy.thresholds[$pair[0]]
        $fail = [double]$policy.thresholds[$pair[1]]
        if ($warn -lt 0 -or $fail -lt 0) { throw "Policy threshold $($pair[0]) / $($pair[1]) cannot be negative." }
        if ($warn -gt $fail) { throw "Policy threshold $($pair[0]) ($warn) must not exceed $($pair[1]) ($fail)." }
    }
    foreach ($pair in @(
            @('appIncreaseWarn', 'appIncreaseFail'),
            @('driverIncreaseWarn', 'driverIncreaseFail'),
            @('disabledServiceIncreaseWarn', 'disabledServiceIncreaseFail'))) {
        if ([double]$policy.thresholds[$pair[0]] -lt 0 -or [double]$policy.thresholds[$pair[1]] -lt 0) {
            throw "Policy thresholds $($pair[0]) / $($pair[1]) cannot be negative."
        }
        if ([double]$policy.thresholds[$pair[0]] -gt [double]$policy.thresholds[$pair[1]]) {
            throw "Policy threshold $($pair[0]) must not exceed $($pair[1])."
        }
    }
    if ([double]$policy.thresholds.tempDirectoryWarnBytes -lt 0) {
        throw 'Policy threshold tempDirectoryWarnBytes cannot be negative.'
    }
    if ([double]$policy.thresholds.componentStoreCacheWarnBytes -lt 0) {
        throw 'Policy threshold componentStoreCacheWarnBytes cannot be negative.'
    }
    if ([double]$policy.thresholds.userProfileCountWarn -lt 0) {
        throw 'Policy threshold userProfileCountWarn cannot be negative.'
    }
    $cacheLimits = $policy.thresholds.cacheDirectoryWarnBytes
    if ($null -ne $cacheLimits -and $cacheLimits -is [System.Collections.IDictionary]) {
        foreach ($dirName in @($cacheLimits.Keys)) {
            if ([double]$cacheLimits[$dirName] -lt 0) {
                throw "Policy threshold cacheDirectoryWarnBytes['$dirName'] cannot be negative."
            }
        }
    }
    $watched = $policy.thresholds.watchedDirectoryGrowthPercent
    if ($null -ne $watched -and $watched -is [System.Collections.IDictionary]) {
        foreach ($dirName in @($watched.Keys)) {
            if ([double]$watched[$dirName] -lt 0) {
                throw "Policy threshold watchedDirectoryGrowthPercent['$dirName'] cannot be negative."
            }
        }
    }
    return $policy
}

function Test-WdsIsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-WdsSnapshotMetrics {
    param([Parameter(Mandatory = $true)]$Snapshot)

    $updates = @(Get-WdsList (Get-WdsField $Snapshot 'updates.items'))
    $packages = Get-WdsField $Snapshot 'packages.total'
    if ($null -eq $packages) { $packages = @(Get-WdsList (Get-WdsField $Snapshot 'packages.items')).Count }
    $apps = Get-WdsField $Snapshot 'provisioned_apps.count'
    if ($null -eq $apps) { $apps = @(Get-WdsList (Get-WdsField $Snapshot 'provisioned_apps.items')).Count }
    $drivers = Get-WdsField $Snapshot 'drivers.third_party_count'
    if ($null -eq $drivers) { $drivers = @(Get-WdsList (Get-WdsField $Snapshot 'drivers.items')).Count }
    $enabledFeatures = Get-WdsField $Snapshot 'features.enabled_count'
    if ($null -eq $enabledFeatures) {
        $enabledFeatures = @(@(Get-WdsList (Get-WdsField $Snapshot 'features.items')) | Where-Object { [string](Get-WdsField $_ 'state') -match '^Enabled' }).Count
    }
    $installedCaps = Get-WdsField $Snapshot 'capabilities.installed_count'
    if ($null -eq $installedCaps) {
        $installedCaps = @(@(Get-WdsList (Get-WdsField $Snapshot 'capabilities.items')) | Where-Object { [string](Get-WdsField $_ 'state') -match '^Installed' }).Count
    }
    $services = @(Get-WdsList (Get-WdsField $Snapshot 'services.items'))
    $serviceCount = Get-WdsField $Snapshot 'services.total'
    if ($null -eq $serviceCount) { $serviceCount = $services.Count }
    $disabledServices = Get-WdsField $Snapshot 'services.disabled_count'
    if ($null -eq $disabledServices) {
        $disabledServices = @($services | Where-Object { (Get-WdsField $_ 'start') -eq 4 }).Count
    }

    return [ordered]@{
        wim_size_bytes              = Get-WdsField $Snapshot 'source.wim_size_bytes'
        image_size_bytes            = Get-WdsField $Snapshot 'source.image_size_bytes'
        update_count                = $updates.Count
        package_count               = $packages
        provisioned_app_count       = $apps
        third_party_driver_count    = $drivers
        enabled_feature_count       = $enabledFeatures
        installed_capability_count  = $installedCaps
        service_count               = $serviceCount
        disabled_service_count      = $disabledServices
        winSxS_bytes                = Get-WdsField $Snapshot 'footprint.directories.Windows\WinSxS.bytes'
        windows_bytes               = Get-WdsField $Snapshot 'footprint.directories.Windows.bytes'
    }
}

function Get-WdsMetricDefinitions {
    return [ordered]@{
        wim_size_bytes             = [ordered]@{ label = 'WIM file size'; kind = 'bytes'; higher_is_worse = $true }
        image_size_bytes           = [ordered]@{ label = 'Uncompressed image size'; kind = 'bytes'; higher_is_worse = $true }
        update_count               = [ordered]@{ label = 'Update packages'; kind = 'count'; higher_is_worse = $false }
        package_count              = [ordered]@{ label = 'OS packages'; kind = 'count'; higher_is_worse = $false }
        provisioned_app_count      = [ordered]@{ label = 'Provisioned apps'; kind = 'count'; higher_is_worse = $true }
        third_party_driver_count   = [ordered]@{ label = 'Third-party drivers'; kind = 'count'; higher_is_worse = $true }
        enabled_feature_count      = [ordered]@{ label = 'Optional features enabled'; kind = 'count'; higher_is_worse = $false }
        installed_capability_count = [ordered]@{ label = 'Capabilities installed'; kind = 'count'; higher_is_worse = $false }
        service_count              = [ordered]@{ label = 'Services / drivers registered'; kind = 'count'; higher_is_worse = $false }
        disabled_service_count     = [ordered]@{ label = 'Disabled services'; kind = 'count'; higher_is_worse = $true }
        winSxS_bytes               = [ordered]@{ label = 'Windows\WinSxS size'; kind = 'bytes'; higher_is_worse = $true }
        windows_bytes              = [ordered]@{ label = 'Windows folder size'; kind = 'bytes'; higher_is_worse = $true }
    }
}

function Format-WdsMetricValue {
    param([Parameter(Mandatory = $true)][string]$MetricKey, [AllowNull()]$Value, [switch]$Signed)
    if ($null -eq $Value) { return '' }
    $defs = Get-WdsMetricDefinitions
    $def = $defs[$MetricKey]
    if ($null -eq $def) { return [string]$Value }
    if ($def.kind -eq 'bytes') { return (Format-WdsBytes -Bytes $Value -Signed:$Signed) }
    $number = [double]$Value
    if ($Signed -and $number -gt 0) { return ('+' + (Format-WdsNumber -Value $number -Format '0.##')) }
    return (Format-WdsNumber -Value $number -Format '0.##')
}

function Format-WdsDelta {
    param([Parameter(Mandatory = $true)][string]$MetricKey, [AllowNull()]$Delta)
    if ($null -eq $Delta) { return '' }
    return (Format-WdsMetricValue -MetricKey $MetricKey -Value $Delta -Signed)
}

function Format-WdsPercent {
    param([AllowNull()]$Percent)
    if ($null -eq $Percent) { return '' }
    $value = [double]$Percent
    $sign = ''
    if ($value -gt 0) { $sign = '+' }
    return ('{0}{1}%' -f $sign, $value.ToString('0.##', [System.Globalization.CultureInfo]::InvariantCulture))
}

function Get-WdsFindingCounts {
    param([AllowNull()]$Findings)
    $counts = [ordered]@{ fail = 0; warn = 0; info = 0; pass = 0 }
    foreach ($finding in (Get-WdsList $Findings)) {
        $severity = [string](Get-WdsField $finding 'severity')
        if ($counts.Contains($severity.ToLowerInvariant())) { $counts[$severity.ToLowerInvariant()]++ }
    }
    return $counts
}

function Get-WdsResultFromFindings {
    param([AllowNull()]$Findings)
    $counts = Get-WdsFindingCounts -Findings $Findings
    if ($counts.fail -gt 0) { return 'fail' }
    if ($counts.warn -gt 0) { return 'warning' }
    return 'pass'
}

function Get-WdsExpectedImageStates {
    param(
        [AllowNull()]$Policy,
        [AllowNull()]$Snapshot
    )
    $isOnline = ([string](Get-WdsField $Snapshot 'source.mounted_from' '') -eq 'online')
    if ($isOnline) {
        $onlineStates = Get-WdsField $Policy 'expectedOnlineImageStates'
        if ($null -ne $onlineStates) { return @(Get-WdsList $onlineStates) }
    }
    return @(Get-WdsList (Get-WdsField $Policy 'expectedImageStates'))
}

function Get-WdsSnapshotReference {
    param([AllowNull()]$Snapshot)
    if ($null -eq $Snapshot) { return $null }
    $build = [string](Get-WdsField $Snapshot 'windows.build' '')
    $ubr = Get-WdsField $Snapshot 'windows.ubr'
    $fullBuild = if ($build -and $null -ne $ubr) { "$build.$ubr" } elseif ($build) { $build } else { [string](Get-WdsField $Snapshot 'windows.full_build' '') }
    return [ordered]@{
        snapshot_id      = Get-WdsField $Snapshot 'snapshot_id'
        label            = Get-WdsField $Snapshot 'label'
        kind             = Get-WdsField $Snapshot 'kind'
        captured_utc     = ConvertTo-WdsUtcText (Get-WdsField $Snapshot 'captured_utc') ''
        mounted_from     = Get-WdsField $Snapshot 'source.mounted_from'
        computer_name    = Get-WdsField $Snapshot 'source.computer_name'
        wim_file_name    = Get-WdsField $Snapshot 'source.wim_file_name'
        wim_path         = Get-WdsField $Snapshot 'source.wim_path'
        image_index      = Get-WdsField $Snapshot 'source.image_index'
        image_name       = Get-WdsField $Snapshot 'source.image_name'
        wim_sha256       = Get-WdsField $Snapshot 'source.wim_sha256'
        product_name     = Get-WdsField $Snapshot 'windows.product_name'
        edition_id       = Get-WdsField $Snapshot 'windows.edition_id'
        display_version  = Get-WdsField $Snapshot 'windows.display_version'
        build            = $build
        ubr              = $ubr
        full_build       = $fullBuild
        architecture     = Get-WdsField $Snapshot 'windows.architecture'
        image_state      = Get-WdsField $Snapshot 'windows.image_state'
        capture_status   = Get-WdsField $Snapshot 'summary.overall'
    }
}

function Get-WdsSnapshotFileStem {
    param([Parameter(Mandatory = $true)]$Snapshot)
    $captured = ConvertTo-WdsUtcText (Get-WdsField $Snapshot 'captured_utc') ''
    $stamp = 'unknown-date'
    try {
        $dt = [datetime]::Parse($captured, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        $stamp = $dt.ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    } catch { }
    $label = [string](Get-WdsField $Snapshot 'label' '')
    if ([string]::IsNullOrWhiteSpace($label)) { $label = [string](Get-WdsField $Snapshot 'kind' 'snapshot') }
    $id = [string](Get-WdsField $Snapshot 'snapshot_id' '')
    $shortId = $id
    if ($id.Length -gt 8) { $shortId = $id.Substring($id.Length - 8) }
    return ('{0}__{1}__{2}' -f $stamp, (ConvertTo-WdsSafeName -Text $label -Fallback 'snapshot'), (ConvertTo-WdsSafeName -Text $shortId -Fallback 'snap'))
}
