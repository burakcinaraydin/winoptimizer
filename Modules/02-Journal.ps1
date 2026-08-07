# ============================================================================
#  02-Journal.ps1  -  Change journal and precise rollback
#
#  WHY THIS EXISTS
#  ---------------
#  Exporting a registry key to .reg and importing it back only restores values
#  that already existed. It cannot DELETE a value that this tool created from
#  nothing -- and most policy values written by the privacy and security
#  modules are exactly that. A .reg-only rollback therefore leaves the machine
#  changed while reporting success.
#
#  Every mutation is recorded here with enough information to reverse it:
#      registry  -> restore old value, or delete it if it did not exist
#      service   -> restore previous start mode
#      task      -> restore previous state
#      dns       -> restore per-adapter servers (handled by 75-Dns.ps1)
#      hosts     -> remove the marked block
#      feature   -> re-enable an optional feature
#      file      -> not reversible; recorded for the record only
#
#  The journal is written incrementally, so an interrupted run still leaves a
#  usable one behind.
# ============================================================================

$Script:WOJournalFile   = $null
$Script:WOJournalSeq    = 0
$Script:WOJournalDirty  = $false

function Initialize-WOJournal {
    $Script:WOJournalFile  = Join-Path $Global:WO.BackupDir 'change-journal.json'
    $Script:WOJournalSeq   = 0
    $Script:WOJournalDirty = $false
}

function Add-WOJournalEntry {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('registry', 'service', 'task', 'dns', 'hosts', 'file', 'feature', 'firewall', 'power', 'netsh')]
        [string]$Kind,

        [Parameter(Mandatory = $true)][string]$Target,
        [string]$Name = '',
        $OldValue = $null,
        $NewValue = $null,
        [string]$ValueType = '',
        [bool]$Existed = $true,
        [bool]$KeyExisted = $true,
        [ValidateSet('restore', 'delete', 'none', 'custom')][string]$Undo = 'restore',
        [string]$Note = ''
    )

    if ($Global:WO.DryRun) { return }

    $Script:WOJournalSeq++
    $entry = [ordered]@{
        seq        = $Script:WOJournalSeq
        utc        = (Get-Date).ToUniversalTime().ToString('o')
        module     = $Global:WO.CurrentModule
        step       = $Global:WO.CurrentStep
        kind       = $Kind
        target     = $Target
        name       = $Name
        oldValue   = $OldValue
        newValue   = $NewValue
        valueType  = $ValueType
        existed    = $Existed
        keyExisted = $KeyExisted
        undo       = $Undo
        note       = $Note
    }
    $null = $Global:WO.Journal.Add([pscustomobject]$entry)
    $Script:WOJournalDirty = $true
}

