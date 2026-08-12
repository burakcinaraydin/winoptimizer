<#
.SYNOPSIS
    DSOpt - Delta-log & State-Aware Windows Optimizer. Windows maintenance,
    audit and optimisation tool - built to be run periodically.

.DESCRIPTION
    A single-command Windows maintenance script that elevates itself, backs up
    before it changes anything, and records every change so that all of them
    can be reversed precisely.

      Preflight    : is it safe to run now? (battery, disk health, busy state)
      Safety       : verified restore point, registry/service backups, journal
      Inventory    : full snapshot and drift detection against the last run
      Cleanup      : fully automated cleanmgr plus 30+ extra locations
      Space        : where the disk actually went, including installer orphans
      Disk         : TRIM for SSDs, defragmentation for HDDs, SMART and wear
      Drivers      : problem devices, driver ages, driver store pruning
      Health       : DISM, SFC, component store, WMI, WinRE, backup readiness
      Stability    : hardware errors, unexpected shutdowns, reliability index
      Security     : a 0-100 posture audit with optional automatic fixes
      Privacy      : telemetry, advertising ID, Recall/Copilot, tracking tasks
      Services     : hardware-aware service tuning and startup analysis
      Network      : caches, TCP tuning, real MTU, jitter, loss and throughput
      DNS          : provider choice, DoH encryption, leak protection
      Performance  : power plan, memory, visual effects, GPU scheduling
      Boot         : real boot timings and what exactly is slowing them down
      Apps         : winget updates, Windows Update, debloat, stale runtimes
      Features     : obsolete optional features and unused language packs
      Postflight   : verify the machine still works; revert anything that broke

    Crash dumps are deliberately out of scope: this tool never reads, copies,
    analyses or deletes memory dumps, minidumps or Windows Error Reporting
    records.

    Every change is reversible: .\Core\DSOpt.ps1 -Rollback

.PARAMETER Mode
    Safe       : only completely safe, easily reversed operations
    Balanced   : the default. The right balance for most people.
    Aggressive : maximum gain, some features turned off (with confirmation)

.PARAMETER DryRun
    Shows what would be done without changing anything (simulation).

.PARAMETER Only
    Runs only the named modules.

.PARAMETER Skip
    Skips the named modules.

.EXAMPLE
    .\DSOptLauncher.exe
    Opens the interactive menu (the usual way in: double-click it).

.EXAMPLE
    .\Core\DSOpt.ps1 -Mode Balanced -Silent
    Standard maintenance with no questions (suitable for a scheduled task).

.EXAMPLE
    .\Core\DSOpt.ps1 -DryRun -Mode Aggressive
    Shows what the aggressive profile would do, and changes nothing.

.EXAMPLE
    .\Core\DSOpt.ps1 -Only Security,Inventory
    Runs only the security audit and drift detection - both read-only.

.EXAMPLE
    .\Core\DSOpt.ps1 -Rollback -OnlyKind registry
    Reverses only the registry changes of a previous run.

.NOTES
    DSOpt - Delta-log & State-Aware Windows Optimizer
    Copyright 2026 burakcinaraydin

    Licensed under the Apache License, Version 2.0. See the LICENSE and NOTICE
    files at the root of this distribution, or:
    http://www.apache.org/licenses/LICENSE-2.0

    A modified copy of this file has to say plainly that it was changed
    (License, section 4b).
#>

[CmdletBinding()]
param(
    [ValidateSet('Safe', 'Balanced', 'Aggressive')]
    [string]$Mode = 'Balanced',

    [ValidateSet('Preflight', 'Safety', 'Inventory', 'Cleanup', 'Space', 'Disk', 'Drivers', 'Health',
                 'Stability', 'Security', 'Privacy', 'Services', 'Network', 'Dns', 'Performance',
                 'Boot', 'Apps', 'Features', 'Postflight')]
    [string[]]$Only,

    [ValidateSet('Preflight', 'Safety', 'Inventory', 'Cleanup', 'Space', 'Disk', 'Drivers', 'Health',
                 'Stability', 'Security', 'Privacy', 'Services', 'Network', 'Dns', 'Performance',
                 'Boot', 'Apps', 'Features', 'Postflight')]
    [string[]]$Skip,

    [switch]$DryRun,
    [switch]$Silent,
    [switch]$Quiet,
    [switch]$Detailed,

    [switch]$NoRestorePoint,
    [switch]$SkipHealthScan,

    [switch]$Debloat,
    [switch]$UpdateApps,
    [switch]$WindowsUpdate,
    [switch]$BlockTelemetryDomains,
    [switch]$DisableHibernation,
    [switch]$ResetNetworkStack,

    # Clearing the Windows event logs reclaims a few hundred megabytes at most
    # and destroys the only record of why the machine crashed, which drivers
    # keep failing, and what the Stability module trends over time - including
    # this tool's own history. It is not a maintenance operation, so it is not
    # part of any profile: it happens only when it is asked for by name.
    [switch]$ClearEventLogs,

    # --- Policy profile ------------------------------------------------------
    # Name of a JSON file in Profiles\ that overrides individual steps.
    # NOTE: not named -Profile, because $Profile is a PowerShell automatic
    # variable and shadowing it inside the script would be a trap.
    [string]$PolicyProfile,

    # --- DNS -----------------------------------------------------------------
    # A provider name (Cloudflare, Quad9, AdGuard, Mullvad, Dns0, ...),
    # 'Auto' (back to DHCP) or a literal address list: "1.1.1.1,1.0.0.1"
    [string]$Dns,
    [string]$DnsDohTemplate,
    [switch]$DnsStrictDoh,
    [switch]$ListDnsProviders,
    [switch]$BenchmarkDns,

    [switch]$Status,
    [switch]$OpenReport,

    # --- Rollback ------------------------------------------------------------
    [switch]$Rollback,
    [string]$RollbackFrom,
    [ValidateSet('registry', 'service', 'task', 'dns', 'hosts', 'feature', 'netsh', 'power')]
    [string[]]$OnlyKind,
    [string]$OnlyModule,
    [switch]$ListChanges,

    # --- Scheduling ----------------------------------------------------------
    [ValidateSet('Daily', 'Weekly', 'Monthly')]
    [string]$InstallSchedule,
    [switch]$UninstallSchedule,

    # --- Housekeeping --------------------------------------------------------
    [switch]$CheckUpdate,
    [switch]$UpdateManifest,
    [switch]$SupportBundle,
    [switch]$Redact,

    # Copies Logs\DSOPT-diagnostic.log - the single file describing the last few
    # runs and everything known about anything that failed - to the Desktop,
    # ready to be sent to whoever is helping. Combine with -Redact to strip the
    # user and computer name first.
    [switch]$LogX,

    # --- Remote --------------------------------------------------------------
    [string[]]$ComputerName,
    [pscredential]$Credential
)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

