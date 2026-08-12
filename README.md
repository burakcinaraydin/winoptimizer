# DSOpt

**Delta-log & State-Aware Windows Optimizer** — a Windows maintenance, audit and
optimisation tool built to be run periodically.

DSOpt elevates itself, backs up before it changes anything, records **every**
individual change so that each one can be reversed precisely, and remembers the
decisions you make so it does not ask again.

The two halves of the name are the two things that set it apart: a **delta log**
of every change, precise enough to reverse each one, and a **state-aware** engine
that establishes what this machine actually is — and what it was the last time it
ran — before touching anything.

**Requirements:** Windows 10/11 or Server, PowerShell 5.1 (PowerShell 7 is used
when present), administrator rights.

---

## Contents

- [Quick start](#quick-start)
- [Design principles](#design-principles)
- [Modules](#modules)
- [Command line](#command-line)
- [Configuration](#configuration)
- [Policy profiles](#policy-profiles)
- [Rolling back](#rolling-back)
- [Diagnostics](#diagnostics)
- [Notifications](#notifications)
- [Testing](#testing)
- [Scope and non-goals](#scope-and-non-goals)
- [Operational notes](#operational-notes)
- [License](#license)

---

## Quick start

Double-click **`DSOptLauncher.exe`**.

| Option | Action |
|---|---|
| `1` | **Quick maintenance** — only operations with no risk |
| `2` | **Standard maintenance** — recommended for most machines |
| `3` | **Deep maintenance** — maximum gain; asks before each critical step |
| `4` | **Simulation** — changes nothing, shows exactly what it would do |
| `5` | Choose individual modules |
| `6` | Disk clean-up + TRIM/defragmentation only |
| `7` | Telemetry and privacy only |
| `8` | System health scan only (DISM + SFC) |
| `A` | **Security audit** — 0–100 posture score; reports before it fixes |
| `I` | **What changed** — drift since the last run (read-only) |
| `P` | **Why is it slow?** — boot timings, stability, disk usage (read-only) |
| `D` | **DNS settings** — Quad9 / AdGuard / Cloudflare / custom, with DoH |
| `B` | **DNS benchmark** — which resolver is fastest here, which blocks ads |
| `S` | **System status** — read-only dashboard |
| `9` | Install or remove scheduled maintenance |
| `X` | **Diagnostic file** — copy it to the Desktop, ready to send |
| `R` | **Roll back changes** — all of them, or one kind |
| `0` | Exit |

On a machine you have not run this on before, start with **`4` (Simulation)**,
**`S` (Status)** or **`P` (Why is it slow?)**. All three show the full picture
without touching anything.

### Layout

```
DSOpt\
├─ DSOptLauncher.exe  entry point — double-click this
├─ Core\DSOpt.ps1     menu, profiles, elevation, rollback, scheduling
├─ Modules\           27 modules, loaded in numeric order
├─ Profiles\          policy profiles that override individual steps
├─ Launcher\          C# source for DSOptLauncher.exe, and Build.ps1
├─ Tests\             self-test suite (no dependencies required)
├─ Config\
│   ├─ config.json    your preferences and run history (created automatically)
│   └─ manifest.json  integrity hashes of every script
├─ Logs\              DSOPT-diagnostic.log, plus one transcript per run
├─ Backups\           change journal, registry (.reg), service/task/DNS backups
├─ Inventory\         machine snapshots used for drift detection
├─ Quarantine\        files moved rather than deleted (created on demand)
└─ Reports\           HTML, JSON and CSV reports, power and battery reports
```

`Logs\`, `Backups\`, `Inventory\`, `Quarantine\`, `Reports\` and
`Config\config.json` are regenerated as needed and excluded from version control.
`Config\manifest.json` is tracked: it is the integrity baseline the scripts are
checked against, not local state.

### The launcher

`DSOptLauncher.exe` exists so that the one file a user double-clicks is the one
file Windows itself can verify. A `.bat` cannot be Authenticode-signed, while
every script behind it is hashed in `Config\manifest.json`.

It is excluded from version control too — a self-contained build is not source,
and a signed binary tells you nothing in a diff. Build it with
**`.\Launcher\Build.ps1`** (needs the [.NET
SDK](https://dotnet.microsoft.com/download); add `-Thumbprint <cert>` to sign
it). Where the Visual Studio C++ build tools are present it compiles ahead of
time — 1.8 MB, nothing unpacked at startup — and falls back to a 12 MB single
file where they are not. The two behave identically, and neither is required:
`Core\DSOpt.ps1` can always be run directly.

Ship the `win-x64` build only. It also covers Windows 11 on ARM, where it is
emulated — which costs nothing measurable, because all the launcher does is start
PowerShell and Windows loads that natively. A 32-bit build is deliberately not
offered: under WOW64 `HKLM:\SOFTWARE` is redirected to `WOW6432Node`, so a policy
value written from a 32-bit process lands where Windows never reads it and the
tool would report a change it did not make.

---

## Design principles

### 1. Rollback that actually rolls back

Exporting a registry key to `.reg` and importing it back **only restores values
that already existed**. It cannot delete a value that was created from nothing —
and most of the policy values a privacy tweak writes are exactly that. A
`.reg`-only rollback therefore leaves the machine changed while reporting
success.

Every change is written to `Backups\<timestamp>\change-journal.json` with enough
information to reverse it precisely:

```jsonc
{
  "kind": "registry",
  "target": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\DataCollection",
  "name": "AllowTelemetry",
  "oldValue": null,
  "newValue": 0,
  "existed": false,        // did not exist before -> rollback DELETES it
  "undo": "delete"
}
```

Because the journal records which module and step made each change, rollback can
be selective:

```powershell
.\Core\DSOpt.ps1 -Rollback                      # everything
.\Core\DSOpt.ps1 -Rollback -OnlyKind registry   # only registry values
.\Core\DSOpt.ps1 -Rollback -OnlyModule PRIVACY  # only the privacy module
.\Core\DSOpt.ps1 -ListChanges                   # show, undo nothing
```

The journal is flushed after every step, so an interrupted run still leaves a
usable one behind.

### 2. It refuses to work when working is a bad idea

Before any module runs, a preflight gate decides whether it is sensible to
proceed. It blocks individual *capabilities* rather than aborting the run:

| Condition | Effect |
|---|---|
| **SMART reports a failing drive** | **Defragmentation and heavy writes blocked entirely** |
| On battery below 40% | Long disk and CPU work skipped |
| Under 2 GB free on the system drive | Heavy disk work blocked, clean-up prioritised |
| Backup, antivirus scan or Windows Update busy | Disk-heavy work skipped |
| **Restart already pending** | **DISM and SFC skipped** — the component store is mid-transaction and any verdict is unreliable. Interactive runs are offered the choice; silent ones skip |
| Running over Remote Desktop | Network changes require confirmation; stack reset refused |
| VSS disabled | Reported before the Aggressive profile is allowed to proceed |
| No usable internet connection | Downloads, updates and network measurements skipped instead of paying a full timeout each |
| Thermal zone above 90 °C | Sustained CPU work postponed |
| Clock more than 60 s out | Reported and resynchronised — it silently breaks HTTPS and Windows Update |
| OEM code page cannot hold the profile path | Reported once, so mangled paths in later tool output are not a mystery |

Every block is recorded against the steps it stopped, and **the summary lists
what was skipped and why**. A run that reclaims nothing because a Defender scan
was in progress says so, rather than leaving the number to be interpreted.

Spending an hour writing to a dying drive is the fastest way to turn a
recoverable problem into an unrecoverable one. That check alone justifies the
module.

### 3. It verifies afterwards, and undoes what broke

After the run, postflight confirms the machine still works: DNS resolves,
Defender's real-time protection is on, twelve critical services are running,
audio devices are healthy, the shell and Start menu are intact, and no new
critical events were logged.

If a check fails, the journal entries belonging to the responsible module are
**reversed automatically**, the checks are re-run, and you are told exactly what
happened.

### 4. It tells you what changed on the machine

Every run writes a full inventory — programs, Store packages, services, tasks,
startup entries, drivers, Defender exclusions, the hosts file hash, firewall rule
counts, trusted root certificates, browser extensions — and compares it with the
previous one:

```
  > Comparing against the snapshot taken 12/07/2026 (12 days ago)
    New programs: 3
      PC Optimizer Pro 4.1
      Driver Booster 11
    New scheduled tasks: 1
      \GoogleSystem\GoogleUpdater\GoogleUpdaterTaskSystem
    NEW Microsoft Defender exclusions: path:C:\Users\...\AppData\Roaming
    New trusted root certificates: CN=Some Proxy CA
```

This is entirely read-only, and it catches unwanted software better than any
amount of cleaning does.

**Per-user state is collected from every user, not just the elevated one.** Under
elevation `HKCU` is the administrator's hive and `%APPDATA%` the administrator's
profile — on a normal machine, not the account anyone actually uses. Run keys,
Startup folders, per-user installed programs, Store packages, proxy settings and
disabled-startup records are therefore read from every loaded hive and every user
profile. A program that adds itself to the real user's Run key is exactly what
drift detection exists to catch, and `HKCU` alone looks in the one account it is
least likely to be in.

### 5. It knows which Windows this is, and behaves accordingly

`Win32_OperatingSystem.Caption` is localised, carries marketing words
('Evaluation', 'N') and does not reliably contain the word *LTSC* at all — so
nothing here branches on it. The edition is decided from `EditionID`, the build
number and `InstallationType`, and reduced to one of five **tiers**:

| Tier | Behaviour |
|---|---|
| **Home** | No BitLocker, Group Policy editor, Sandbox or Hyper-V. Telemetry level 0 is silently treated as 1. The full consumer surface is present, so the privacy module has the most to do. Drive encryption is audited as **Device Encryption** via `Win32_EncryptableVolume`, because the BitLocker cmdlets do not exist here |
| **Pro** | Policy values apply; telemetry 0 is still treated as 1 |
| **Enterprise** / Education | Telemetry level 0 is honoured in full |
| **LTSC** | No Store, Copilot, Recall, Widgets or Spotlight **in the image at all** |
| **Server** | Desktop-oriented steps are reported as not applicable |

Presence beats edition wherever presence can be probed cheaply: the edition tells
you what Microsoft shipped, not what an administrator installed afterwards, and
plenty of LTSC machines have the Store or winget on them. `Get-WOPlatform` answers
*what is this?*; `Get-WOAiSurface` answers *what is actually installed?* — and the
steps that change things consult the second.

A step declares the surface it targets, and the gate is applied centrally:

```
Turning off Windows Copilot  ->  not applicable: Windows Copilot is not
                                 part of Windows 11 IoT Enterprise LTSC 2024
```

rather than writing policy values for a feature that does not exist and then
reporting it as turned off. **Printing "Copilot disabled" on a machine that never
had Copilot is a claim the operator cannot check and has no reason to believe —
and it teaches them to distrust everything else in the summary.**

The gate fails **open**: an unrecognised surface name, or a probe that throws on
a locked-down machine, never silently disables a step. `"on"` in a policy profile
still forces one through, for the case where the surface was added by hand.

The same identification produces the single most valuable finding a maintenance
tool can raise — **an out-of-support build** — with the right date, which is not
derivable from anything on the machine. IoT Enterprise LTSC 2024 is serviced
until 2034 and plain Enterprise LTSC 2024 until 2029, from identical binaries and
a near-identical `EditionID`. Getting that pair the wrong way round is a
five-year error, so the dates are a lookup table and an unlisted build reports
`unknown` rather than a confident guess.

Two details the test suite pins down:

- **Evaluation media carries the suffix in `EditionID` itself** —
  `IoTEnterpriseSEval`. It is stripped before classification, or the machine is
  not recognised as LTSC at all, and kept for reporting, because evaluation media
  stops booting when the period ends and cannot be upgraded in place.
- **An empty folder is not evidence.** Windows leaves `CoreAIPlatform.00` behind,
  empty, on machines that have never run Recall. Recall counts as present only if
  the optional feature is in the image, the edition ships it, or there are actual
  snapshots on disk.

### 6. Verdicts are never read out of localised text

External tools write their output in the display language of the installed
Windows. Matching an English phrase against it means the check silently produces
the wrong answer on every machine that is not English — and a maintenance tool
that confidently reports a false problem is worse than one that reports nothing.

Wherever a decision depends on a tool's verdict, the language-independent source
is used and the text is a fallback:

| Check | Authoritative source |
|---|---|
| Component store health | `Repair-WindowsImage`'s `ImageHealthState` enum, not "no component store corruption" |
| Recovery environment state | `ReAgent.xml`'s `<InstallState state="1"/>`, not "Windows RE status: Enabled" |
| Driver package dates | `TryParseExact` with the invariant culture, not `[datetime]::Parse` under the machine's own |
| Volume fragmentation | Where the percentage cannot be parsed, the volume is **not** defragmented — not knowing how fragmented a disk is, is not a reason to defragment it |

External command output is also decoded using this machine's OEM code page, read
from `HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage\OEMCP`, rather than a
fixed one — and it is read in the order the command wrote it, which matters for
every check that parses a multi-line record rather than a single line.

### 7. One file you can just send to someone

When something goes wrong, nobody wants to be asked for "the log". There are
several, they are long, and the interesting part is a thousand lines down.

`Logs\DSOPT-diagnostic.log` is a single self-contained file. Every run appends a
block to it, and only the **last two runs** are kept, so it never has to be
managed and never grows:

```
=============================== DSOPT RUN BOUNDARY ===============================
### DSOPT RUN  2026-08-05 23:27:17  |  status CRASHED

[ RESULT ]        what ran, what changed, how long, security score, boot time,
                  restore point, postflight verdict, where the log and backups
                  are - and BOTH space figures, with the gap accounted for
[ MACHINE ]       OS, build and EditionID, model, CPU, RAM, uptime, PowerShell
                  version, locale and OEM code page, whether the run was elevated
[ VOLUMES ]       free space per drive, and what changed this run
[ INCIDENTS ]     every failure, captured while the ErrorRecord was still intact:
                  exception type, message, category, error id, target, the exact
                  script and line, the source line itself, the PowerShell call
                  stack, the CLR stack and the inner exception chain
[ ERROR LINES ]   everything reported at ERR level, including errors that never
                  raised an exception and so never reached a catch block
[ FAILED STEPS ]  which steps failed, and why
[ SKIPPED STEPS ] every step that did not run, grouped by the reason
[ FINDINGS ]      Critical/High/Medium findings with their remedies, then the
                  titles of the lower-severity ones
[ WINDOWS ERROR EVENTS DURING THIS RUN ]
[ LOG TAIL ]      the last 60 lines of that run's own log, for context
```

The forensic sections appear only when the status is not `OK`, so a healthy run
adds about thirty lines. The status word is worst-first:
`CRASHED` → `BROKEN` (postflight failed) → `FAILED` → `ERRORS` → `ATTENTION` → `OK`.

It is written from a `finally` block, so a run that crashes outright still
produces an entry — which is the case that matters.

### 8. Two space figures, not one

`Deleted by clean-up` is what was removed, and is never negative. `Net free space
change` is free space at the end minus free space at the start, and it is
**routinely negative on a perfectly good run** — a verified restore point costs
more than most clean-ups recover, and the machine carries on using its disk for
the half hour the run takes.

Reporting only the second, under the word *reclaimed*, invited exactly one
reading: that the tool had made things worse. Both are shown, and whenever they
disagree the difference is attributed — measured shadow-copy growth, the size of
this run's backups, and any clean-up steps that preflight blocked.

---

## Modules

Nineteen selectable modules. Platform identification always runs first and cannot
be deselected. Read-only modules never write to the machine.

| Module | Purpose | Read-only |
|---|---|:---:|
| Platform | Edition, tier, servicing channel, end-of-support, live feature probe | always |
| Preflight | Battery, disk health, free space, busy state, session, clock | ✓ |
| Safety | Verified restore point, registry/service/task backups, journal | |
| Inventory | Full machine snapshot and drift detection | ✓ |
| Cleanup | `cleanmgr` automated, plus ~30 locations it never touches | |
| Space | Where the disk actually went, including installer orphans | |
| Disk | TRIM for SSDs, defragmentation for HDDs, SMART, wear trending | |
| Drivers | Problem devices, driver ages, driver store pruning | |
| Health | DISM, SFC, component store, WMI, WinRE, backup readiness | |
| Stability | Hardware errors, unexpected shutdowns, reliability index | ✓ |
| Security | 0–100 posture audit, ~40 weighted checks, optional fixes | |
| Privacy | Telemetry, advertising ID, Recall/Copilot, tracking tasks | |
| Services | Hardware-aware service tuning and startup analysis | |
| Network | Caches, TCP tuning, real MTU, jitter, loss, throughput | |
| DNS | Provider choice, DoH encryption, leak protection | |
| Performance | Power plan, memory, visual effects, GPU scheduling | |
| Boot | Real boot timings and what is slowing them down; sleep behaviour | ✓ |
| Apps | winget updates, Windows Update, debloat, stale runtimes | |
| Features | Obsolete optional features and unused language packs | |
| Postflight | Verify nothing broke; revert what did | |

### Cleanup

**`cleanmgr` fully automated.** `StateFlags0064` is written to every category
under `VolumeCaches`, then `cleanmgr /sagerun:64` runs — no window, no prompts.
The script waits for `cleanmgr` and `dismhost` to finish, with a 45-minute
ceiling.

Category policy is layered against data loss:

| Category | Status |
|---|---|
| `DownloadsFolder` | **Never selected** — it deletes the Downloads folder |
| `User file versions` | **Never selected** — File History versions |
| Memory dump, minidump and all Error Reporting categories | **Never selected** — out of scope by design |
| Recycle Bin, driver packages, Update Cleanup, language packs, setup logs | Balanced and above |
| `Previous Installations` (Windows.old), `Windows ESD installation files` | **Aggressive only** — breaks rollback and "Reset this PC" |

About thirty locations `cleanmgr` never touches are cleaned separately: per-user
Temp and INetCache, Windows Update cache (services stopped first), Delivery
Optimization, font/icon/thumbnail caches, D3D/NVIDIA/AMD/Intel shader caches,
browser caches (cookies and passwords preserved, skipped while the browser is
running), npm/pip/yarn/NuGet/Go/Cargo caches, `$WinREAgent`, CBS/DISM/Panther
logs.

Reclaimed space is measured from the items actually deleted, so excluded files,
items newer than an age cutoff, and anything Windows writes during the run are
not counted either for or against the total.

**Clearing the event logs is not one of these.** It belongs to no profile, not
even Aggressive: it reclaims a few hundred megabytes at the very most and deletes
the only record of why the machine last crashed and which driver keeps failing —
including the history the Stability module trends across runs. It exists for the
one case that justifies it, a genuinely full disk with a multi-gigabyte Security
log, and must be asked for by name: `-ClearEventLogs`, which still confirms
before acting.

### Space analysis

Largest folders and files, shadow copy and restore point usage,
WSL/Docker/Hyper-V/VirtualBox disk images, stale user profiles, cloud
placeholders held locally, duplicate large files, and **orphaned Windows
Installer packages** — frequently 10–30 GB of `.msi`/`.msp` files in
`C:\Windows\Installer` that no installed product references.

Because that detection is heuristic, the Aggressive profile **moves** them to
`Quarantine\` rather than deleting them. If nothing breaks over the following
weeks, delete the folder; if a repair or uninstall asks for its original media,
move the files back.

### Disk

Physical media type is detected per volume. If `Get-PhysicalDisk` returns
`Unspecified`, it falls back in order: BusType=NVMe → SSD, SpindleSpeed=0 → SSD,
SpindleSpeed>0 → HDD, model name containing SSD/NVMe/M.2 → SSD.

| Media | Action |
|---|---|
| **SSD / NVMe** | `Optimize-Volume -ReTrim`. **Never defragmented** — pointless write cycles that shorten its life |
| **HDD** | Fragmentation analysis. Above 10%, `-Defrag` then `defrag /B`. Below 15% free space it is not safe, so it is skipped. If fragmentation cannot be measured, the volume is left alone unless the Aggressive profile is used |
| **Storage Spaces (tiered)** | `-TierOptimize` |
| **Virtual disk** | `-SlabConsolidate` + `-ReTrim` |
| **Undetermined** | `-ReTrim` only (harmless on an HDD) |

Also: TRIM support verified and enabled when an SSD is present · SMART health,
temperature, wear and power-on hours · **SSD wear trending across runs**, giving
an estimate of remaining rated life · dirty bit check and `Repair-Volume -Scan` ·
last access time updates disabled · MFT zone widened · Storage Sense configured
(the Downloads folder is **preserved**).

### Drivers

Devices reporting a problem, with the Device Manager error code translated into
plain language · driver ages for graphics, network, storage and chipset · driver
store size and duplicate packages · superseded packages pruned with `pnputil` ·
ghost devices no longer attached · **Driver Verifier left switched on**, a
forgotten debugging setting that silently halves performance.

Pruning is keyed on the **original INF name**, which is what makes two packages
versions of each other. Provider and class are not: on a typical laptop
`INTEL|System` collects half a dozen unrelated drivers for half a dozen different
devices. Packages are then ranked by driver date and version number — parsed with
the invariant culture, because `pnputil` writes US-format dates that
`[datetime]::Parse` rejects on any dd/MM machine. A package whose identity cannot
be read is never pruned.

### Health

`DISM /CheckHealth` → `/ScanHealth` → `/RestoreHealth` → `sfc /scannow` →
`/StartComponentCleanup` (`/ResetBase` on Aggressive) · WinSxS analysis · WMI
repository consistency · **WinRE state** (a disabled recovery environment is
invisible until the day it is needed, and it carries security weight —
CVE-2024-20666 was a BitLocker bypass fixed only by updating WinRE) · **backup
readiness**, which reports plainly when no backup mechanism of any kind exists ·
power efficiency and battery reports.

`RestoreHealth` repairs only what a scan found to be broken. Where nothing was
scanned — because preflight blocked it, or a policy profile turned it off — only
the Aggressive profile repairs on that basis.

### Stability — read-only

Event-log analysis only, no dump files: WHEA hardware errors (corrected and
uncorrected), unexpected shutdowns, disk and file system errors, services failing
to start repeatedly, the most frequent error sources, and Windows' own reliability
index trended over time.

### Security

A **0–100 posture score** built from around forty weighted checks. Audits by
default; only fixes when `config.json > security.autoFix` is set, the Aggressive
profile is used, or a policy profile turns a specific step on — because a
deliberate choice silently reversed is worse than one reported.

| Area | Checked |
|---|---|
| Defender | Real-time protection, tamper protection, definition age, cloud protection, PUA blocking, **exclusions** (broad ones flagged separately), controlled folder access |
| SmartScreen | Explorer and Edge |
| Firewall | All three profiles, default inbound action, wide-open rules |
| UAC | `EnableLUA`, `ConsentPromptBehaviorAdmin`, secure desktop |
| Legacy protocols | SMBv1, SMB signing, PowerShell 2.0 engine, **WDigest plaintext credentials**, LLMNR, old TLS versions |
| Remote access | RDP and whether NLA is required, WinRM listeners, shares open to Everyone, Remote Registry |
| Accounts | Guest account, administrators with no required password, **autologon passwords stored in clear text** |
| Boot integrity | Secure Boot, TPM, BitLocker **and whether a recovery password protector exists**, VBS/HVCI, Kernel DMA protection |
| Other | AutoRun/AutoPlay, Office macro policy, unrecognised trusted root certificates, listening ports |

### Privacy

**Windows:** diagnostic data level, DiagTrack/dmwappushservice/diagnosticshub, 20+
telemetry scheduled tasks, ETW AutoLogger traces, advertising ID, suggested
content and lock screen adverts, activity history, typing/inking personalisation,
online speech recognition, Bing/Cortana web search, error report uploads, CEIP,
Delivery Optimization peer sharing, Wi-Fi Sense, Edge telemetry policies, OneDrive
adverts in Explorer.

#### Recall: turning it off is only half of it

Windows Recall screenshots the desktop every few seconds and keeps the images —
plus the text OCR pulls out of them — under `%LOCALAPPDATA%\CoreAIPlatform.00\`,
readable by anything running as that user.

**Disabling Recall does not delete a single one of them.** Every guide that stops
at `DisableAIDataAnalysis` leaves months of screenshots exactly where they were,
and the machine then reports Recall as "off" while the archive sits there. So this
is two steps, in this order:

| Step | Action |
|---|---|
| `PrivRecall` | `DisableAIDataAnalysis` (stops new snapshots), **`AllowRecallEnablement`** (stops it being switched back on from Settings), `DisableClickToDo`, per-user and machine-wide. On **Aggressive**, `Disable-WindowsOptionalFeature -FeatureName Recall` removes the components from the image |
| `PrivRecallData` | **Deletes the store itself**, in every user profile that has one — not just the one running the tool, which under elevation is the administrator and rarely the person whose screen was recorded |

The deletion **always asks first** and is **not covered by `-Rollback`** or by the
restore point, which it says plainly before it acts. There is deliberately no
backup: copying the archive somewhere else to make the deletion undoable would
leave the same screenshots on the same disk. It reports what it found first —
size, snapshot count, which profile each store belongs to — and a file held open
by a running process is reported as such, rather than counted as a clean sweep. A
store found while Recall is *already* off is raised as a **High** finding, because
that is precisely the state nobody knows they are in.

#### Copilot

`TurnOffWindowsCopilot` was the policy for the 23H2 sidebar. In 24H2 Copilot
became an ordinary Store application and the shell stopped reading that policy for
its own button — it reads `Shell\Copilot\IsCopilotAvailable` instead. Both are
written, plus the taskbar button, the Bing Chat entry point and Edge's three
separate Copilot page-context policies.

The application itself is **not** removed by the privacy module. It is a Store
app, so removing it belongs to `-Debloat`, and it is on that list.
`MicrosoftWindows.Client.CoPilot` is deliberately *not*: that one is part of the
shell, and removing it breaks the taskbar rather than debloating anything.

**Widgets/News** are a separate step (`PrivWidgets`), so a machine can keep one
and lose the other.

**Third party:** NVIDIA telemetry service, tasks and FTS registry keys · Microsoft
Office (telemetry, connected experiences, content analysis) · Chrome and Firefox
policy keys · Adobe Genuine services · developer tools (.NET CLI, PowerShell,
Azure CLI, Next.js, Gatsby, Homebrew) via environment variables, including the
cross-vendor `DO_NOT_TRACK`.

**Background updaters:** Google Update, Adobe Acrobat Update, Edge Update,
Brave/Opera updater, Dropbox Update — constantly running tasks disabled;
`-UpdateApps` (winget) is a more efficient way to update everything at once.

With `-BlockTelemetryDomains`, a deliberately narrow hosts list is added. Windows
Update, licensing, the Store, time synchronisation and security domains are **not**
on it. It is written as a marked block and `-Rollback` removes it cleanly.

### Services

Conservative: `Manual` is preferred over `Disabled` wherever it will do, so an
application that genuinely needs a service can still have Windows start it on
demand. Security, networking, audio, WMI, the task scheduler and VSS are on a
protected list and are never touched.

**Hardware-aware:** services for hardware that does not exist are set to Manual —
no Bluetooth → `bthserv`/`BTAGService`; no scanner or camera → `stisvc`; no smart
card reader → `SCardSvr`; no NFC → `SEMgrSvc`; no touch screen →
`TabletInputService`; Hyper-V not installed → nine guest services; not
domain-joined → `Netlogon`/`CscService`; BitLocker unused → `BDESVC`. Plug the
hardware in later and Windows starts the service itself.

> Hyper-V detection looks for the `vmms` service.
> `Win32_ComputerSystem.HypervisorPresent` is **not** used: it also returns `True`
> when VBS, Memory Integrity or WSL2 is enabled, which leads to the wrong decision.

Other context-sensitive decisions:

- **SysMain** is kept **on** when the system drive is an HDD, where it genuinely
  helps. On an SSD the Windows 11 default is preserved and even Aggressive only
  *offers* the change: "disable Superfetch on an SSD" is Windows 7 advice,
  Microsoft ships it enabled on SSD systems deliberately, and the only symptom
  worth acting on is sustained SysMain disk usage in Task Manager
- **Spooler** is preserved when a physical printer exists; Manual on Aggressive
  otherwise
- **Xbox services** are preserved when Steam or Epic is installed
- **Startup delay** is only removed on SSD systems
- **A detected VPN** means network services are left alone

Plus detection of automatic services and scheduled tasks whose executable no
longer exists — leftovers that fail at every boot for nothing.

### Network

Cache clearing (DNS/ARP/NetBIOS/destination) · adapter and Wi-Fi signal status ·
`autotuninglevel=normal` (many "optimisers" break this) · CUBIC congestion
control · RSS · throttling removed · adapter power-down disabled (laptop +
wireless deliberately preserved) · proxy and PAC URL inspection across every user
hive · IPv6 sanity check · saved Wi-Fi profiles, with open networks set to
auto-connect flagged · firewall rule health · ghost and virtual adapters.

And measurement rather than adjectives:

- **Connection quality**: 40 probes → median, p95, **jitter** and **packet loss**
- **Real path MTU**, found by binary search. On a PPPoE line the real MTU is 1492
  and a configured 1500 makes large downloads and some HTTPS sites hang — a
  symptom that looks like anything but MTU
- **Download throughput**, a single 10 MB transfer, enough to tell "the line is
  slow" from "one application is slow"

Nagle's algorithm and the stack reset require explicit confirmation, and the stack
reset is **refused outright** inside a Remote Desktop session.

### DNS

#### Decision logic — when you are asked, and when you are not

| Situation | Behaviour |
|---|---|
| The adapter **already has a manually entered DNS** (IPv4 **or** IPv6) | **Never asked.** That DNS is kept exactly as it is; improvements are layered on top |
| A choice was already made **through this tool** | **Never asked.** The saved preference is silently reapplied and verified |
| DNS is **automatic (DHCP/router)** and no preference exists | You are offered a choice. In `-Silent` mode nothing is changed |
| `-Dns <name>` was given | Overrides everything and is applied directly |

The "manually entered" test looks at **both IPv4 and IPv6** — whether `NameServer`
is populated in the registry, or the value comes from `DhcpNameServer`. If you
have set a custom DNS only on the IPv6 side, that counts and you are not asked.

#### Providers

`-ListDnsProviders` prints the full list. Fifteen presets:

| Key | Provider | Blocking |
|---|---|---|
| `Cloudflare` | 1.1.1.1 / 1.0.0.1 | none |
| `CloudflareSecurity` | 1.1.1.2 / 1.0.0.2 | malware |
| `CloudflareFamily` | 1.1.1.3 / 1.0.0.3 | malware + adult content |
| `Quad9` | 9.9.9.9 / 149.112.112.112 | malware + DNSSEC |
| `Quad9ECS` | 9.9.9.11 / 149.112.112.11 | malware + DNSSEC (CDN-friendly) |
| `Quad9Unsecured` | 9.9.9.10 / 149.112.112.10 | none |
| `AdGuard` | 94.140.14.14 / 94.140.15.15 | **ads + trackers** + malware |
| `AdGuardFamily` | 94.140.14.15 / 94.140.15.16 | ads + trackers + adult content |
| `Mullvad` | 194.242.2.3 | ads + trackers |
| `ControlD` | 76.76.2.2 / 76.76.10.2 | ads + trackers + malware |
| `Dns0` | 193.110.81.0 / 185.253.5.0 | malware (EU, GDPR) |
| `Dns0Zero` | 193.110.81.9 / 185.253.5.9 | malware (aggressive) |
| `Google` | 8.8.8.8 / 8.8.4.4 | none |
| `OpenDNS` | 208.67.222.222 / 208.67.220.220 | phishing |
| `OpenDNSFamily` | 208.67.222.123 / 208.67.220.123 | adult content |
| `Auto` | — | back to DHCP |

Each provider is defined with its IPv4, IPv6 and DoH template together. For a
custom server: `-Dns "10.0.0.1,10.0.0.2"` (IPv6 may be mixed in), optionally with
`-DnsDohTemplate https://.../dns-query`.

#### Benchmark

Menu option **B**, or `-BenchmarkDns`. Every provider is tested **in parallel** (a
runspace pool, turning a minute of serial probing into a few seconds): three real
queries each, average latency, and for ad-blocking providers, how many of three
known ad domains are blocked. Your current/router DNS is included in the
comparison. Results vary enormously by country and ISP — there is no universal
"best DNS", which is why measuring beats recommending.

**Reachability classification.** When UDP/53 is silent, TCP/53 is tried as well,
because the two say different things:

| Label | Meaning |
|---|---|
| `## ms` | Plain DNS works, safe to select |
| `DoH only` | The server is up (TCP/53 open) but plain DNS traffic is blocked, usually by an ISP filter. **Selecting it as a plain DNS would stop name resolution**; it works only over DoH |
| `UNREACHABLE` | Not reachable at all, do not select |

The same check runs **before** DNS is applied, so there is no apply-then-roll-back
cycle: an unreachable server is never applied, and a "DoH only" server is refused
when there is no DoH template or the Windows version cannot do DoH. A single
momentary failure is confirmed once more at the normal timeout before it counts,
and the ad-blocking test sends a control query first — a server that answers
nothing at all is "undetermined", not "blocked".

#### Improvements applied either way

These run whether you set the DNS or someone else did.

- **DoH encryption** — the server is added to Windows' known-DoH table
  (`Add-DnsClientDohServerAddress`), then enabled per adapter under
  `DohInterfaceSettings`. The default is "prefer encrypted, fall back to plain if
  necessary", so a hiccup never leaves you offline; `-DnsStrictDoh` removes the
  fallback.
- **IPv4/IPv6 consistency repair** — a custom DNS on one address family while the
  other stays automatic is a common and insidious mistake: some queries bypass
  your provider and go to the router, so the blocklist stops applying. The missing
  side is completed from the **same provider**, and you are told when the network
  has no usable IPv6.
- **Leak protection** — SMHNR is disabled (Windows otherwise queries every adapter
  at once and takes the first answer, which on a VPN leaks outside the tunnel),
  along with parallel A/AAAA queries and LLMNR (what Responder-style tools use to
  steal credentials).
- **Cache tuning** — failed queries are not cached, so a transient error does not
  leave a site "not found" for fifteen minutes; answers are kept at most four
  hours.
- **mDNS / NetBIOS restriction** — Aggressive only, with confirmation. Affects
  printer discovery, Chromecast/AirPlay and older shares.
- **Health verification** — at the end of every run the active DNS latency,
  blocking status and DoH activation are reported.

#### The safety net

After DNS is changed, name resolution is tested; if it fails, **the previous
setting is restored immediately** and you are told. Previous settings are written
to `Backups\<timestamp>\dns-settings.json` on every run, and `-Rollback` restores
them, removes the DoH registrations and clears the saved preference so you are
asked again next time.

### Performance

Power plan (Balanced preserved on laptops for battery life; Ultimate Performance
on desktops) · disk timeout and USB selective suspend disabled · Fast Startup
evaluated · page file analysis, including whether it sits on a slower drive ·
memory management (`DisablePagingExecutive` **only on 16 GB+**) · processor
scheduling · balanced visual effects (ClearType and thumbnails preserved) · Game
Mode on / Game DVR off · hardware-accelerated GPU scheduling · menu delays ·
working set trimming.

### Boot and sleep — read-only

Windows records precise boot timings itself. This module reads them, so instead of
"you have too many startup programs" you get:

```
  Last boot: 47.3 s total  (31.2 s to the desktop, 16.1 s settling afterwards)
  Average over the last 12 boots: 44.8 s   Best: 38.1 s

  Components that delayed recent boots (average, worst first):
      8.4 s  [application ] Dropbox
      5.1 s  [service     ] Some Vendor Update Service
      2.2 s  [driver      ] rtkvhd64.sys
```

Boot time is stored in the history and trended in the report, so a regression
shows up against the drift list that explains it.

Also: what is preventing sleep (`powercfg /requests`), what last woke the machine,
armed wake timers, devices allowed to wake it, and the **sleep study** report on
modern standby laptops — the one artefact that explains "it was at 90% last night
and it is flat now".

### Applications

Installed program summary and the largest ones · redundant runtimes (duplicate
Visual C++ redistributables, out-of-support .NET versions, multiple Java
installations) · `-UpdateApps` for bulk winget upgrades · `-WindowsUpdate` for
scanning and installing · `-Debloat` removes about 45 Store apps (roughly 30
packages including the Store itself, Terminal, Calculator, Photos, Windows
Security, runtimes and `XboxIdentityProvider` are on a protected list) · broken
shortcut detection.

### Features

Obsolete and risky optional features (SMB1, the PowerShell 2.0 engine, Internet
Explorer, XPS services, Work Folders) · installed capabilities · **unused language
packs**, which routinely account for gigabytes and enlarge the servicing payload
of every cumulative update.

---

## Command line

```powershell
# Standard maintenance, no questions
.\Core\DSOpt.ps1 -Mode Balanced -Silent

# Show what it would do, change nothing
.\Core\DSOpt.ps1 -DryRun -Mode Aggressive

# Read-only: audit and diagnose without touching anything
.\Core\DSOpt.ps1 -Only Preflight,Inventory,Security,Stability,Boot,Space

# DNS
.\Core\DSOpt.ps1 -ListDnsProviders          # list the providers
.\Core\DSOpt.ps1 -BenchmarkDns              # benchmark them
.\Core\DSOpt.ps1 -Only Dns -Dns AdGuard     # set DNS only
.\Core\DSOpt.ps1 -Dns "10.0.0.1,10.0.0.2"   # custom addresses
.\Core\DSOpt.ps1 -Dns Auto                  # back to automatic

# Read-only status dashboard
.\Core\DSOpt.ps1 -Status

# Everything
.\Core\DSOpt.ps1 -Mode Aggressive -Debloat -UpdateApps -WindowsUpdate -DisableHibernation -Dns Quad9

# Roll back
.\Core\DSOpt.ps1 -Rollback
.\Core\DSOpt.ps1 -Rollback -OnlyKind registry,service
.\Core\DSOpt.ps1 -ListChanges

# Weekly automatic maintenance (Sunday 03:00, as SYSTEM)
.\Core\DSOpt.ps1 -InstallSchedule Weekly

# Apply a policy profile
.\Core\DSOpt.ps1 -PolicyProfile workstation

# Several machines at once
.\Core\DSOpt.ps1 -ComputerName PC1,PC2,PC3 -Credential (Get-Credential)

# Something went wrong - send the diagnostic file
.\Core\DSOpt.ps1 -LogX                      # copies it to the Desktop
.\Core\DSOpt.ps1 -LogX -Redact              # ...anonymised first
                                            # or just press X in the menu

# Housekeeping
.\Core\DSOpt.ps1 -UpdateManifest            # refresh integrity hashes
.\Core\DSOpt.ps1 -SupportBundle -Redact     # collect logs for sharing
```

> **How the launcher passes arguments on.** `powershell.exe -File` cannot pass
> array arguments: given `-Only A,B` it binds the literal string `"A,B"`, and
> given `-Only A B` it binds only the first element. `DSOptLauncher.exe`
> therefore uses `-Command`, and so does the elevation relaunch, so list
> parameters behave exactly as they do from a PowerShell prompt. It also forwards
> the command line it was given verbatim rather than re-quoting it, which is what
> keeps `-Only Cleanup,Disk` (a two-element list) distinct from
> `-Dns "1.1.1.1,1.0.0.1"` (one string that happens to contain a comma).

### Parameters

| Parameter | Description |
|---|---|
| `-Mode Safe\|Balanced\|Aggressive` | Profile. Defaults to the value in `config.json`, otherwise `Balanced` |
| `-Only` / `-Skip` | Modules: `Preflight, Safety, Inventory, Cleanup, Space, Disk, Drivers, Health, Stability, Security, Privacy, Services, Network, Dns, Performance, Boot, Apps, Features, Postflight` |
| `-DryRun` | Simulation — nothing is changed |
| `-Silent` | Asks nothing (for scheduled tasks). Steps needing confirmation are **skipped**, not assumed to be agreed — a policy profile can force any of them on |
| `-Quiet` | No console output, log file only |
| `-Detailed` | Show the DEBUG stream on the console. It is written to the log file either way |
| `-Status` | Read-only status dashboard, then exit |
| `-PolicyProfile <name>` | Apply a policy profile from `Profiles\` |
| `-Dns <name\|IP list\|Auto>` | DNS provider selection |
| `-DnsDohTemplate <url>` | DoH template for a custom DNS |
| `-DnsStrictDoh` | Encrypted DNS only, never fall back to plain |
| `-ListDnsProviders` | Print the provider list, then exit |
| `-BenchmarkDns` | Run the DNS benchmark, then exit |
| `-NoRestorePoint` | Do not create a restore point |
| `-SkipHealthScan` | Skip the DISM/SFC scans |
| `-Debloat` | Remove pre-installed Store applications |
| `-UpdateApps` | Update everything with winget |
| `-WindowsUpdate` | Scan for and install Windows updates |
| `-DisableHibernation` | Turn off hibernation (deletes `hiberfil.sys`) |
| `-ResetNetworkStack` | Reset Winsock/TCP-IP (requires a restart) |
| `-BlockTelemetryDomains` | Add telemetry blocking to the hosts file |
| `-ClearEventLogs` | Clear the Windows event logs. Not part of any profile |
| `-Rollback` / `-RollbackFrom <folder>` | Reverse recorded changes |
| `-OnlyKind` / `-OnlyModule` | Restrict the rollback to one kind or module |
| `-ListChanges` | List recorded changes without undoing anything |
| `-InstallSchedule Daily\|Weekly\|Monthly` | Install scheduled maintenance |
| `-UninstallSchedule` | Remove scheduled maintenance |
| `-ComputerName` / `-Credential` | Run against remote machines and collect their reports |
| `-CheckUpdate` | Check the configured manifest URL for a newer release |
| `-UpdateManifest` | Regenerate `Config\manifest.json` integrity hashes |
| `-LogX` | Copy `Logs\DSOPT-diagnostic.log` to the Desktop. No admin rights needed. Add `-Redact` to strip the user and computer name |
| `-SupportBundle` / `-Redact` | Collect logs and reports into a zip, optionally anonymised |
| `-OpenReport` | Open the HTML report when finished |

**Exit codes:** `0` success · `1` at least one error · `2` another instance holds
the run lock · `3` the launcher never got as far as the script — the scripts are
not next to it, or the machine has no PowerShell. The first three come from
`Core\DSOpt.ps1`; only the launcher returns `3`, which is why it sits outside the
range the script uses.

> A run started without administrator rights relaunches itself elevated in a new
> window and the first process exits `0` at once, so anything that reads the exit
> code should already be running elevated — as a scheduled task is.

---

## Configuration

`Config\config.json` is created automatically after the first run. It remembers
your preferences so that periodic runs do not ask the same questions again:

```jsonc
{
  "version": 4,
  "mode": "Balanced",
  "dns": {
    "preset": "AdGuard",          // your chosen provider - never asked again
    "customV4": ["94.140.14.14"],
    "strictDoh": false
  },
  "retention": {                   // stop the folders growing forever
    "logs": 3,                     // this run plus the two the diagnostic covers
    "backups": 1,                  // only the newest set is a real rollback target
    "reports": 8,                  // two runs (HTML+JSON+CSV) + the power reports
    "inventory": 3,                // drift needs the previous snapshot only
    "days": 120, "compress": false
  },
  "diagnostic": {                  // the single file that -LogX sends
    "enabled": true,
    "keepRuns": 2,                 // how many runs the file holds
    "logTail": 60,                 // run-log lines embedded when something failed
    "events": true                 // include Windows error events from the run
  },
  "notify": {
    "enabled": false,
    "onlyOnProblem": true,         // stay quiet when everything is fine
    "toast": true,
    "eventLog": true,
    "webhook": "",                 // Discord / Slack / Teams / any JSON endpoint
    "email": { "to": "", "smtp": "", "port": 587, "useSsl": true, "user": "" }
  },
  "security": {
    "autoFix": false,              // audit only, or apply the safe fixes too
    "minSeverity": "Medium"
  },
  "update": { "checkOnRun": false, "manifestUrl": "" },
  "lastRun": { "utc": "...", "gainBytes": 3221225472, "score": 88, "bootMs": 47300 },
  "history": [ /* the last 36 runs, used for the trend charts */ ]
}
```

Edit it freely. The two most useful changes are adjusting `retention`, and
clearing `dns.preset` so that DNS is offered again.

**The SMTP password is deliberately never stored here.** Set a machine environment
variable named `WO_SMTP_PASSWORD` instead; the self-test asserts that no password
field ever appears in the configuration.

---

## Policy profiles

A JSON file in `Profiles\` can force any individual step on or off without editing
code:

```jsonc
{
  "extends": "Balanced",
  "steps": {
    "PrivCopilot": "off",          // never disable Copilot on this machine
    "PrivRecallData": "on",        // ...but delete the Recall archive without asking
    "SvcWindowsSearch": "off",
    "Priv*": "askuser"             // trailing * is a wildcard
  },
  "services": { "keep": ["SysMain", "WSearch"] },
  "apps":     { "keep": ["Microsoft.WindowsMaps"] },
  "features": { "keep": ["WindowsMediaPlayer"] }
}
```

An exact match beats a wildcard, and a match on a step's own key beats a match on
the key it was split out of — so a profile written against a coarser key keeps
working when a step is divided in two.

Two profiles are included: `workstation.json` (a conservative daily driver) and
`audit-only.json` (reports and never changes anything). See `Profiles\README.md`.

---

## Rolling back

Every run creates its own folder under `Backups\<timestamp>\`:

```powershell
.\Core\DSOpt.ps1 -Rollback
```

You choose from the list of backups. The change journal is replayed in reverse:
registry values are restored or **deleted** depending on whether they existed
before, service start types and scheduled task states are returned to what they
were, optional features are re-enabled, DNS settings are restored (DoH
registrations removed, saved preference cleared) and the hosts block is removed.

Changes recorded as irreversible are listed for you to undo by hand rather than
being pushed through the generic handlers. A backup set that carries no journal
falls back to a `.reg`/CSV restore, with a warning that it cannot delete values
created from nothing.

**What cannot be rolled back:** deleted files (temp, caches, logs — they were
disposable), Windows.old, DISM `/ResetBase`, removed Store applications (they
reinstall from the Store; the list is saved in `removed-store-packages.txt`).
Quarantined installer packages are simply moved, so they can be moved back.

For anything heavier there is the system restore point: `rstrui.exe`

---

## Diagnostics

```powershell
.\Core\DSOpt.ps1 -LogX            # copies the diagnostic file to the Desktop
.\Core\DSOpt.ps1 -LogX -Redact    # ...with the user and computer name stripped
```

The usual way in is simpler: **press `X` in the menu**. Either route lands the
file on the Desktop as `DSOPT-diagnostic-<COMPUTER>-<timestamp>.log`, ready to
attach to a message.

`-LogX` needs no administrator rights and takes no lock — it has to work on a
machine that is already misbehaving.

---

## Notifications

A scheduled run happens silently as SYSTEM at 03:00 and nobody sees the result.
Enable `notify.enabled` and the outcome goes to:

- the **Windows event log** (source `DSOpt`, in Application), so monitoring tools
  can collect it. If that source cannot be registered, an already-registered one
  is reused rather than letting notifications stop silently
- a **desktop toast** when an interactive session exists
- a **webhook** — the payload carries Discord, Slack/Teams and generic JSON shapes
  at once, so it works with any common endpoint
- **email** over SMTP

With `onlyOnProblem` (the default) a notification is only sent when a step failed,
a serious finding was raised, or postflight verification failed.

---

## Testing

```powershell
.\Tests\Run-Tests.ps1
```

A dependency-free runner with 264 checks. It never touches the real machine:
everything is written to a temporary folder and a scratch registry key under
`HKCU`, both removed afterwards. Exit code `0` = all passed.

It verifies that every file parses, every module loads, every registered module
function exists, the pure helpers behave, the policy engine resolves correctly,
the journal records the right undo action, retention never deletes the current
run's log, `Invoke-WONative` does not deadlock and honours its timeout, and the
report generator produces valid HTML/JSON/SVG — and, most importantly:

- **the simulation contract**: in `-DryRun`, `Assert-WOCanMutate` returns false, no
  registry value is created, no file is deleted and no journal entry is written
- **the crash dump exclusion**: every dump location is recognised, and the folder
  deletion helper refuses one even when pointed at it directly
- **the consent contract**: an `-AskUser` step does not run under `-Silent`, the
  skip is recorded with its reason, and a policy profile can still force it on
- **the sources stay ASCII**: PowerShell 5.1 decodes a BOM-less `.ps1` with the
  machine's ANSI code page, so one stray accented character in a comment would mean
  the file parses differently in Ankara than in Seattle
- **the edition gate**: LTSC is classified from `EditionID` and not the localised
  caption, `EnterpriseG` is not mistaken for LTSC, IoT LTSC gets ten years where
  plain LTSC gets five, a step aimed at an absent surface is skipped *with the
  edition named as the reason*, and an unknown surface fails open
- **the Recall contract**: the snapshots are deleted only *after* Recall is switched
  off, always with confirmation, and journalled as irreversible rather than
  pretending `-Rollback` covers it
- **output ordering**: a few hundred numbered lines from an external command come
  back in the order they were written, so a multi-line record cannot have a field
  attributed to the wrong entry
- **driver identity**: only two copies of the same INF count as versions of each
  other, a US-format driver date parses under a dd/MM culture, and a package whose
  identity cannot be read is never pruned
- **per-user reads**: no module reads Run or Uninstall keys from `HKCU` alone
- **clean-up accounting**: excluded and too-recent items are neither deleted nor
  counted, and the folder is walked once rather than before and after
- **profiles survive a step being split**: `PrivAiFeatures` became four keys, and a
  profile written against the single old name still governs all four

`Tests\DSOpt.Tests.ps1` covers the core of the same ground in Pester 5 syntax for
anyone who already has Pester 5 installed (Windows ships with 3.4, which cannot run
it — hence the standalone runner). The standalone runner is authoritative and has
the wider coverage.

---

## Scope and non-goals

### Crash dumps are deliberately excluded

**This tool never reads, copies, analyses or deletes memory dumps, minidumps,
`LiveKernelReports`, per-application `CrashDumps` folders or Windows Error
Reporting records.**

They are the only evidence a crash leaves behind, and what happens to them is the
owner's decision, not a maintenance tool's. The exclusion is enforced in one place
— `Test-WOCrashDumpPath` in `Modules\00-Core.ps1` — which the folder deletion
helper consults before touching anything, and the corresponding `cleanmgr`
categories are on a permanent never-select list. The self-test asserts all of this
so it cannot regress.

The one related setting that *is* applied belongs to privacy rather than clean-up:
Windows Error Reporting **uploads** to Microsoft are disabled. Local records are
left exactly as they are.

### Deliberately not done

These are common "optimisations" that do harm, and are left out on purpose:

- **Defragmenting an SSD** — shortens its life for no benefit
- **Blindly disabling Prefetch/Superfetch** — measurably harmful on an HDD
- **`autotuninglevel=disabled`** — reduces download speed
- **`DisablePagingExecutive` on a machine with little RAM** — causes stalls
- **Disabling the page file**
- **Registry "cleaners"** — no measurable benefit, real risk of breakage
- **Clearing the event logs as part of maintenance** — available only as the
  explicit `-ClearEventLogs`
- **Assuming consent in `-Silent` mode** — a step that needs a human decision is
  skipped when there is no human, not taken as agreed
- **Disabling Microsoft Defender, or adding exclusions to it** — the tool audits
  exclusions rather than creating them
- **Blocking telemetry with firewall rules** — causes silent breakage
- **Deleting the `WinSxS` folder by hand**
- **Changing DNS without asking** — if you have already made a choice, it is left
  alone
- **Making strict DoH the default** — one hiccup and you are offline; the default is
  "prefer encrypted, fall back if necessary"
- **Disabling IPv6** — Microsoft does not support it, and a *partial* disable is
  worse than either extreme, because Windows still tries IPv6 first and waits for
  the timeout
- **Turning off UAC, or auto-enabling RDP** — both are audited and reported, never
  changed silently

---

## Operational notes

- **Duration**: 15–45 minutes on the Balanced profile including DISM/SFC.
  `-SkipHealthScan` brings it down to 3–8 minutes.
- **The first run reclaims the most.** Later ones are much quicker and gain far
  less — that is normal and expected.
- **A run can end with less free space than it started with**, and usually should
  when it created a restore point; the summary says where the difference went.
- **The Aggressive profile** runs `/ResetBase` (installed updates can no longer be
  removed) and can delete Windows.old. It downgrades itself to Balanced when no
  restore point could be created, and because it asks before each critical step,
  `-Mode Aggressive -Silent` deliberately does **less** than an interactive
  Aggressive run: every step that would have asked is skipped.
- **On a laptop** the power plan, wireless adapter power management and
  `SystemResponsiveness` are handled differently.
- If a program stops working: `services.msc` → set the relevant service to
  Automatic, or use `-Rollback`.
- If a network printer disappears: mDNS/NetBIOS may have been disabled (Aggressive
  profile) — `-Rollback`.
- Only one instance may change the machine at a time. A second exits with code `2`
  rather than racing the first.
- **The log file is created only once a run commits to doing something.** Opening
  the menu and pressing `0`, or looking at the status dashboard, leaves nothing
  behind — an empty log records nothing and would still push a real one out of the
  retention limit.
- **Log lines carry the full date**, not just the clock, because a run started late
  in the evening crosses midnight.
- **The log always contains the DEBUG stream**, including the output of every
  external command. `-Detailed` decides whether you also watch it go past; `-Quiet`
  silences the console and changes nothing about the file.
- Characters outside the machine's OEM code page are lost by the child program
  itself before this tool ever sees the bytes — a Windows console limitation that no
  decoder can undo. Preflight reports it once when it applies.

---

## License

Apache License 2.0 — see [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).

Use it, change it, fork it, ship it, sell it. Three obligations travel with it:

- **Say what you changed** (§4b) — modified files have to carry a prominent
  notice that you changed them.
- **Keep the attribution** (§4d) — the contents of `NOTICE` have to be reproduced
  in any distribution of a derivative work: in its own `NOTICE`, in its
  documentation, or wherever it already shows third-party notices.
- **The name is not part of the grant** (§6) — no trademark rights are licensed,
  so a fork needs a name of its own rather than "DSOpt".

Contributions fall under §5: anything deliberately submitted for inclusion is
under these same terms, with no separate paperwork.
