# ============================================================================
#  05-Config.ps1  -  Persistent configuration, policy profiles, retention
#                    policy and hardware presence detection.
#
#  Critical for periodic use: choices are remembered, folders do not grow
#  without bound, and an operator can override any individual step from a
#  JSON file without editing the code.
# ============================================================================

$Script:WOConfigFile    = $null
$Script:WOMarkerKey     = 'HKLM:\SOFTWARE\DSOpt'

# Where this tool wrote its markers before it was renamed from Windows
# Optimizer. Only ever read from, so that state recorded by an older copy -
# which DNS preset was applied, when - is still found instead of silently
# starting over. Rollback removes values from both keys.
$Script:WOLegacyMarkerKey = 'HKLM:\SOFTWARE\WindowsOptimizer'
$Script:WOHardwareCache = @{}
$Script:WOPolicy        = $null

# ---------------------------------------------------------------------------
#  Configuration file
# ---------------------------------------------------------------------------

function Get-WOConfigPath {
    <#
        Config\config.json, migrating a copy left in the project root.

        This file used to sit loose in the root next to manifest.json. Moving it
        is not free: it carries the DNS preference, the chosen mode and the whole
        run history, so an installation that simply stopped finding it would
        quietly start over from defaults - re-asking for a DNS provider that was
        chosen months ago, and losing the trend charts in the HTML report.
        The old copy is therefore MOVED rather than ignored, once, on the first
        run after the upgrade.
    #>
    if ($Script:WOConfigFile) { return $Script:WOConfigFile }

    $dir    = Join-Path $Global:WO.Root 'Config'
    $new    = Join-Path $dir 'config.json'
    $legacy = Join-Path $Global:WO.Root 'config.json'

    if (-not (Test-Path -LiteralPath $new) -and (Test-Path -LiteralPath $legacy)) {
        # Simulation moves nothing, so it reads the file where it still is.
        if ($Global:WO.DryRun) {
            Write-WOLog 'SIM: config.json would be moved from the project root into Config\.' -Level SIM -Indent 1
            $Script:WOConfigFile = $legacy
            return $Script:WOConfigFile
        }
        try {
            if (-not (Test-Path -LiteralPath $dir)) {
                $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
            }
            Move-Item -LiteralPath $legacy -Destination $new -ErrorAction Stop
            Write-WOLog 'config.json moved from the project root into Config\ - preferences and run history are unchanged.' -Level INFO
        } catch {
            # Keeping the old path is the safe failure: reading the settings that
            # exist beats writing defaults over the top of them.
            Write-WOLog ("config.json could not be moved into Config\, continuing with the copy in the project root: {0}" -f $_.Exception.Message) -Level WARN
            $Script:WOConfigFile = $legacy
            return $Script:WOConfigFile
        }
    }

    $Script:WOConfigFile = $new
    return $Script:WOConfigFile
}

function New-WODefaultConfig {
    return [ordered]@{
        version    = 4
        mode       = 'Balanced'
        language   = 'en-GB'
        dns        = [ordered]@{
            preset     = ''        # '' = never chosen
            customV4   = @()
            customV6   = @()
            doh        = $true
            strictDoh  = $false
            appliedUtc = ''
            askedUtc   = ''
        }
        # Deliberately tight. The diagnostic file is what gets read after the
        # fact; these folders only need enough history to compare against the
        # previous run, and anything beyond that is disk space spent on files
        # nobody will ever open.
        retention  = [ordered]@{
            logs      = 3     # this run plus the two the diagnostic file covers
            backups   = 1     # only the newest set is a realistic rollback target
            reports   = 6     # two runs of HTML + JSON + CSV. The standing power
                              # and sleep reports are excluded from this budget
                              # because they are overwritten, not accumulated.
            inventory = 3     # drift detection needs the previous snapshot only
            days      = 120
            compress  = $false
        }
        diagnostic = [ordered]@{
            enabled  = $true
            keepRuns = 2      # how many runs the single diagnostic file holds
            logTail  = 60     # run-log lines to embed when something went wrong
            events   = $true  # include Windows error events from the run window
        }
        notify     = [ordered]@{
            enabled       = $false
            onlyOnProblem = $true
            toast         = $true
            eventLog      = $true
            webhook       = ''      # Discord / Slack / Teams / any JSON endpoint
            email         = [ordered]@{
                to       = ''
                from     = ''
                smtp     = ''
                port     = 587
                useSsl   = $true
                user     = ''
                # Password is read from the WO_SMTP_PASSWORD environment
                # variable; it is deliberately never stored in this file.
            }
        }
        security   = [ordered]@{
            autoFix      = $false   # apply hardening fixes, not just report
            minSeverity  = 'Medium' # report threshold
        }
        update     = [ordered]@{
            checkOnRun  = $false
            manifestUrl = ''        # raw JSON with { "version": "x.y.z", "url": "..." }
        }
        lastRun    = [ordered]@{
            utc       = ''
            mode      = ''
            gainBytes = 0
            actions   = 0
            errors    = 0
            findings  = 0
            bootMs    = 0
            score     = 0
        }
        history    = @()
    }
}

