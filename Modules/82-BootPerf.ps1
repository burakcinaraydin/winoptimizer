# ============================================================================
#  82-BootPerf.ps1  -  Boot and sleep performance
#
#  This module gives the tool the one thing an "optimiser" most needs and
#  usually lacks: a measurable before-and-after number that is not disk space.
#
#  Windows records precise boot timings itself, including which individual
#  service, driver or application delayed the boot and by how many
#  milliseconds. That turns "you have too many startup programs" into
#  "Dropbox cost you 4.2 seconds".
#
#  Everything here is read-only.
# ============================================================================

function Invoke-WOBootPerf {
    Write-WOSection 'BOOT AND SLEEP' 'How long startup really takes, and what is slowing it down'

    Invoke-WOAction -Name 'Boot time history' -Key 'BootTiming' -Category 'Boot' -Script {
        Get-WOBootTiming
    }

    Invoke-WOAction -Name 'What delayed the last boot' -Key 'BootDegradation' -Category 'Boot' -Script {
        Get-WOBootDegradation
    }

    Invoke-WOAction -Name 'What is preventing sleep' -Key 'SleepRequests' -Category 'Boot' -Script {
        Get-WOSleepBlockers
    }

    Invoke-WOAction -Name 'What last woke the computer' -Key 'SleepWake' -Category 'Boot' -Script {
        Get-WOWakeSources
    }

    Invoke-WOAction -Name 'Modern standby (sleep study) report' -Key 'SleepStudy' -Category 'Boot' -MinProfile 'Balanced' -Script {
        New-WOSleepStudyReport
    }
}

# ---------------------------------------------------------------------------

