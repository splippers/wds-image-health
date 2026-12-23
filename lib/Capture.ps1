# Read-only capture/inspection of a Windows image or live system. Nothing here modifies the source.

function Get-WdsFileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
}

function ConvertTo-WdsBool {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return $Value }
    $text = [string]$Value
    return ($text -match '^(?i:true|yes|1)$')
}

function ConvertTo-WdsIntOrNull {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $null }
    try { return [int]$Value } catch { return $null }
}

function ConvertTo-WdsScalarOrNull {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [uint32] -or $Value -is [uint64]) { return [long]$Value }
    if ($Value -is [string] -or $Value -is [bool]) { return [string]$Value }
    return [string]$Value
}

function Format-WdsIsoDate {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture) }
    return [string]$Value
}

function ConvertTo-WdsOnlineArchitecture {
    param([AllowNull()][string]$Architecture)
    if ([string]::IsNullOrWhiteSpace($Architecture)) { return $null }
    $value = $Architecture.Trim()
    switch -Regex ($value) {
        '^(?i:AMD64|x64)$' { return 'x64' }
        '^(?i:ARM64)$' { return 'arm64' }
        '^(?i:x86)$' { return 'x86' }
        '^(?i:IA64)$' { return 'ia64' }
        default { return $value }
    }
}

function Get-WdsOnlineDriveInfo {
    param([AllowNull()][string]$SystemDrive)
    $result = [ordered]@{
        system_drive = $null
        total_bytes  = $null
        free_bytes   = $null
        used_bytes   = $null
    }
    if ([string]::IsNullOrWhiteSpace($SystemDrive)) { return $result }
    $driveText = $SystemDrive.Trim().TrimEnd('\')
    $result.system_drive = $driveText
    try {
        $letter = $driveText.TrimEnd(':')
        $info = New-Object System.IO.DriveInfo -ArgumentList $letter
        if ($info.IsReady) {
            $result.total_bytes = [long]$info.TotalSize
            $result.free_bytes = [long]$info.AvailableFreeSpace
            $result.used_bytes = [long]($info.TotalSize - $info.AvailableFreeSpace)
        }
    } catch {
        # Drive statistics are optional metadata.
    }
    return $result
}

function Get-WdsRegistryValue {
    param(
        [Parameter(Mandatory = $true)][string]$RootName,
        [AllowEmptyString()][string]$SubKey,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()]$Default = $null
    )
    $key = $null
    try {
        if (-not $RootName) { return $Default }
        $path = $RootName
        if ($SubKey) { $path = $RootName + '\' + $SubKey }
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($path, $false)
        if ($null -eq $key) { return $Default }
        $value = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($null -eq $value) { return $Default }
        return $value
    } catch {
        return $Default
    } finally {
        if ($null -ne $key) { $key.Close() }
    }
}

function Test-WdsRegistryKey {
    param(
        [Parameter(Mandatory = $true)][string]$RootName,
        [AllowEmptyString()][string]$SubKey
    )
    $key = $null
    try {
        if (-not $RootName) { return $false }
        $path = $RootName
        if ($SubKey) { $path = $RootName + '\' + $SubKey }
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($path, $false)
        return ($null -ne $key)
    } catch {
        return $false
    } finally {
        if ($null -ne $key) { $key.Close() }
    }
}

function Mount-WdsOfflineHive {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$KeyName
    )
    $output = @(& reg.exe load ("HKLM\$KeyName") $FilePath 2>&1 | ForEach-Object { $_.ToString() })
    if ($LASTEXITCODE -ne 0) {
        throw "Could not load offline registry hive '$FilePath': $($output -join ' ')"
    }
}

function Unmount-WdsOfflineHive {
    param([Parameter(Mandatory = $true)][string]$KeyName)
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        $output = @(& reg.exe unload ("HKLM\$KeyName") 2>&1 | ForEach-Object { $_.ToString() })
        if ($LASTEXITCODE -eq 0) { return $true }
        Start-Sleep -Milliseconds 250
    }
    Write-Warning "Could not unload temporary registry hive 'HKLM\$KeyName'. It will disappear when this PowerShell session exits."
    return $false
}

function Get-WdsOfflineServiceStartMode {
    param([int]$Start)
    switch ($Start) {
        0 { return 'Boot' }
        1 { return 'System' }
        2 { return 'Automatic' }
        3 { return 'Manual' }
        4 { return 'Disabled' }
        default { return "Unknown($Start)" }
    }
}

function Get-WdsOfflineServices {
    param([AllowNull()][string]$SystemKey)
    if (-not $SystemKey) {
        return [ordered]@{ control_set = $null; total = 0; service_count = 0; driver_count = 0; disabled_count = 0; items = @() }
    }
    $current = ConvertTo-WdsIntOrNull (Get-WdsRegistryValue -RootName $SystemKey -SubKey 'Select' -Name 'Current' -Default 1)
    if ($null -eq $current -or $current -lt 1 -or $current -gt 999) { $current = 1 }
    $controlSet = $null
    foreach ($candidate in @(('ControlSet{0:D3}' -f $current), 'ControlSet001')) {
        if (Test-WdsRegistryKey -RootName $SystemKey -SubKey "$candidate\Services") { $controlSet = $candidate; break }
    }
    if (-not $controlSet) {
        return [ordered]@{ control_set = $null; total = 0; service_count = 0; driver_count = 0; disabled_count = 0; items = @() }
    }

    $servicesPath = "$SystemKey\$controlSet\Services"
    $root = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($servicesPath, $false)
    if ($null -eq $root) {
        return [ordered]@{ control_set = $controlSet; total = 0; service_count = 0; driver_count = 0; disabled_count = 0; items = @() }
    }
    $names = @()
    try { $names = @($root.GetSubKeyNames() | Sort-Object) } finally { $root.Close() }

    $items = New-Object System.Collections.ArrayList
    $serviceCount = 0
    $driverCount = 0
    $disabledCount = 0
    foreach ($name in $names) {
        $key = $null
        try {
            $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("$servicesPath\$name", $false)
            if ($null -eq $key) { continue }
            $startValue = $key.GetValue('Start', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $typeValue = $key.GetValue('Type', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($null -eq $startValue -and $null -eq $typeValue) { continue }
            $start = ConvertTo-WdsIntOrNull $startValue
            if ($null -eq $start) { $start = -1 }
            $type = ConvertTo-WdsIntOrNull $typeValue
            if ($null -eq $type) { $type = 0 }
            $kind = if ((($type -band 0xF) -eq 1) -or (($type -band 0xF) -eq 2)) { 'driver' } else { 'service' }
            $delayed = $false
            if ($start -eq 2) {
                $delayedValue = ConvertTo-WdsIntOrNull ($key.GetValue('DelayedAutostart', 0, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames))
                if ($delayedValue -eq 1) { $delayed = $true }
            }
            $imagePath = $key.GetValue('ImagePath', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($null -ne $imagePath) { $imagePath = [string]$imagePath }
            if ($kind -eq 'driver') { $driverCount++ } else { $serviceCount++ }
            if ($start -eq 4) { $disabledCount++ }
            [void]$items.Add([ordered]@{
                    name               = $name
                    start              = $start
                    start_mode         = (Get-WdsOfflineServiceStartMode -Start $start)
                    type               = $type
                    kind               = $kind
                    delayed_auto_start = $delayed
                    image_path         = $imagePath
                })
        } catch {
            # One unreadable service key should not abort the whole service inventory.
        } finally {
            if ($null -ne $key) { $key.Close() }
        }
    }
    return [ordered]@{
        control_set    = $controlSet
        total          = $items.Count
        service_count  = $serviceCount
        driver_count   = $driverCount
        disabled_count = $disabledCount
        items          = @($items)
    }
}

function Get-WdsOfflineRegistryInfo {
    param([AllowNull()][string]$SoftwareKey, [AllowNull()][string]$SystemKey)

    $windows = [ordered]@{
        product_name      = $null
        edition_id        = $null
        display_version   = $null
        build             = $null
        ubr               = $null
        build_lab         = $null
        installation_type = $null
        image_state       = $null
    }
    $sysprep = [ordered]@{
        generalization_state = $null
        cleanup_state        = $null
        reseal_state         = $null
    }
    $softwareGeneralization = $null
    $pending = [ordered]@{
        cbs_reboot_pending          = $false
        cbs_packages_pending        = $false
        windows_update_reboot       = $false
        pending_file_rename         = $false
        any                         = $false
    }
    $regComponents = [ordered]@{
        dotnet_framework_release = $null
        dotnet_framework_version = $null
        powershell_version       = $null
    }
    # Booleans only: identity values themselves are never stored in a snapshot.
    $cloneIdentity = [ordered]@{
        wsus_client_id_present  = $false
        wsus_policy_configured  = $false
    }

    if ($SoftwareKey) {
        $cv = 'Microsoft\Windows NT\CurrentVersion'
        $windows.product_name = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'ProductName')
        $windows.edition_id = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'EditionID')
        $displayVersion = Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'DisplayVersion'
        if ($null -eq $displayVersion) { $displayVersion = Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'ReleaseId' }
        $windows.display_version = ConvertTo-WdsScalarOrNull $displayVersion
        $build = Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'CurrentBuild'
        if ($null -eq $build) { $build = Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'CurrentBuildNumber' }
        $windows.build = ConvertTo-WdsScalarOrNull $build
        $windows.ubr = ConvertTo-WdsIntOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'UBR')
        $windows.build_lab = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'BuildLabEx')
        $windows.installation_type = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey $cv -Name 'InstallationType')
        $windows.image_state = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Microsoft\Windows\CurrentVersion\Setup\State' -Name 'ImageState')

        $softwareGeneralization = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Microsoft\Windows\CurrentVersion\Setup\State' -Name 'ImageState')
        $regComponents.dotnet_framework_release = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Microsoft\NET Framework Setup\NDP\v4\Full' -Name 'Release')
        $regComponents.dotnet_framework_version = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Microsoft\NET Framework Setup\NDP\v4\Full' -Name 'Version')
        $psVersion = Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Microsoft\PowerShell\3\PowerShellEngine' -Name 'PowerShellVersion'
        if ($null -eq $psVersion) { $psVersion = Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Microsoft\PowerShell\1\PowerShellEngine' -Name 'PowerShellVersion' }
        $regComponents.powershell_version = ConvertTo-WdsScalarOrNull $psVersion
    }

    if ($SoftwareKey) {
        $pending.cbs_reboot_pending = Test-WdsRegistryKey -RootName $SoftwareKey -SubKey 'Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
        $pending.cbs_packages_pending = Test-WdsRegistryKey -RootName $SoftwareKey -SubKey 'Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending'
        $pending.windows_update_reboot = Test-WdsRegistryKey -RootName $SoftwareKey -SubKey 'Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
        $susClientId = Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Microsoft\Windows\CurrentVersion\WindowsUpdate' -Name 'SusClientId'
        $cloneIdentity.wsus_client_id_present = (-not [string]::IsNullOrWhiteSpace([string]$susClientId))
        $useWuServer = ConvertTo-WdsIntOrNull (Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Policies\Microsoft\Windows\WindowsUpdate\AU' -Name 'UseWUServer')
        $wuServer = Get-WdsRegistryValue -RootName $SoftwareKey -SubKey 'Policies\Microsoft\Windows\WindowsUpdate' -Name 'WUServer'
        $cloneIdentity.wsus_policy_configured = (($useWuServer -eq 1) -or (-not [string]::IsNullOrWhiteSpace([string]$wuServer)))
    }
    if ($SystemKey) {
        # Offline SYSTEM hives have ControlSet001, not the live 'Control' link.
        $pendingFileRename = Get-WdsRegistryValue -RootName $SystemKey -SubKey 'ControlSet001\Control\Session Manager' -Name 'PendingFileRenameOperations'
        if ($null -eq $pendingFileRename) {
            $pendingFileRename = Get-WdsRegistryValue -RootName $SystemKey -SubKey 'Control\Session Manager' -Name 'PendingFileRenameOperations'
        }
        if ($null -ne $pendingFileRename) {
            if ($pendingFileRename -is [array]) { $pending.pending_file_rename = ($pendingFileRename.Count -gt 0) }
            else { $pending.pending_file_rename = (-not [string]::IsNullOrWhiteSpace([string]$pendingFileRename)) }
        }
        $sysprep.cleanup_state = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SystemKey -SubKey 'Setup\Status\SysprepStatus' -Name 'CleanupState')
        $sysprep.reseal_state = ConvertTo-WdsScalarOrNull (Get-WdsRegistryValue -RootName $SystemKey -SubKey 'Setup\Status\SysprepStatus' -Name 'ResealState')
        $sysGeneralization = Get-WdsRegistryValue -RootName $SystemKey -SubKey 'Setup\Status\SysprepStatus' -Name 'GeneralizationState'
        if ($null -ne $sysGeneralization) {
            $sysprep.generalization_state = ConvertTo-WdsScalarOrNull $sysGeneralization
        }
    }
    if ($null -eq $sysprep.generalization_state -and $null -ne $softwareGeneralization) {
        $sysprep.generalization_state = $softwareGeneralization
    }
    $pending.any = [bool]($pending.cbs_reboot_pending -or $pending.cbs_packages_pending -or $pending.windows_update_reboot -or $pending.pending_file_rename)

    return [ordered]@{
        windows        = $windows
        sysprep        = $sysprep
        pending_reboot = $pending
        reg_components = $regComponents
        clone_identity = $cloneIdentity
    }
}

