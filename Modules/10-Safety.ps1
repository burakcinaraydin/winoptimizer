# ============================================================================
#  10-Safety.ps1  -  Restore point, backups and the safety net
#
#  A restore point that was silently not created is worse than no restore
#  point at all, because it changes the operator's risk calculus. This module
#  therefore VERIFIES that the checkpoint really exists after asking for it.
# ============================================================================

function Invoke-WOSafety {
    Write-WOSection 'SAFETY AND BACKUP' 'Creating a way back before anything is changed'

    Write-WOLog ("Backup folder : {0}" -f $Global:WO.BackupDir) -Level INFO
    Write-WOLog ("Log file      : {0}" -f $Global:WO.LogFile)   -Level INFO
    Write-WOLog ("Change journal: {0}" -f (Join-Path $Global:WO.BackupDir 'change-journal.json')) -Level INFO

    Invoke-WOAction -Name 'Building the hardware profile' -Key 'HardwareProfile' -Category 'Safety' -Script {
        Show-WOHardwareProfile
    }

    # NOTE: pruning old logs, backups and reports used to live here. It now runs
    # at the end of every run from Core\DSOpt.ps1 instead, because a
    # read-only pass that never loads this module still produces files that need
    # pruning. The 'Retention' policy key still controls it.

    # --- Comparison with the previous run -----------------------------------
    if ($Global:WO.Config -and $Global:WO.Config.lastRun.utc) {
        $lr = $Global:WO.Config.lastRun
        try {
            $when = [datetime]::Parse($lr.utc).ToLocalTime()
            $days = [Math]::Round(((Get-Date) - $when).TotalDays, 1)
            Write-WOLog ("Previous run  : {0} ({1} days ago, profile: {2}, reclaimed: {3})" -f `
                    $when.ToString('dd/MM/yyyy HH:mm'), $days, $lr.mode, (Format-WOBytes ([double]$lr.gainBytes))) -Level INFO
            if ($days -gt 45) {
                Add-WOTip "It has been $days days since the last maintenance run. Monthly is about right - option 9 in the menu automates it."
            }
        } catch { }
    } else {
        Write-WOLog 'First run on this machine.' -Level INFO
    }

    Invoke-WOAction -Name 'Snapshotting service and scheduled task state' -Key 'SnapshotServices' -Category 'Safety' -Script {
        if (-not (Assert-WOBackupDir)) { return }
        $svc = Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
               Select-Object Name, DisplayName, StartMode, State
        $svc | Export-Csv -LiteralPath (Join-Path $Global:WO.BackupDir 'services.csv') -NoTypeInformation -Encoding UTF8

        try {
            Get-ScheduledTask -ErrorAction SilentlyContinue |
                Select-Object TaskPath, TaskName, State |
                Export-Csv -LiteralPath (Join-Path $Global:WO.BackupDir 'scheduled-tasks.csv') -NoTypeInformation -Encoding UTF8
        } catch { }

        Write-WOLog ("{0} services and the task list saved as CSV" -f $svc.Count) -Level INFO -Indent 1
    }

    Invoke-WOAction -Name 'Listing startup programs' -Key 'SnapshotStartup' -Category 'Safety' -Script {
        $items = Get-WOStartupItems
        if (Assert-WOBackupDir) {
            $items | Export-Csv -LiteralPath (Join-Path $Global:WO.BackupDir 'startup-items.csv') -NoTypeInformation -Encoding UTF8
        }
        Write-WOLog ("{0} startup entries found" -f $items.Count) -Level INFO -Indent 1
        $Global:WO.StartupItems = $items
    }

    # --- System restore point ----------------------------------------------
    if ($Global:WO.NoRestorePoint) {
        Write-WOLog 'Restore point disabled with -NoRestorePoint.' -Level SKIP
        Add-WOResult -Name 'System restore point' -Category 'Safety' -Status 'Skipped' -Detail 'Disabled by parameter'
        return
    }

    Invoke-WOAction -Name 'Creating a system restore point' -Key 'RestorePoint' -Category 'Safety' -Script {
        New-WOVerifiedRestorePoint
    }
}

function New-WOVerifiedRestorePoint {
    $sysDrive = "$env:SystemDrive\"

    # Server SKUs do not have System Restore at all
    $prod = (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).ProductType
    if ($prod -and $prod -ne 1) {
        Write-WOLog 'Server operating system: System Restore is not available, skipped.' -Level WARN -Indent 1
        $Global:WO.RestorePointCreated = $false
        return
    }

    if ($Global:WO.ContainsKey('VssUsable') -and $Global:WO.VssUsable -eq $false) {
        Write-WOLog 'Volume Shadow Copy is unavailable - a restore point cannot be created.' -Level WARN -Indent 1
        Assert-WORestorePointExpectation -Created $false
        return
    }

    # Creating a checkpoint writes to the shadow storage, resizes it and edits
    # the SystemRestore policy key. All three are real changes, so simulation
    # stops here rather than "simulating" a restore point into existence.
    if (-not (Assert-WOCanMutate 'create a verified system restore point')) {
        $Global:WO.RestorePointCreated = $false
        return
    }

    $before = @()
    try { $before = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue) } catch { }

    # Temporarily lift the 24 hour creation limit
    $srKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    $origFreq = $null
    try {
        if (Test-Path $srKey) {
            $origFreq = (Get-ItemProperty $srKey -Name 'SystemRestorePointCreationFrequency' -ErrorAction SilentlyContinue).SystemRestorePointCreationFrequency
        } else {
            $null = New-Item -Path $srKey -Force
        }
        Set-ItemProperty -Path $srKey -Name 'SystemRestorePointCreationFrequency' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    } catch { }

    $desc = "DSOpt - {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm')
    $created = $false

    try {
        Enable-ComputerRestore -Drive $sysDrive -ErrorAction SilentlyContinue

        # Too small a shadow allocation means points are deleted as fast as they
        # are made; 5% is a sane floor.
        $r = Invoke-WONative -FilePath 'vssadmin.exe' -Arguments @('Resize', 'ShadowStorage', "/For=$env:SystemDrive", "/On=$env:SystemDrive", '/MaxSize=5%')
        if (-not $r.Success) { Write-WOLog 'Could not resize shadow storage (not critical).' -Level DEBUG -Indent 1 }

        Checkpoint-Computer -Description $desc -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop

        # --- VERIFY. Checkpoint-Computer can return without error and still
        #     have created nothing (policy, VSS writer failure, disk space).
        Start-Sleep -Seconds 2
        $after = @()
        try { $after = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue) } catch { }

        $newest = $after | Sort-Object CreationTime -Descending | Select-Object -First 1
        if ($after.Count -gt $before.Count) {
            $created = $true
        } elseif ($newest) {
            try {
                $ct = [Management.ManagementDateTimeConverter]::ToDateTime($newest.CreationTime)
                # 'Windows Optimizer*' too: a point made minutes ago by a copy
                # from before the rename is still one of ours.
                if ($ct -gt (Get-Date).AddMinutes(-10) -and
                    ($newest.Description -like 'DSOpt*' -or $newest.Description -like 'Windows Optimizer*')) { $created = $true }
            } catch { }
        }

        if ($created) {
            Write-WOLog ("Restore point created and VERIFIED: '{0}'" -f $desc) -Level OK -Indent 1
            $Global:WO.RestorePointCreated = $true
            Add-WOTip "If anything goes wrong: run rstrui.exe and pick the '$desc' point."
        } else {
            Write-WOLog 'Checkpoint-Computer reported success but no new restore point exists.' -Level ERR -Indent 1
        }
    } catch {
        Write-WOLog ("Restore point could not be created: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
    } finally {
        try {
            if ($null -ne $origFreq) {
                Set-ItemProperty -Path $srKey -Name 'SystemRestorePointCreationFrequency' -Value $origFreq -Type DWord -Force -ErrorAction SilentlyContinue
            } else {
                Remove-ItemProperty -Path $srKey -Name 'SystemRestorePointCreationFrequency' -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }

    Assert-WORestorePointExpectation -Created $created
}

function Assert-WORestorePointExpectation {
    <#
        When there is no verified restore point, the Aggressive profile is a
        much riskier proposition than the operator thinks. Say so loudly, and
        in interactive mode offer to drop down to Balanced.
    #>
    param([bool]$Created)

    $Global:WO.RestorePointCreated = $Created
    if ($Created) { return }

    Write-WOLog 'NO VERIFIED RESTORE POINT EXISTS FOR THIS RUN.' -Level ERR -Indent 1
    Write-WOLog 'The change journal still records every change, so -Rollback works.' -Level INFO -Indent 1
    Write-WOLog 'What you lose is the coarse "put the whole machine back" option.' -Level INFO -Indent 1

    Add-WOFinding -Title 'System restore point could not be created' -Severity 'High' -Category 'Safety' `
                  -Detail 'System Protection may be off, VSS may be disabled, or the drive may be too full.' `
                  -Remedy 'Enable System Protection: SystemPropertiesProtection.exe -> Configure -> Turn on system protection'

    if ($Global:WO.Mode -eq 'Aggressive' -and -not $Global:WO.Silent -and -not $Global:WO.DryRun) {
        Write-Host ''
        Write-Host '   The Aggressive profile makes changes that are hard to undo' -ForegroundColor Yellow
        Write-Host '   (component store ResetBase, Windows.old removal) and there is' -ForegroundColor Yellow
        Write-Host '   no restore point to fall back on.' -ForegroundColor Yellow
        Write-Host ''
        if (Confirm-WOAction 'Drop to the Balanced profile for this run?' -DefaultYes) {
            $Global:WO.Mode = 'Balanced'
            Write-WOLog 'Profile lowered to Balanced because no restore point exists.' -Level OK -Indent 1
        } else {
            Write-WOLog 'Continuing on the Aggressive profile without a restore point, at your request.' -Level WARN -Indent 1
        }
    } elseif ($Global:WO.Mode -eq 'Aggressive' -and $Global:WO.Silent) {
        $Global:WO.Mode = 'Balanced'
        Write-WOLog 'Silent mode: profile automatically lowered to Balanced (no restore point).' -Level WARN -Indent 1
        Add-WOTip 'A scheduled Aggressive run was downgraded to Balanced because no restore point could be created.'
    }
}

function Get-WOStartupItems {
    <#
        Every autostart entry on the machine: the two machine-wide Run keys, the
        per-user Run keys in EVERY loaded hive, and the Startup folder of every
        user profile plus the common one.

        The per-user half used to be HKCU and %APPDATA% only. This tool runs
        elevated, so HKCU is the ADMINISTRATOR'S hive and %APPDATA% is the
        administrator's profile - on a normal machine, not the person who is
        actually logged in. A program that added itself to the real user's Run
        key was therefore invisible here, which matters twice over: this list is
        the Safety snapshot, and it is also the 'startup' half of the inventory
        that drift detection compares between runs. "New startup entries" is one
        of the clearest signals that unwanted software has arrived, and it was
        being looked for in the wrong place.
    #>
    $result = @()

    $machineKeys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    )
    $userSubKeys = @(
        'SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
        'SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'
    )

    $runKeys = @($machineKeys)
    foreach ($root in (Get-WOUserHiveRoots)) {
        foreach ($sub in $userSubKeys) { $runKeys += "$root\$sub" }
    }

    foreach ($k in $runKeys) {
        if (-not (Test-Path -LiteralPath $k)) { continue }
        $p = Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        foreach ($prop in $p.PSObject.Properties) {
            if ($prop.Name -like 'PS*') { continue }
            $result += [pscustomobject]@{
                Source  = $k
                Name    = $prop.Name
                Command = $prop.Value
                State   = 'Enabled'
            }
        }
    }

    $folders = @("$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Startup")
    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        $folders += "$profilePath\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup"
    }

    foreach ($f in ($folders | Sort-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        Get-ChildItem -LiteralPath $f -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
            $result += [pscustomobject]@{ Source = 'Startup folder'; Name = $_.Name; Command = $_.FullName; State = 'Enabled' }
        }
    }

    return $result
}