function Save-WOJournal {
    param([switch]$Incremental)

    if ($Global:WO.DryRun) { return }
    if ($Incremental -and -not $Script:WOJournalDirty) { return }
    if ($Global:WO.Journal.Count -eq 0) { return }
    if (-not $Script:WOJournalFile) { Initialize-WOJournal }
    if (-not (Assert-WOBackupDir)) { return }

    try {
        $doc = [ordered]@{
            version   = 1
            tool      = $Global:WO.Version
            computer  = $env:COMPUTERNAME
            startedUtc = $Global:WO.StartTime.ToUniversalTime().ToString('o')
            savedUtc  = (Get-Date).ToUniversalTime().ToString('o')
            mode      = $Global:WO.Mode
            entries   = @($Global:WO.Journal)
        }
        [IO.File]::WriteAllText($Script:WOJournalFile, ($doc | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($true)))
        $Script:WOJournalDirty = $false
    } catch {
        Write-WOLog ("could not write the change journal: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
    }
}

# ===========================================================================
#  ROLLBACK
# ===========================================================================

function Invoke-WORollback {
    param(
        [string]$FromPath = '',
        [string[]]$OnlyKind,          # registry, service, task, dns, hosts, feature
        [string]$OnlyModule,          # e.g. 'PRIVACY AND TELEMETRY'
        [switch]$ListOnly
    )

    # A rollback changes the machine and must always leave a record, whether it
    # was started with -Rollback or picked from the menu.
    Confirm-WOLogSession

    Write-WOSection 'ROLLBACK' 'Reverses the recorded changes of a previous run'

    $backupRoot = Join-Path $Global:WO.Root 'Backups'
    if (-not (Test-Path -LiteralPath $backupRoot)) {
        Write-WOLog 'No backups found.' -Level ERR
        return
    }

    $target = $null
    if ($FromPath) {
        if (Test-Path -LiteralPath $FromPath) { $target = Get-Item -LiteralPath $FromPath }
        else { $target = Get-Item -LiteralPath (Join-Path $backupRoot $FromPath) -ErrorAction SilentlyContinue }
    } else {
        $sets = Get-ChildItem -LiteralPath $backupRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending
        if (-not $sets) { Write-WOLog 'No backup folders present.' -Level ERR; return }

        Write-Host ''
        Write-Host '  Available backups:' -ForegroundColor White
        for ($i = 0; $i -lt [Math]::Min($sets.Count, 15); $i++) {
            $regs = (Get-ChildItem -LiteralPath $sets[$i].FullName -Filter '*.reg' -ErrorAction SilentlyContinue).Count
            $jf   = Join-Path $sets[$i].FullName 'change-journal.json'
            $jn   = 0
            if (Test-Path -LiteralPath $jf) {
                try { $jn = @((Get-Content -LiteralPath $jf -Raw -Encoding UTF8 | ConvertFrom-Json).entries).Count } catch { }
            }
            $desc = if ($jn) { "$jn journalled changes" } else { "$regs registry exports (legacy)" }
            Write-Host ("   [{0,2}] {1}   ({2})" -f ($i + 1), $sets[$i].Name, $desc) -ForegroundColor Gray
        }
        Write-Host ''
        $sel = Read-Host '  Backup number to restore (empty = newest, Q = cancel)'
        if ($sel -match '^[Qq]') { Write-WOLog 'Cancelled.' -Level SKIP; return }
        if ([string]::IsNullOrWhiteSpace($sel)) { $target = $sets[0] }
        elseif ($sel -match '^\d+$' -and [int]$sel -ge 1 -and [int]$sel -le $sets.Count) { $target = $sets[[int]$sel - 1] }
        else { Write-WOLog 'Invalid selection.' -Level ERR; return }
    }

    if (-not $target) { Write-WOLog 'Backup not found.' -Level ERR; return }
    Write-WOLog ("Using backup: {0}" -f $target.FullName) -Level INFO

    $journalFile = Join-Path $target.FullName 'change-journal.json'
    if (Test-Path -LiteralPath $journalFile) {
        Invoke-WOJournalRollback -JournalFile $journalFile -OnlyKind $OnlyKind -OnlyModule $OnlyModule -ListOnly:$ListOnly
    } else {
        Write-WOLog 'No change journal in this backup - falling back to the legacy .reg/CSV restore.' -Level WARN
        Write-WOLog 'Note: the legacy path cannot delete values that were created from nothing.' -Level WARN
        Invoke-WOLegacyRollback -BackupPath $target.FullName
    }

    if ($ListOnly) { return }

    # --- DNS ---------------------------------------------------------------
    $dnsBak = Join-Path $target.FullName 'dns-settings.json'
    if (-not (Test-Path -LiteralPath $dnsBak)) {
        # Backups written by the Turkish-language versions of this tool
        $legacy = Join-Path $target.FullName 'dns-ayarlari.json'
        if (Test-Path -LiteralPath $legacy) { $dnsBak = $legacy }
    }
    if ((Test-Path -LiteralPath $dnsBak) -and (-not $OnlyKind -or $OnlyKind -contains 'dns')) {
        Write-WOLog 'Restoring DNS settings...' -Level INFO
        $null = Restore-WODnsSettings -BackupFile $dnsBak
        # Both keys: the DNS markers may have been written by this copy or by
        # one from before the rename, and a rollback has to clear either.
        foreach ($markerKey in @($Script:WOMarkerKey, $Script:WOLegacyMarkerKey)) {
            try {
                Remove-ItemProperty -LiteralPath $markerKey -Name 'DnsPreset', 'DnsServers', 'DnsAppliedUtc' -Force -ErrorAction SilentlyContinue
            } catch { }
        }
        try {
            $cfgPath = Join-Path $Global:WO.Root 'config.json'
            if (Test-Path -LiteralPath $cfgPath) {
                $cfg = Get-WOConfig
                $cfg.dns.preset = ''; $cfg.dns.customV4 = @(); $cfg.dns.customV6 = @(); $cfg.dns.appliedUtc = ''
                Save-WOConfig -Config $cfg
                Write-WOLog 'Saved DNS preference cleared (you will be asked again on the next run).' -Level INFO -Indent 1
            }
        } catch { }
    }

    # --- hosts -------------------------------------------------------------
    if (-not $OnlyKind -or $OnlyKind -contains 'hosts') {
        Remove-WOHostsBlock
    }

    Write-Host ''
    Write-WOLog 'Rollback finished. Restart the computer so every change takes effect.' -Level OK
    Write-WOLog 'Note: deleted files (temp, caches) cannot be brought back - they were disposable.' -Level INFO
}

function Invoke-WOJournalRollback {
    param(
        [Parameter(Mandatory = $true)][string]$JournalFile,
        [string[]]$OnlyKind,
        [string]$OnlyModule,
        [switch]$ListOnly
    )

    try {
        $doc = Get-Content -LiteralPath $JournalFile -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-WOLog ("Change journal unreadable: {0}" -f $_.Exception.Message) -Level ERR
        return
    }

    $entries = @($doc.entries)
    Write-WOLog ("Journal: {0} recorded changes from {1}" -f $entries.Count, $doc.savedUtc) -Level INFO

    if ($OnlyKind)   { $entries = @($entries | Where-Object { $OnlyKind -contains $_.kind }) }
    if ($OnlyModule) { $entries = @($entries | Where-Object { $_.module -like "*$OnlyModule*" }) }

    # Summary by kind, so the operator knows what is about to happen.
    $byKind = $entries | Group-Object kind | Sort-Object Count -Descending
    Write-Host ''
    Write-Host '  Changes selected for rollback:' -ForegroundColor White
    foreach ($g in $byKind) {
        Write-Host ("   {0,-10} {1,5}" -f $g.Name, $g.Count) -ForegroundColor Gray
    }
    Write-Host ''

    if ($ListOnly) {
        foreach ($e in ($entries | Sort-Object seq)) {
            Write-Host ("   [{0,4}] {1,-9} {2} {3}" -f $e.seq, $e.kind, $e.target, $e.name) -ForegroundColor DarkGray
        }
        return
    }

    # Reverse order: later changes are undone first.
    $ordered = @($entries | Sort-Object seq -Descending)
    $ok = 0; $fail = 0; $skip = 0
    $manual = @()

    foreach ($e in $ordered) {
        if ($e.undo -eq 'none') { $skip++; continue }

        # 'custom' means "this cannot be reversed by the generic handlers below;
        # the note says how". Feeding one to them is not merely useless, it is
        # actively harmful: a registry entry whose target is a label rather than
        # a key path (e.g. 'Defender') sends New-Item to the FILE SYSTEM
        # provider, which happily creates a stray file in the working directory.
        if ($e.undo -eq 'custom') {
            $skip++
            $what = ("[{0}] {1}{2}" -f $e.kind, $e.target, $(if ($e.name) { " \ $($e.name)" } else { '' }))
            $manual += $(if ($e.note) { "$what  ->  $($e.note)" } else { $what })
            continue
        }

        try {
            switch ($e.kind) {

                'registry' {
                    if ($e.undo -eq 'delete') {
                        if (Test-Path -LiteralPath $e.target) {
                            Remove-ItemProperty -LiteralPath $e.target -Name $e.name -Force -ErrorAction SilentlyContinue
                            # If we also created the key and it is now empty, remove it too.
                            if (-not $e.keyExisted) {
                                $k = Get-Item -LiteralPath $e.target -ErrorAction SilentlyContinue
                                if ($k -and $k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0) {
                                    Remove-Item -LiteralPath $e.target -Force -ErrorAction SilentlyContinue
                                }
                            }
                        }
                        $ok++
                    } else {
                        # Belt and braces: only ever hand a real registry path to
                        # the registry provider. Without this, a malformed or
                        # hand-edited journal silently creates files on disk.
                        if (-not (Test-WORegistryPath -Path $e.target)) {
                            $skip++
                            Write-WOLog ("not a registry path, skipped: {0}" -f $e.target) -Level DEBUG -Indent 1
                            break
                        }
                        if (-not (Test-Path -LiteralPath $e.target)) { $null = New-Item -Path $e.target -Force -ErrorAction Stop }
                        $type = if ($e.valueType) { $e.valueType } else { 'String' }
                        $val  = ConvertTo-WORegistryValue -Value $e.oldValue -Type $type
                        New-ItemProperty -LiteralPath $e.target -Name $e.name -Value $val -PropertyType $type -Force -ErrorAction Stop | Out-Null
                        $ok++
                    }
                }

                'service' {
                    $map = @{ 'Auto' = 'auto'; 'Automatic' = 'auto'; 'Manual' = 'demand'; 'Disabled' = 'disabled'
                              'Boot' = 'boot'; 'System' = 'system'; 'AutomaticDelayedStart' = 'delayed-auto' }
                    $old = [string]$e.oldValue
                    if ($map.ContainsKey($old)) {
                        $r = Invoke-WONative -FilePath 'sc.exe' -Arguments @('config', $e.target, "start=$($map[$old])")
                        if ($r.Success) { $ok++ } else { $fail++ }
                    } else { $skip++ }
                }

                'task' {
                    $path = Split-Path $e.target -Parent
                    if (-not $path.EndsWith('\')) { $path = "$path\" }
                    $name = Split-Path $e.target -Leaf
                    if ([string]$e.oldValue -in @('Ready', 'Running')) {
                        Enable-ScheduledTask -TaskPath $path -TaskName $name -ErrorAction Stop | Out-Null
                        $ok++
                    } else { $skip++ }
                }

                'feature' {
                    if ([string]$e.oldValue -eq 'Enabled') {
                        Enable-WindowsOptionalFeature -Online -FeatureName $e.target -NoRestart -ErrorAction Stop | Out-Null
                        $ok++
                        $Global:WO.RebootRequired = $true
                    } else { $skip++ }
                }

                'netsh' {
                    if ($e.oldValue) {
                        $undoArgs = @($e.oldValue -split '\s+')
                        $r = Invoke-WONative -FilePath 'netsh.exe' -Arguments $undoArgs -SuccessCodes @(0, 1)
                        if ($r.Success) { $ok++ } else { $fail++ }
                    } else { $skip++ }
                }

                'power' {
                    if ($e.oldValue) {
                        $undoArgs = @($e.oldValue -split '\s+')
                        $r = Invoke-WONative -FilePath 'powercfg.exe' -Arguments $undoArgs -SuccessCodes @(0, 1)
                        if ($r.Success) { $ok++ } else { $fail++ }
                    } else { $skip++ }
                }

                default { $skip++ }   # dns, hosts and file are handled separately
            }
        } catch {
            $fail++
            Write-WOLog ("could not undo [{0}] {1}\{2}: {3}" -f $e.kind, $e.target, $e.name, $_.Exception.Message) -Level DEBUG -Indent 1
        }
    }

    Write-WOLog ("Journal rollback: {0} reversed, {1} failed, {2} not applicable." -f $ok, $fail, $skip) -Level OK

    if ($manual.Count) {
        Write-WOLog ("{0} change(s) cannot be reversed automatically - undo them by hand:" -f $manual.Count) -Level WARN
        foreach ($m in ($manual | Sort-Object -Unique)) { Write-WOLog $m -Level INFO -Indent 1 }
    }
}

function Test-WORegistryPath {
    <#
        Is this string addressed at the registry provider? Journal targets are
        free-form for some kinds (a service name, an adapter name, a label such
        as 'Defender'), so anything routed to New-Item / New-ItemProperty has to
        be checked first or it lands in the FILE SYSTEM provider instead.
    #>
    param([string]$Path)
    if (-not $Path) { return $false }
    return ($Path -match '^(HKLM|HKCU|HKCR|HKU|HKCC):\\' -or $Path -match '^Registry::')
}

function ConvertTo-WORegistryValue {
    <#
        Puts a journalled value back into the shape its registry type needs.
        Everything in the journal has been through JSON, which turns a DWord
        into an Int64 and a byte array into Object[]; handing those straight to
        New-ItemProperty fails on exactly the values that matter most.
    #>
    param($Value, [string]$Type = 'String')

    if ($null -eq $Value) { return $null }
    try {
        switch ($Type) {
            'DWord' {
                # DWord is written as a signed Int32 but is logically unsigned:
                # 0xFFFFFFFF round-trips through JSON as 4294967295 and would
                # otherwise overflow. Wrap it back into the same bit pattern.
                $n = [int64]$Value
                if ($n -gt [int]::MaxValue -or $n -lt [int]::MinValue) {
                    # PowerShell has no unchecked cast; go via the raw bytes.
                    return [BitConverter]::ToInt32([BitConverter]::GetBytes($n), 0)
                }
                return [int]$n
            }
            'QWord'       { return [int64]$Value }
            # The unary comma matters: without it PowerShell unrolls the array
            # on the way out and the caller gets Object[] back, which is exactly
            # the type New-ItemProperty cannot use for these two.
            'Binary'      { return , [byte[]]@($Value | ForEach-Object { [byte]$_ }) }
            'MultiString' { return , [string[]]@($Value) }
            default       { return $Value }
        }
    } catch {
        return $Value
    }
}

function Invoke-WOLegacyRollback {
    <#
        Restores backups produced before the change journal existed.
        Kept so older Backups\ folders remain usable.
    #>
    param([Parameter(Mandatory = $true)][string]$BackupPath)

    $regs = Get-ChildItem -LiteralPath $BackupPath -Filter '*.reg' -ErrorAction SilentlyContinue
    $ok = 0; $fail = 0
    foreach ($r in $regs) {
        $res = Invoke-WONative -FilePath 'reg.exe' -Arguments @('import', "`"$($r.FullName)`"")
        if ($res.Success) { $ok++ } else { $fail++ }
    }
    Write-WOLog ("Registry: {0} imported, {1} failed" -f $ok, $fail) -Level OK

    $svcCsv = Join-Path $BackupPath 'services.csv'
    if (-not (Test-Path -LiteralPath $svcCsv)) { $svcCsv = Join-Path $BackupPath 'servisler.csv' }
    if (Test-Path -LiteralPath $svcCsv) {
        $map = @{ 'Auto' = 'auto'; 'Automatic' = 'auto'; 'Manual' = 'demand'; 'Disabled' = 'disabled'; 'Boot' = 'boot'; 'System' = 'system' }
        $restored = 0
        Import-Csv -LiteralPath $svcCsv -Encoding UTF8 | ForEach-Object {
            $cur = Get-CimInstance Win32_Service -Filter "Name='$($_.Name)'" -ErrorAction SilentlyContinue
            if ($cur -and $cur.StartMode -ne $_.StartMode -and $map.ContainsKey($_.StartMode)) {
                $res = Invoke-WONative -FilePath 'sc.exe' -Arguments @('config', $_.Name, "start=$($map[$_.StartMode])")
                if ($res.Success) { $restored++ }
            }
        }
        Write-WOLog ("{0} service start types restored" -f $restored) -Level OK
    }

    $taskCsv = Join-Path $BackupPath 'scheduled-tasks.csv'
    if (-not (Test-Path -LiteralPath $taskCsv)) { $taskCsv = Join-Path $BackupPath 'zamanli-gorevler.csv' }
    if (Test-Path -LiteralPath $taskCsv) {
        $restored = 0
        Import-Csv -LiteralPath $taskCsv -Encoding UTF8 | Where-Object { $_.State -eq 'Ready' -or $_.State -eq 'Running' } | ForEach-Object {
            try {
                $t = Get-ScheduledTask -TaskPath $_.TaskPath -TaskName $_.TaskName -ErrorAction SilentlyContinue
                if ($t -and $t.State -eq 'Disabled') {
                    Enable-ScheduledTask -TaskPath $_.TaskPath -TaskName $_.TaskName -ErrorAction Stop | Out-Null
                    $restored++
                }
            } catch { }
        }
        Write-WOLog ("{0} scheduled tasks re-enabled" -f $restored) -Level OK
    }
}

function Undo-WOJournalEntries {
    <#
        Reverses a subset of the CURRENT run's journal. Used by the postflight
        checks when a change is shown to have broken something.
    #>
    param(
        [Parameter(Mandatory = $true)][object[]]$Entries,
        [string]$Reason = ''
    )

    if ($Entries.Count -eq 0) { return 0 }
    Write-WOLog ("Auto-reverting {0} change(s): {1}" -f $Entries.Count, $Reason) -Level WARN -Indent 1

    $done = 0
    foreach ($e in ($Entries | Sort-Object seq -Descending)) {
        # Same rule as the full rollback: 'none' and 'custom' have no generic
        # reversal, and pushing them through the handlers below does damage
        # rather than nothing.
        if ($e.undo -in @('none', 'custom')) { continue }

        try {
            switch ($e.kind) {
                'registry' {
                    if (-not (Test-WORegistryPath -Path $e.target)) { break }
                    if ($e.undo -eq 'delete') {
                        Remove-ItemProperty -LiteralPath $e.target -Name $e.name -Force -ErrorAction SilentlyContinue
                        $done++
                    } elseif (Test-Path -LiteralPath $e.target) {
                        $type = if ($e.valueType) { $e.valueType } else { 'String' }
                        $val  = ConvertTo-WORegistryValue -Value $e.oldValue -Type $type
                        New-ItemProperty -LiteralPath $e.target -Name $e.name -Value $val -PropertyType $type -Force -ErrorAction Stop | Out-Null
                        $done++
                    }
                }
                'service' {
                    $map = @{ 'Auto' = 'auto'; 'Automatic' = 'auto'; 'Manual' = 'demand'; 'Disabled' = 'disabled'; 'AutomaticDelayedStart' = 'delayed-auto' }
                    $old = [string]$e.oldValue
                    if ($map.ContainsKey($old)) {
                        Invoke-WONative -FilePath 'sc.exe' -Arguments @('config', $e.target, "start=$($map[$old])") | Out-Null
                        $done++
                    }
                }
                'task' {
                    $path = Split-Path $e.target -Parent
                    if (-not $path.EndsWith('\')) { $path = "$path\" }
                    Enable-ScheduledTask -TaskPath $path -TaskName (Split-Path $e.target -Leaf) -ErrorAction SilentlyContinue | Out-Null
                    $done++
                }
            }
        } catch { }
    }

    if ($done -gt 0) {
        Add-WOTip "$done change(s) were automatically reverted because a post-run check failed: $Reason"
    }
    return $done
}