# ---------------------------------------------------------------------------
#  Console encoding
# ---------------------------------------------------------------------------
try {
    [Console]::OutputEncoding = [Text.Encoding]::UTF8
    $OutputEncoding = [Text.Encoding]::UTF8
} catch { }

# ---------------------------------------------------------------------------
#  Administrator rights - re-launch elevated if needed
# ---------------------------------------------------------------------------
function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

# -LogX only reads a file this tool wrote and copies it to the Desktop. Raising
# a UAC prompt for that would be theatre, and it would make the one command a
# user runs when something is already broken harder than it needs to be.
if (-not (Test-IsAdmin) -and -not $ComputerName -and -not $LogX) {
    Write-Host ''
    Write-Host '  This tool requires administrator rights. Requesting elevation...' -ForegroundColor Yellow
    Write-Host ''

    # NOTE: -File cannot carry array parameters. Given "-Only A,B" it binds the
    # literal string "A,B" and ValidateSet rejects it; given "-Only A B" it
    # binds only the first element. The elevated instance is therefore started
    # with -Command, which parses its argument as real PowerShell.
    function ConvertTo-WOQuoted {
        param($Value)
        return "'" + ([string]$Value).Replace("'", "''") + "'"
    }

    $inner = '& ' + (ConvertTo-WOQuoted $PSCommandPath)
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [switch]) {
            if ($kv.Value.IsPresent) { $inner += " -$($kv.Key)" }
        }
        elseif ($kv.Value -is [pscredential]) {
            continue    # credentials are never passed across a process boundary
        }
        elseif ($kv.Value -is [array]) {
            $items = ($kv.Value | ForEach-Object { ConvertTo-WOQuoted $_ }) -join ','
            $inner += " -$($kv.Key) $items"
        }
        else {
            $inner += " -$($kv.Key) " + (ConvertTo-WOQuoted $kv.Value)
        }
    }

    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', ('"' + $inner + '"'))

    try {
        Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argList -Verb RunAs -ErrorAction Stop
    } catch {
        Write-Host '  Elevation was declined or failed.' -ForegroundColor Red
        Write-Host '  Run the script from a PowerShell window opened as administrator.' -ForegroundColor Red
        Read-Host '  Press Enter to close'
    }
    exit
}

# ---------------------------------------------------------------------------
#  Global state
# ---------------------------------------------------------------------------
# This script lives in Core\. Everything else - Modules, Profiles, Config,
# Logs, Backups, Reports, Inventory - hangs off the project root one level
# above it, so $root is the PARENT of the folder holding this file.
$root      = Split-Path -Parent (Split-Path -Parent $PSCommandPath)
$stamp     = Get-Date -Format 'yyyyMMdd-HHmmss'
$logDir    = Join-Path $root 'Logs'
$backupDir = Join-Path $root ("Backups\$stamp")
$reportDir = Join-Path $root 'Reports'
$invDir    = Join-Path $root 'Inventory'

# $backupDir is deliberately NOT created here. Creating it up front means every
# -Status, -LogX or menu-and-quit invocation leaves an empty timestamped folder
# behind, and with retention keeping only the newest backup set, an empty folder
# would evict the real one. Assert-WOBackupDir creates it on first write.
foreach ($d in @($logDir, $reportDir, $invDir)) {
    if (-not (Test-Path -LiteralPath $d)) { $null = New-Item -ItemType Directory -Path $d -Force }
}

$Global:WO = @{
    Version             = '2.1.0'
    Root                = $root
    LogFile             = Join-Path $logDir "dsopt-$stamp.log"
    BackupDir           = $backupDir
    ReportDir           = $reportDir
    StartTime           = Get-Date

    Mode                = $Mode
    DryRun              = [bool]$DryRun
    Silent              = [bool]$Silent
    Quiet               = [bool]$Quiet
    Verbose             = [bool]$Detailed

    NoRestorePoint        = [bool]$NoRestorePoint
    SkipHealthScan        = [bool]$SkipHealthScan
    Debloat               = [bool]$Debloat
    UpdateApps            = [bool]$UpdateApps
    WindowsUpdate         = [bool]$WindowsUpdate
    BlockTelemetryDomains = [bool]$BlockTelemetryDomains
    DisableHibernation    = [bool]$DisableHibernation
    ResetNetworkStack     = [bool]$ResetNetworkStack
    ClearEventLogs        = [bool]$ClearEventLogs

    DnsRequest          = $Dns
    DnsDohTemplate      = $DnsDohTemplate
    DnsStrictDoh        = [bool]$DnsStrictDoh
    Config              = $null
    DnsState            = $null
    DnsBenchmark        = $null
    HardwareProfile     = $null

    # --- Run state -----------------------------------------------------------
    CurrentModule       = ''
    CurrentStep         = ''
    Mutex               = $null
    Blocks              = @{}
    IsRemoteSession     = $false
    VssUsable           = $true
    MutationCount       = 0

    Results             = New-Object System.Collections.ArrayList
    Errors              = New-Object System.Collections.ArrayList
    Tips                = New-Object System.Collections.ArrayList
    Findings            = New-Object System.Collections.ArrayList
    Journal             = New-Object System.Collections.ArrayList
    SimulatedChanges    = New-Object System.Collections.ArrayList
    RegistryChanges     = New-Object System.Collections.ArrayList
    ServiceChanges      = New-Object System.Collections.ArrayList
    TaskChanges         = New-Object System.Collections.ArrayList
    BackedUpKeys        = New-Object System.Collections.ArrayList
    ExtraReports        = @()

    Freed               = [double]0
    TotalGain           = [double]0
    ShadowBefore        = $null
    ShadowAfter         = $null
    RebootRequired      = $false
    RestorePointCreated = $false
    PostflightOk        = $null
    PostflightFailures  = $null

    # --- Facts collected during the run --------------------------------------
    # Every key a module writes is declared here, even though a PowerShell
    # hashtable would happily accept one that is not. This table is what the
    # HTML report, the JSON report, the diagnostic file and the status
    # dashboard all read, so a key that exists only as an assignment somewhere
    # under Modules\ is shared state nobody can find by looking. Fourteen of
    # them had accumulated that way; Tests\Run-Tests.ps1 now asserts that no
    # module writes a key this block does not declare.
    SystemInfo          = $null
    Platform            = $null
    DiskInventory       = $null
    DiskHealth          = $null
    StartupItems        = $null
    VolumesBefore       = $null
    VolumesAfter        = $null
    RecentErrors        = $null
    HtmlReport          = $null
    JsonReport          = $null
    Inventory           = $null
    InventoryFile       = $null
    Drift               = $null
    SecurityScore       = $null
    SecurityChecks      = $null
    ListeningPorts      = $null
    BootTimeMs          = $null
    BootHistory         = $null
    BootDelays          = $null
    SleepBlockers       = $null
    ReliabilityIndex    = $null
    ReliabilityTrend    = $null
    NetworkQuality      = $null
    Throughput          = $null
    PathMtu             = $null
    InstalledCount      = 0
    UwpCount            = 0

    # Space analysis
    LargestFolders      = $null
    LargestFiles        = $null
    VirtualDisks        = $null
    Duplicates          = $null
    InstallerOrphans    = $null

    # Drivers
    ProblemDevices      = $null
    DriverAges          = $null

    # Optional features, capabilities and language packs
    EnabledFeatures     = $null
    Capabilities        = $null
    Languages           = $null
}

