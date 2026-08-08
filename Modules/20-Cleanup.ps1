# ============================================================================
#  20-Cleanup.ps1  -  Disk clean-up
#  - cleanmgr.exe fully automated (StateFlags + /sagerun, no prompts at all)
#  - 30+ locations cleanmgr never touches
#  - Windows Update / Delivery Optimization / shell and browser caches
#
#  CRASH DUMPS ARE OUT OF SCOPE.
#  This tool does not read, copy, analyse or delete memory dumps, minidumps,
#  LiveKernelReports or Windows Error Reporting records. Those files are the
#  only evidence left behind by a crash, and deciding what happens to them is
#  the owner's call, not this tool's. The relevant cleanmgr categories are on
#  the permanent exclusion list and Remove-WOPathContent refuses those paths
#  outright (see Test-WOCrashDumpPath in 00-Core.ps1).
# ============================================================================

# cleanmgr profile slot (any free value between 0 and 65535)
$Script:WOSageSet = 64

# --- cleanmgr category policy ------------------------------------------------
# NEVER selected: data-loss risk, or crash records which are out of scope.
$Script:CleanNeverInclude = @(
    'DownloadsFolder'                       # would delete the user's Downloads folder
    'User file versions'                    # File History versions
    'Diagnostic Data Viewer database files'
    # --- crash records: deliberately never touched -------------------------
    'System error memory dump files'
    'System error minidump files'
    'Windows Error Reporting Files'
    'Windows Error Reporting System Archive Files'
    'Windows Error Reporting System Queue Files'
    'Windows Error Reporting User Archive Files'
    'Windows Error Reporting User Queue Files'
)

# Selected from 'Balanced' upwards
$Script:CleanBalancedOnly = @(
    'Recycle Bin'
    'Device Driver Packages'
    'Update Cleanup'
    'Windows Defender'
    'Language Pack'
    'Temporary Setup Files'
    'Setup Log Files'
)

# Selected only on 'Aggressive' (hard or impossible to undo)
$Script:CleanAggressiveOnly = @(
    'Previous Installations'          # Windows.old -> no going back to the old build
    'Windows ESD installation files'  # can break "Reset this PC"
    'Windows Reset Log Files'
    'Old ChkDsk Files'
)

function Invoke-WOCleanup {
    Write-WOSection 'DISK CLEAN-UP' 'cleanmgr fully automated, plus a deep manual pass'

    $startFree = (Get-WOVolumeSnapshot | Where-Object { $_.Letter -eq $env:SystemDrive.TrimEnd(':') } | Select-Object -First 1).Free

    Invoke-WOAction -Name 'Configuring cleanmgr categories' -Key 'CleanMgrConfig' -Category 'Cleanup' -Script {
        Set-WOCleanMgrCategories
    }

    Invoke-WOAction -Name 'Running cleanmgr (fully automated, no window)' -Key 'CleanMgrRun' -Category 'Cleanup' -Requires 'HeavyDisk' -Script {
        Invoke-WOCleanMgrRun
    }

    Invoke-WOAction -Name 'Temporary files (system and every user)' -Key 'TempFiles' -Category 'Cleanup' -Script {
        Clear-WOTempFiles
    }

    Invoke-WOAction -Name 'Windows Update cache' -Key 'UpdateCache' -Category 'Cleanup' -MinProfile 'Balanced' -Requires 'HeavyDisk' -Script {
        Clear-WOWindowsUpdateCache
    }

    Invoke-WOAction -Name 'Delivery Optimization cache' -Key 'DeliveryOptimization' -Category 'Cleanup' -Script {
        Clear-WODeliveryOptimization
    }

    Invoke-WOAction -Name 'System logs and diagnostic leftovers' -Key 'SystemLogs' -Category 'Cleanup' -Script {
        Clear-WOSystemLogs
    }

    Invoke-WOAction -Name 'Thumbnail, icon, font and shader caches' -Key 'ShellCaches' -Category 'Cleanup' -Script {
        Clear-WOShellCaches
    }

    Invoke-WOAction -Name 'Recycle Bin (all drives)' -Key 'RecycleBin' -Category 'Cleanup' -MinProfile 'Balanced' -Script {
        Clear-WORecycleBin
    }

    Invoke-WOAction -Name 'Browser caches (cookies and passwords are preserved)' -Key 'BrowserCaches' -Category 'Cleanup' -MinProfile 'Balanced' -Script {
        Clear-WOBrowserCaches
    }

    Invoke-WOAction -Name 'Developer and application caches (npm/pip/NuGet/Store)' -Key 'DevCaches' -Category 'Cleanup' -MinProfile 'Balanced' -Script {
        Clear-WODeveloperCaches
    }

    Invoke-WOAction -Name 'Removing the previous Windows installation (Windows.old)' -Key 'WindowsOld' -Category 'Cleanup' -MinProfile 'Aggressive' `
        -Requires 'HeavyDisk' -AskUser -Warning 'After this you can NO LONGER roll back to the previous Windows version.' -Script {
        Remove-WOWindowsOld
    }

    # Deliberately NOT part of the Aggressive profile, and deliberately not
    # driven by profile rank at all.
    #
    # Clearing the event logs reclaims a few hundred megabytes at the very most,
    # has no effect whatsoever on performance, and destroys the only record of
    # why the machine last crashed, which driver keeps failing and which service
    # will not start. It also blinds this tool's own Stability module, which
    # trends exactly that history across runs - the previous behaviour left the
    # run reporting, in its own notes, that it had deleted the evidence its next
    # run would need.
    #
    # It stays available because emptying a 2 GB Security log on a machine that
    # is genuinely out of space is a legitimate thing to want. It now has to be
    # asked for by name.
    if ($Global:WO.ClearEventLogs) {
        Invoke-WOAction -Name 'Clearing Windows event logs' -Key 'EventLogs' -Category 'Cleanup' `
            -AskUser -Warning 'This deletes the crash, hardware and service history that every later diagnosis depends on, including this tool''s own stability trending. It reclaims very little space and improves nothing.' -Script {
            Clear-WOEventLogs
        }
    }

    # --- summary -------------------------------------------------------------
    $endFree = (Get-WOVolumeSnapshot | Where-Object { $_.Letter -eq $env:SystemDrive.TrimEnd(':') } | Select-Object -First 1).Free
    if ($startFree -and $endFree) {
        $delta = $endFree - $startFree
        Write-WOLog ("Net gain on the system drive: {0}" -f (Format-WOBytes $delta)) -Level OK
    }
}

# ---------------------------------------------------------------------------
#  cleanmgr automation
# ---------------------------------------------------------------------------

function Set-WOCleanMgrCategories {
    <#
        Fills in cleanmgr's "Disk Cleanup Settings" dialog programmatically.
        Each category gets StateFlags<NNNN> = 2 (ticked) or 0 (unticked), so
        that /sagerun:NNNN runs without asking anything.
    #>
    $root = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'
    if (-not (Test-Path $root)) {
        Write-WOLog 'VolumeCaches key not found; cleanmgr cannot be configured.' -Level WARN -Indent 1
        return
    }

    Backup-WORegistryKey -Path $root

    $flag = 'StateFlags{0:D4}' -f $Script:WOSageSet
    $on = 0; $off = 0
    $selected = @()
    $excludedCrash = @()

    foreach ($key in (Get-ChildItem $root -ErrorAction SilentlyContinue)) {
        $name = $key.PSChildName

        $include = $true
        if ($Script:CleanNeverInclude -contains $name) {
            $include = $false
            if ($name -match 'dump|Error Reporting') { $excludedCrash += $name }
        }
        elseif ($Script:CleanBalancedOnly   -contains $name -and -not (Test-WOProfileAllows 'Balanced'))   { $include = $false }
        elseif ($Script:CleanAggressiveOnly -contains $name -and -not (Test-WOProfileAllows 'Aggressive')) { $include = $false }

        $val = if ($include) { 2 } else { 0 }
        if ($Global:WO.DryRun) {
            if ($include) { $on++; $selected += $name } else { $off++ }
            continue
        }
        try {
            New-ItemProperty -LiteralPath $key.PSPath -Name $flag -Value $val -PropertyType DWord -Force -ErrorAction Stop | Out-Null
            if ($include) { $on++; $selected += $name } else { $off++ }
        } catch {
            Write-WOLog ("could not set category: {0}" -f $name) -Level DEBUG -Indent 1
        }
    }

    Write-WOLog ("{0} categories selected, {1} excluded for safety" -f $on, $off) -Level INFO -Indent 1
    Write-WOLog ("selected: {0}" -f ($selected -join ', ')) -Level DEBUG -Indent 1
    if ($excludedCrash.Count) {
        Write-WOLog ("crash records left untouched by design: {0}" -f ($excludedCrash -join ', ')) -Level INFO -Indent 1
    }
}

function Invoke-WOCleanMgrRun {
    <#
        The process started by cleanmgr /sagerun exits immediately; the real
        work happens in child processes (cleanmgr + dismhost), so we wait for
        those to finish.
    #>
    $exe = Join-Path $env:SystemRoot 'System32\cleanmgr.exe'
    if (-not (Test-Path -LiteralPath $exe)) {
        Write-WOLog 'cleanmgr.exe not present (Desktop Experience may not be installed).' -Level WARN -Indent 1
        Write-WOLog 'The manual clean-up steps will still run.' -Level INFO -Indent 1
        return
    }

    if (-not (Assert-WOCanMutate 'run cleanmgr /sagerun')) { return }

    Get-Process -Name 'cleanmgr' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

    Write-WOLog 'cleanmgr started, waiting for it to finish (this can take several minutes)...' -Level INFO -Indent 1
    $sw = [Diagnostics.Stopwatch]::StartNew()

    Start-Process -FilePath $exe -ArgumentList "/sagerun:$Script:WOSageSet" -WindowStyle Hidden -ErrorAction Stop | Out-Null
    Start-Sleep -Seconds 3

    $timeout = New-TimeSpan -Minutes 45
    $lastLog = 0
    while ($sw.Elapsed -lt $timeout) {
        $procs = @(Get-Process -Name 'cleanmgr', 'dismhost' -ErrorAction SilentlyContinue)
        if ($procs.Count -eq 0) { break }
        Start-Sleep -Seconds 5
        if ([int]$sw.Elapsed.TotalSeconds - $lastLog -ge 60) {
            $lastLog = [int]$sw.Elapsed.TotalSeconds
            Write-WOLog ("still running... ({0})" -f (Format-WODuration $sw.Elapsed)) -Level DEBUG -Indent 2
        }
    }
    $sw.Stop()

    if ($sw.Elapsed -ge $timeout) {
        Write-WOLog 'cleanmgr did not finish within 45 minutes; terminating it.' -Level WARN -Indent 1
        Get-Process -Name 'cleanmgr' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    } else {
        Write-WOLog ("cleanmgr finished ({0})" -f (Format-WODuration $sw.Elapsed)) -Level INFO -Indent 1
    }
}

# ---------------------------------------------------------------------------
#  Manual clean-up routines
# ---------------------------------------------------------------------------

function Clear-WOTempFiles {
    # System-wide
    Remove-WOPathContent -Path "$env:SystemRoot\Temp"        -Label 'Windows\Temp'
    Remove-WOPathContent -Path "$env:SystemRoot\SystemTemp"  -Label 'Windows\SystemTemp'
    Remove-WOPathContent -Path "$env:SystemDrive\Temp"       -Label 'C:\Temp'
    Remove-WOPathContent -Path "$env:SystemRoot\Downloaded Program Files" -Label 'Downloaded Program Files'
    Remove-WOPathContent -Path "$env:SystemDrive\`$WinREAgent" -Label '$WinREAgent (abandoned update staging)'
    Remove-WOPathContent -Path "$env:SystemDrive\Windows.old\Windows\Temp" -Label 'Windows.old temp'

    # Per user profile.
    # NOTE: AppData\Local\CrashDumps is intentionally NOT in this list.
    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        $user = Split-Path $profilePath -Leaf
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Temp"                                -Label "$user > Local\Temp"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Microsoft\Windows\INetCache"          -Label "$user > INetCache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Microsoft\Windows\WebCache"           -Label "$user > WebCache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Microsoft\Windows\INetCookies\DNTException" -Label "$user > DNT"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Microsoft\Terminal Server Client\Cache" -Label "$user > RDP cache"
    }

    # Installer staging older than a month
    Remove-WOPathContent -Path "$env:SystemDrive\ProgramData\Package Cache" -Label 'Package Cache (30+ days)' -OlderThanDays 30
}

function Clear-WOWindowsUpdateCache {
    # Invoke-WOAction runs this body in simulation mode too, so that the writes
    # it WOULD make can be listed. Stopping wuauserv is a real change to the
    # machine, so it goes through the same gate as everything else - without
    # this, "simulation" restarted five services and, on Aggressive, renamed
    # SoftwareDistribution out from under Windows Update.
    $canStopServices = Assert-WOCanMutate 'stop the Windows Update services while their caches are cleared'

    $services = @('wuauserv', 'bits', 'cryptsvc', 'msiserver', 'usosvc')
    $stopped = @()

    if ($canStopServices) {
        foreach ($s in $services) {
            $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') {
                try { Stop-Service -Name $s -Force -ErrorAction Stop; $stopped += $s } catch { }
            }
        }
        Start-Sleep -Seconds 2
    }

    Remove-WOPathContent -Path "$env:SystemRoot\SoftwareDistribution\Download"              -Label 'SoftwareDistribution\Download'
    Remove-WOPathContent -Path "$env:SystemRoot\SoftwareDistribution\DeliveryOptimization"  -Label 'SD\DeliveryOptimization'
    Remove-WOPathContent -Path "$env:SystemRoot\Logs\CBS"                                   -Label 'CBS logs' -OlderThanDays 7
    Remove-WOPathContent -Path "$env:SystemRoot\Logs\DISM"                                  -Label 'DISM logs' -OlderThanDays 7
    Remove-WOPathContent -Path "$env:SystemRoot\Logs\WindowsUpdate"                         -Label 'Windows Update logs' -OlderThanDays 7
    Remove-WOPathContent -Path "$env:SystemRoot\Logs\waasmedic"                             -Label 'waasmedic logs'
    Remove-WOPathContent -Path "$env:SystemRoot\Panther"                                    -Label 'Panther setup logs' -OlderThanDays 30

    # On Aggressive, reset the update database entirely.
    # The old folder is renamed rather than deleted so that Windows recreates a
    # clean one, but it MUST then be removed: SoftwareDistribution routinely
    # runs to several GB, and leaving a full copy behind means this step costs
    # disk space instead of reclaiming it. The rename is kept only until the
    # services are back up, so a failure to restart still leaves a way back.
    $renamed = @()
    if ((Test-WOProfileAllows 'Aggressive') -and $canStopServices) {
        foreach ($dir in @("$env:SystemRoot\SoftwareDistribution", "$env:SystemRoot\System32\catroot2")) {
            $bak = "$dir.wo-old"
            if (Test-Path -LiteralPath $dir) {
                try {
                    if (Test-Path -LiteralPath $bak) { Remove-Item -LiteralPath $bak -Recurse -Force -ErrorAction SilentlyContinue }
                    $size = Get-WOFolderSize $dir
                    Rename-Item -LiteralPath $dir -NewName (Split-Path $bak -Leaf) -Force -ErrorAction Stop
                    $renamed += [pscustomobject]@{ Path = $bak; Size = $size; Name = (Split-Path $dir -Leaf) }
                    Write-WOLog ("reset: {0} ({1})" -f (Split-Path $dir -Leaf), (Format-WOBytes $size)) -Level INFO -Indent 1
                } catch {
                    Write-WOLog ("could not reset: {0}" -f (Split-Path $dir -Leaf)) -Level DEBUG -Indent 1
                }
            }
        }
        if ($renamed.Count) {
            Add-WOTip 'The Windows Update database was reset; the first update scan afterwards takes longer than usual.'
        }
    }

    foreach ($s in $stopped) {
        try { Start-Service -Name $s -ErrorAction SilentlyContinue } catch { }
    }
    Write-WOLog ("{0} services restarted" -f $stopped.Count) -Level DEBUG -Indent 1

    # Now that the services hold the fresh folders, the renamed copies are dead
    # weight. Anything still locked is left for the next run to collect.
    foreach ($r in $renamed) {
        try {
            Remove-Item -LiteralPath $r.Path -Recurse -Force -ErrorAction Stop
            $Global:WO.Freed += $r.Size
            Write-WOLog ("old {0} removed: {1}" -f $r.Name, (Format-WOBytes $r.Size)) -Level INFO -Indent 1
        } catch {
            Write-WOLog ("{0} is still locked; it will be removed on the next run: {1}" -f $r.Name, $r.Path) -Level WARN -Indent 1
        }
    }

    # Collect anything an earlier run had to leave behind.
    foreach ($dir in @("$env:SystemRoot\SoftwareDistribution", "$env:SystemRoot\System32\catroot2")) {
        $bak = "$dir.wo-old"
        if ($canStopServices -and ($renamed.Path -notcontains $bak) -and (Test-Path -LiteralPath $bak)) {
            $size = Get-WOFolderSize $bak
            try {
                Remove-Item -LiteralPath $bak -Recurse -Force -ErrorAction Stop
                $Global:WO.Freed += $size
                Write-WOLog ("stale copy from an earlier run removed: {0} ({1})" -f (Split-Path $bak -Leaf), (Format-WOBytes $size)) -Level INFO -Indent 1
            } catch { }
        }
    }
}

function Clear-WODeliveryOptimization {
    try {
        if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
            if (Assert-WOCanMutate 'flush the Delivery Optimization cache') {
                Delete-DeliveryOptimizationCache -Force -ErrorAction Stop
                Write-WOLog 'Delivery Optimization cache flushed with the built-in cmdlet.' -Level INFO -Indent 1
            }
        }
    } catch {
        Write-WOLog 'DO cmdlet failed, falling back to folder clean-up.' -Level DEBUG -Indent 1
    }
    Remove-WOPathContent -Path "$env:SystemRoot\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache" -Label 'DO cache'
    Remove-WOPathContent -Path "$env:SystemDrive\ProgramData\Microsoft\Network\Downloader" -Label 'BITS download queue'
}

function Clear-WOSystemLogs {
    <#
        Diagnostic leftovers only. Crash dumps and Windows Error Reporting
        records are deliberately absent from this list.
    #>
    Remove-WOPathContent -Path "$env:ProgramData\Microsoft\Diagnosis" -Label 'Diagnostics staging' -ExcludeName @('EventStore', 'DownloadedSettings')
    Remove-WOPathContent -Path "$env:SystemRoot\Logs\SIH"             -Label 'SIH logs'
    Remove-WOPathContent -Path "$env:SystemRoot\Logs\NetSetup"        -Label 'NetSetup logs' -OlderThanDays 30
    Remove-WOPathContent -Path "$env:SystemRoot\Logs\MoSetup"         -Label 'MoSetup logs'  -OlderThanDays 30
    Remove-WOPathContent -Path "$env:SystemRoot\Logs\dosvc"           -Label 'Delivery Optimization logs' -OlderThanDays 14
    Remove-WOPathContent -Path "$env:SystemRoot\inf\setupapi.dev.log" -Label 'setupapi.dev.log'
    Remove-WOPathContent -Path "$env:SystemRoot\security\logs"        -Label 'Security policy logs' -OlderThanDays 30

    Write-WOLog 'Crash dumps and error reports were not touched (out of scope by design).' -Level INFO -Indent 1
}

function Clear-WOShellCaches {
    # Font cache - cannot be deleted while its service holds it open.
    # Gated for the same reason as the update caches: this body also runs in
    # simulation mode, and bouncing the font cache service is a real change.
    $fontSvc = @('FontCache', 'FontCache3.0.0.0')
    $stopped = @()
    if (Assert-WOCanMutate 'stop the font cache services while their cache is cleared') {
        foreach ($s in $fontSvc) {
            $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') {
                try { Stop-Service -Name $s -Force -ErrorAction Stop; $stopped += $s } catch { }
            }
        }
    }
    Remove-WOPathContent -Path "$env:SystemRoot\ServiceProfiles\LocalService\AppData\Local\FontCache" -Label 'Font cache'
    if (-not $Global:WO.DryRun) {
        Get-ChildItem -LiteralPath "$env:SystemRoot\ServiceProfiles\LocalService\AppData\Local" -Filter '*.dat' -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like 'FontCache*' } | ForEach-Object {
                try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop } catch { }
            }
    }
    foreach ($s in $stopped) { try { Start-Service -Name $s -ErrorAction SilentlyContinue } catch { } }

    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        $user = Split-Path $profilePath -Leaf
        $explorer = "$profilePath\AppData\Local\Microsoft\Windows\Explorer"
        if ((Test-Path -LiteralPath $explorer) -and (Assert-WOCanMutate "clear thumbnail/icon cache for $user")) {
            $freed = 0
            foreach ($pattern in @('thumbcache_*.db', 'iconcache_*.db')) {
                Get-ChildItem -LiteralPath $explorer -Filter $pattern -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    $sz = $_.Length
                    try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; $freed += $sz } catch { }
                }
            }
            if ($freed -gt 0) {
                $Global:WO.Freed += $freed
                Write-WOLog ("{0} > thumbnail/icon cache: {1}" -f $user, (Format-WOBytes $freed)) -Level INFO -Indent 1
            }
        }
        Remove-WOPathContent -Path "$profilePath\AppData\Local\D3DSCache"            -Label "$user > D3D shader cache"
        Remove-WOPathContent -Path "$profilePath\AppData\LocalLow\Intel\ShaderCache" -Label "$user > Intel shader cache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\NVIDIA\DXCache"       -Label "$user > NVIDIA DX cache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\NVIDIA\GLCache"       -Label "$user > NVIDIA GL cache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\AMD\DxCache"          -Label "$user > AMD DX cache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\AMD\GLCache"          -Label "$user > AMD GL cache"
    }

    # Resolver caches
    if (Assert-WOCanMutate 'flush DNS, ARP and NetBIOS caches') {
        try { Clear-DnsClientCache -ErrorAction Stop; Write-WOLog 'DNS cache flushed.' -Level INFO -Indent 1 }
        catch { Invoke-WONative -FilePath 'ipconfig.exe' -Arguments @('/flushdns') | Out-Null }

        Invoke-WONative -FilePath 'netsh.exe'   -Arguments @('interface', 'ip', 'delete', 'arpcache') -SuccessCodes @(0, 1) | Out-Null
        Invoke-WONative -FilePath 'nbtstat.exe' -Arguments @('-R') -SuccessCodes @(0, 1) | Out-Null
    }
}

function Clear-WORecycleBin {
    if (-not (Assert-WOCanMutate 'empty the Recycle Bin on all drives')) { return }
    try {
        Clear-RecycleBin -Force -ErrorAction Stop
        Write-WOLog 'Recycle Bin emptied.' -Level INFO -Indent 1
    } catch {
        # An already-empty bin throws too; fall through to folder clean-up
        Get-Volume -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' } |
            ForEach-Object {
                Remove-WOPathContent -Path ("{0}:\`$Recycle.Bin" -f $_.DriveLetter) -Label ("{0}: recycle bin" -f $_.DriveLetter)
            }
    }
}

function Clear-WOBrowserCaches {
    $chromiumProfiles = @{
        'Chrome'  = 'Google\Chrome\User Data'
        'Edge'    = 'Microsoft\Edge\User Data'
        'Brave'   = 'BraveSoftware\Brave-Browser\User Data'
        'Vivaldi' = 'Vivaldi\User Data'
        'Opera'   = 'Opera Software\Opera Stable'
        'Yandex'  = 'Yandex\YandexBrowser\User Data'
    }
    $cacheDirs = @('Cache', 'Code Cache', 'GPUCache', 'Service Worker\CacheStorage', 'DawnCache', 'ShaderCache', 'GrShaderCache')

    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        $user = Split-Path $profilePath -Leaf

        foreach ($browser in $chromiumProfiles.Keys) {
            $base = Join-Path "$profilePath\AppData\Local" $chromiumProfiles[$browser]
            if (-not (Test-Path -LiteralPath $base)) {
                $base = Join-Path "$profilePath\AppData\Roaming" $chromiumProfiles[$browser]
                if (-not (Test-Path -LiteralPath $base)) { continue }
            }

            # Cache files are locked while the browser is running
            $procName = switch ($browser) {
                'Chrome'  { 'chrome' }
                'Edge'    { 'msedge' }
                'Brave'   { 'brave' }
                'Vivaldi' { 'vivaldi' }
                'Opera'   { 'opera' }
                'Yandex'  { 'browser' }
            }
            if (Get-Process -Name $procName -ErrorAction SilentlyContinue) {
                Write-WOLog ("{0} is running, cache skipped ({1})" -f $browser, $user) -Level DEBUG -Indent 1
                continue
            }

            $userDataDirs = @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue |
                              Where-Object { $_.Name -eq 'Default' -or $_.Name -match '^Profile \d+$' })
            if ($userDataDirs.Count -eq 0) { $userDataDirs = @(Get-Item -LiteralPath $base) }

            foreach ($ud in $userDataDirs) {
                foreach ($c in $cacheDirs) {
                    Remove-WOPathContent -Path (Join-Path $ud.FullName $c) -Label "$user > $browser $c"
                }
            }
        }

        # Firefox
        $ffCache = "$profilePath\AppData\Local\Mozilla\Firefox\Profiles"
        if ((Test-Path -LiteralPath $ffCache) -and -not (Get-Process -Name 'firefox' -ErrorAction SilentlyContinue)) {
            Get-ChildItem -LiteralPath $ffCache -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                Remove-WOPathContent -Path (Join-Path $_.FullName 'cache2')       -Label "$user > Firefox cache2"
                Remove-WOPathContent -Path (Join-Path $_.FullName 'startupCache') -Label "$user > Firefox startupCache"
            }
        }
    }
}

function Clear-WODeveloperCaches {
    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        $user = Split-Path $profilePath -Leaf
        Remove-WOPathContent -Path "$profilePath\AppData\Local\npm-cache"     -Label "$user > npm cache"
        Remove-WOPathContent -Path "$profilePath\AppData\Roaming\npm-cache"   -Label "$user > npm cache (roaming)"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\pip\Cache"     -Label "$user > pip cache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Yarn\Cache"    -Label "$user > yarn cache"
        Remove-WOPathContent -Path "$profilePath\.nuget\packages"             -Label "$user > NuGet packages" -OlderThanDays 90
        Remove-WOPathContent -Path "$profilePath\AppData\Local\NuGet\Cache"   -Label "$user > NuGet cache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Temp\gradle"   -Label "$user > gradle temp"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Microsoft\VisualStudio\Packages\_Instances" -Label "$user > VS instances" -OlderThanDays 60
        Remove-WOPathContent -Path "$profilePath\AppData\Local\Packages\Microsoft.Windows.Search_cw5n1h2txyewy\LocalState\AppIconCache" -Label "$user > Search icon cache"
        Remove-WOPathContent -Path "$profilePath\AppData\Local\go-build"      -Label "$user > Go build cache"
        Remove-WOPathContent -Path "$profilePath\.cargo\registry\cache"       -Label "$user > Cargo registry cache" -OlderThanDays 90
    }

    Remove-WOPathContent -Path "$env:LOCALAPPDATA\Packages\Microsoft.WindowsStore_8wekyb3d8bbwe\LocalCache" -Label 'Store LocalCache'
}

function Remove-WOWindowsOld {
    $path = "$env:SystemDrive\Windows.old"
    if (-not (Test-Path -LiteralPath $path)) {
        Write-WOLog 'No Windows.old folder present.' -Level INFO -Indent 1
        return
    }
    $size = Get-WOFolderSize $path
    Write-WOLog ("Windows.old size: {0}" -f (Format-WOBytes $size)) -Level INFO -Indent 1

    if (-not (Assert-WOCanMutate ("delete Windows.old ({0})" -f (Format-WOBytes $size)))) { return }

    Invoke-WONative -FilePath 'takeown.exe' -Arguments @('/F', "`"$path`"", '/R', '/A', '/D', 'Y') -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'icacls.exe'  -Arguments @("`"$path`"", '/grant', 'Administrators:F', '/T', '/C', '/Q') -SuccessCodes @(0, 1) | Out-Null
    try {
        Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
        $Global:WO.Freed += $size
        Add-WOJournalEntry -Kind 'file' -Target $path -Name 'delete' -NewValue $size -Undo 'none' -Note 'Windows.old removed; rollback to the previous build is no longer possible'
        Write-WOLog ("Windows.old removed: {0}" -f (Format-WOBytes $size)) -Level INFO -Indent 1
    } catch {
        Write-WOLog 'Windows.old could not be fully deleted; try the cleanmgr "Previous Installations" category.' -Level WARN -Indent 1
    }
}

function Clear-WOEventLogs {
    $logs = Get-WinEvent -ListLog * -ErrorAction SilentlyContinue |
            Where-Object { $_.RecordCount -gt 0 -and $_.IsEnabled }

    if (-not (Assert-WOCanMutate ("clear {0} event logs" -f @($logs).Count))) { return }

    # Count only the logs that were actually cleared. Many of them - Security
    # chief among them - refuse to clear even elevated, and adding their size to
    # the total reported reclaimed space that was never reclaimed.
    $cleared = 0
    $freed = 0
    foreach ($l in $logs) {
        try {
            [System.Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.ClearLog($l.LogName)
            $cleared++
            $freed += [double]$l.FileSize
        } catch {
            Write-WOLog ("could not clear: {0}" -f $l.LogName) -Level DEBUG -Indent 1
        }
    }
    $Global:WO.Freed += $freed
    Write-WOLog ("{0} event logs cleared (~{1})" -f $cleared, (Format-WOBytes $freed)) -Level INFO -Indent 1
    Add-WOTip 'Event logs were cleared. Stability analysis in future runs will have no history to work from until they refill.'
}
