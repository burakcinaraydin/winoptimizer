# ============================================================================
#  30-Disk.ps1  -  Disk maintenance
#  The physical media type is detected for every volume:
#     SSD / NVMe      -> ReTrim (TRIM). NEVER defragmented.
#     HDD             -> fragmentation analysis, defragment if worthwhile
#     Storage Spaces  -> TierOptimize
#     Virtual / thin  -> SlabConsolidate
#  Plus: TRIM support verification, SMART health, file system scan, and SSD
#  wear trending across runs.
# ============================================================================

# Fragmentation threshold for defragmenting an HDD (percent)
$Script:WODefragThreshold = 10
# Minimum free space required before defragmenting is considered safe
$Script:WODefragMinFreePct = 15

function Invoke-WODisk {
    Write-WOSection 'DISK MAINTENANCE' 'TRIM for SSDs, defragmentation for HDDs - media type detected automatically'

    $volumes = Get-WODiskInventory
    if ($volumes.Count -eq 0) {
        Write-WOLog 'No fixed volume to work on.' -Level WARN
        return
    }

    Show-WODiskInventory -Volumes $volumes
    $Global:WO.DiskInventory = $volumes

    Invoke-WOAction -Name 'Verifying TRIM support' -Key 'DiskTrimSupport' -Category 'Disk' -Script {
        Test-WOTrimSupport -Volumes $volumes
    }

    Invoke-WOAction -Name 'Reading SMART and drive health' -Key 'DiskHealth' -Category 'Disk' -Script {
        Get-WODiskHealth
    }

    foreach ($v in $volumes) {
        $letter = $v.Letter
        $name   = "{0}: ({1}) - {2}" -f $letter, $v.MediaType, $v.Strategy

        Invoke-WOAction -Name "Volume optimisation $name" -Key ("DiskOptimise" + $letter) -Category 'Disk' -Requires 'HeavyDisk' -Script {
            Optimize-WOVolume -Volume $v
        }
    }

    Invoke-WOAction -Name 'File system consistency scan (online)' -Key 'DiskFileSystem' -Category 'Disk' -MinProfile 'Balanced' -Script {
        Test-WOFileSystem -Volumes $volumes
    }

    Invoke-WOAction -Name 'NTFS performance settings' -Key 'DiskNtfsTuning' -Category 'Disk' -MinProfile 'Balanced' -Script {
        Set-WONtfsTuning
    }

    Invoke-WOAction -Name 'Checking the scheduled volume optimisation task' -Key 'DiskScheduledDefrag' -Category 'Disk' -Script {
        Enable-WOScheduledDefrag
    }

    Invoke-WOAction -Name 'Configuring Storage Sense' -Key 'DiskStorageSense' -Category 'Disk' -MinProfile 'Balanced' -Script {
        Set-WOStorageSense
    }
}

# ---------------------------------------------------------------------------
#  Inventory
# ---------------------------------------------------------------------------

