# ============================================================================
#  95-Status.ps1  -  Read-only status dashboard
#  Changes nothing. Answers the question "where does this machine stand?"
# ============================================================================

function Show-WOStatus {

    $pad = '   '
    function Line { param($k, $v, $c = 'Gray') Write-Host ("$pad{0,-28}" -f $k) -NoNewline -ForegroundColor DarkGray; Write-Host $v -ForegroundColor $c }
    function Head { param($t) Write-Host ''; Write-Host ("$pad" + $t) -ForegroundColor White; Write-Host ("$pad" + ('-' * 68)) -ForegroundColor DarkCyan }

    Clear-Host
    Write-WOBanner
    Write-Host ("$pad" + 'SYSTEM STATUS  -  nothing is being changed') -ForegroundColor Cyan
    Write-Host ''

    # --- System -------------------------------------------------------------
    $si = $Global:WO.SystemInfo
    if (-not $si) { $si = Get-WOSystemInfo; $Global:WO.SystemInfo = $si }

    $pf = $Global:WO.Platform
    if (-not $pf) { $pf = Get-WOPlatform; $Global:WO.Platform = $pf }

    Head 'System'
    Line 'Operating system' ("{0} {1} (build {2}.{3})" -f $pf.Name, $pf.DisplayVersion, $pf.Build, $pf.Ubr)
    Line 'Edition / channel' ("{0}  ({1}, {2} tier)" -f $pf.EditionId, $pf.Channel, $pf.Tier)

    # The most valuable single line in the dashboard. An unsupported build is
    # the one problem no amount of maintenance compensates for.
    if ($null -eq $pf.SupportEnds) {
        Line 'Security updates' 'end date unknown for this build' 'DarkGray'
    } elseif ($pf.IsOutOfSupport) {
        Line 'Security updates' ("ENDED {0} - this build is no longer patched" -f $pf.SupportEnds.ToString('dd/MM/yyyy')) 'Red'
    } else {
        $c = if ($pf.SupportDaysLeft -le 180) { 'Yellow' } else { 'Green' }
        Line 'Security updates' ("until {0}  ({1} days)" -f $pf.SupportEnds.ToString('dd/MM/yyyy'), $pf.SupportDaysLeft) $c
    }

    Line 'Computer'         ("{0} {1}" -f $si.Manufacturer, $si.Model)
    Line 'Processor'        ("{0}  ({1}C/{2}T)" -f $si.CPU, $si.Cores, $si.Threads)
    Line 'Memory'           ("{0} total, {1} free" -f (Format-WOBytes $si.RAMBytes), (Format-WOBytes $si.FreeRAMBytes))
    if ($si.Uptime) {
        $upColour = if ($si.Uptime.Days -gt 7) { 'Yellow' } else { 'Gray' }
        Line 'Uptime' ("{0} days {1} hours" -f $si.Uptime.Days, $si.Uptime.Hours) $upColour
    }

    $pending = Test-WOPendingReboot
    if ($pending.Count) { Line 'Restart pending' ($pending -join ', ') 'Yellow' }
    else                { Line 'Restart pending' 'no' 'Green' }

    # --- Boot ---------------------------------------------------------------
    try {
        $bootEvents = @(Get-WinEvent -FilterHashtable @{
                LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } -MaxEvents 1 -ErrorAction Stop)
        if ($bootEvents.Count) {
            $xml = [xml]$bootEvents[0].ToXml()
            $bt = ($xml.Event.EventData.Data | Where-Object { $_.Name -eq 'BootTime' }).'#text'
            if ($bt) {
                $sec = [Math]::Round([int]$bt / 1000, 1)
                $c = if ($sec -le 30) { 'Green' } elseif ($sec -le 60) { 'Gray' } else { 'Yellow' }
                Line 'Last boot time' ("{0} s" -f $sec) $c
            }
        }
    } catch { }

    # --- Drives -------------------------------------------------------------
    Head 'Drives'
    $inv = Get-WODiskInventory
    foreach ($d in $inv) {
        $usedPct = if ($d.Size -gt 0) { [Math]::Round((($d.Size - $d.Free) / $d.Size) * 100, 0) } else { 0 }
        $barLen = 24
        $fill = [Math]::Min($barLen, [Math]::Round($barLen * $usedPct / 100))
        $bar = ('#' * $fill) + ('.' * ($barLen - $fill))
        $c = if ($d.FreePct -lt 10) { 'Red' } elseif ($d.FreePct -lt 20) { 'Yellow' } else { 'Green' }

        Write-Host ("$pad{0}:  " -f $d.Letter) -NoNewline -ForegroundColor White
        Write-Host ("[{0}] {1,-3}% " -f $bar, $usedPct) -NoNewline -ForegroundColor $c
        Write-Host ("{0,10} free  |  {1,-7} {2,-5} -> {3}" -f (Format-WOBytes $d.Free), $d.MediaType, $d.BusType, $d.Strategy) -ForegroundColor Gray
        if ($d.Model) { Write-Host ("$pad     {0}" -f $d.Model) -ForegroundColor DarkGray }
    }

    # SMART / health
    try {
        $unhealthy = @(Get-PhysicalDisk -ErrorAction SilentlyContinue | Where-Object { $_.HealthStatus -ne 'Healthy' })
        if ($unhealthy.Count) {
            Line 'Drive health' (($unhealthy | ForEach-Object { "$($_.FriendlyName): $($_.HealthStatus)" }) -join '; ') 'Red'
        } else {
            Line 'Drive health' 'all drives healthy' 'Green'
        }

        # Wear on the worst SSD
        $worstWear = $null
        foreach ($p in (Get-PhysicalDisk -ErrorAction SilentlyContinue)) {
            try {
                $rc = $p | Get-StorageReliabilityCounter -ErrorAction Stop
                if ($null -ne $rc.Wear -and ($null -eq $worstWear -or $rc.Wear -gt $worstWear)) { $worstWear = $rc.Wear }
            } catch { }
        }
        if ($null -ne $worstWear) {
            $c = if ($worstWear -ge 80) { 'Red' } elseif ($worstWear -ge 50) { 'Yellow' } else { 'Green' }
            Line 'Highest SSD wear' ("{0}%" -f $worstWear) $c
        }
    } catch { }

    # TRIM
    $t = Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('behavior', 'query', 'DisableDeleteNotify')
    if ($t.Output -match 'NTFS\s+DisableDeleteNotify\s*=\s*0') { Line 'TRIM' 'enabled' 'Green' }
    elseif ($t.Output -match 'NTFS\s+DisableDeleteNotify\s*=\s*1') { Line 'TRIM' 'DISABLED' 'Red' }

    # --- Security -----------------------------------------------------------
    Head 'Security'
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        Line 'Defender real-time' $(if ($mp.RealTimeProtectionEnabled) { 'on' } else { 'OFF' }) $(if ($mp.RealTimeProtectionEnabled) { 'Green' } else { 'Red' })
        if ($mp.PSObject.Properties.Name -contains 'IsTamperProtected') {
            Line 'Tamper protection' $(if ($mp.IsTamperProtected) { 'on' } else { 'off' }) $(if ($mp.IsTamperProtected) { 'Green' } else { 'Yellow' })
        }
        if ($null -ne $mp.AntivirusSignatureAge) {
            $age = [int]$mp.AntivirusSignatureAge
            Line 'Definitions' ("{0} day(s) old" -f $age) $(if ($age -le 3) { 'Green' } elseif ($age -le 7) { 'Yellow' } else { 'Red' })
        }
    } catch {
        Line 'Defender' 'status unavailable' 'DarkGray'
    }

    try {
        $mpPref = Get-MpPreference -ErrorAction SilentlyContinue
        if ($mpPref) {
            $exCount = @($mpPref.ExclusionPath).Count + @($mpPref.ExclusionProcess).Count + @($mpPref.ExclusionExtension).Count
            Line 'Defender exclusions' $(if ($exCount -eq 0) { 'none' } else { "$exCount configured" }) $(if ($exCount -eq 0) { 'Green' } else { 'Yellow' })
        }
    } catch { }

    try {
        $fw = @(Get-NetFirewallProfile -ErrorAction Stop)
        $off = @($fw | Where-Object { -not $_.Enabled })
        Line 'Firewall' $(if ($off.Count -eq 0) { 'on for all profiles' } else { "OFF for: $(($off | ForEach-Object { $_.Name }) -join ', ')" }) $(if ($off.Count -eq 0) { 'Green' } else { 'Red' })
    } catch { }

    $lua = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name 'EnableLUA' -ErrorAction SilentlyContinue).EnableLUA
    Line 'User Account Control' $(if ($lua -eq 0) { 'DISABLED' } else { 'enabled' }) $(if ($lua -eq 0) { 'Red' } else { 'Green' })

    try {
        $sb = Confirm-SecureBootUEFI -ErrorAction Stop
        Line 'Secure Boot' $(if ($sb) { 'on' } else { 'off' }) $(if ($sb) { 'Green' } else { 'Yellow' })
    } catch { Line 'Secure Boot' 'not applicable (legacy BIOS)' 'DarkGray' }

    try {
        $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
        Line 'System drive encryption' $(if ($bl.ProtectionStatus -eq 'On') { 'BitLocker on' } else { 'off' }) $(if ($bl.ProtectionStatus -eq 'On') { 'Green' } else { 'Yellow' })
    } catch { }

    $smb1 = $null
    try { $smb1 = Get-WindowsOptionalFeature -Online -FeatureName 'SMB1Protocol' -ErrorAction Stop } catch { }
    if ($smb1) { Line 'SMBv1' $(if ($smb1.State -eq 'Enabled') { 'ENABLED (risk)' } else { 'disabled' }) $(if ($smb1.State -eq 'Enabled') { 'Red' } else { 'Green' }) }

    $rdp = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' -ErrorAction SilentlyContinue).fDenyTSConnections
    Line 'Remote Desktop' $(if ($rdp -eq 0) { 'enabled' } else { 'disabled' }) $(if ($rdp -eq 0) { 'Yellow' } else { 'Green' })

    # --- DNS ----------------------------------------------------------------
    Head 'DNS'
    $dns = Get-WODnsState
    foreach ($a in ($dns.Adapters | Where-Object { $_.Status -eq 'Up' })) {
        $kind = if ($a.IsStatic) { 'manually set' } else { 'automatic (DHCP)' }
        $kc = if ($a.IsStatic) { 'Green' } else { 'Gray' }
        Write-Host ("$pad{0,-14} " -f $a.Name) -NoNewline -ForegroundColor White
        Write-Host ("{0,-34} " -f ($a.Effective4 -join ', ')) -NoNewline -ForegroundColor Gray
        Write-Host $kind -ForegroundColor $kc
        if ($a.Effective6.Count) { Write-Host ("$pad               IPv6: {0}" -f ($a.Effective6 -join ', ')) -ForegroundColor DarkGray }
    }
    if ($dns.MatchedPreset) {
        Line 'Recognised provider' $Script:WODnsPresets[$dns.MatchedPreset].Name 'Green'
    }
    if ($dns.OurPreset) { Line 'Chosen by this tool' $dns.OurPreset 'Cyan' }

    $dohList = @()
    foreach ($a in $dns.Adapters) {
        $p = "HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters\$($a.Guid)\DohInterfaceSettings\Doh"
        if (Test-Path -LiteralPath $p) {
            $dohList += @(Get-ChildItem -LiteralPath $p -ErrorAction SilentlyContinue | ForEach-Object { $_.PSChildName })
        }
    }
    if ($dohList.Count) { Line 'Encrypted DNS (DoH)' (($dohList | Sort-Object -Unique) -join ', ') 'Green' }
    else                { Line 'Encrypted DNS (DoH)' 'off' 'DarkGray' }

    $first = ($dns.Adapters | Where-Object { $_.Status -eq 'Up' -and $_.Effective4.Count } | Select-Object -First 1)
    if ($first) {
        $ms = Measure-WODnsLatency -Server $first.Effective4[0] -Samples 3
        if ($null -ne $ms) {
            $c = if ($ms -le 40) { 'Green' } elseif ($ms -le 100) { 'Gray' } else { 'Yellow' }
            Line 'DNS latency' ("{0} ms" -f $ms) $c
            $blk = Test-WODnsBlocking -Server $first.Effective4[0]
            if ($blk -lt 0) {
                Line 'Ad blocking' 'undetermined' 'DarkGray'
            } else {
                Line 'Ad blocking' ("{0} of {1} test domains blocked" -f $blk, $Script:WODnsBlockProbes.Count) $(if ($blk -gt 0) { 'Green' } else { 'DarkGray' })
            }
        } else {
            Line 'DNS latency' 'server not responding' 'Red'
        }
    }

    $smhnr = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' -Name 'DisableSmartNameResolution' -ErrorAction SilentlyContinue).DisableSmartNameResolution
    Line 'DNS leak protection' $(if ($smhnr -eq 1) { 'on' } else { 'off' }) $(if ($smhnr -eq 1) { 'Green' } else { 'DarkGray' })

    # --- Privacy ------------------------------------------------------------
    Head 'Privacy'
    $tel = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' -Name 'AllowTelemetry' -ErrorAction SilentlyContinue).AllowTelemetry
    $telText = switch ($tel) { 0 { 'Security (lowest)' } 1 { 'Basic' } 2 { 'Enhanced' } 3 { 'Full' } default { 'not set (default: Full)' } }
    Line 'Telemetry level' $telText $(if ($null -ne $tel -and $tel -le 1) { 'Green' } else { 'Yellow' })

    foreach ($c in @(@{ N = 'DiagTrack service'; S = 'DiagTrack' }, @{ N = 'dmwappushservice'; S = 'dmwappushservice' })) {
        $svc = Get-CimInstance Win32_Service -Filter "Name='$($c.S)'" -ErrorAction SilentlyContinue
        if ($svc) {
            $good = ($svc.StartMode -eq 'Disabled')
            Line $c.N ("{0} / {1}" -f $svc.StartMode, $svc.State) $(if ($good) { 'Green' } else { 'Yellow' })
        }
    }

    # Every loaded user hive, not just HKCU - this runs elevated, so HKCU is the
    # administrator's hive and not necessarily the one that matters.
    $adHives = @(Get-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' -Name 'Enabled')
    $adOn    = @($adHives | Where-Object { $_.Value -ne 0 })
    $adText  = if ($adOn.Count -eq 0) { 'off' }
               elseif ($adHives.Count -gt 1) { "on for {0} of {1} user profiles" -f $adOn.Count, $adHives.Count }
               else { 'on' }
    Line 'Advertising ID' $adText $(if ($adOn.Count -eq 0) { 'Green' } else { 'Yellow' })

    # --- The AI surface -----------------------------------------------------
    # Reported against what is actually installed, not against the edition. On
    # LTSC these three lines say "not in this image", which is a different and
    # more useful statement than "off".
    $ai = Get-WOAiSurface

    $recall = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' -Name 'DisableAIDataAnalysis' -ErrorAction SilentlyContinue).DisableAIDataAnalysis
    if (-not $ai.RecallPresent) {
        Line 'Windows Recall' 'not in this image' 'Green'
    } else {
        $recallText = if ($recall -eq 1) { 'off by policy' } else { 'ON / not set' }
        if ($ai.RecallState) { $recallText += " (feature: $($ai.RecallState))" }
        Line 'Windows Recall' $recallText $(if ($recall -eq 1) { 'Green' } else { 'Red' })
    }

    # Deliberately separate from the line above. "Recall is off" and "Recall is
    # off and eleven thousand screenshots of this desktop are still on the disk"
    # are different facts, and only the second one needs acting on.
    if ($ai.RecallDataBytes -gt 0) {
        Line 'Recall snapshots on disk' ("{0} in {1} profile(s), {2} snapshot(s)" -f `
                (Format-WOBytes $ai.RecallDataBytes), $ai.RecallStores.Count, $ai.RecallSnapshots) 'Red'
    } elseif ($ai.RecallPresent) {
        Line 'Recall snapshots on disk' 'none' 'Green'
    }

    $copilotOff = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' -Name 'TurnOffWindowsCopilot' -ErrorAction SilentlyContinue).TurnOffWindowsCopilot
    if (-not $ai.CopilotPresent) {
        Line 'Windows Copilot' 'not in this image' 'Green'
    } else {
        $cpText = if ($copilotOff -eq 1) { 'off by policy' } else { 'ON / not set' }
        if ($ai.CopilotPackages.Count) { $cpText += ", app still installed" }
        Line 'Windows Copilot' $cpText $(if ($copilotOff -eq 1) { 'Green' } else { 'Yellow' })
    }

    $hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
    $hostsBlocked = $false
    if (Test-Path $hostsFile) { $hostsBlocked = (Get-Content $hostsFile -ErrorAction SilentlyContinue) -contains $Script:WOHostsStart }
    Line 'hosts blocking' $(if ($hostsBlocked) { 'active' } else { 'none' }) $(if ($hostsBlocked) { 'Green' } else { 'DarkGray' })

    # --- Performance --------------------------------------------------------
    Head 'Performance'
    $scheme = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/getactivescheme')
    if ($scheme.Output -match '\((.+)\)') { Line 'Power plan' $Matches[1].Trim() }

    $hiber = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
    Line 'Fast Startup' $(if ($hiber -eq 0) { 'off' } else { 'on' })

    $startup = Get-WOStartupItems
    Line 'Startup entries' ("{0}" -f $startup.Count) $(if ($startup.Count -gt 8) { 'Yellow' } else { 'Gray' })

    $running = @(Get-Service | Where-Object { $_.Status -eq 'Running' }).Count
    $total   = @(Get-Service).Count
    Line 'Running services' ("{0} of {1}" -f $running, $total)
    Line 'Running processes' (@(Get-Process -ErrorAction SilentlyContinue).Count)

    # --- Stability ----------------------------------------------------------
    Head 'Stability'
    try {
        $metrics = @(Get-CimInstance Win32_ReliabilityStabilityMetrics -ErrorAction Stop | Sort-Object TimeGenerated -Descending | Select-Object -First 1)
        if ($metrics.Count) {
            $idx = [Math]::Round([double]$metrics[0].SystemStabilityIndex, 1)
            $c = if ($idx -ge 8) { 'Green' } elseif ($idx -ge 5) { 'Yellow' } else { 'Red' }
            Line 'Reliability index' ("{0} / 10" -f $idx) $c
        }
    } catch { }

    try {
        $since = (Get-Date).AddDays(-14)
        $crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since } -MaxEvents 50 -ErrorAction Stop)
        Line 'Unexpected shutdowns' ("{0} in the last 14 days" -f $crashes.Count) $(if ($crashes.Count -eq 0) { 'Green' } elseif ($crashes.Count -le 2) { 'Yellow' } else { 'Red' })
    } catch { Line 'Unexpected shutdowns' 'none recorded' 'Green' }

    try {
        $whea = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = (Get-Date).AddDays(-14) } -MaxEvents 50 -ErrorAction Stop)
        if ($whea.Count) { Line 'Hardware errors (WHEA)' ("{0} in the last 14 days" -f $whea.Count) 'Red' }
        else { Line 'Hardware errors (WHEA)' 'none' 'Green' }
    } catch { Line 'Hardware errors (WHEA)' 'none' 'Green' }

    # --- Hardware profile ---------------------------------------------------
    Head 'Hardware profile'
    $components = @('Battery', 'Bluetooth', 'Printer', 'Scanner', 'Webcam', 'Touch', 'SmartCard', 'NFC',
                    'HyperV', 'Domain', 'BitLocker', 'VPN', 'Tpm', 'SecureBoot')
    $line = ''
    foreach ($c in $components) {
        $has = Test-WOHardware -Component $c
        $mark = if ($has) { '+' } else { '-' }
        $line += ("{0} {1,-12}" -f $mark, $c)
        if ($line.Length -ge 54) { Write-Host ("$pad$line") -ForegroundColor Gray; $line = '' }
    }
    if ($line) { Write-Host ("$pad$line") -ForegroundColor Gray }

    # --- Maintenance history ------------------------------------------------
    Head 'Maintenance history'
    $cfg = $Global:WO.Config
    if ($cfg -and $cfg.lastRun.utc) {
        try {
            $when = [datetime]::Parse($cfg.lastRun.utc).ToLocalTime()
            $days = [Math]::Round(((Get-Date) - $when).TotalDays, 1)
            Line 'Last run' ("{0}  ({1} days ago)" -f $when.ToString('dd/MM/yyyy HH:mm'), $days) $(if ($days -gt 45) { 'Yellow' } else { 'Green' })
            Line 'Last profile' $cfg.lastRun.mode
            Line 'Last reclaimed' (Format-WOBytes ([double]$cfg.lastRun.gainBytes))
            if ($cfg.lastRun.score) { Line 'Last security score' ("{0}/100" -f $cfg.lastRun.score) }
        } catch { }
    } else {
        Line 'Last run' 'no record (first run)' 'DarkGray'
    }

    # Current name first, then the names used before the rename, so a machine
    # still carrying a task registered by an older copy reports it as installed
    # rather than claiming there is no schedule at all.
    $taskNames = @(
        'DSOpt - Scheduled Maintenance'
        'Windows Optimizer - Scheduled Maintenance'
        'Windows Optimizer - Periyodik Bakim'
    )
    $found = $null
    foreach ($tn in $taskNames) {
        if (Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue) { $found = $tn; break }
    }
    if ($found) {
        $info = Get-ScheduledTaskInfo -TaskName $found -ErrorAction SilentlyContinue
        $legacyNote = if ($found -ne $taskNames[0]) { ' [registered under the old name - reinstall to update it]' } else { '' }
        Line 'Scheduled maintenance' ("installed - next run: {0}{1}" -f $(if ($info) { $info.NextRunTime } else { '?' }), $legacyNote) 'Green'
    } else {
        Line 'Scheduled maintenance' 'not installed' 'DarkGray'
    }

    $backups = @(Get-ChildItem (Join-Path $Global:WO.Root 'Backups') -Directory -ErrorAction SilentlyContinue)
    Line 'Stored backups' ("{0}" -f $backups.Count)

    $inventories = @(Get-ChildItem (Join-Path $Global:WO.Root 'Inventory') -Filter '*.json' -ErrorAction SilentlyContinue)
    Line 'Inventory snapshots' ("{0}" -f $inventories.Count)

    Write-Host ''
    Write-Host ("$pad" + ('-' * 68)) -ForegroundColor DarkCyan
    Write-Host ''
}
