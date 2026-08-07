# ============================================================================
#  80-Performance.ps1  -  Power plan, memory, visual effects, page file, GPU
# ============================================================================

function Invoke-WOPerformance {
    Write-WOSection 'PERFORMANCE' 'Power plan, memory management, visual effects and responsiveness'

    Invoke-WOAction -Name 'Optimising the power plan' -Key 'PerfPowerPlan' -Category 'Performance' -Script {
        Set-WOPowerPlan
    }

    Invoke-WOAction -Name 'Configuring advanced power settings' -Key 'PerfAdvancedPower' -Category 'Performance' -MinProfile 'Balanced' -Script {
        Set-WOAdvancedPower
    }

    Invoke-WOAction -Name 'Evaluating Fast Startup' -Key 'PerfFastStartup' -Category 'Performance' -Script {
        Set-WOFastStartup
    }

    Invoke-WOAction -Name 'Checking the page file' -Key 'PerfPageFile' -Category 'Performance' -Script {
        Test-WOPageFile
    }

    Invoke-WOAction -Name 'Memory management settings' -Key 'PerfMemory' -Category 'Performance' -MinProfile 'Balanced' -Script {
        Set-WOMemoryManagement
    }

    Invoke-WOAction -Name 'Prioritising foreground programs in processor scheduling' -Key 'PerfScheduling' -Category 'Performance' -MinProfile 'Balanced' -Script {
        Set-WOProcessorScheduling
    }

    Invoke-WOAction -Name 'Balancing visual effects' -Key 'PerfVisualEffects' -Category 'Performance' -MinProfile 'Balanced' -Script {
        Set-WOVisualEffects
    }

    Invoke-WOAction -Name 'Configuring Game Mode and Game DVR' -Key 'PerfGameSettings' -Category 'Performance' -MinProfile 'Balanced' -Script {
        Set-WOGameSettings
    }

    Invoke-WOAction -Name 'Checking hardware-accelerated GPU scheduling' -Key 'PerfGpuScheduling' -Category 'Performance' -MinProfile 'Balanced' -Script {
        Set-WOGpuScheduling
    }

    Invoke-WOAction -Name 'Reducing menu and animation delays' -Key 'PerfUiResponsiveness' -Category 'Performance' -MinProfile 'Balanced' -Script {
        Set-WOUiResponsiveness
    }

    Invoke-WOAction -Name 'Trimming standby working sets' -Key 'PerfWorkingSets' -Category 'Performance' -Script {
        Clear-WOWorkingSets
    }

    Invoke-WOAction -Name 'Disabling hibernation' -Key 'PerfHibernation' -Category 'Performance' -MinProfile 'Balanced' -Script {
        if (-not $Global:WO.DisableHibernation) {
            Write-WOLog 'Skipped: -DisableHibernation was not supplied.' -Level SKIP -Indent 1
            return
        }
        Disable-WOHibernation
    }

    Invoke-WOAction -Name 'Summarising resource usage' -Key 'PerfResourceUsage' -Category 'Performance' -Script {
        Show-WOResourceUsage
    }
}

# ---------------------------------------------------------------------------