function Get-WODiskInventory {
    $result = @()

    $vols = Get-Volume -ErrorAction SilentlyContinue | Where-Object {
        $_.DriveLetter -and
        $_.DriveType -eq 'Fixed' -and
        $_.FileSystemType -match 'NTFS|ReFS' -and
        $_.Size -gt 0
    }

    foreach ($vol in $vols) {
        $letter    = [string]$vol.DriveLetter
        $mediaType = 'Unknown'
        $busType   = ''
        $model     = ''
        $diskNum   = $null
        $isVirtual = $false
        $isTiered  = $false
        $spindle   = $null

        try {
            $part = Get-Partition -DriveLetter $letter -ErrorAction Stop
            $diskNum = $part.DiskNumber
            $disk = Get-Disk -Number $diskNum -ErrorAction SilentlyContinue
            if ($disk) {
                $busType = [string]$disk.BusType
                $model   = ("{0} {1}" -f $disk.Manufacturer, $disk.Model).Trim()
                if ($busType -match 'File Backed Virtual|Virtual') { $isVirtual = $true }
            }

            $phys = Get-PhysicalDisk -ErrorAction SilentlyContinue |
                    Where-Object { $_.DeviceId -eq [string]$diskNum } | Select-Object -First 1
            if (-not $phys -and $disk) {
                $phys = $disk | Get-PhysicalDisk -ErrorAction SilentlyContinue | Select-Object -First 1
            }
            if ($phys) {
                $mediaType = [string]$phys.MediaType
                if (-not $model) { $model = ("{0} {1}" -f $phys.Manufacturer, $phys.FriendlyName).Trim() }
                try { $spindle = $phys.SpindleSpeed } catch { }
            }
        } catch {
            Write-WOLog ("{0}: physical disk information unavailable" -f $letter) -Level DEBUG -Indent 1
        }

        # --- Media type inference (for controllers returning 'Unspecified') --
        if ($mediaType -in @('Unspecified', 'Unknown', '0', '')) {
            if     ($busType -eq 'NVMe')                        { $mediaType = 'SSD' }
            elseif ($null -ne $spindle -and $spindle -eq 0)     { $mediaType = 'SSD' }
            elseif ($null -ne $spindle -and $spindle -gt 0)     { $mediaType = 'HDD' }
            elseif ($model -match 'SSD|NVMe|Solid.?State|M\.2') { $mediaType = 'SSD' }
            elseif ($busType -match 'RAID|Virtual')             { $mediaType = 'Virtual' }
        }
        if ($mediaType -eq '3') { $mediaType = 'HDD' }
        if ($mediaType -eq '4') { $mediaType = 'SSD' }

        # --- Tiered storage space? ------------------------------------------
        try {
            $vd = Get-VirtualDisk -ErrorAction SilentlyContinue | Where-Object { $_.UniqueId -and $disk -and $_.UniqueId -eq $disk.UniqueId }
            if ($vd) { $isTiered = ($null -ne $vd.ResiliencySettingName); $isVirtual = $true }
        } catch { }

        # --- Strategy --------------------------------------------------------
        $strategy = switch -Regex ($mediaType) {
            'SSD|SCM'  { 'TRIM (ReTrim)' ; break }
            'HDD'      { 'Defragment' ; break }
            default    { if ($isVirtual) { 'Slab consolidation' } else { 'Analyse only' } }
        }
        if ($isTiered) { $strategy = 'Tier optimisation' }

        # --- BitLocker -------------------------------------------------------
        $locked = $false
        try {
            $bl = Get-BitLockerVolume -MountPoint "$letter`:" -ErrorAction SilentlyContinue
            if ($bl -and $bl.LockStatus -eq 'Locked') { $locked = $true }
        } catch { }

        $result += [pscustomobject]@{
            Letter     = $letter
            Label      = $vol.FileSystemLabel
            FileSystem = [string]$vol.FileSystemType
            Size       = [double]$vol.Size
            Free       = [double]$vol.SizeRemaining
            FreePct    = if ($vol.Size -gt 0) { [Math]::Round(($vol.SizeRemaining / $vol.Size) * 100, 1) } else { 0 }
            DiskNumber = $diskNum
            MediaType  = $mediaType
            BusType    = $busType
            Model      = $model
            SpindleRPM = $spindle
            IsVirtual  = $isVirtual
            IsTiered   = $isTiered
            IsLocked   = $locked
            IsSystem   = ($letter -eq $env:SystemDrive.TrimEnd(':'))
            Strategy   = $strategy
            Fragmentation = $null
        }
    }

    return $result
}