function Get-WOConfig {
    $path = Get-WOConfigPath
    $default = New-WODefaultConfig

    if (-not (Test-Path -LiteralPath $path)) { return $default }

    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) { return $default }
        $json = $raw | ConvertFrom-Json -ErrorAction Stop
    } catch {
        # Falling back to defaults is right, but the run then SAVES those
        # defaults over the top and the operator's settings are gone for good.
        # Keep a copy of whatever was there before that happens.
        Write-WOLog ("config.json unreadable, using defaults: {0}" -f $_.Exception.Message) -Level WARN
        try {
            $salvage = "$path.corrupt"
            Copy-Item -LiteralPath $path -Destination $salvage -Force -ErrorAction Stop
            Write-WOLog ("The unreadable file was kept as {0} - correct it and rename it back." -f (Split-Path $salvage -Leaf)) -Level WARN
        } catch { }
        return $default
    }

    $cfg = $default
    foreach ($top in @('mode', 'language')) {
        if ($json.PSObject.Properties.Name -contains $top -and $json.$top) { $cfg[$top] = $json.$top }
    }
    foreach ($section in @('dns', 'retention', 'diagnostic', 'lastRun', 'notify', 'security', 'update')) {
        if ($json.PSObject.Properties.Name -notcontains $section -or -not $json.$section) { continue }
        foreach ($p in $json.$section.PSObject.Properties) {
            if (-not $cfg[$section].Contains($p.Name)) { continue }
            # One level of nesting (notify.email)
            if ($cfg[$section][$p.Name] -is [System.Collections.Specialized.OrderedDictionary] -and
                $p.Value -is [psobject] -and $p.Value -isnot [string]) {
                foreach ($q in $p.Value.PSObject.Properties) {
                    if ($cfg[$section][$p.Name].Contains($q.Name)) { $cfg[$section][$p.Name][$q.Name] = $q.Value }
                }
            } else {
                $cfg[$section][$p.Name] = $p.Value
            }
        }
    }
    if ($json.PSObject.Properties.Name -contains 'history' -and $json.history) {
        $cfg.history = @($json.history)
    }

    # --- Schema migration ---------------------------------------------------
    $fileVersion = 1
    if ($json.PSObject.Properties.Name -contains 'version' -and $json.version) { $fileVersion = [int]$json.version }
    if ($fileVersion -lt $default.version) {
        Write-WOLog ("config.json migrated from schema v{0} to v{1}." -f $fileVersion, $default.version) -Level DEBUG

        # v4 introduced the single diagnostic file and, with it, much tighter
        # retention: the old counts existed because the per-run logs were the
        # only record, and they are not any more. Migrate the old wide values
        # rather than leaving a v3 file quietly keeping ten backup sets.
        if ($fileVersion -lt 4) {
            foreach ($k in @('logs', 'backups', 'reports', 'inventory', 'compress')) {
                if ($cfg.retention[$k] -ne $default.retention[$k]) {
                    Write-WOLog ("retention.{0}: {1} -> {2} (schema v4 default)" -f $k, $cfg.retention[$k], $default.retention[$k]) -Level DEBUG -Indent 1
                    $cfg.retention[$k] = $default.retention[$k]
                }
            }
        }

        $cfg.version = $default.version
    }

    return $cfg
}

