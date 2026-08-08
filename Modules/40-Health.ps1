# ============================================================================
#  40-Health.ps1  -  System integrity and health
#  DISM component store analysis and repair, SFC, WMI repository, WinRE state
#  and the power/battery reports.
# ============================================================================

#  $Script:WOStoreCorrupt is deliberately three-valued and is reset here:
#      $false -> a scan ran and found the component store clean
#      $true  -> a scan ran and found corruption
#      $null  -> no scan ran at all (preflight block, policy override, -Only)
#  RestoreHealth reads all three, so a stale value left over from an earlier
#  Invoke-WOHealth in the same process must not leak into this one.
$Script:WOStoreCorrupt = $null

function Invoke-WOHealth {
    Write-WOSection 'SYSTEM HEALTH' 'Component store, system files and servicing'

    $Script:WOStoreCorrupt = $null

    if ($Global:WO.SkipHealthScan) {
        Write-WOLog 'Health scans skipped with -SkipHealthScan.' -Level SKIP
        Add-WOResult -Name 'Health scans' -Category 'Health' -Status 'Skipped' -Detail 'Disabled by parameter'
        return
    }

    Invoke-WOAction -Name 'Analysing the component store (WinSxS)' -Key 'HealthStoreAnalyse' -Category 'Health' -Requires 'HeavyDisk', 'Reboot' -Script {
        Get-WOComponentStoreAnalysis
    }

    Invoke-WOAction -Name 'DISM: checking component store health' -Key 'HealthCheckHealth' -Category 'Health' -Requires 'HeavyCpu', 'Reboot' -Script {
        $state = Get-WOImageHealthState -Scan:$false -TimeoutSeconds 900
        switch ($state) {
            'Healthy' {
                Write-WOLog 'No component store corruption detected.' -Level INFO -Indent 1
                $Script:WOStoreCorrupt = $false
            }
            'Unknown' {
                Write-WOLog 'Component store health could not be determined from the DISM output.' -Level WARN -Indent 1
                $Script:WOStoreCorrupt = $null
            }
            default {
                Write-WOLog ("Component store reports '{0}' - a detailed scan will follow." -f $state) -Level WARN -Indent 1
                $Script:WOStoreCorrupt = $true
            }
        }
    }

    Invoke-WOAction -Name 'DISM: ScanHealth (detailed corruption scan)' -Key 'HealthScanHealth' -Category 'Health' -MinProfile 'Balanced' -Requires 'HeavyCpu', 'Reboot' -Script {
        # The detailed scan overrules CheckHealth in BOTH directions. CheckHealth
        # only reports flags left behind by earlier servicing operations, so a
        # stale flag used to leave the run convinced the store was damaged even
        # after this scan had walked it and found nothing.
        $state = Get-WOImageHealthState -Scan -TimeoutSeconds 3600
        switch ($state) {
            'Healthy' {
                Write-WOLog 'The detailed scan found no corruption.' -Level INFO -Indent 1
                $Script:WOStoreCorrupt = $false
            }
            'Unknown' {
                Write-WOLog 'The detailed scan produced no recognisable verdict.' -Level WARN -Indent 1
            }
            'NonRepairable' {
                Write-WOLog 'The component store is corrupt and DISM reports it as NOT repairable in place.' -Level ERR -Indent 1
                $Script:WOStoreCorrupt = $true
                Add-WOFinding -Title 'The component store is corrupt and not repairable in place' -Severity 'High' -Category 'Health' `
                              -Detail 'DISM reports the image health state as NonRepairable.' `
                              -Remedy 'Repair from a matching Windows ISO: dism /Online /Cleanup-Image /RestoreHealth /Source:wim:D:\sources\install.wim:1 /LimitAccess - or run an in-place upgrade.'
            }
            default {
                Write-WOLog 'Repairable corruption found - RestoreHealth will run.' -Level WARN -Indent 1
                $Script:WOStoreCorrupt = $true
            }
        }
    }

    Invoke-WOAction -Name 'DISM: RestoreHealth (repair damaged components)' -Key 'HealthRestoreHealth' -Category 'Health' -Requires 'HeavyCpu', 'Reboot' -Script {
        # Repair only what is known to be broken.
        #
        # This condition used to read "-not $corrupt -and rank -lt 2", which is
        # never true on Balanced - the default profile - so a full RestoreHealth
        # (up to an hour of CPU and disk, and it rewrites component store files)
        # ran on every single standard maintenance pass whether or not the scans
        # above had found anything at all to repair.
        if ($Script:WOStoreCorrupt -eq $false) {
            Write-WOLog 'The scans found no corruption, so there is nothing to repair.' -Level INFO -Indent 1
            return
        }
        if ($null -eq $Script:WOStoreCorrupt) {
            # Nothing was ever scanned, so nothing is known to be wrong. Only the
            # Aggressive profile repairs on that basis.
            if (-not (Test-WOProfileAllows 'Aggressive')) {
                Write-WOLog 'Component store health was never checked (scan skipped or blocked), so nothing is known to repair.' -Level SKIP -Indent 1
                Write-WOLog 'Use -Mode Aggressive to run the repair unconditionally.' -Level DEBUG -Indent 1
                return
            }
            Write-WOLog 'Component store health is unknown; the Aggressive profile repairs anyway.' -Level WARN -Indent 1
        }
        if (-not (Assert-WOCanMutate 'run DISM /RestoreHealth (rewrites damaged component store files)')) { return }
        $r = Invoke-WONative -FilePath 'dism.exe' -Arguments @('/Online', '/Cleanup-Image', '/RestoreHealth') -Stream -TimeoutSeconds 3600
        if ($r.Success) {
            Write-WOLog 'Repair completed.' -Level INFO -Indent 1
        } else {
            Write-WOLog 'Repair could not complete. It may need internet access or Windows Update.' -Level WARN -Indent 1
            Add-WOTip 'DISM /RestoreHealth failed. With a Windows ISO mounted: dism /Online /Cleanup-Image /RestoreHealth /Source:wim:D:\sources\install.wim:1 /LimitAccess'
        }
    }

    Invoke-WOAction -Name 'SFC: verifying protected system files' -Key 'HealthSfc' -Category 'Health' -Requires 'HeavyCpu', 'Reboot' -Script {
        Invoke-WOSfcScan
    }

    Invoke-WOAction -Name 'Cleaning the component store (removing superseded versions)' -Key 'HealthComponentCleanup' -Category 'Health' -Requires 'HeavyDisk', 'Reboot' -Script {
        $dismArgs = @('/Online', '/Cleanup-Image', '/StartComponentCleanup')
        $resetBase = Test-WOProfileAllows 'Aggressive'
        if ($resetBase) { $dismArgs += '/ResetBase' }

        # /ResetBase is one of the few genuinely irreversible things this tool
        # can do. It must never happen because the body of a simulated step was
        # allowed to run, so the gate comes before the command, not after it.
        if (-not (Assert-WOCanMutate ("run DISM {0}" -f ($dismArgs -join ' ')))) { return }

        if ($resetBase) {
            Write-WOLog 'ResetBase enabled: installed updates will become UNINSTALLABLE.' -Level WARN -Indent 1
            Add-WOTip 'DISM /ResetBase ran: installed updates can no longer be removed, but a significant amount of disk space was reclaimed.'
        }
        $r = Invoke-WONative -FilePath 'dism.exe' -Arguments $dismArgs -Stream -TimeoutSeconds 3600
        if ($r.Success) { Write-WOLog 'Component store clean-up finished.' -Level INFO -Indent 1 }
    }

    Invoke-WOAction -Name 'Checking WMI repository consistency' -Key 'HealthWmi' -Category 'Health' -MinProfile 'Balanced' -Script {
        $r = Invoke-WONative -FilePath 'winmgmt.exe' -Arguments @('/verifyrepository') -SuccessCodes @(0, 1)
        if ($r.Output -match 'consistent') {
            Write-WOLog 'WMI repository is consistent.' -Level INFO -Indent 1
        } else {
            Write-WOLog 'WMI repository may be inconsistent.' -Level WARN -Indent 1
            Add-WOFinding -Title 'WMI repository appears inconsistent' -Severity 'Medium' -Category 'Health' `
                          -Detail 'Many management and monitoring tools depend on WMI.' `
                          -Remedy 'Back up first, then: winmgmt /salvagerepository'
        }
    }

    Invoke-WOAction -Name 'Windows Recovery Environment (WinRE) state' -Key 'HealthWinRe' -Category 'Health' -Script {
        Test-WOWinRE
    }

    Invoke-WOAction -Name 'Backup and recovery readiness' -Key 'HealthBackup' -Category 'Health' -Script {
        Test-WOBackupReadiness
    }

    Invoke-WOAction -Name 'Disabling reserved storage' -Key 'HealthReservedStorage' -Category 'Health' -MinProfile 'Aggressive' `
        -AskUser -Warning 'Frees the ~7 GB Windows reserves for updates; future updates may struggle when the disk is full.' -Script {
        if (-not (Assert-WOCanMutate 'disable reserved storage (dism /Set-ReservedStorageState /State:Disabled)')) { return }
        $r = Invoke-WONative -FilePath 'dism.exe' -Arguments @('/Online', '/Set-ReservedStorageState', '/State:Disabled')
        if ($r.Success) {
            Add-WOJournalEntry -Kind 'feature' -Target 'ReservedStorage' -Name 'State' -OldValue 'Enabled' -NewValue 'Disabled' -Undo 'custom' `
                               -Note 're-enable with: dism /Online /Set-ReservedStorageState /State:Enabled'
            Write-WOLog 'Reserved storage disabled.' -Level INFO -Indent 1
        }
    }

    Invoke-WOAction -Name 'Generating power efficiency and battery reports' -Key 'HealthPowerReports' -Category 'Health' -MinProfile 'Balanced' -Script {
        New-WOPowerReports
    }
}