function Show-WODiskInventory {
    param($Volumes)
    Write-WOLog 'Volumes detected:' -Level INFO
    foreach ($v in $Volumes) {
        $flags = @()
        if ($v.IsSystem)  { $flags += 'system' }
        if ($v.IsVirtual) { $flags += 'virtual' }
        if ($v.IsLocked)  { $flags += 'LOCKED' }
        $flagText = if ($flags.Count) { " [" + ($flags -join ',') + "]" } else { '' }

        Write-WOLog ("{0}: {1,-16} {2,-7} {3,-5} {4,9} free / {5,9} ({6}%) -> {7}{8}" -f `
                $v.Letter,
                $(if ($v.Label) { $v.Label } else { '(no label)' }),
                $v.MediaType,
                $v.BusType,
                (Format-WOBytes $v.Free),
                (Format-WOBytes $v.Size),
                $v.FreePct,
                $v.Strategy,
                $flagText) -Level INFO -Indent 1
        if ($v.Model) { Write-WOLog ("   model: {0}" -f $v.Model) -Level DEBUG -Indent 2 }

        if ($v.FreePct -lt 10) {
            Write-WOLog ("{0}: only {1}% free - critically low." -f $v.Letter, $v.FreePct) -Level WARN -Indent 1
            Add-WOTip "$($v.Letter): has $($v.FreePct)% free space. Windows wants at least 15% to work comfortably."
        }
    }
}

# ---------------------------------------------------------------------------
#  TRIM
# ---------------------------------------------------------------------------

function Test-WOTrimSupport {
    param($Volumes)

    $hasSSD = @($Volumes | Where-Object { $_.MediaType -match 'SSD|SCM' }).Count -gt 0

    $r = Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('behavior', 'query', 'DisableDeleteNotify')
    $out = $r.Output

    $ntfsOff = $out -match 'NTFS\s+DisableDeleteNotify\s*=\s*1'
    $refsOff = $out -match 'ReFS\s+DisableDeleteNotify\s*=\s*1'

    if ($ntfsOff -or $refsOff) {
        Write-WOLog 'TRIM (DeleteNotify) is DISABLED.' -Level WARN -Indent 1
        if ($hasSSD) {
            if (Assert-WOCanMutate 'enable TRIM (fsutil behavior set DisableDeleteNotify 0)') {
                Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('behavior', 'set', 'DisableDeleteNotify', 'NTFS', '0') | Out-Null
                Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('behavior', 'set', 'DisableDeleteNotify', 'ReFS', '0') | Out-Null
                Write-WOLog 'TRIM enabled (an SSD is present).' -Level INFO -Indent 1
                Add-WOTip 'TRIM was disabled and has been re-enabled; it matters for SSD lifespan and write performance.'
            }
        }
    } else {
        Write-WOLog 'TRIM is enabled (DisableDeleteNotify = 0).' -Level INFO -Indent 1
    }
}

# ---------------------------------------------------------------------------
#  Volume optimisation
# ---------------------------------------------------------------------------

function Optimize-WOVolume {
    param($Volume)

    $letter = $Volume.Letter

    if ($Volume.IsLocked) {
        Write-WOLog ("{0}: BitLocker locked, skipped." -f $letter) -Level WARN -Indent 1
        return
    }

    # --- Analyse first ------------------------------------------------------
    $frag = $null
    try {
        $analysis = Optimize-Volume -DriveLetter $letter -Analyze -Verbose 4>&1 -ErrorAction Stop
        $text = ($analysis | Out-String)
        if ($text -match '(?:fragmentation)[^\d%]*(\d+)\s*%') { $frag = [int]$Matches[1] }
        elseif ($text -match '(\d+)\s*%\s*fragmented')        { $frag = [int]$Matches[1] }

        if ($null -eq $frag) {
            $d = Invoke-WONative -FilePath 'defrag.exe' -Arguments @("$letter`:", '/A', '/V') -SuccessCodes @(0, 1)
            if ($d.Output -match 'Total fragmented space\s*=\s*(\d+)\s*%') { $frag = [int]$Matches[1] }
        }
        if ($null -ne $frag) {
            $Volume.Fragmentation = $frag
            Write-WOLog ("{0}: {1}% fragmented" -f $letter, $frag) -Level INFO -Indent 1
        }
    } catch {
        Write-WOLog ("{0}: analysis failed ({1})" -f $letter, $_.Exception.Message) -Level DEBUG -Indent 1
    }

    if (-not (Assert-WOCanMutate ("optimise volume {0}: using strategy '{1}'" -f $letter, $Volume.Strategy))) { return }

    # --- Act on the media type ----------------------------------------------
    switch -Regex ($Volume.MediaType) {

        'SSD|SCM' {
            # SSDs are NEVER defragmented - it is a pointless write cycle that
            # shortens the drive's life for no measurable gain.
            Write-WOLog ("{0}: SSD - sending TRIM (no defragmentation)" -f $letter) -Level INFO -Indent 1
            Optimize-Volume -DriveLetter $letter -ReTrim -Verbose:$false -ErrorAction Stop
            Write-WOLog ("{0}: TRIM complete." -f $letter) -Level INFO -Indent 1

            if ($null -ne $frag -and $frag -gt 25) {
                Add-WOTip "$letter`: shows $frag% fragmentation on an SSD. That normally has no effect on performance, and defragmenting an SSD is not recommended."
            }
            break
        }

        'HDD' {
            if ($Volume.FreePct -lt $Script:WODefragMinFreePct) {
                Write-WOLog ("{0}: {1}% free (below {2}%) - defragmenting is not safe, skipped." -f $letter, $Volume.FreePct, $Script:WODefragMinFreePct) -Level WARN -Indent 1
                Add-WOTip "$letter`: needs at least $Script:WODefragMinFreePct% free space before it can be defragmented."
                break
            }
            if ($null -ne $frag -and $frag -lt $Script:WODefragThreshold) {
                Write-WOLog ("{0}: {1}% fragmented, below the {2}% threshold - nothing to do." -f $letter, $frag, $Script:WODefragThreshold) -Level INFO -Indent 1
                break
            }
            if ($null -eq $frag) {
                # Both fragmentation probes read a percentage out of English text,
                # and both Optimize-Volume and defrag.exe write that text in the
                # display language of the installed Windows. On a non-English
                # machine neither matches, and the condition above - which only
                # fires when a number was actually parsed - then fell through to
                # an unconditional defragment: hours of disk work on every run,
                # on a drive that may not need it at all.
                #
                # Not knowing how fragmented a volume is, is not a reason to
                # defragment it. Aggressive still may, on the basis that the
                # operator asked for maximum effort.
                if (-not (Test-WOProfileAllows 'Aggressive')) {
                    Write-WOLog ("{0}: fragmentation could not be measured, so it is not defragmented. Use -Mode Aggressive to defragment regardless." -f $letter) -Level SKIP -Indent 1
                    Add-WOTip "$letter`: fragmentation could not be read from this machine's defrag output, so the drive was left alone. Check it by hand with: defrag $letter`: /A"
                    break
                }
                Write-WOLog ("{0}: fragmentation unknown; the Aggressive profile defragments anyway." -f $letter) -Level WARN -Indent 1
            }

            Write-WOLog ("{0}: HDD - defragmenting, this can take a while..." -f $letter) -Level INFO -Indent 1
            Optimize-Volume -DriveLetter $letter -Defrag -Verbose:$false -ErrorAction Stop

            if (Test-WOProfileAllows 'Balanced') {
                $b = Invoke-WONative -FilePath 'defrag.exe' -Arguments @("$letter`:", '/B') -SuccessCodes @(0, 1)
                if ($b.Success) { Write-WOLog ("{0}: boot file optimisation done." -f $letter) -Level INFO -Indent 1 }
            }
            Write-WOLog ("{0}: defragmentation complete." -f $letter) -Level INFO -Indent 1
            break
        }

        default {
            if ($Volume.IsTiered) {
                Write-WOLog ("{0}: tiered storage - TierOptimize" -f $letter) -Level INFO -Indent 1
                Optimize-Volume -DriveLetter $letter -TierOptimize -Verbose:$false -ErrorAction Stop
            } elseif ($Volume.IsVirtual) {
                Write-WOLog ("{0}: virtual disk - SlabConsolidate + ReTrim" -f $letter) -Level INFO -Indent 1
                Optimize-Volume -DriveLetter $letter -SlabConsolidate -Verbose:$false -ErrorAction SilentlyContinue
                Optimize-Volume -DriveLetter $letter -ReTrim -Verbose:$false -ErrorAction SilentlyContinue
            } else {
                # Type could not be determined: TRIM is the safe choice, since
                # it is harmless on an HDD.
                Write-WOLog ("{0}: media type unknown - safe mode: ReTrim only" -f $letter) -Level WARN -Indent 1
                Optimize-Volume -DriveLetter $letter -ReTrim -Verbose:$false -ErrorAction SilentlyContinue
                Add-WOTip "$letter`: the drive type could not be determined. Check the output of Get-PhysicalDisk."
            }
        }
    }
}