function Save-WOConfig {
    param([Parameter(Mandatory = $true)]$Config)

    if ($Global:WO.DryRun) {
        Write-WOLog 'SIM: config.json not written.' -Level DEBUG -Indent 1
        return
    }
    try {
        $path = Get-WOConfigPath
        # Config\ does not exist on a machine that has never had a manifest.
        $dir = Split-Path $path -Parent
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
        }
        $json = $Config | ConvertTo-Json -Depth 8
        [IO.File]::WriteAllText($path, $json, (New-Object Text.UTF8Encoding($true)))
        Write-WOLog ("Settings saved: {0}" -f (Split-Path $path -Leaf)) -Level DEBUG -Indent 1
    } catch {
        Write-WOLog ("could not write config.json: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
    }
}

# ---------------------------------------------------------------------------
#  Policy profiles  -  Profiles\<name>.json
#  Lets an operator force a step on or off without touching the code.
# ---------------------------------------------------------------------------

function Import-WOPolicyProfile {
    param([string]$Name)

    $Script:WOPolicy = $null
    if (-not $Name) { return $null }

    $dir = Join-Path $Global:WO.Root 'Profiles'
    $file = if ($Name -match '\.json$' -and (Test-Path -LiteralPath $Name)) { $Name }
            else { Join-Path $dir ("{0}.json" -f ($Name -replace '\.json$', '')) }

    if (-not (Test-Path -LiteralPath $file)) {
        Write-WOLog ("Policy profile not found: {0}" -f $file) -Level WARN
        return $null
    }

    try {
        $p = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    } catch {
        Write-WOLog ("Policy profile unreadable: {0}" -f $_.Exception.Message) -Level ERR
        return $null
    }

    # extends: inherit another profile's steps first
    if ($p.PSObject.Properties.Name -contains 'extends' -and $p.extends) {
        if ($p.extends -in @('Safe', 'Balanced', 'Aggressive')) {
            $Global:WO.Mode = $p.extends
        } else {
            $parentFile = Join-Path $dir ("{0}.json" -f $p.extends)
            if (Test-Path -LiteralPath $parentFile) {
                try {
                    $parent = Get-Content -LiteralPath $parentFile -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ($parent.steps) {
                        foreach ($s in $parent.steps.PSObject.Properties) {
                            if (-not $p.steps) { $p | Add-Member -NotePropertyName steps -NotePropertyValue ([pscustomobject]@{}) -Force }
                            if ($p.steps.PSObject.Properties.Name -notcontains $s.Name) {
                                $p.steps | Add-Member -NotePropertyName $s.Name -NotePropertyValue $s.Value -Force
                            }
                        }
                    }
                } catch { }
            }
        }
    }

    $Script:WOPolicy = $p
    $stepCount = 0
    if ($p.steps) { $stepCount = @($p.steps.PSObject.Properties).Count }
    Write-WOLog ("Policy profile loaded: {0} ({1} step override(s))" -f (Split-Path $file -Leaf), $stepCount) -Level OK
    return $p
}

# Step keys that used to be one step and are now several. A profile written
# against the old key keeps working: the new keys inherit its setting unless
# the profile names one of them specifically.
#
# Splitting a step is not a licence to break every profile in the field. The
# alternative - leaving 'PrivAiFeatures' as a single lever over Copilot, Recall,
# Click to Do, Widgets AND the deletion of existing Recall snapshots - is worse,
# because 'off' would then have to mean "do none of those five things" for
# anyone who only ever wanted to keep Widgets.
$Script:WOStepAliases = @{
    'PrivRecall'     = 'PrivAiFeatures'
    'PrivRecallData' = 'PrivAiFeatures'
    'PrivCopilot'    = 'PrivAiFeatures'
    'PrivWidgets'    = 'PrivAiFeatures'
}

function Get-WOStepPolicy {
    <#
        Returns 'on' | 'off' | 'askuser' | '' for a step key.
        Matching is case-insensitive and supports a trailing '*' wildcard.

        An exact match always wins over a wildcard, and a match on the key
        itself always wins over a match on the key it was split out of.
    #>
    param([Parameter(Mandatory = $true)][string]$Key)

    if (-not $Script:WOPolicy -or -not $Script:WOPolicy.steps) { return '' }

    $keys = @($Key)
    if ($Script:WOStepAliases.ContainsKey($Key)) { $keys += $Script:WOStepAliases[$Key] }

    foreach ($k in $keys) {
        foreach ($p in $Script:WOPolicy.steps.PSObject.Properties) {
            $pattern = $p.Name
            if ($pattern.EndsWith('*')) {
                if ($k -like $pattern) { return ([string]$p.Value).ToLower() }
            } elseif ($k -ieq $pattern) {
                return ([string]$p.Value).ToLower()
            }
        }
    }
    return ''
}