function Get-WdsFileVersionSafe {
    param([AllowNull()][string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        foreach ($candidate in @($info.FileVersion, $info.ProductVersion)) {
            if (-not [string]::IsNullOrWhiteSpace($candidate)) {
                $match = [regex]::Match($candidate, '\d+(?:\.\d+){1,3}')
                if ($match.Success) { return $match.Value }
                return $candidate.Trim()
            }
        }
        return $null
    } catch {
        return $null
    }
}

function Get-WdsHighestVersionDirectory {
    param([AllowNull()][string]$Root, [Parameter(Mandatory = $true)][string]$ChildFile)
    if (-not $Root -or -not (Test-Path -LiteralPath $Root -PathType Container)) { return $null }
    $dirs = @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue)
    $scored = New-Object System.Collections.ArrayList
    foreach ($dir in $dirs) {
        $version = $null
        $match = [regex]::Match($dir.Name, '\d+(?:\.\d+){1,3}')
        if ($match.Success) {
            try { $version = [version]$match.Value } catch { $version = $null }
        }
        if ($null -eq $version) { $version = [version]'0.0.0.0' }
        [void]$scored.Add([pscustomobject]@{ Dir = $dir; Version = $version })
    }
    foreach ($item in @($scored | Sort-Object -Property Version -Descending)) {
        $candidate = Join-Path $item.Dir.FullName $ChildFile
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    return $null
}

function Get-WdsUserProfileSummary {
    # Count only (no profile names stored): leftover build profiles are cloned
    # to every machine and can carry caches, credentials and personal data.
    param([Parameter(Mandatory = $true)][string]$MountedPath)
    $usersRoot = Join-Path $MountedPath 'Users'
    $excluded = @('public', 'default', 'default user', 'all users', 'defaultuser0')
    $count = 0
    if (Test-Path -LiteralPath $usersRoot -PathType Container) {
        foreach ($dir in @(Get-ChildItem -LiteralPath $usersRoot -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($excluded -notcontains $dir.Name.ToLowerInvariant()) { $count++ }
        }
    }
    return [ordered]@{ count = $count }
}

function Get-WdsTreeStats {
    param([Parameter(Mandatory = $true)][string]$Root)
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
        return [ordered]@{ present = $false; bytes = 0; files = 0; directories = 0; errors = 0 }
    }
    $bytes = [long]0
    $files = [long]0
    $directories = [long]0
    $errors = [long]0
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try {
            foreach ($file in [System.IO.Directory]::EnumerateFiles($dir)) {
                try {
                    $bytes += ([System.IO.FileInfo]::new($file)).Length
                    $files++
                } catch { $errors++ }
            }
        } catch { $errors++ }
        try {
            foreach ($sub in [System.IO.Directory]::EnumerateDirectories($dir)) {
                try {
                    $attributes = [System.IO.File]::GetAttributes($sub)
                    if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                        $directories++
                        $stack.Push($sub)
                    }
                } catch { $errors++ }
            }
        } catch { $errors++ }
    }
    return [ordered]@{ present = $true; bytes = $bytes; files = $files; directories = $directories; errors = $errors }
}

function Get-WdsUnattendMetadata {
    param([Parameter(Mandatory = $true)][string]$MountedPath)
    $relativeCandidates = @(
        'Windows\Panther\unattend.xml',
        'Windows\Panther\Unattend\Unattend.xml',
        'Windows\System32\Sysprep\unattend.xml',
        'unattend.xml'
    )
    $relativePath = $null
    $fullPath = $null
    foreach ($candidate in $relativeCandidates) {
        $test = Join-Path $MountedPath $candidate
        if (Test-Path -LiteralPath $test -PathType Leaf) {
            $relativePath = $candidate
            $fullPath = $test
            break
        }
    }
    $info = [ordered]@{
        present                = $false
        relative_path          = $null
        bytes                  = $null
        sha256                 = $null
        valid_xml              = $false
        passes                 = @()
        run_synchronous_commands = 0
        autologon_configured   = $false
        product_key_configured = $false
        computer_name_configured = $false
        error                  = $null
    }
    if (-not $fullPath) { return $info }

    $info.present = $true
    $info.relative_path = $relativePath
    try {
        $info.bytes = (Get-Item -LiteralPath $fullPath -Force).Length
        $info.sha256 = Get-WdsFileSha256 -Path $fullPath
    } catch {
        $info.error = $_.Exception.Message
    }
    try {
        $xml = New-Object System.Xml.XmlDocument
        $xml.PreserveWhitespace = $false
        $xml.XmlResolver = $null
        $xml.Load($fullPath)
        $info.valid_xml = $true
        $passes = @()
        foreach ($node in @($xml.SelectNodes("//*[@pass]"))) {
            $name = $node.GetAttribute('pass')
            if (-not [string]::IsNullOrWhiteSpace($name)) { $passes += $name }
        }
        $info.passes = @($passes | Sort-Object -Unique)
        $info.run_synchronous_commands = @($xml.SelectNodes("//*[local-name()='RunSynchronousCommand']")).Count
        $info.autologon_configured = (@($xml.SelectNodes("//*[local-name()='AutoLogon']")).Count -gt 0)

        $productKeySet = $false
        foreach ($node in @($xml.SelectNodes("//*[local-name()='ProductKey']"))) {
            if (-not [string]::IsNullOrWhiteSpace($node.InnerText)) { $productKeySet = $true }
            foreach ($child in @($node.SelectNodes(".//*[local-name()='Key']"))) {
                if (-not [string]::IsNullOrWhiteSpace($child.InnerText)) { $productKeySet = $true }
            }
        }
        $info.product_key_configured = $productKeySet

        $computerNameSet = $false
        foreach ($node in @($xml.SelectNodes("//*[local-name()='ComputerName']"))) {
            if (-not [string]::IsNullOrWhiteSpace($node.InnerText)) { $computerNameSet = $true }
        }
        $info.computer_name_configured = $computerNameSet
    } catch {
        $info.valid_xml = $false
        $info.error = $_.Exception.Message
    }
    return $info
}

function Get-WdsSetupCompleteMetadata {
    param([Parameter(Mandatory = $true)][string]$MountedPath)
    $relativeCandidates = @(
        'Windows\Setup\Scripts\SetupComplete.cmd',
        'Windows\Setup\Scripts\SetupComplete.ps1'
    )
    $info = [ordered]@{ present = $false; relative_path = $null; bytes = $null; sha256 = $null }
    foreach ($candidate in $relativeCandidates) {
        $full = Join-Path $MountedPath $candidate
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $info.present = $true
            $info.relative_path = $candidate
            try {
                $info.bytes = (Get-Item -LiteralPath $full -Force).Length
                $info.sha256 = Get-WdsFileSha256 -Path $full
            } catch { }
            return $info
        }
    }
    return $info
}