# ---------------------------------------------------------------------------
#  Load the modules
# ---------------------------------------------------------------------------
$moduleDir = Join-Path $root 'Modules'
if (-not (Test-Path -LiteralPath $moduleDir)) {
    Write-Host "  ERROR: the 'Modules' folder was not found: $moduleDir" -ForegroundColor Red
    Read-Host '  Press Enter to close'
    exit 1
}

$loaded = 0
foreach ($m in (Get-ChildItem -LiteralPath $moduleDir -Filter '*.ps1' | Sort-Object Name)) {
    try {
        . $m.FullName
        $loaded++
    } catch {
        Write-Host ("  ERROR: module failed to load -> {0}" -f $m.Name) -ForegroundColor Red
        Write-Host ("        {0}" -f $_.Exception.Message) -ForegroundColor DarkRed
        Read-Host '  Press Enter to close'
        exit 1
    }
}
if ($loaded -eq 0) {
    Write-Host '  ERROR: there are no .ps1 files in the Modules folder.' -ForegroundColor Red
    exit 1
}

# ---------------------------------------------------------------------------
#  Module registry
# ---------------------------------------------------------------------------
$Script:ModuleRegistry = [ordered]@{
    'Preflight'   = @{ Fn = 'Invoke-WOPreflight';   Desc = 'Is it safe and sensible to run now?'; ReadOnly = $true }
    'Safety'      = @{ Fn = 'Invoke-WOSafety';      Desc = 'Restore point, backups and the change journal' }
    'Inventory'   = @{ Fn = 'Invoke-WOInventory';   Desc = 'Machine inventory and drift detection'; ReadOnly = $true }
    'Cleanup'     = @{ Fn = 'Invoke-WOCleanup';     Desc = 'cleanmgr plus a deep manual clean-up' }
    'Space'       = @{ Fn = 'Invoke-WOSpace';       Desc = 'Where the disk actually went' }
    'Disk'        = @{ Fn = 'Invoke-WODisk';        Desc = 'SSD TRIM / HDD defragmentation, SMART' }
    'Drivers'     = @{ Fn = 'Invoke-WODrivers';     Desc = 'Problem devices and the driver store' }
    'Health'      = @{ Fn = 'Invoke-WOHealth';      Desc = 'DISM, SFC, WMI, WinRE, backup readiness' }
    'Stability'   = @{ Fn = 'Invoke-WOStability';   Desc = 'Hardware errors and unexpected shutdowns'; ReadOnly = $true }
    'Security'    = @{ Fn = 'Invoke-WOSecurity';    Desc = 'Security posture audit and score' }
    'Privacy'     = @{ Fn = 'Invoke-WOPrivacy';     Desc = 'Telemetry and privacy' }
    'Services'    = @{ Fn = 'Invoke-WOServices';    Desc = 'Services and startup programs' }
    'Network'     = @{ Fn = 'Invoke-WONetwork';     Desc = 'Network caches, tuning and measurement' }
    'Dns'         = @{ Fn = 'Invoke-WODns';         Desc = 'DNS provider, DoH encryption, leak protection' }
    'Performance' = @{ Fn = 'Invoke-WOPerformance'; Desc = 'Power plan, memory, visual effects' }
    'Boot'        = @{ Fn = 'Invoke-WOBootPerf';    Desc = 'Boot timings and sleep behaviour'; ReadOnly = $true }
    'Apps'        = @{ Fn = 'Invoke-WOApps';        Desc = 'Updates and pre-installed software' }
    'Features'    = @{ Fn = 'Invoke-WOFeatures';    Desc = 'Optional features and language packs' }
    'Postflight'  = @{ Fn = 'Invoke-WOPostflight';  Desc = 'Verify nothing broke, and revert it if it did' }
}

$Script:TaskName = 'DSOpt - Scheduled Maintenance'

# Names this tool registered under before it was renamed. Kept so that a
# machine scheduled by an older copy can still be found, re-registered and
# cleanly unregistered - never written, only looked for and removed.
$Script:LegacyTaskNames = @(
    'Windows Optimizer - Scheduled Maintenance'
    'Windows Optimizer - Periyodik Bakim'
)

# ---------------------------------------------------------------------------
#  Scheduled task management
# ---------------------------------------------------------------------------

