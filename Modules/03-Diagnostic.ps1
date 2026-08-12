# ============================================================================
#  03-Diagnostic.ps1  -  One file that explains what happened
#
#  WHY THIS EXISTS
#  ---------------
#  The per-run log in Logs\ is a transcript: excellent while you are watching,
#  useless to send to somebody else. It is one file per run, it is long, and
#  the thing that actually went wrong is buried a thousand lines down.
#
#  This module keeps a single file - Logs\DSOPT-diagnostic.log - that answers
#  "what happened on this machine?" on its own:
#
#      * every run appends a status block: what ran, what it changed, what it
#        found, how long it took
#      * when anything failed, that block also carries everything worth having
#        about the failure: exception type, message, category, error id, the
#        exact script and line, the PowerShell call stack, the CLR stack, the
#        inner exception chain, the Windows error events logged during the run
#        and the tail of the run log for context
#      * only the last few runs are kept, so the file never has to be managed
#
#  The X option in the menu, or -LogX from a prompt, copies it to the Desktop
#  under a name that identifies the machine, so it can be attached to a message
#  and sent as-is.
# ============================================================================

$Script:WODiagFileName  = 'DSOPT-diagnostic.log'
$Script:WODiagFile      = $null
$Script:WODiagIncidents = New-Object System.Collections.ArrayList
$Script:WODiagNotes     = New-Object System.Collections.ArrayList
$Script:WODiagSeparator = '=============================== DSOPT RUN BOUNDARY ==============================='

# A single incident is cheap; an error inside a loop is not. These ceilings stop
# a runaway failure turning the diagnostic file into the disk-space problem it
# is supposed to help diagnose.
$Script:WODiagMaxIncidents = 60
$Script:WODiagMaxNotes     = 250

function Get-WODiagnosticFile {
    if (-not $Script:WODiagFile) {
        $dir = Join-Path $Global:WO.Root 'Logs'
        if (-not (Test-Path -LiteralPath $dir)) {
            $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction SilentlyContinue
        }
        $Script:WODiagFile = Join-Path $dir $Script:WODiagFileName
    }
    return $Script:WODiagFile
}

function Get-WODiagnosticFileName { return $Script:WODiagFileName }

# ---------------------------------------------------------------- Collection -

function Add-WODiagnosticNote {
    <#
        Every line logged at ERR level lands here, whether or not it came from a
        catch block. Cheap, and it means an error reported without an exception
        (a refused path, a failed verification) is still in the file.
    #>
    param([string]$Message = '')

    if (-not $Script:WODiagNotes) { $Script:WODiagNotes = New-Object System.Collections.ArrayList }
    if ($Script:WODiagNotes.Count -ge $Script:WODiagMaxNotes) { return }

    $null = $Script:WODiagNotes.Add([pscustomobject]@{
            Time    = Get-Date
            Module  = [string]$Global:WO.CurrentModule
            Step    = [string]$Global:WO.CurrentStep
            Message = $Message
        })
}