# ---------------------------------------------------------------------------
#  Health
# ---------------------------------------------------------------------------

function Get-WODiskHealth {
    $disks = Get-PhysicalDisk -ErrorAction SilentlyContinue
    if (-not $disks) {
        Write-WOLog 'Physical disk information unavailable.' -Level WARN -Indent 1
        return
    }

    $records = @()

    foreach ($d in $disks) {
        $status = "{0} | {1} | {2} | Health: {3} | Operational: {4}" -f `
            $d.DeviceId, $d.FriendlyName, $d.MediaType, $d.HealthStatus, $d.OperationalStatus
        $level = if ($d.HealthStatus -eq 'Healthy') { 'INFO' } else { 'WARN' }
        Write-WOLog $status -Level $level -Indent 1

        if ($d.HealthStatus -ne 'Healthy') {
            Add-WOFinding -Title "Drive '$($d.FriendlyName)' reports health '$($d.HealthStatus)'" -Severity 'Critical' -Category 'Disk' `
                          -Detail $status -Remedy 'Back up immediately and replace the drive.'
            Add-WOTip "WARNING: drive '$($d.FriendlyName)' reports health status '$($d.HealthStatus)'. Back up your data now."
        }

        # Reliability counters (wear, temperature, read/write errors)
        $rec = [ordered]@{ name = [string]$d.FriendlyName; wear = $null; temperature = $null; hours = $null; readErrors = $null }
        try {
            $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop
            $bits = @()
            if ($null -ne $rc.Temperature -and $rc.Temperature -gt 0) { $bits += ("{0} C" -f $rc.Temperature); $rec.temperature = [int]$rc.Temperature }
            if ($null -ne $rc.Wear)            { $bits += "wear $($rc.Wear)%";            $rec.wear = [int]$rc.Wear }
            if ($null -ne $rc.PowerOnHours)    { $bits += "$($rc.PowerOnHours) hours on";  $rec.hours = [int]$rc.PowerOnHours }
            if ($null -ne $rc.ReadErrorsTotal) { $bits += "read errors $($rc.ReadErrorsTotal)"; $rec.readErrors = [int]$rc.ReadErrorsTotal }
            if ($bits.Count) { Write-WOLog ("   " + ($bits -join ' | ')) -Level INFO -Indent 2 }

            if ($null -ne $rc.Temperature -and $rc.Temperature -ge 60) {
                Add-WOFinding -Title "Drive '$($d.FriendlyName)' is running at $($rc.Temperature) C" -Severity 'Medium' -Category 'Disk' `
                              -Detail 'Sustained high temperature shortens SSD life.' -Remedy 'Improve airflow or add a heatsink.'
            }
            if ($null -ne $rc.Wear -and $rc.Wear -ge 80) {
                Add-WOFinding -Title "SSD '$($d.FriendlyName)' is $($rc.Wear)% worn" -Severity 'High' -Category 'Disk' `
                              -Detail 'The drive is approaching the end of its rated write endurance.' -Remedy 'Plan a replacement.'
            }
        } catch { }

        $records += [pscustomobject]$rec
    }

    $Global:WO.DiskHealth = $records
    Show-WOWearTrend -Records $records

    # SMART failure prediction (older drives, via WMI)
    try {
        $smart = Get-CimInstance -Namespace 'root\wmi' -ClassName 'MSStorageDriver_FailurePredictStatus' -ErrorAction SilentlyContinue
        foreach ($s in $smart) {
            if ($s.PredictFailure) {
                Write-WOLog ("SMART FAILURE PREDICTED: {0}" -f $s.InstanceName) -Level ERR -Indent 1
                Add-WOFinding -Title 'SMART predicts imminent drive failure' -Severity 'Critical' -Category 'Disk' `
                              -Detail ([string]$s.InstanceName) -Remedy 'Replace the drive as a matter of urgency.'
                Add-WOTip "SMART predicts a failure on $($s.InstanceName). Replace this drive URGENTLY."
            }
        }
    } catch { }
}

function Show-WOWearTrend {
    <#
        Wear percentage on its own says little. Its rate of change across runs
        turns it into a usable estimate of remaining life.
    #>
    param($Records)

    $cfg = $Global:WO.Config
    if (-not $cfg) { return }
    $history = @($cfg.history | Where-Object { $_.diskWear })
    if ($history.Count -lt 2) { return }

    foreach ($rec in $Records) {
        if ($null -eq $rec.wear -or $rec.wear -le 0) { continue }

        $past = @()
        foreach ($h in $history) {
            $entry = $h.diskWear.PSObject.Properties | Where-Object { $_.Name -eq $rec.name } | Select-Object -First 1
            if ($entry) { $past += [pscustomobject]@{ Utc = $h.utc; Wear = [double]$entry.Value } }
        }
        if ($past.Count -lt 2) { continue }

        try {
            $first = $past[0]; $last = $past[-1]
            $days = ([datetime]::Parse($last.Utc) - [datetime]::Parse($first.Utc)).TotalDays
            $delta = [double]$rec.wear - $first.Wear
            if ($days -lt 20 -or $delta -le 0) { continue }

            $perYear = ($delta / $days) * 365
            if ($perYear -le 0) { continue }
            $yearsLeft = [Math]::Round((100 - $rec.wear) / $perYear, 1)

            Write-WOLog ("{0}: wear rising about {1:N1}% per year -> roughly {2} years of rated life left." -f $rec.name, $perYear, $yearsLeft) -Level INFO -Indent 1
            if ($yearsLeft -lt 2) {
                Add-WOFinding -Title "SSD '$($rec.name)' has about $yearsLeft years of rated life left" -Severity 'Medium' -Category 'Disk' `
                              -Detail ("Wear is increasing by roughly {0:N1}% per year." -f $perYear) `
                              -Remedy 'Start planning a replacement and keep backups current.'
            }
        } catch { }
    }
}

function Test-WOFileSystem {
    param($Volumes)

    foreach ($v in $Volumes) {
        if ($v.IsLocked) { continue }
        $letter = $v.Letter

        # Dirty bit: if set, chkdsk will run at the next boot
        $d = Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('dirty', 'query', "$letter`:") -SuccessCodes @(0, 1)
        if ($d.Output -match 'is Dirty') {
            Write-WOLog ("{0}: volume is marked DIRTY - chkdsk will run at the next restart." -f $letter) -Level WARN -Indent 1
            Add-WOFinding -Title "Volume $letter`: is marked dirty" -Severity 'Medium' -Category 'Disk' `
                          -Detail 'Windows has flagged the file system for repair.' -Remedy 'Restart the computer and let chkdsk run.'
            continue
        }

        try {
            $scan = Repair-Volume -DriveLetter $letter -Scan -ErrorAction Stop
            if ($scan -eq 'NoErrorsFound') {
                Write-WOLog ("{0}: file system healthy." -f $letter) -Level INFO -Indent 1
            } else {
                Write-WOLog ("{0}: scan result -> {1}" -f $letter, $scan) -Level WARN -Indent 1
                Add-WOFinding -Title "File system problems on $letter`:" -Severity 'High' -Category 'Disk' `
                              -Detail ([string]$scan) -Remedy "Repair-Volume -DriveLetter $letter -OfflineScanAndFix"
            }
        } catch {
            Write-WOLog ("{0}: scan could not run ({1})" -f $letter, $_.Exception.Message) -Level DEBUG -Indent 1
        }
    }
}