function Install-WOSchedule {
    param([ValidateSet('Daily', 'Weekly', 'Monthly')][string]$Frequency)

    Confirm-WOLogSession
    Write-WOSection 'SCHEDULED MAINTENANCE' "Frequency: $Frequency"

    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Mode Balanced -Silent -Quiet' -f $PSCommandPath) `
        -WorkingDirectory $Global:WO.Root

    $trigger = switch ($Frequency) {
        'Daily'   { New-ScheduledTaskTrigger -Daily  -At '03:00' }
        'Weekly'  { New-ScheduledTaskTrigger -Weekly -At '03:00' -DaysOfWeek Sunday }
        'Monthly' {
            # A true monthly trigger needs a CIM-based definition; a four-week
            # interval is close enough and far simpler to maintain.
            New-ScheduledTaskTrigger -Weekly -At '03:00' -DaysOfWeek Sunday -WeeksInterval 4
        }
    }

    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries:$false `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -RunOnlyIfNetworkAvailable:$false `
        -ExecutionTimeLimit (New-TimeSpan -Hours 4) `
        -MultipleInstances IgnoreNew `
        -Compatibility Win8

    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest

    try {
        Unregister-ScheduledTask -TaskName $Script:TaskName -Confirm:$false -ErrorAction SilentlyContinue
        foreach ($legacy in $Script:LegacyTaskNames) {
            Unregister-ScheduledTask -TaskName $legacy -Confirm:$false -ErrorAction SilentlyContinue
        }
        Register-ScheduledTask -TaskName $Script:TaskName -Action $action -Trigger $trigger `
            -Settings $settings -Principal $principal `
            -Description 'Periodic Windows maintenance with DSOpt (clean-up, TRIM/defrag, security audit, drift detection).' `
            -ErrorAction Stop | Out-Null

        Write-WOLog ("Scheduled task created: '{0}'" -f $Script:TaskName) -Level OK
        Write-WOLog ("Frequency: {0}, at 03:00, as SYSTEM, not while on battery." -f $Frequency) -Level INFO
        Write-WOLog 'To remove it: .\Core\DSOpt.ps1 -UninstallSchedule' -Level INFO
        Write-WOLog 'To be told the outcome, enable notifications in config.json (notify.enabled).' -Level INFO
    } catch {
        Write-WOLog ("The scheduled task could not be created: {0}" -f $_.Exception.Message) -Level ERR
    }
}

function Uninstall-WOSchedule {
    Confirm-WOLogSession
    Write-WOSection 'SCHEDULED MAINTENANCE' 'Removing the task'
    $removed = 0
    foreach ($name in (@($Script:TaskName) + $Script:LegacyTaskNames)) {
        $t = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        if ($t) {
            try {
                Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction Stop
                Write-WOLog ("Removed: {0}" -f $name) -Level OK
                $removed++
            } catch {
                Write-WOLog ("Could not remove {0}: {1}" -f $name, $_.Exception.Message) -Level ERR
            }
        }
    }
    if ($removed -eq 0) { Write-WOLog 'No scheduled task is registered.' -Level INFO }
}

# ---------------------------------------------------------------------------
#  Remote execution
# ---------------------------------------------------------------------------

function Invoke-WORemote {
    param([string[]]$Computers, [pscredential]$Cred)

    Confirm-WOLogSession
    Write-WOBanner
    Write-WOSection 'REMOTE MAINTENANCE' ("{0} target computer(s)" -f $Computers.Count)

    $localRoot = $Global:WO.Root
    $collected = @()

    foreach ($computer in $Computers) {
        Write-WOLog ("--- {0} ---" -f $computer) -Level STEP

        try {
            $sessionArgs = @{ ComputerName = $computer; ErrorAction = 'Stop' }
            if ($Cred) { $sessionArgs['Credential'] = $Cred }
            $session = New-PSSession @sessionArgs
        } catch {
            Write-WOLog ("{0}: could not connect - {1}" -f $computer, $_.Exception.Message) -Level ERR -Indent 1
            continue
        }

        try {
            # Stage the tool on the remote machine
            $remoteRoot = Invoke-Command -Session $session -ScriptBlock {
                $p = Join-Path $env:ProgramData 'DSOpt'
                foreach ($sub in @($p, (Join-Path $p 'Core'), (Join-Path $p 'Modules'))) {
                    if (-not (Test-Path -LiteralPath $sub)) { $null = New-Item -ItemType Directory -Path $sub -Force }
                }
                $p
            }

            Copy-Item -Path (Join-Path $localRoot 'Core\DSOpt.ps1') -Destination (Join-Path $remoteRoot 'Core') -ToSession $session -Force
            Get-ChildItem -LiteralPath (Join-Path $localRoot 'Modules') -Filter '*.ps1' | ForEach-Object {
                Copy-Item -Path $_.FullName -Destination (Join-Path $remoteRoot 'Modules') -ToSession $session -Force
            }

            Write-WOLog ("{0}: running maintenance..." -f $computer) -Level INFO -Indent 1

            $result = Invoke-Command -Session $session -ArgumentList $remoteRoot, $Global:WO.Mode -ScriptBlock {
                param($rootPath, $runMode)
                & (Join-Path $rootPath 'Core\DSOpt.ps1') -Mode $runMode -Silent -Quiet
                $json = Get-ChildItem -LiteralPath (Join-Path $rootPath 'Reports') -Filter 'report-*.json' -ErrorAction SilentlyContinue |
                        Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if ($json) { Get-Content -LiteralPath $json.FullName -Raw -Encoding UTF8 } else { $null }
            }

            if ($result) {
                $outFile = Join-Path $Global:WO.ReportDir ("remote-{0}-{1}.json" -f $computer, (Get-Date -Format 'yyyyMMdd-HHmmss'))
                [IO.File]::WriteAllText($outFile, $result, (New-Object Text.UTF8Encoding($true)))
                Write-WOLog ("{0}: report collected -> {1}" -f $computer, (Split-Path $outFile -Leaf)) -Level OK -Indent 1

                try {
                    $parsed = $result | ConvertFrom-Json
                    Write-WOLog ("{0}: reclaimed {1}, {2} findings, security score {3}" -f `
                            $computer,
                            (Format-WOBytes ([double]$parsed.summary.reclaimedBytes)),
                            $parsed.summary.findings,
                            $parsed.summary.securityScore) -Level INFO -Indent 1
                    $collected += $parsed
                } catch { }
            } else {
                Write-WOLog ("{0}: the run finished but no report was returned." -f $computer) -Level WARN -Indent 1
            }
        } catch {
            Write-WOLog ("{0}: remote run failed - {1}" -f $computer, $_.Exception.Message) -Level ERR -Indent 1
        } finally {
            Remove-PSSession -Session $session -ErrorAction SilentlyContinue
        }
    }

    Write-Host ''
    Write-WOLog ("Remote maintenance finished on {0} of {1} computer(s)." -f $collected.Count, $Computers.Count) -Level OK
    Write-WOLog ("Collected reports are in: {0}" -f $Global:WO.ReportDir) -Level INFO
}

# ---------------------------------------------------------------------------
#  Interactive menu
# ---------------------------------------------------------------------------