function Add-WODiagnosticIncident {
    <#
        Takes an ErrorRecord apart while it is still intact. By the time a run
        ends, $_ is long gone and all that survives is a message string - which
        is precisely the part that never tells you where the failure was.
    #>
    param(
        [Parameter(Position = 0)]$ErrorRecord,
        [string]$Context = '',
        [ValidateSet('Error', 'Fatal')][string]$Kind = 'Error'
    )

    if (-not $Script:WODiagIncidents) { $Script:WODiagIncidents = New-Object System.Collections.ArrayList }
    if ($Script:WODiagIncidents.Count -ge $Script:WODiagMaxIncidents) { return }

    $inc = [ordered]@{
        Time        = Get-Date
        Kind        = $Kind
        Module      = [string]$Global:WO.CurrentModule
        Step        = [string]$Global:WO.CurrentStep
        Context     = $Context
        Type        = ''
        Message     = ''
        Category    = ''
        ErrorId     = ''
        Target      = ''
        ScriptName  = ''
        LineNumber  = 0
        Line        = ''
        ScriptStack = ''
        ClrStack    = ''
        Inner       = @()
    }

    try {
        if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) {
            $ex = $ErrorRecord.Exception
            if ($ex) {
                $inc.Type     = $ex.GetType().FullName
                $inc.Message  = $ex.Message
                $inc.ClrStack = [string]$ex.StackTrace

                $chain = @()
                $inner = $ex.InnerException
                $depth = 0
                while ($inner -and $depth -lt 5) {
                    $chain += ("{0}: {1}" -f $inner.GetType().FullName, $inner.Message)
                    $inner = $inner.InnerException
                    $depth++
                }
                $inc.Inner = $chain
            }

            if ($ErrorRecord.CategoryInfo) { $inc.Category = $ErrorRecord.CategoryInfo.ToString() }
            $inc.ErrorId = [string]$ErrorRecord.FullyQualifiedErrorId
            if ($null -ne $ErrorRecord.TargetObject) {
                try { $inc.Target = [string]$ErrorRecord.TargetObject } catch { }
            }

            $ii = $ErrorRecord.InvocationInfo
            if ($ii) {
                $inc.ScriptName = [string]$ii.ScriptName
                $inc.LineNumber = [int]$ii.ScriptLineNumber
                $inc.Line       = ([string]$ii.Line).Trim()
            }
            $inc.ScriptStack = [string]$ErrorRecord.ScriptStackTrace
        }
        elseif ($ErrorRecord -is [Exception]) {
            $inc.Type     = $ErrorRecord.GetType().FullName
            $inc.Message  = $ErrorRecord.Message
            $inc.ClrStack = [string]$ErrorRecord.StackTrace
        }
        else {
            $inc.Message = [string]$ErrorRecord
        }
    } catch {
        # Capturing the failure must never itself be the failure.
        $inc.Message = "incident could not be captured in full: $($_.Exception.Message)"
    }

    $null = $Script:WODiagIncidents.Add([pscustomobject]$inc)
}

function Get-WODiagnosticIncidentCount { return @($Script:WODiagIncidents).Count }

# -------------------------------------------------------------------- Status -

function Get-WODiagnosticStatus {
    <#
        One word for the whole run, worst-first. It is the first thing in the
        file and usually the only thing that has to be read.
    #>
    $fatal   = @($Script:WODiagIncidents | Where-Object { $_.Kind -eq 'Fatal' })
    $failed  = @($Global:WO.Results | Where-Object { $_.Status -eq 'Failed' })
    $serious = @($Global:WO.Findings | Where-Object { $_.Severity -in @('Critical', 'High') })

    if ($fatal.Count)                      { return 'CRASHED' }
    if ($Global:WO.PostflightOk -eq $false) { return 'BROKEN' }
    if ($failed.Count)                     { return 'FAILED' }
    if (@($Global:WO.Errors).Count)        { return 'ERRORS' }
    if ($serious.Count)                    { return 'ATTENTION' }
    return 'OK'
}

# --------------------------------------------------------------------- Write -

