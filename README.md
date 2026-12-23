# WDS Image Health

Read-only health capture, release gating, comparison and trend reporting for WDS Windows 11
images (`install.wim`) and live pre-capture VMs.

It answers the golden-image question — *am I ready to capture?* — before sysprep/capture:
is servicing settled with no pending reboot, is the component store as lean as DISM can make
it (reclaimable packages, cache/temporary data), have dumpable caches and setup leftovers
(Windows Update download cache, Delivery Optimization, logs, `Windows.old`, crash dumps,
Defender history/quarantine, leftover user profiles) been cleared, and is anything baked in
that would be cloned to every machine (for example a WSUS client ID)? At wide-rollout scale
(1,000+ clones) every wasted megabyte and every duplicated identity is multiplied, so those
absolute limits gate the release check even when the baseline had the same bloat. The tool is
read-only: it reports what to clean or update, it never cleans or updates anything itself, and
it cannot prove no newer updates are offered by Windows Update/WSUS — check that on the VM.

The workflow is:

1. Capture a **baseline** once with `New-WdsImageBaseline.ps1` (from a WIM, a mounted image, or
   directly from the running VM with `-Online`).
2. Before image capture, run `Test-WdsImageRelease.ps1 -Online` directly on the prepared VM to
   verify that every prep step matches the baseline (updates, drivers, apps, features, services,
   readiness/answer files, pending reboot, component-store health and footprint) and that the
   absolute capture-readiness limits pass (caches dumped, component-store cleanup not
   recommended, profile count sane, no cloned WSUS client ID).
3. For each released WIM, run `Test-WdsImageRelease.ps1` against the same health store. It captures
   a snapshot and compares it with both `baseline.json` and the previous release snapshot.
4. Periodically run `Get-WdsImageHealthTrend.ps1` to produce a chronological trend across all stored
   snapshots.
5. After a planned platform change, re-baseline with `-Force`. The old baseline is archived.

The source WIM is never modified: it is mounted with `Mount-WindowsImage -ReadOnly` and always
dismounted with `-Discard`. Offline `SOFTWARE` and `SYSTEM` registry hives are copied to a temporary
directory before being loaded, and temporary files are cleaned up afterwards. `-Online` mode never
mounts anything and only reads the live system (registry, files and DISM `/Online` queries).

## Prerequisites

- **Windows** with the **DISM PowerShell module** (`Import-Module Dism`), such as Windows 10/11 or
  Windows Server with the Windows ADK/DISM tools available.
- An **elevated (Administrator) PowerShell** session. Mounting a WIM, loading offline registry
  hives and running DISM `/Online` health queries require administrator rights.
- **Windows PowerShell 5.1+** or **PowerShell 7+**.
- Enough free space for the read-only mount scratch directory, plus space for the health store
  (snapshots contain inventory JSON; WIM files are not copied into the store).
- One capture source: a **WIM** file (not an ESD), an already **mounted image**, or `-Online` to
  inspect the current VM. For WIM capture, use `Get-WindowsImage -ImagePath <wim>` to list image
  indexes and names; pass the desired index with `-ImageIndex` or the exact name with `-ImageName`.

Capture itself requires Windows. Reading, comparing and trending previously saved snapshot JSON can
run on any platform supported by PowerShell (including Linux with `pwsh`).

## Quick start

For the live-VM `.cmd` shortcut workflow and one-time GitHub sync, see **[GUIDANCE.md](GUIDANCE.md)**.

Run from the `wds-image-health` directory (or use full paths), in an elevated PowerShell window:

```powershell
# 1. Capture the baseline once. -Deep adds DISM ScanHealth and is recommended.
.\New-WdsImageBaseline.ps1 `
    -WimPath D:\Images\Win11-24H2-Baseline.wim `
    -ImageIndex 1 `
    -Label '2026.11-baseline' `
    -StorePath D:\WDS\ImageHealth `
    -Deep

# 2. Gate each release against baseline + previous release.
.\Test-WdsImageRelease.ps1 `
    -WimPath D:\Images\Win11-24H2-2026.12.wim `
    -ImageIndex 1 `
    -Label '2026.12' `
    -StorePath D:\WDS\ImageHealth `
    -Deep

# 3. Build the chronological trend report (run before any re-baseline).
.\Get-WdsImageHealthTrend.ps1 -StorePath D:\WDS\ImageHealth
```

Strict CI gating (warnings fail too):

```powershell
.\Test-WdsImageRelease.ps1 `
    -WimPath D:\Images\Win11-24H2-2026.12.wim `
    -Label '2026.12' `
    -StorePath D:\WDS\ImageHealth `
    -Deep -FailOnWarning
```

Ad-hoc snapshot without comparing:

```powershell
.\Get-WdsImageHealthSnapshot.ps1 `
    -WimPath D:\Images\Win11-24H2.wim `
    -ImageIndex 1 `
    -Label 'investigation' `
    -OutputPath D:\Temp\Win11-investigation.json
```

Pre-capture check directly on the prepared VM (no WIM yet):

```powershell
# On a known-good reference VM after all prep steps, capture the desired live baseline.
.\New-WdsImageBaseline.ps1 -Online -Label 'prep-baseline' -StorePath C:\WdsImageHealth -Deep

# Copy the health store (or at least baseline.json) to the target VM, then before sysprep/capture:
.\Test-WdsImageRelease.ps1 -Online -Label 'vm01-precapture' -StorePath C:\WdsImageHealth -Deep -FailOnWarning

# Or inspect the live VM without comparing to a baseline:
.\Get-WdsImageHealthSnapshot.ps1 -Online -Label 'vm01-prep-check' -StorePath C:\WdsImageHealth -Deep
```

`-Online` captures the same OS, readiness, package/update, feature, capability, driver, provisioned
app, service, key component, component-store and footprint data from the running system. Use a
baseline that represents the desired prepared state (for example from a golden/reference VM), so
the release check reports missing or unexpected prep changes. The live system is never modified.

Compare two saved snapshots (and optionally a previous release):

```powershell
.\Compare-WdsImageHealth.ps1 `
    -Baseline D:\WDS\ImageHealth\baseline.json `
    -Previous D:\WDS\ImageHealth\snapshots\2026-11.json `
    -Current D:\WDS\ImageHealth\snapshots\2026-12.json `
    -OutputDirectory D:\WDS\ImageHealth\reports `
    -FailOnWarning
```

Re-baseline after a planned platform change:

```powershell
.\New-WdsImageBaseline.ps1 `
    -WimPath D:\Images\Win11-24H2-2027.01-Baseline.wim `
    -ImageIndex 1 `
    -Label '2027.01-baseline' `
    -StorePath D:\WDS\ImageHealth `
    -Deep -Force
```

## Windows `.cmd` shortcuts (live VM workflow)

For live Hyper-V VM pre-capture checks, use the `.cmd` wrappers in the repository root from an
**elevated Command Prompt**. They default the health store to `C:\WdsImageHealth`; override it for
the current window with `set WDS_HEALTH_STORE=D:\OtherStore` if needed. Every capture wrapper
uses `-Online`, `-Deep`, and Windows PowerShell (`powershell.exe`).

| Command | What it does |
| --- | --- |
| `update.cmd [main\|release]` | Downloads the latest `main` commit from GitHub (or, with `release`, the commit behind the latest published GitHub release), runs the test suite against the downloaded tree **before** syncing it, then syncs the code tree without touching the health store and writes `.synced-commit`. A failing download leaves the existing tree untouched. |
| `baseline.cmd [label] [force] [allow-unhealthy]` | Captures the live baseline with `-Deep`. Pass `force` to replace an existing baseline via `-Force` (the old one is archived). A `CRITICAL` capture is refused (exit `2`, existing baseline untouched) unless `allow-unhealthy` is passed. |
| `check.cmd [label]` | Main pre-capture gate: captures a live snapshot, compares against `baseline.json` and the previous snapshot, writes reports, and exits `2` on fail or warning (`-FailOnWarning`). |
| `snapshot.cmd [label]` | Captures a live snapshot only (no comparison). |
| `compare.cmd [current.json] [previous.json]` | Recompares the latest stored snapshot (plus the one before it) against `baseline.json`, or explicit current/previous snapshot files. Reports go to `<StorePath>\reports`. |
| `trend.cmd` | Builds the chronological trend report in `<StorePath>\reports`. |

Typical sequence:

```bat
update.cmd
baseline.cmd golden
check.cmd vm01-precapture
trend.cmd
```

After an intentional platform change: `trend.cmd` first, then `baseline.cmd golden-2027.01 force`.

- If `update.cmd` detects that the upstream `update.cmd` itself changed, it writes the new launcher
  to `update.cmd.new` so the currently running batch file is not overwritten; replace it after the
  command finishes. Other code files are updated immediately.
- Keep the health store outside the code tree (the default `C:\WdsImageHealth` is fine).
- Exit codes from `check.cmd` and `compare.cmd` match the PowerShell scripts: `0` pass, `2` gate
  failure, `1` runtime/capture error.

## Scripts and parameters

| Script | Purpose |
| --- | --- |
| `New-WdsImageBaseline.ps1` | Capture a snapshot, store it as `baseline.json`, archive any old baseline when `-Force` is used. |
| `Test-WdsImageRelease.ps1` | Capture a release snapshot, compare vs baseline and previous release, write reports, and return the gate exit code. |
| `Get-WdsImageHealthSnapshot.ps1` | Capture a snapshot without comparing. Useful for ad-hoc inspection or later offline comparison. |
| `Compare-WdsImageHealth.ps1` | Compare saved JSON snapshots and write Markdown/HTML/JSON reports. Can gate with the same exit codes. |
| `Get-WdsImageHealthTrend.ps1` | Build and write a trend report across `baseline.json` and `snapshots\*.json`. |

### Capture parameters

Used by `New-WdsImageBaseline.ps1`, `Get-WdsImageHealthSnapshot.ps1` and `Test-WdsImageRelease.ps1`:

| Parameter | Description |
| --- | --- |
| `-WimPath <path>` | WIM file to inspect. Required unless `-MountedPath` or `-Online` is used. Mounted read-only. |
| `-ImageIndex <int>` | Image index in the WIM. Defaults to `1`. |
| `-ImageName <name>` | Image name in the WIM; overrides `-ImageIndex` when supplied. |
| `-MountedPath <path>` | Root of an already-mounted Windows image. WIM metadata and WIM hash are unavailable in this mode. The path must contain `Windows\System32`. |
| `-Online` | Inspect the running Windows VM directly without mounting a WIM. Requires elevated PowerShell on Windows. Ideal for checking VM prep before sysprep/image capture. No WIM metadata/hash is available; live `computer_name`, `system_drive` and drive size/free/used bytes are recorded in `source`. |
| `-Label <text>` | Human-readable label stored in the snapshot and used in file names/reports. |
| `-StorePath <dir>` | Health store directory. Defaults to `.\WdsImageHealth`. |
| `-Deep` | Also runs `dism /Cleanup-Image /ScanHealth` on the mounted image or online system. Slower; recommended for gating. |
| `-IncludeInboxDrivers` | Include Microsoft inbox drivers in the driver inventory. By default only third-party/injected drivers are inventoried. |
| `-SkipHash` | Skip SHA256 hashing of the WIM file (faster, but loses byte-identical detection). |
| `-SkipFootprintScan` | Skip directory size/file/directory counting. Snapshot checks will note the skipped scan. |
| `-ScratchPath <dir>` | Empty local directory to use as the mount point. Defaults to a unique directory under `%TEMP%`. Must be empty. |
| `-PolicyPath <file>` | Optional policy JSON override. Defaults to `wds-health-policy.json` next to the module. |

Additional parameters:

- `New-WdsImageBaseline.ps1`: `-Force` replaces an existing `baseline.json` after copying it to
  `archive\`. `-AllowUnhealthyBaseline` installs a baseline whose capture health is `CRITICAL`;
  without it, a critical capture is refused, `baseline.json` is not created or replaced, and the
  script exits `2`.
- `Get-WdsImageHealthSnapshot.ps1`: `-OutputPath <file>` writes to an explicit file instead of
  `snapshots\<stem>.json` under the store.
- `Test-WdsImageRelease.ps1`: `-FailOnWarning` treats warnings as gate failures.
- `Compare-WdsImageHealth.ps1`: `-Baseline <file>`, `-Current <file>`, optional `-Previous <file>`,
  `-PolicyPath`, `-OutputDirectory`, `-NameBase`, `-FailOnWarning`. Default output directory is
  `reports\` next to the current snapshot.
- `Get-WdsImageHealthTrend.ps1`: `-StorePath`, optional `-OutputDirectory` (defaults to
  `<StorePath>\reports`), `-PolicyPath`, `-NameBase` (defaults to `trend`).

## What is captured

Each snapshot is stored as JSON (`wds-image-health/1`) and includes:

- **Source metadata**: for WIM capture, WIM path/name, image index, image name/description,
  architecture, WIM size, uncompressed image size, languages, WIM last-write time, SHA256 (unless
  skipped), read-only mount flag and capture timings. For `-Online`, the fields record
  `mounted_from = "online"`, computer name, system drive and drive total/free/used bytes instead
  of WIM metadata. `Capture mode` and `Computer` are shown in comparison reports.
- **OS identity**: product name, edition ID, display version, build, UBR, full build, BuildLabEx,
  architecture, installation type and `ImageState`.
- **Sysprep/readiness**: sysprep `GeneralizationState`/`CleanupState`/`ResealState` (SYSTEM hive
  preferred, `ImageState` fallback), pending reboot markers (CBS `RebootPending`, `PackagesPending`,
  Windows Update `RebootRequired`, `PendingFileRenameOperations`).
- **Answer file metadata**: `unattend.xml` presence, relative path, byte count, SHA256, XML
  validity, pass names, `RunSynchronousCommand` count, and booleans for AutoLogon, ProductKey and
  ComputerName configuration. **Answer file contents and secret values are never stored.**
- **SetupComplete metadata**: presence, path, bytes and SHA256 for
  `Windows\Setup\Scripts\SetupComplete.cmd`/`.ps1`.
- **Component store**: DISM `CheckHealth` result by default; `ScanHealth` result when `-Deep` is
  used; plus `AnalyzeComponentStore` on every capture (actual/shared/backups/cache sizes, date
  of last cleanup, reclaimable package count, cleanup-recommended flag) so a bloated WinSxS is
  visible before capture, not after rollout.
- **Packages and updates**: all OS packages with state/release type, update count and KB/package
  inventory, plus count by package state.
- **Optional features and capabilities**: inventory with state and enabled/installed counts.
- **Drivers**: third-party/injected drivers (identity, original file name, provider, class,
  version, date, boot-critical flag, inbox flag). Use `-IncludeInboxDrivers` to include inbox
  drivers.
- **Provisioned AppX apps**: display name, package name, version, architecture, publisher ID.
- **Services and drivers**: service name, start mode, type, delayed-auto flag, image path
  and kind, read from the offline SYSTEM hive (or live `HKLM\SYSTEM` with `-Online`).
- **Key component versions**: Windows kernel, Windows PowerShell, .NET Framework release/version,
  installed .NET runtimes, Edge, WebView2 and Defender engine.
- **Footprint**: bytes, files, directories and scan errors for `Windows`, `Windows\WinSxS`,
  `Windows\Installer`, `Windows\SoftwareDistribution` (including its `Download` and
  `DeliveryOptimization` caches), `Windows\Temp`, `Windows\Logs`, `Windows\Panther`,
  `Windows\Minidump`, `Windows\servicing\LCU`, `Windows.old`, Defender scan history/quarantine,
  `ProgramData\Package Cache`, `Program Files`, `Program Files (x86)`, `ProgramData` and
  `Users`, plus a count of non-default user profiles (names are not stored).
- **Clone identity**: booleans only — whether a WSUS `SusClientId` is present (sysprep
  `/generalize` does not reset it, so it would be cloned to every machine) and whether WSUS
  policy is configured. Identity values themselves are never stored.
- **Collection status**: per-section collection errors (collectors that fail are recorded rather
  than aborting the whole capture) and capture durations.
- **Snapshot checks**: capture-time checks for component-store health, sysprep state, pending reboot
  markers, unattend/SetupComplete, protected services, pending update states, `Windows\Temp` size
  and collection errors. Snapshot summary is `healthy`, `warning` or `critical`.

## Comparisons, findings and severity

`Test-WdsImageRelease.ps1` and `Compare-WdsImageHealth.ps1` produce findings at three severities:

- `fail` — blocking baseline regression or unhealthy image condition.
- `warn` — something changed or is questionable and needs review.
- `info` — expected/informational change (for example a newer UBR or added update).

Summary result is `fail` if any `fail` finding exists, `warning` if any `warn`, otherwise `pass`.
The gate is based on findings **vs baseline** (`-FailOnWarning` makes warnings blocking too).

Comparison findings cover:

- **Identity/OS**: architecture/edition/product changes, feature-build changes, UBR decrease,
  display version change, and an informational finding when the capture mode differs from the
  reference (for example an online snapshot compared with a WIM baseline, where ImageState,
  footprint and WIM-metadata differences are expected); self-comparison does not emit spurious
  findings.
- **Readiness**: unexpected `ImageState`, pending reboot markers, invalid/removed/changed
  `unattend.xml` (metadata/hash changes, answer file not stored), SetupComplete changes.
- **Component store**: unrepairable/repairable corruption, unknown state, improvement, deep scan
  changes.
- **Updates/packages**: added/removed updates, removed-without-replacement, removed superseded
  updates, pending/partial update states, package state churn.
- **Features/capabilities**: enabled/disabled features, protected features disabled, capabilities
  installed/removed, state changes.
- **Drivers**: added/removed drivers, removed boot-critical drivers, version/provider changes;
  thresholds for added drivers.
- **Provisioned apps**: added/removed/version-changed apps; additions generate warnings/failures
  depending on policy thresholds, with ignored apps listed separately.
- **Services**: protected services removed or newly disabled (fail), protected start-mode changes,
  non-protected services newly disabled (thresholded), added/removed services, re-enabled services
  and start-mode/metadata changes.
- **Key components**: protected components missing, removed, or version changes.
- **Footprint**: WIM growth vs baseline (warn/fail thresholds), uncompressed image growth
  (warn/fail), watched-directory growth (for example `Windows\WinSxS`,
  `Windows\Installer`), `Windows\Temp` over the policy limit, and absolute capture-readiness
  limits that gate regardless of the baseline: dumpable cache/setup directories over their
  `cacheDirectoryWarnBytes` limits, DISM recommending component-store cleanup, more non-default
  user profiles than `userProfileCountWarn`, and a present WSUS client ID.
- **Collection errors**: snapshot collectors that failed are surfaced as warnings.

A release comparison also includes a `previous_comparison` against the most recent prior release
snapshot (by captured UTC, excluding the current snapshot id), with its own findings and summary.
The previous-release section is context in the report; the gate uses the baseline comparison result.

## Policy tuning

`wds-health-policy.json` sits next to `WdsImageHealth.psm1` and is loaded automatically. Pass
`-PolicyPath` to use another file. Policy files are **overlaid** on built-in defaults: thresholds
and lists you omit keep their defaults (supplying `watchedDirectoryGrowthPercent` or
`cacheDirectoryWarnBytes` replaces that whole map).

Default policy:

```json
{
  "schema": "wds-image-health-policy/1",
  "thresholds": {
    "wimGrowthWarnPercent": 8,
    "wimGrowthFailPercent": 15,
    "imageGrowthWarnPercent": 10,
    "imageGrowthFailPercent": 20,
    "appIncreaseWarn": 1,
    "appIncreaseFail": 3,
    "driverIncreaseWarn": 2,
    "driverIncreaseFail": 5,
    "disabledServiceIncreaseWarn": 1,
    "disabledServiceIncreaseFail": 3,
    "tempDirectoryWarnBytes": 536870912,
    "componentStoreCacheWarnBytes": 536870912,
    "userProfileCountWarn": 2,
    "cacheDirectoryWarnBytes": {
      "Windows\\SoftwareDistribution": 1073741824,
      "Windows\\SoftwareDistribution\\Download": 268435456,
      "Windows\\SoftwareDistribution\\DeliveryOptimization": 268435456,
      "Windows\\Logs": 268435456,
      "Windows\\Panther": 104857600,
      "Windows\\Minidump": 1048576,
      "Windows\\servicing\\LCU": 268435456,
      "Windows.old": 1048576,
      "ProgramData\\Microsoft\\Windows Defender\\Scans\\History": 52428800,
      "ProgramData\\Microsoft\\Windows Defender\\Quarantine": 1048576,
      "ProgramData\\Package Cache": 1073741824,
      "Users": 2147483648
    },
    "watchedDirectoryGrowthPercent": {
      "Windows\\WinSxS": 15,
      "Windows\\Installer": 30
    }
  },
  "expectedImageStates": ["IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE"],
  "expectedOnlineImageStates": [
    "IMAGE_STATE_COMPLETE",
    "IMAGE_STATE_SPECIALIZE_RESEAL_TO_AUDIT",
    "IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE",
    "IMAGE_STATE_GENERALIZE_RESEAL_TO_AUDIT"
  ],
  "protectedServices": [
    "WinDefend", "MpsSvc", "BFE", "EventLog", "CryptSvc",
    "TrustedInstaller", "wuauserv", "RpcSs", "DcomLaunch"
  ],
  "protectedFeatures": ["BitLocker", "Windows-Defender"],
  "ignoredProvisionedApps": [],
  "protectedKeyComponents": ["windows_defender_engine"]
}
```

Validation rejects an unsupported `schema`, negative thresholds, and warn thresholds greater than
their fail thresholds. `expectedImageStates` applies to offline WIM/mounted snapshots;
`expectedOnlineImageStates` applies to `-Online` snapshots so a normal live prep VM (for example
`IMAGE_STATE_COMPLETE` or audit mode `IMAGE_STATE_SPECIALIZE_RESEAL_TO_AUDIT`) is accepted while
still flagging unexpected/undeployable setup states. Override either list in your policy file if
your build workflow uses different states.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | Success. For release/comparison scripts: no fail findings (warnings allowed unless `-FailOnWarning`). |
| `2` | Gate failure: at least one `fail` finding, or any `warn` finding when `-FailOnWarning` is used. |
| `1` | Runtime or capture error (missing baseline, WIM/DISM failure, invalid policy, dismount failure, etc.). |

`Get-WdsImageHealthSnapshot.ps1` and `Get-WdsImageHealthTrend.ps1` return `0` on success and `1`
on error. `New-WdsImageBaseline.ps1` returns `0` when the baseline is installed, `2` when a
`CRITICAL` capture is refused (see `-AllowUnhealthyBaseline`), and `1` on error.

## Health store layout

```text
<StorePath>\
    baseline.json                              Current baseline snapshot
    snapshots\
        20261201T100000Z__2026.12__pass0001.json
        ...                                    Release/ad-hoc snapshots
    reports\
        release_<stem>.md/.html/.json          Reports written by Test-WdsImageRelease
        trend.md/.html/.json                   Reports written by Get-WdsImageHealthTrend
        compare_<stamp>_<current>__vs__<baseline>.md/.html/.json
    archive\
        baseline_<stamp>__<label>__<shortid>.json   Archived baselines after -Force re-baseline
