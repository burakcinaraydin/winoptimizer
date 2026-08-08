# ============================================================================
#  15-Inventory.ps1  -  Machine inventory and drift detection
#
#  Entirely read-only. Every run writes a full inventory snapshot and compares
#  it with the previous one, so the operator is told exactly what appeared,
#  disappeared or changed on the machine since last time:
#
#      + 3 new programs, one of them called "PC Optimizer Pro"
#      + a new scheduled task under \GoogleSystem\
#      ! a new Microsoft Defender exclusion for %APPDATA%
#      ! the hosts file changed
#
#  That last category is how unwanted software announces itself, and no amount
#  of cleaning replaces simply noticing it.
# ============================================================================

function Invoke-WOInventory {
    Write-WOSection 'INVENTORY AND DRIFT' 'What changed on this machine since the last run (read-only)'

    $dir = Join-Path $Global:WO.Root 'Inventory'
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }

    $previous = Get-WOPreviousInventory -Directory $dir

    Invoke-WOAction -Name 'Collecting the machine inventory' -Key 'InventoryCollect' -Category 'Inventory' -Script {
        $inv = New-WOInventorySnapshot
        $Global:WO.Inventory = $inv

        $file = Join-Path (Join-Path $Global:WO.Root 'Inventory') ("inventory-{0}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
        if (-not $Global:WO.DryRun) {
            [IO.File]::WriteAllText($file, ($inv | ConvertTo-Json -Depth 6 -Compress), (New-Object Text.UTF8Encoding($true)))
            $Global:WO.InventoryFile = $file
        }
        Write-WOLog ("{0} programs, {1} store packages, {2} services, {3} tasks, {4} startup entries, {5} drivers" -f `
                $inv.programs.Count, $inv.storeApps.Count, $inv.services.Count,
                $inv.tasks.Count, $inv.startup.Count, $inv.drivers.Count) -Level INFO -Indent 1
    }

    if ($previous) {
        Invoke-WOAction -Name 'Comparing against the previous inventory' -Key 'InventoryDrift' -Category 'Inventory' -Script {
            Compare-WOInventory -Previous $previous -Current $Global:WO.Inventory
        }
    } else {
        Write-WOLog 'No earlier inventory to compare with - this snapshot becomes the baseline.' -Level INFO
        Add-WOResult -Name 'Drift comparison' -Category 'Inventory' -Status 'Skipped' -Detail 'First inventory on this machine'
    }
}

# ---------------------------------------------------------------------------

function New-WOInventorySnapshot {

    # --- Installed desktop programs ----------------------------------------
    # Per-user installs are read from every loaded hive, not just HKCU. Under
    # elevation HKCU belongs to the administrator, and a program installed "for
    # me only" by the actual user - which is how most bundled and unwanted
    # software arrives - lives in their hive instead. Missing it here means
    # drift detection never reports it as a new program either.
    $programs = @()
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($root in (Get-WOUserHiveRoots)) {
        $paths += "$root\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
    }
    foreach ($p in $paths) {
        Get-ItemProperty $p -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and -not $_.SystemComponent } |
            ForEach-Object {
                $programs += [ordered]@{
                    name    = [string]$_.DisplayName
                    version = [string]$_.DisplayVersion
                    vendor  = [string]$_.Publisher
                    size    = [int64]($_.EstimatedSize * 1KB)
                }
            }
    }
    $programs = @($programs | Sort-Object { $_.name } -Unique)

    # --- Store packages ----------------------------------------------------
    # Every user's packages, not just the elevated administrator's - otherwise
    # a package appearing in the real user's profile never shows up as drift.
    $storeApps = @()
    try {
        foreach ($pkg in (Get-WOAppxPackages)) {
            $storeApps += [ordered]@{ name = [string]$pkg.Name; version = [string]$pkg.Version }
        }
    } catch { }

    # --- Services ----------------------------------------------------------
    $services = @()
    try {
        Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | ForEach-Object {
            $services += [ordered]@{ name = $_.Name; display = $_.DisplayName; start = $_.StartMode; path = $_.PathName }
        }
    } catch { }

    # --- Scheduled tasks ---------------------------------------------------
    $tasks = @()
    try {
        Get-ScheduledTask -ErrorAction SilentlyContinue | ForEach-Object {
            $tasks += [ordered]@{ path = $_.TaskPath; name = $_.TaskName; state = [string]$_.State; author = [string]$_.Author }
        }
    } catch { }

    # --- Startup -----------------------------------------------------------
    $startup = @()
    foreach ($s in (Get-WOStartupItems)) {
        $startup += [ordered]@{ name = $s.Name; command = [string]$s.Command; source = $s.Source }
    }

    # --- Third-party drivers ------------------------------------------------
    $drivers = @()
    try {
        Get-WOSignedDrivers |
            Where-Object { $_.DeviceName -and $_.DriverProviderName -and $_.DriverProviderName -ne 'Microsoft' } |
            ForEach-Object {
                $drivers += [ordered]@{ device = $_.DeviceName; provider = $_.DriverProviderName; version = $_.DriverVersion; date = [string]$_.DriverDate }
            }
        $drivers = @($drivers | Sort-Object { "$($_.device)|$($_.provider)" } -Unique)
    } catch { }

    # --- Defender exclusions (a classic malware foothold) -------------------
    $exclusions = @()
    try {
        $mp = Get-MpPreference -ErrorAction SilentlyContinue
        if ($mp) {
            foreach ($e in @($mp.ExclusionPath))      { if ($e) { $exclusions += "path:$e" } }
            foreach ($e in @($mp.ExclusionProcess))   { if ($e) { $exclusions += "process:$e" } }
            foreach ($e in @($mp.ExclusionExtension)) { if ($e) { $exclusions += "ext:$e" } }
        }
    } catch { }

    # --- hosts file --------------------------------------------------------
    $hostsHash = ''
    $hostsEntries = 0
    $hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
    if (Test-Path -LiteralPath $hostsPath) {
        $hostsHash = Get-WOFileHashSafe $hostsPath
        try {
            $hostsEntries = @(Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue |
                              Where-Object { $_ -match '^\s*[\d:]' -and $_ -notmatch '^\s*#' }).Count
        } catch { }
    }

    # --- Firewall rule counts ------------------------------------------------
    $firewall = [ordered]@{ inboundAllow = 0; outboundAllow = 0; total = 0 }
    try {
        $rules = @(Get-NetFirewallRule -Enabled True -ErrorAction SilentlyContinue)
        $firewall.total         = $rules.Count
        $firewall.inboundAllow  = @($rules | Where-Object { $_.Direction -eq 'Inbound'  -and $_.Action -eq 'Allow' }).Count
        $firewall.outboundAllow = @($rules | Where-Object { $_.Direction -eq 'Outbound' -and $_.Action -eq 'Allow' }).Count
    } catch { }

    # --- Non-Microsoft root certificates ------------------------------------
    $rootCerts = @()
    try {
        Get-ChildItem 'Cert:\LocalMachine\Root' -ErrorAction SilentlyContinue | ForEach-Object {
            $rootCerts += [ordered]@{ subject = $_.Subject; thumb = $_.Thumbprint; expires = $_.NotAfter.ToString('yyyy-MM-dd') }
        }
    } catch { }

    # --- Browser extensions --------------------------------------------------
    $extensions = @()
    # NOT $profile: that is a PowerShell automatic variable, and clobbering it
    # inside a dot-sourced module is exactly the trap the entry script avoids by
    # naming its own parameter -PolicyProfile. Every other module here already
    # uses $profilePath; this was the one that did not.
    foreach ($profilePath in (Get-WOAllUserProfilePaths)) {
        $bases = @(
            "$profilePath\AppData\Local\Google\Chrome\User Data",
            "$profilePath\AppData\Local\Microsoft\Edge\User Data",
            "$profilePath\AppData\Local\BraveSoftware\Brave-Browser\User Data"
        )
        foreach ($b in $bases) {
            $extDir = Join-Path $b 'Default\Extensions'
            if (-not (Test-Path -LiteralPath $extDir)) { continue }
            Get-ChildItem -LiteralPath $extDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                $extensions += [ordered]@{ id = $_.Name; browser = (Split-Path (Split-Path $b -Parent) -Leaf) }
            }
        }
    }

    return [ordered]@{
        takenUtc   = (Get-Date).ToUniversalTime().ToString('o')
        computer   = $env:COMPUTERNAME
        programs   = $programs
        storeApps  = $storeApps
        services   = $services
        tasks      = $tasks
        startup    = $startup
        drivers    = $drivers
        exclusions = $exclusions
        hosts      = [ordered]@{ sha256 = $hostsHash; entries = $hostsEntries }
        firewall   = $firewall
        rootCerts  = $rootCerts
        extensions = $extensions
    }
}

function Get-WOPreviousInventory {
    param([Parameter(Mandatory = $true)][string]$Directory)

    $files = @(Get-ChildItem -LiteralPath $Directory -Filter 'inventory-*.json' -File -ErrorAction SilentlyContinue |
               Sort-Object LastWriteTime -Descending)
    if ($files.Count -eq 0) { return $null }

    try {
        return (Get-Content -LiteralPath $files[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch {
        Write-WOLog ("Previous inventory unreadable: {0}" -f $files[0].Name) -Level DEBUG
        return $null
    }
}

# ---------------------------------------------------------------------------
#  Comparison
# ---------------------------------------------------------------------------

function Compare-WOInventory {
    param($Previous, $Current)

    $when = ''
    try { $when = ([datetime]::Parse($Previous.takenUtc)).ToLocalTime().ToString('dd/MM/yyyy HH:mm') } catch { }
    $daysAgo = ''
    try { $daysAgo = "{0:N0}" -f ((Get-Date) - [datetime]::Parse($Previous.takenUtc)).TotalDays } catch { }

    Write-WOLog ("Comparing with the snapshot taken {0} ({1} days ago)" -f $when, $daysAgo) -Level INFO -Indent 1

    $drift = [ordered]@{
        programsAdded    = @()
        programsRemoved  = @()
        programsUpgraded = @()
        storeAdded       = @()
        storeRemoved     = @()
        servicesAdded    = @()
        servicesRemoved  = @()
        serviceStart     = @()
        tasksAdded       = @()
        tasksRemoved     = @()
        startupAdded     = @()
        startupRemoved   = @()
        driversChanged   = @()
        exclusionsAdded  = @()
        hostsChanged     = $false
        firewallDelta    = 0
        rootCertsAdded   = @()
        extensionsAdded  = @()
    }

    # --- Programs ----------------------------------------------------------
    $prevProg = @{}
    foreach ($p in @($Previous.programs)) { if ($p.name) { $prevProg[$p.name] = $p } }
    $curProg = @{}
    foreach ($p in @($Current.programs))  { if ($p.name) { $curProg[$p.name] = $p } }

    foreach ($name in $curProg.Keys) {
        if (-not $prevProg.ContainsKey($name)) {
            $drift.programsAdded += ("{0} {1}" -f $name, $curProg[$name].version).Trim()
        } elseif ("$($prevProg[$name].version)" -ne "$($curProg[$name].version)" -and $curProg[$name].version) {
            $drift.programsUpgraded += ("{0}: {1} -> {2}" -f $name, $prevProg[$name].version, $curProg[$name].version)
        }
    }
    foreach ($name in $prevProg.Keys) {
        if (-not $curProg.ContainsKey($name)) { $drift.programsRemoved += $name }
    }

    # --- Store packages -----------------------------------------------------
    $prevStore = @(@($Previous.storeApps) | ForEach-Object { $_.name })
    $curStore  = @(@($Current.storeApps)  | ForEach-Object { $_.name })
    $drift.storeAdded   = @($curStore  | Where-Object { $prevStore -notcontains $_ })
    $drift.storeRemoved = @($prevStore | Where-Object { $curStore  -notcontains $_ })

    # --- Services -----------------------------------------------------------
    $prevSvc = @{}
    foreach ($s in @($Previous.services)) { if ($s.name) { $prevSvc[$s.name] = $s } }
    $curSvc = @{}
    foreach ($s in @($Current.services))  { if ($s.name) { $curSvc[$s.name] = $s } }

    foreach ($n in $curSvc.Keys) {
        if (-not $prevSvc.ContainsKey($n)) {
            $drift.servicesAdded += ("{0} ({1})" -f $n, $curSvc[$n].display)
        } elseif ($prevSvc[$n].start -ne $curSvc[$n].start) {
            $drift.serviceStart += ("{0}: {1} -> {2}" -f $n, $prevSvc[$n].start, $curSvc[$n].start)
        }
    }
    foreach ($n in $prevSvc.Keys) { if (-not $curSvc.ContainsKey($n)) { $drift.servicesRemoved += $n } }

    # --- Tasks --------------------------------------------------------------
    $prevTask = @(@($Previous.tasks) | ForEach-Object { "$($_.path)$($_.name)" })
    $curTask  = @(@($Current.tasks)  | ForEach-Object { "$($_.path)$($_.name)" })
    $drift.tasksAdded   = @($curTask  | Where-Object { $prevTask -notcontains $_ })
    $drift.tasksRemoved = @($prevTask | Where-Object { $curTask  -notcontains $_ })

    # --- Startup ------------------------------------------------------------
    $prevStart = @(@($Previous.startup) | ForEach-Object { "$($_.name) = $($_.command)" })
    $curStart  = @(@($Current.startup)  | ForEach-Object { "$($_.name) = $($_.command)" })
    $drift.startupAdded   = @($curStart  | Where-Object { $prevStart -notcontains $_ })
    $drift.startupRemoved = @($prevStart | Where-Object { $curStart  -notcontains $_ })

    # --- Drivers ------------------------------------------------------------
    $prevDrv = @{}
    foreach ($d in @($Previous.drivers)) { $prevDrv["$($d.device)|$($d.provider)"] = $d.version }
    foreach ($d in @($Current.drivers)) {
        $k = "$($d.device)|$($d.provider)"
        if ($prevDrv.ContainsKey($k) -and $prevDrv[$k] -ne $d.version) {
            $drift.driversChanged += ("{0} ({1}): {2} -> {3}" -f $d.device, $d.provider, $prevDrv[$k], $d.version)
        }
    }

    # --- Defender exclusions -------------------------------------------------
    $prevEx = @($Previous.exclusions)
    $curEx  = @($Current.exclusions)
    $drift.exclusionsAdded = @($curEx | Where-Object { $prevEx -notcontains $_ })

    # --- hosts / firewall / certificates / extensions -----------------------
    $drift.hostsChanged  = ($Previous.hosts.sha256 -and $Current.hosts.sha256 -and $Previous.hosts.sha256 -ne $Current.hosts.sha256)
    $drift.firewallDelta = [int]$Current.firewall.total - [int]$Previous.firewall.total

    $prevCerts = @(@($Previous.rootCerts) | ForEach-Object { $_.thumb })
    foreach ($c in @($Current.rootCerts)) {
        if ($prevCerts -notcontains $c.thumb) { $drift.rootCertsAdded += $c.subject }
    }

    $prevExt = @(@($Previous.extensions) | ForEach-Object { "$($_.browser)/$($_.id)" })
    foreach ($e in @($Current.extensions)) {
        $k = "$($e.browser)/$($e.id)"
        if ($prevExt -notcontains $k) { $drift.extensionsAdded += $k }
    }

    $Global:WO.Drift = $drift
    Show-WODrift -Drift $drift
}

function Show-WODrift {
    param($Drift)

    $total = 0
    foreach ($k in $Drift.Keys) {
        $v = $Drift[$k]
        if ($v -is [bool]) { if ($v) { $total++ } }
        elseif ($v -is [int]) { if ($v -ne 0) { $total++ } }
        else { $total += @($v).Count }
    }

    if ($total -eq 0) {
        Write-WOLog 'No drift: the machine looks exactly as it did last time.' -Level OK -Indent 1
        return
    }

    Write-WOLog ("{0} change(s) since the previous snapshot:" -f $total) -Level INFO -Indent 1

    $show = {
        param($label, $items, $level, $limit)
        $arr = @($items)
        if ($arr.Count -eq 0) { return }
        Write-WOLog ("{0}: {1}" -f $label, $arr.Count) -Level $level -Indent 2
        foreach ($i in ($arr | Select-Object -First $limit)) {
            Write-WOLog ("  {0}" -f $i) -Level $level -Indent 3
        }
        if ($arr.Count -gt $limit) { Write-WOLog ("  ... and {0} more" -f ($arr.Count - $limit)) -Level $level -Indent 3 }
    }

    & $show 'New programs'          $Drift.programsAdded    'INFO' 10
    & $show 'Removed programs'      $Drift.programsRemoved  'INFO' 6
    & $show 'Upgraded programs'     $Drift.programsUpgraded 'DEBUG' 8
    & $show 'New store packages'    $Drift.storeAdded       'INFO' 6
    & $show 'New services'          $Drift.servicesAdded    'WARN' 8
    & $show 'Removed services'      $Drift.servicesRemoved  'INFO' 6
    & $show 'Service start changes' $Drift.serviceStart     'DEBUG' 10
    & $show 'New scheduled tasks'   $Drift.tasksAdded       'WARN' 10
    & $show 'New startup entries'   $Drift.startupAdded     'WARN' 10
    & $show 'Removed startup'       $Drift.startupRemoved   'INFO' 6
    & $show 'Driver version changes' $Drift.driversChanged  'INFO' 8

    # --- The parts that matter for security --------------------------------
    if (@($Drift.exclusionsAdded).Count) {
        Write-WOLog ("NEW Microsoft Defender exclusions: {0}" -f (@($Drift.exclusionsAdded) -join ', ')) -Level ERR -Indent 2
        Add-WOFinding -Title 'New Microsoft Defender exclusions appeared' -Severity 'High' -Category 'Drift' `
                      -Detail (@($Drift.exclusionsAdded) -join ', ') `
                      -Remedy 'If you did not add these yourself, remove them: Windows Security > Virus & threat protection > Exclusions.'
    }

    if ($Drift.hostsChanged) {
        Write-WOLog 'The hosts file changed since the last run.' -Level WARN -Indent 2
        Add-WOFinding -Title 'The hosts file changed' -Severity 'Medium' -Category 'Drift' `
                      -Detail 'Entries in hosts silently redirect or block domains.' `
                      -Remedy "Inspect: notepad $env:SystemRoot\System32\drivers\etc\hosts"
    }

    if (@($Drift.rootCertsAdded).Count) {
        Write-WOLog ("New trusted root certificates: {0}" -f (@($Drift.rootCertsAdded) -join '; ')) -Level WARN -Indent 2
        Add-WOFinding -Title 'New trusted root certificates were installed' -Severity 'High' -Category 'Drift' `
                      -Detail (@($Drift.rootCertsAdded) -join '; ') `
                      -Remedy 'A root certificate you did not install can silently intercept HTTPS. Review with certlm.msc.'
    }

    if (@($Drift.extensionsAdded).Count) {
        Write-WOLog ("New browser extensions: {0}" -f (@($Drift.extensionsAdded) -join ', ')) -Level INFO -Indent 2
    }

    if ($Drift.firewallDelta -ne 0) {
        Write-WOLog ("Enabled firewall rules changed by {0}" -f $Drift.firewallDelta) -Level DEBUG -Indent 2
    }

    # A burst of new startup entries plus new tasks is the classic signature.
    $suspicious = @($Drift.startupAdded).Count + @($Drift.tasksAdded).Count
    if ($suspicious -ge 4) {
        Add-WOFinding -Title "$suspicious new startup entries and scheduled tasks appeared" -Severity 'Medium' -Category 'Drift' `
                      -Detail 'Bundled or unwanted software usually installs both at once.' `
                      -Remedy 'Review Task Manager > Startup and Task Scheduler; uninstall anything you did not ask for.'
    }

    Add-WOTip "Drift detection found $total change(s) since the previous run - see the Inventory drift section of the report."
}