function Get-WdsKeyComponents {
    param(
        [Parameter(Mandatory = $true)][string]$MountedPath,
        [AllowNull()]$RegistryComponents
    )
    $result = [ordered]@{
        windows_kernel           = $null
        windows_powershell       = $null
        dotnet_framework_release = $null
        dotnet_framework_version = $null
        dotnet_runtimes          = $null
        edge                     = $null
        webview2                 = $null
        windows_defender_engine  = $null
    }

    $result.windows_kernel = Get-WdsFileVersionSafe -Path (Join-Path $MountedPath 'Windows\System32\ntoskrnl.exe')
    $result.windows_powershell = Get-WdsFileVersionSafe -Path (Join-Path $MountedPath 'Windows\System32\WindowsPowerShell\v1.0\powershell.exe')

    if ($RegistryComponents) {
        if ($null -ne $RegistryComponents.dotnet_framework_release) { $result.dotnet_framework_release = [string]$RegistryComponents.dotnet_framework_release }
        if ($null -ne $RegistryComponents.dotnet_framework_version) { $result.dotnet_framework_version = [string]$RegistryComponents.dotnet_framework_version }
    }

    $runtimes = @()
    $dotnetShared = Join-Path $MountedPath 'Program Files\dotnet\shared'
    foreach ($flavor in @('Microsoft.NETCore.App', 'Microsoft.WindowsDesktop.App', 'Microsoft.AspNetCore.App')) {
        $flavorDir = Join-Path $dotnetShared $flavor
        if (Test-Path -LiteralPath $flavorDir -PathType Container) {
            foreach ($dir in @(Get-ChildItem -LiteralPath $flavorDir -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
                $runtimes += ('{0} {1}' -f $flavor, $dir.Name)
            }
        }
    }
    if ($runtimes.Count -gt 0) { $result.dotnet_runtimes = ($runtimes -join '; ') }

    $edgeRoot = Join-Path $MountedPath 'Program Files (x86)\Microsoft\Edge\Application'
    $edgeExe = Join-Path $edgeRoot 'msedge.exe'
    if (Test-Path -LiteralPath $edgeExe -PathType Leaf) {
        $result.edge = Get-WdsFileVersionSafe -Path $edgeExe
    } else {
        $edgeAlt = Get-WdsHighestVersionDirectory -Root $edgeRoot -ChildFile 'msedge.exe'
        if ($edgeAlt) { $result.edge = Get-WdsFileVersionSafe -Path $edgeAlt }
    }

    $webviewRoot = Join-Path $MountedPath 'Program Files (x86)\Microsoft\EdgeWebView\Application'
    $webviewAlt = Get-WdsHighestVersionDirectory -Root $webviewRoot -ChildFile 'msedgewebview2.exe'
    if ($webviewAlt) { $result.webview2 = Get-WdsFileVersionSafe -Path $webviewAlt }

    $defenderRoot = Join-Path $MountedPath 'ProgramData\Microsoft\Windows Defender\Platform'
    $defenderExe = Get-WdsHighestVersionDirectory -Root $defenderRoot -ChildFile 'MsMpEng.exe'
    if (-not $defenderExe) {
        $fallback = Join-Path $MountedPath 'Program Files\Windows Defender\MsMpEng.exe'
        if (Test-Path -LiteralPath $fallback -PathType Leaf) { $defenderExe = $fallback }
    }
    if ($defenderExe) { $result.windows_defender_engine = Get-WdsFileVersionSafe -Path $defenderExe }

    return $result
}

function ConvertTo-WdsBytesFromSizeText {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $match = [regex]::Match($Text, '([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB|bytes?|B)\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $match.Success) { return $null }
    $value = [double]::Parse($match.Groups[1].Value, [System.Globalization.CultureInfo]::InvariantCulture)
    $multiplier = switch ($match.Groups[2].Value.ToUpperInvariant()) {
        'TB' { [math]::Pow(1024, 4) }
        'GB' { [math]::Pow(1024, 3) }
        'MB' { [math]::Pow(1024, 2) }
        'KB' { 1024 }
        default { 1 }
    }
    return [long][math]::Round($value * $multiplier)
}

function ConvertFrom-WdsComponentStoreAnalysis {
    # Parses 'dism /Cleanup-Image /AnalyzeComponentStore' output (/English).
    param([AllowNull()][string]$Text)
    $result = [ordered]@{
        actual_size_bytes               = $null
        shared_with_windows_bytes       = $null
        backups_disabled_features_bytes = $null
        cache_temporary_bytes           = $null
        date_last_cleanup               = $null
        reclaimable_packages            = $null
        cleanup_recommended             = $null
    }
    if ([string]::IsNullOrWhiteSpace($Text)) { return $result }
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -match '(?i)Actual Size of Component Store\s*:\s*(.+)$') { $result.actual_size_bytes = ConvertTo-WdsBytesFromSizeText $Matches[1] }
        elseif ($line -match '(?i)Shared with Windows\s*:\s*(.+)$') { $result.shared_with_windows_bytes = ConvertTo-WdsBytesFromSizeText $Matches[1] }
        elseif ($line -match '(?i)Backups and Disabled Features\s*:\s*(.+)$') { $result.backups_disabled_features_bytes = ConvertTo-WdsBytesFromSizeText $Matches[1] }
        elseif ($line -match '(?i)Cache and Temporary Data\s*:\s*(.+)$') { $result.cache_temporary_bytes = ConvertTo-WdsBytesFromSizeText $Matches[1] }
        elseif ($line -match '(?i)Date of Last Cleanup\s*:\s*(.+)$') { $result.date_last_cleanup = $Matches[1].Trim() }
        elseif ($line -match '(?i)Number of Reclaimable Packages\s*:\s*([0-9]+)') { $result.reclaimable_packages = [int]$Matches[1] }
        elseif ($line -match '(?i)Component Store Cleanup Recommended\s*:\s*(Yes|No)') { $result.cleanup_recommended = ($Matches[1] -ieq 'Yes') }
    }
    return $result
}

function Invoke-WdsDismCleanupCheck {
    param(
        [string]$MountedPath,
        [Parameter(Mandatory = $true)][ValidateSet('CheckHealth', 'ScanHealth', 'AnalyzeComponentStore')][string]$Mode,
        [switch]$Online
    )
    if (-not $Online -and [string]::IsNullOrWhiteSpace($MountedPath)) {
        throw 'MountedPath is required for offline component store checks.'
    }
    $dismArgs = @('/English')
    if ($Online) { $dismArgs += '/Online' } else { $dismArgs += "/Image:$MountedPath" }
    $dismArgs += @('/Cleanup-Image', "/$Mode")
    $lines = @(& dism.exe @dismArgs 2>&1 | ForEach-Object { $_.ToString() })
    $exitCode = $LASTEXITCODE
    $text = ($lines -join "`n")
    $status = 'Unknown'
    if ($text -match '(?im)No component store corruption detected') { $status = 'Healthy' }
    elseif ($text -match '(?im)not repairable') { $status = 'Unrepairable' }
    elseif ($text -match '(?im)repairable') { $status = 'Repairable' }
    $detailLines = @($lines | Where-Object { $_ -match '(?i)component store|corruption|repair|error|completed successfully' } | Select-Object -Last 5)
    if ($status -eq 'Unknown') {
        $detailLines = @($lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Last 3)
    }
    $detail = ($detailLines -join ' | ')
    if ($detail.Length -gt 600) { $detail = $detail.Substring(0, 600) }
    $result = [ordered]@{
        mode      = $Mode.ToLowerInvariant()
        status    = $status
        exit_code = $exitCode
        detail    = $detail
    }
    if ($Mode -eq 'AnalyzeComponentStore') {
        $analysis = ConvertFrom-WdsComponentStoreAnalysis -Text $text
        foreach ($key in @($analysis.Keys)) { $result[$key] = $analysis[$key] }
        if ($null -ne $analysis.cleanup_recommended) {
            $result.status = if ($analysis.cleanup_recommended) { 'CleanupRecommended' } else { 'Healthy' }
            $result.detail = "Reclaimable packages: $($analysis.reclaimable_packages); cache/temporary: $(Format-WdsBytes -Bytes $analysis.cache_temporary_bytes); backups/disabled features: $(Format-WdsBytes -Bytes $analysis.backups_disabled_features_bytes); last cleanup: $($analysis.date_last_cleanup)"
        }
    }
    return $result
}