# ---------------------------------------------------------------------------

function Get-WOComponentStoreAnalysis {
    $r = Invoke-WONative -FilePath 'dism.exe' -Arguments @('/Online', '/Cleanup-Image', '/AnalyzeComponentStore') -TimeoutSeconds 1800

    $lines = $r.Output -split "`r?`n" | Where-Object { $_ -match ':' -and $_ -notmatch '^Deployment|^Version|^Image Version|^\[' }
    foreach ($l in $lines) {
        $t = $l.Trim()
        if ($t -and $t -notmatch '^The operation') { Write-WOLog $t -Level INFO -Indent 1 }
    }

    if ($r.Output -match 'Component Store Cleanup Recommended\s*:\s*Yes') {
        Write-WOLog 'DISM recommends a component store clean-up.' -Level WARN -Indent 1
    }

    # WinSxS is NOT measured by adding up its files. It is the most expensive
    # directory on the disk to enumerate - a few hundred thousand entries - and
    # because almost every one of them is a hard link into System32, the total
    # it produces is not the space the folder occupies. DISM has just reported
    # the real numbers above; use those and skip the walk entirely.
    if ($r.Output -match 'Actual Size of Component Store\s*:\s*(.+)') {
        Write-WOLog ("Component store actual size (DISM): {0}" -f $Matches[1].Trim()) -Level INFO -Indent 1
    }
    if ($r.Output -match 'Shared with Windows\s*:\s*(.+)') {
        Write-WOLog ("   of which shared with Windows: {0}" -f $Matches[1].Trim()) -Level DEBUG -Indent 1
    }
}

