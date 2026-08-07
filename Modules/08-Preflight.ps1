# ============================================================================
#  08-Preflight.ps1  -  Preconditions
#
#  One gate, run before any module, that answers: is it safe and sensible to
#  do this work right now? The single most valuable check here is the one that
#  refuses to defragment a disk whose SMART status is failing -- an hour of
#  heavy writes is the fastest way to turn a dying drive into a dead one.
#
#  Results are expressed as capability blocks that Invoke-WOAction honours:
#      HeavyDisk  - defrag, DISM, large deletions
#      HeavyCpu   - SFC, DISM, long scans
#      Network    - anything that needs the internet
#      Reboot     - changes that only settle after a restart
# ============================================================================

function Invoke-WOPreflight {
    Write-WOSection 'PREFLIGHT' 'Checking that it is safe and sensible to run now'

    # Capability blocks are the single record of what preflight decided. There
    # used to be a parallel $Global:WO.Warnings collection here as well; nothing
    # ever read it, and two places to look for the same answer is one too many.
    $Global:WO.Blocks = @{}

    # First, before any check: what IS this machine? Every later "not applicable
    # on this edition" line refers back to these two lines, and a support bundle
    # that opens with the answer to "which Windows is this?" saves the first
    # round trip of every conversation about it.
    $Global:WO.Platform = Get-WOPlatform
    Write-WOPlatformSummary

    Test-WOPowerState
    Test-WOFreeSpace
    Test-WODiskHealthGate
    Test-WOBusyState
    Test-WOSessionType
    Test-WOVssState
    Test-WOThermalState
    Test-WOConnectivity
    Test-WOClockSkew
    Test-WOOemCodePage

    if ($Global:WO.Blocks.Count -eq 0) {
        Write-WOLog 'All preconditions satisfied.' -Level OK
    } else {
        Write-WOLog ("{0} capability block(s) active:" -f $Global:WO.Blocks.Count) -Level WARN
        foreach ($k in $Global:WO.Blocks.Keys) {
            Write-WOLog ("{0}: {1}" -f $k, $Global:WO.Blocks[$k]) -Level WARN -Indent 1
        }
    }

    Add-WOResult -Name 'Preflight checks' -Category 'Preflight' `
                 -Status $(if ($Global:WO.Blocks.Count) { 'Warning' } else { 'Done' }) `
                 -Detail (($Global:WO.Blocks.Keys | ForEach-Object { "$_" }) -join ', ')
}

function Set-WOBlock {
    param([Parameter(Mandatory = $true)][string]$Capability, [Parameter(Mandatory = $true)][string]$Reason)
    if (-not $Global:WO.Blocks.ContainsKey($Capability)) {
        $Global:WO.Blocks[$Capability] = $Reason
    }
}

function Test-WOBlocked {
    param([Parameter(Mandatory = $true)][string]$Capability)
    if ($Global:WO.Blocks -and $Global:WO.Blocks.ContainsKey($Capability)) {
        return $Global:WO.Blocks[$Capability]
    }
    return $null
}

# ---------------------------------------------------------------------------

function Test-WOPowerState {
    <#
        A laptop on battery should not be asked to run a 40 minute DISM pass.
        Losing power mid-DISM leaves the component store in a state that is
        genuinely painful to repair.
    #>
    $bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $bat) {
        Write-WOLog 'Power: mains (no battery present).' -Level INFO -Indent 1
        return
    }

    # BatteryStatus 2 = on AC
    $onAc    = ($bat.BatteryStatus -eq 2)
    $percent = [int]$bat.EstimatedChargeRemaining

    Write-WOLog ("Power: {0}, battery {1}%" -f $(if ($onAc) { 'on mains' } else { 'on battery' }), $percent) -Level INFO -Indent 1

    if (-not $onAc) {
        if ($percent -lt 40) {
            Set-WOBlock -Capability 'HeavyDisk' -Reason "on battery at $percent%"
            Set-WOBlock -Capability 'HeavyCpu'  -Reason "on battery at $percent%"
            Add-WOTip "Running on battery at $percent%: long disk and CPU work was skipped. Plug in and run again for a full pass."
        } elseif ($percent -lt 70) {
            Write-WOLog 'On battery: long operations will still run, but mains power is recommended.' -Level WARN -Indent 1
        }
    }

    # Battery wear, while we are here
    try {
        $full   = (Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue | Select-Object -First 1).FullChargedCapacity
        $design = (Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData -ErrorAction SilentlyContinue | Select-Object -First 1).DesignedCapacity
        if ($full -and $design -and $design -gt 0) {
            $health = [Math]::Round(($full / $design) * 100, 0)
            Write-WOLog ("Battery health: {0}% of design capacity" -f $health) -Level INFO -Indent 1
            if ($health -lt 60) {
                Add-WOFinding -Title "Battery is at $health% of its design capacity" -Severity 'Medium' -Category 'Hardware' `
                              -Detail "Full charge: $full mWh, design: $design mWh" -Remedy 'Consider replacing the battery.'
            }
        }
    } catch { }
}

function Test-WOFreeSpace {
    $sysLetter = $env:SystemDrive.TrimEnd(':')
    $vol = Get-WOVolumeSnapshot | Where-Object { $_.Letter -eq $sysLetter } | Select-Object -First 1
    if (-not $vol) { return }

    $freeGB = [Math]::Round($vol.Free / 1GB, 1)
    $pct    = if ($vol.Size -gt 0) { [Math]::Round(($vol.Free / $vol.Size) * 100, 1) } else { 0 }
    Write-WOLog ("System drive: {0} free ({1}%)" -f (Format-WOBytes $vol.Free), $pct) -Level INFO -Indent 1

    if ($vol.Free -lt 2GB) {
        Set-WOBlock -Capability 'HeavyDisk' -Reason "only $freeGB GB free on $sysLetter`:"
        Add-WOFinding -Title "System drive is critically full ($freeGB GB free)" -Severity 'High' -Category 'Disk' `
                      -Detail 'DISM, restore points and Windows Update all need working space.' `
                      -Remedy 'Run the Cleanup and Space Analysis modules first, then repeat the full maintenance pass.'
    } elseif ($pct -lt 10) {
        Add-WOFinding -Title "System drive is $([Math]::Round(100 - $pct, 0))% full" -Severity 'Medium' -Category 'Disk' `
                      -Detail "$freeGB GB free" -Remedy 'Aim for at least 15% free space.'
    }

    # Projection from history, if we have one
    $cfg = $Global:WO.Config
    if ($cfg -and @($cfg.history).Count -ge 3) {
        $points = @($cfg.history | Where-Object { $_.freeBytes } | Select-Object -Last 6)
        if ($points.Count -ge 3) {
            $first = $points[0]; $last = $points[-1]
            try {
                $days = ([datetime]::Parse($last.utc) - [datetime]::Parse($first.utc)).TotalDays
                $delta = [double]$last.freeBytes - [double]$first.freeBytes
                if ($days -gt 1 -and $delta -lt 0) {
                    $perDay = [Math]::Abs($delta) / $days
                    if ($perDay -gt 0) {
                        $daysLeft = [Math]::Round($vol.Free / $perDay, 0)
                        if ($daysLeft -lt 120) {
                            Write-WOLog ("Trend: losing {0}/day - the system drive fills in roughly {1} days." -f (Format-WOBytes $perDay), $daysLeft) -Level WARN -Indent 1
                            Add-WOFinding -Title "System drive projected full in about $daysLeft days" -Severity 'Medium' -Category 'Disk' `
                                          -Detail ("Average loss: {0} per day over the last {1:N0} days." -f (Format-WOBytes $perDay), $days) `
                                          -Remedy 'Check the Space Analysis section for what is growing.'
                        }
                    }
                }
            } catch { }
        }
    }
}

function Test-WODiskHealthGate {
    <#
        The single most important check in this file.
    #>
    $unhealthy = @()
    try {
        $unhealthy = @(Get-PhysicalDisk -ErrorAction SilentlyContinue | Where-Object { $_.HealthStatus -notin @('Healthy', $null) })
    } catch { }

    $predictedFailure = @()
    try {
        $smart = Get-CimInstance -Namespace 'root\wmi' -ClassName 'MSStorageDriver_FailurePredictStatus' -ErrorAction SilentlyContinue
        $predictedFailure = @($smart | Where-Object { $_.PredictFailure })
    } catch { }

    if ($unhealthy.Count -eq 0 -and $predictedFailure.Count -eq 0) {
        Write-WOLog 'Disk health: all drives report healthy.' -Level INFO -Indent 1
        return
    }

    $names = @()
    $names += ($unhealthy | ForEach-Object { "$($_.FriendlyName) [$($_.HealthStatus)]" })
    $names += ($predictedFailure | ForEach-Object { "$($_.InstanceName) [SMART failure predicted]" })
    $joined = $names -join '; '

    Write-WOLog ("DISK HEALTH WARNING: {0}" -f $joined) -Level ERR -Indent 1
    Write-WOLog 'Heavy disk work (defragmentation, large deletions, DISM) has been BLOCKED.' -Level ERR -Indent 1
    Write-WOLog 'Writing to a failing drive is how a recoverable problem becomes an unrecoverable one.' -Level ERR -Indent 1

    Set-WOBlock -Capability 'HeavyDisk' -Reason "drive health is not Healthy: $joined"
    Add-WOFinding -Title 'A drive is reporting a failure or degraded health' -Severity 'Critical' -Category 'Disk' `
                  -Detail $joined -Remedy 'Back up now, then replace the drive. Do not defragment it.'
    Add-WOTip "A drive reports poor health ($joined). Back up immediately; heavy disk maintenance was skipped on purpose."
}

function Test-WOBusyState {
    <#
        Backup software, an antivirus full scan or a Windows Update install in
        flight all fight for the same disk. Doing maintenance on top of them
        is slow at best and disruptive at worst.
    #>
    $busy = @()

    $busyProcs = @{
        'MsMpEng'         = 'Microsoft Defender scan'
        'MpCmdRun'        = 'Microsoft Defender command-line scan'
        'TiWorker'        = 'Windows Update / component servicing'
        'TrustedInstaller' = 'Windows component servicing'
        'wbengine'        = 'Windows Backup'
        'veeam'           = 'Veeam backup'
        'Macrium'         = 'Macrium Reflect backup'
        'AcronisAgent'    = 'Acronis backup'
        'CompatTelRunner' = 'Windows compatibility telemetry'
    }

    foreach ($name in $busyProcs.Keys) {
        $p = Get-Process -Name $name -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        # Only treat it as busy if it is genuinely working
        $cpu = 0
        try { $cpu = ($p | Measure-Object -Property CPU -Sum).Sum } catch { }
        if ($name -in @('TiWorker', 'TrustedInstaller') -or $cpu -gt 60) {
            $busy += $busyProcs[$name]
        }
    }

    # Windows Update actively installing
    try {
        $wu = Get-Service -Name 'wuauserv' -ErrorAction SilentlyContinue
        if ($wu -and $wu.Status -eq 'Running' -and (Get-Process -Name 'TiWorker' -ErrorAction SilentlyContinue)) {
            if ($busy -notcontains 'Windows Update / component servicing') { $busy += 'Windows Update is installing' }
        }
    } catch { }

    if ($busy.Count) {
        $joined = ($busy | Sort-Object -Unique) -join ', '
        Write-WOLog ("Busy: {0}" -f $joined) -Level WARN -Indent 1
        Set-WOBlock -Capability 'HeavyDisk' -Reason "another disk-heavy task is running: $joined"
        Add-WOTip "Maintenance ran while these were active: $joined. Re-run when the machine is idle for a fuller result."
    } else {
        Write-WOLog 'No competing backup, antivirus or servicing task detected.' -Level INFO -Indent 1
    }

    # Pending reboot
    #
    # This block is not cosmetic: the DISM and SFC steps declare
    # -Requires 'Reboot', so setting it genuinely stops them running. A pending
    # servicing operation means the component store is mid-transaction, and
    # scanning it then produces a verdict about a state that will not exist in
    # ten minutes' time - sometimes a false 'corrupt', sometimes a false clean
    # bill of health. Neither is worth an hour of disk work.
    $pending = Test-WOPendingReboot
    if ($pending.Count) {
        Write-WOLog ("A restart is already pending: {0}" -f ($pending -join ', ')) -Level WARN -Indent 1
        Write-WOLog 'The DISM and SFC health scans will be skipped: their results are not trustworthy until it completes.' -Level WARN -Indent 1
        Set-WOBlock -Capability 'Reboot' -Reason ($pending -join ', ')

        # Interactive runs get the choice. Silent ones do not, and the block
        # stands - the skipped steps are listed in the summary and in the
        # diagnostic file, so it is never a silent omission.
        if (-not $Global:WO.Silent -and -not $Global:WO.DryRun) {
            Write-Host ''
            if (Confirm-WOAction 'Run the health scans anyway, despite the pending restart?') {
                $Global:WO.Blocks.Remove('Reboot')
                Write-WOLog 'Continuing at your request - treat any component store verdict with suspicion.' -Level WARN -Indent 1
                Add-WOTip 'The health scans ran with a restart already pending. If DISM or SFC reported corruption, restart and run them again before acting on it.'
            } else {
                Add-WOTip 'A restart was pending, so the DISM/SFC health scans were skipped. Restart, then run:  .\Core\DSOpt.ps1 -Only Health'
            }
        } else {
            Add-WOTip 'A restart was pending, so the DISM/SFC health scans were skipped. Restart, then run:  .\Core\DSOpt.ps1 -Only Health'
        }
    }
}

function Test-WOOemCodePage {
    <#
        Console programs write their redirected output in the OEM code page, and
        characters outside it are destroyed by the child process itself. On a
        machine whose profile path contains letters the code page cannot hold -
        cp437 with a Turkish, Polish or Greek user name, which is an ordinary
        combination - every path echoed back by fsutil, sc, pnputil or DISM comes
        back mangled.

        Nothing here can fix that. Saying it once, up front, is worth a great
        deal more than letting it surface later as an unexplained failure to
        parse a path out of some tool's output.
    #>
    $profilePath = [Environment]::GetFolderPath('UserProfile')
    if (Test-WOOemPathSafe -Path $profilePath) { return }

    $cp = ''
    try { $cp = (Get-WOOemEncoding).CodePage } catch { }

    Write-WOLog ("OEM code page {0} cannot represent this machine's profile path." -f $cp) -Level WARN -Indent 1
    Write-WOLog 'Paths echoed back by external tools will appear mangled in the log. Decisions are made on data read directly from Windows, not on that output.' -Level WARN -Indent 1
    Add-WOFinding -Title "The console code page cannot represent the user profile path" -Severity 'Low' -Category 'System' `
                  -Detail ("OEM code page {0} has no room for some characters in '{1}'. External command output containing that path is corrupted by the child process before this tool receives it." -f $cp, $profilePath) `
                  -Remedy 'Cosmetic in the log. To remove it entirely, enable Settings > Time & language > Language & region > Administrative language settings > "Beta: Use Unicode UTF-8 for worldwide language support".'
}

function Test-WOSessionType {
    <#
        Over RDP, resetting the network stack or disabling a network service
        can disconnect the very session doing the work.
    #>
    $isRdp = $false
    try {
        if ($env:SESSIONNAME -and $env:SESSIONNAME -like 'RDP-*') { $isRdp = $true }
    } catch { }

    if ($isRdp) {
        Write-WOLog 'Running inside a Remote Desktop session.' -Level WARN -Indent 1
        Write-WOLog 'Network changes will require explicit confirmation - they can drop this session.' -Level WARN -Indent 1
        $Global:WO.IsRemoteSession = $true
        Add-WOTip 'You are connected over RDP. Network stack resets and DNS changes can end the session; consider running locally.'
    } else {
        $Global:WO.IsRemoteSession = $false
    }
}

function Test-WOVssState {
    <#
        Without a working Volume Shadow Copy service there is no restore point,
        and the operator needs to know that BEFORE the aggressive profile runs.
    #>
    $vss = Get-Service -Name 'VSS' -ErrorAction SilentlyContinue
    if (-not $vss) {
        Write-WOLog 'Volume Shadow Copy service not present.' -Level WARN -Indent 1
        $Global:WO.VssUsable = $false
        return
    }
    if ($vss.StartType -eq 'Disabled') {
        Write-WOLog 'Volume Shadow Copy service is DISABLED - no restore point can be created.' -Level WARN -Indent 1
        $Global:WO.VssUsable = $false
        Add-WOFinding -Title 'Volume Shadow Copy service is disabled' -Severity 'Medium' -Category 'Safety' `
                      -Detail 'System restore points cannot be created while VSS is disabled.' `
                      -Remedy 'Set the VSS service to Manual: sc config VSS start=demand'
        return
    }
    $Global:WO.VssUsable = $true

    # System protection enabled on the system drive?
    try {
        $sr = Get-CimInstance -Namespace 'root\default' -ClassName SystemRestoreConfig -ErrorAction SilentlyContinue
        if ($sr -and $sr.RPSessionInterval -eq 0) {
            Write-WOLog 'System Protection appears to be turned off for the system drive.' -Level WARN -Indent 1
        }
    } catch { }
}

function Test-WOThermalState {
    try {
        $temps = Get-CimInstance -Namespace 'root\wmi' -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction SilentlyContinue
        if (-not $temps) { return }
        $maxC = 0
        foreach ($t in $temps) {
            $c = [Math]::Round(($t.CurrentTemperature / 10) - 273.15, 0)
            if ($c -gt $maxC) { $maxC = $c }
        }
        if ($maxC -gt 0) {
            Write-WOLog ("Thermal zone: {0} C" -f $maxC) -Level DEBUG -Indent 1
            if ($maxC -ge 90) {
                Write-WOLog ("System is running hot ({0} C) - long CPU work postponed." -f $maxC) -Level WARN -Indent 1
                Set-WOBlock -Capability 'HeavyCpu' -Reason "thermal zone at $maxC C"
                Add-WOFinding -Title "System temperature is high ($maxC C)" -Severity 'Medium' -Category 'Hardware' `
                              -Detail 'Sustained CPU work was skipped to avoid throttling or shutdown.' `
                              -Remedy 'Check fans and air intakes; clean dust filters.'
            }
        }
    } catch { }
}

function Test-WOConnectivity {
    <#
        Several steps declare -Requires 'Network' (throughput, path MTU, winget,
        Windows Update, the DNS probes), but nothing ever set that block, so on
        a machine with no internet every one of them ran anyway and paid a full
        timeout to discover what a single probe answers in a second.

        Deliberately two-stage: an adapter with a route is not the same thing as
        working internet, and a captive portal is neither.
    #>
    $hasRoute = $false
    try {
        $hasRoute = [bool](Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
                           Where-Object { $_.NextHop -and $_.NextHop -ne '0.0.0.0' })
    } catch { }
    if (-not $hasRoute) {
        try {
            $hasRoute = [bool](Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })
        } catch { $hasRoute = $true }   # cannot tell: assume yes rather than block wrongly
    }

    if (-not $hasRoute) {
        Write-WOLog 'Network: no default route - the machine is offline.' -Level WARN -Indent 1
        Set-WOBlock -Capability 'Network' -Reason 'no network connection'
        Add-WOTip 'The machine was offline, so the network measurements, winget updates and Windows Update steps were skipped.'
        return
    }

    # One short TCP probe, not ICMP: plenty of networks drop ping but route
    # traffic perfectly well, and a false "offline" is worse than no check.
    $reachable = $false
    foreach ($target in @(@{ H = '1.1.1.1'; P = 443 }, @{ H = '8.8.8.8'; P = 53 })) {
        try {
            $c = New-Object System.Net.Sockets.TcpClient
            $ar = $c.BeginConnect($target.H, $target.P, $null, $null)
            $reachable = $ar.AsyncWaitHandle.WaitOne(2500, $false) -and $c.Connected
            $c.Close()
        } catch { }
        if ($reachable) { break }
    }

    # No separate 'Online' flag is kept: the Network capability block below is
    # what every step actually consults, and a second copy of the same fact only
    # ever gets out of step with it.
    if ($reachable) {
        Write-WOLog 'Network: internet reachable.' -Level INFO -Indent 1
    } else {
        Write-WOLog 'Network: connected to a network, but the internet is not reachable.' -Level WARN -Indent 1
        Set-WOBlock -Capability 'Network' -Reason 'the internet is not reachable from this network'
        Add-WOTip 'The internet was not reachable, so downloads, updates and the network measurements were skipped. A captive portal will do this.'
    }
}

function Test-WOClockSkew {
    <#
        A wrong clock breaks TLS, Windows Update, licence activation and Store
        downloads, and the symptoms never mention the clock.
    #>
    try {
        $r = Invoke-WONative -FilePath 'w32tm.exe' -Arguments @('/query', '/status') -SuccessCodes @(0, 1, -2147481648)
        if ($r.Output -match '(?im)^\s*Last Successful Sync Time:\s*(.+)$') {
            $lastSync = $Matches[1].Trim()
            Write-WOLog ("Time sync: last successful sync {0}" -f $lastSync) -Level DEBUG -Indent 1
        }

        # Comparing against an internet time source is pointless without one,
        # and the stripchart call blocks for its full timeout when offline.
        if (Test-WOBlocked -Capability 'Network') {
            Write-WOLog 'Clock offset not checked: no internet connection.' -Level DEBUG -Indent 1
            return
        }

        # Compare against an internet time source only if we already have a network
        $strip = Invoke-WONative -FilePath 'w32tm.exe' -Arguments @('/stripchart', '/computer:time.windows.com', '/samples:1', '/dataonly') -TimeoutSeconds 20 -SuccessCodes @(0, 1, -2147481648)
        if ($strip.Output -match '([+-]?\d+\.\d+)s') {
            $offset = [double]$Matches[1]
            $abs = [Math]::Abs($offset)
            if ($abs -gt 60) {
                Write-WOLog ("System clock is off by {0:N1} seconds." -f $offset) -Level WARN -Indent 1
                Add-WOFinding -Title ("System clock is {0:N0} seconds out" -f $abs) -Severity 'Medium' -Category 'System' `
                              -Detail 'A skewed clock breaks HTTPS, Windows Update, activation and Store downloads.' `
                              -Remedy 'Resync: w32tm /resync /force'
                # The one thing preflight changes. Routed through the same gate
                # as every other mutation so that it is counted, simulated and
                # recorded rather than being a quiet exception to the rule.
                if (Assert-WOCanMutate 'resynchronise the system clock (w32tm /resync /force)') {
                    Invoke-WONative -FilePath 'w32tm.exe' -Arguments @('/resync', '/force') -SuccessCodes @(0, 1, -2147481648) | Out-Null
                    Write-WOLog 'Time resync requested.' -Level INFO -Indent 1
                }
            } else {
                Write-WOLog ("Clock offset: {0:N2} s - fine." -f $offset) -Level DEBUG -Indent 1
            }
        }
    } catch {
        Write-WOLog 'Time service could not be queried.' -Level DEBUG -Indent 1
    }
}