function Get-WOBootTiming {
    <#
        Event 100 in Microsoft-Windows-Diagnostics-Performance/Operational
        carries BootTime, MainPathBootTime and BootPostBootTime in
        milliseconds. This is Windows' own measurement, not an estimate.
    #>
    $events = @()
    try {
        $events = @(Get-WinEvent -FilterHashtable @{
                LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100
            } -MaxEvents 15 -ErrorAction Stop)
    } catch {
        Write-WOLog 'Boot performance logging is not available on this system.' -Level INFO -Indent 1
        Write-WOLog 'It is disabled on some editions and in most virtual machines.' -Level DEBUG -Indent 1
        return
    }

    if ($events.Count -eq 0) {
        Write-WOLog 'No boot timing events recorded yet.' -Level INFO -Indent 1
        return
    }

    $rows = @()
    foreach ($e in $events) {
        try {
            $xml = [xml]$e.ToXml()
            $data = @{}
            foreach ($d in $xml.Event.EventData.Data) { $data[$d.Name] = $d.'#text' }
            $rows += [pscustomobject]@{
                Time         = $e.TimeCreated
                BootMs       = [int]$data['BootTime']
                MainPathMs   = [int]$data['MainPathBootTime']
                PostBootMs   = [int]$data['BootPostBootTime']
            }
        } catch { }
    }

    if ($rows.Count -eq 0) {
        Write-WOLog 'Boot timing events could not be parsed.' -Level DEBUG -Indent 1
        return
    }

    $latest = $rows[0]
    $avg = [Math]::Round((($rows | Measure-Object BootMs -Average).Average) / 1000, 1)
    $best = [Math]::Round((($rows | Measure-Object BootMs -Minimum).Minimum) / 1000, 1)

    Write-WOLog ("Last boot: {0:N1} s total  ({1:N1} s to the desktop, {2:N1} s settling afterwards)" -f `
            ($latest.BootMs / 1000), ($latest.MainPathMs / 1000), ($latest.PostBootMs / 1000)) -Level INFO -Indent 1
    Write-WOLog ("Average over the last {0} boots: {1:N1} s   Best: {2:N1} s" -f $rows.Count, $avg, $best) -Level INFO -Indent 1

    $Global:WO.BootTimeMs = $latest.BootMs
    $Global:WO.BootHistory = $rows

    if ($latest.BootMs -gt 90000) {
        Add-WOFinding -Title ("Boot takes {0:N0} seconds" -f ($latest.BootMs / 1000)) -Severity 'Medium' -Category 'Boot' `
                      -Detail 'Anything over about 90 seconds usually points at a specific service or startup program.' `
                      -Remedy 'See the "what delayed the last boot" section below for the exact culprits.'
    }

    # Compare with the value stored from previous runs
    $cfg = $Global:WO.Config
    if ($cfg -and $cfg.lastRun -and [int]$cfg.lastRun.bootMs -gt 0) {
        $prev = [int]$cfg.lastRun.bootMs
        $delta = $latest.BootMs - $prev
        $deltaSec = [Math]::Round($delta / 1000, 1)
        if ([Math]::Abs($delta) -gt 3000) {
            $word = if ($delta -lt 0) { 'faster' } else { 'slower' }
            $lvl  = if ($delta -lt 0) { 'OK' } else { 'WARN' }
            Write-WOLog ("Boot is {0:N1} s {1} than at the last maintenance run." -f [Math]::Abs($deltaSec), $word) -Level $lvl -Indent 1
            if ($delta -gt 10000) {
                Add-WOFinding -Title ("Boot is {0:N0} seconds slower than last time" -f $deltaSec) -Severity 'Medium' -Category 'Boot' `
                              -Detail "Previously $([Math]::Round($prev/1000,1)) s, now $([Math]::Round($latest.BootMs/1000,1)) s." `
                              -Remedy 'Check the Inventory drift section - something was probably installed in between.'
            }
        }
    }
}

function Get-WOBootDegradation {
    <#
        Events 101-110 name the exact component that made the boot slower and
        by how much:
          101 = application     102 = driver          103 = service
          106 = background app  109 = device          110 = boot degradation
    #>
    $idMeaning = @{
        101 = 'application'
        102 = 'driver'
        103 = 'service'
        106 = 'background optimisation'
        108 = 'group policy'
        109 = 'device'
        110 = 'overall degradation'
    }

    $events = @()
    try {
        $events = @(Get-WinEvent -FilterHashtable @{
                LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'
                Id = 101, 102, 103, 106, 108, 109
                StartTime = (Get-Date).AddDays(-30)
            } -MaxEvents 200 -ErrorAction Stop)
    } catch {
        Write-WOLog 'No boot degradation events available.' -Level DEBUG -Indent 1
        return
    }

    if ($events.Count -eq 0) {
        Write-WOLog 'Windows did not flag anything as slowing down recent boots.' -Level OK -Indent 1
        return
    }

    $rows = @()
    foreach ($e in $events) {
        try {
            $xml = [xml]$e.ToXml()
            $data = @{}
            foreach ($d in $xml.Event.EventData.Data) { $data[$d.Name] = $d.'#text' }

            $name = $data['Name']
            if (-not $name) { $name = $data['FriendlyName'] }
            if (-not $name) { $name = $data['FileName'] }
            if (-not $name) { continue }

            $ms = 0
            foreach ($k in @('TotalTime', 'Degradation', 'LoadTime', 'StartTime')) {
                if ($data[$k]) { $ms = [int]$data[$k]; break }
            }
            if ($ms -le 0) { continue }

            $rows += [pscustomobject]@{
                Kind = $idMeaning[[int]$e.Id]
                Name = $name
                Ms   = $ms
                Time = $e.TimeCreated
            }
        } catch { }
    }

    if ($rows.Count -eq 0) {
        Write-WOLog 'Degradation events were present but could not be parsed.' -Level DEBUG -Indent 1
        return
    }

    # Average per component, worst first
    $grouped = $rows | Group-Object { "$($_.Kind)|$($_.Name)" } | ForEach-Object {
        $parts = $_.Name -split '\|', 2
        [pscustomobject]@{
            Kind    = $parts[0]
            Name    = $parts[1]
            AvgMs   = [int](($_.Group | Measure-Object Ms -Average).Average)
            Count   = $_.Count
        }
    } | Sort-Object AvgMs -Descending

    Write-WOLog 'Components that delayed recent boots (average, worst first):' -Level INFO -Indent 1
    foreach ($g in ($grouped | Select-Object -First 12)) {
        $sec = [Math]::Round($g.AvgMs / 1000, 1)
        $lvl = if ($g.AvgMs -ge 5000) { 'WARN' } else { 'INFO' }
        Write-WOLog ("{0,7:N1} s  [{1,-12}] {2}  (seen {3}x)" -f $sec, $g.Kind, $g.Name, $g.Count) -Level $lvl -Indent 2
    }

    $Global:WO.BootDelays = @($grouped | Select-Object -First 20)

    $worst = @($grouped | Where-Object { $_.AvgMs -ge 5000 })
    if ($worst.Count) {
        $detail = ($worst | Select-Object -First 5 | ForEach-Object { "$($_.Name) ($([Math]::Round($_.AvgMs/1000,1)) s)" }) -join ', '
        Add-WOFinding -Title "$($worst.Count) component(s) each add over 5 seconds to boot" -Severity 'Medium' -Category 'Boot' `
                      -Detail $detail `
                      -Remedy 'For applications, disable them in Task Manager > Startup. For services, consider setting them to Manual or Delayed Start.'
        Add-WOTip "The slowest thing at boot is '$($worst[0].Name)', costing about $([Math]::Round($worst[0].AvgMs/1000,1)) seconds every time."
    }
}

function Get-WOSleepBlockers {
    $req = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/requests') -SuccessCodes @(0, 1)

    $blockers = @()
    $currentType = ''
    foreach ($line in ($req.Output -split "`r?`n")) {
        $t = $line.Trim()
        if ($t -match '^(DISPLAY|SYSTEM|AWAYMODE|EXECUTION|PERFBOOST|ACTIVELOCKSCREEN):') {
            $currentType = $Matches[1]
            continue
        }
        if ($t -eq 'None.' -or -not $t) { continue }
        if ($t -match '^\[(DRIVER|PROCESS|SERVICE)\]\s*(.+)$') {
            $blockers += [pscustomobject]@{ Type = $currentType; Kind = $Matches[1]; Who = $Matches[2] }
        }
    }

    if ($blockers.Count -eq 0) {
        Write-WOLog 'Nothing is currently preventing the computer from sleeping.' -Level OK -Indent 1
        return
    }

    Write-WOLog ("{0} active power request(s) preventing sleep or display off:" -f $blockers.Count) -Level WARN -Indent 1
    foreach ($b in $blockers) {
        Write-WOLog ("[{0,-7}] {1,-8} {2}" -f $b.Type, $b.Kind, $b.Who) -Level INFO -Indent 2
    }

    $Global:WO.SleepBlockers = $blockers

    $systemBlockers = @($blockers | Where-Object { $_.Type -eq 'SYSTEM' })
    if ($systemBlockers.Count) {
        Add-WOFinding -Title 'Something is stopping the computer from sleeping' -Severity 'Low' -Category 'Power' `
                      -Detail (($systemBlockers | ForEach-Object { "$($_.Kind): $($_.Who)" }) -join '; ') `
                      -Remedy 'Close or reconfigure the listed program. A browser playing audio is the most common cause.'
        Add-WOTip "Sleep is being blocked by: $(($systemBlockers | ForEach-Object { $_.Who }) -join ', ')"
    }
}

function Get-WOWakeSources {
    <#
        "The computer wakes up by itself overnight" is a very common complaint
        and powercfg answers it precisely.
    #>
    $last = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/lastwake') -SuccessCodes @(0, 1)
    if ($last.Output -match 'Wake History Count\s*-\s*(\d+)') {
        $count = [int]$Matches[1]
        if ($count -gt 0) {
            $lines = @($last.Output -split "`r?`n" | Where-Object { $_ -match 'Type:|Instance Path:|Friendly Name:|Owner:' })
            Write-WOLog 'Last wake source:' -Level INFO -Indent 1
            foreach ($l in ($lines | Select-Object -First 6)) {
                Write-WOLog $l.Trim() -Level INFO -Indent 2
            }
        } else {
            Write-WOLog 'No recorded wake events.' -Level INFO -Indent 1
        }
    }

    # Armed wake timers
    $timers = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/waketimers') -SuccessCodes @(0, 1)
    if ($timers.Output -match 'There are no active wake timers') {
        Write-WOLog 'No active wake timers.' -Level OK -Indent 1
    } else {
        $timerLines = @($timers.Output -split "`r?`n" | Where-Object { $_.Trim() -and $_ -notmatch '^Windows|^$' })
        if ($timerLines.Count) {
            Write-WOLog 'Active wake timers:' -Level WARN -Indent 1
            foreach ($l in ($timerLines | Select-Object -First 8)) {
                Write-WOLog $l.Trim() -Level INFO -Indent 2
            }
            Add-WOFinding -Title 'Scheduled tasks are set to wake this computer' -Severity 'Low' -Category 'Power' `
                          -Detail (($timerLines | Select-Object -First 4) -join ' | ') `
                          -Remedy 'In Task Scheduler, untick "Wake the computer to run this task" on the task shown, or disable wake timers in the power plan.'
        }
    }

    # Devices allowed to wake the machine
    $wakeArmed = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/devicequery', 'wake_armed') -SuccessCodes @(0, 1)
    $devices = @($wakeArmed.Output -split "`r?`n" | Where-Object { $_.Trim() -and $_ -notmatch 'NONE' })
    if ($devices.Count) {
        Write-WOLog ("{0} device(s) may wake the computer:" -f $devices.Count) -Level INFO -Indent 1
        foreach ($d in ($devices | Select-Object -First 8)) { Write-WOLog $d.Trim() -Level INFO -Indent 2 }
        $nic = @($devices | Where-Object { $_ -match 'Ethernet|Wi-Fi|Wireless|Network' })
        if ($nic.Count) {
            Add-WOTip "A network adapter can wake this computer. If it wakes overnight for no reason, that is usually why: Device Manager > adapter > Power Management > untick 'Allow this device to wake the computer'."
        }
    }
}

function New-WOSleepStudyReport {
    <#
        On modern standby machines the sleep study report explains exactly
        where battery went while the lid was shut. It is the single most
        useful artefact for "it was at 90% last night and it is flat now".
    #>
    $si = $Global:WO.SystemInfo
    if (-not ($si -and $si.IsLaptop)) {
        Write-WOLog 'Not a portable machine; the sleep study report was skipped.' -Level DEBUG -Indent 1
        return
    }

    # Everything else in this module is read-only, but this step writes a file
    # into Reports\ - and Invoke-WOAction runs step bodies in simulation too, so
    # without the gate -DryRun left a real sleep-study.html behind.
    if (-not (Assert-WOCanMutate 'generate the powercfg sleep study report (writes an HTML file into Reports\)')) { return }

    $out = Join-Path $Global:WO.ReportDir 'sleep-study.html'
    $r = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/sleepstudy', '/output', "`"$out`"") -TimeoutSeconds 120 -SuccessCodes @(0, 1)

    if (Test-Path -LiteralPath $out) {
        Write-WOLog ("Sleep study report: {0}" -f $out) -Level INFO -Indent 1
        $Global:WO.ExtraReports += $out
        return
    }

    # Machines without modern standby fall back to the S3 diagnostics report
    if ($r.Output -match 'not supported|Modern Standby') {
        Write-WOLog 'This machine does not use modern standby; generating the classic sleep diagnostics instead.' -Level DEBUG -Indent 1
        $alt = Join-Path $Global:WO.ReportDir 'sleep-diagnostics.html'
        Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/systemsleepdiagnostics', '/output', "`"$alt`"") -TimeoutSeconds 120 -SuccessCodes @(0, 1) | Out-Null
        if (Test-Path -LiteralPath $alt) {
            Write-WOLog ("Sleep diagnostics report: {0}" -f $alt) -Level INFO -Indent 1
            $Global:WO.ExtraReports += $alt
        }
    }
}
