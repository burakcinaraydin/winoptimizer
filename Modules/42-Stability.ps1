# ============================================================================
#  42-Stability.ps1  -  Stability diagnostics from the Windows event logs
#
#  SCOPE NOTE
#  ----------
#  This module reads the Windows event logs only. It does NOT open, copy,
#  parse or delete crash dumps, minidumps, LiveKernelReports or Windows Error
#  Reporting records - those are out of scope for this tool entirely. What is
#  reported here is the same information the Event Viewer shows: hardware
#  error events, unexpected shutdown counts, disk and file system errors,
#  service failures and the reliability index Windows maintains itself.
# ============================================================================

$Script:WOStabilityDays = 14

function Invoke-WOStability {
    Write-WOSection 'STABILITY' 'What the event logs say about this machine (read-only)'

    Invoke-WOAction -Name 'Hardware error events (WHEA)' -Key 'StabilityWhea' -Category 'Stability' -Script {
        Get-WOHardwareErrors
    }

    Invoke-WOAction -Name 'Unexpected shutdowns' -Key 'StabilityShutdowns' -Category 'Stability' -Script {
        Get-WOUnexpectedShutdowns
    }

    Invoke-WOAction -Name 'Disk and file system errors' -Key 'StabilityDiskErrors' -Category 'Stability' -Script {
        Get-WODiskErrorEvents
    }

    Invoke-WOAction -Name 'Services that failed to start' -Key 'StabilityServiceFailures' -Category 'Stability' -Script {
        Get-WOServiceFailures
    }

    Invoke-WOAction -Name 'Most frequent error sources' -Key 'StabilityTopSources' -Category 'Stability' -Script {
        Get-WORecentErrors
    }

    Invoke-WOAction -Name 'Windows reliability index' -Key 'StabilityReliability' -Category 'Stability' -Script {
        Get-WOReliabilityIndex
    }
}

# ---------------------------------------------------------------------------

function Get-WOEventsSafe {
    param([hashtable]$Filter, [int]$MaxEvents = 500)
    try {
        return @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $MaxEvents -ErrorAction Stop)
    } catch {
        return @()
    }
}

function Get-WOHardwareErrors {
    <#
        WHEA-Logger records corrected and uncorrected machine check errors.
        Corrected errors are silent - the machine keeps working - but a steady
        stream of them is the earliest warning of failing RAM, a failing CPU
        or a marginal PCIe link.
    #>
    $since = (Get-Date).AddDays(-$Script:WOStabilityDays)
    $events = Get-WOEventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = $since }

    if ($events.Count -eq 0) {
        Write-WOLog ("No hardware error events in the last {0} days." -f $Script:WOStabilityDays) -Level OK -Indent 1
        return
    }

    $corrected   = @($events | Where-Object { $_.Id -in @(17, 47) })
    $uncorrected = @($events | Where-Object { $_.Id -in @(18, 19, 20, 46) })

    Write-WOLog ("{0} hardware error event(s): {1} corrected, {2} uncorrected." -f $events.Count, $corrected.Count, $uncorrected.Count) -Level WARN -Indent 1

    $byId = $events | Group-Object Id | Sort-Object Count -Descending
    foreach ($g in $byId) {
        Write-WOLog ("event {0}: {1} time(s)" -f $g.Name, $g.Count) -Level INFO -Indent 2
    }

    if ($uncorrected.Count -gt 0) {
        Add-WOFinding -Title "$($uncorrected.Count) uncorrected hardware error(s) recorded" -Severity 'Critical' -Category 'Stability' `
                      -Detail "WHEA logged uncorrectable machine check errors in the last $Script:WOStabilityDays days." `
                      -Remedy 'Test the RAM (Windows Memory Diagnostic or memtest86), check CPU/PCIe seating and temperatures, and reset any overclock.'
        Add-WOTip "The system logged $($uncorrected.Count) uncorrected hardware errors. That is a hardware fault, not a software one - no amount of tuning will fix it."
    } elseif ($corrected.Count -ge 20) {
        Add-WOFinding -Title "$($corrected.Count) corrected hardware errors in $Script:WOStabilityDays days" -Severity 'Medium' -Category 'Stability' `
                      -Detail 'Corrected errors are recovered automatically, but a high rate predicts a future failure.' `
                      -Remedy 'Run a memory test and check temperatures; if the machine is overclocked, return it to stock.'
    }
}