function Write-WODiagnosticEntry {
    <#
        Composes this run's block and merges it into the file, keeping only the
        most recent few runs. Called from a finally block, so it runs even when
        the run itself crashed - which is exactly when it matters.
    #>
    param([switch]$Force)

    $cfg  = $Global:WO.Config
    $dcfg = if ($cfg -and $cfg.diagnostic) { $cfg.diagnostic } else { $null }
    if ($dcfg -and -not $dcfg.enabled -and -not $Force) { return $null }

    $keepRuns = 2
    $tailLines = 60
    $wantEvents = $true
    if ($dcfg) {
        if ([int]$dcfg.keepRuns -ge 1) { $keepRuns = [int]$dcfg.keepRuns }
        if ([int]$dcfg.logTail  -ge 0) { $tailLines = [int]$dcfg.logTail }
        $wantEvents = [bool]$dcfg.events
    }

    $status  = Get-WODiagnosticStatus
    $heavy   = ($status -ne 'OK')       # forensics only when there is something to explain
    $now     = Get-Date
    $elapsed = $now - $Global:WO.StartTime
    $si      = $Global:WO.SystemInfo

    # Nested on purpose: it closes over $sb, which keeps the composition below
    # readable instead of a thousand $null = $sb.AppendLine(...) calls.
    $sb = New-Object System.Text.StringBuilder
    function Add-Line {
        param([string]$Text = '')
        $null = $sb.AppendLine($Text)
    }

    # --- Header --------------------------------------------------------------
    Add-Line ("### DSOPT RUN  {0}  |  status {1}{2}" -f `
            $Global:WO.StartTime.ToString('yyyy-MM-dd HH:mm:ss'), $status,
            $(if ($Global:WO.DryRun) { '  |  SIMULATION' } else { '' }))
    Add-Line ''

    # --- Result --------------------------------------------------------------
    $done = @($Global:WO.Results | Where-Object { $_.Status -eq 'Done' }).Count
    $skip = @($Global:WO.Results | Where-Object { $_.Status -eq 'Skipped' }).Count
    $fail = @($Global:WO.Results | Where-Object { $_.Status -eq 'Failed' }).Count
    $sim  = @($Global:WO.Results | Where-Object { $_.Status -eq 'Simulated' }).Count

    Add-Line '[ RESULT ]'
    Add-Line ("  tool                : DSOPT v{0}" -f $Global:WO.Version)
    Add-Line ("  profile             : {0}{1}" -f $Global:WO.Mode, $(if ($Global:WO.DryRun) { ' (simulation - nothing was changed)' } else { '' }))
    Add-Line ("  started / finished  : {0}  ->  {1}   ({2})" -f `
            $Global:WO.StartTime.ToString('yyyy-MM-dd HH:mm:ss'), $now.ToString('HH:mm:ss'), (Format-WODuration $elapsed))
    Add-Line ("  steps               : {0} done, {1} skipped, {2} failed, {3} simulated" -f $done, $skip, $fail, $sim)
    Add-Line ("  changes journalled  : {0}" -f @($Global:WO.Journal).Count)

    # Two figures, not one. 'reclaimed' used to carry the net free-space delta,
    # which is routinely negative on a perfectly good run - a restore point
    # costs more than most clean-ups recover - and reading '-1.77 GB' next to
    # the word 'reclaimed' leads to exactly one, wrong, conclusion.
    $space = Get-WOSpaceAccounting
    Add-Line ("  deleted by clean-up : {0}" -f (Format-WOBytes $space.Deleted))
    Add-Line ("  net free space      : {0}{1}" -f `
            $(if ($space.NetChange -ge 0) { '+' } else { '' }), (Format-WOBytes $space.NetChange))
    if ($space.NetChange -lt $space.Deleted) {
        foreach ($r in $space.Reasons) { Add-Line ("      because           : {0}" -f $r) }
    }
    if ($null -ne $Global:WO.SecurityScore)    { Add-Line ("  security score      : {0}/100" -f [int]$Global:WO.SecurityScore) }
    if ($Global:WO.BootTimeMs)                 { Add-Line ("  boot time           : {0:N1} s" -f ($Global:WO.BootTimeMs / 1000)) }
    if ($null -ne $Global:WO.ReliabilityIndex) { Add-Line ("  reliability index   : {0}/10" -f $Global:WO.ReliabilityIndex) }
    Add-Line ("  restore point       : {0}" -f $(if ($Global:WO.RestorePointCreated) { 'created and verified' } else { 'none' }))
    Add-Line ("  postflight          : {0}" -f $(
            if ($null -eq $Global:WO.PostflightOk) { 'not run' }
            elseif ($Global:WO.PostflightOk)       { 'passed' }
            else                                   { 'FAILED' }))
    Add-Line ("  reboot required     : {0}" -f $(if ($Global:WO.RebootRequired) { 'yes' } else { 'no' }))
    Add-Line ("  run log             : {0}" -f $Global:WO.LogFile)
    Add-Line ("  backup folder       : {0}" -f $Global:WO.BackupDir)
    if ($Global:WO.HtmlReport) { Add-Line ("  report              : {0}" -f $Global:WO.HtmlReport) }
    Add-Line ''

    # --- Machine -------------------------------------------------------------
    Add-Line '[ MACHINE ]'
    if ($si) {
        Add-Line ("  computer / user     : {0} / {1}" -f $si.ComputerName, $si.UserName)
        Add-Line ("  os                  : {0} {1} (build {2}{3}, {4})" -f `
                $si.OSName, $si.DisplayVersion, $si.Build, $(if ($si.Revision) { ".$($si.Revision)" } else { '' }), $si.Architecture)
        # EditionID, not the localised caption: several decisions - telemetry
        # level 0 among them - behave differently per edition, and the caption
        # cannot be matched on reliably.
        if ($si.Edition) { Add-Line ("  edition             : {0}" -f $si.Edition) }
        Add-Line ("  model               : {0} {1}{2}" -f $si.Manufacturer, $si.Model, $(
                if ($si.IsLaptop) { ' [portable]' } elseif ($si.IsVirtual) { ' [virtual]' } else { ' [desktop]' }))
        Add-Line ("  cpu                 : {0} ({1}C/{2}T)" -f $si.CPU, $si.Cores, $si.Threads)
        Add-Line ("  memory              : {0} total, {1} free at start" -f (Format-WOBytes $si.RAMBytes), (Format-WOBytes $si.FreeRAMBytes))
        if ($si.Uptime) { Add-Line ("  uptime              : {0} d {1} h" -f $si.Uptime.Days, $si.Uptime.Hours) }
        Add-Line ("  powershell          : {0}" -f $si.PSVersion)
    } else {
        Add-Line ("  computer / user     : {0} / {1}" -f $env:COMPUTERNAME, $env:USERNAME)
        Add-Line  '  (system information was never collected - the run failed early)'
    }
    try {
        Add-Line ("  locale / OEM page   : {0} / {1}" -f (Get-Culture).Name, (Get-WOOemEncoding).CodePage)
    } catch { }
    Add-Line ("  elevated            : {0}" -f $(if (Test-WOAdmin) { 'yes' } else { 'NO' }))
    Add-Line ''

    # --- Volumes -------------------------------------------------------------
    $after = if ($Global:WO.VolumesAfter) { $Global:WO.VolumesAfter } else { $Global:WO.VolumesBefore }
    if ($after) {
        Add-Line '[ VOLUMES ]'
        foreach ($v in $after) {
            $b = @($Global:WO.VolumesBefore | Where-Object { $_.Letter -eq $v.Letter }) | Select-Object -First 1
            $delta = if ($b) { (' ({0}{1} this run)' -f $(if (($v.Free - $b.Free) -ge 0) { '+' } else { '' }), (Format-WOBytes ($v.Free - $b.Free))) } else { '' }
            Add-Line ("  {0}:  {1} free of {2}{3}" -f $v.Letter, (Format-WOBytes $v.Free), (Format-WOBytes $v.Size), $delta)
        }
        Add-Line ''
    }

    # --- Incidents -----------------------------------------------------------
    $incidents = @($Script:WODiagIncidents)
    if ($incidents.Count) {
        Add-Line ("[ INCIDENTS ]  {0}" -f $incidents.Count)
        $n = 0
        foreach ($i in $incidents) {
            $n++
            Add-Line ''
            Add-Line ("  --- {0}/{1}  {2}  {3}  module '{4}'  step '{5}'" -f `
                    $n, $incidents.Count, $i.Kind.ToUpper(), $i.Time.ToString('yyyy-MM-dd HH:mm:ss'), $i.Module, $i.Step)
            if ($i.Context)    { Add-Line ("      context   : {0}" -f $i.Context) }
            if ($i.Type)       { Add-Line ("      type      : {0}" -f $i.Type) }
            Add-Line             ("      message   : {0}" -f $i.Message)
            if ($i.Category)   { Add-Line ("      category  : {0}" -f $i.Category) }
            if ($i.ErrorId)    { Add-Line ("      error id  : {0}" -f $i.ErrorId) }
            if ($i.Target)     { Add-Line ("      target    : {0}" -f $i.Target) }
            if ($i.ScriptName) { Add-Line ("      at        : {0} : line {1}" -f $i.ScriptName, $i.LineNumber) }
            if ($i.Line)       { Add-Line ("      source    : {0}" -f $i.Line) }
            foreach ($inner in @($i.Inner)) { Add-Line ("      inner     : {0}" -f $inner) }
            if ($i.ScriptStack) {
                Add-Line  '      call stack:'
                foreach ($l in ($i.ScriptStack -split "`r?`n")) {
                    if ($l.Trim()) { Add-Line ("          {0}" -f $l.Trim()) }
                }
            }
            if ($i.ClrStack) {
                Add-Line  '      clr stack :'
                foreach ($l in (@($i.ClrStack -split "`r?`n") | Select-Object -First 12)) {
                    if ($l.Trim()) { Add-Line ("          {0}" -f $l.Trim()) }
                }
            }
        }
        Add-Line ''
    }

    # --- Error lines ---------------------------------------------------------
    $notes = @($Script:WODiagNotes)
    if ($notes.Count) {
        Add-Line ("[ ERROR LINES ]  {0}" -f $notes.Count)
        foreach ($e in $notes) {
            Add-Line ("  {0}  [{1}/{2}]  {3}" -f $e.Time.ToString('HH:mm:ss'), $e.Module, $e.Step, $e.Message)
        }
        Add-Line ''
    }

    # --- Failed steps --------------------------------------------------------
    $failedSteps = @($Global:WO.Results | Where-Object { $_.Status -eq 'Failed' })
    if ($failedSteps.Count) {
        Add-Line ("[ FAILED STEPS ]  {0}" -f $failedSteps.Count)
        foreach ($f in $failedSteps) {
            Add-Line ("  [{0}] {1}" -f $f.Category, $f.Action)
            if ($f.Detail) { Add-Line ("      {0}" -f $f.Detail) }
        }
        Add-Line ''
    }

    # --- Skipped steps -------------------------------------------------------
    # The single most useful section for anyone trying to work out why a run
    # achieved less than expected, and the one the summary used to reduce to a
    # bare count. A clean-up that reclaimed nothing and a health scan that never
    # ran are both explained here, or nowhere.
    $skippedSteps = @($Global:WO.Results | Where-Object { $_.Status -eq 'Skipped' })
    if ($skippedSteps.Count) {
        Add-Line ("[ SKIPPED STEPS ]  {0}" -f $skippedSteps.Count)
        foreach ($g in ($skippedSteps | Group-Object Detail | Sort-Object Count -Descending)) {
            Add-Line ("  {0} x  {1}" -f $g.Count, $(if ($g.Name) { $g.Name } else { 'no reason recorded' }))
            foreach ($s in $g.Group) {
                Add-Line ("        [{0}] {1}" -f $s.Category, $s.Action)
            }
        }
        Add-Line ''
    }

    # --- Findings ------------------------------------------------------------
    $order = @{ 'Critical' = 0; 'High' = 1; 'Medium' = 2; 'Low' = 3; 'Info' = 4 }
    $allFindings = @($Global:WO.Findings)
    $findings = @($allFindings | Where-Object { $_.Severity -in @('Critical', 'High', 'Medium') } |
                  Sort-Object { $order[$_.Severity] })
    if ($findings.Count) {
        Add-Line ("[ FINDINGS ]  {0} of {1} (Critical/High/Medium)" -f $findings.Count, $allFindings.Count)
        foreach ($f in $findings) {
            Add-Line ("  [{0,-8}] {1}" -f $f.Severity, $f.Title)
            if ($f.Detail) { Add-Line ("      {0} :: {1}" -f $f.Category, $f.Detail) }
            if ($f.Remedy) { Add-Line ("      remedy: {0}" -f $f.Remedy) }
        }

        # 'x of y' with no account of the missing ones reads as a filter bug.
        # They are titles only - the full text is in the HTML report - but the
        # difference between the two counts is no longer unexplained.
        $lesser = @($allFindings | Where-Object { $_.Severity -in @('Low', 'Info') } |
                    Sort-Object { $order[$_.Severity] })
        if ($lesser.Count) {
            Add-Line ("  ... and {0} further finding(s) below Medium, listed in full in the HTML report:" -f $lesser.Count)
            foreach ($f in $lesser) {
                Add-Line ("      [{0,-8}] {1}" -f $f.Severity, $f.Title)
            }
        }
        Add-Line ''
    }

    # --- Windows error events ------------------------------------------------
    if ($heavy -and $wantEvents) {
        $events = @()
        try {
            $events = @(Get-WinEvent -FilterHashtable @{
                    LogName   = 'System', 'Application'
                    Level     = 1, 2
                    StartTime = $Global:WO.StartTime
                } -MaxEvents 40 -ErrorAction Stop)
        } catch { }

        Add-Line '[ WINDOWS ERROR EVENTS DURING THIS RUN ]'
        if ($events.Count -eq 0) {
            Add-Line '  none'
        } else {
            foreach ($e in ($events | Sort-Object TimeCreated)) {
                Add-Line ("  {0}  {1,-11}  {2} ({3})" -f $e.TimeCreated.ToString('HH:mm:ss'), $e.LogName, $e.ProviderName, $e.Id)
                $msg = ''
                try { $msg = ($e.Message -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 2) -join ' ' } catch { }
                if ($msg) { Add-Line ("      {0}" -f $msg.Trim()) }
            }
        }
        Add-Line ''
    }

    # --- Log tail ------------------------------------------------------------
    if ($heavy -and $tailLines -gt 0 -and $Global:WO.LogFile -and (Test-Path -LiteralPath $Global:WO.LogFile)) {
        try {
            $tail = @(Get-Content -LiteralPath $Global:WO.LogFile -Tail $tailLines -Encoding UTF8 -ErrorAction Stop)
            Add-Line ("[ LOG TAIL ]  last {0} line(s) of {1}" -f $tail.Count, (Split-Path $Global:WO.LogFile -Leaf))
            foreach ($l in $tail) { Add-Line ("  {0}" -f $l) }
            Add-Line ''
        } catch { }
    }

    # --- Tips ----------------------------------------------------------------
    if (@($Global:WO.Tips).Count) {
        Add-Line '[ NOTES ]'
        foreach ($t in $Global:WO.Tips) { Add-Line ("  - {0}" -f $t) }
        Add-Line ''
    }

    # --- Merge, keeping only the most recent runs ----------------------------
    $path = Get-WODiagnosticFile
    $previous = @()
    if (Test-Path -LiteralPath $path) {
        try {
            $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop
            $previous = @($raw -split [regex]::Escape($Script:WODiagSeparator) | Where-Object { $_.Trim() })
        } catch { }
    }

    $blocks = @($previous) + @($sb.ToString().TrimEnd())
    if ($blocks.Count -gt $keepRuns) {
        $blocks = @($blocks[($blocks.Count - $keepRuns)..($blocks.Count - 1)])
    }

    $nl = [Environment]::NewLine
    $out = ''
    foreach ($b in $blocks) {
        $out += $Script:WODiagSeparator + $nl + $b.Trim() + $nl + $nl
    }

    try {
        [IO.File]::WriteAllText($path, $out, (New-Object Text.UTF8Encoding($true)))

        # Everything in this block is now on disk. Clearing the buffers means a
        # second call in the same process (a rollback after a run, a test
        # harness) describes what happened since, not the same failure twice.
        $Script:WODiagIncidents.Clear()
        $Script:WODiagNotes.Clear()

        Write-WOLog ("Diagnostic file updated ({0} run(s) kept): {1}" -f $blocks.Count, (Split-Path $path -Leaf)) -Level DEBUG
        if ($status -ne 'OK') {
            Write-WOLog ("This run is recorded as {0} in {1}. To send it: run DSOptLauncher.exe and press X." -f $status, (Split-Path $path -Leaf)) -Level WARN
        }
    } catch {
        Write-WOLog ("Could not write the diagnostic file: {0}" -f $_.Exception.Message) -Level WARN
        return $null
    }
    return $path
}

# -------------------------------------------------------------------- Export -

function Export-WODiagnostic {
    <#
        Copies the diagnostic file to the Desktop under a name that says which
        machine it came from, ready to be attached to a message.
    #>
    param([switch]$Redact)

    $src = Get-WODiagnosticFile
    if (-not (Test-Path -LiteralPath $src)) {
        Write-WOLog 'There is no diagnostic file yet.' -Level WARN
        Write-WOLog 'It is written at the end of every maintenance run - run one first.' -Level INFO -Indent 1
        return $null
    }

    $desktop = ''
    try { $desktop = [Environment]::GetFolderPath('Desktop') } catch { }
    if (-not $desktop -or -not (Test-Path -LiteralPath $desktop)) {
        $desktop = Join-Path $env:USERPROFILE 'Desktop'
    }
    if (-not (Test-Path -LiteralPath $desktop)) {
        Write-WOLog ("The Desktop folder could not be found: {0}" -f $desktop) -Level ERR
        return $null
    }

    $dest = Join-Path $desktop ("DSOPT-diagnostic-{0}-{1}.log" -f $env:COMPUTERNAME, (Get-Date -Format 'yyyyMMdd-HHmmss'))

    try {
        $text = Get-Content -LiteralPath $src -Raw -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-WOLog ("The diagnostic file could not be read: {0}" -f $_.Exception.Message) -Level ERR
        return $null
    }

    if ($Redact) {
        foreach ($k in @($env:USERNAME, $env:COMPUTERNAME)) {
            if ($k) { $text = $text -replace [regex]::Escape($k), $(if ($k -eq $env:USERNAME) { 'USER' } else { 'COMPUTER' }) }
        }
    }

    try {
        [IO.File]::WriteAllText($dest, $text, (New-Object Text.UTF8Encoding($true)))
    } catch {
        Write-WOLog ("The file could not be written to the Desktop: {0}" -f $_.Exception.Message) -Level ERR
        return $null
    }

    # Tell the operator what they are about to send
    $runs = @($text -split [regex]::Escape($Script:WODiagSeparator) | Where-Object { $_.Trim() })
    $size = (Get-Item -LiteralPath $dest).Length

    Write-WOSection 'DIAGNOSTIC FILE' 'Copied to the Desktop, ready to send'
    Write-WOLog ("File     : {0}" -f $dest) -Level OK
    Write-WOLog ("Contains : {0} run(s), {1}" -f $runs.Count, (Format-WOBytes $size)) -Level INFO
    foreach ($r in $runs) {
        $head = @($r -split "`r?`n" | Where-Object { $_ -match '^### DSOPT RUN' }) | Select-Object -First 1
        if ($head) { Write-WOLog ($head -replace '^###\s*', '') -Level INFO -Indent 1 }
    }
    if ($Redact) {
        Write-WOLog 'User name and computer name were replaced (-Redact).' -Level INFO
    } else {
        Write-WOLog 'It contains this machine name, user name and file paths. Use -Redact to strip them.' -Level INFO
    }

    return $dest
}