function Show-WOMenu {
    $selectedModules = $null

    while ($true) {
        Clear-Host
        Write-WOBanner

        $si = $Global:WO.SystemInfo
        Write-Host ("   System  : {0} {1} (build {2})" -f $si.OSName, $si.DisplayVersion, $si.Build) -ForegroundColor DarkGray
        Write-Host ("   Hardware: {0} | {1} RAM" -f $si.CPU, (Format-WOBytes $si.RAMBytes)) -ForegroundColor DarkGray
        $sysVol = Get-WOVolumeSnapshot | Where-Object { $_.Letter -eq $env:SystemDrive.TrimEnd(':') } | Select-Object -First 1
        if ($sysVol) {
            Write-Host ("   Disk    : {0}: {1} free of {2}" -f $sysVol.Letter, (Format-WOBytes $sysVol.Free), (Format-WOBytes $sysVol.Size)) -ForegroundColor DarkGray
        }
        $cfg = $Global:WO.Config
        if ($cfg -and $cfg.lastRun.utc) {
            try {
                $lw = [datetime]::Parse($cfg.lastRun.utc).ToLocalTime()
                $extra = ''
                if ($cfg.lastRun.score) { $extra = ", security score {0}/100" -f $cfg.lastRun.score }
                Write-Host ("   Last run: {0} ({1:N0} days ago{2})" -f $lw.ToString('dd/MM/yyyy'), ((Get-Date) - $lw).TotalDays, $extra) -ForegroundColor DarkGray
            } catch { }
        }
        Write-Host ''
        Write-Host '   ------------------------------------------------------------------' -ForegroundColor DarkCyan
        Write-Host '    1  Quick maintenance    ' -NoNewline -ForegroundColor White; Write-Host '(Safe - nothing with any risk)' -ForegroundColor DarkGray
        Write-Host '    2  Standard maintenance ' -NoNewline -ForegroundColor Green; Write-Host '(Balanced - RECOMMENDED)' -ForegroundColor DarkGray
        Write-Host '    3  Deep maintenance     ' -NoNewline -ForegroundColor Yellow; Write-Host '(Aggressive - asks before each critical step)' -ForegroundColor DarkGray
        Write-Host ''
        Write-Host '    4  Simulation           ' -NoNewline -ForegroundColor Magenta; Write-Host '(Changes nothing, shows what it would do)' -ForegroundColor DarkGray
        Write-Host '    5  Choose modules       ' -NoNewline -ForegroundColor White; Write-Host '(Run only the parts you want)' -ForegroundColor DarkGray
        Write-Host ''
        Write-Host '    6  Disk clean-up + TRIM/defragmentation only' -ForegroundColor White
        Write-Host '    7  Telemetry and privacy only' -ForegroundColor White
        Write-Host '    8  System health scan only (DISM + SFC)' -ForegroundColor White
        Write-Host ''
        Write-Host '    A  Security audit       ' -NoNewline -ForegroundColor Cyan; Write-Host '(0-100 posture score, reports before it fixes)' -ForegroundColor DarkGray
        Write-Host '    I  What changed         ' -NoNewline -ForegroundColor Cyan; Write-Host '(drift since the last run - read-only)' -ForegroundColor DarkGray
        Write-Host '    P  Why is it slow?      ' -NoNewline -ForegroundColor Cyan; Write-Host '(boot timings, stability, space - read-only)' -ForegroundColor DarkGray
        Write-Host ''
        Write-Host '    D  DNS settings         ' -NoNewline -ForegroundColor Cyan; Write-Host '(Quad9 / AdGuard / Cloudflare / custom + DoH)' -ForegroundColor DarkGray
        Write-Host '    B  DNS benchmark        ' -NoNewline -ForegroundColor Cyan; Write-Host '(which is fastest, which blocks adverts)' -ForegroundColor DarkGray
        Write-Host '    S  System status        ' -NoNewline -ForegroundColor White; Write-Host '(read-only dashboard, changes nothing)' -ForegroundColor DarkGray
        Write-Host ''
        Write-Host '    9  Install or remove scheduled maintenance' -ForegroundColor Cyan
        Write-Host '    X  Diagnostic file  ' -NoNewline -ForegroundColor Cyan; Write-Host '(copy it to the Desktop so you can send it)' -ForegroundColor DarkGray
        Write-Host '    R  ROLL BACK changes' -ForegroundColor Yellow
        Write-Host '    0  Exit' -ForegroundColor DarkGray
        Write-Host '   ------------------------------------------------------------------' -ForegroundColor DarkCyan
        Write-Host ''

        $c = (Read-Host '   Choice').Trim()

        switch -Regex ($c) {
            '^1$' { return @{ Mode = 'Safe';       Modules = $null } }
            '^2$' { return @{ Mode = 'Balanced';   Modules = $null } }
            '^3$' { return @{ Mode = 'Aggressive'; Modules = $null } }
            '^4$' {
                $Global:WO.DryRun = $true
                Write-Host ''
                Write-Host '   Simulation mode enabled. Which profile should be simulated?' -ForegroundColor Magenta
                Write-Host '   [1] Safe  [2] Balanced  [3] Aggressive' -ForegroundColor DarkGray
                $p = (Read-Host '   Profile').Trim()
                $pm = switch ($p) { '1' { 'Safe' } '3' { 'Aggressive' } default { 'Balanced' } }
                return @{ Mode = $pm; Modules = $null }
            }
            '^5$' {
                $selectedModules = Select-WOModules
                if ($selectedModules) {
                    Write-Host ''
                    Write-Host '   Profile: [1] Safe  [2] Balanced  [3] Aggressive' -ForegroundColor DarkGray
                    $p = (Read-Host '   Profile').Trim()
                    $pm = switch ($p) { '1' { 'Safe' } '3' { 'Aggressive' } default { 'Balanced' } }
                    return @{ Mode = $pm; Modules = $selectedModules }
                }
            }
            '^6$' { return @{ Mode = 'Balanced'; Modules = @('Preflight', 'Safety', 'Cleanup', 'Space', 'Disk') } }
            '^7$' { return @{ Mode = 'Balanced'; Modules = @('Preflight', 'Safety', 'Privacy') } }
            '^8$' { return @{ Mode = 'Balanced'; Modules = @('Preflight', 'Health') } }
            '^[Aa]$' { return @{ Mode = 'Balanced'; Modules = @('Preflight', 'Safety', 'Security') } }
            '^[Ii]$' { return @{ Mode = 'Safe';     Modules = @('Inventory') } }
            '^[Pp]$' { return @{ Mode = 'Safe';     Modules = @('Preflight', 'Boot', 'Stability', 'Space') } }
            '^[Dd]$' { return @{ Mode = 'Balanced'; Modules = @('Safety', 'Dns') } }
            '^[Bb]$' {
                Clear-Host
                Write-WOBanner
                Invoke-WODnsBenchmark | Out-Null
                Write-Host ''
                Write-Host '   To change DNS, use option D from the main menu.' -ForegroundColor DarkGray
                Write-Host ''
                Read-Host '   Press Enter to continue'
            }
            '^[Ss]$' {
                Show-WOStatus
                Read-Host '   Press Enter to continue'
            }
            '^9$' {
                Show-WOScheduleMenu
                Read-Host '   Press Enter to continue'
            }
            '^[Xx]$' {
                $null = Export-WODiagnostic
                Write-Host ''
                Read-Host '   Press Enter to continue'
            }
            '^[Rr]$' {
                Show-WORollbackMenu
                Read-Host '   Press Enter to continue'
            }
            '^0$' { return $null }
            default {
                Write-Host '   Invalid choice.' -ForegroundColor Red
                Start-Sleep -Milliseconds 900
            }
        }
    }
}