function Get-WOPolicyList {
    <#
        Returns a named list from the active policy profile, e.g. the debloat
        keep-list or an extra service protection list. Empty when unset.
    #>
    param([Parameter(Mandatory = $true)][string]$Section, [Parameter(Mandatory = $true)][string]$Name)

    if (-not $Script:WOPolicy) { return @() }
    if ($Script:WOPolicy.PSObject.Properties.Name -notcontains $Section) { return @() }
    $sec = $Script:WOPolicy.$Section
    if (-not $sec -or $sec.PSObject.Properties.Name -notcontains $Name) { return @() }
    return @($sec.$Name)
}

# ---------------------------------------------------------------------------
#  Persistent markers (what did we do on this machine before?)
# ---------------------------------------------------------------------------

function Set-WOMarker {
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)]$Value, [string]$Type = 'String')
    if ($Global:WO.DryRun) { return }
    try {
        if (-not (Test-Path -LiteralPath $Script:WOMarkerKey)) {
            $null = New-Item -Path $Script:WOMarkerKey -Force -ErrorAction Stop
        }
        New-ItemProperty -LiteralPath $Script:WOMarkerKey -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
    } catch { }
}

function Get-WOMarker {
    param([Parameter(Mandatory = $true)][string]$Name)
    # Current key first, legacy key second: once a value has been rewritten
    # under the new name it wins, and a machine last touched by an older copy
    # still reports what that copy recorded.
    foreach ($key in @($Script:WOMarkerKey, $Script:WOLegacyMarkerKey)) {
        try {
            if (-not (Test-Path -LiteralPath $key)) { continue }
            $p = Get-ItemProperty -LiteralPath $key -Name $Name -ErrorAction SilentlyContinue
            if ($p) { return $p.$Name }
        } catch { }
    }
    return $null
}

function Test-WOMarkerRecent {
    <#
        True when a marker was set within the given number of days. Lets a step
        say "I already did this recently on this machine, and the user has not
        undone it - do not push it again".
    #>
    param([Parameter(Mandatory = $true)][string]$Name, [int]$Days = 30)
    $v = Get-WOMarker -Name $Name
    if (-not $v) { return $false }
    try { return (([datetime]::Parse($v)).ToUniversalTime() -gt (Get-Date).ToUniversalTime().AddDays(-$Days)) }
    catch { return $false }
}

# ---------------------------------------------------------------------------
#  Retention  -  keep the folders from growing forever
# ---------------------------------------------------------------------------