function Set-WONtfsTuning {
    # Last access time updates cause a write for every read. Turning them off
    # is a clear win on SSDs and on file-heavy systems.
    $r = Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('behavior', 'query', 'disableLastAccess')
    if ($r.Output -notmatch 'DisableLastAccess\s*=\s*[13]') {
        if (Assert-WOCanMutate 'disable NTFS last-access-time updates') {
            Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('behavior', 'set', 'disableLastAccess', '1') | Out-Null
            Add-WOJournalEntry -Kind 'file' -Target 'fsutil' -Name 'disableLastAccess' -OldValue '0' -NewValue '1' -Undo 'none' `
                               -Note 'undo with: fsutil behavior set disableLastAccess 0'
            Write-WOLog 'Last access time updates disabled (removes a write per read).' -Level INFO -Indent 1
        }
    } else {
        Write-WOLog 'Last access time updates already disabled.' -Level DEBUG -Indent 1
    }

    # MFT zone: reduces fragmentation on volumes with very many small files
    if (Assert-WOCanMutate 'widen the reserved MFT zone (fsutil behavior set mftzone 2)') {
        Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('behavior', 'set', 'mftzone', '2') | Out-Null
        Write-WOLog 'Reserved MFT zone widened (applies to newly created volumes).' -Level DEBUG -Indent 1
    }

    # 8.3 short name creation: DOS compatibility at a write cost
    if (Test-WOProfileAllows 'Aggressive') {
        if (Assert-WOCanMutate 'disable 8.3 short file name creation') {
            Invoke-WONative -FilePath 'fsutil.exe' -Arguments @('behavior', 'set', 'disable8dot3', '1') | Out-Null
            Write-WOLog '8.3 short file name creation disabled (for new files).' -Level INFO -Indent 1
            Add-WOTip '8.3 short name creation was disabled. Very old 16-bit programs and a few installers can be affected; undo with: fsutil behavior set disable8dot3 0'
        }
    }
}

function Enable-WOScheduledDefrag {
    try {
        $t = Get-ScheduledTask -TaskPath '\Microsoft\Windows\Defrag\' -TaskName 'ScheduledDefrag' -ErrorAction SilentlyContinue
        if (-not $t) {
            Write-WOLog 'Scheduled volume optimisation task not found.' -Level DEBUG -Indent 1
            return
        }
        if ($t.State -eq 'Disabled') {
            if (Assert-WOCanMutate 're-enable the weekly ScheduledDefrag task') {
                Enable-ScheduledTask -TaskPath '\Microsoft\Windows\Defrag\' -TaskName 'ScheduledDefrag' -ErrorAction Stop | Out-Null
                Write-WOLog 'Weekly automatic volume optimisation re-enabled.' -Level INFO -Indent 1
            }
        } else {
            Write-WOLog 'Weekly automatic volume optimisation is already enabled.' -Level INFO -Indent 1
        }
    } catch {
        Write-WOLog 'Could not check the optimisation task.' -Level DEBUG -Indent 1
    }
}

function Set-WOStorageSense {
    $base = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy'

    Set-WORegistryValue -Path $base -Name '01'    -Value 1  -Description 'Storage Sense enabled'
    Set-WORegistryValue -Path $base -Name '2048'  -Value 30 -Description 'Recycle Bin: delete items older than 30 days'
    Set-WORegistryValue -Path $base -Name '04'    -Value 1  -Description 'Temporary files cleaned automatically'
    Set-WORegistryValue -Path $base -Name '08'    -Value 1  -Description 'Recycle Bin emptied automatically'
    Set-WORegistryValue -Path $base -Name '32'    -Value 7  -Description 'Run when free space is low'
    # NEVER auto-delete the Downloads folder
    Set-WORegistryValue -Path $base -Name '32768' -Value 0  -Description 'Downloads folder is PRESERVED'
    Set-WORegistryValue -Path $base -Name '256'   -Value 0  -Description 'No age limit applied to Downloads'
}