function Set-WOPowerPlan {
    $isLaptop = $Global:WO.SystemInfo -and $Global:WO.SystemInfo.IsLaptop

    if ($isLaptop -and -not (Test-WOProfileAllows 'Aggressive')) {
        Write-WOLog 'Laptop: the Balanced power plan is preserved (the right choice for battery life).' -Level INFO -Indent 1
        Write-WOLog 'Use -Mode Aggressive if you want maximum performance instead.' -Level DEBUG -Indent 1

        # Even on a laptop, do not leave it stuck on Power Saver
        $r = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/getactivescheme')
        if ($r.Output -match 'Power Saver') {
            if (Assert-WOCanMutate 'switch the power plan from Power Saver to Balanced') {
                Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/setactive', '381b4222-f694-41f0-9685-ff5bb260df2e') | Out-Null
                Add-WOJournalEntry -Kind 'power' -Target 'scheme' -Name 'active' -OldValue '/setactive scheme_max' -NewValue 'balanced' -Undo 'restore'
                Write-WOLog 'Switched from Power Saver to Balanced.' -Level INFO -Indent 1
            }
        }
        return
    }

    if (-not (Assert-WOCanMutate 'switch to a high-performance power plan')) { return }

    # The Ultimate Performance plan is hidden and must be duplicated first
    $ultimateGuid = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    $dup = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('-duplicatescheme', $ultimateGuid) -SuccessCodes @(0, 1)

    $target = $null
    $targetName = ''

    $list = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/list')
    if ($list.Output -match '(?im)^\s*Power Scheme GUID:\s*([0-9a-f\-]+)\s*\(Ultimate Performance\)') {
        $target = $Matches[1]; $targetName = 'Ultimate Performance'
    }
    elseif ($dup.Output -match '([0-9a-f]{8}-[0-9a-f\-]+)') {
        $target = $Matches[1]; $targetName = 'Ultimate Performance'
    }
    else {
        $target = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'; $targetName = 'High Performance'
    }

    # Record the current scheme so rollback can restore it
    $currentGuid = ''
    $cur = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/getactivescheme')
    if ($cur.Output -match 'Power Scheme GUID:\s*([0-9a-f\-]+)') { $currentGuid = $Matches[1] }

    $r = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/setactive', $target) -SuccessCodes @(0, 1)
    if ($r.Success) {
        if ($currentGuid) {
            Add-WOJournalEntry -Kind 'power' -Target 'scheme' -Name 'active' -OldValue "/setactive $currentGuid" -NewValue $target -Undo 'restore'
        }
        Write-WOLog ("Active power plan: {0}" -f $targetName) -Level INFO -Indent 1
    } else {
        Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/setactive', 'scheme_min') | Out-Null
        Write-WOLog 'High Performance plan activated.' -Level INFO -Indent 1
    }

    if (-not $isLaptop) {
        Add-WOTip 'A high-performance power plan increases electricity use. Return to Balanced with: powercfg /setactive scheme_balanced'
    }
}