function Get-WOUnexpectedShutdowns {
    <#
        Event 41 (Kernel-Power) and 6008 (EventLog) mean the machine went down
        without shutting down cleanly.

        THE TWO EVENTS ARE THE SAME INCIDENT. Windows writes both at the next
        boot, seconds apart: 41 from the kernel, 6008 from the event log
        service. Counting the raw events therefore reports exactly twice as
        many unexpected shutdowns as actually happened, which is alarming and
        wrong. They are clustered back into incidents here.

        Event 41 also carries WHY the machine went down, which turns "something
        bad happened" into an actionable answer. This module still never opens
        a dump file.
    #>
    $since = (Get-Date).AddDays(-$Script:WOStabilityDays)
    $events = @()
    $events += Get-WOEventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since }
    $events += Get-WOEventsSafe -Filter @{ LogName = 'System'; ProviderName = 'EventLog'; Id = 6008; StartTime = $since }

    if ($events.Count -eq 0) {
        Write-WOLog ("No unexpected shutdowns in the last {0} days." -f $Script:WOStabilityDays) -Level OK -Indent 1
        return
    }

    # Cluster: everything logged within ten minutes belongs to the same boot,
    # and therefore to the same unexpected shutdown.
    $incidents = @()
    $current   = $null
    foreach ($e in ($events | Sort-Object TimeCreated)) {
        if ($current -and ($e.TimeCreated - $current.Last).TotalMinutes -le 10) {
            $current.Last = $e.TimeCreated
            $current.Ids += $e.Id
            if ($e.Id -eq 41) { $current.Kernel = $e }
            continue
        }
        if ($current) { $incidents += $current }
        $current = [pscustomobject]@{
            Time   = $e.TimeCreated
            Last   = $e.TimeCreated
            Ids    = @($e.Id)
            Kernel = $(if ($e.Id -eq 41) { $e } else { $null })
            Cause  = ''
        }
    }
    if ($current) { $incidents += $current }

    # Event 41's payload says what actually happened.
    foreach ($i in $incidents) {
        $i.Cause = 'power was lost, or the machine was reset'
        if (-not $i.Kernel) { $i.Cause = 'cause not recorded'; continue }
        try {
            $xml = [xml]$i.Kernel.ToXml()
            $d = @{}
            foreach ($n in $xml.Event.EventData.Data) { $d[$n.Name] = $n.'#text' }

            if ($d['BugcheckCode'] -and [int64]$d['BugcheckCode'] -ne 0) {
                $i.Cause = 'stop error (bugcheck 0x{0:X})' -f [int64]$d['BugcheckCode']
            } elseif ($d['PowerButtonTimestamp'] -and [int64]$d['PowerButtonTimestamp'] -ne 0) {
                $i.Cause = 'the power button was held down'
            } elseif ($d['SleepInProgress'] -and [int64]$d['SleepInProgress'] -ne 0) {
                $i.Cause = 'the machine went down during a sleep transition'
            }
        } catch { }
    }

    $count = $incidents.Count
    Write-WOLog ("{0} unexpected shutdown(s) in the last {1} days ({2} event(s) recorded for them):" -f `
            $count, $Script:WOStabilityDays, $events.Count) -Level WARN -Indent 1
    foreach ($i in ($incidents | Sort-Object Time -Descending | Select-Object -First 6)) {
        Write-WOLog ("{0}  detected at boot  -  {1}" -f $i.Time.ToString('dd/MM/yyyy HH:mm'), $i.Cause) -Level INFO -Indent 2
    }

    # A machine that keeps dropping out of sleep needs different advice from one
    # that is losing mains power, so say which pattern this actually is.
    $sleepRelated = @($incidents | Where-Object { $_.Cause -like '*sleep transition*' })
    $bugchecks    = @($incidents | Where-Object { $_.Cause -like 'stop error*' })

    $remedy = 'Check the power supply and mains connection, run a memory test, and make sure the machine is not overheating.'
    if ($bugchecks.Count -gt 0) {
        $remedy = 'These were stop errors. Update the chipset, storage and graphics drivers first, then test the memory.'
    } elseif ($sleepRelated.Count -ge [Math]::Max(1, [int]($count / 2))) {
        $remedy = 'These happened around sleep, not while the machine was in use. On a laptop that usually means modern standby draining the battery flat with the lid shut, or a driver failing to resume. Check Boot and sleep in the report, and consider setting the lid action to Hibernate.'
    }

    $severity = if ($count -ge 5) { 'High' } elseif ($count -ge 2) { 'Medium' } else { 'Low' }
    Add-WOFinding -Title "$count unexpected shutdown(s) in $Script:WOStabilityDays days" -Severity $severity -Category 'Stability' `
                  -Detail (("The system stopped without shutting down cleanly. Causes recorded: " +
                            (($incidents | Group-Object Cause | ForEach-Object { "$($_.Count) x $($_.Name)" }) -join '; '))) `
                  -Remedy $remedy
}

function Get-WODiskErrorEvents {
    $since = (Get-Date).AddDays(-$Script:WOStabilityDays)
    # Provider matching is case-insensitive, so listing both 'disk' and 'Disk'
    # returned every disk error twice and doubled the reported count.
    $providers = @('disk', 'Ntfs', 'Microsoft-Windows-Ntfs', 'storahci', 'stornvme', 'volmgr', 'iaStorA', 'iaStorAC')

    $events = @()
    foreach ($p in $providers) {
        $events += Get-WOEventsSafe -Filter @{ LogName = 'System'; ProviderName = $p; Level = 1, 2, 3; StartTime = $since } -MaxEvents 200
    }
    # Belt and braces: a single event can still be returned by two overlapping
    # provider names, and RecordId is unique per log entry.
    $events = @($events | Sort-Object RecordId -Unique)

    if ($events.Count -eq 0) {
        Write-WOLog ("No disk or file system errors in the last {0} days." -f $Script:WOStabilityDays) -Level OK -Indent 1
        return
    }

    # The IDs that actually indicate hardware trouble
    $serious = @($events | Where-Object { $_.Id -in @(7, 9, 11, 15, 51, 52, 55, 129, 153) })

    Write-WOLog ("{0} disk/file system event(s), {1} of them serious." -f $events.Count, $serious.Count) -Level WARN -Indent 1
    $byId = $events | Group-Object Id | Sort-Object Count -Descending | Select-Object -First 6
    foreach ($g in $byId) {
        Write-WOLog ("event {0} from {1}: {2} time(s)" -f $g.Name, $g.Group[0].ProviderName, $g.Count) -Level INFO -Indent 2
    }

    if ($serious.Count -gt 0) {
        Add-WOFinding -Title "$($serious.Count) serious disk error event(s)" -Severity 'High' -Category 'Stability' `
                      -Detail 'Events 7/9/11/51/129/153 usually mean a bad cable, a failing drive or a controller problem.' `
                      -Remedy 'Back up now. Reseat the SATA/power cables, then check SMART data and consider replacing the drive.'
        Add-WOTip "The event log contains $($serious.Count) serious disk errors. Take a backup before doing anything else."
    }
}

function Get-WOServiceFailures {
    $since = (Get-Date).AddDays(-$Script:WOStabilityDays)
    $events = Get-WOEventsSafe -Filter @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Level = 2; StartTime = $since } -MaxEvents 300

    if ($events.Count -eq 0) {
        Write-WOLog 'No service start failures recorded.' -Level OK -Indent 1
        return
    }

    $byService = @{}
    foreach ($e in $events) {
        $name = ''
        try { $name = [string]$e.Properties[0].Value } catch { }
        if (-not $name) { continue }
        if (-not $byService.ContainsKey($name)) { $byService[$name] = 0 }
        $byService[$name]++
    }

    if ($byService.Count -eq 0) {
        Write-WOLog ("{0} service error event(s), none attributable to a named service." -f $events.Count) -Level INFO -Indent 1
        return
    }

    Write-WOLog ("{0} service(s) failed to start:" -f $byService.Count) -Level WARN -Indent 1
    foreach ($k in ($byService.Keys | Sort-Object { $byService[$_] } -Descending | Select-Object -First 8)) {
        Write-WOLog ("{0,-45} {1} time(s)" -f $k, $byService[$k]) -Level INFO -Indent 2
    }

    # A service failing repeatedly is worth a finding; once is noise.
    $repeat = @($byService.Keys | Where-Object { $byService[$_] -ge 5 })
    if ($repeat.Count) {
        Add-WOFinding -Title "$($repeat.Count) service(s) failing to start repeatedly" -Severity 'Medium' -Category 'Stability' `
                      -Detail ($repeat -join ', ') `
                      -Remedy 'Check each one in services.msc; a service set to Automatic whose program is gone will fail at every boot.'
    }
}

function Get-WORecentErrors {
    $since = (Get-Date).AddDays(-7)
    $events = Get-WOEventsSafe -Filter @{ LogName = 'System'; Level = 1, 2; StartTime = $since } -MaxEvents 400

    if ($events.Count -eq 0) {
        Write-WOLog 'No critical or error events in the System log over the last 7 days.' -Level OK -Indent 1
        return
    }

    $top = $events | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 8
    Write-WOLog ("{0} error/critical event(s) in the last 7 days:" -f $events.Count) -Level INFO -Indent 1
    foreach ($g in $top) {
        Write-WOLog ("{0,4} x  {1}" -f $g.Count, $g.Name) -Level INFO -Indent 2
    }
    $Global:WO.RecentErrors = $top | Select-Object Count, Name
}

function Get-WOReliabilityIndex {
    <#
        Windows keeps its own 1-10 stability score. It is a useful single
        number to trend across maintenance runs.
    #>
    try {
        $metrics = @(Get-CimInstance Win32_ReliabilityStabilityMetrics -ErrorAction Stop |
                     Sort-Object TimeGenerated -Descending | Select-Object -First 14)
    } catch {
        Write-WOLog 'Reliability metrics are not available on this system.' -Level DEBUG -Indent 1
        return
    }

    if ($metrics.Count -eq 0) {
        Write-WOLog 'No reliability metrics recorded yet.' -Level DEBUG -Indent 1
        return
    }

    $latest = [Math]::Round([double]$metrics[0].SystemStabilityIndex, 2)
    $avg    = [Math]::Round((($metrics | Measure-Object SystemStabilityIndex -Average).Average), 2)

    $level = if ($latest -ge 8) { 'OK' } elseif ($latest -ge 5) { 'INFO' } else { 'WARN' }
    Write-WOLog ("Reliability index: {0}/10 today, {1}/10 average over the last {2} days." -f $latest, $avg, $metrics.Count) -Level $level -Indent 1

    $Global:WO.ReliabilityIndex = $latest
    $Global:WO.ReliabilityTrend = @($metrics | ForEach-Object {
        [pscustomobject]@{ Date = $_.TimeGenerated; Index = [Math]::Round([double]$_.SystemStabilityIndex, 2) }
    })

    if ($latest -lt 5) {
        Add-WOFinding -Title "Windows rates this system's stability at $latest out of 10" -Severity 'Medium' -Category 'Stability' `
                      -Detail 'The reliability index falls after crashes, failed installs and repeated application faults.' `
                      -Remedy 'Open Reliability Monitor (perfmon /rel) to see exactly which events pulled the score down.'
    }
}
