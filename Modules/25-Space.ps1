# ============================================================================
#  25-Space.ps1  -  Deep disk space analysis
#
#  Clean-up removes what is safely removable. This module answers the question
#  that remains: "the drive is still full - what is actually using it?"
#
#  Almost everything here is READ-ONLY and reports rather than deletes. The
#  one exception, orphaned Windows Installer packages, is handled by MOVING
#  files into a quarantine folder rather than deleting them, because the
#  detection is heuristic and being wrong there is expensive.
# ============================================================================

$Script:WOQuarantineName = 'Quarantine'

# ---------------------------------------------------------------------------
#  Shared system-drive scan
#
#  "Largest folders" and "largest files" each used to walk the disk for
#  themselves. Between them they enumerated C:\ProgramData, C:\Program Files,
#  C:\Program Files (x86), C:\Windows and C:\Users - and then the whole of C:\
#  again, which contains all five. That is three overlapping recursive walks of
#  the same million files on every run, and it dominated the runtime.
#
#  This walks the system drive ONCE and answers both questions from the result.
#  It also corrects two things the old walks got wrong:
#
#    * reparse points were followed, so C:\Users\All Users silently counted the
#      whole of C:\ProgramData a second time, and a junction loop had nothing
#      stopping it;
#    * WinSxS and DriverStore were measured by adding up hard links, which
#      reports several times the space actually in use.
# ---------------------------------------------------------------------------

$Script:WODriveScan = $null

# Walked around, never into.
$Script:WOScanSkip = @(
    '$Recycle.Bin'
    'System Volume Information'
    'Config.Msi'
    'WinSxS'        # hard-linked; a sum of its files is not its size on disk
    'DriverStore'   # the same
)

# Cloud placeholders: present in the directory listing at full logical length,
# occupying nothing on disk. Counting them answers "how much is in my OneDrive",
# which is not the question this module asks.
# These two are absent from the .NET Framework FileAttributes enum.
$Script:WORecallOnOpen       = 0x00040000
$Script:WORecallOnDataAccess = 0x00400000

function Test-WOPlaceholderFile {
    param([IO.FileInfo]$File)
    $attr = [int]$File.Attributes
    return (($attr -band [int][IO.FileAttributes]::Offline) -ne 0 -or
            ($attr -band $Script:WORecallOnOpen) -ne 0 -or
            ($attr -band $Script:WORecallOnDataAccess) -ne 0)
}

function Test-WOScanSkip {
    param([IO.DirectoryInfo]$Directory)
    if ($Script:WOScanSkip -contains $Directory.Name) { return $true }
    # Junctions and symlinks lead back into trees already counted.
    if (($Directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $true }
    return $false
}

function Measure-WOScanBranch {
    <#
        Iterative, so a deeply nested tree cannot blow the stack, and
        DirectoryInfo-based, so the file length and the attributes come free
        with the directory entry instead of costing a stat call each.

        Returns the branch total in bytes and appends anything over
        $LargeFileBytes to $LargeFiles.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$LargeFiles,
        [double]$LargeFileBytes,
        [Parameter(Mandatory = $true)][Diagnostics.Stopwatch]$Stopwatch,
        [TimeSpan]$Limit
    )

    $total = [double]0
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Path)

    while ($stack.Count -gt 0) {
        if ($Stopwatch.Elapsed -ge $Limit) { break }

        $di = $null
        try { $di = New-Object IO.DirectoryInfo ($stack.Pop()) } catch { continue }

        try {
            foreach ($f in $di.EnumerateFiles()) {
                if (Test-WOPlaceholderFile -File $f) { continue }
                $total += $f.Length
                if ($f.Length -ge $LargeFileBytes -and -not (Test-WOCrashDumpPath -Path $f.FullName)) {
                    $null = $LargeFiles.Add([pscustomobject]@{
                            Path = $f.FullName; Size = [double]$f.Length; Modified = $f.LastWriteTime
                        })
                }
            }
        } catch { }   # access denied on one folder must not abandon the branch

        try {
            foreach ($sub in $di.EnumerateDirectories()) {
                if (Test-WOScanSkip -Directory $sub) { continue }
                if (Test-WOCrashDumpPath -Path $sub.FullName) { continue }
                $stack.Push($sub.FullName)
            }
        } catch { }
    }

    return $total
}

function Get-WOSystemDriveScan {
    <#
        One pass over the system drive. Folder sizes are recorded two levels
        deep, because "C:\Program Files\Adobe" is an answer and
        "C:\Program Files" is not.

        The deadline is not a nicety: on a badly fragmented spinning disk with a
        few million files, an unbounded walk can outlast the rest of the run put
        together. A partial answer delivered on time beats a perfect one that
        turns a maintenance pass into an afternoon.
    #>
    param([double]$LargeFileBytes = 1GB, [int]$TimeoutSeconds = 150)

    if ($null -ne $Script:WODriveScan) { return $Script:WODriveScan }

    $drive = "$env:SystemDrive\"
    $sw    = [Diagnostics.Stopwatch]::StartNew()
    $limit = [TimeSpan]::FromSeconds($TimeoutSeconds)

    $folders = @{}
    $files   = New-Object System.Collections.ArrayList

    $root = $null
    try { $root = New-Object IO.DirectoryInfo $drive } catch { }

    if ($root) {
        # Stray large files sitting directly on C:\
        try {
            foreach ($f in $root.EnumerateFiles()) {
                if (Test-WOPlaceholderFile -File $f) { continue }
                if ($f.Length -ge $LargeFileBytes -and -not (Test-WOCrashDumpPath -Path $f.FullName)) {
                    $null = $files.Add([pscustomobject]@{
                            Path = $f.FullName; Size = [double]$f.Length; Modified = $f.LastWriteTime
                        })
                }
            }
        } catch { }

        $topDirs = @()
        try { $topDirs = @($root.EnumerateDirectories()) } catch { }

        foreach ($top in $topDirs) {
            if ($sw.Elapsed -ge $limit) { break }
            if (Test-WOScanSkip -Directory $top) { continue }
            if (Test-WOCrashDumpPath -Path $top.FullName) { continue }

            $topTotal = [double]0

            # Second level first, so each child gets its own entry...
            $children = @()
            try { $children = @($top.EnumerateDirectories()) } catch { }
            foreach ($child in $children) {
                if ($sw.Elapsed -ge $limit) { break }
                if (Test-WOScanSkip -Directory $child) { continue }
                if (Test-WOCrashDumpPath -Path $child.FullName) { continue }

                $size = Measure-WOScanBranch -Path $child.FullName -LargeFiles $files `
                                             -LargeFileBytes $LargeFileBytes -Stopwatch $sw -Limit $limit
                $folders[$child.FullName] = $size
                $topTotal += $size
            }

            # ...then the files sitting directly in the top-level folder.
            try {
                foreach ($f in $top.EnumerateFiles()) {
                    if (Test-WOPlaceholderFile -File $f) { continue }
                    $topTotal += $f.Length
                    if ($f.Length -ge $LargeFileBytes -and -not (Test-WOCrashDumpPath -Path $f.FullName)) {
                        $null = $files.Add([pscustomobject]@{
                                Path = $f.FullName; Size = [double]$f.Length; Modified = $f.LastWriteTime
                            })
                    }
                }
            } catch { }

            $folders[$top.FullName] = $topTotal
        }
    }

    $sw.Stop()
    $truncated = $sw.Elapsed -ge $limit

    $Script:WODriveScan = [pscustomobject]@{
        Folders    = $folders
        Files      = @($files)
        Elapsed    = $sw.Elapsed
        Truncated  = $truncated
        SkippedDirs = $Script:WOScanSkip
    }

    Write-WOLog ("System drive scanned in {0}: {1} folders measured, {2} large file(s) found{3}" -f `
            (Format-WODuration $sw.Elapsed), $folders.Count, @($files).Count,
            $(if ($truncated) { ' (stopped at the time limit - the figures below are partial)' } else { '' })) -Level DEBUG -Indent 1

    return $Script:WODriveScan
}

function Invoke-WOSpace {
    Write-WOSection 'SPACE ANALYSIS' 'Where the disk actually went (mostly read-only)'

    Invoke-WOAction -Name 'Largest folders on the system drive' -Key 'SpaceTopFolders' -Category 'Space' -Script {
        Show-WOLargestFolders
    }

    Invoke-WOAction -Name 'Largest individual files' -Key 'SpaceTopFiles' -Category 'Space' -Script {
        Show-WOLargestFiles
    }

    Invoke-WOAction -Name 'Shadow copy and restore point usage' -Key 'SpaceShadow' -Category 'Space' -Script {
        Show-WOShadowUsage
    }

    Invoke-WOAction -Name 'Virtual machine and container disk images' -Key 'SpaceVirtualDisks' -Category 'Space' -Script {
        Show-WOVirtualDiskUsage
    }

    Invoke-WOAction -Name 'Stale user profiles' -Key 'SpaceProfiles' -Category 'Space' -Script {
        Show-WOStaleProfiles
    }

    Invoke-WOAction -Name 'Cloud storage placeholders held locally' -Key 'SpaceCloud' -Category 'Space' -Script {
        Show-WOCloudPlaceholders
    }

    Invoke-WOAction -Name 'Orphaned Windows Installer packages' -Key 'SpaceInstaller' -Category 'Space' -MinProfile 'Balanced' -Script {
        Test-WOOrphanedInstallerFiles
    }

    Invoke-WOAction -Name 'Quarantining orphaned installer packages' -Key 'SpaceInstallerQuarantine' -Category 'Space' `
        -MinProfile 'Aggressive' -Requires 'HeavyDisk' `
        -AskUser -Warning 'Files are MOVED to a quarantine folder, not deleted. Repair/uninstall of an affected program may then prompt for its original media.' -Script {
        Move-WOOrphanedInstallerFiles
    }

    Invoke-WOAction -Name 'Duplicate large files' -Key 'SpaceDuplicates' -Category 'Space' -MinProfile 'Balanced' -Script {
        Show-WODuplicateFiles
    }
}

# ---------------------------------------------------------------------------

function Show-WOLargestFolders {
    $scan = Get-WOSystemDriveScan

    $rows = @()
    foreach ($path in $scan.Folders.Keys) {
        $size = $scan.Folders[$path]
        if ($size -gt 500MB) { $rows += [pscustomobject]@{ Path = $path; Size = $size } }
    }

    # A top-level folder and its own children are both in the table, and listing
    # "C:\Program Files 40 GB" above "C:\Program Files\Adobe 12 GB" says the
    # same thing twice. Keep the parent only when no child of it made the list.
    $rows = @($rows | Sort-Object Size -Descending)
    $kept = @()
    foreach ($r in $rows) {
        $hasListedChild = @($rows | Where-Object {
                $_.Path -ne $r.Path -and $_.Path.StartsWith($r.Path + '\', [StringComparison]::OrdinalIgnoreCase)
            }).Count -gt 0
        if (-not $hasListedChild) { $kept += $r }
    }
    $rows = @($kept | Select-Object -First 20)

    if ($rows.Count -eq 0) {
        Write-WOLog 'No folder over 500 MB found on the system drive.' -Level INFO -Indent 1
        return
    }

    Write-WOLog 'Largest folders (over 500 MB):' -Level INFO -Indent 1
    foreach ($r in $rows) {
        Write-WOLog ("{0,10}  {1}" -f (Format-WOBytes $r.Size), $r.Path) -Level INFO -Indent 2
    }
    if ($scan.Truncated) {
        Write-WOLog 'The scan hit its time limit, so these figures cover only part of the drive.' -Level WARN -Indent 1
    }
    Write-WOLog ("Not counted: {0} - hard-linked or owned by Windows, where adding up files gives a misleading total." -f ($scan.SkippedDirs -join ', ')) -Level DEBUG -Indent 1

    $Global:WO.LargestFolders = $rows
}

function Show-WOLargestFiles {
    $scan = Get-WOSystemDriveScan

    $top = @($scan.Files | Sort-Object Size -Descending | Select-Object -First 20)
    if ($top.Count -eq 0) {
        Write-WOLog 'No single file over 1 GB found.' -Level INFO -Indent 1
        return
    }

    Write-WOLog 'Largest files (over 1 GB):' -Level INFO -Indent 1
    foreach ($f in $top) {
        Write-WOLog ("{0,10}  {1}  ({2})" -f (Format-WOBytes $f.Size), $f.Path, $f.Modified.ToString('yyyy-MM-dd')) -Level INFO -Indent 2
    }
    $Global:WO.LargestFiles = $top
}

function Show-WOShadowUsage {
    $r = Invoke-WONative -FilePath 'vssadmin.exe' -Arguments @('list', 'shadowstorage') -SuccessCodes @(0, 1)
    $used = $null
    $alloc = $null
    $max = $null

    if ($r.Output -match 'Used Shadow Copy Storage space:\s*([\d\.,]+\s*\w+)')      { $used  = $Matches[1] }
    if ($r.Output -match 'Allocated Shadow Copy Storage space:\s*([\d\.,]+\s*\w+)') { $alloc = $Matches[1] }
    if ($r.Output -match 'Maximum Shadow Copy Storage space:\s*([\d\.,]+\s*\w+)')   { $max   = $Matches[1] }

    if ($used) {
        Write-WOLog ("Shadow copies: {0} used, {1} allocated, {2} maximum" -f $used, $alloc, $max) -Level INFO -Indent 1
    } else {
        Write-WOLog 'No shadow copy storage configured on this volume.' -Level INFO -Indent 1
    }

    $points = @()
    try { $points = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue) } catch { }
    if ($points.Count) {
        Write-WOLog ("{0} restore point(s) currently stored." -f $points.Count) -Level INFO -Indent 1
        foreach ($p in ($points | Select-Object -Last 5)) {
            $when = ''
            try { $when = [Management.ManagementDateTimeConverter]::ToDateTime($p.CreationTime).ToString('dd/MM/yyyy HH:mm') } catch { }
            Write-WOLog ("{0}  {1}" -f $when, $p.Description) -Level DEBUG -Indent 2
        }
    }
}

function Show-WOVirtualDiskUsage {
    <#
        WSL2 and Docker Desktop virtual disks only ever grow. A 60 GB ext4.vhdx
        containing 8 GB of files is extremely common and is invisible in every
        normal disk usage view.
    #>
    # Read out of the single drive scan rather than re-walking AppData\Local\
    # Packages, which on a machine with WSL or the Store holds tens of thousands
    # of files and was being enumerated in full to find at most a handful.
    $scan = Get-WOSystemDriveScan

    $candidates = @()
    foreach ($f in $scan.Files) {
        if ($f.Path -notmatch '\.(vhdx|vhd|vdi|vmdk)$') { continue }
        $user = 'system'
        if ($f.Path -match '(?i)^[A-Z]:\\Users\\([^\\]+)\\') { $user = $Matches[1] }
        $candidates += [pscustomobject]@{ User = $user; Path = $f.Path; Size = $f.Size }
    }

    if ($candidates.Count -eq 0) {
        Write-WOLog 'No large virtual disk images found.' -Level INFO -Indent 1
        return
    }

    $total = ($candidates | Measure-Object Size -Sum).Sum
    Write-WOLog ("{0} virtual disk image(s), {1} in total:" -f $candidates.Count, (Format-WOBytes $total)) -Level INFO -Indent 1
    foreach ($c in ($candidates | Sort-Object Size -Descending | Select-Object -First 10)) {
        Write-WOLog ("{0,10}  {1}" -f (Format-WOBytes $c.Size), $c.Path) -Level INFO -Indent 2
    }

    if ($candidates | Where-Object { $_.Path -match 'ext4\.vhdx$' }) {
        Add-WOTip 'A WSL2 disk image (ext4.vhdx) was found. WSL disks never shrink on their own; compact one with: wsl --shutdown, then Optimize-VHD -Path <file> -Mode Full (Hyper-V) or diskpart''s "compact vdisk".'
    }
    if ($candidates | Where-Object { $_.Path -match 'Docker' }) {
        Add-WOTip 'A Docker Desktop disk image was found. "docker system prune -a" followed by a Docker Desktop restart reclaims most of it.'
    }
    $Global:WO.VirtualDisks = $candidates
}

function Show-WOStaleProfiles {
    try {
        $profiles = @(Get-CimInstance Win32_UserProfile -ErrorAction SilentlyContinue |
                      Where-Object { -not $_.Special -and $_.LocalPath })
    } catch { return }

    if ($profiles.Count -le 1) {
        Write-WOLog 'Only one user profile on this machine.' -Level DEBUG -Indent 1
        return
    }

    $stale = @()
    foreach ($p in $profiles) {
        $last = $null
        try { $last = $p.LastUseTime } catch { }
        if (-not $last) { continue }
        $days = ((Get-Date) - $last).TotalDays
        if ($days -gt 180) {
            $size = Get-WOFolderSize $p.LocalPath
            $stale += [pscustomobject]@{ Path = $p.LocalPath; Days = [int]$days; Size = $size }
        }
    }

    if ($stale.Count -eq 0) {
        Write-WOLog ("{0} user profile(s), all used within the last 180 days." -f $profiles.Count) -Level INFO -Indent 1
        return
    }

    $total = ($stale | Measure-Object Size -Sum).Sum
    Write-WOLog ("{0} profile(s) unused for over 180 days, {1} in total:" -f $stale.Count, (Format-WOBytes $total)) -Level WARN -Indent 1
    foreach ($s in $stale) {
        Write-WOLog ("{0,10}  {1}  (last used {2} days ago)" -f (Format-WOBytes $s.Size), $s.Path, $s.Days) -Level INFO -Indent 2
    }
    Add-WOFinding -Title "$($stale.Count) stale user profile(s) using $(Format-WOBytes $total)" -Severity 'Low' -Category 'Space' `
                  -Detail (($stale | ForEach-Object { $_.Path }) -join ', ') `
                  -Remedy 'Remove them from System Properties > Advanced > User Profiles if the accounts are genuinely gone.'
}

function Get-WOLocallyStoredSize {
    <#
        The size a cloud-sync folder actually OCCUPIES, which is not the size it
        reports. An online-only OneDrive file has its full logical length in the
        directory entry while occupying nothing at all on disk, so adding up
        lengths told the user "OneDrive is keeping 300 GB locally" about a folder
        using 2 GB - and then advised them to free up space they had already
        freed.

        Files flagged as offline or recall-on-access are therefore excluded.
        Returns the local bytes and the placeholder bytes separately, because
        the difference is the interesting part.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)

    # Not in the .NET Framework FileAttributes enum; these are the raw values.
    $recallOnOpen       = 0x00040000
    $recallOnDataAccess = 0x00400000
    $offline            = [int][IO.FileAttributes]::Offline

    $local = [double]0
    $cloud = [double]0

    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Path)

    while ($stack.Count -gt 0) {
        $di = $null
        try { $di = New-Object IO.DirectoryInfo ($stack.Pop()) } catch { continue }

        try {
            foreach ($f in $di.EnumerateFiles()) {
                $attr = [int]$f.Attributes
                if (($attr -band $offline) -or ($attr -band $recallOnOpen) -or ($attr -band $recallOnDataAccess)) {
                    $cloud += $f.Length
                } else {
                    $local += $f.Length
                }
            }
        } catch { }

        try {
            foreach ($sub in $di.EnumerateDirectories()) {
                if (($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                $stack.Push($sub.FullName)
            }
        } catch { }
    }

    return [pscustomobject]@{ Local = $local; OnlineOnly = $cloud }
}

function Show-WOCloudPlaceholders {
    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        $user = Split-Path $profilePath -Leaf
        foreach ($cloud in @('OneDrive', 'OneDrive - Personal', 'Dropbox', 'Google Drive')) {
            $dir = Join-Path $profilePath $cloud
            if (-not (Test-Path -LiteralPath $dir)) { continue }

            $sizes = Get-WOLocallyStoredSize -Path $dir
            if ($sizes.OnlineOnly -gt 0) {
                Write-WOLog ("{0} > {1}: {2} held locally, {3} online-only" -f `
                        $user, $cloud, (Format-WOBytes $sizes.Local), (Format-WOBytes $sizes.OnlineOnly)) -Level INFO -Indent 1
            }

            if ($sizes.Local -gt 5GB) {
                if ($sizes.OnlineOnly -le 0) {
                    Write-WOLog ("{0} > {1}: {2} held locally" -f $user, $cloud, (Format-WOBytes $sizes.Local)) -Level INFO -Indent 1
                }
                Add-WOTip "$cloud is keeping $(Format-WOBytes $sizes.Local) of real data on the local disk for $user. Right-click the folder and choose 'Free up space' to make files online-only."
            }
        }
    }
}

# ---------------------------------------------------------------------------
#  Windows Installer orphans
# ---------------------------------------------------------------------------

function Get-WOInstallerReferences {
    <#
        Every installed MSI product and patch records the .msi/.msp file it was
        installed from. Anything in C:\Windows\Installer that no product or
        patch references is, in principle, dead weight -- and there is often a
        great deal of it.
    #>
    $referenced = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)

    # Product source packages
    try {
        Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData' -ErrorAction SilentlyContinue | ForEach-Object {
            $prodRoot = Join-Path $_.PSPath 'Products'
            Get-ChildItem -LiteralPath $prodRoot -ErrorAction SilentlyContinue | ForEach-Object {
                $ip = Get-ItemProperty -LiteralPath (Join-Path $_.PSPath 'InstallProperties') -ErrorAction SilentlyContinue
                if ($ip -and $ip.LocalPackage) { $null = $referenced.Add((Split-Path $ip.LocalPackage -Leaf)) }

                # Patches applied to this product
                $patchRoot = Join-Path $_.PSPath 'Patches'
                Get-ChildItem -LiteralPath $patchRoot -ErrorAction SilentlyContinue | ForEach-Object {
                    $pp = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
                    if ($pp -and $pp.LocalPackage) { $null = $referenced.Add((Split-Path $pp.LocalPackage -Leaf)) }
                }
            }
        }
    } catch { }

    # Global patch table
    try {
        Get-ChildItem 'HKLM:\SOFTWARE\Classes\Installer\Patches' -ErrorAction SilentlyContinue | ForEach-Object {
            $pp = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            if ($pp -and $pp.LocalPackage) { $null = $referenced.Add((Split-Path $pp.LocalPackage -Leaf)) }
        }
    } catch { }

    Write-WOLog ("{0} installer package(s) referenced by installed products." -f $referenced.Count) -Level DEBUG -Indent 1
    return $referenced
}

function Test-WOOrphanedInstallerFiles {
    $dir = Join-Path $env:SystemRoot 'Installer'
    if (-not (Test-Path -LiteralPath $dir)) {
        Write-WOLog 'C:\Windows\Installer is not present.' -Level DEBUG -Indent 1
        return
    }

    $all = @(Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue |
             Where-Object { $_.Extension -in @('.msi', '.msp') })
    if ($all.Count -eq 0) {
        Write-WOLog 'No .msi/.msp packages cached in C:\Windows\Installer.' -Level INFO -Indent 1
        return
    }

    $totalAll = ($all | Measure-Object Length -Sum).Sum
    $referenced = Get-WOInstallerReferences

    # If the reference table came back empty something went wrong; treating
    # every package as an orphan in that case would be catastrophic.
    if ($referenced.Count -eq 0) {
        Write-WOLog 'Could not read the installer reference table - skipping orphan detection to stay safe.' -Level WARN -Indent 1
        return
    }

    $orphans = @($all | Where-Object { -not $referenced.Contains($_.Name) })
    $orphanSize = ($orphans | Measure-Object Length -Sum).Sum

    Write-WOLog ("C:\Windows\Installer: {0} packages, {1} total." -f $all.Count, (Format-WOBytes $totalAll)) -Level INFO -Indent 1

    if ($orphans.Count -eq 0) {
        Write-WOLog 'No orphaned packages - every cached package belongs to an installed product.' -Level OK -Indent 1
        $Global:WO.InstallerOrphans = @()
        return
    }

    Write-WOLog ("{0} orphaned package(s), {1} reclaimable." -f $orphans.Count, (Format-WOBytes $orphanSize)) -Level WARN -Indent 1
    foreach ($o in ($orphans | Sort-Object Length -Descending | Select-Object -First 10)) {
        Write-WOLog ("{0,10}  {1}" -f (Format-WOBytes $o.Length), $o.Name) -Level DEBUG -Indent 2
    }

    $Global:WO.InstallerOrphans = $orphans

    if ($orphanSize -gt 1GB) {
        Add-WOFinding -Title ("{0} of orphaned Windows Installer packages" -f (Format-WOBytes $orphanSize)) -Severity 'Low' -Category 'Space' `
                      -Detail "$($orphans.Count) .msi/.msp files in C:\Windows\Installer are not referenced by any installed product." `
                      -Remedy 'Run the Aggressive profile to move them to a quarantine folder, or delete the quarantine later once nothing has broken.'
    }
    Add-WOTip "C:\Windows\Installer holds $(Format-WOBytes $orphanSize) of packages with no matching installed product. The Aggressive profile quarantines rather than deletes them."
}

function Move-WOOrphanedInstallerFiles {
    $orphans = $Global:WO.InstallerOrphans
    if (-not $orphans -or @($orphans).Count -eq 0) {
        Write-WOLog 'No orphaned installer packages to quarantine.' -Level INFO -Indent 1
        return
    }

    $quarantine = Join-Path $Global:WO.Root (Join-Path $Script:WOQuarantineName ('installer-{0}' -f (Get-Date -Format 'yyyyMMdd-HHmmss')))
    $size = (@($orphans) | Measure-Object Length -Sum).Sum

    if (-not (Assert-WOCanMutate ("quarantine {0} installer package(s), {1}" -f @($orphans).Count, (Format-WOBytes $size)))) { return }

    $null = New-Item -ItemType Directory -Path $quarantine -Force
    $moved = 0
    $movedBytes = 0

    foreach ($o in $orphans) {
        try {
            Move-Item -LiteralPath $o.FullName -Destination (Join-Path $quarantine $o.Name) -Force -ErrorAction Stop
            $moved++
            $movedBytes += $o.Length
        } catch {
            Write-WOLog ("could not move: {0}" -f $o.Name) -Level DEBUG -Indent 2
        }
    }

    $Global:WO.Freed += $movedBytes
    Add-WOJournalEntry -Kind 'file' -Target $quarantine -Name 'quarantine' -NewValue $movedBytes -Undo 'custom' `
                       -Note ("{0} installer packages moved here from C:\Windows\Installer; move them back to undo" -f $moved)

    Write-WOLog ("{0} package(s) moved to quarantine ({1})." -f $moved, (Format-WOBytes $movedBytes)) -Level OK -Indent 1
    Write-WOLog ("Quarantine folder: {0}" -f $quarantine) -Level INFO -Indent 1
    Add-WOTip "Orphaned installer packages were MOVED, not deleted, to: $quarantine . If nothing breaks over the next few weeks, delete that folder to reclaim the space permanently. If a program's repair or uninstall asks for its original media, move the files back."
}

# ---------------------------------------------------------------------------
#  Duplicates
# ---------------------------------------------------------------------------

function Show-WODuplicateFiles {
    <#
        Size is used to pre-filter; only same-size candidates are hashed, and
        only their first 4 MB, which is enough to be confident for large media
        files without reading terabytes.
    #>
    $roots = @()
    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        foreach ($sub in @('Downloads', 'Documents', 'Videos', 'Pictures', 'Music')) {
            $p = Join-Path $profilePath $sub
            if (Test-Path -LiteralPath $p) { $roots += $p }
        }
    }
    if ($roots.Count -eq 0) { return }

    $files = @()
    foreach ($r in $roots) {
        try {
            Get-ChildItem -LiteralPath $r -File -Recurse -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Length -gt 50MB } | ForEach-Object { $files += $_ }
        } catch { }
    }

    if ($files.Count -lt 2) {
        Write-WOLog 'Not enough large files in the user folders to look for duplicates.' -Level DEBUG -Indent 1
        return
    }

    $groups = @($files | Group-Object Length | Where-Object { $_.Count -gt 1 })
    if ($groups.Count -eq 0) {
        Write-WOLog 'No duplicate candidates (no two large files share a size).' -Level INFO -Indent 1
        return
    }

    $dupes = @()
    foreach ($g in $groups) {
        $byHash = @{}
        foreach ($f in $g.Group) {
            $h = Get-WOPartialHash -Path $f.FullName
            if (-not $h) { continue }
            if ($byHash.ContainsKey($h)) {
                $dupes += [pscustomobject]@{ Original = $byHash[$h]; Duplicate = $f.FullName; Size = $f.Length }
            } else {
                $byHash[$h] = $f.FullName
            }
        }
    }

    if ($dupes.Count -eq 0) {
        Write-WOLog 'No duplicates found among large user files.' -Level INFO -Indent 1
        return
    }

    $wasted = ($dupes | Measure-Object Size -Sum).Sum
    Write-WOLog ("{0} probable duplicate file(s), {1} wasted:" -f $dupes.Count, (Format-WOBytes $wasted)) -Level WARN -Indent 1
    foreach ($d in ($dupes | Sort-Object Size -Descending | Select-Object -First 10)) {
        Write-WOLog ("{0,10}  {1}" -f (Format-WOBytes $d.Size), $d.Duplicate) -Level INFO -Indent 2
        Write-WOLog ("            copy of: {0}" -f $d.Original) -Level DEBUG -Indent 2
    }
    Write-WOLog 'Nothing was deleted - review the list yourself before removing anything.' -Level INFO -Indent 1
    $Global:WO.Duplicates = $dupes
}

function Get-WOPartialHash {
    param([Parameter(Mandatory = $true)][string]$Path, [int]$Bytes = 4MB)
    try {
        $fs = [IO.File]::OpenRead($Path)
        try {
            $len = [Math]::Min($Bytes, $fs.Length)
            $buf = New-Object byte[] $len
            $read = $fs.Read($buf, 0, $len)
            if ($read -le 0) { return $null }
            $sha = [Security.Cryptography.SHA256]::Create()
            try {
                return [BitConverter]::ToString($sha.ComputeHash($buf, 0, $read)).Replace('-', '')
            } finally { $sha.Dispose() }
        } finally { $fs.Dispose() }
    } catch { return $null }
}