function Select-WOModules {
    Clear-Host
    Write-Host ''
    Write-Host '   Choose the modules to run:' -ForegroundColor White
    Write-Host ''

    $keys = @($Script:ModuleRegistry.Keys)
    for ($i = 0; $i -lt $keys.Count; $i++) {
        $entry = $Script:ModuleRegistry[$keys[$i]]
        $tag = if ($entry.ReadOnly) { ' [read-only]' } else { '' }
        Write-Host ("    {0,2}  {1,-13} {2}{3}" -f ($i + 1), $keys[$i], $entry.Desc, $tag) -ForegroundColor Gray
    }
    Write-Host ''
    Write-Host '   Example: 1,2,3   (leave blank and press Enter to cancel)' -ForegroundColor DarkGray
    $sel = (Read-Host '   Choice').Trim()
    if (-not $sel) { return $null }

    $picked = @()
    foreach ($n in ($sel -split '[,\s]+')) {
        if ($n -match '^\d+$' -and [int]$n -ge 1 -and [int]$n -le $keys.Count) {
            $picked += $keys[[int]$n - 1]
        }
    }
    if ($picked.Count -eq 0) { return $null }

    # Safety always runs first when anything is going to change
    $writesAnything = @($picked | Where-Object { -not $Script:ModuleRegistry[$_].ReadOnly }).Count -gt 0
    if ($writesAnything -and $picked -notcontains 'Safety') { $picked = @('Safety') + $picked }
    return $picked
}

function Show-WOScheduleMenu {
    Write-Host ''
    $existing = Get-ScheduledTask -TaskName $Script:TaskName -ErrorAction SilentlyContinue
    if ($existing) {
        $info = Get-ScheduledTaskInfo -TaskName $Script:TaskName -ErrorAction SilentlyContinue
        Write-Host '   Scheduled maintenance is INSTALLED.' -ForegroundColor Green
        if ($info) {
            Write-Host ("   Last run: {0}" -f $info.LastRunTime) -ForegroundColor DarkGray
            Write-Host ("   Next run: {0}" -f $info.NextRunTime) -ForegroundColor DarkGray
        }
    } else {
        Write-Host '   Scheduled maintenance is not installed.' -ForegroundColor DarkGray
    }
    Write-Host ''
    Write-Host '    1  Daily   (every night at 03:00)' -ForegroundColor Gray
    Write-Host '    2  Weekly  (Sunday at 03:00) - recommended' -ForegroundColor Gray
    Write-Host '    3  Monthly (every fourth Sunday at 03:00)' -ForegroundColor Gray
    Write-Host '    4  REMOVE the task' -ForegroundColor Yellow
    Write-Host '    0  Back' -ForegroundColor DarkGray
    Write-Host ''
    $c = (Read-Host '   Choice').Trim()
    switch ($c) {
        '1' { Install-WOSchedule -Frequency 'Daily' }
        '2' { Install-WOSchedule -Frequency 'Weekly' }
        '3' { Install-WOSchedule -Frequency 'Monthly' }
        '4' { Uninstall-WOSchedule }
        default { }
    }
}

function Show-WORollbackMenu {
    Write-Host ''
    Write-Host '   What would you like to roll back?' -ForegroundColor White
    Write-Host ''
    Write-Host '    1  Everything from a previous run' -ForegroundColor Gray
    Write-Host '    2  Registry changes only' -ForegroundColor Gray
    Write-Host '    3  Service changes only' -ForegroundColor Gray
    Write-Host '    4  Scheduled task changes only' -ForegroundColor Gray
    Write-Host '    5  DNS settings only' -ForegroundColor Gray
    Write-Host '    6  Just LIST the changes, do not undo anything' -ForegroundColor Cyan
    Write-Host '    0  Back' -ForegroundColor DarkGray
    Write-Host ''
    $c = (Read-Host '   Choice').Trim()
    switch ($c) {
        '1' { Invoke-WORollback }
        '2' { Invoke-WORollback -OnlyKind @('registry') }
        '3' { Invoke-WORollback -OnlyKind @('service') }
        '4' { Invoke-WORollback -OnlyKind @('task') }
        '5' { Invoke-WORollback -OnlyKind @('dns') }
        '6' { Invoke-WORollback -ListOnly }
        default { }
    }
}

# ===========================================================================
#  MAIN FLOW
# ===========================================================================

Write-WOLog ("DSOpt v{0} starting" -f $Global:WO.Version) -Level INFO
$argSummary = (($PSBoundParameters.GetEnumerator() | ForEach-Object { "-$($_.Key) $($_.Value)" }) -join ' ')
Write-WOLog ("Parameters: {0}" -f $argSummary) -Level DEBUG

Initialize-WOJournal

# --- Persistent configuration -------------------------------------------------
$Global:WO.Config = Get-WOConfig
if (-not $PSBoundParameters.ContainsKey('Mode') -and $Global:WO.Config.mode) {
    $Global:WO.Mode = $Global:WO.Config.mode
}

# --- Policy profile ----------------------------------------------------------
if ($PolicyProfile) { $null = Import-WOPolicyProfile -Name $PolicyProfile }

# --- Housekeeping-only modes --------------------------------------------------
# Each of these produces an artefact or changes something, so each one gets a
# log file. The purely read-only viewers below (-ListDnsProviders, -Status and
# the menu itself) never call Confirm-WOLogSession and leave nothing behind.
# -LogX: hand the diagnostic file over and get out. No lock, no elevation, no
# side effects - it must work on a machine that is already misbehaving.
if ($LogX) {
    Write-WOBanner
    $exported = Export-WODiagnostic -Redact:$Redact
    if (-not $Silent) { Read-Host '  Press Enter to close' }
    exit $(if ($exported) { 0 } else { 1 })
}

if ($UpdateManifest) { Confirm-WOLogSession; Write-WOBanner; $null = Update-WOManifest; exit 0 }
if ($CheckUpdate)    { Confirm-WOLogSession; Write-WOBanner; $null = Test-WOUpdate; exit 0 }
if ($SupportBundle)  { Confirm-WOLogSession; Write-WOBanner; $null = New-WOSupportBundle -Redact:$Redact; exit 0 }

if ($UninstallSchedule) { Write-WOBanner; Uninstall-WOSchedule; exit 0 }
if ($InstallSchedule)   { Write-WOBanner; Install-WOSchedule -Frequency $InstallSchedule; exit 0 }

if ($ListDnsProviders) { Write-WOBanner; Show-WODnsProviderList; exit 0 }

if ($BenchmarkDns) {
    Confirm-WOLogSession
    Write-WOBanner
    Invoke-WODnsBenchmark | Out-Null
    if (-not $Silent) { Read-Host '  Press Enter to close' }
    exit 0
}

if ($Status) {
    $Global:WO.SystemInfo = Get-WOSystemInfo
    $Global:WO.Platform   = Get-WOPlatform
    Show-WOStatus
    if (-not $Silent) { Read-Host '  Press Enter to close' }
    exit 0
}