function Get-WdsMountedInspection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountedPath,
        [switch]$Online,
        [switch]$Deep,
        [switch]$IncludeInboxDrivers,
        [switch]$SkipFootprintScan,
        [Parameter(Mandatory = $true)]$Policy
    )

    $errors = New-Object System.Collections.ArrayList
    $result = [ordered]@{}
    try {
        Import-Module Dism -ErrorAction Stop
    } catch {
        [void]$errors.Add([ordered]@{ section = 'dism_module'; message = [string]$_.Exception.Message })
    }
    $runId = [guid]::NewGuid().ToString('N').Substring(0, 12)
    $hiveDir = Join-Path ([System.IO.Path]::GetTempPath()) ("WDSImageHealthHives_" + $runId)
    $loadedKeys = New-Object System.Collections.ArrayList
    $softwareKey = $null
    $systemKey = $null
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    # ---- Registry hives: live HKLM read-only for online mode, or copied offline hives for images ----
    try {
        if ($Online) {
            # Read the running system's registry directly; never copy locked live hives.
            $softwareKey = 'SOFTWARE'
            $systemKey = 'SYSTEM'
        } else {
            if (-not (Test-Path -LiteralPath $hiveDir)) { New-Item -ItemType Directory -Path $hiveDir -Force | Out-Null }
            $configDir = Join-Path $MountedPath 'Windows\System32\config'
            foreach ($hiveName in @('SOFTWARE', 'SYSTEM')) {
                try {
                    $source = Join-Path $configDir $hiveName
                    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Registry hive not found: $source" }
                    $copyPath = Join-Path $hiveDir $hiveName
                    Copy-Item -LiteralPath $source -Destination $copyPath -Force -ErrorAction Stop
                    $keyName = "WDSImageHealth_${runId}_$hiveName"
                    Mount-WdsOfflineHive -FilePath $copyPath -KeyName $keyName
                    [void]$loadedKeys.Add($keyName)
                    if ($hiveName -eq 'SOFTWARE') { $softwareKey = $keyName } else { $systemKey = $keyName }
                } catch {
                    [void]$errors.Add([ordered]@{ section = "registry_$($hiveName.ToLowerInvariant())"; message = [string]$_.Exception.Message })
                }
            }
        }
    } catch {
        [void]$errors.Add([ordered]@{ section = 'registry'; message = [string]$_.Exception.Message })
    }

    try {
        $regInfo = [ordered]@{
            windows        = [ordered]@{ product_name = $null; edition_id = $null; display_version = $null; build = $null; ubr = $null; build_lab = $null; installation_type = $null; image_state = $null }
            sysprep        = [ordered]@{ generalization_state = $null; cleanup_state = $null; reseal_state = $null }
            pending_reboot = [ordered]@{ cbs_reboot_pending = $false; cbs_packages_pending = $false; windows_update_reboot = $false; pending_file_rename = $false; any = $false }
            reg_components = [ordered]@{ dotnet_framework_release = $null; dotnet_framework_version = $null; powershell_version = $null }
            clone_identity = [ordered]@{ wsus_client_id_present = $false; wsus_policy_configured = $false }
        }
        if ($softwareKey -or $systemKey) {
            try {
                $regInfo = Get-WdsOfflineRegistryInfo -SoftwareKey $softwareKey -SystemKey $systemKey
            } catch {
                [void]$errors.Add([ordered]@{ section = 'registry_values'; message = [string]$_.Exception.Message })
            }
        }

        $services = $null
        if ($systemKey) {
            try {
                $services = Get-WdsOfflineServices -SystemKey $systemKey
            } catch {
                [void]$errors.Add([ordered]@{ section = 'services'; message = [string]$_.Exception.Message })
            }
        }
        if ($null -eq $services) {
            $services = [ordered]@{ control_set = $null; total = 0; service_count = 0; driver_count = 0; disabled_count = 0; items = @() }
        }

        # ---- Component store health (DISM; CheckHealth by default, ScanHealth with -Deep) ----
        $componentStore = [ordered]@{ check_health = $null; scan_health = $null; analysis = $null }
        try {
            $componentStore.check_health = Invoke-WdsDismCleanupCheck -MountedPath $MountedPath -Mode CheckHealth -Online:$Online
            if ($Deep) {
                $componentStore.scan_health = Invoke-WdsDismCleanupCheck -MountedPath $MountedPath -Mode ScanHealth -Online:$Online
            }
            # Reclaimable packages / cache size decide whether the image is as lean
            # as it can be before capture, so analyse even without -Deep.
            $componentStore.analysis = Invoke-WdsDismCleanupCheck -MountedPath $MountedPath -Mode AnalyzeComponentStore -Online:$Online
        } catch {
            [void]$errors.Add([ordered]@{ section = 'component_store'; message = [string]$_.Exception.Message })
        }

        # ---- Packages and updates ----
        $packages = $null
        $updates = $null
        try {
            $pkgItems = New-Object System.Collections.ArrayList
            $updateItems = New-Object System.Collections.ArrayList
            $byState = [ordered]@{}
            $pkgParams = @{ ErrorAction = 'Stop' }
            if ($Online) { $pkgParams['Online'] = $true } else { $pkgParams['Path'] = $MountedPath }
            foreach ($pkg in @(Get-WindowsPackage @pkgParams)) {
                if ($null -eq $pkg) { continue }
                $name = [string](Get-WdsObjectProperty -Object $pkg -Name 'PackageName')
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                $state = [string](Get-WdsObjectProperty -Object $pkg -Name 'PackageState')
                $releaseType = [string](Get-WdsObjectProperty -Object $pkg -Name 'ReleaseType')
                if ($byState.Contains($state)) { $byState[$state] = [int]$byState[$state] + 1 } else { $byState[$state] = 1 }
                [void]$pkgItems.Add([ordered]@{ name = $name; state = $state; release_type = $releaseType })
                $kb = $null
                $kbMatch = [regex]::Match($name, 'KB\d{6,7}', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
                if ($kbMatch.Success) { $kb = $kbMatch.Value.ToUpperInvariant() }
                $isUpdate = ($releaseType -match '^(SecurityUpdate|Update|UpdateRollup|CriticalUpdate|Hotfix|ServicePack|DriverUpdate)$') -or
                    ($name -match '(?i)Package_for_(RollupFix|KB\d+|ServicingStack|SafeOS|DotNetRollup|Update)') -or
                    ($null -ne $kb)
                if ($isUpdate) {
                    [void]$updateItems.Add([ordered]@{ name = $name; state = $state; release_type = $releaseType; kb = $kb })
                }
            }
            $sortedPackages = @($pkgItems | Sort-Object { $_.name })
            $sortedUpdates = @($updateItems | Sort-Object { $_.name })
            $packages = [ordered]@{
                total    = $sortedPackages.Count
                by_state = $byState
                items    = $sortedPackages
            }
            $updates = [ordered]@{
                count = $sortedUpdates.Count
                items = $sortedUpdates
            }
        } catch {
            [void]$errors.Add([ordered]@{ section = 'packages'; message = [string]$_.Exception.Message })
        }
        if ($null -eq $packages) { $packages = [ordered]@{ total = 0; by_state = [ordered]@{}; items = @() } }
        if ($null -eq $updates) { $updates = [ordered]@{ count = 0; items = @() } }

        # ---- Optional features ----
        $features = $null
        try {
            $featureItems = New-Object System.Collections.ArrayList
            $featureParams = @{ ErrorAction = 'Stop' }
            if ($Online) { $featureParams['Online'] = $true } else { $featureParams['Path'] = $MountedPath }
            foreach ($feature in @(Get-WindowsOptionalFeature @featureParams)) {
                if ($null -eq $feature) { continue }
                $name = [string](Get-WdsObjectProperty -Object $feature -Name 'FeatureName')
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                $state = [string](Get-WdsObjectProperty -Object $feature -Name 'State')
                [void]$featureItems.Add([ordered]@{ name = $name; state = $state })
            }
            $sortedFeatures = @($featureItems | Sort-Object { $_.name })
            $features = [ordered]@{
                enabled_count = @($sortedFeatures | Where-Object { $_.state -match '^Enabled' }).Count
                disabled_count = @($sortedFeatures | Where-Object { $_.state -match '^Disabled' }).Count
                items = $sortedFeatures
            }
        } catch {
            [void]$errors.Add([ordered]@{ section = 'features'; message = [string]$_.Exception.Message })
        }
        if ($null -eq $features) { $features = [ordered]@{ enabled_count = 0; disabled_count = 0; items = @() } }

        # ---- Capabilities ----
        $capabilities = $null
        try {
            $capItems = New-Object System.Collections.ArrayList
            $capParams = @{ ErrorAction = 'Stop' }
            if ($Online) { $capParams['Online'] = $true } else { $capParams['Path'] = $MountedPath }
            foreach ($cap in @(Get-WindowsCapability @capParams)) {
                if ($null -eq $cap) { continue }
                $name = [string](Get-WdsObjectProperty -Object $cap -Name 'Name')
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                $state = [string](Get-WdsObjectProperty -Object $cap -Name 'State')
                [void]$capItems.Add([ordered]@{ name = $name; state = $state })
            }
            $sortedCaps = @($capItems | Sort-Object { $_.name })
            $capabilities = [ordered]@{
                installed_count   = @($sortedCaps | Where-Object { $_.state -match '^Installed' }).Count
                not_present_count = @($sortedCaps | Where-Object { $_.state -match '^NotPresent' }).Count
                items             = $sortedCaps
            }
        } catch {
            [void]$errors.Add([ordered]@{ section = 'capabilities'; message = [string]$_.Exception.Message })
        }
        if ($null -eq $capabilities) { $capabilities = [ordered]@{ installed_count = 0; not_present_count = 0; items = @() } }

        # ---- Drivers (third-party injected drivers by default; inbox drivers with -IncludeInboxDrivers) ----
        $drivers = $null
        try {
            $driverParams = @{ ErrorAction = 'Stop' }
            if ($Online) { $driverParams['Online'] = $true } else { $driverParams['Path'] = $MountedPath }
            if ($IncludeInboxDrivers) { $driverParams['All'] = $true }
            $driverItems = New-Object System.Collections.ArrayList
            foreach ($driver in @(Get-WindowsDriver @driverParams)) {
                if ($null -eq $driver) { continue }
                $published = [string](Get-WdsObjectProperty -Object $driver -Name 'Driver')
                $original = [string](Get-WdsObjectProperty -Object $driver -Name 'OriginalFileName')
                if ([string]::IsNullOrWhiteSpace($published) -and [string]::IsNullOrWhiteSpace($original)) { continue }
                $driverDate = Format-WdsIsoDate (Get-WdsObjectProperty -Object $driver -Name 'Date')
                $version = [string](Get-WdsObjectProperty -Object $driver -Name 'Version')
                [void]$driverItems.Add([ordered]@{
                        driver             = $published
                        original_file_name = $original
                        provider_name      = [string](Get-WdsObjectProperty -Object $driver -Name 'ProviderName')
                        class_name         = [string](Get-WdsObjectProperty -Object $driver -Name 'ClassName')
                        version            = $version
                        date               = $driverDate
                        boot_critical      = ConvertTo-WdsBool (Get-WdsObjectProperty -Object $driver -Name 'BootCritical')
                        inbox              = ConvertTo-WdsBool (Get-WdsObjectProperty -Object $driver -Name 'Inbox')
                    })
            }
            $sortedDrivers = @($driverItems | Sort-Object { $_.driver }, { $_.original_file_name })
            $drivers = [ordered]@{
                inbox_included     = [bool]$IncludeInboxDrivers
                total_count        = $sortedDrivers.Count
                third_party_count  = @($sortedDrivers | Where-Object { -not $_.inbox }).Count
                boot_critical_count = @($sortedDrivers | Where-Object { $_.boot_critical }).Count
                items              = $sortedDrivers
            }
        } catch {
            [void]$errors.Add([ordered]@{ section = 'drivers'; message = [string]$_.Exception.Message })
        }
        if ($null -eq $drivers) { $drivers = [ordered]@{ inbox_included = [bool]$IncludeInboxDrivers; total_count = 0; third_party_count = 0; boot_critical_count = 0; items = @() } }

        # ---- Provisioned AppX packages ----
        $provisionedApps = $null
        try {
            $appItems = New-Object System.Collections.ArrayList
            $appParams = @{ ErrorAction = 'Stop' }
            if ($Online) { $appParams['Online'] = $true } else { $appParams['Path'] = $MountedPath }
            foreach ($app in @(Get-AppxProvisionedPackage @appParams)) {
                if ($null -eq $app) { continue }
                $displayName = [string](Get-WdsObjectProperty -Object $app -Name 'DisplayName')
                $packageName = [string](Get-WdsObjectProperty -Object $app -Name 'PackageName')
                if ([string]::IsNullOrWhiteSpace($displayName) -and [string]::IsNullOrWhiteSpace($packageName)) { continue }
                if ([string]::IsNullOrWhiteSpace($displayName)) { $displayName = $packageName }
                [void]$appItems.Add([ordered]@{
                        display_name = $displayName
                        package_name = $packageName
                        version      = [string](Get-WdsObjectProperty -Object $app -Name 'Version')
                        architecture = [string](Get-WdsObjectProperty -Object $app -Name 'Architecture')
                        publisher_id = [string](Get-WdsObjectProperty -Object $app -Name 'PublisherId')
                    })
            }
            $sortedApps = @($appItems | Sort-Object { $_.display_name }, { $_.package_name })
            $provisionedApps = [ordered]@{
                count = $sortedApps.Count
                items = $sortedApps
            }
        } catch {
            [void]$errors.Add([ordered]@{ section = 'provisioned_apps'; message = [string]$_.Exception.Message })
        }
        if ($null -eq $provisionedApps) { $provisionedApps = [ordered]@{ count = 0; items = @() } }

        # ---- Readiness artifacts and key component versions ----
        $unattend = $null
        try { $unattend = Get-WdsUnattendMetadata -MountedPath $MountedPath } catch {
            [void]$errors.Add([ordered]@{ section = 'unattend'; message = [string]$_.Exception.Message })
        }
        if ($null -eq $unattend) {
            $unattend = [ordered]@{ present = $false; relative_path = $null; bytes = $null; sha256 = $null; valid_xml = $false; passes = @(); run_synchronous_commands = 0; autologon_configured = $false; product_key_configured = $false; computer_name_configured = $false; error = $null }
        }

        $setupComplete = $null
        try { $setupComplete = Get-WdsSetupCompleteMetadata -MountedPath $MountedPath } catch {
            [void]$errors.Add([ordered]@{ section = 'setup_complete'; message = [string]$_.Exception.Message })
        }
        if ($null -eq $setupComplete) { $setupComplete = [ordered]@{ present = $false; relative_path = $null; bytes = $null; sha256 = $null } }

        $keyComponents = [ordered]@{}
        try {
            $keyComponents = Get-WdsKeyComponents -MountedPath $MountedPath -RegistryComponents $regInfo.reg_components
        } catch {
            [void]$errors.Add([ordered]@{ section = 'key_components'; message = [string]$_.Exception.Message })
            $keyComponents = [ordered]@{ windows_kernel = $null; windows_powershell = $null; dotnet_framework_release = $null; dotnet_framework_version = $null; dotnet_runtimes = $null; edge = $null; webview2 = $null; windows_defender_engine = $null }
        }

        # ---- Footprint ----
        $footprint = [ordered]@{ scanned = $false; directories = [ordered]@{} }
        if (-not $SkipFootprintScan) {
            try {
                $footprint.scanned = $true
                $directoryMap = [ordered]@{
                    'Windows'                   = 'Windows'
                    'Windows\WinSxS'            = 'Windows\WinSxS'
                    'Windows\Installer'         = 'Windows\Installer'
                    'Windows\SoftwareDistribution' = 'Windows\SoftwareDistribution'
                    'Windows\Temp'              = 'Windows\Temp'
                    'Windows\Logs'              = 'Windows\Logs'
                    'Windows\Panther'           = 'Windows\Panther'
                    'Program Files'             = 'Program Files'
                    'Program Files (x86)'       = 'Program Files (x86)'
                    'ProgramData'               = 'ProgramData'
                    'Users'                     = 'Users'
                    'Windows\SoftwareDistribution\Download' = 'Windows\SoftwareDistribution\Download'
                    'Windows\SoftwareDistribution\DeliveryOptimization' = 'Windows\SoftwareDistribution\DeliveryOptimization'
                    'Windows\Minidump'          = 'Windows\Minidump'
                    'Windows\servicing\LCU'    = 'Windows\servicing\LCU'
                    'Windows.old'               = 'Windows.old'
                    'ProgramData\Microsoft\Windows Defender\Scans\History' = 'ProgramData\Microsoft\Windows Defender\Scans\History'
                    'ProgramData\Microsoft\Windows Defender\Quarantine' = 'ProgramData\Microsoft\Windows Defender\Quarantine'
                    'ProgramData\Package Cache' = 'ProgramData\Package Cache'
                }
                foreach ($key in $directoryMap.Keys) {
                    $path = Join-Path $MountedPath $directoryMap[$key]
                    $footprint.directories[$key] = Get-WdsTreeStats -Root $path
                }
                $footprint.user_profiles = Get-WdsUserProfileSummary -MountedPath $MountedPath
            } catch {
                [void]$errors.Add([ordered]@{ section = 'footprint'; message = [string]$_.Exception.Message })
            }
        }

        $result = [ordered]@{
            registry          = $regInfo
            services          = $services
            component_store   = $componentStore
            packages          = $packages
            updates           = $updates
            features          = $features
            capabilities      = $capabilities
            drivers           = $drivers
            provisioned_apps  = $provisionedApps
            unattend          = $unattend
            setup_complete    = $setupComplete
            key_components    = $keyComponents
            footprint         = $footprint
            errors            = @($errors)
            duration_seconds  = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        }
        return $result
    } finally {
        for ($i = $loadedKeys.Count - 1; $i -ge 0; $i--) {
            [void](Unmount-WdsOfflineHive -KeyName $loadedKeys[$i])
        }
        if (Test-Path -LiteralPath $hiveDir) {
            Remove-Item -LiteralPath $hiveDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        $sw.Stop()
    }
}

function Get-WdsWimImageInfo {
    param(
        [Parameter(Mandatory = $true)][string]$WimPath,
        [int]$ImageIndex = 1,
        [string]$ImageName
    )
    Import-Module Dism -ErrorAction Stop
    if ($ImageName) {
        $image = Get-WindowsImage -ImagePath $WimPath -Name $ImageName -ErrorAction Stop
    } else {
        $image = Get-WindowsImage -ImagePath $WimPath -Index ([uint32]$ImageIndex) -ErrorAction Stop
    }
    if ($null -eq $image) { throw "No image found in '$WimPath' for the requested index/name." }
    $resolvedIndex = ConvertTo-WdsIntOrNull (Get-WdsObjectProperty -Object $image -Name 'ImageIndex')
    if ($null -eq $resolvedIndex) { $resolvedIndex = $ImageIndex }
    $size = Get-WdsObjectProperty -Object $image -Name 'ImageSize'
    if ($null -ne $size) { try { $size = [long]$size } catch { $size = $null } }
    $languages = @()
    $langValue = Get-WdsObjectProperty -Object $image -Name 'Languages'
    if ($null -ne $langValue) { $languages = @($langValue | ForEach-Object { [string]$_ }) }
    $description = Get-WdsObjectProperty -Object $image -Name 'ImageDescription'
    if ($null -ne $description) { $description = [string]$description }
    $build = Get-WdsObjectProperty -Object $image -Name 'Build'
    $major = Get-WdsObjectProperty -Object $image -Name 'MajorVersion'
    $minor = Get-WdsObjectProperty -Object $image -Name 'MinorVersion'
    $wimBuild = $null
    if ($null -ne $build) { $wimBuild = [string]$build }
    elseif ($null -ne $major -and $null -ne $minor) { $wimBuild = "$major.$minor" }
    return [ordered]@{
        image_index        = $resolvedIndex
        image_name         = [string](Get-WdsObjectProperty -Object $image -Name 'ImageName')
        image_description  = $description
        architecture       = [string](Get-WdsObjectProperty -Object $image -Name 'Architecture')
        product_name       = [string](Get-WdsObjectProperty -Object $image -Name 'ProductName')
        edition_id         = [string](Get-WdsObjectProperty -Object $image -Name 'EditionId')
        installation_type  = [string](Get-WdsObjectProperty -Object $image -Name 'InstallationType')
        system_root        = [string](Get-WdsObjectProperty -Object $image -Name 'SystemRoot')
        version            = [string](Get-WdsObjectProperty -Object $image -Name 'Version')
        build              = $wimBuild
        image_size_bytes   = $size
        languages          = $languages
        default_language   = [string](Get-WdsObjectProperty -Object $image -Name 'DefaultLanguage')
    }
}

function New-WdsCheck {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][ValidateSet('fail', 'warn', 'info', 'pass')][string]$Severity,
        [Parameter(Mandatory = $true)][string]$Title,
        [AllowEmptyString()][string]$Detail = ''
    )
    return [ordered]@{ id = $Id; category = 'check'; severity = $Severity; title = $Title; detail = $Detail }
}

