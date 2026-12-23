# Comparison engine: baseline -> current, with optional previous release -> current.

function Format-WdsPreviewList {
    param([AllowNull()]$Items, [int]$Max = 8)
    $list = @(Get-WdsList $Items | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($list.Count -eq 0) { return 'none' }
    if ($list.Count -le $Max) { return ($list -join ', ') }
    return (($list | Select-Object -First $Max) -join ', ') + " (+$($list.Count - $Max) more)"
}

function New-WdsFinding {
    param(
        [Parameter(Mandatory = $true)]$Findings,
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][ValidateSet('fail', 'warn', 'info')][string]$Severity,
        [Parameter(Mandatory = $true)][string]$Title,
        [AllowEmptyString()][string]$Detail = '',
        [AllowNull()]$Reference = $null,
        [AllowNull()]$CurrentValue = $null
    )
    [void]$Findings.Add([ordered]@{
            id        = $Id
            category  = $Category
            severity  = $Severity
            title     = $Title
            detail    = $Detail
            reference = $Reference
            current   = $CurrentValue
        })
}

function Get-WdsPendingFlagNames {
    param([AllowNull()]$Pending)
    $flags = @()
    if ($null -eq $Pending) { return $flags }
    if (Get-WdsField $Pending 'cbs_reboot_pending' $false) { $flags += 'CBS RebootPending' }
    if (Get-WdsField $Pending 'cbs_packages_pending' $false) { $flags += 'CBS PackagesPending' }
    if (Get-WdsField $Pending 'windows_update_reboot' $false) { $flags += 'Windows Update RebootRequired' }
    if (Get-WdsField $Pending 'pending_file_rename' $false) { $flags += 'PendingFileRenameOperations' }
    return $flags
}

function Get-WdsDriverIdentity {
    param([AllowNull()]$Item)
    $original = [string](Get-WdsField $Item 'original_file_name' '')
    $driver = [string](Get-WdsField $Item 'driver' '')
    $leaf = ''
    if ($original) {
        $parts = @($original -split '[\\/]' | Where-Object { $_ })
        if ($parts.Count -gt 0) { $leaf = $parts[$parts.Count - 1] }
    }
    if (-not $leaf) { $leaf = $driver }
    $provider = [string](Get-WdsField $Item 'provider_name' '')
    $class = [string](Get-WdsField $Item 'class_name' '')
    return ("{0}|{1}|{2}" -f $provider, $leaf, $class).ToLowerInvariant()
}

function Get-WdsAppIdentity {
    param([AllowNull()]$Item)
    $display = [string](Get-WdsField $Item 'display_name' '')
    if (-not [string]::IsNullOrWhiteSpace($display)) { return $display.ToLowerInvariant() }
    return ([string](Get-WdsField $Item 'package_name' '')).ToLowerInvariant()
}

