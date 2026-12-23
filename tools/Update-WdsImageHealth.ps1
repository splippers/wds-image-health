#requires -Version 5.1
<#
.SYNOPSIS
Sync the WDS Image Health code tree from GitHub (main branch or latest release).

.DESCRIPTION
Downloads the GitHub archive for the resolved commit, runs the offline test suite against the
downloaded tree BEFORE syncing (a failing download leaves the existing tree untouched), copies the
code tree over the target directory without deleting unrelated files, and records the synced commit
in .synced-commit. The health store is never inside the code tree by default and is not touched by
this script.

.PARAMETER TargetPath
Code directory to update. Defaults to the parent directory of this script.

.PARAMETER Repository
GitHub repository in owner/name form. Defaults to splippers/wds-image-health.

.PARAMETER Branch
Branch to resolve on the Main channel. Defaults to main.

.PARAMETER Channel
Main (default) syncs the latest commit on -Branch. Release syncs the commit behind the
latest published GitHub release tag instead, so a VM only receives tagged, released code.
Use Release once a first release exists; Main remains the default for back-compatibility.

.PARAMETER SkipTests
Skip running tests\Invoke-WdsImageHealthTests.ps1 against the downloaded tree before syncing.
#>
[CmdletBinding()]
param(
    [string]$TargetPath = (Split-Path -Parent $PSScriptRoot),
    [string]$Repository = 'splippers/wds-image-health',
    [string]$Branch = 'main',
    [ValidateSet('Main', 'Release')][string]$Channel = 'Main',
    [switch]$SkipTests
)

$ErrorActionPreference = 'Stop'
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    # Older PowerShell/.NET builds may not allow changing the protocol list; keep the default.
}

$tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('wds-update-' + [guid]::NewGuid().ToString('N'))
$exitCode = 0
try {
    $target = [System.IO.Path]::GetFullPath($TargetPath)
    if (-not (Test-Path -LiteralPath $target -PathType Container)) {
        New-Item -ItemType Directory -Path $target -Force | Out-Null
    }
    if ([string]::IsNullOrWhiteSpace($Repository) -or $Repository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        throw "Invalid GitHub repository '$Repository'. Use owner/name."
    }
    if ([string]::IsNullOrWhiteSpace($Branch) -or $Branch -notmatch '^[A-Za-z0-9_./-]+$') {
        throw "Invalid branch name '$Branch'."
    }

    $headers = @{
        'User-Agent' = 'wds-image-health-updater'
        'Accept'     = 'application/vnd.github+json'
    }
    $ref = $Branch
    if ($Channel -eq 'Release') {
        $releaseUri = "https://api.github.com/repos/$Repository/releases/latest"
        try {
            $releaseInfo = Invoke-RestMethod -Uri $releaseUri -Headers $headers -ErrorAction Stop
        } catch {
            throw "No published GitHub release found for $Repository (or the release lookup failed: $($_.Exception.Message)). Publish a release first, or use -Channel Main."
        }
        $ref = [string]$releaseInfo.tag_name
        if ([string]::IsNullOrWhiteSpace($ref) -or $ref -notmatch '^[A-Za-z0-9_./-]+$') {
            throw "GitHub returned an invalid release tag '$ref' for $Repository."
        }
    }
    $commitUri = "https://api.github.com/repos/$Repository/commits/$ref"
    $commitInfo = Invoke-RestMethod -Uri $commitUri -Headers $headers -ErrorAction Stop
    $sha = [string]$commitInfo.sha
    if ($sha -notmatch '^[0-9a-fA-F]{40}$') {
        throw "GitHub did not return a valid commit SHA for $Repository $Branch."
    }
    $sha = $sha.ToLowerInvariant()

    Write-Host ''
    Write-Host 'WDS image health update' -ForegroundColor Cyan
    Write-Host ("  Repository : {0} ({1}: {2})" -f $Repository, $Channel, $ref)
    Write-Host ("  Commit     : {0}" -f $sha)
    Write-Host ("  Target     : {0}" -f $target)

    New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null
    $zipPath = Join-Path $tmpRoot 'repo.zip'
    $extractPath = Join-Path $tmpRoot 'extract'
    $archiveUri = "https://github.com/$Repository/archive/$sha.zip"
    Invoke-WebRequest -UseBasicParsing -Uri $archiveUri -OutFile $zipPath -ErrorAction Stop
    Expand-Archive -LiteralPath $zipPath -DestinationPath $extractPath -Force -ErrorAction Stop

    $roots = @(Get-ChildItem -LiteralPath $extractPath -Directory | Select-Object -First 1)
    if ($roots.Count -eq 0) {
        throw 'Downloaded archive was empty.'
    }
    $source = $roots[0].FullName
    foreach ($required in @('WdsImageHealth.psm1', 'lib\Workflow.ps1', 'tests\Invoke-WdsImageHealthTests.ps1')) {
        if (-not (Test-Path -LiteralPath (Join-Path $source $required) -PathType Leaf)) {
            throw "Downloaded archive is missing required file '$required'."
        }
    }

    if (-not $SkipTests) {
        Write-Host ''
        Write-Host 'Running test suite against the downloaded tree (before syncing)...'
        $downloadedTestScript = Join-Path $source 'tests\Invoke-WdsImageHealthTests.ps1'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $downloadedTestScript
        $downloadedTestExit = $LASTEXITCODE
        if ($downloadedTestExit -ne 0) {
            throw "Test suite failed with exit code $downloadedTestExit for commit $sha. Nothing was synced; the existing tree at $target is untouched."
        }
    }

    # Avoid overwriting the running update.cmd batch file. If it changed upstream, stage the new
    # launcher next to it so the user can replace it after this command exits.
    $sourceUpdateCmd = Join-Path $source 'update.cmd'
    $targetUpdateCmd = Join-Path $target 'update.cmd'
    $launcherDiffers = $false
    if (Test-Path -LiteralPath $sourceUpdateCmd -PathType Leaf) {
        if (Test-Path -LiteralPath $targetUpdateCmd -PathType Leaf) {
            $sourceHash = (Get-FileHash -LiteralPath $sourceUpdateCmd -Algorithm SHA256).Hash
            $targetHash = (Get-FileHash -LiteralPath $targetUpdateCmd -Algorithm SHA256).Hash
            $launcherDiffers = ($sourceHash -ne $targetHash)
        } else {
            $launcherDiffers = $true
        }
    }

    $robocopyArgs = @(
        $source, $target,
        '/E', '/R:2', '/W:1',
        '/NFL', '/NDL', '/NJH', '/NJS', '/NP',
        '/XF', 'update.cmd'
    )
    $robocopyOutput = @(& robocopy.exe @robocopyArgs 2>&1)
    $robocopyExit = $LASTEXITCODE
    if ($robocopyExit -ge 8) {
        throw ("robocopy failed with exit code {0}: {1}" -f $robocopyExit, ($robocopyOutput -join ' '))
    }

    if ($launcherDiffers) {
        $stagedLauncher = Join-Path $target 'update.cmd.new'
        Copy-Item -LiteralPath $sourceUpdateCmd -Destination $stagedLauncher -Force
        Write-Host ("  NOTICE   : update.cmd changed upstream; new launcher written to {0}" -f $stagedLauncher) -ForegroundColor Yellow
        Write-Host '             Replace update.cmd with update.cmd.new after this command exits.' -ForegroundColor Yellow
    }

    $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $markerPath = Join-Path $target '.synced-commit'
    Set-Content -LiteralPath $markerPath -Value ("{0} {1} ({2})" -f $sha, $ref, $Channel), $stamp -Encoding ASCII

    $version = ''
    try {
        $moduleText = Get-Content -LiteralPath (Join-Path $target 'WdsImageHealth.psm1') -Raw
        if ($moduleText -match "WdsHealthVersion\s*=\s*'([^']+)'") { $version = $Matches[1] }
    } catch {
    }

    Write-Host ''
    Write-Host 'WDS image health is up to date.' -ForegroundColor Green
    Write-Host ("  Commit  : {0} ({1}: {2})" -f $sha, $Channel, $ref)
    if ($version) { Write-Host ("  Version : {0}" -f $version) }
    Write-Host ("  Marker  : {0}" -f $markerPath)
    Write-Host 'Start a new PowerShell/Command Prompt session before running the updated scripts.'
    Write-Host ''
} catch {
    [Console]::Error.WriteLine("ERROR: " + $_.Exception.Message)
    $exitCode = 1
} finally {
    if (Test-Path -LiteralPath $tmpRoot) {
        Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode
