# WDS Image Health Guidance (Live VM Workflow)

This guide is for running the read-only health checks directly on a live Windows VM with
`-Online` (no WIM capture required). Run all `.cmd` files from an **elevated Command Prompt**.

## Quick start

```bat
cd /d C:\Windows\AD\wds-image-health

update.cmd
baseline.cmd golden
check.cmd vm01-precapture
trend.cmd
```

After the VM has been rebooted to clear a pending-reboot failure, replace an existing baseline with:

```bat
baseline.cmd golden force
```

## One-time sync from GitHub

The VM does not need Git. If the code directory does not have the `.cmd` wrappers yet, run this
once from an **elevated PowerShell** window to download the latest `main` archive and copy it into
`C:\Windows\AD\wds-image-health`:

```powershell
$ErrorActionPreference = 'Stop'
$target = 'C:\Windows\AD\wds-image-health'
$zip = Join-Path $env:TEMP 'wds-image-health-main.zip'
$tmp = Join-Path $env:TEMP 'wds-image-health-sync'
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
Invoke-WebRequest -UseBasicParsing 'https://github.com/splippers/wds-image-health/archive/refs/heads/main.zip' -OutFile $zip
Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
New-Item -ItemType Directory -Path $target -Force | Out-Null
Copy-Item -Path (Join-Path $tmp 'wds-image-health-main\*') -Destination $target -Recurse -Force
Remove-Item -LiteralPath $tmp -Recurse -Force
Remove-Item -LiteralPath $zip -Force
```

After that first sync, use `update.cmd` for all future updates:

```bat
C:\Windows\AD\wds-image-health\update.cmd
```

`update.cmd` resolves the latest commit on `main`, shows its author, date and message, and asks you
to type the first 8 characters of its SHA before it goes any further, because the downloaded code
will run elevated on this VM. It then downloads that exact commit, runs the test suite on a staging
copy, and only if the tests pass copies the code tree over (without touching the health store) and
writes the synced commit to `.synced-commit`. A failing download therefore changes nothing.

To install a commit you have already reviewed, pin it (this is also the way to run `update.cmd` from
a script, together with `-Yes`):

```bat
update.cmd -Commit 0123456789abcdef0123456789abcdef01234567 -Yes
``` The code sync also updates this `GUIDANCE.md`.

Verify the sync:

```powershell
type C:\Windows\AD\wds-image-health\.synced-commit
Select-String 'C:\Windows\AD\wds-image-health\WdsImageHealth.psm1' -Pattern 'ModuleVersion|WdsHealthVersion'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Windows\AD\wds-image-health\tests\Invoke-WdsImageHealthTests.ps1
```

Expected at version `1.2.0`: `15/15` tests passing. If `update.cmd` reports that upstream
`update.cmd` itself changed, it writes `update.cmd.new`; replace `update.cmd` after the command
finishes. Start a new Command Prompt/PowerShell session after updating the code.

## What each command does

All wrappers use Windows PowerShell (`powershell.exe`), `-ExecutionPolicy Bypass`, `-Online`,
`-Deep`, and the health store from `WDS_HEALTH_STORE` (default `C:\WdsImageHealth`).

| Command | What it runs | Behavior |
| --- | --- | --- |
| `update.cmd` | `tools\Update-WdsImageHealth.ps1` | Syncs the latest `main` commit from GitHub, runs the tests, records `.synced-commit`. Does not modify the health store. |
| `baseline.cmd [label] [force]` | `New-WdsImageBaseline.ps1 -Online -Deep` | Captures the desired golden/prepared VM state and stores it as `<Store>\baseline.json`. `label` defaults to `baseline`. Add `force` to archive any existing baseline and replace it. |
| `check.cmd [label]` | `Test-WdsImageRelease.ps1 -Online -Deep -FailOnWarning` | Main pre-capture gate. Captures a live snapshot, compares it with `baseline.json` and the previous snapshot, writes Markdown/HTML/JSON reports, and exits non-zero on fail or warning. `label` defaults to `precapture`. |
| `snapshot.cmd [label]` | `Get-WdsImageHealthSnapshot.ps1 -Online -Deep` | Captures a live snapshot only; no baseline comparison and no reports. Useful for ad-hoc inspection. `label` defaults to `snapshot`. |
| `compare.cmd` | `tools\Compare-WdsLatestSnapshot.ps1` | No arguments: compares the newest snapshot (and the one before it) with the baseline and writes reports. With arguments: `compare.cmd <current.json> [previous.json]`. |
| `trend.cmd` | `Get-WdsImageHealthTrend.ps1` | Builds the trend report across `baseline.json` and `snapshots\*.json` and writes `trend.html/.md/.json` under `<Store>\reports`. |

### Health store

Default store: `C:\WdsImageHealth`.

To use a different store in the current Command Prompt window:

```bat
set WDS_HEALTH_STORE=D:\WDS\ImageHealth
```

The wrappers create this layout automatically:

```text
C:\WdsImageHealth\
    baseline.json
    snapshots\                  Release/check snapshots
    reports\                    HTML, Markdown and JSON reports
    archive\                    Old baselines archived by "baseline.cmd ... force"
```

Keep the health store outside `C:\Windows\AD\wds-image-health`; `update.cmd` only manages the code
tree.

## Recommended workflow over time

1. **Sync code** with `update.cmd`.
2. **Capture the golden baseline once** on a known-good, fully prepared VM (after updates/apps/policy,
   before sysprep/capture):
   ```bat
   baseline.cmd golden
   ```
   Use a baseline that represents the **desired prepared state**, not a clean pre-prep VM. Confirm
   the printed health is not `CRITICAL` before relying on it.
3. **Before sysprep/image capture on each target VM**, run:
   ```bat
   check.cmd vm01-precapture
   ```
   - Exit `0`: passed, safe to continue.
   - Exit `2`: gate failed (failure or warning with `-FailOnWarning`); review the printed findings
     and reports.
   - Exit `1`: runtime/capture error.
   Reports are written to `C:\WdsImageHealth\reports\release_*.html/.md/.json`.
4. **Periodically** run `trend.cmd` to review changes across the baseline and stored snapshots.
5. **After an intentional platform change** (new golden image, patch baseline, etc.), run
   `trend.cmd` first, then re-baseline:
   ```bat
   baseline.cmd golden-2027.01 force
   ```

If a check reports a clear VM issue (for example `Pending reboot markers found: CBS RebootPending`),
fix the VM first (usually reboot and let servicing finish), verify with `snapshot.cmd`, then
re-capture the baseline with `baseline.cmd golden force`. Do not leave a failing baseline as the
golden reference.

## Exit codes and reports

| Exit code | Meaning |
| --- | --- |
| `0` | Pass; `update.cmd`, `baseline.cmd`, `snapshot.cmd` and `trend.cmd` also use `0` on success. |
| `2` | Gate failure from `check.cmd` or `compare.cmd`: fail-level finding, or warning when strict (`-FailOnWarning`). |
| `1` | Runtime, configuration, permission, capture or network error. |

`compare.cmd` is non-strict by default; it exits `2` for fail findings and `0` for warnings. Run the
underlying `Compare-WdsImageHealth.ps1 -FailOnWarning` if you need manual compare to gate on
warnings too.

Reports are self-contained HTML/Markdown/JSON files. Open the latest report with:

```bat
start "" C:\WdsImageHealth\reports
```

## Common issues

- **"Run this command from an elevated Command Prompt"** — the `.cmd` wrappers require
  Administrator rights for DISM `/Online` queries and the health store under `C:\`.
- **"A baseline already exists ... Use -Force"** — you ran `baseline.cmd` without `force`. If you
  intend to replace it, run `baseline.cmd <label> force`; the old baseline is archived first.
- **Pending reboot failure** — restart Windows, let updates/servicing finish, verify the pending
  reboot check clears, then re-baseline with `force`.
- **Snapshot/check is slow** — `-Deep` runs DISM component-store `ScanHealth`, and footprint scanning
  walks Windows directories. For a faster non-gating look, you can call the PowerShell script
  directly with `-SkipFootprintScan` or omit `-Deep`.
- **`update.cmd` network/API failure** — check internet access to `github.com` and
  `api.github.com`, then rerun `update.cmd`. The health store is not touched on failure.