```

- Snapshot file stems are `<captured-UTC>__<safe-label>__<short-snapshot-id>.json`.
- `Test-WdsImageRelease.ps1` refuses to run if `baseline.json` does not exist.
- `New-WdsImageBaseline.ps1` refuses to overwrite an existing baseline unless `-Force` is used.
  With `-Force`, the old `baseline.json` is copied into `archive\` before the new baseline is
  written. A `CRITICAL` capture is refused entirely (no create, replace or archive) unless
  `-AllowUnhealthyBaseline` is passed.
- Reports are self-contained: Markdown for humans/diffs, JSON for automation, and an HTML file with
  embedded CSS and inline SVG charts (no scripts or external assets).
- Trend reports read `baseline.json` and `snapshots\*.json`; `archive\` is not included. A baseline
  row has status `baseline`; release rows are compared with the current baseline (or fall back to
  their capture checks if the baseline is missing). Corrupt snapshot files are reported as load
  warnings rather than aborting the trend.

### Re-baseline and trend timing

Run `Get-WdsImageHealthTrend.ps1` **before** re-baselining to capture the current epoch's timeline.
When `-Force` re-baselines:
- the old baseline moves to `archive\` and is no longer part of `baseline.json`;
- existing release snapshots remain in `snapshots\` and will then be compared against the new
  baseline in future trend reports, and may appear before the new baseline chronologically;
- if you want to start a clean comparison epoch, move old release snapshots out of `snapshots\`
  (or into a separate store/archive directory) after re-baselining.

## WDS notes

- Use `-WimPath` for a deployed/captured WIM, `-MountedPath` for an already-mounted image, or
  `-Online` to inspect the running VM directly. Use `Get-WindowsImage -ImagePath <wim>` to pick the
  correct `-ImageIndex` or `-ImageName`; capturing the wrong index is reported as an
  architecture/edition/product failure on comparison.
- `-Online` is intended for checking prep state on the VM **before** sysprep/image capture. The VM
  must still be running and elevated. It queries DISM `/Online`, reads the live registry and scans
  live directories; it does not mount or modify anything. If `Windows\Temp`/footprint scans are too
  slow on a large live system, use `-SkipFootprintScan`.
- Only one image is mounted at a time per capture, read-only, with automatic dismount/discard in a
  `finally` block. If a previous run left a mount behind, inspect with
  `Get-WindowsImage -Mounted` and dismount with `Dismount-WindowsImage -Path <path> -Discard`.
- The mount point (`-ScratchPath` or `%TEMP%\WDSImageHealthMount_*`) must be empty.
- WIM files are inspected directly; **ESD files are not supported by the WIM mount path**. Export the
  desired index to a WIM first, or use `-MountedPath` if you already have a mounted Windows image.
- `unattend.xml` contents are never copied into snapshots or reports; only metadata and hashes are
  stored. Treat snapshots/reports as internal build data anyway.
- WDS can supply an answer file at deployment time; the tool reports an unattended image without an
  embedded `unattend.xml` as informational, while changes to an embedded answer file are warnings.
- Capture can take several minutes (WIM mount, optional SHA256 of the WIM, DISM package/feature/
  driver/AppX queries, directory footprint scan). `-Deep` adds a full component-store scan and
  takes longer.
- If a collector fails (for example a DISM query errors while an offline hive is unreadable), the
  snapshot still gets written, the error is recorded under `collection.errors`, and the snapshot
  check `collection.errors` warns so the issue is visible.

## Tests and local validation

`tests\Invoke-WdsImageHealthTests.ps1` is an offline test suite with synthetic fixtures in
`tests\fixtures\`: it checks script parsing, policy overlay/validation, comparison scenarios
(pass/warn/fail/schema checks/custom policy), Markdown/HTML/JSON report generation and HTML escaping,
trend reports and SVG charts, mocked baseline/release workflows including online capture plumbing,
critical-baseline refusal, capture-mode mismatch, archive and exit gates, helper formatting/UTC normalization, and platform-neutral capture helpers
(footprint stats, version directory selection, answer-file metadata, checks and key components).

```powershell
pwsh -NoProfile -File .\tests\Invoke-WdsImageHealthTests.ps1
# or Windows PowerShell:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Invoke-WdsImageHealthTests.ps1
```

The suite can run on Linux/macOS with PowerShell 7 for offline comparison/report/trend tests. The
actual WIM mount, live `-Online` capture, DISM queries and registry access require Windows with DISM
and administrator rights and cannot be exercised by the offline suite.

CI (`.github/workflows/tests.yml`) runs the suite on Windows PowerShell 5.1 — the in-box shell
on the Windows 11 live VM this tool is built for — for every push to `main` and every pull
request. Tagging `v<version>` (matching
`WdsHealthVersion` in `WdsImageHealth.psm1`) runs `.github/workflows/release.yml`: it tests,
packages a zip plus SHA256 checksum, and publishes a GitHub release that `update.cmd release`
can then follow.

## License

MIT License. See [LICENSE](LICENSE).

## Project layout

```text
wds-image-health\
    WdsImageHealth.psm1          Module loader and exports
    lib\
        Common.ps1               Policy loading, helpers, metrics, snapshot serialization
        Capture.ps1              WIM/mounted/online inspection, checks, snapshot capture
        Compare.ps1              Comparison engine (vs baseline and previous release)
        Report.ps1               Comparison Markdown/HTML/JSON reports
        Trend.ps1                Trend builder, SVG charts, trend reports
        Workflow.ps1             Baseline/release storage workflows and gate helper
    New-WdsImageBaseline.ps1
    Get-WdsImageHealthSnapshot.ps1
    Test-WdsImageRelease.ps1
    Compare-WdsImageHealth.ps1
    Get-WdsImageHealthTrend.ps1
    update.cmd                  Sync code from GitHub (main or release), test before syncing
    baseline.cmd                Live baseline shortcut
    check.cmd                   Live pre-capture gate shortcut
    snapshot.cmd                Live snapshot shortcut
    compare.cmd                 Recompare latest/explicit snapshots
    trend.cmd                   Trend report shortcut
    tools\
        Update-WdsImageHealth.ps1
        Compare-WdsLatestSnapshot.ps1
    wds-health-policy.json
    tests\
        Invoke-WdsImageHealthTests.ps1
        fixtures\                Synthetic baseline/previous/pass/warn/fail snapshots
    .github\workflows\          CI tests (Windows PowerShell 5.1) and tagged releases
    .gitattributes              CRLF for .cmd wrappers, LF elsewhere
    LICENSE
    README.md
    GUIDANCE.md                 Live VM command guide and GitHub sync steps
```