function Get-WOImageHealthState {
    <#
        Runs a component store health check and returns exactly one of
        'Healthy', 'Repairable', 'NonRepairable' or 'Unknown'.

        WHY THIS IS NOT JUST A REGEX
        ----------------------------
        dism.exe writes its verdict in the display language of the installed
        Windows. On a Turkish, German or Polish machine the English phrase
        "no component store corruption" never matches, so the run concluded the
        store was damaged and went on to spend up to an hour in RestoreHealth -
        every single pass, on a perfectly healthy machine.

        dism.exe still performs the scan: it streams progress into the log and it
        runs under a timeout. Only the VERDICT falls back to the DISM PowerShell
        module, whose ImageHealthState is an enum and therefore reads the same in
        every language. That fallback always uses -CheckHealth, even after a full
        scan, because a scan records its result in the component store flags and
        CheckHealth reads those back in seconds rather than scanning again.
    #>
    param([switch]$Scan, [int]$TimeoutSeconds = 900)

    # NOT named $dismArgs: that name is reserved by convention for the calls that
    # CHANGE the component store, and the self test greps for it to prove every
    # one of those is behind Assert-WOCanMutate. CheckHealth and ScanHealth only
    # read, so they must not look like one of those calls.
    $scanArgs = @('/Online', '/Cleanup-Image', $(if ($Scan) { '/ScanHealth' } else { '/CheckHealth' }))
    $r   = Invoke-WONative -FilePath 'dism.exe' -Arguments $scanArgs -Stream -TimeoutSeconds $TimeoutSeconds
    $out = [string]$r.Output

    # Order matters: "not repairable" contains "repairable".
    if ($out -match 'no component store corruption') { return 'Healthy' }
    if ($out -match 'not repairable|non-?repairable') { return 'NonRepairable' }
    if ($out -match 'repairable')                    { return 'Repairable' }

    try {
        if (Get-Command Repair-WindowsImage -ErrorAction SilentlyContinue) {
            $img = Repair-WindowsImage -Online -CheckHealth -ErrorAction Stop
            $state = [string]$img.ImageHealthState
            if ($state) {
                Write-WOLog ("verdict taken from the DISM module rather than the localised text: {0}" -f $state) -Level DEBUG -Indent 1
                return $state
            }
        }
    } catch {
        Write-WOLog ("the DISM module could not report image health: {0}" -f $_.Exception.Message) -Level DEBUG -Indent 1
    }

    return 'Unknown'
}