function Set-WOAdvancedPower {
    if (-not (Assert-WOCanMutate 'apply advanced power settings (disk timeout, USB suspend, PCIe ASPM)')) { return }

    # Hard disk timeout: unnecessary on an SSD, a wake-up delay on an HDD
    Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/setacvalueindex', 'scheme_current', 'sub_disk', 'disktimeoutsecs', '0') | Out-Null

    # USB selective suspend: the leading cause of external drives disconnecting
    Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/setacvalueindex', 'scheme_current', '2a737441-1930-4402-8d77-b2bebba308a3', '48e6b7a6-50f5-4782-a5d4-53bb8f07e226', '0') | Out-Null

    # PCIe link state power management: off is more stable, on uses less power
    if (-not ($Global:WO.SystemInfo -and $Global:WO.SystemInfo.IsLaptop)) {
        Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/setacvalueindex', 'scheme_current', 'sub_pciexpress', 'ASPM', '0') | Out-Null
        Write-WOLog 'PCIe power management disabled (desktop, for stability).' -Level INFO -Indent 1
        Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/setacvalueindex', 'scheme_current', 'sub_processor', 'PROCTHROTTLEMIN', '5') | Out-Null
    }

    Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/setactive', 'scheme_current') | Out-Null
    Add-WOJournalEntry -Kind 'power' -Target 'advanced' -Name 'settings' -Undo 'none' `
                       -Note 'disk timeout, USB selective suspend and PCIe ASPM changed on the active scheme'
    Write-WOLog 'Disk timeout and USB selective suspend disabled.' -Level INFO -Indent 1
}

function Set-WOFastStartup {
    <#
        Fast Startup turns shutdown into a form of hibernation.
        Upside: the machine boots faster.
        Downsides:
        - "Shut down" is no longer a real restart, so driver problems accumulate
        - On a dual-boot system NTFS partitions are left locked
        - It is a frequent cause of odd behaviour after updates
        On an SSD the time saved is small enough not to be worth it.
    #>
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
    $cur = (Get-ItemProperty -LiteralPath $key -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled

    $sysLetter = $env:SystemDrive.TrimEnd(':')
    $sysVol = $null
    if ($Global:WO.DiskInventory) {
        $sysVol = $Global:WO.DiskInventory | Where-Object { $_.Letter -eq $sysLetter } | Select-Object -First 1
    }
    $isSsd = $sysVol -and $sysVol.MediaType -match 'SSD|SCM'

    if ($cur -eq 0) {
        Write-WOLog 'Fast Startup is already off.' -Level INFO -Indent 1
        return
    }

    if ($isSsd -and (Test-WOProfileAllows 'Balanced')) {
        Set-WORegistryValue -Path $key -Name 'HiberbootEnabled' -Value 0 -Description 'Fast Startup disabled (SSD - negligible benefit, better stability)'
        Add-WOTip 'Fast Startup was disabled, so "Shut down" now performs a genuine clean shutdown. Boot may take a second or two longer.'
    } else {
        Write-WOLog 'Fast Startup left enabled (worthwhile on an HDD system).' -Level INFO -Indent 1
    }
}

function Test-WOPageFile {
    $pf = Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue
    $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
    $ramGB = if ($cs) { [Math]::Round($cs.TotalPhysicalMemory / 1GB, 1) } else { 0 }

    if ($cs -and $cs.AutomaticManagedPagefile) {
        Write-WOLog ("The page file is managed automatically by Windows (RAM: {0} GB) - the recommended setting." -f $ramGB) -Level INFO -Indent 1
    } elseif ($pf) {
        foreach ($p in $pf) {
            Write-WOLog ("Page file: {0} - {1} MB allocated, peak use {2} MB" -f $p.Name, $p.AllocatedBaseSize, $p.PeakUsage) -Level INFO -Indent 1

            if ($p.AllocatedBaseSize -lt 1024 -and $ramGB -lt 16) {
                Add-WOFinding -Title 'The page file is very small' -Severity 'Medium' -Category 'Performance' `
                              -Detail "$($p.AllocatedBaseSize) MB with $ramGB GB of RAM." `
                              -Remedy 'Let Windows manage the page file automatically, or set it to at least 4 GB.'
            }
            if ($p.PeakUsage -gt ($p.AllocatedBaseSize * 0.9)) {
                Add-WOTip 'Page file peak usage exceeded 90% of its allocation. More RAM would help this machine.'
            }

            # Is the page file on a different, slower disk than Windows?
            $pfLetter = ($p.Name -split ':')[0]
            if ($Global:WO.DiskInventory) {
                $pfVol = $Global:WO.DiskInventory | Where-Object { $_.Letter -eq $pfLetter } | Select-Object -First 1
                if ($pfVol -and $pfVol.MediaType -match 'HDD') {
                    Add-WOFinding -Title "The page file is on an HDD ($pfLetter`:)" -Severity 'Low' -Category 'Performance' `
                                  -Detail 'Paging to a mechanical disk is dramatically slower than to an SSD.' `
                                  -Remedy 'Move the page file to the SSD in System Properties > Advanced > Performance > Virtual memory.'
                }
            }
        }
    } else {
        Write-WOLog 'No page file is configured.' -Level WARN -Indent 1
        Add-WOFinding -Title 'No page file is configured' -Severity 'Medium' -Category 'Performance' `
                      -Detail 'Some applications require one, and Windows cannot write a memory dump without it.' `
                      -Remedy 'Let Windows manage the page file automatically.'
    }

    # Clearing the page file at shutdown: a small security gain, a large delay
    $clear = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' -Name 'ClearPageFileAtShutdown' -ErrorAction SilentlyContinue).ClearPageFileAtShutdown
    if ($clear -eq 1) {
        Set-WORegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' -Name 'ClearPageFileAtShutdown' -Value 0 -Description 'Page file clearing at shutdown disabled (shutdown becomes much quicker)'
    }
}

function Set-WOMemoryManagement {
    $mm = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
    $ramGB = 0
    if ($Global:WO.SystemInfo) { $ramGB = [Math]::Round($Global:WO.SystemInfo.RAMBytes / 1GB, 0) }

    # Keeping kernel and driver code out of the page file improves latency on
    # a machine with 16 GB or more. On a machine with less it is HARMFUL.
    if ($ramGB -ge 16) {
        Set-WORegistryValue -Path $mm -Name 'DisablePagingExecutive' -Value 1 -Description "Kernel code kept in memory ($ramGB GB of RAM)"
    } else {
        Write-WOLog ("{0} GB of RAM: kernel paging left at the default (the correct behaviour)." -f $ramGB) -Level INFO -Indent 1
        Set-WORegistryValue -Path $mm -Name 'DisablePagingExecutive' -Value 0 -Description 'Kernel paging left at the default'
    }

    # Large system cache: useful on a file server, harmful on a desktop
    Set-WORegistryValue -Path $mm -Name 'LargeSystemCache' -Value 0 -Description 'Large system cache off (correct for a desktop)'

    Write-WOLog ("Memory: {0} GB total, {1} free" -f $ramGB, (Format-WOBytes $Global:WO.SystemInfo.FreeRAMBytes)) -Level INFO -Indent 1

    if ($ramGB -le 8) {
        Add-WOTip "This machine has $ramGB GB of RAM. For Windows 11, 16 GB makes a noticeable difference."
    }
}

function Set-WOProcessorScheduling {
    # 0x26 (38) = favour foreground programs (correct for a desktop)
    # 0x18 (24) = favour background services (correct for a server)
    Set-WORegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' -Name 'Win32PrioritySeparation' -Value 0x26 -Description 'Processor scheduling favours foreground programs'
}

function Set-WOVisualEffects {
    <#
        The "best performance" option turns everything off and makes Windows 11
        look broken. This is a deliberate middle setting: what costs real time
        is disabled, what makes the desktop legible is kept.
    #>
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' -Name 'VisualFXSetting' -Value 3 -Description 'Visual effects: custom'

    # UserPreferencesMask is a bit mask. This value reduces animations while
    # keeping font smoothing (ClearType) and thumbnails.
    $mask = [byte[]](0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00)
    Set-WOUserRegistryValue -SubPath 'Control Panel\Desktop' -Name 'UserPreferencesMask' -Value $mask -Type Binary -Description 'Window animations reduced'

    Set-WOUserRegistryValue -SubPath 'Control Panel\Desktop\WindowMetrics' -Name 'MinAnimate' -Value '0' -Type String -Description 'Minimise/maximise animation disabled'
    $adv = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    Set-WOUserRegistryValue -SubPath $adv -Name 'TaskbarAnimations'  -Value 0 -Description 'Taskbar animations disabled'
    Set-WOUserRegistryValue -SubPath $adv -Name 'ListviewAlphaSelect' -Value 1 -Description 'Translucent selection kept'
    Set-WOUserRegistryValue -SubPath $adv -Name 'ListviewShadow'      -Value 1 -Description 'Icon label shadows kept'
    Set-WOUserRegistryValue -SubPath $adv -Name 'IconsOnly'           -Value 0 -Description 'Thumbnail previews kept'

    # ClearType must stay on, or text looks blurred
    Set-WOUserRegistryValue -SubPath 'Control Panel\Desktop' -Name 'FontSmoothing'     -Value '2' -Type String -Description 'ClearType on'
    Set-WOUserRegistryValue -SubPath 'Control Panel\Desktop' -Name 'FontSmoothingType' -Value 2 -Description 'ClearType type'

    # Transparency: a visible win on machines with weak graphics
    if (Test-WOProfileAllows 'Aggressive') {
        Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'EnableTransparency' -Value 0 -Description 'Transparency effects disabled'
    }

    Add-WOTip 'Visual effect changes take full effect after signing out and back in.'
}

function Set-WOGameSettings {
    # Game Mode should stay on; it throttles background work during play
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\GameBar' -Name 'AutoGameModeEnabled' -Value 1 -Description 'Game Mode on'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\GameBar' -Name 'AllowAutoGameMode'   -Value 1 -Description 'Automatic Game Mode on'

    # Game DVR background recording costs performance continuously
    Set-WOUserRegistryValue -SubPath 'System\GameConfigStore' -Name 'GameDVR_Enabled' -Value 0 -Description 'Game DVR background recording disabled'
    Set-WOUserRegistryValue -SubPath 'System\GameConfigStore' -Name 'GameDVR_FSEBehaviorMode' -Value 2 -Description 'Fullscreen optimisation behaviour'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' -Name 'AllowGameDVR' -Value 0 -Description 'Game DVR disabled by policy'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\GameDVR' -Name 'AppCaptureEnabled' -Value 0 -Description 'App capture disabled'
}

function Set-WOGpuScheduling {
    # Hardware-accelerated GPU scheduling reduces latency on supported GPUs.
    # Value 2 = on. Ignored where the driver does not support it.
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'
    $supported = (Get-ItemProperty -LiteralPath $key -Name 'HwSchMode' -ErrorAction SilentlyContinue)

    if ($null -ne $supported) {
        # Only ask for a restart when the value actually moves. Setting it to
        # the value it already holds demanded a reboot on every single run.
        if ([int]$supported.HwSchMode -ne 2) {
            Set-WORegistryValue -Path $key -Name 'HwSchMode' -Value 2 -Description 'Hardware-accelerated GPU scheduling enabled'
            $Global:WO.RebootRequired = $true
        } else {
            Write-WOLog 'Hardware-accelerated GPU scheduling is already enabled.' -Level INFO -Indent 1
        }
    } else {
        Write-WOLog 'Hardware-accelerated GPU scheduling is not supported on this system.' -Level INFO -Indent 1
    }

    # TDR timeout: reduces display driver resets under heavy GPU load
    Set-WORegistryValue -Path $key -Name 'TdrDelay' -Value 10 -Description 'GPU response timeout set to 10 s'

    # Multi-Plane Overlay: a well-documented cause of flickering and black
    # screens on several driver generations. Only touched when asked for.
    if (Test-WOProfileAllows 'Aggressive') {
        $mpo = (Get-ItemProperty -LiteralPath $key -Name 'OverlayTestMode' -ErrorAction SilentlyContinue).OverlayTestMode
        if ($mpo -ne 5) {
            Add-WOTip 'If you see screen flickering or brief black screens, disabling Multi-Plane Overlay often fixes it: set OverlayTestMode (DWORD) to 5 under HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers, then restart. This tool does not set it automatically because it costs a little performance.'
        }
    }
}

function Set-WOUiResponsiveness {
    Set-WOUserRegistryValue -SubPath 'Control Panel\Desktop' -Name 'MenuShowDelay' -Value '20' -Type String -Description 'Menu open delay: 400 ms -> 20 ms'
    Set-WOUserRegistryValue -SubPath 'Control Panel\Desktop' -Name 'AutoEndTasks'  -Value '1' -Type String -Description 'Unresponsive apps closed automatically at shutdown'
    Set-WOUserRegistryValue -SubPath 'Control Panel\Mouse'   -Name 'MouseHoverTime' -Value '20' -Type String -Description 'Mouse hover delay reduced'

    $adv = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    Set-WOUserRegistryValue -SubPath $adv -Name 'NoNetCrawling'  -Value 1 -Description 'Automatic network drive scanning disabled'
    Set-WOUserRegistryValue -SubPath $adv -Name 'SeparateProcess' -Value 1 -Description 'Explorer windows run in separate processes'
}

function Clear-WOWorkingSets {
    <#
        Trims the working set of running processes. Windows already does this
        when it needs to; the point here is to tidy up bloated background
        processes after a long uptime.
    #>
    $sig = @'
using System;
using System.Runtime.InteropServices;
public class WOMem {
    [DllImport("psapi.dll")] public static extern int EmptyWorkingSet(IntPtr hProcess);
}
'@
    try {
        if (-not ('WOMem' -as [type])) {
            Add-Type -TypeDefinition $sig -ErrorAction Stop
        }
    } catch {
        Write-WOLog 'The memory trimming API could not be loaded; skipped.' -Level DEBUG -Indent 1
        return
    }

    if (-not (Assert-WOCanMutate 'trim the working sets of running processes')) { return }

    $before = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB
    $skip = @('System', 'Idle', 'Registry', 'Memory Compression', 'csrss', 'wininit', 'services', 'lsass', 'smss')
    $count = 0

    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        if ($skip -contains $p.ProcessName) { continue }
        if ($p.WorkingSet64 -lt 20MB) { continue }
        try {
            $null = [WOMem]::EmptyWorkingSet($p.Handle)
            $count++
        } catch { }
    }

    Start-Sleep -Milliseconds 800
    $after = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB
    $gain = $after - $before

    Write-WOLog ("Trimmed the working set of {0} processes. Free memory changed by {1}." -f $count, (Format-WOBytes $gain)) -Level INFO -Indent 1
    Write-WOLog 'Note: this is a temporary effect; Windows manages memory efficiently on its own.' -Level DEBUG -Indent 1
}

function Disable-WOHibernation {
    $hiberfil = "$env:SystemDrive\hiberfil.sys"
    $size = 0
    if (Test-Path -LiteralPath $hiberfil) {
        try { $size = (Get-Item -LiteralPath $hiberfil -Force).Length } catch { }
    }

    if (-not (Assert-WOCanMutate ("disable hibernation and delete hiberfil.sys ({0})" -f (Format-WOBytes $size)))) { return }

    $r = Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/hibernate', 'off') -SuccessCodes @(0, 1)
    if ($r.Success) {
        $Global:WO.Freed += $size
        Add-WOJournalEntry -Kind 'power' -Target 'hibernate' -Name 'state' -OldValue '/hibernate on' -NewValue 'off' -Undo 'restore'
        Write-WOLog ("Hibernation disabled. Reclaimed: {0}" -f (Format-WOBytes $size)) -Level INFO -Indent 1
        Add-WOTip 'Hibernation was disabled, which also turns off Fast Startup. Re-enable with: powercfg /hibernate on'
    }
}

function Show-WOResourceUsage {
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    if ($os) {
        $totalRam = $os.TotalVisibleMemorySize * 1KB
        $freeRam  = $os.FreePhysicalMemory * 1KB
        $usedPct  = [Math]::Round((($totalRam - $freeRam) / $totalRam) * 100, 1)
        Write-WOLog ("Memory in use: {0}%  ({1} of {2})" -f $usedPct, (Format-WOBytes ($totalRam - $freeRam)), (Format-WOBytes $totalRam)) -Level INFO -Indent 1
        if ($usedPct -gt 85) { Add-WOTip "Memory usage is at $usedPct%. Something may be running in the background that you do not need." }
    }

    $top = Get-Process -ErrorAction SilentlyContinue | Sort-Object WorkingSet64 -Descending | Select-Object -First 8
    Write-WOLog 'Largest memory consumers:' -Level INFO -Indent 1
    foreach ($p in $top) {
        Write-WOLog ("{0,-28} {1,10}" -f $p.ProcessName, (Format-WOBytes $p.WorkingSet64)) -Level INFO -Indent 2
    }

    if ($Global:WO.SystemInfo -and $Global:WO.SystemInfo.Uptime) {
        $up = $Global:WO.SystemInfo.Uptime
        Write-WOLog ("System uptime: {0} days {1} hours" -f $up.Days, $up.Hours) -Level INFO -Indent 1
        if ($up.Days -gt 7) {
            Add-WOTip "This machine has been up for $($up.Days) days. A weekly restart clears accumulated memory leaks."
        }
    }
}