function Remove-WOStaleBackupSets {
    <#
        Applies retention.backups the moment a new backup set is created, rather
        than only at the end of a run.

        WHY: Invoke-WORetention below runs after the reports, at the very end of
        Core\DSOpt.ps1. A run that never gets there - a closed window, Ctrl+C, a
        crash, a restart part-way through - leaves its backup folder behind
        permanently, and the next run adds another one. With retention.backups at
        1, two interrupted runs still left two sets on disk.

        The set being created now counts against the budget, so with a budget of
        1 every older set goes. That is the documented meaning of the setting -
        "only the newest set is a realistic rollback target" - but it does mean
        the previous set is gone from the moment this run writes its first
        backup file. Set retention.backups to 2 in config.json for a margin.
    #>
    if ($Global:WO.DryRun) { return }

    $keep = 1
    $cfg = $Global:WO.Config
    if ($cfg -and $cfg.retention -and $null -ne $cfg.retention.backups) {
        $keep = [Math]::Max(0, [int]$cfg.retention.backups)
    }

    $root = Join-Path $Global:WO.Root 'Backups'
    if (-not (Test-Path -LiteralPath $root)) { return }

    # This run's own set is never a candidate, and it occupies one slot.
    $keepOld = [Math]::Max(0, $keep - 1)

    # Sorted by NAME, not LastWriteTime: the folder name is the run timestamp,
    # so it sorts chronologically and cannot be disturbed by a later write into
    # an older folder. Invoke-WORollback lists them the same way.
    $sets = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
              Where-Object { $_.FullName -ne $Global:WO.BackupDir } |
              Sort-Object Name -Descending)
    if ($sets.Count -le $keepOld) { return }

    $doomed = @($sets | Select-Object -Skip $keepOld)
    $removed = 0
    $withJournal = 0
    $freed = [double]0

    foreach ($d in $doomed) {
        $hadJournal = Test-Path -LiteralPath (Join-Path $d.FullName 'change-journal.json')
        try {
            $sz = Get-WOFolderSize $d.FullName
            Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop
            $removed++
            $freed += $sz
            if ($hadJournal) { $withJournal++ }
        } catch {
            Write-WOLog ("older backup set could not be removed: {0}" -f $d.Name) -Level DEBUG -Indent 1
        }
    }

    if ($removed -gt 0) {
        Write-WOLog ("{0} older backup set(s) removed to honour retention.backups = {1} ({2})" -f `
                $removed, $keep, (Format-WOBytes $freed)) -Level INFO -Indent 1
        if ($withJournal -gt 0) {
            # Worth saying out loud: those runs can no longer be rolled back.
            Write-WOLog ("{0} of them carried a change journal, so those earlier runs can no longer be reversed." -f $withJournal) -Level INFO -Indent 1
        }
    }
}

function Invoke-WORetention {
    param($Config)

    $r = $Config.retention
    $cutoff = (Get-Date).AddDays(-[int]$r.days)
    $removed = 0
    $freed = 0
    $compressed = 0

    # The diagnostic file is the one thing in Logs\ that must never be pruned:
    # it is not a per-run transcript, it IS the retained history.
    $protected = @()
    try { $protected += (Get-WODiagnosticFileName) } catch { $protected += 'DSOPT-diagnostic.log' }

    # Standing reports: written to a FIXED name and overwritten in place every
    # run, and linked to from the HTML report. They are not per-run history, so
    # they must not compete with it for the retention budget - counting them in
    # meant that on a laptop (which also produces a battery and a sleep-study
    # report) the newest run's own HTML/JSON/CSV could be evicted immediately.
    $standingReports = @(
        'power-efficiency.html'
        'battery-report.html'
        'sleep-study.html'
        'sleep-diagnostics.html'
    )

    $plan = @(
        @{ Path = (Join-Path $Global:WO.Root 'Logs');      Filter = '*.log';        Keep = [int]$r.logs;      Type = 'File'; Exclude = $protected }
        # Archives produced by an earlier compress setting were never pruned by
        # the '*.log' filter above, so they accumulated forever. They are now
        # aged out on the same budget as the logs they replaced.
        @{ Path = (Join-Path $Global:WO.Root 'Logs');      Filter = 'archive-*.zip'; Keep = [int]$r.logs;     Type = 'File' }
        @{ Path = (Join-Path $Global:WO.Root 'Reports');   Filter = '*.*';          Keep = [int]$r.reports;   Type = 'File'; Exclude = $standingReports }
        @{ Path = (Join-Path $Global:WO.Root 'Backups');   Filter = '*';            Keep = [int]$r.backups;   Type = 'Dir'  }
        @{ Path = (Join-Path $Global:WO.Root 'Inventory'); Filter = '*.json';       Keep = [int]$r.inventory; Type = 'File' }
    )

    foreach ($p in $plan) {
        if (-not (Test-Path -LiteralPath $p.Path)) { continue }

        $items = if ($p.Type -eq 'Dir') {
            Get-ChildItem -LiteralPath $p.Path -Directory -ErrorAction SilentlyContinue
        } else {
            Get-ChildItem -LiteralPath $p.Path -File -Filter $p.Filter -ErrorAction SilentlyContinue
        }
        if ($p.Exclude) {
            $skip = @($p.Exclude)
            $items = @($items | Where-Object { $skip -notcontains $_.Name })
        }
        if (-not $items) { continue }

        $sorted = @($items | Sort-Object LastWriteTime -Descending)
        $doomed = @()
        if ($sorted.Count -gt $p.Keep) { $doomed += $sorted[$p.Keep..($sorted.Count - 1)] }
        $doomed += @($sorted | Select-Object -First $p.Keep | Where-Object { $_.LastWriteTime -lt $cutoff })
        $doomed = @($doomed | Sort-Object FullName -Unique)

        # Never touch this run's own files
        $doomed = @($doomed | Where-Object {
                $_.FullName -ne $Global:WO.LogFile -and
                $_.FullName -ne $Global:WO.BackupDir -and
                -not $Global:WO.LogFile.StartsWith($_.FullName, [StringComparison]::OrdinalIgnoreCase)
            })

        foreach ($d in $doomed) {
            try {
                $sz = if ($p.Type -eq 'Dir') { Get-WOFolderSize $d.FullName } else { $d.Length }
                if ($Global:WO.DryRun) {
                    Write-WOLog ("SIM: would delete -> {0}" -f $d.Name) -Level SIM -Indent 1
                    continue
                }
                Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop
                $removed++; $freed += $sz
            } catch { }
        }
    }

    # --- Compress logs that survive but are no longer hot -------------------
    if ($r.compress -and -not $Global:WO.DryRun) {
        $logDir = Join-Path $Global:WO.Root 'Logs'
        if (Test-Path -LiteralPath $logDir) {
            $old = @(Get-ChildItem -LiteralPath $logDir -File -Filter '*.log' -ErrorAction SilentlyContinue |
                     Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-14) -and
                                    $_.FullName -ne $Global:WO.LogFile -and
                                    $protected -notcontains $_.Name })
            if ($old.Count -ge 3) {
                $zip = Join-Path $logDir ("archive-{0}.zip" -f (Get-Date -Format 'yyyyMMdd'))
                try {
                    Compress-Archive -LiteralPath $old.FullName -DestinationPath $zip -Update -ErrorAction Stop
                    $old | Remove-Item -Force -ErrorAction SilentlyContinue
                    $compressed = $old.Count
                } catch { }
            }
        }
    }

    if ($removed -gt 0 -or $compressed -gt 0) {
        Write-WOLog ("Old records tidied: {0} item(s) removed ({1}), {2} log(s) archived." -f $removed, (Format-WOBytes $freed), $compressed) -Level INFO -Indent 1
    } else {
        Write-WOLog 'Retention policy: nothing old enough to remove.' -Level DEBUG -Indent 1
    }
}

# ---------------------------------------------------------------------------
#  Hardware presence detection
#  Asks "does this hardware actually exist?" before touching its service.
# ---------------------------------------------------------------------------

function Test-WOHardware {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Bluetooth', 'Printer', 'Scanner', 'Touch', 'HyperV', 'SmartCard', 'Battery', 'Webcam', 'NFC', 'Domain', 'BitLocker', 'VPN', 'Tpm', 'SecureBoot')]
        [string]$Component
    )

    if ($Script:WOHardwareCache.ContainsKey($Component)) { return $Script:WOHardwareCache[$Component] }

    $found = $false
    try {
        switch ($Component) {
            'Bluetooth' {
                $found = [bool](Get-PnpDevice -Class 'Bluetooth' -ErrorAction SilentlyContinue |
                                Where-Object { $_.Status -ne 'Unknown' -and $_.FriendlyName -match 'Radio|Adapter|Enumerator' })
                if (-not $found) {
                    $found = [bool](Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
                                    Where-Object { $_.PNPClass -eq 'Bluetooth' })
                }
            }
            'Printer' {
                $found = [bool](Get-Printer -ErrorAction SilentlyContinue | Where-Object {
                        $_.Name -notmatch 'Microsoft Print to PDF|Microsoft XPS Document Writer|OneNote|^Fax$'
                    })
            }
            'Scanner' {
                $found = [bool](Get-PnpDevice -Class 'Image' -Status 'OK' -ErrorAction SilentlyContinue)
            }
            'Webcam' {
                $found = [bool](Get-PnpDevice -Class 'Camera' -Status 'OK' -ErrorAction SilentlyContinue)
                if (-not $found) {
                    $found = [bool](Get-PnpDevice -Class 'Image' -Status 'OK' -ErrorAction SilentlyContinue |
                                    Where-Object { $_.FriendlyName -match 'Camera|Webcam' })
                }
            }
            'Touch' {
                $sm = Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
                      Where-Object { $_.Name -match 'Touch Screen|HID-compliant touch' }
                $found = [bool]$sm
                if (-not $found) {
                    try {
                        $found = [bool](Get-CimInstance Win32_PointingDevice -ErrorAction SilentlyContinue |
                                        Where-Object { $_.PointingType -eq 6 })   # 6 = touch screen
                    } catch { }
                }
            }
            'HyperV' {
                # NOTE: Win32_ComputerSystem.HypervisorPresent is NOT reliable -
                # it also returns True when VBS / Memory Integrity / WSL2 is on.
                # The Hyper-V role itself is indicated by the vmms service.
                if (Get-Service -Name 'vmms' -ErrorAction SilentlyContinue) {
                    $found = $true
                } else {
                    try {
                        $f = Get-WindowsOptionalFeature -Online -FeatureName 'Microsoft-Hyper-V-Hypervisor' -ErrorAction Stop
                        $found = ($f -and $f.State -eq 'Enabled')
                    } catch {
                        $found = $false
                    }
                }
            }
            'SmartCard' {
                $found = [bool](Get-PnpDevice -Class 'SmartCardReader' -Status 'OK' -ErrorAction SilentlyContinue)
            }
            'NFC' {
                $found = [bool](Get-PnpDevice -ErrorAction SilentlyContinue |
                                Where-Object { $_.FriendlyName -match 'NFC|Near Field' -and $_.Status -eq 'OK' })
            }
            'Battery' {
                $found = [bool](Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
            }
            'Domain' {
                $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
                $found = ($cs -and $cs.PartOfDomain)
            }
            'BitLocker' {
                $found = [bool](Get-BitLockerVolume -ErrorAction SilentlyContinue |
                                Where-Object { $_.ProtectionStatus -eq 'On' })
            }
            'VPN' {
                $found = [bool](Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue |
                                Where-Object { $_.InterfaceDescription -match 'VPN|TAP-|WireGuard|OpenVPN|Wintun|ZeroTier|Tailscale' })
                if (-not $found) {
                    $found = [bool](Get-VpnConnection -AllUserConnection -ErrorAction SilentlyContinue)
                }
            }
            'Tpm' {
                try {
                    $t = Get-Tpm -ErrorAction Stop
                    $found = ($t -and $t.TpmPresent -and $t.TpmReady)
                } catch {
                    $found = [bool](Get-CimInstance -Namespace 'root\cimv2\security\microsofttpm' -ClassName Win32_Tpm -ErrorAction SilentlyContinue)
                }
            }
            'SecureBoot' {
                try { $found = [bool](Confirm-SecureBootUEFI -ErrorAction Stop) } catch { $found = $false }
            }
        }
    } catch {
        Write-WOLog ("hardware probe failed ({0}): {1}" -f $Component, $_.Exception.Message) -Level DEBUG -Indent 1
    }

    $Script:WOHardwareCache[$Component] = $found
    return $found
}

function Show-WOHardwareProfile {
    $components = @('Battery', 'Bluetooth', 'Printer', 'Scanner', 'Webcam', 'Touch', 'SmartCard', 'NFC',
                    'HyperV', 'Domain', 'BitLocker', 'VPN', 'Tpm', 'SecureBoot')
    $present = @()
    $absent  = @()
    foreach ($c in $components) {
        if (Test-WOHardware -Component $c) { $present += $c } else { $absent += $c }
    }
    Write-WOLog ("Present : {0}" -f $(if ($present.Count) { $present -join ', ' } else { '-' })) -Level INFO -Indent 1
    Write-WOLog ("Absent  : {0}" -f $(if ($absent.Count) { $absent -join ', ' } else { '-' })) -Level INFO -Indent 1
    $Global:WO.HardwareProfile = [pscustomobject]@{ Present = $present; Absent = $absent }
}

# ---------------------------------------------------------------------------
#  Update check
# ---------------------------------------------------------------------------

function Test-WOUpdate {
    <#
        Checks a JSON manifest URL for a newer release. Purely informational;
        the tool never downloads or installs anything by itself.
    #>
    $cfg = $Global:WO.Config
    $url = if ($cfg -and $cfg.update) { [string]$cfg.update.manifestUrl } else { '' }

    if (-not $url) {
        Write-WOLog 'No update source configured (config.json > update.manifestUrl).' -Level INFO
        return $null
    }

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $resp = Invoke-RestMethod -Uri $url -TimeoutSec 15 -ErrorAction Stop
        $latest = [string]$resp.version
        if (-not $latest) { Write-WOLog 'Update manifest has no version field.' -Level WARN; return $null }

        $cur = [version]$Global:WO.Version
        $new = [version]$latest
        if ($new -gt $cur) {
            Write-WOLog ("A newer version is available: {0} (you have {1})" -f $latest, $Global:WO.Version) -Level WARN
            if ($resp.url) { Write-WOLog ("Download: {0}" -f $resp.url) -Level INFO -Indent 1 }
            Add-WOFinding -Title "Update available: v$latest" -Severity 'Low' -Category 'Maintenance' `
                          -Detail "Installed version: $($Global:WO.Version)" -Remedy ([string]$resp.url)
            return $latest
        }
        Write-WOLog ("You are on the latest version ({0})." -f $Global:WO.Version) -Level OK
        return $null
    } catch {
        Write-WOLog ("Update check failed: {0}" -f $_.Exception.Message) -Level DEBUG
        return $null
    }
}