function Invoke-WOSfcScan {
    if (-not (Assert-WOCanMutate 'run sfc /scannow (repairs protected system files in place)')) { return }

    $r = Invoke-WONative -FilePath 'sfc.exe' -Arguments @('/scannow') -TimeoutSeconds 3600 -SuccessCodes @(0, 1)

    # sfc emits UTF-16; strip the interleaved NULs before matching
    $clean = ($r.Output -replace "`0", '')

    if ($clean -match 'did not find any integrity violations') {
        Write-WOLog 'No integrity violations - system files are healthy.' -Level INFO -Indent 1
    }
    elseif ($clean -match 'found corrupt files and successfully repaired') {
        Write-WOLog 'Corrupt files were found and REPAIRED.' -Level INFO -Indent 1
        $Global:WO.RebootRequired = $true
        Add-WOTip 'SFC repaired damaged system files. A restart is recommended.'
    }
    elseif ($clean -match 'unable to fix') {
        Write-WOLog 'Some corrupt files could NOT be repaired.' -Level ERR -Indent 1
        Add-WOFinding -Title 'SFC could not repair some system files' -Severity 'High' -Category 'Health' `
                      -Detail 'Details are in %WINDIR%\Logs\CBS\CBS.log.' `
                      -Remedy 'Run DISM /RestoreHealth first, then sfc /scannow again.'
    }
    elseif ($clean -match 'pending repair') {
        Write-WOLog 'A repair is pending - a restart is required.' -Level WARN -Indent 1
        $Global:WO.RebootRequired = $true
    }
    else {
        Write-WOLog 'SFC finished (result text could not be parsed; see CBS.log).' -Level INFO -Indent 1
    }
}

function Test-WOWinRE {
    <#
        A disabled or out-of-date recovery environment is invisible until the
        day it is needed. It also carries real security weight: CVE-2024-20666
        was a BitLocker bypass fixed only by updating WinRE itself.
    #>
    # ReAgent.xml first, reagentc.exe only as a fallback.
    #
    # Same trap as the DISM verdict in Get-WOImageHealthState: reagentc writes
    # 'Windows RE status: Enabled' in the display language of the installed
    # Windows, so on a Turkish, German or Polish machine the English phrase never
    # matched and this check reported the recovery environment as DISABLED on
    # every single run - and raised a finding telling the operator to re-enable
    # something that was already on.
    #
    # ReAgent.xml is the configuration reagentc itself reads. <InstallState
    # state="1"/> means enabled, and the element names are not localised.
    $enabled  = $null
    $location = ''

    $reAgent = Join-Path $env:SystemRoot 'System32\Recovery\ReAgent.xml'
    try {
        if (Test-Path -LiteralPath $reAgent) {
            $xml = [xml](Get-Content -LiteralPath $reAgent -Raw -ErrorAction Stop)
            $state = $xml.WindowsRE.InstallState.state
            if ($null -ne $state) { $enabled = ([int]$state -eq 1) }
            $loc = $xml.WindowsRE.WinreLocation.path
            if ($loc) { $location = [string]$loc }
        }
    } catch {
        Write-WOLog ("ReAgent.xml could not be read: {0}" -f $_.Exception.Message) -Level DEBUG -Indent 1
    }

    $r = Invoke-WONative -FilePath 'reagentc.exe' -Arguments @('/info') -SuccessCodes @(0, 1, 2, 3)

    if ($null -eq $enabled) {
        # No usable ReAgent.xml. Fall back to the localised text, which is right
        # on an English image and inconclusive elsewhere.
        $enabled = ($r.Output -match 'Windows RE status:\s*Enabled')
        Write-WOLog 'WinRE state taken from the localised reagentc output; ReAgent.xml was unavailable.' -Level DEBUG -Indent 1
    }
    if (-not $location -and $r.Output -match 'Windows RE location:\s*(.+)') { $location = $Matches[1].Trim() }

    if ($enabled) {
        Write-WOLog ("Windows Recovery Environment: enabled ({0})" -f $location) -Level OK -Indent 1
    } else {
        Write-WOLog 'Windows Recovery Environment: DISABLED.' -Level WARN -Indent 1
        Add-WOFinding -Title 'Windows Recovery Environment is disabled' -Severity 'Medium' -Category 'Health' `
                      -Detail 'Startup repair, reset and recovery options are unavailable without WinRE.' `
                      -Remedy 'Re-enable it with: reagentc /enable'
        Add-WOTip 'The Windows Recovery Environment is disabled. Re-enable it with: reagentc /enable'
    }

    # Recovery partition free space - the usual reason WinRE updates fail
    try {
        $recovery = Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.Type -eq 'Recovery' } | Select-Object -First 1
        if ($recovery) {
            Write-WOLog ("Recovery partition: {0}" -f (Format-WOBytes $recovery.Size)) -Level DEBUG -Indent 1
            if ($recovery.Size -lt 500MB) {
                Add-WOFinding -Title 'The recovery partition is smaller than 500 MB' -Severity 'Low' -Category 'Health' `
                              -Detail 'WinRE security updates commonly fail on undersized recovery partitions.' `
                              -Remedy 'Microsoft publishes a resize procedure (KB5028997).'
            }
        }
    } catch { }
}