function ConvertTo-WdsNormalizedUpdates {
    param([AllowNull()]$Items)
    $map = @{}
    foreach ($item in (Get-WdsList $Items)) {
        $name = [string](Get-WdsField $item 'name' '')
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $kb = [string](Get-WdsField $item 'kb' '')
        if (-not $kb) {
            $match = [regex]::Match($name, 'KB\d{6,7}', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if ($match.Success) { $kb = $match.Value.ToUpperInvariant() }
        }
        $map[$name.ToLowerInvariant()] = [ordered]@{
            name         = $name
            kb           = if ($kb) { $kb } else { $null }
            state        = [string](Get-WdsField $item 'state' '')
            release_type = [string](Get-WdsField $item 'release_type' '')
        }
    }
    return $map
}

function ConvertTo-WdsNormalizedStateMap {
    param([AllowNull()]$Items)
    $map = @{}
    foreach ($item in (Get-WdsList $Items)) {
        $name = [string](Get-WdsField $item 'name' '')
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $map[$name.ToLowerInvariant()] = [ordered]@{
            name  = $name
            state = [string](Get-WdsField $item 'state' '')
        }
    }
    return $map
}

function ConvertTo-WdsNormalizedDrivers {
    param([AllowNull()]$Items)
    $map = @{}
    foreach ($item in (Get-WdsList $Items)) {
        $key = Get-WdsDriverIdentity -Item $item
        if ([string]::IsNullOrWhiteSpace($key) -or $key -eq '||') { continue }
        $map[$key] = [ordered]@{
            key                = $key
            driver             = [string](Get-WdsField $item 'driver' '')
            original_file_name = [string](Get-WdsField $item 'original_file_name' '')
            provider_name      = [string](Get-WdsField $item 'provider_name' '')
            class_name         = [string](Get-WdsField $item 'class_name' '')
            version            = [string](Get-WdsField $item 'version' '')
            date               = [string](Get-WdsField $item 'date' '')
            boot_critical      = [bool](Get-WdsField $item 'boot_critical' $false)
            inbox              = [bool](Get-WdsField $item 'inbox' $false)
        }
    }
    return $map
}

function ConvertTo-WdsNormalizedApps {
    param([AllowNull()]$Items)
    $map = @{}
    foreach ($item in (Get-WdsList $Items)) {
        $key = Get-WdsAppIdentity -Item $item
        if ([string]::IsNullOrWhiteSpace($key)) { continue }
        $map[$key] = [ordered]@{
            key          = $key
            display_name = [string](Get-WdsField $item 'display_name' '')
            package_name = [string](Get-WdsField $item 'package_name' '')
            version      = [string](Get-WdsField $item 'version' '')
            architecture = [string](Get-WdsField $item 'architecture' '')
        }
    }
    return $map
}

function ConvertTo-WdsNormalizedServices {
    param([AllowNull()]$Items)
    $map = @{}
    foreach ($item in (Get-WdsList $Items)) {
        $name = [string](Get-WdsField $item 'name' '')
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $start = ConvertTo-WdsIntOrNull (Get-WdsField $item 'start')
        if ($null -eq $start) { $start = -1 }
        $map[$name.ToLowerInvariant()] = [ordered]@{
            name               = $name
            start              = $start
            start_mode         = [string](Get-WdsField $item 'start_mode' (Get-WdsOfflineServiceStartMode -Start $start))
            type               = ConvertTo-WdsIntOrNull (Get-WdsField $item 'type')
            kind               = [string](Get-WdsField $item 'kind' '')
            delayed_auto_start = [bool](Get-WdsField $item 'delayed_auto_start' $false)
            image_path         = [string](Get-WdsField $item 'image_path' '')
        }
    }
    return $map
}

function New-WdsValuePair {
    param([AllowNull()]$Reference, [AllowNull()]$Current)
    $changed = $false
    if ($null -eq $Reference -and $null -eq $Current) { $changed = $false }
    elseif ($null -eq $Reference -or $null -eq $Current) { $changed = $true }
    else { $changed = ([string]$Reference -ne [string]$Current) }
    return [ordered]@{ reference = $Reference; current = $Current; changed = $changed }
}

function Compare-WdsCorePair {
    param(
        [Parameter(Mandatory = $true)]$Reference,
        [Parameter(Mandatory = $true)]$Current,
        [Parameter(Mandatory = $true)]$Policy
    )

    $findings = New-Object System.Collections.ArrayList
    $changes = [ordered]@{}
    $refMetrics = Get-WdsSnapshotMetrics -Snapshot $Reference
    $curMetrics = Get-WdsSnapshotMetrics -Snapshot $Current

    $metrics = [ordered]@{}
    foreach ($key in $curMetrics.Keys) {
        $refValue = $refMetrics[$key]
        $curValue = $curMetrics[$key]
        $delta = $null
        if ($null -ne $refValue -and $null -ne $curValue) { $delta = [double]$curValue - [double]$refValue }
        $metrics[$key] = [ordered]@{
            current   = $curValue
            reference = $refValue
            delta     = $delta
            percent   = Get-WdsPercentChange -Reference $refValue -Current $curValue
        }
    }

    # ---------------- Identity / OS level ----------------
    $refBuild = [string](Get-WdsField $Reference 'windows.build' '')
    $curBuild = [string](Get-WdsField $Current 'windows.build' '')
    $refUbr = ConvertTo-WdsIntOrNull (Get-WdsField $Reference 'windows.ubr')
    $curUbr = ConvertTo-WdsIntOrNull (Get-WdsField $Current 'windows.ubr')
    $refBuildInt = ConvertTo-WdsIntOrNull $refBuild
    $curBuildInt = ConvertTo-WdsIntOrNull $curBuild
    $refDisplayVersion = [string](Get-WdsField $Reference 'windows.display_version' '')
    $curDisplayVersion = [string](Get-WdsField $Current 'windows.display_version' '')

    $changes.windows = [ordered]@{
        build           = New-WdsValuePair $refBuild $curBuild
        ubr             = New-WdsValuePair $refUbr $curUbr
        display_version = New-WdsValuePair $refDisplayVersion $curDisplayVersion
        product_name    = New-WdsValuePair (Get-WdsField $Reference 'windows.product_name') (Get-WdsField $Current 'windows.product_name')
        edition_id      = New-WdsValuePair (Get-WdsField $Reference 'windows.edition_id') (Get-WdsField $Current 'windows.edition_id')
        architecture    = New-WdsValuePair (Get-WdsField $Reference 'windows.architecture') (Get-WdsField $Current 'windows.architecture')
        image_state     = New-WdsValuePair (Get-WdsField $Reference 'windows.image_state') (Get-WdsField $Current 'windows.image_state')
    }

    $refArch = [string](Get-WdsField $Reference 'windows.architecture' '')
    $curArch = [string](Get-WdsField $Current 'windows.architecture' '')
    if ($refArch -and $curArch -and $refArch -ne $curArch) {
        New-WdsFinding -Findings $findings -Id 'identity.architecture_changed' -Category 'Identity' -Severity 'fail' -Title 'Image architecture changed' -Detail "Reference architecture is $refArch; current is $curArch. Check that the correct WIM and index were captured." -Reference $refArch -CurrentValue $curArch
    }
    $refEdition = [string](Get-WdsField $Reference 'windows.edition_id' '')
    $curEdition = [string](Get-WdsField $Current 'windows.edition_id' '')
    if ($refEdition -and $curEdition -and $refEdition -ne $curEdition) {
        New-WdsFinding -Findings $findings -Id 'identity.edition_changed' -Category 'Identity' -Severity 'fail' -Title 'Windows edition changed' -Detail "Edition changed from $refEdition to $curEdition. This is a different image SKU." -Reference $refEdition -CurrentValue $curEdition
    }
    $refProduct = [string](Get-WdsField $Reference 'windows.product_name' '')
    $curProduct = [string](Get-WdsField $Current 'windows.product_name' '')
    if ($refProduct -and $curProduct -and $refProduct -ne $curProduct) {
        $severity = if ($refEdition -and $curEdition -and $refEdition -ne $curEdition) { 'fail' } else { 'warn' }
        New-WdsFinding -Findings $findings -Id 'identity.product_changed' -Category 'Identity' -Severity $severity -Title 'Windows product name changed' -Detail "Product name changed from '$refProduct' to '$curProduct'." -Reference $refProduct -CurrentValue $curProduct
    }

    if ($refBuild -and $curBuild -and $refBuild -ne $curBuild) {
        if ($null -ne $refBuildInt -and $null -ne $curBuildInt -and $curBuildInt -lt $refBuildInt) {
            New-WdsFinding -Findings $findings -Id 'identity.build_decreased' -Category 'Identity' -Severity 'fail' -Title 'Windows build number went backwards' -Detail "Build changed from $($refBuild).$($refUbr) to $($curBuild).$($curUbr)." -Reference $refBuild -CurrentValue $curBuild
        } else {
            New-WdsFinding -Findings $findings -Id 'identity.build_changed' -Category 'Identity' -Severity 'warn' -Title 'Windows feature build changed' -Detail "Build changed from $($refBuild).$($refUbr) to $($curBuild).$($curUbr). Review intentionally and re-baseline if this is a planned Windows feature release." -Reference $refBuild -CurrentValue $curBuild
        }
    } elseif ($refBuild -and $curBuild -and $refBuild -eq $curBuild) {
        if ($null -ne $refUbr -and $null -ne $curUbr) {
            if ($curUbr -lt $refUbr) {
                New-WdsFinding -Findings $findings -Id 'identity.ubr_decreased' -Category 'Identity' -Severity 'fail' -Title 'OS update level went backwards' -Detail "Build $curBuild UBR changed from $refUbr to $curUbr." -Reference "$($refBuild).$($refUbr)" -CurrentValue "$($curBuild).$($curUbr)"
            } elseif ($curUbr -gt $refUbr) {
                New-WdsFinding -Findings $findings -Id 'identity.ubr_advanced' -Category 'Identity' -Severity 'info' -Title 'OS update level advanced' -Detail "Build changed from $($refBuild).$($refUbr) to $($curBuild).$($curUbr)." -Reference "$($refBuild).$($refUbr)" -CurrentValue "$($curBuild).$($curUbr)"
            }
        }
        if ($refDisplayVersion -and $curDisplayVersion -and $refDisplayVersion -ne $curDisplayVersion) {
            New-WdsFinding -Findings $findings -Id 'identity.display_version_changed' -Category 'Identity' -Severity 'info' -Title 'Windows display version changed' -Detail "DisplayVersion changed from $refDisplayVersion to $curDisplayVersion." -Reference $refDisplayVersion -CurrentValue $curDisplayVersion
        }
    }

    $refCaptureMode = [string](Get-WdsField $Reference 'source.mounted_from' '')
    $curCaptureMode = [string](Get-WdsField $Current 'source.mounted_from' '')
    $changes.capture_mode = New-WdsValuePair $refCaptureMode $curCaptureMode
    if ($refCaptureMode -and $curCaptureMode -and $refCaptureMode -ne $curCaptureMode) {
        New-WdsFinding -Findings $findings -Id 'identity.capture_mode_changed' -Category 'Identity' -Severity 'info' -Title 'Capture mode differs from the reference snapshot' -Detail "Reference was captured as '$refCaptureMode'; current was captured as '$curCaptureMode'. Some differences are expected between modes (ImageState, footprint, Users and WIM metadata), so treat mode-shaped findings with care and prefer like-for-like captures, or separate health stores, for strict gating." -Reference $refCaptureMode -CurrentValue $curCaptureMode
    }

    $refSha = [string](Get-WdsField $Reference 'source.wim_sha256' '')
    $curSha = [string](Get-WdsField $Current 'source.wim_sha256' '')
    $refSnapshotId = [string](Get-WdsField $Reference 'snapshot_id' '')
    $curSnapshotId = [string](Get-WdsField $Current 'snapshot_id' '')
    $sameSnapshot = ($refSnapshotId -and $curSnapshotId -and $refSnapshotId -eq $curSnapshotId)
    if (-not $sameSnapshot -and $refSha -and $curSha -and $refSha -eq $curSha) {
        New-WdsFinding -Findings $findings -Id 'identity.wim_identical' -Category 'Identity' -Severity 'info' -Title 'WIM file is byte-identical to the reference' -Detail "SHA256 $curSha" -Reference $refSha -CurrentValue $curSha
    }

    # ---------------- Readiness ----------------
    $refState = [string](Get-WdsField $Reference 'windows.image_state' '')
    $curState = [string](Get-WdsField $Current 'windows.image_state' '')
    $refExpectedStates = @(Get-WdsExpectedImageStates -Policy $Policy -Snapshot $Reference)
    $curExpectedStates = @(Get-WdsExpectedImageStates -Policy $Policy -Snapshot $Current)
    if ([string]::IsNullOrWhiteSpace($curState)) {
        if ($refState) {
            New-WdsFinding -Findings $findings -Id 'readiness.image_state_missing' -Category 'Readiness' -Severity 'warn' -Title 'Image setup state is missing in current snapshot' -Detail "Reference ImageState was $refState, but the current registry did not yield ImageState." -Reference $refState -CurrentValue $null
        }
    } else {
        $curExpected = $curExpectedStates -contains $curState
        $refExpected = ($refState -and ($refExpectedStates -contains $refState))
        if (-not $curExpected) {
            $severity = if ($refExpected) { 'fail' } else { 'warn' }
            New-WdsFinding -Findings $findings -Id 'readiness.image_state_unexpected' -Category 'Readiness' -Severity $severity -Title 'Image setup state is not an expected state' -Detail "Current ImageState is $curState; expected one of: $($curExpectedStates -join ', '). Reference was $refState." -Reference $refState -CurrentValue $curState
        } elseif ($refState -and $refState -ne $curState) {
            New-WdsFinding -Findings $findings -Id 'readiness.image_state_changed' -Category 'Readiness' -Severity 'info' -Title 'Image setup state changed between expected setup states' -Detail "ImageState changed from $refState to $curState." -Reference $refState -CurrentValue $curState
        }
    }

    $refPendingFlags = @(Get-WdsPendingFlagNames -Pending (Get-WdsField $Reference 'readiness.pending_reboot'))
    $curPendingFlags = @(Get-WdsPendingFlagNames -Pending (Get-WdsField $Current 'readiness.pending_reboot'))
    $changes.readiness = [ordered]@{
        image_state   = New-WdsValuePair $refState $curState
        pending_flags_reference = $refPendingFlags
        pending_flags_current   = $curPendingFlags
    }
    if ($curPendingFlags.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'readiness.pending_reboot' -Category 'Readiness' -Severity 'fail' -Title 'Pending reboot markers are present in the current image' -Detail ("Markers: {0}. Reference markers: {1}." -f ($curPendingFlags -join '; '), $(if ($refPendingFlags.Count -gt 0) { $refPendingFlags -join '; ' } else { 'none' })) -Reference $refPendingFlags -CurrentValue $curPendingFlags
    } elseif ($refPendingFlags.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'readiness.pending_reboot_cleared' -Category 'Readiness' -Severity 'info' -Title 'Pending reboot markers were cleared' -Detail ("Reference markers: {0}." -f ($refPendingFlags -join '; ')) -Reference $refPendingFlags -CurrentValue @()
    }

    $refUnattend = Get-WdsField $Reference 'readiness.unattend'
    $curUnattend = Get-WdsField $Current 'readiness.unattend'
    $refUnattendPresent = [bool](Get-WdsField $refUnattend 'present' $false)
    $curUnattendPresent = [bool](Get-WdsField $curUnattend 'present' $false)
    $refUnattendValid = [bool](Get-WdsField $refUnattend 'valid_xml' $false)
    $curUnattendValid = [bool](Get-WdsField $curUnattend 'valid_xml' $false)
    $refUnattendSha = [string](Get-WdsField $refUnattend 'sha256' '')
    $curUnattendSha = [string](Get-WdsField $curUnattend 'sha256' '')
    if ($curUnattendPresent -and -not $curUnattendValid) {
        New-WdsFinding -Findings $findings -Id 'readiness.unattend_invalid' -Category 'Readiness' -Severity 'fail' -Title 'unattend.xml is present but not valid XML' -Detail ("Path: {0}; {1}" -f (Get-WdsField $curUnattend 'relative_path' 'unknown'), (Get-WdsField $curUnattend 'error' '')) -Reference (Get-WdsField $refUnattend 'relative_path') -CurrentValue (Get-WdsField $curUnattend 'relative_path')
    } elseif ($refUnattendPresent -and $refUnattendValid -and -not $curUnattendPresent) {
        New-WdsFinding -Findings $findings -Id 'readiness.unattend_missing' -Category 'Readiness' -Severity 'fail' -Title 'unattend.xml was removed from the image' -Detail ("Reference answer file was {0} (valid XML); it is not present in the current image. WDS may supply one at deployment, but this is a change from baseline." -f (Get-WdsField $refUnattend 'relative_path' 'unknown')) -Reference (Get-WdsField $refUnattend 'relative_path') -CurrentValue 'absent'
    } elseif ($curUnattendPresent -and $curUnattendValid) {
        if (-not $refUnattendPresent) {
            New-WdsFinding -Findings $findings -Id 'readiness.unattend_added' -Category 'Readiness' -Severity 'info' -Title 'unattend.xml was added to the image' -Detail ("Path: {0}; passes: {1}" -f (Get-WdsField $curUnattend 'relative_path'), ((Get-WdsList (Get-WdsField $curUnattend 'passes')) -join ', ')) -Reference 'absent' -CurrentValue (Get-WdsField $curUnattend 'relative_path')
        } elseif ($refUnattendValid -and $refUnattendSha -and $curUnattendSha -and $refUnattendSha -ne $curUnattendSha) {
            $metaChanges = @()
            if ([string](Get-WdsField $refUnattend 'relative_path') -ne [string](Get-WdsField $curUnattend 'relative_path')) { $metaChanges += 'path' }
            if ((@(Get-WdsList (Get-WdsField $refUnattend 'passes')) -join ',') -ne (@(Get-WdsList (Get-WdsField $curUnattend 'passes')) -join ',')) { $metaChanges += 'passes' }
            if ([int](Get-WdsField $refUnattend 'run_synchronous_commands' 0) -ne [int](Get-WdsField $curUnattend 'run_synchronous_commands' 0)) { $metaChanges += 'RunSynchronousCommand count' }
            if ([bool](Get-WdsField $refUnattend 'autologon_configured' $false) -ne [bool](Get-WdsField $curUnattend 'autologon_configured' $false)) { $metaChanges += 'AutoLogon configured' }
            if ([bool](Get-WdsField $refUnattend 'product_key_configured' $false) -ne [bool](Get-WdsField $curUnattend 'product_key_configured' $false)) { $metaChanges += 'ProductKey configured' }
            if ([bool](Get-WdsField $refUnattend 'computer_name_configured' $false) -ne [bool](Get-WdsField $curUnattend 'computer_name_configured' $false)) { $metaChanges += 'ComputerName configured' }
            $detail = "unattend.xml content hash changed ({0} -> {1})." -f $refUnattendSha.Substring(0, [Math]::Min(12, $refUnattendSha.Length)), $curUnattendSha.Substring(0, [Math]::Min(12, $curUnattendSha.Length))
            if ($metaChanges.Count -gt 0) { $detail += " Metadata differences: $($metaChanges -join ', ')." }
            $detail += ' File contents are not stored in snapshots; review the answer file on the build machine.'
            New-WdsFinding -Findings $findings -Id 'readiness.unattend_changed' -Category 'Readiness' -Severity 'warn' -Title 'unattend.xml changed' -Detail $detail -Reference $refUnattendSha -CurrentValue $curUnattendSha
        }
    }

    $refSetup = Get-WdsField $Reference 'readiness.setup_complete'
    $curSetup = Get-WdsField $Current 'readiness.setup_complete'
    $refSetupPresent = [bool](Get-WdsField $refSetup 'present' $false)
    $curSetupPresent = [bool](Get-WdsField $curSetup 'present' $false)
    $refSetupSha = [string](Get-WdsField $refSetup 'sha256' '')
    $curSetupSha = [string](Get-WdsField $curSetup 'sha256' '')
    if ($refSetupPresent -and -not $curSetupPresent) {
        New-WdsFinding -Findings $findings -Id 'readiness.setup_complete_missing' -Category 'Readiness' -Severity 'warn' -Title 'SetupComplete script was removed' -Detail ("Reference script: {0}" -f (Get-WdsField $refSetup 'relative_path' 'unknown')) -Reference (Get-WdsField $refSetup 'relative_path') -CurrentValue 'absent'
    } elseif ($curSetupPresent -and -not $refSetupPresent) {
        New-WdsFinding -Findings $findings -Id 'readiness.setup_complete_added' -Category 'Readiness' -Severity 'info' -Title 'SetupComplete script was added' -Detail ("Path: {0}" -f (Get-WdsField $curSetup 'relative_path')) -Reference 'absent' -CurrentValue (Get-WdsField $curSetup 'relative_path')
    } elseif ($refSetupPresent -and $curSetupPresent -and $refSetupSha -and $curSetupSha -and $refSetupSha -ne $curSetupSha) {
        New-WdsFinding -Findings $findings -Id 'readiness.setup_complete_changed' -Category 'Readiness' -Severity 'info' -Title 'SetupComplete script changed' -Detail ("Path: {0}; SHA256 {1} -> {2}" -f (Get-WdsField $curSetup 'relative_path'), $refSetupSha.Substring(0, [Math]::Min(12, $refSetupSha.Length)), $curSetupSha.Substring(0, [Math]::Min(12, $curSetupSha.Length))) -Reference $refSetupSha -CurrentValue $curSetupSha
    }

    # Component store checks
    $refCheckStatus = [string](Get-WdsField $Reference 'component_store.check_health.status' 'NotChecked')
    $curCheckStatus = [string](Get-WdsField $Current 'component_store.check_health.status' 'NotChecked')
    $changes.component_store = [ordered]@{
        check_health = New-WdsValuePair $refCheckStatus $curCheckStatus
        scan_health  = New-WdsValuePair (Get-WdsField $Reference 'component_store.scan_health.status') (Get-WdsField $Current 'component_store.scan_health.status')
    }
    switch ($curCheckStatus) {
        'Unrepairable' {
            New-WdsFinding -Findings $findings -Id 'component_store.check_health' -Category 'Component store' -Severity 'fail' -Title 'Component store CheckHealth reports unrepairable corruption' -Detail (Get-WdsField $Current 'component_store.check_health.detail' '') -Reference $refCheckStatus -CurrentValue $curCheckStatus
        }
        'Repairable' {
            New-WdsFinding -Findings $findings -Id 'component_store.check_health' -Category 'Component store' -Severity 'warn' -Title 'Component store CheckHealth reports repairable corruption' -Detail (Get-WdsField $Current 'component_store.check_health.detail' '') -Reference $refCheckStatus -CurrentValue $curCheckStatus
        }
        'Unknown' {
            New-WdsFinding -Findings $findings -Id 'component_store.check_health' -Category 'Component store' -Severity 'warn' -Title 'Component store CheckHealth returned an unknown result' -Detail (Get-WdsField $Current 'component_store.check_health.detail' '') -Reference $refCheckStatus -CurrentValue $curCheckStatus
        }
        'Healthy' {
            if ($refCheckStatus -and $refCheckStatus -notin @('Healthy', 'NotChecked')) {
                New-WdsFinding -Findings $findings -Id 'component_store.check_health_improved' -Category 'Component store' -Severity 'info' -Title 'Component store CheckHealth improved' -Detail "CheckHealth changed from $refCheckStatus to Healthy." -Reference $refCheckStatus -CurrentValue $curCheckStatus
            }
        }
        default {
            if ($refCheckStatus -and $refCheckStatus -notin @('NotChecked', 'Unknown')) {
                New-WdsFinding -Findings $findings -Id 'component_store.check_health_not_run' -Category 'Component store' -Severity 'info' -Title 'Component store CheckHealth was not run for the current snapshot' -Detail "Reference status was $refCheckStatus; current status is $curCheckStatus." -Reference $refCheckStatus -CurrentValue $curCheckStatus
            }
        }
    }

    $refScanStatus = [string](Get-WdsField $Reference 'component_store.scan_health.status' 'NotChecked')
    $curScanRaw = Get-WdsField $Current 'component_store.scan_health'
    if ($null -eq $curScanRaw) {
        if ($refScanStatus -and $refScanStatus -notin @('NotChecked', 'Unknown')) {
            New-WdsFinding -Findings $findings -Id 'component_store.scan_health_not_run' -Category 'Component store' -Severity 'info' -Title 'Deep ScanHealth was not run for the current snapshot' -Detail "Reference ScanHealth status was $refScanStatus. Re-capture with -Deep for a like-for-like deep comparison." -Reference $refScanStatus -CurrentValue 'NotChecked'
        }
    } else {
        $curScanStatus = [string](Get-WdsField $curScanRaw 'status' 'Unknown')
        switch ($curScanStatus) {
            'Unrepairable' {
                New-WdsFinding -Findings $findings -Id 'component_store.scan_health' -Category 'Component store' -Severity 'fail' -Title 'Component store deep ScanHealth reports unrepairable corruption' -Detail (Get-WdsField $curScanRaw 'detail' '') -Reference $refScanStatus -CurrentValue $curScanStatus
            }
            'Repairable' {
                New-WdsFinding -Findings $findings -Id 'component_store.scan_health' -Category 'Component store' -Severity 'warn' -Title 'Component store deep ScanHealth reports repairable corruption' -Detail (Get-WdsField $curScanRaw 'detail' '') -Reference $refScanStatus -CurrentValue $curScanStatus
            }
            'Unknown' {
                New-WdsFinding -Findings $findings -Id 'component_store.scan_health' -Category 'Component store' -Severity 'warn' -Title 'Component store ScanHealth returned an unknown result' -Detail (Get-WdsField $curScanRaw 'detail' '') -Reference $refScanStatus -CurrentValue $curScanStatus
            }
            'Healthy' {
                if ($refScanStatus -and $refScanStatus -notin @('Healthy', 'NotChecked')) {
                    New-WdsFinding -Findings $findings -Id 'component_store.scan_health_improved' -Category 'Component store' -Severity 'info' -Title 'Component store deep ScanHealth improved' -Detail "ScanHealth changed from $refScanStatus to Healthy." -Reference $refScanStatus -CurrentValue $curScanStatus
                }
            }
        }
    }

    # Collection errors
    $refErrors = @(Get-WdsList (Get-WdsField $Reference 'collection.errors'))
    $curErrors = @(Get-WdsList (Get-WdsField $Current 'collection.errors'))
    if ($curErrors.Count -gt 0) {
        $sections = @($curErrors | ForEach-Object { [string](Get-WdsField $_ 'section' 'unknown') } | Sort-Object -Unique)
        $messages = @($curErrors | Select-Object -First 3 | ForEach-Object { '{0}: {1}' -f (Get-WdsField $_ 'section' 'unknown'), (Get-WdsField $_ 'message' '') })
        New-WdsFinding -Findings $findings -Id 'collection.errors' -Category 'Collection' -Severity 'warn' -Title 'Current snapshot has collection errors' -Detail ("{0} collector error(s) in: {1}. {2}" -f $curErrors.Count, ($sections -join ', '), ($messages -join ' | ')) -Reference $refErrors.Count -CurrentValue $curErrors.Count
    } elseif ($refErrors.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'collection.errors_resolved' -Category 'Collection' -Severity 'info' -Title 'Collection errors from the reference snapshot are no longer present' -Detail "Reference had $($refErrors.Count) collection error(s); current has none." -Reference $refErrors.Count -CurrentValue 0
    }

    # ---------------- Updates and packages ----------------
    $refUpdates = ConvertTo-WdsNormalizedUpdates -Items (Get-WdsField $Reference 'updates.items')
    $curUpdates = ConvertTo-WdsNormalizedUpdates -Items (Get-WdsField $Current 'updates.items')
    $addedUpdates = @()
    $removedUpdates = @()
    $changedUpdateStates = @()
    foreach ($key in @($curUpdates.Keys | Sort-Object)) {
        if (-not $refUpdates.ContainsKey($key)) { $addedUpdates += $curUpdates[$key] }
        elseif ($refUpdates[$key].state -ne $curUpdates[$key].state) {
            $changedUpdateStates += [ordered]@{ name = $curUpdates[$key].name; reference = $refUpdates[$key].state; current = $curUpdates[$key].state }
        }
    }
    foreach ($key in @($refUpdates.Keys | Sort-Object)) {
        if (-not $curUpdates.ContainsKey($key)) { $removedUpdates += $refUpdates[$key] }
    }
    $addedUpdateNames = @($addedUpdates | ForEach-Object { $_.name })
    $removedUpdateNames = @($removedUpdates | ForEach-Object { $_.name })
    $addedKbs = @($addedUpdates | Where-Object { $_.kb } | ForEach-Object { $_.kb } | Sort-Object -Unique)
    $removedKbs = @($removedUpdates | Where-Object { $_.kb } | ForEach-Object { $_.kb } | Sort-Object -Unique)
    $changes.updates = [ordered]@{
        reference_count = $refUpdates.Count
        current_count   = $curUpdates.Count
        added           = $addedUpdateNames
        removed         = $removedUpdateNames
        added_kbs       = $addedKbs
        removed_kbs     = $removedKbs
        state_changed   = $changedUpdateStates
    }
    if ($addedUpdates.Count -gt 0) {
        $labelList = if ($addedKbs.Count -gt 0) { $addedKbs } else { $addedUpdateNames }
        New-WdsFinding -Findings $findings -Id 'updates.added' -Category 'Updates' -Severity 'info' -Title 'Update packages added' -Detail ("{0} update package(s) added: {1}." -f $addedUpdates.Count, (Format-WdsPreviewList -Items $labelList -Max 10)) -Reference $refUpdates.Count -CurrentValue $curUpdates.Count
    }
    if ($removedUpdates.Count -gt 0) {
        $labelList = if ($removedKbs.Count -gt 0) { $removedKbs } else { $removedUpdateNames }
        if ($addedUpdates.Count -eq 0) {
            New-WdsFinding -Findings $findings -Id 'updates.removed_without_replacement' -Category 'Updates' -Severity 'fail' -Title 'Baseline updates are missing and no replacement updates were added' -Detail ("{0} reference update package(s) are absent: {1}." -f $removedUpdates.Count, (Format-WdsPreviewList -Items $labelList -Max 10)) -Reference $removedUpdateNames -CurrentValue @()
        } else {
            New-WdsFinding -Findings $findings -Id 'updates.removed_superseded' -Category 'Updates' -Severity 'info' -Title 'Reference update packages no longer present' -Detail ("{0} reference update package(s) are absent while {1} new update package(s) were added (likely superseded): {2}." -f $removedUpdates.Count, $addedUpdates.Count, (Format-WdsPreviewList -Items $labelList -Max 10)) -Reference $removedKbs -CurrentValue $addedKbs
        }
    }
    $pendingUpdateStates = @($curUpdates.Values | Where-Object { $_.state -match '(?i)pending|partially' })
    if ($pendingUpdateStates.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'updates.pending_state' -Category 'Updates' -Severity 'warn' -Title 'Update packages have pending or partial states' -Detail ("Packages: {0}." -f (Format-WdsPreviewList -Items @($pendingUpdateStates | ForEach-Object { '{0} ({1})' -f $_.name, $_.state }) -Max 8)) -CurrentValue @($pendingUpdateStates | ForEach-Object { $_.name })
    }

    $refPackages = @{}
    foreach ($pkg in (Get-WdsList (Get-WdsField $Reference 'packages.items'))) {
        $name = [string](Get-WdsField $pkg 'name' '')
        if ($name) { $refPackages[$name.ToLowerInvariant()] = [string](Get-WdsField $pkg 'state' '') }
    }
    $curPackages = @{}
    foreach ($pkg in (Get-WdsList (Get-WdsField $Current 'packages.items'))) {
        $name = [string](Get-WdsField $pkg 'name' '')
        if ($name) { $curPackages[$name.ToLowerInvariant()] = [string](Get-WdsField $pkg 'state' '') }
    }
    $pkgAdded = 0; $pkgRemoved = 0; $pkgStateChanged = 0
    foreach ($key in $curPackages.Keys) {
        if (-not $refPackages.ContainsKey($key)) { $pkgAdded++ }
        elseif ($refPackages[$key] -ne $curPackages[$key]) { $pkgStateChanged++ }
    }
    foreach ($key in $refPackages.Keys) { if (-not $curPackages.ContainsKey($key)) { $pkgRemoved++ } }
    $changes.packages = [ordered]@{
        reference_total   = $refPackages.Count
        current_total     = $curPackages.Count
        added_count       = $pkgAdded
        removed_count     = $pkgRemoved
        state_changed_count = $pkgStateChanged
    }

    # ---------------- Optional features ----------------
    $refFeatures = ConvertTo-WdsNormalizedStateMap -Items (Get-WdsField $Reference 'features.items')
    $curFeatures = ConvertTo-WdsNormalizedStateMap -Items (Get-WdsField $Current 'features.items')
    $enabledRemoved = @()
    $enabledAdded = @()
    $featureStateChanged = @()
    foreach ($key in $refFeatures.Keys) {
        $wasEnabled = $refFeatures[$key].state -match '^Enabled'
        $isThere = $curFeatures.ContainsKey($key)
        $isEnabled = $isThere -and ($curFeatures[$key].state -match '^Enabled')
        if ($wasEnabled -and -not $isEnabled) { $enabledRemoved += $refFeatures[$key].name }
        if ($isThere -and $refFeatures[$key].state -ne $curFeatures[$key].state -and -not ($wasEnabled -and -not $isEnabled)) {
            $featureStateChanged += [ordered]@{ name = $refFeatures[$key].name; reference = $refFeatures[$key].state; current = $curFeatures[$key].state }
        }
    }
    foreach ($key in $curFeatures.Keys) {
        $isEnabled = $curFeatures[$key].state -match '^Enabled'
        $wasThere = $refFeatures.ContainsKey($key)
        $wasEnabled = $wasThere -and ($refFeatures[$key].state -match '^Enabled')
        if ($isEnabled -and -not $wasEnabled) { $enabledAdded += $curFeatures[$key].name }
    }
    $enabledRemoved = @($enabledRemoved | Sort-Object -Unique)
    $enabledAdded = @($enabledAdded | Sort-Object -Unique)
    $protectedFeatures = @($Policy.protectedFeatures | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $protectedRemovedFeatures = @($enabledRemoved | Where-Object { $protectedFeatures -contains $_.ToLowerInvariant() })
    $otherRemovedFeatures = @($enabledRemoved | Where-Object { $protectedFeatures -notcontains $_.ToLowerInvariant() })
    $changes.features = [ordered]@{
        reference_enabled = @($refFeatures.Values | Where-Object { $_.state -match '^Enabled' }).Count
        current_enabled   = @($curFeatures.Values | Where-Object { $_.state -match '^Enabled' }).Count
        enabled_removed   = $enabledRemoved
        enabled_added     = $enabledAdded
        state_changed     = $featureStateChanged
    }
    if ($protectedRemovedFeatures.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'features.protected_disabled' -Category 'Optional features' -Severity 'fail' -Title 'Protected Windows optional feature was disabled or removed' -Detail ("Features: {0}." -f ($protectedRemovedFeatures -join ', ')) -Reference $protectedRemovedFeatures -CurrentValue @()
    }
    if ($otherRemovedFeatures.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'features.enabled_removed' -Category 'Optional features' -Severity 'warn' -Title 'Enabled optional features were disabled or removed' -Detail ("Features now disabled/absent: {0}." -f (Format-WdsPreviewList -Items $otherRemovedFeatures -Max 12)) -Reference $otherRemovedFeatures -CurrentValue @()
    }
    if ($enabledAdded.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'features.enabled_added' -Category 'Optional features' -Severity 'info' -Title 'Optional features were enabled' -Detail ("Features now enabled: {0}." -f (Format-WdsPreviewList -Items $enabledAdded -Max 12)) -Reference @() -CurrentValue $enabledAdded
    }

    # ---------------- Capabilities ----------------
    $refCaps = ConvertTo-WdsNormalizedStateMap -Items (Get-WdsField $Reference 'capabilities.items')
    $curCaps = ConvertTo-WdsNormalizedStateMap -Items (Get-WdsField $Current 'capabilities.items')
    $installedRemoved = @()
    $installedAdded = @()
    foreach ($key in $refCaps.Keys) {
        $wasInstalled = $refCaps[$key].state -match '^Installed'
        $isInstalled = $curCaps.ContainsKey($key) -and ($curCaps[$key].state -match '^Installed')
        if ($wasInstalled -and -not $isInstalled) { $installedRemoved += $refCaps[$key].name }
    }
    foreach ($key in $curCaps.Keys) {
        $isInstalled = $curCaps[$key].state -match '^Installed'
        $wasInstalled = $refCaps.ContainsKey($key) -and ($refCaps[$key].state -match '^Installed')
        if ($isInstalled -and -not $wasInstalled) { $installedAdded += $curCaps[$key].name }
    }
    $installedRemoved = @($installedRemoved | Sort-Object -Unique)
    $installedAdded = @($installedAdded | Sort-Object -Unique)
    $changes.capabilities = [ordered]@{
        reference_installed = @($refCaps.Values | Where-Object { $_.state -match '^Installed' }).Count
        current_installed   = @($curCaps.Values | Where-Object { $_.state -match '^Installed' }).Count
        installed_removed   = $installedRemoved
        installed_added     = $installedAdded
    }
    if ($installedRemoved.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'capabilities.installed_removed' -Category 'Capabilities' -Severity 'warn' -Title 'Installed Windows capabilities were removed' -Detail ("Capabilities no longer installed: {0}." -f (Format-WdsPreviewList -Items $installedRemoved -Max 12)) -Reference $installedRemoved -CurrentValue @()
    }
    if ($installedAdded.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'capabilities.installed_added' -Category 'Capabilities' -Severity 'info' -Title 'Windows capabilities were installed' -Detail ("Capabilities now installed: {0}." -f (Format-WdsPreviewList -Items $installedAdded -Max 12)) -Reference @() -CurrentValue $installedAdded
    }

    # ---------------- Third-party drivers ----------------
    $refDrivers = ConvertTo-WdsNormalizedDrivers -Items (Get-WdsField $Reference 'drivers.items')
    $curDrivers = ConvertTo-WdsNormalizedDrivers -Items (Get-WdsField $Current 'drivers.items')
    $driversAdded = @(); $driversRemoved = @(); $driversChanged = @()
    foreach ($key in @($curDrivers.Keys | Sort-Object)) {
        $cur = $curDrivers[$key]
        if ($cur.inbox) { continue }
        if (-not $refDrivers.ContainsKey($key)) { $driversAdded += $cur }
        else {
            $ref = $refDrivers[$key]
            if ($ref.inbox) { $driversAdded += $cur }
            elseif ($ref.version -ne $cur.version) {
                $driversChanged += [ordered]@{
                    key = $key; driver = $cur.driver; provider_name = $cur.provider_name; original_file_name = $cur.original_file_name
                    reference_version = $ref.version; current_version = $cur.version; boot_critical = [bool]($ref.boot_critical -or $cur.boot_critical)
                }
            }
        }
    }
    foreach ($key in @($refDrivers.Keys | Sort-Object)) {
        $ref = $refDrivers[$key]
        if ($ref.inbox) { continue }
        if (-not $curDrivers.ContainsKey($key)) { $driversRemoved += $ref }
        elseif ($curDrivers[$key].inbox) { $driversRemoved += $ref }
    }
    $changes.drivers = [ordered]@{
        third_party_reference_count = @($refDrivers.Values | Where-Object { -not $_.inbox }).Count
        third_party_current_count   = @($curDrivers.Values | Where-Object { -not $_.inbox }).Count
        added   = @($driversAdded | ForEach-Object { '{0} ({1})' -f $_.driver, $_.provider_name })
        removed = @($driversRemoved | ForEach-Object { '{0} ({1})' -f $_.driver, $_.provider_name })
        changed = @($driversChanged)
        added_items   = @($driversAdded)
        removed_items = @($driversRemoved)
    }
    $bootRemoved = @($driversRemoved | Where-Object { $_.boot_critical })
    $otherRemovedDrivers = @($driversRemoved | Where-Object { -not $_.boot_critical })
    if ($bootRemoved.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'drivers.removed_boot_critical' -Category 'Drivers' -Severity 'fail' -Title 'Boot-critical third-party drivers were removed' -Detail ("Drivers: {0}." -f (Format-WdsPreviewList -Items @($bootRemoved | ForEach-Object { '{0} ({1})' -f $_.driver, $_.provider_name }) -Max 10)) -Reference @($bootRemoved | ForEach-Object { $_.driver }) -CurrentValue @()
    }
    if ($otherRemovedDrivers.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'drivers.removed' -Category 'Drivers' -Severity 'warn' -Title 'Third-party drivers were removed' -Detail ("Drivers no longer present: {0}." -f (Format-WdsPreviewList -Items @($otherRemovedDrivers | ForEach-Object { '{0} ({1})' -f $_.driver, $_.provider_name }) -Max 10)) -Reference @($otherRemovedDrivers | ForEach-Object { $_.driver }) -CurrentValue @()
    }
    if ($driversAdded.Count -gt 0) {
        $warnAt = [double]$Policy.thresholds.driverIncreaseWarn
        $failAt = [double]$Policy.thresholds.driverIncreaseFail
        $severity = 'info'
        if ($failAt -gt 0 -and $driversAdded.Count -ge $failAt) { $severity = 'fail' }
        elseif ($warnAt -gt 0 -and $driversAdded.Count -ge $warnAt) { $severity = 'warn' }
        New-WdsFinding -Findings $findings -Id 'drivers.added' -Category 'Drivers' -Severity $severity -Title 'Third-party drivers were added' -Detail ("{0} driver(s) added: {1}." -f $driversAdded.Count, (Format-WdsPreviewList -Items @($driversAdded | ForEach-Object { '{0} ({1})' -f $_.driver, $_.provider_name }) -Max 10)) -Reference $refDrivers.Count -CurrentValue $curDrivers.Count
    }
    if ($driversChanged.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'drivers.changed' -Category 'Drivers' -Severity 'info' -Title 'Third-party driver versions changed' -Detail ("{0} driver(s) changed version: {1}." -f $driversChanged.Count, (Format-WdsPreviewList -Items @($driversChanged | ForEach-Object { '{0} {1} -> {2}' -f $_.driver, $_.reference_version, $_.current_version }) -Max 10)) -Reference @($driversChanged | ForEach-Object { $_.reference_version }) -CurrentValue @($driversChanged | ForEach-Object { $_.current_version })
    }

    # ---------------- Provisioned apps ----------------
    $refApps = ConvertTo-WdsNormalizedApps -Items (Get-WdsField $Reference 'provisioned_apps.items')
    $curApps = ConvertTo-WdsNormalizedApps -Items (Get-WdsField $Current 'provisioned_apps.items')
    $ignoredApps = @($Policy.ignoredProvisionedApps | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $appsAdded = @(); $appsIgnored = @(); $appsRemoved = @(); $appsChanged = @()
    foreach ($key in @($curApps.Keys | Sort-Object)) {
        $cur = $curApps[$key]
        if (-not $refApps.ContainsKey($key)) {
            if ($ignoredApps -contains $key) { $appsIgnored += $cur.display_name } else { $appsAdded += $cur }
        } elseif ($refApps[$key].version -ne $cur.version) {
            $appsChanged += [ordered]@{ display_name = $cur.display_name; reference_version = $refApps[$key].version; current_version = $cur.version }
        }
    }
    foreach ($key in @($refApps.Keys | Sort-Object)) {
        if (-not $curApps.ContainsKey($key)) { $appsRemoved += $refApps[$key] }
    }
    $appsAddedNames = @($appsAdded | ForEach-Object { $_.display_name })
    $appsRemovedNames = @($appsRemoved | ForEach-Object { $_.display_name })
    $changes.provisioned_apps = [ordered]@{
        reference_count = $refApps.Count
        current_count   = $curApps.Count
        added           = $appsAddedNames
        ignored_added   = $appsIgnored
        removed         = $appsRemovedNames
        version_changed = $appsChanged
    }
    if ($appsAdded.Count -gt 0) {
        $warnAt = [double]$Policy.thresholds.appIncreaseWarn
        $failAt = [double]$Policy.thresholds.appIncreaseFail
        $severity = 'info'
        if ($failAt -gt 0 -and $appsAdded.Count -ge $failAt) { $severity = 'fail' }
        elseif ($warnAt -gt 0 -and $appsAdded.Count -ge $warnAt) { $severity = 'warn' }
        New-WdsFinding -Findings $findings -Id 'apps.added' -Category 'Provisioned apps' -Severity $severity -Title 'New provisioned apps were added to the image' -Detail ("{0} app(s) added: {1}. Use ignoredProvisionedApps in the policy to suppress expected additions." -f $appsAdded.Count, (Format-WdsPreviewList -Items $appsAddedNames -Max 12)) -Reference $refApps.Count -CurrentValue $curApps.Count
    }
    if ($appsRemoved.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'apps.removed' -Category 'Provisioned apps' -Severity 'info' -Title 'Provisioned apps were removed' -Detail ("{0} app(s) removed: {1}." -f $appsRemoved.Count, (Format-WdsPreviewList -Items $appsRemovedNames -Max 12)) -Reference $appsRemovedNames -CurrentValue @()
    }
    if ($appsChanged.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'apps.version_changed' -Category 'Provisioned apps' -Severity 'info' -Title 'Provisioned app versions changed' -Detail ("{0} app version(s) changed: {1}." -f $appsChanged.Count, (Format-WdsPreviewList -Items @($appsChanged | ForEach-Object { '{0} {1} -> {2}' -f $_.display_name, $_.reference_version, $_.current_version }) -Max 10)) -Reference $appsChanged.Count -CurrentValue $appsChanged.Count
    }

    # ---------------- Services ----------------
    $refServices = ConvertTo-WdsNormalizedServices -Items (Get-WdsField $Reference 'services.items')
    $curServices = ConvertTo-WdsNormalizedServices -Items (Get-WdsField $Current 'services.items')
    $protectedServices = @($Policy.protectedServices | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $protectedRemovedSvc = @(); $protectedNewlyDisabled = @(); $protectedStillDisabled = @(); $protectedChanged = @()
    $removedNonProtected = @(); $addedServices = @(); $newlyDisabledNonProtected = @(); $reenabledNonProtected = @(); $otherStartChanged = @(); $otherMetaChanged = @()

    foreach ($key in @($refServices.Keys | Sort-Object)) {
        $ref = $refServices[$key]
        $isProtected = $protectedServices -contains $key
        if (-not $curServices.ContainsKey($key)) {
            if ($isProtected) { $protectedRemovedSvc += $ref.name } else { $removedNonProtected += $ref.name }
            continue
        }
        $cur = $curServices[$key]
        $changed = ($ref.start -ne $cur.start) -or ($ref.type -ne $cur.type) -or ($ref.kind -ne $cur.kind) -or ($ref.delayed_auto_start -ne $cur.delayed_auto_start)
        if ($isProtected) {
            if ($cur.start -eq 4 -and $ref.start -ne 4) { $protectedNewlyDisabled += $cur.name }
            elseif ($cur.start -eq 4 -and $ref.start -eq 4) { $protectedStillDisabled += $cur.name }
            elseif ($changed) {
                $protectedChanged += [ordered]@{ name = $cur.name; reference = '{0} ({1})' -f $ref.start_mode, $ref.start; current = '{0} ({1})' -f $cur.start_mode, $cur.start }
            }
        } else {
            if ($cur.start -ne $ref.start) {
                if ($cur.start -eq 4) { $newlyDisabledNonProtected += $cur.name }
                elseif ($ref.start -eq 4) { $reenabledNonProtected += $cur.name }
                else { $otherStartChanged += [ordered]@{ name = $cur.name; reference = $ref.start_mode; current = $cur.start_mode } }
            } elseif ($changed) {
                $otherMetaChanged += $cur.name
            }
        }
    }
    foreach ($key in @($curServices.Keys | Sort-Object)) {
        if ($refServices.ContainsKey($key)) { continue }
        $cur = $curServices[$key]
        $isProtected = $protectedServices -contains $key
        if ($isProtected -and $cur.start -eq 4) { $protectedNewlyDisabled += $cur.name }
        else { $addedServices += $cur.name }
    }
    $protectedRemovedSvc = @($protectedRemovedSvc | Sort-Object -Unique)
    $protectedNewlyDisabled = @($protectedNewlyDisabled | Sort-Object -Unique)
    $protectedStillDisabled = @($protectedStillDisabled | Sort-Object -Unique)
    $removedNonProtected = @($removedNonProtected | Sort-Object -Unique)
    $addedServices = @($addedServices | Sort-Object -Unique)
    $newlyDisabledNonProtected = @($newlyDisabledNonProtected | Sort-Object -Unique)
    $reenabledNonProtected = @($reenabledNonProtected | Sort-Object -Unique)
    $otherMetaChanged = @($otherMetaChanged | Sort-Object -Unique)

    $changes.services = [ordered]@{
        reference_total             = $refServices.Count
        current_total               = $curServices.Count
        reference_disabled_count    = @($refServices.Values | Where-Object { $_.start -eq 4 }).Count
        current_disabled_count      = @($curServices.Values | Where-Object { $_.start -eq 4 }).Count
        protected_removed           = $protectedRemovedSvc
        protected_newly_disabled    = $protectedNewlyDisabled
        protected_still_disabled    = $protectedStillDisabled
        protected_changed           = $protectedChanged
        added                       = $addedServices
        removed_non_protected       = $removedNonProtected
        newly_disabled_non_protected = $newlyDisabledNonProtected
        reenabled_non_protected     = $reenabledNonProtected
        other_start_changed         = $otherStartChanged
        other_metadata_changed      = $otherMetaChanged
    }

    if ($protectedRemovedSvc.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'services.protected_removed' -Category 'Services' -Severity 'fail' -Title 'Protected services were removed from the image' -Detail ("Services absent: {0}." -f ($protectedRemovedSvc -join ', ')) -Reference $protectedRemovedSvc -CurrentValue @()
    }
    if ($protectedNewlyDisabled.Count -gt 0 -or $protectedStillDisabled.Count -gt 0) {
        $severity = if ($protectedNewlyDisabled.Count -gt 0) { 'fail' } else { 'warn' }
        $parts = @()
        if ($protectedNewlyDisabled.Count -gt 0) { $parts += "newly disabled: $($protectedNewlyDisabled -join ', ')" }
        if ($protectedStillDisabled.Count -gt 0) { $parts += "already disabled in reference: $($protectedStillDisabled -join ', ')" }
        New-WdsFinding -Findings $findings -Id 'services.protected_disabled' -Category 'Services' -Severity $severity -Title 'Protected services are disabled' -Detail (($parts -join '; ') + '. Adjust protectedServices in the policy if this is intentional.') -Reference $protectedStillDisabled -CurrentValue @($protectedNewlyDisabled + $protectedStillDisabled)
    }
    if ($protectedChanged.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'services.protected_changed' -Category 'Services' -Severity 'warn' -Title 'Protected service configuration changed' -Detail ("Changes: {0}." -f (Format-WdsPreviewList -Items @($protectedChanged | ForEach-Object { '{0}: {1} -> {2}' -f $_.name, $_.reference, $_.current }) -Max 10)) -Reference @($protectedChanged | ForEach-Object { $_.reference }) -CurrentValue @($protectedChanged | ForEach-Object { $_.current })
    }
    if ($removedNonProtected.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'services.removed' -Category 'Services' -Severity 'warn' -Title 'Services present in the reference were removed' -Detail ("{0} service(s) removed: {1}." -f $removedNonProtected.Count, (Format-WdsPreviewList -Items $removedNonProtected -Max 12)) -Reference $removedNonProtected -CurrentValue @()
    }
    if ($newlyDisabledNonProtected.Count -gt 0) {
        $warnAt = [double]$Policy.thresholds.disabledServiceIncreaseWarn
        $failAt = [double]$Policy.thresholds.disabledServiceIncreaseFail
        $severity = 'info'
        if ($failAt -gt 0 -and $newlyDisabledNonProtected.Count -ge $failAt) { $severity = 'fail' }
        elseif ($warnAt -gt 0 -and $newlyDisabledNonProtected.Count -ge $warnAt) { $severity = 'warn' }
        New-WdsFinding -Findings $findings -Id 'services.disabled_increase' -Category 'Services' -Severity $severity -Title 'Additional non-protected services were disabled' -Detail ("{0} service(s) newly disabled: {1}." -f $newlyDisabledNonProtected.Count, (Format-WdsPreviewList -Items $newlyDisabledNonProtected -Max 12)) -Reference $changes.services.reference_disabled_count -CurrentValue $changes.services.current_disabled_count
    }
    $nonDisabledSvcChanges = @()
    if ($reenabledNonProtected.Count -gt 0) { $nonDisabledSvcChanges += "re-enabled: $($reenabledNonProtected -join ', ')" }
    if ($otherStartChanged.Count -gt 0) { $nonDisabledSvcChanges += "start mode changed: $(Format-WdsPreviewList -Items @($otherStartChanged | ForEach-Object { '{0} {1}->{2}' -f $_.name, $_.reference, $_.current }) -Max 8)" }
    if ($otherMetaChanged.Count -gt 0) { $nonDisabledSvcChanges += "type/trigger metadata changed: $(Format-WdsPreviewList -Items $otherMetaChanged -Max 8)" }
    if ($nonDisabledSvcChanges.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'services.changed' -Category 'Services' -Severity 'info' -Title 'Non-disabled service configuration changed' -Detail (($nonDisabledSvcChanges -join '; ') + '.') -Reference $refServices.Count -CurrentValue $curServices.Count
    }
    if ($addedServices.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'services.added' -Category 'Services' -Severity 'info' -Title 'New services were registered in the image' -Detail ("{0} service(s) added: {1}." -f $addedServices.Count, (Format-WdsPreviewList -Items $addedServices -Max 12)) -Reference $refServices.Count -CurrentValue $curServices.Count
    }

    # ---------------- Key component versions ----------------
    $refComp = Get-WdsField $Reference 'key_components'
    $curComp = Get-WdsField $Current 'key_components'
    $protectedComponents = @($Policy.protectedKeyComponents | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $compRemoved = @(); $compProtectedRemoved = @(); $compAdded = @(); $compChanged = @()
    $refCompMap = @{}; $curCompMap = @{}
    if ($null -ne $refComp) { foreach ($p in $refComp.PSObject.Properties) { if ($null -ne $p.Value -and [string]$p.Value -ne '') { $refCompMap[$p.Name.ToLowerInvariant()] = [ordered]@{ name = $p.Name; value = [string]$p.Value } } } }
    if ($null -ne $curComp) { foreach ($p in $curComp.PSObject.Properties) { if ($null -ne $p.Value -and [string]$p.Value -ne '') { $curCompMap[$p.Name.ToLowerInvariant()] = [ordered]@{ name = $p.Name; value = [string]$p.Value } } } }
    if ($refComp -is [System.Collections.IDictionary]) {
        $refCompMap = @{}
        foreach ($name in $refComp.Keys) { $val = $refComp[$name]; if ($null -ne $val -and [string]$val -ne '') { $refCompMap[([string]$name).ToLowerInvariant()] = [ordered]@{ name = [string]$name; value = [string]$val } } }
    }
    if ($curComp -is [System.Collections.IDictionary]) {
        $curCompMap = @{}
        foreach ($name in $curComp.Keys) { $val = $curComp[$name]; if ($null -ne $val -and [string]$val -ne '') { $curCompMap[([string]$name).ToLowerInvariant()] = [ordered]@{ name = [string]$name; value = [string]$val } } }
    }
    foreach ($key in @($refCompMap.Keys | Sort-Object)) {
        $ref = $refCompMap[$key]
        if (-not $curCompMap.ContainsKey($key)) {
            if ($protectedComponents -contains $key) { $compProtectedRemoved += $ref.name } else { $compRemoved += $ref.name }
        } elseif ($ref.value -ne $curCompMap[$key].value) {
            $compChanged += [ordered]@{ name = $ref.name; reference = $ref.value; current = $curCompMap[$key].value }
        }
    }
    foreach ($key in @($curCompMap.Keys | Sort-Object)) {
        if (-not $refCompMap.ContainsKey($key)) { $compAdded += $curCompMap[$key].name }
    }
    $changes.key_components = [ordered]@{
        removed             = @($compRemoved + $compProtectedRemoved | Sort-Object -Unique)
        protected_removed   = $compProtectedRemoved
        added               = $compAdded
        changed             = $compChanged
    }
    if ($compProtectedRemoved.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'components.protected_missing' -Category 'Key components' -Severity 'fail' -Title 'Protected key component is missing from the current image' -Detail ("Components missing: {0}." -f ($compProtectedRemoved -join ', ')) -Reference $compProtectedRemoved -CurrentValue @()
    }
    if ($compRemoved.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'components.missing' -Category 'Key components' -Severity 'warn' -Title 'Key component version could not be found in the current image' -Detail ("Components with no detected version: {0}." -f ($compRemoved -join ', ')) -Reference $compRemoved -CurrentValue @()
    }
    if ($compChanged.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'components.changed' -Category 'Key components' -Severity 'info' -Title 'Key component versions changed' -Detail ("{0} component(s) changed: {1}." -f $compChanged.Count, (Format-WdsPreviewList -Items @($compChanged | ForEach-Object { '{0} {1} -> {2}' -f $_.name, $_.reference, $_.current }) -Max 10)) -Reference @($compChanged | ForEach-Object { $_.reference }) -CurrentValue @($compChanged | ForEach-Object { $_.current })
    }
    if ($compAdded.Count -gt 0) {
        New-WdsFinding -Findings $findings -Id 'components.added' -Category 'Key components' -Severity 'info' -Title 'Key components now detected that were absent in the reference' -Detail ("Components: {0}." -f ($compAdded -join ', ')) -Reference @() -CurrentValue $compAdded
    }

    # ---------------- Footprint ----------------
    $footprintChanges = [ordered]@{ scanned_reference = [bool](Get-WdsField $Reference 'footprint.scanned' $false); scanned_current = [bool](Get-WdsField $Current 'footprint.scanned' $false); directories = [ordered]@{} }
    $refDirNames = @()
    $curDirObj = Get-WdsField $Current 'footprint.directories'
    $refDirObj = Get-WdsField $Reference 'footprint.directories'
    if ($refDirObj -is [System.Collections.IDictionary]) { $refDirNames += @($refDirObj.Keys | ForEach-Object { [string]$_ }) }
    elseif ($null -ne $refDirObj) { $refDirNames += @($refDirObj.PSObject.Properties | ForEach-Object { $_.Name }) }
    if ($curDirObj -is [System.Collections.IDictionary]) { $refDirNames += @($curDirObj.Keys | ForEach-Object { [string]$_ }) }
    elseif ($null -ne $curDirObj) { $refDirNames += @($curDirObj.PSObject.Properties | ForEach-Object { $_.Name }) }
    foreach ($dirName in @($refDirNames | Sort-Object -Unique)) {
        $refBytes = Get-WdsFootprintDirectoryBytes -Snapshot $Reference -Directory $dirName
        $curBytes = Get-WdsFootprintDirectoryBytes -Snapshot $Current -Directory $dirName
        $delta = $null
        if ($null -ne $refBytes -and $null -ne $curBytes) { $delta = [long]$curBytes - [long]$refBytes }
        $footprintChanges.directories[$dirName] = [ordered]@{
            reference_bytes = $refBytes
            current_bytes   = $curBytes
            delta_bytes     = $delta
            percent         = Get-WdsPercentChange -Reference $refBytes -Current $curBytes
        }
    }
    $changes.footprint = $footprintChanges

    $refWim = Get-WdsField $Reference 'source.wim_size_bytes'
    $curWim = Get-WdsField $Current 'source.wim_size_bytes'
    $wimPct = Get-WdsPercentChange -Reference $refWim -Current $curWim
    if ($null -ne $wimPct -and $wimPct -gt 0) {
        $warnAt = [double]$Policy.thresholds.wimGrowthWarnPercent
        $failAt = [double]$Policy.thresholds.wimGrowthFailPercent
        $severity = 'info'
        if ($failAt -ge 0 -and $wimPct -ge $failAt) { $severity = 'fail' }
        elseif ($warnAt -ge 0 -and $wimPct -ge $warnAt) { $severity = 'warn' }
        New-WdsFinding -Findings $findings -Id 'footprint.wim_growth' -Category 'Footprint' -Severity $severity -Title 'WIM file grew against the reference' -Detail ("WIM size grew {0} ({1} -> {2}); policy warn {3}% / fail {4}%." -f (Format-WdsPercent $wimPct), (Format-WdsBytes -Bytes $refWim), (Format-WdsBytes -Bytes $curWim), $warnAt, $failAt) -Reference (Format-WdsBytes -Bytes $refWim) -CurrentValue (Format-WdsBytes -Bytes $curWim)
    } elseif ($null -ne $wimPct -and $wimPct -lt 0) {
        New-WdsFinding -Findings $findings -Id 'footprint.wim_shrank' -Category 'Footprint' -Severity 'info' -Title 'WIM file shrank against the reference' -Detail ("WIM size changed {0} ({1} -> {2})." -f (Format-WdsPercent $wimPct), (Format-WdsBytes -Bytes $refWim), (Format-WdsBytes -Bytes $curWim)) -Reference (Format-WdsBytes -Bytes $refWim) -CurrentValue (Format-WdsBytes -Bytes $curWim)
    }

    $refImage = Get-WdsField $Reference 'source.image_size_bytes'
    $curImage = Get-WdsField $Current 'source.image_size_bytes'
    $imagePct = Get-WdsPercentChange -Reference $refImage -Current $curImage
    if ($null -ne $imagePct -and $imagePct -gt 0) {
        $warnAt = [double]$Policy.thresholds.imageGrowthWarnPercent
        $failAt = [double]$Policy.thresholds.imageGrowthFailPercent
        $severity = 'info'
        if ($failAt -ge 0 -and $imagePct -ge $failAt) { $severity = 'fail' }
        elseif ($warnAt -ge 0 -and $imagePct -ge $warnAt) { $severity = 'warn' }
        New-WdsFinding -Findings $findings -Id 'footprint.image_growth' -Category 'Footprint' -Severity $severity -Title 'Uncompressed image size grew against the reference' -Detail ("Image size grew {0} ({1} -> {2}); policy warn {3}% / fail {4}%." -f (Format-WdsPercent $imagePct), (Format-WdsBytes -Bytes $refImage), (Format-WdsBytes -Bytes $curImage), $warnAt, $failAt) -Reference (Format-WdsBytes -Bytes $refImage) -CurrentValue (Format-WdsBytes -Bytes $curImage)
    } elseif ($null -ne $imagePct -and $imagePct -lt 0) {
        New-WdsFinding -Findings $findings -Id 'footprint.image_shrank' -Category 'Footprint' -Severity 'info' -Title 'Uncompressed image size shrank against the reference' -Detail ("Image size changed {0} ({1} -> {2})." -f (Format-WdsPercent $imagePct), (Format-WdsBytes -Bytes $refImage), (Format-WdsBytes -Bytes $curImage)) -Reference (Format-WdsBytes -Bytes $refImage) -CurrentValue (Format-WdsBytes -Bytes $curImage)
    }

    $watched = $Policy.thresholds.watchedDirectoryGrowthPercent
    if ($null -ne $watched -and $watched -is [System.Collections.IDictionary]) {
        foreach ($dirName in $watched.Keys) {
            $limit = [double]$watched[$dirName]
            $refBytes = Get-WdsFootprintDirectoryBytes -Snapshot $Reference -Directory $dirName
            $curBytes = Get-WdsFootprintDirectoryBytes -Snapshot $Current -Directory $dirName
            $pct = Get-WdsPercentChange -Reference $refBytes -Current $curBytes
            if ($null -ne $pct -and $pct -gt 0 -and $pct -ge $limit) {
                New-WdsFinding -Findings $findings -Id 'footprint.directory_growth' -Category 'Footprint' -Severity 'warn' -Title "Watched directory grew beyond the policy threshold: $dirName" -Detail ("{0} grew {1} ({2} -> {3}); policy threshold {4}%." -f $dirName, (Format-WdsPercent $pct), (Format-WdsBytes -Bytes $refBytes), (Format-WdsBytes -Bytes $curBytes), $limit) -Reference (Format-WdsBytes -Bytes $refBytes) -CurrentValue (Format-WdsBytes -Bytes $curBytes)
            }
        }
    }
    $curTemp = Get-WdsFootprintDirectoryBytes -Snapshot $Current -Directory 'Windows\Temp'
    $tempLimit = [double]$Policy.thresholds.tempDirectoryWarnBytes
    if ($null -ne $curTemp -and [double]$curTemp -gt $tempLimit) {
        New-WdsFinding -Findings $findings -Id 'footprint.temp_directory' -Category 'Footprint' -Severity 'warn' -Title 'Windows\Temp exceeds the policy size limit' -Detail ("{0} vs limit {1}." -f (Format-WdsBytes -Bytes $curTemp), (Format-WdsBytes -Bytes $tempLimit)) -Reference (Format-WdsBytes -Bytes (Get-WdsFootprintDirectoryBytes -Snapshot $Reference -Directory 'Windows\Temp')) -CurrentValue (Format-WdsBytes -Bytes $curTemp)
    }

    # Absolute capture-readiness limits (not just drift vs the reference):
    # caches, reclaimable component-store packages, leftover profiles and a
    # baked-in WSUS client ID are cloned to every deployed machine, so they
    # gate even when the baseline had them too.
    $cacheResult = Get-WdsCacheDirectoryBreaches -Snapshot $Current -Policy $Policy
    foreach ($breach in @($cacheResult.breaches)) {
        New-WdsFinding -Findings $findings -Id 'footprint.cache_directory' -Category 'Footprint' -Severity 'warn' -Title ("Dumpable cache/setup leftovers over policy limit: {0}" -f $breach.directory) -Detail ("{0} vs limit {1}. Clear before capture if this is cache or setup leftovers." -f (Format-WdsBytes -Bytes $breach.bytes), (Format-WdsBytes -Bytes $breach.limit_bytes)) -Reference (Format-WdsBytes -Bytes (Get-WdsFootprintDirectoryBytes -Snapshot $Reference -Directory $breach.directory)) -CurrentValue (Format-WdsBytes -Bytes $breach.bytes)
    }
    $curAnalysis = Get-WdsField $Current 'component_store.analysis'
    if ($null -ne $curAnalysis -and (Get-WdsField $curAnalysis 'cleanup_recommended') -eq $true) {
        New-WdsFinding -Findings $findings -Id 'component_store.cleanup_recommended' -Category 'Component store' -Severity 'warn' -Title 'DISM recommends component store cleanup before capture' -Detail ("Reclaimable packages: {0}; cache/temporary: {1}; backups/disabled features: {2}; last cleanup: {3}." -f (Get-WdsField $curAnalysis 'reclaimable_packages'), (Format-WdsBytes -Bytes (Get-WdsField $curAnalysis 'cache_temporary_bytes')), (Format-WdsBytes -Bytes (Get-WdsField $curAnalysis 'backups_disabled_features_bytes')), (Get-WdsField $curAnalysis 'date_last_cleanup')) -Reference (Get-WdsField $Reference 'component_store.analysis.reclaimable_packages') -CurrentValue (Get-WdsField $curAnalysis 'reclaimable_packages')
    }
    $curProfileCount = Get-WdsField $Current 'footprint.user_profiles.count'
    if ($null -ne $curProfileCount -and [double]$curProfileCount -gt [double]$Policy.thresholds.userProfileCountWarn) {
        New-WdsFinding -Findings $findings -Id 'footprint.user_profiles' -Category 'Footprint' -Severity 'warn' -Title 'More user profiles than expected in a golden image' -Detail ("{0} non-default profiles vs policy limit {1}. Leftover build profiles are cloned to every machine." -f $curProfileCount, $Policy.thresholds.userProfileCountWarn) -Reference (Get-WdsField $Reference 'footprint.user_profiles.count') -CurrentValue $curProfileCount
    }
    if ([bool](Get-WdsField $Current 'readiness.clone_identity.wsus_client_id_present' $false)) {
        New-WdsFinding -Findings $findings -Id 'readiness.wsus_client_id' -Category 'Readiness' -Severity 'warn' -Title 'WSUS client ID is present and would be cloned' -Detail 'Delete SusClientId and SusClientIdValidation before capture so each clone registers as its own WSUS client; sysprep /generalize does not reset it.' -Reference ([bool](Get-WdsField $Reference 'readiness.clone_identity.wsus_client_id_present' $false)) -CurrentValue $true
    }

    $sortedFindings = @($findings | Sort-Object -Property @{ Expression = { switch ($_.severity) { 'fail' { 0 } 'warn' { 1 } 'info' { 2 } default { 3 } } } }, @{ Expression = { $_.category } })
    $counts = Get-WdsFindingCounts -Findings $sortedFindings
    $result = Get-WdsResultFromFindings -Findings $sortedFindings

    return [ordered]@{
        summary  = [ordered]@{ result = $result; counts = $counts }
        metrics  = $metrics
        findings = $sortedFindings
        changes  = $changes
    }
}

function Compare-WdsImageHealthSnapshot {
    <#
    .SYNOPSIS
    Compares a baseline snapshot and an optional previous snapshot against the current snapshot.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$BaselineSnapshot,
        [Parameter(Mandatory = $true)]$CurrentSnapshot,
        [AllowNull()]$PreviousSnapshot,
        [AllowNull()]$Policy
    )
    if ($null -eq $Policy) { $Policy = Get-WdsImageHealthPolicy }
    foreach ($snapshot in @($BaselineSnapshot, $CurrentSnapshot)) {
        $schema = [string](Get-WdsField $snapshot 'schema' '')
        if ($schema -ne $script:WdsHealthSchema) { throw "Unsupported snapshot schema '$schema' (expected $($script:WdsHealthSchema))." }
    }
    if ($null -ne $PreviousSnapshot) {
        $prevSchema = [string](Get-WdsField $PreviousSnapshot 'schema' '')
        if ($prevSchema -ne $script:WdsHealthSchema) { throw "Unsupported previous snapshot schema '$prevSchema' (expected $($script:WdsHealthSchema))." }
    }

    $baselinePair = Compare-WdsCorePair -Reference $BaselineSnapshot -Current $CurrentSnapshot -Policy $Policy
    $previousPair = $null
    $previousRef = $null
    if ($null -ne $PreviousSnapshot) {
        $prevId = [string](Get-WdsField $PreviousSnapshot 'snapshot_id' '')
        $baseId = [string](Get-WdsField $BaselineSnapshot 'snapshot_id' '')
        $curId = [string](Get-WdsField $CurrentSnapshot 'snapshot_id' '')
        if ($prevId -and $prevId -ne $baseId -and $prevId -ne $curId) {
            $previousPair = Compare-WdsCorePair -Reference $PreviousSnapshot -Current $CurrentSnapshot -Policy $Policy
            $previousRef = Get-WdsSnapshotReference -Snapshot $PreviousSnapshot
        }
    }

    $effectivePolicy = [ordered]@{
        schema                 = $Policy.schema
        source                 = $Policy.source
        thresholds             = $Policy.thresholds
        expectedImageStates    = @($Policy.expectedImageStates)
        expectedOnlineImageStates = @(Get-WdsList (Get-WdsField $Policy 'expectedOnlineImageStates'))
        protectedServices      = @($Policy.protectedServices)
        protectedFeatures      = @($Policy.protectedFeatures)
        ignoredProvisionedApps = @($Policy.ignoredProvisionedApps)
        protectedKeyComponents = @($Policy.protectedKeyComponents)
    }

    $comparison = [ordered]@{
        schema           = $script:WdsHealthComparisonSchema
        generated_utc    = Get-WdsUtcTimestamp
        tool             = [ordered]@{ name = $script:WdsHealthToolName; version = $script:WdsHealthVersion }
        policy           = $effectivePolicy
        baseline         = Get-WdsSnapshotReference -Snapshot $BaselineSnapshot
        previous         = $previousRef
        current          = Get-WdsSnapshotReference -Snapshot $CurrentSnapshot
        summary          = [ordered]@{
            result          = $baselinePair.summary.result
            counts          = $baselinePair.summary.counts
            exit_code       = if ($baselinePair.summary.result -eq 'fail') { 2 } else { 0 }
            previous_result = if ($null -ne $previousPair) { $previousPair.summary.result } else { $null }
            previous_counts = if ($null -ne $previousPair) { $previousPair.summary.counts } else { $null }
        }
        metrics          = $baselinePair.metrics
        findings         = $baselinePair.findings
        changes          = $baselinePair.changes
        previous_comparison = if ($null -ne $previousPair) {
            [ordered]@{
                summary  = $previousPair.summary
                metrics  = $previousPair.metrics
                findings = $previousPair.findings
                changes  = $previousPair.changes
            }
        } else { $null }
    }
    return $comparison
}