# ---------------------------------------------------------------------------
#  Support bundle
# ---------------------------------------------------------------------------

function New-WOSupportBundle {
    <#
        Collects logs, reports, configuration and the latest inventory into a
        single zip for troubleshooting. -Redact replaces the user name and
        computer name so the bundle can be shared safely.
    #>
    param([switch]$Redact)

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $staging = Join-Path $env:TEMP ("wo-bundle-$stamp")
    $null = New-Item -ItemType Directory -Path $staging -Force

    $sources = @(
        @{ From = (Join-Path $Global:WO.Root 'Logs');      Filter = '*.log';  Max = 8 }
        @{ From = (Join-Path $Global:WO.Root 'Reports');   Filter = '*.json'; Max = 5 }
        @{ From = (Join-Path $Global:WO.Root 'Reports');   Filter = '*.html'; Max = 3 }
        @{ From = (Join-Path $Global:WO.Root 'Inventory'); Filter = '*.json'; Max = 3 }
    )

    foreach ($s in $sources) {
        if (-not (Test-Path -LiteralPath $s.From)) { continue }
        $sub = Join-Path $staging (Split-Path $s.From -Leaf)
        if (-not (Test-Path -LiteralPath $sub)) { $null = New-Item -ItemType Directory -Path $sub -Force }
        Get-ChildItem -LiteralPath $s.From -Filter $s.Filter -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First $s.Max |
            ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $sub -Force -ErrorAction SilentlyContinue }
    }

    $cfgPath = Get-WOConfigPath
    if (Test-Path -LiteralPath $cfgPath) { Copy-Item -LiteralPath $cfgPath -Destination $staging -Force -ErrorAction SilentlyContinue }

    # System summary
    $si = if ($Global:WO.SystemInfo) { $Global:WO.SystemInfo } else { Get-WOSystemInfo }
    $si | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $staging 'system.json') -Encoding UTF8

    if ($Redact) {
        $tokens = @{
            $env:USERNAME     = 'USER'
            $env:COMPUTERNAME = 'COMPUTER'
        }
        Get-ChildItem -LiteralPath $staging -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $text = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8
                foreach ($k in $tokens.Keys) {
                    if ($k) { $text = $text -replace [regex]::Escape($k), $tokens[$k] }
                }
                Set-Content -LiteralPath $_.FullName -Value $text -Encoding UTF8
            } catch { }
        }
    }

    $zip = Join-Path $Global:WO.ReportDir ("support-bundle-$stamp.zip")
    try {
        Compress-Archive -Path (Join-Path $staging '*') -DestinationPath $zip -Force -ErrorAction Stop
        Write-WOLog ("Support bundle created: {0}" -f $zip) -Level OK
    } catch {
        Write-WOLog ("Could not create the support bundle: {0}" -f $_.Exception.Message) -Level ERR
        $zip = $null
    } finally {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
    return $zip
}