function Test-WOBackupReadiness {
    <#
        No amount of optimisation matters as much as having a backup. This is
        purely advisory but it belongs in any honest health report.
    #>
    $signals = @()

    # File History. Checked in every loaded user hive, not just HKCU: this runs
    # elevated, so HKCU belongs to the administrator rather than to whoever set
    # up their backups.
    try {
        foreach ($root in (Get-WOUserHiveRoots)) {
            if (Test-Path -LiteralPath "$root\SOFTWARE\Microsoft\Windows\CurrentVersion\FileHistory") {
                $signals += 'File History configured'
                break
            }
        }
    } catch { }

    # OneDrive known folder backup
    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        if (Test-Path -LiteralPath (Join-Path $profilePath 'OneDrive')) {
            $signals += 'OneDrive folder present'
            break
        }
    }

    # Third-party backup agents
    foreach ($svc in @('wbengine', 'VeeamEndpointBackupSvc', 'AcronisAgent', 'MacriumService', 'BackblazeService')) {
        if (Get-Service -Name $svc -ErrorAction SilentlyContinue) { $signals += "backup service: $svc" }
    }

    # A recent Windows system image
    try {
        $shadows = @(Get-CimInstance Win32_ShadowCopy -ErrorAction SilentlyContinue)
        if ($shadows.Count) { $signals += "$($shadows.Count) shadow copies present" }
    } catch { }

    if ($signals.Count) {
        Write-WOLog ("Backup signals found: {0}" -f (($signals | Sort-Object -Unique) -join ', ')) -Level OK -Indent 1
    } else {
        Write-WOLog 'No backup mechanism of any kind was detected on this machine.' -Level WARN -Indent 1
        Add-WOFinding -Title 'No backup mechanism detected' -Severity 'High' -Category 'Health' `
                      -Detail 'Neither File History, a cloud sync folder, nor a third-party backup agent was found.' `
                      -Remedy 'Set up File History to an external drive, or enable OneDrive folder backup. This matters more than any tuning in this report.'
        Add-WOTip 'No backup was detected on this machine. Everything else in this report is less important than fixing that.'
    }
}

function New-WOPowerReports {
    # Invoke-WOAction runs a step's body in simulation mode as well, so that the
    # writes it WOULD make can be listed. Without this gate, -DryRun ran a 20
    # second powercfg energy trace and left two real HTML files in Reports\ -
    # which breaks the one promise simulation makes.
    if (-not (Assert-WOCanMutate 'generate the powercfg energy and battery reports (writes HTML files into Reports\)')) { return }

    $dir = $Global:WO.ReportDir

    $energy = Join-Path $dir 'power-efficiency.html'
    Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/energy', '/output', "`"$energy`"", '/duration', '20') -TimeoutSeconds 180 -SuccessCodes @(0, 1, 2) | Out-Null
    if (Test-Path -LiteralPath $energy) {
        Write-WOLog ("Power efficiency report: {0}" -f $energy) -Level INFO -Indent 1
        $Global:WO.ExtraReports += $energy
    }

    $sysInfo = $Global:WO.SystemInfo
    if ($sysInfo -and $sysInfo.IsLaptop) {
        $bat = Join-Path $dir 'battery-report.html'
        Invoke-WONative -FilePath 'powercfg.exe' -Arguments @('/batteryreport', '/output', "`"$bat`"") -SuccessCodes @(0, 1) | Out-Null
        if (Test-Path -LiteralPath $bat) {
            Write-WOLog ("Battery health report: {0}" -f $bat) -Level INFO -Indent 1
            $Global:WO.ExtraReports += $bat
        }
    }
}