function Get-WdsSnapshotChecks {
    param(
        [Parameter(Mandatory = $true)]$Snapshot,
        [Parameter(Mandatory = $true)]$Policy
    )
    $checks = New-Object System.Collections.ArrayList
    $w = $Snapshot.windows
    $isOnlineSnapshot = ([string](Get-WdsField $Snapshot 'source.mounted_from' '') -eq 'online')
    $expectedStates = @(Get-WdsExpectedImageStates -Policy $Policy -Snapshot $Snapshot)

    # Component store
    $checkHealth = $Snapshot.component_store.check_health
    $checkStatus = [string](Get-WdsField $checkHealth 'status' 'NotChecked')
    $checkDetail = [string](Get-WdsField $checkHealth 'detail' '')
    switch ($checkStatus) {
        'Healthy' { [void]$checks.Add((New-WdsCheck -Id 'component_store.check_health' -Severity 'pass' -Title 'Component store CheckHealth passed' -Detail 'No component store corruption detected.')) }
        'Repairable' { [void]$checks.Add((New-WdsCheck -Id 'component_store.check_health' -Severity 'warn' -Title 'Component store is repairable' -Detail $checkDetail)) }
        'Unrepairable' { [void]$checks.Add((New-WdsCheck -Id 'component_store.check_health' -Severity 'fail' -Title 'Component store corruption is not repairable' -Detail $checkDetail)) }
        default { [void]$checks.Add((New-WdsCheck -Id 'component_store.check_health' -Severity 'warn' -Title "Component store CheckHealth status: $checkStatus" -Detail $checkDetail)) }
    }
    $scanHealth = $Snapshot.component_store.scan_health
    if ($null -ne $scanHealth) {
        $scanStatus = [string](Get-WdsField $scanHealth 'status' 'Unknown')
        $scanDetail = [string](Get-WdsField $scanHealth 'detail' '')
        switch ($scanStatus) {
            'Healthy' { [void]$checks.Add((New-WdsCheck -Id 'component_store.scan_health' -Severity 'pass' -Title 'Component store deep ScanHealth passed' -Detail 'No component store corruption detected.')) }
            'Repairable' { [void]$checks.Add((New-WdsCheck -Id 'component_store.scan_health' -Severity 'warn' -Title 'Component store deep scan found repairable corruption' -Detail $scanDetail)) }
            'Unrepairable' { [void]$checks.Add((New-WdsCheck -Id 'component_store.scan_health' -Severity 'fail' -Title 'Component store deep scan found unrepairable corruption' -Detail $scanDetail)) }
            default { [void]$checks.Add((New-WdsCheck -Id 'component_store.scan_health' -Severity 'warn' -Title "Component store ScanHealth status: $scanStatus" -Detail $scanDetail)) }
        }
    }

    # Sysprep / setup state
    $imageState = [string](Get-WdsField $w 'image_state' '')
    if ([string]::IsNullOrWhiteSpace($imageState)) {
        $detail = if ($isOnlineSnapshot) { 'ImageState is missing from the live registry.' } else { 'ImageState is missing from the offline registry or the SOFTWARE hive was not readable.' }
        [void]$checks.Add((New-WdsCheck -Id 'readiness.sysprep' -Severity 'warn' -Title 'Image setup state could not be read' -Detail $detail))
    } elseif ($expectedStates -contains $imageState) {
        $title = if ($isOnlineSnapshot) { 'Online system is in an expected setup state' } else { 'Image is in an expected generalized state' }
        [void]$checks.Add((New-WdsCheck -Id 'readiness.sysprep' -Severity 'pass' -Title $title -Detail "ImageState = $imageState"))
    } else {
        $title = if ($isOnlineSnapshot) { 'Online system is not in an expected setup state' } else { 'Image is not in an expected generalized state' }
        [void]$checks.Add((New-WdsCheck -Id 'readiness.sysprep' -Severity 'warn' -Title $title -Detail "ImageState = $imageState; expected one of: $($expectedStates -join ', ')"))
    }

    # Pending reboot
    $pending = $Snapshot.windows.pending_reboot
    $pendingFlags = @()
    if ($pending.cbs_reboot_pending) { $pendingFlags += 'CBS RebootPending' }
    if ($pending.cbs_packages_pending) { $pendingFlags += 'CBS PackagesPending' }
    if ($pending.windows_update_reboot) { $pendingFlags += 'Windows Update RebootRequired' }
    if ($pending.pending_file_rename) { $pendingFlags += 'PendingFileRenameOperations' }
    if ($pendingFlags.Count -gt 0) {
        [void]$checks.Add((New-WdsCheck -Id 'readiness.pending_reboot' -Severity 'fail' -Title 'Pending reboot markers found in image' -Detail ($pendingFlags -join '; ')))
    } else {
        [void]$checks.Add((New-WdsCheck -Id 'readiness.pending_reboot' -Severity 'pass' -Title 'No pending reboot markers found' -Detail ''))
    }

    # Answer file / SetupComplete metadata
    $unattend = $Snapshot.readiness.unattend
    if ($unattend.present) {
        if ($unattend.valid_xml) {
            [void]$checks.Add((New-WdsCheck -Id 'readiness.unattend' -Severity 'pass' -Title 'unattend.xml present and valid XML' -Detail ("Path: {0}; passes: {1}; RunSynchronousCommand entries: {2}" -f $unattend.relative_path, (@($unattend.passes) -join ', '), $unattend.run_synchronous_commands)))
        } else {
            [void]$checks.Add((New-WdsCheck -Id 'readiness.unattend' -Severity 'warn' -Title 'unattend.xml is present but not valid XML' -Detail ("Path: {0}; {1}" -f $unattend.relative_path, $unattend.error)))
        }
    } else {
        [void]$checks.Add((New-WdsCheck -Id 'readiness.unattend' -Severity 'info' -Title 'No unattend.xml inside the image' -Detail 'WDS may supply the answer file at deployment time.'))
    }
    $setupComplete = $Snapshot.readiness.setup_complete
    if ($setupComplete.present) {
        [void]$checks.Add((New-WdsCheck -Id 'readiness.setup_complete' -Severity 'info' -Title 'SetupComplete script present' -Detail ("Path: {0}; {1} bytes" -f $setupComplete.relative_path, $setupComplete.bytes)))
    } else {
        [void]$checks.Add((New-WdsCheck -Id 'readiness.setup_complete' -Severity 'info' -Title 'No SetupComplete script found' -Detail ''))
    }

    # Protected services
    $protected = @($Policy.protectedServices | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $disabledProtected = @()
    foreach ($svc in (Get-WdsList $Snapshot.services.items)) {
        $name = [string](Get-WdsField $svc 'name' '')
        if ($protected -contains $name.ToLowerInvariant() -and (Get-WdsField $svc 'start') -eq 4) {
            $disabledProtected += $name
        }
    }
    if ($disabledProtected.Count -gt 0) {
        [void]$checks.Add((New-WdsCheck -Id 'services.protected' -Severity 'warn' -Title 'Protected services are disabled in the image' -Detail ("Disabled: {0}. Adjust protectedServices in the policy if this is intentional." -f (@($disabledProtected | Sort-Object) -join ', '))))
    } else {
        [void]$checks.Add((New-WdsCheck -Id 'services.protected' -Severity 'pass' -Title 'No protected services are disabled' -Detail ''))
    }

    # Pending package states among updates
    $pendingUpdates = @((Get-WdsList $Snapshot.updates.items) | Where-Object { [string](Get-WdsField $_ 'state') -match '(?i)pending|partially' })
    if ($pendingUpdates.Count -gt 0) {
        [void]$checks.Add((New-WdsCheck -Id 'updates.pending_state' -Severity 'warn' -Title 'Update packages have pending or partial states' -Detail ("Packages: {0}" -f ((@($pendingUpdates | ForEach-Object { Get-WdsField $_ 'name' }) | Select-Object -First 5) -join ', '))))
    } else {
        [void]$checks.Add((New-WdsCheck -Id 'updates.pending_state' -Severity 'pass' -Title 'No update packages in pending or partial states' -Detail 'Servicing looks settled; this does not prove no newer updates are offered by Windows Update/WSUS.'))
    }

    # Component-store efficiency: reclaimable packages and cache are cloned to
    # every deployed machine if they are not cleaned before capture.
    $analysis = Get-WdsField $Snapshot 'component_store.analysis'
    if ($null -ne $analysis) {
        $cleanupRecommended = Get-WdsField $analysis 'cleanup_recommended'
        $cacheBytes = Get-WdsField $analysis 'cache_temporary_bytes'
        $cacheLimit = [double]$Policy.thresholds.componentStoreCacheWarnBytes
        if ($cleanupRecommended -eq $true) {
            [void]$checks.Add((New-WdsCheck -Id 'component_store.cleanup_recommended' -Severity 'warn' -Title 'DISM recommends component store cleanup before capture' -Detail ("Reclaimable packages: {0}; cache/temporary: {1}; backups/disabled features: {2}; last cleanup: {3}. Run DISM /Cleanup-Image /StartComponentCleanup (add /ResetBase only if you accept losing update uninstall) and re-check." -f (Get-WdsField $analysis 'reclaimable_packages'), (Format-WdsBytes -Bytes $cacheBytes), (Format-WdsBytes -Bytes (Get-WdsField $analysis 'backups_disabled_features_bytes')), (Get-WdsField $analysis 'date_last_cleanup'))))
        } elseif ($null -ne $cacheBytes -and [double]$cacheBytes -gt $cacheLimit) {
            [void]$checks.Add((New-WdsCheck -Id 'component_store.cleanup_recommended' -Severity 'warn' -Title 'Component store cache/temporary data is large' -Detail ("{0} vs policy limit {1}. Consider DISM /Cleanup-Image /StartComponentCleanup before capture." -f (Format-WdsBytes -Bytes $cacheBytes), (Format-WdsBytes -Bytes $cacheLimit))))
        } elseif ($cleanupRecommended -eq $false) {
            [void]$checks.Add((New-WdsCheck -Id 'component_store.cleanup_recommended' -Severity 'pass' -Title 'DISM does not recommend component store cleanup' -Detail ("Reclaimable packages: {0}; cache/temporary: {1}; last cleanup: {2}" -f (Get-WdsField $analysis 'reclaimable_packages'), (Format-WdsBytes -Bytes $cacheBytes), (Get-WdsField $analysis 'date_last_cleanup'))))
        }
    }

    # Clone identity: a WSUS client ID baked into the image makes every clone
    # present as the same WSUS client. Sysprep /generalize does not reset it.
    if ([bool](Get-WdsField $Snapshot 'readiness.clone_identity.wsus_client_id_present' $false)) {
        [void]$checks.Add((New-WdsCheck -Id 'readiness.wsus_client_id' -Severity 'warn' -Title 'WSUS client ID is present and would be cloned' -Detail 'Delete SusClientId and SusClientIdValidation under HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate (and stop wuauserv) before capture, so each clone registers as its own WSUS client.'))
    }

    # Footprint checks
    if (-not $Snapshot.footprint.scanned) {
        [void]$checks.Add((New-WdsCheck -Id 'footprint.temp_directory' -Severity 'info' -Title 'Footprint scan skipped' -Detail 'Cache and profile sizes were not checked.'))
    } else {
        $cacheResult = Get-WdsCacheDirectoryBreaches -Snapshot $Snapshot -Policy $Policy
        foreach ($breach in @($cacheResult.breaches)) {
            [void]$checks.Add((New-WdsCheck -Id 'footprint.cache_directory' -Severity 'warn' -Title ("Dumpable cache/setup leftovers over policy limit: {0}" -f $breach.directory) -Detail ("{0} vs limit {1}. Clear before capture if this is cache or setup leftovers; every byte is cloned to every deployed machine." -f (Format-WdsBytes -Bytes $breach.bytes), (Format-WdsBytes -Bytes $breach.limit_bytes))))
        }
        if (@($cacheResult.breaches).Count -eq 0 -and $cacheResult.checked -gt 0) {
            [void]$checks.Add((New-WdsCheck -Id 'footprint.cache_directory' -Severity 'pass' -Title 'Dumpable caches are within policy limits' -Detail ("{0} cache/setup directories checked." -f $cacheResult.checked)))
        }
        $profileCount = Get-WdsField $Snapshot 'footprint.user_profiles.count'
        if ($null -ne $profileCount) {
            $profileLimit = [double]$Policy.thresholds.userProfileCountWarn
            if ([double]$profileCount -gt $profileLimit) {
                [void]$checks.Add((New-WdsCheck -Id 'footprint.user_profiles' -Severity 'warn' -Title 'More user profiles than expected in a golden image' -Detail ("{0} non-default profiles vs policy limit {1}. Leftover build profiles are cloned to every machine and can carry caches and credentials; remove profiles that are not part of the image design." -f $profileCount, $profileLimit)))
            } else {
                [void]$checks.Add((New-WdsCheck -Id 'footprint.user_profiles' -Severity 'pass' -Title 'User profile count is within the policy limit' -Detail ("{0} non-default profiles (limit {1})." -f $profileCount, $profileLimit)))
            }
        }
        $tempBytes = Get-WdsField $Snapshot 'footprint.directories.Windows\Temp.bytes'
        $tempLimit = [double]$Policy.thresholds.tempDirectoryWarnBytes
        if ($null -ne $tempBytes -and [double]$tempBytes -gt $tempLimit) {
            [void]$checks.Add((New-WdsCheck -Id 'footprint.temp_directory' -Severity 'warn' -Title 'Windows\Temp is larger than the policy limit' -Detail ("{0} vs limit {1}" -f (Format-WdsBytes -Bytes $tempBytes), (Format-WdsBytes -Bytes $tempLimit))))
        } else {
            [void]$checks.Add((New-WdsCheck -Id 'footprint.temp_directory' -Severity 'pass' -Title 'Windows\Temp size is within the policy limit' -Detail ("{0} vs limit {1}" -f (Format-WdsBytes -Bytes $tempBytes), (Format-WdsBytes -Bytes $tempLimit))))
        }
    }

    # Collection errors
    $errors = @(Get-WdsList $Snapshot.collection.errors)
    if ($errors.Count -gt 0) {
        $errorText = @($errors | ForEach-Object { '{0}: {1}' -f (Get-WdsField $_ 'section'), (Get-WdsField $_ 'message') })
        [void]$checks.Add((New-WdsCheck -Id 'collection.errors' -Severity 'warn' -Title 'Some collectors did not complete' -Detail (($errorText | Select-Object -First 4) -join ' | ')))
    } else {
        [void]$checks.Add((New-WdsCheck -Id 'collection.errors' -Severity 'pass' -Title 'All collectors completed' -Detail ''))
    }

    return @($checks)
}

function Get-WdsImageHealthSnapshot {
    <#
    .SYNOPSIS
    Captures a read-only health snapshot of a WIM, a mounted image, or the running online Windows system.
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

        [ValidateSet('snapshot', 'release', 'baseline')]
        [string]$Kind = 'snapshot',

        [switch]$Deep,
        [switch]$IncludeInboxDrivers,
        [switch]$SkipHash,
        [switch]$SkipFootprintScan,
        [string]$ScratchPath,
        [string]$PolicyPath
    )

    $runningOnWindows = $true
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $runningOnWindows = [bool]$IsWindows
        if (-not $runningOnWindows -and $PSVersionTable.OS -match 'Windows') { $runningOnWindows = $true }
    }
    if (-not $runningOnWindows) {
        throw 'Image capture requires Windows with the DISM PowerShell module. Comparison and trend reports can run anywhere.'
    }
    if (-not (Test-WdsIsAdministrator)) {
        throw 'Administrator rights are required to mount a WIM, load offline registry hives, or inspect the online system with DISM. Re-run PowerShell as Administrator.'
    }
    $policy = Get-WdsImageHealthPolicy -PolicyPath $PolicyPath
    $isOnline = ($PSCmdlet.ParameterSetName -eq 'Online')

    $started = Get-Date
    $startedUtc = $started.ToUniversalTime()
    $capturedUtc = $startedUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $snapshotId = 'WIH-{0}-{1}' -f $startedUtc.ToString('yyyyMMddTHHmmssZ', [System.Globalization.CultureInfo]::InvariantCulture), ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $totalTimer = [System.Diagnostics.Stopwatch]::StartNew()
    $errors = New-Object System.Collections.ArrayList
    $wimInfo = $null
    $wimFull = $null
    $fileInfo = $null
    $wimSha = $null
    $mountSeconds = $null
    $mountedPathFull = $null
    $mountDir = $null
    $scratchOwned = $false
    $mountedHere = $false
    $inspection = $null
    $onlineDrive = $null
    $onlineArchitecture = $null

    if ($PSCmdlet.ParameterSetName -eq 'Wim') {
        if (-not (Test-Path -LiteralPath $WimPath -PathType Leaf)) { throw "WIM file not found: $WimPath" }
        $wimFull = Resolve-WdsFullPath -Path $WimPath
        try {
            $wimInfo = Get-WdsWimImageInfo -WimPath $wimFull -ImageIndex $ImageIndex -ImageName $ImageName
        } catch {
            throw "Unable to read WIM image information from '$wimFull': $($_.Exception.Message)"
        }
        $fileInfo = Get-Item -LiteralPath $wimFull -ErrorAction Stop
        if (-not $SkipHash) {
            try {
                $wimSha = Get-WdsFileSha256 -Path $wimFull
            } catch {
                [void]$errors.Add([ordered]@{ section = 'wim_hash'; message = [string]$_.Exception.Message })
            }
        }

        # Prepare mount directory
        if ($ScratchPath) {
            $mountDir = Resolve-WdsFullPath -Path $ScratchPath
            if (Test-Path -LiteralPath $mountDir) {
                $existing = @(Get-ChildItem -LiteralPath $mountDir -Force -ErrorAction SilentlyContinue)
                if ($existing.Count -gt 0) { throw "Scratch path must be empty: $mountDir" }
            } else {
                New-Item -ItemType Directory -Path $mountDir -Force | Out-Null
                $scratchOwned = $true
            }
        } else {
            $mountDir = Join-Path ([System.IO.Path]::GetTempPath()) ("WDSImageHealthMount_" + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $mountDir -Force | Out-Null
            $scratchOwned = $true
        }

        $mountTimer = [System.Diagnostics.Stopwatch]::StartNew()
        $captureError = $null
        $dismountError = $null
        try {
            Mount-WindowsImage -ImagePath $wimFull -Index ([uint32]$wimInfo.image_index) -Path $mountDir -ReadOnly -ErrorAction Stop | Out-Null
            $mountedHere = $true
            $mountTimer.Stop()
            $mountSeconds = [math]::Round($mountTimer.Elapsed.TotalSeconds, 1)
            $inspection = Get-WdsMountedInspection -MountedPath $mountDir -Deep:$Deep -IncludeInboxDrivers:$IncludeInboxDrivers -SkipFootprintScan:$SkipFootprintScan -Policy $policy
        } catch {
            $captureError = $_
        } finally {
            if ($mountedHere) {
                try {
                    Dismount-WindowsImage -Path $mountDir -Discard -ErrorAction Stop | Out-Null
                } catch {
                    $dismountError = $_
                }
            }
            if ($scratchOwned -and (Test-Path -LiteralPath $mountDir)) {
                $remaining = @(Get-ChildItem -LiteralPath $mountDir -Force -ErrorAction SilentlyContinue)
                if ($remaining.Count -eq 0) { Remove-Item -LiteralPath $mountDir -Force -ErrorAction SilentlyContinue }
            }
        }
        if ($captureError) {
            if ($dismountError) {
                throw "Capture failed: $($captureError.Exception.Message) (Dismount also reported: $($dismountError.Exception.Message))"
            }
            throw $captureError
        }
        if ($dismountError) {
            throw "The snapshot was inspected but dismounting '$mountDir' failed: $($dismountError.Exception.Message). Run 'Get-WindowsImage -Mounted' and dismount it with 'Dismount-WindowsImage -Path ... -Discard'."
        }
    } elseif ($isOnline) {
        $systemDrive = $env:SystemDrive
        if ([string]::IsNullOrWhiteSpace($systemDrive)) { $systemDrive = 'C:' }
        $rootPath = $systemDrive.TrimEnd('\') + '\'
        if (-not (Test-Path -LiteralPath (Join-Path $rootPath 'Windows\System32') -PathType Container)) {
            throw "Online system root does not look like a Windows installation (missing Windows\System32): $rootPath"
        }
        $mountedPathFull = $rootPath
        $onlineDrive = Get-WdsOnlineDriveInfo -SystemDrive $systemDrive
        $archRaw = $env:PROCESSOR_ARCHITEW6432
        if ([string]::IsNullOrWhiteSpace($archRaw)) { $archRaw = $env:PROCESSOR_ARCHITECTURE }
        $onlineArchitecture = ConvertTo-WdsOnlineArchitecture -Architecture $archRaw
        $inspection = Get-WdsMountedInspection -MountedPath $rootPath -Online -Deep:$Deep -IncludeInboxDrivers:$IncludeInboxDrivers -SkipFootprintScan:$SkipFootprintScan -Policy $policy
    } else {
        if (-not (Test-Path -LiteralPath $MountedPath -PathType Container)) { throw "Mounted image path not found: $MountedPath" }
        $mountedPathFull = Resolve-WdsFullPath -Path $MountedPath
        if (-not (Test-Path -LiteralPath (Join-Path $mountedPathFull 'Windows\System32') -PathType Container)) {
            throw "Mounted path does not look like a Windows image root (missing Windows\System32): $mountedPathFull"
        }
        $inspection = Get-WdsMountedInspection -MountedPath $mountedPathFull -Deep:$Deep -IncludeInboxDrivers:$IncludeInboxDrivers -SkipFootprintScan:$SkipFootprintScan -Policy $policy
    }

    foreach ($e in (Get-WdsList $inspection.errors)) { [void]$errors.Add($e) }

    # ---- Assemble the snapshot ----
    $regWindows = $inspection.registry.windows
    $build = if ($null -ne $regWindows.build) { [string]$regWindows.build } elseif ($wimInfo -and $wimInfo.build) { [string]$wimInfo.build } else { $null }
    $ubr = $regWindows.ubr
    $fullBuild = $null
    if ($build -and $null -ne $ubr) { $fullBuild = "$build.$ubr" }
    elseif ($regWindows.build_lab) { $fullBuild = [string]$regWindows.build_lab }
    elseif ($build) { $fullBuild = $build }

    $productName = $null
    if ($wimInfo -and $wimInfo.product_name -and $wimInfo.product_name -match '(?i)Windows') { $productName = $wimInfo.product_name }
    if (-not $productName -and $regWindows.product_name) { $productName = [string]$regWindows.product_name }
    if (-not $productName -and $wimInfo) { $productName = $wimInfo.product_name }
    $editionId = if ($regWindows.edition_id) { [string]$regWindows.edition_id } elseif ($wimInfo) { $wimInfo.edition_id } else { $null }
    $installationType = if ($regWindows.installation_type) { [string]$regWindows.installation_type } elseif ($wimInfo) { $wimInfo.installation_type } else { $null }
    $architecture = if ($isOnline) { $onlineArchitecture } elseif ($wimInfo) { $wimInfo.architecture } else { $null }
    $systemRoot = if ($wimInfo -and $wimInfo.system_root) { $wimInfo.system_root } else { 'Windows' }

    $windows = [ordered]@{
        product_name      = $productName
        registry_product_name = $regWindows.product_name
        edition_id        = $editionId
        display_version   = $regWindows.display_version
        build             = $build
        ubr               = $ubr
        full_build        = $fullBuild
        build_lab         = $regWindows.build_lab
        architecture      = $architecture
        installation_type = $installationType
        system_root       = $systemRoot
        image_state       = $regWindows.image_state
        sysprep           = $inspection.registry.sysprep
        pending_reboot    = $inspection.registry.pending_reboot
    }

    $source = [ordered]@{
        wim_path             = $wimFull
        wim_file_name        = if ($wimFull) { [System.IO.Path]::GetFileName($wimFull) } else { $null }
        image_index          = if ($wimInfo) { $wimInfo.image_index } else { $null }
        image_name           = if ($wimInfo) { $wimInfo.image_name } elseif ($isOnline) { 'Live online system' } else { $null }
        image_description    = if ($wimInfo) { $wimInfo.image_description } elseif ($isOnline) { "Online inspection of $env:COMPUTERNAME" } else { $null }
        architecture         = if ($wimInfo) { $wimInfo.architecture } elseif ($isOnline) { $onlineArchitecture } else { $null }
        wim_size_bytes       = if ($fileInfo) { [long]$fileInfo.Length } else { $null }
        wim_last_write_utc   = if ($fileInfo) { $fileInfo.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture) } else { $null }
        wim_sha256           = $wimSha
        wim_hash_skipped     = [bool]$SkipHash
        image_size_bytes     = if ($wimInfo) { $wimInfo.image_size_bytes } else { $null }
        languages            = if ($wimInfo) { @($wimInfo.languages) } else { @() }
        default_language     = if ($wimInfo) { $wimInfo.default_language } else { $null }
        mounted_from         = if ($PSCmdlet.ParameterSetName -eq 'Wim') { 'wim' } elseif ($isOnline) { 'online' } else { 'mounted_path' }
        mounted_path         = $mountedPathFull
        mount_read_only      = if ($PSCmdlet.ParameterSetName -eq 'Wim') { $true } else { $null }
        mount_seconds        = $mountSeconds
        online               = [bool]$isOnline
        computer_name        = if ($isOnline) { $env:COMPUTERNAME } else { $null }
        system_drive         = if ($isOnline -and $onlineDrive) { $onlineDrive.system_drive } else { $null }
        system_drive_total_bytes = if ($isOnline -and $onlineDrive) { $onlineDrive.total_bytes } else { $null }
        system_drive_free_bytes  = if ($isOnline -and $onlineDrive) { $onlineDrive.free_bytes } else { $null }
        system_drive_used_bytes  = if ($isOnline -and $onlineDrive) { $onlineDrive.used_bytes } else { $null }
    }

    $readiness = [ordered]@{
        image_state      = $regWindows.image_state
        sysprep          = $inspection.registry.sysprep
        pending_reboot   = $inspection.registry.pending_reboot
        unattend         = $inspection.unattend
        setup_complete   = $inspection.setup_complete
        clone_identity   = $inspection.registry.clone_identity
    }

    $snapshot = [ordered]@{
        schema           = $script:WdsHealthSchema
        snapshot_id      = $snapshotId
        label            = if ([string]::IsNullOrWhiteSpace($Label)) { $null } else { $Label }
        kind             = $Kind
        captured_utc     = $capturedUtc
        tool             = [ordered]@{
            name               = $script:WdsHealthToolName
            version            = $script:WdsHealthVersion
            powershell_version = $PSVersionTable.PSVersion.ToString()
            host_name          = $env:COMPUTERNAME
            user_name          = $env:USERNAME
        }
        source           = $source
        windows          = $windows
        readiness        = $readiness
        component_store  = $inspection.component_store
        packages         = $inspection.packages
        updates          = $inspection.updates
        features         = $inspection.features
        capabilities     = $inspection.capabilities
        drivers          = $inspection.drivers
        provisioned_apps = $inspection.provisioned_apps
        services         = $inspection.services
        key_components   = $inspection.key_components
        footprint        = $inspection.footprint
        checks           = @()
        summary          = [ordered]@{}
        collection       = [ordered]@{
            options          = [ordered]@{
                deep                   = [bool]$Deep
                include_inbox_drivers  = [bool]$IncludeInboxDrivers
                skip_hash              = [bool]$SkipHash
                skip_footprint_scan    = [bool]$SkipFootprintScan
                mount_path_supplied    = ($PSCmdlet.ParameterSetName -eq 'Mounted')
                online                 = [bool]$isOnline
            }
            errors           = @($errors)
            duration_seconds = [math]::Round($totalTimer.Elapsed.TotalSeconds, 1)
            inspection_seconds = $inspection.duration_seconds
        }
    }

    $checks = Get-WdsSnapshotChecks -Snapshot $snapshot -Policy $policy
    $snapshot.checks = @($checks)
    $counts = Get-WdsFindingCounts -Findings $checks
    $result = Get-WdsResultFromFindings -Findings $checks
    $overall = switch ($result) { 'fail' { 'critical' } 'warning' { 'warning' } default { 'healthy' } }
    $snapshot.summary = [ordered]@{
        overall  = $overall
        result   = $result
        counts   = $counts
        metrics  = Get-WdsSnapshotMetrics -Snapshot $snapshot
    }

    $totalTimer.Stop()
    $snapshot.collection.duration_seconds = [math]::Round($totalTimer.Elapsed.TotalSeconds, 1)
    return $snapshot
}

function Save-WdsImageHealthSnapshot {
    param(
        [Parameter(Mandatory = $true)]$Snapshot,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $fullPath = Resolve-WdsFullPath -Path $Path
    Write-WdsJsonFile -Path $fullPath -InputObject $Snapshot
    return $fullPath
}

function Read-WdsImageHealthSnapshot {
    param([Parameter(Mandatory = $true)][string]$Path)
    $fullPath = Resolve-WdsFullPath -Path $Path
    $snapshot = Read-WdsJsonFile -Path $fullPath
    $schema = [string](Get-WdsField $snapshot 'schema' '')
    if ($schema -ne $script:WdsHealthSchema) {
        throw "Unsupported snapshot schema '$schema' in $fullPath (expected $($script:WdsHealthSchema))."
    }
    return $snapshot
}