if ($Rollback -or $ListChanges) {
    Write-WOBanner
    # A rollback is the highest-stakes thing this tool does, so a failure here
    # has to leave the same evidence a failed maintenance run would.
    try {
        Invoke-WORollback -FromPath $RollbackFrom -OnlyKind $OnlyKind -OnlyModule $OnlyModule -ListOnly:$ListChanges
    } catch {
        Write-WOLog ("FATAL: the rollback stopped unexpectedly - {0}" -f $_.Exception.Message) -Level ERR
        try { Add-WODiagnosticIncident -ErrorRecord $_ -Context 'unhandled error during rollback' -Kind 'Fatal' } catch { }
        $null = $Global:WO.Errors.Add("FATAL: $($_.Exception.Message)")
    }
    if (-not $ListChanges) { try { $null = Write-WODiagnosticEntry } catch { } }
    if (-not $Silent) { Read-Host '  Press Enter to close' }
    exit $(if (@($Global:WO.Errors).Count) { 1 } else { 0 })
}

# --- Remote mode -------------------------------------------------------------
if ($ComputerName) {
    Invoke-WORemote -Computers $ComputerName -Cred $Credential
    if (-not $Silent) { Read-Host '  Press Enter to close' }
    exit 0
}

# --- Only one instance may change the machine at a time ----------------------
if (-not (Enter-WOLock -WaitSeconds 0)) {
    Write-WOBanner
    Write-Host '  Another DSOpt run is already in progress on this machine.' -ForegroundColor Yellow
    Write-Host '  A scheduled maintenance task may be running. Try again in a few minutes.' -ForegroundColor Yellow
    Write-Host ''
    # Worth a log file of its own: this is the explanation for a scheduled run
    # that appears to have done nothing at all.
    Confirm-WOLogSession
    Write-WOLog 'Aborted: another instance holds the run lock.' -Level WARN
    if (-not $Silent) { Read-Host '  Press Enter to close' }
    exit 2
}

# --- Integrity check ---------------------------------------------------------
$null = Test-WOManifest

# --- System information ------------------------------------------------------
# The platform identity is set here rather than only in preflight: a run that
# skips preflight (-Only Privacy, -Only Apps) still has to know whether this
# edition ships Copilot before it claims to have turned it off. Get-WOPlatform
# caches, so preflight's own call a moment later costs nothing.
$Global:WO.SystemInfo    = Get-WOSystemInfo
$Global:WO.Platform      = Get-WOPlatform
$Global:WO.VolumesBefore = Get-WOVolumeSnapshot
# Sampled here and again in the summary so that a negative net space change can
# be attributed to the restore point rather than left looking like a failure.
$Global:WO.ShadowBefore  = Get-WOShadowUsedBytes

# --- Menu, or run directly ---------------------------------------------------
$modulesToRun = $null

$explicit = $PSBoundParameters.ContainsKey('Mode') -or $Only -or $Skip -or $Silent -or $DryRun -or $Dns -or $PolicyProfile
if (-not $explicit -and -not $Silent) {
    $choice = Show-WOMenu
    if (-not $choice) {
        Exit-WOLock
        Write-Host ''
        Write-Host '   Exited.' -ForegroundColor DarkGray
        exit 0
    }
    $Global:WO.Mode = $choice.Mode
    $modulesToRun   = $choice.Modules
} else {
    Write-WOBanner
}

# --- Which modules to run ----------------------------------------------------
if (-not $modulesToRun) {
    if ($Only) {
        $modulesToRun = @($Script:ModuleRegistry.Keys | Where-Object { $Only -contains $_ })
        $writesAnything = @($modulesToRun | Where-Object { -not $Script:ModuleRegistry[$_].ReadOnly }).Count -gt 0
        if ($writesAnything -and $modulesToRun -notcontains 'Safety') {
            $modulesToRun = @('Safety') + $modulesToRun
        }
    } else {
        $modulesToRun = @($Script:ModuleRegistry.Keys)
    }
}
if ($Skip) {
    $modulesToRun = @($modulesToRun | Where-Object { $Skip -notcontains $_ })
}

# Preflight always runs first when it is in the list; Postflight always last.
$modulesToRun = @($modulesToRun | Sort-Object {
    switch ($_) { 'Preflight' { 0 } 'Safety' { 1 } 'Postflight' { 99 } default { 50 } }
}, { [array]::IndexOf(@($Script:ModuleRegistry.Keys), $_) })

# --- Run summary -------------------------------------------------------------
$si = $Global:WO.SystemInfo
Write-WOSection 'STARTING' ("Profile: {0}{1}" -f $Global:WO.Mode, $(if ($Global:WO.DryRun) { '  |  SIMULATION MODE - nothing will be changed' } else { '' }))

# Get-WOPlatform's name, not Win32_OperatingSystem.Caption: Caption is
# localised, carries marketing words and does not reliably contain 'LTSC'.
$pf = $Global:WO.Platform
Write-WOLog ("System     : {0} {1} (build {2}, {3})" -f $pf.Name, $pf.DisplayVersion, $si.Build, $si.Architecture) -Level INFO
Write-WOLog ("Computer   : {0} {1}{2}" -f $si.Manufacturer, $si.Model, $(if ($si.IsLaptop) { ' [portable]' } elseif ($si.IsVirtual) { ' [virtual]' } else { ' [desktop]' })) -Level INFO
Write-WOLog ("Processor  : {0} ({1}C/{2}T)" -f $si.CPU, $si.Cores, $si.Threads) -Level INFO
Write-WOLog ("Memory     : {0} total, {1} free" -f (Format-WOBytes $si.RAMBytes), (Format-WOBytes $si.FreeRAMBytes)) -Level INFO
if ($si.Uptime) { Write-WOLog ("Uptime     : {0} days {1} hours" -f $si.Uptime.Days, $si.Uptime.Hours) -Level INFO }
Write-WOLog ("Modules    : {0}" -f ($modulesToRun -join ', ')) -Level INFO

if ($Global:WO.DryRun) {
    Write-WOLog 'SIMULATION: no file will be deleted and no setting will be changed.' -Level SIM
}

# One last warning for the aggressive profile
if ($Global:WO.Mode -eq 'Aggressive' -and -not $Global:WO.Silent -and -not $Global:WO.DryRun) {
    Write-Host ''
    Write-Host '   WARNING: the Aggressive profile turns off some Windows features and' -ForegroundColor Yellow
    Write-Host '   performs clean-ups that are hard to undo (Windows.old, ResetBase).' -ForegroundColor Yellow
    Write-Host '   You will be asked again before each critical step.' -ForegroundColor Yellow
    Write-Host ''
    if (-not (Confirm-WOAction 'Continue?' -DefaultYes)) {
        Exit-WOLock
        Write-Host '   Cancelled.' -ForegroundColor DarkGray
        exit 0
    }
}

# --- Run the modules ---------------------------------------------------------
# From here on the run is committed, so the log file is created and everything
# buffered above it (start-up banner, system summary, module list) is flushed.
Confirm-WOLogSession

try {
    foreach ($name in $modulesToRun) {
        if (-not $Script:ModuleRegistry.Contains($name)) { continue }
        $fn = $Script:ModuleRegistry[$name].Fn

        if (-not (Get-Command $fn -ErrorAction SilentlyContinue)) {
            Write-WOLog ("Module function not found: {0}" -f $fn) -Level ERR
            continue
        }

        try {
            & $fn
        } catch {
            Write-WOLog ("MODULE ERROR [{0}]: {1}" -f $name, $_.Exception.Message) -Level ERR
            $null = $Global:WO.Errors.Add("Module $name : $($_.Exception.Message)")
            Add-WOResult -Name "Module: $name" -Category $name -Status 'Failed' -Detail $_.Exception.Message
        }
        Save-WOJournal
    }

    # --- Reports --------------------------------------------------------------
    Save-WOJournal
    $null = New-WOHtmlReport
    Write-WOSummary

    # --- Notifications --------------------------------------------------------
    try { Invoke-WONotify } catch { Write-WOLog ("Notification failed: {0}" -f $_.Exception.Message) -Level DEBUG }

    # --- Retention ------------------------------------------------------------
    # Deliberately here rather than inside the Safety module. A read-only run
    # (-Only Inventory,Stability) never loads Safety, yet it still writes a log,
    # a report, a CSV and an inventory snapshot - so it still has to tidy up
    # after itself, or those folders grow without bound exactly on the machines
    # that are audited most often.
    #
    # It runs AFTER the reports so that this run's own files are the newest and
    # can never be the ones pruned. The 'Retention' policy key still turns it
    # off, which is what Profiles\audit-only.json relies on.
    try {
        if ((Get-WOStepPolicy -Key 'Retention') -eq 'off') {
            Write-WOLog 'Retention  ->  disabled by policy profile' -Level SKIP
        } else {
            Invoke-WORetention -Config $Global:WO.Config
        }
    } catch {
        Write-WOLog ("Retention failed: {0}" -f $_.Exception.Message) -Level WARN
    }

    # --- Run history ----------------------------------------------------------
    if (-not $Global:WO.DryRun) {
        try {
            $cfg = $Global:WO.Config
            $sysVol = $Global:WO.VolumesAfter | Where-Object { $_.Letter -eq $env:SystemDrive.TrimEnd(':') } | Select-Object -First 1

            $cfg.mode = $Global:WO.Mode
            $cfg.lastRun.utc       = (Get-Date).ToUniversalTime().ToString('o')
            $cfg.lastRun.mode      = $Global:WO.Mode
            $cfg.lastRun.gainBytes = [long]$Global:WO.TotalGain
            $cfg.lastRun.actions   = $Global:WO.Results.Count
            $cfg.lastRun.errors    = $Global:WO.Errors.Count
            $cfg.lastRun.findings  = $Global:WO.Findings.Count
            $cfg.lastRun.bootMs    = [int]$Global:WO.BootTimeMs
            $cfg.lastRun.score     = [int]$Global:WO.SecurityScore

            $diskWear = @{}
            foreach ($d in @($Global:WO.DiskHealth)) {
                if ($d -and $null -ne $d.wear) { $diskWear[$d.name] = $d.wear }
            }

            $entry = [ordered]@{
                utc       = $cfg.lastRun.utc
                mode      = $Global:WO.Mode
                gainBytes = [long]$Global:WO.TotalGain
                freeBytes = if ($sysVol) { [long]$sysVol.Free } else { 0 }
                actions   = $Global:WO.Results.Count
                errors    = $Global:WO.Errors.Count
                findings  = $Global:WO.Findings.Count
                changes   = $Global:WO.Journal.Count
                bootMs    = [int]$Global:WO.BootTimeMs
                score     = [int]$Global:WO.SecurityScore
                diskWear  = $diskWear
            }
            $hist = @($cfg.history) + $entry
            if ($hist.Count -gt 36) { $hist = $hist[($hist.Count - 36)..($hist.Count - 1)] }
            $cfg.history = $hist

            Save-WOConfig -Config $cfg
        } catch {
            Write-WOLog ("The run history could not be saved: {0}" -f $_.Exception.Message) -Level DEBUG
        }
    }

    # Drop the backup folder if this run recorded nothing at all
    try {
        if ((Test-Path -LiteralPath $Global:WO.BackupDir) -and
            (Get-ChildItem -LiteralPath $Global:WO.BackupDir -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            Remove-Item -LiteralPath $Global:WO.BackupDir -Force -ErrorAction SilentlyContinue
        }
    } catch { }

} catch {
    # Anything that got past every per-step and per-module handler. The run is
    # over, but the whole point of the diagnostic file is that this case is the
    # one that must still produce a readable explanation.
    Write-WOLog ("FATAL: the run stopped unexpectedly - {0}" -f $_.Exception.Message) -Level ERR
    try { Add-WODiagnosticIncident -ErrorRecord $_ -Context 'unhandled error in the main run' -Kind 'Fatal' } catch { }
    $null = $Global:WO.Errors.Add("FATAL: $($_.Exception.Message)")
    try { Save-WOJournal } catch { }
} finally {
    # In finally, so a crash is recorded just as reliably as a clean finish.
    try { $null = Write-WODiagnosticEntry } catch { }
    Exit-WOLock
}

# --- Open the report ---------------------------------------------------------
if ($Global:WO.HtmlReport -and ($OpenReport -or (-not $Global:WO.Silent -and (Confirm-WOAction 'Open the HTML report now?' -DefaultYes)))) {
    try { Start-Process $Global:WO.HtmlReport } catch { }
}

# --- Offer a restart ---------------------------------------------------------
if ($Global:WO.RebootRequired -and -not $Global:WO.Silent) {
    if (Confirm-WOAction 'Restart the computer now?') {
        Write-Host '   Restarting in 60 seconds. To cancel: shutdown /a' -ForegroundColor Yellow
        Invoke-WONative -FilePath 'shutdown.exe' -Arguments @('/r', '/t', '60', '/c', '"DSOpt post-maintenance restart"') | Out-Null
    }
}

if (-not $Global:WO.Silent -and -not $Global:WO.Quiet) {
    Write-Host ''
    Read-Host '   Press Enter to close'
}

exit $(if ($Global:WO.Errors.Count -gt 0) { 1 } else { 0 })
