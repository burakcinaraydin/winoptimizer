# ============================================================================
#  00-Core.ps1  -  Core infrastructure: logging, profiles, guarded execution,
#                  registry/service helpers, size accounting, concurrency lock.
#
#  Every mutating helper in this file routes through Assert-WOCanMutate and
#  records what it did in the change journal (02-Journal.ps1), so that
#  -Rollback can reverse it precisely -- including values that did not exist
#  before and therefore have to be DELETED rather than restored.
# ============================================================================

$Script:WOLevelColour = @{
    'INFO'  = 'Gray'
    'STEP'  = 'Cyan'
    'OK'    = 'Green'
    'WARN'  = 'Yellow'
    'ERR'   = 'Red'
    'SKIP'  = 'DarkGray'
    'SIM'   = 'Magenta'
    'DEBUG' = 'DarkGray'
}

$Script:WOProfileRank = @{ 'Safe' = 1; 'Balanced' = 2; 'Aggressive' = 3 }

# --------------------------------------------------------------- Formatting --

function Format-WOBytes {
    param([double]$Bytes)
    if ($null -eq $Bytes) { return '0 B' }
    $sign = ''
    if ($Bytes -lt 0) { $sign = '-'; $Bytes = [Math]::Abs($Bytes) }
    if     ($Bytes -ge 1TB) { return ('{0}{1:N2} TB' -f $sign, ($Bytes / 1TB)) }
    elseif ($Bytes -ge 1GB) { return ('{0}{1:N2} GB' -f $sign, ($Bytes / 1GB)) }
    elseif ($Bytes -ge 1MB) { return ('{0}{1:N1} MB' -f $sign, ($Bytes / 1MB)) }
    elseif ($Bytes -ge 1KB) { return ('{0}{1:N1} KB' -f $sign, ($Bytes / 1KB)) }
    else                    { return ('{0}{1:N0} B'  -f $sign, $Bytes) }
}

function Format-WODuration {
    param([TimeSpan]$Span)
    if ($Span.TotalMinutes -lt 1) { return ('{0:N1} s' -f $Span.TotalSeconds) }
    if ($Span.TotalHours   -lt 1) { return ('{0:N0} min {1:N0} s' -f $Span.Minutes, $Span.Seconds) }
    return ('{0:N0} h {1:N0} min' -f $Span.Hours, $Span.Minutes)
}

# --------------------------------------------------------------------- Log ---
#
#  The log file is written lazily. Nothing reaches the disk until the run
#  commits to doing actual work (Confirm-WOLogSession), so opening the menu and
#  pressing 0 leaves no file behind. A one-line orphan log records nothing, but
#  it still counts against the retention limit and pushes a real log out of it.
#
#  Console visibility and file content are two separate decisions: -Quiet and
#  -Detailed shape what a human watches go past, while the file always receives
#  every level. DEBUG carries the output of every external command, which is
#  exactly what a post-mortem needs and exactly what nobody remembers to enable
#  in advance.

$Script:WOLogBuffer    = New-Object System.Collections.ArrayList
$Script:WOLogCommitted = $false

function Write-WOLogFileLine {
    param([string]$Text = '')

    if (-not $Global:WO.LogFile) { return }
    if (-not $Script:WOLogCommitted) {
        $null = $Script:WOLogBuffer.Add($Text)
        return
    }
    try {
        Add-Content -LiteralPath $Global:WO.LogFile -Value $Text -Encoding UTF8 -ErrorAction Stop
    } catch { }
}

function Confirm-WOLogSession {
    <#
        Creates the log file and flushes everything buffered so far. Called at
        the point a run starts doing real work: running modules, rolling back,
        registering the scheduled task, collecting a support bundle. Read-only
        viewers - the menu itself, the status dashboard, the provider list -
        deliberately never call it and so leave no trace.
    #>
    if ($Script:WOLogCommitted -or -not $Global:WO.LogFile) { return }
    $Script:WOLogCommitted = $true

    if ($Script:WOLogBuffer.Count -gt 0) {
        try {
            Add-Content -LiteralPath $Global:WO.LogFile -Value @($Script:WOLogBuffer) -Encoding UTF8 -ErrorAction Stop
        } catch { }
        $Script:WOLogBuffer.Clear()
    }
}

function Write-WOLog {
    param(
        [Parameter(Position = 0)][string]$Message = '',
        [ValidateSet('INFO', 'STEP', 'OK', 'WARN', 'ERR', 'SKIP', 'SIM', 'DEBUG')]
        [string]$Level = 'INFO',
        [int]$Indent = 0
    )

    $prefix = switch ($Level) {
        'STEP'  { '  >' }
        'OK'    { '  +' }
        'WARN'  { '  !' }
        'ERR'   { '  x' }
        'SKIP'  { '  -' }
        'SIM'   { '  ~' }
        'DEBUG' { '  .' }
        default { '   ' }
    }
    $pad  = ' ' * ($Indent * 2)
    $line = "$prefix $pad$Message"

    $onConsole = -not $Global:WO.Quiet
    if ($Level -eq 'DEBUG' -and -not $Global:WO.Verbose) { $onConsole = $false }
    if ($onConsole) {
        Write-Host $line -ForegroundColor $Script:WOLevelColour[$Level]
    }

    # Full date, not just the clock: a run started at 23:50 crosses midnight,
    # and the date in the file name then describes only its first few minutes.
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Write-WOLogFileLine ("[$stamp][$Level] $pad$Message")

    # Everything reported as an error is also collected for the diagnostic file,
    # including the errors that never raised an exception and so never reached a
    # catch block. try/catch because 00-Core is loaded before 03-Diagnostic.
    if ($Level -eq 'ERR') {
        try { Add-WODiagnosticNote -Message $Message } catch { }
    }
}

function Write-WOSection {
    param([Parameter(Mandatory = $true)][string]$Title, [string]$Subtitle = '')
    $bar = '=' * 76
    if (-not $Global:WO.Quiet) {
        Write-Host ''
        Write-Host $bar -ForegroundColor DarkCyan
        Write-Host ("  $Title") -ForegroundColor White
        if ($Subtitle) { Write-Host ("  $Subtitle") -ForegroundColor DarkGray }
        Write-Host $bar -ForegroundColor DarkCyan
    }

    Write-WOLogFileLine ''
    Write-WOLogFileLine $bar
    Write-WOLogFileLine ("  $Title")
    if ($Subtitle) { Write-WOLogFileLine ("  $Subtitle") }
    Write-WOLogFileLine $bar

    $Global:WO.CurrentModule = $Title
}

function Write-WOBanner {
    if ($Global:WO.Quiet) { return }
    $art = @'
    ____   ____    ___   ____   _____
   |  _ \ / ___|  / _ \ |  _ \ |_   _|
   | | | |\___ \ | | | || |_) |  | |
   | |_| | ___) || |_| ||  __/   | |
   |____/ |____/  \___/ |_|      |_|
'@
    Write-Host $art -ForegroundColor Cyan
    Write-Host ("   Delta-log & State-Aware Windows Optimizer  v{0}" -f $Global:WO.Version) -ForegroundColor White
    Write-Host  "   Built to be run periodically. Back up first, change second." -ForegroundColor DarkGray
    Write-Host ''
}

# ----------------------------------------------------------------- Privilege -

function Test-WOAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ------------------------------------------------------------------ Profiles -

function Get-WOProfileRank {
    param([string]$Name)
    if ($Script:WOProfileRank.ContainsKey($Name)) { return $Script:WOProfileRank[$Name] }
    return 1
}

function Test-WOProfileAllows {
    param([string]$MinProfile = 'Safe')
    return ((Get-WOProfileRank $Global:WO.Mode) -ge (Get-WOProfileRank $MinProfile))
}

# ------------------------------------------------------------------- Results -

function Add-WOResult {
    param(
        [string]$Name,
        [string]$Category = 'General',
        [ValidateSet('Done', 'Skipped', 'Warning', 'Failed', 'Simulated')][string]$Status = 'Done',
        [string]$Detail = '',
        [double]$Freed = 0,
        [TimeSpan]$Duration = [TimeSpan]::Zero
    )
    $null = $Global:WO.Results.Add([pscustomobject]@{
            Time     = Get-Date
            Category = $Category
            Action   = $Name
            Status   = $Status
            Detail   = $Detail
            Freed    = $Freed
            Duration = $Duration
        })
}

function Add-WOTip {
    param([Parameter(Mandatory = $true)][string]$Text)
    if ($Global:WO.Tips -notcontains $Text) { $null = $Global:WO.Tips.Add($Text) }
}

function Add-WOFinding {
    <#
        A finding is something the tool noticed but did not (or could not)
        change: a security weakness, a drift, a risk. Findings feed the
        report, the notifications and the exit summary.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [ValidateSet('Info', 'Low', 'Medium', 'High', 'Critical')][string]$Severity = 'Info',
        [string]$Category = 'General',
        [string]$Detail = '',
        [string]$Remedy = ''
    )
    $null = $Global:WO.Findings.Add([pscustomobject]@{
            Title    = $Title
            Severity = $Severity
            Category = $Category
            Detail   = $Detail
            Remedy   = $Remedy
        })
    if ($Severity -in @('High', 'Critical')) {
        Write-WOLog ("[{0}] {1}" -f $Severity.ToUpper(), $Title) -Level WARN -Indent 1
    }
}

# ------------------------------------------------------- Central step runner -

function Invoke-WOAction {
    <#
        Runs a single optimisation step safely:
          - honours the profile floor and any policy override
          - skips steps aimed at a surface this Windows edition never shipped
          - does nothing in simulation (-DryRun) mode
          - honours preflight blocks (e.g. do not stress a failing disk)
          - traps errors so one bad step never stops the run
          - records duration and outcome for the report
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Script,
        [string]$Key = '',
        [ValidateSet('Safe', 'Balanced', 'Aggressive')][string]$MinProfile = 'Safe',
        [string]$Category = 'General',
        [switch]$RequiresReboot,
        [switch]$AskUser,
        [string]$Warning = '',

        # The Windows surface this step targets, if it targets one at all
        # (Copilot, Recall, Widgets, Store, BitLocker, ...). When the edition
        # does not ship it, the step is skipped with the reason rather than
        # writing policy values for a feature that does not exist and then
        # reporting it as turned off. See Test-WOPlatformSupports.
        [string]$Surface = '',
        # A step may depend on more than one capability: the DISM scans need
        # both an idle disk and a component store that is not mid-transaction.
        # A bare string still binds, so every existing -Requires 'HeavyDisk'
        # call site keeps working unchanged.
        [ValidateSet('None', 'HeavyDisk', 'HeavyCpu', 'Network', 'Reboot')][string[]]$Requires = @('None')
    )

    if (-not $Key) { $Key = ($Name -replace '[^A-Za-z0-9]', '') }
    $Global:WO.CurrentStep = $Key

    # --- Policy override from Profiles\*.json --------------------------------
    $override = Get-WOStepPolicy -Key $Key
    switch ($override) {
        'off' {
            Write-WOLog "$Name  ->  disabled by policy profile" -Level SKIP
            Add-WOResult -Name $Name -Category $Category -Status 'Skipped' -Detail 'Disabled by policy profile'
            return
        }
        'on'      { $MinProfile = 'Safe'; $AskUser = $false }
        'askuser' { $MinProfile = 'Safe'; $AskUser = $true }
    }

    if (-not (Test-WOProfileAllows $MinProfile)) {
        Write-WOLog "$Name  ->  skipped (needs at least the '$MinProfile' profile)" -Level SKIP
        Add-WOResult -Name $Name -Category $Category -Status 'Skipped' -Detail "Requires profile: $MinProfile"
        return
    }

    # --- Does this edition even have the thing the step targets? -------------
    # Deliberately after the policy override: 'on' still forces the step, so an
    # operator who knows the surface was added by hand after installation can
    # say so. Deliberately fail-open: an unrecognised surface name, or a probe
    # that throws on a locked-down machine, must never silently disable a step.
    if ($Surface -and $override -ne 'on') {
        $present = $true
        try { $present = [bool](Test-WOPlatformSupports -Feature $Surface) } catch { $present = $true }
        if (-not $present) {
            $why = try { Get-WOSurfaceAbsenceReason -Feature $Surface } catch { "$Surface is not present" }
            Write-WOLog "$Name  ->  not applicable: $why" -Level SKIP
            Add-WOResult -Name $Name -Category $Category -Status 'Skipped' -Detail "Not applicable: $why"
            return
        }
    }

    foreach ($capability in @($Requires | Where-Object { $_ -and $_ -ne 'None' })) {
        $block = Test-WOBlocked -Capability $capability
        if ($block) {
            Write-WOLog "$Name  ->  blocked by preflight: $block" -Level SKIP
            Add-WOResult -Name $Name -Category $Category -Status 'Skipped' -Detail "Preflight block ($capability): $block"
            return
        }
    }

    if ($AskUser) {
        if ($Global:WO.Silent) {
            # -AskUser means "a human has to decide this one". With nobody there
            # to ask, the only honest answer is no. It used to run anyway, which
            # meant a scheduled -Silent -Mode Aggressive run cleared the event
            # logs, deleted Windows.old and turned off location services with
            # nobody having agreed to any of it.
            #
            # A policy profile still overrides this: "EventLogs": "on" in
            # Profiles\*.json clears $AskUser above and the step runs.
            Write-WOLog "$Name  ->  skipped (needs confirmation, and -Silent cannot ask)" -Level SKIP
            Add-WOResult -Name $Name -Category $Category -Status 'Skipped' `
                         -Detail 'Needs confirmation; not asked in silent mode. Force it with a policy profile.'
            return
        }
        if ($Warning) { Write-WOLog $Warning -Level WARN }
        if (-not (Confirm-WOAction "Run '$Name'?")) {
            Write-WOLog "$Name  ->  skipped by user" -Level SKIP
            Add-WOResult -Name $Name -Category $Category -Status 'Skipped' -Detail 'Declined by user'
            return
        }
    }

    if ($Global:WO.DryRun) {
        Write-WOLog "$Name  ->  SIMULATION (nothing changed)" -Level SIM
        Add-WOResult -Name $Name -Category $Category -Status 'Simulated'
        # The body still runs so that simulated writes can be reported; every
        # mutating helper checks DryRun itself and only logs.
        try { & $Script } catch {
            Write-WOLog ("simulation error: {0}" -f $_.Exception.Message) -Level DEBUG -Indent 1
        }
        return
    }

    Write-WOLog $Name -Level STEP
    $before = $Global:WO.Freed
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        & $Script
        $sw.Stop()
        $gain = $Global:WO.Freed - $before
        $msg = "done ({0})" -f (Format-WODuration $sw.Elapsed)
        if ($gain -gt 0) { $msg += " - reclaimed: {0}" -f (Format-WOBytes $gain) }
        Write-WOLog $msg -Level OK -Indent 1
        Add-WOResult -Name $Name -Category $Category -Status 'Done' -Freed $gain -Duration $sw.Elapsed
        if ($RequiresReboot) {
            $Global:WO.RebootRequired = $true
            Add-WOTip "'$Name' needs a restart to take full effect."
        }
    } catch {
        $sw.Stop()
        # Capture the ErrorRecord while it is still intact - by the end of the
        # run all that survives is a message string, which is exactly the part
        # that never says where the failure was.
        try { Add-WODiagnosticIncident -ErrorRecord $_ -Context "step '$Name' in category '$Category'" } catch { }
        Write-WOLog ("error: {0}" -f $_.Exception.Message) -Level ERR -Indent 1
        Add-WOResult -Name $Name -Category $Category -Status 'Failed' -Detail $_.Exception.Message -Duration $sw.Elapsed
        $null = $Global:WO.Errors.Add("[$Category] $Name : $($_.Exception.Message)")
    } finally {
        $Global:WO.CurrentStep = ''
        Save-WOJournal -Incremental
    }
}

function Confirm-WOAction {
    param([Parameter(Mandatory = $true)][string]$Question, [switch]$DefaultYes)
    if ($Global:WO.Silent) { return [bool]$DefaultYes }
    $hint = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    while ($true) {
        Write-Host ("  ? $Question $hint ") -ForegroundColor Yellow -NoNewline
        $a = Read-Host
        if ([string]::IsNullOrWhiteSpace($a)) { return [bool]$DefaultYes }
        switch -Regex ($a.Trim().ToLower()) {
            '^(y|yes)$' { return $true }
            '^(n|no)$'  { return $false }
            default { Write-Host '    Please answer Y or N.' -ForegroundColor DarkGray }
        }
    }
}

function Assert-WOCanMutate {
    <#
        Single gate every mutating helper passes through. In simulation mode it
        logs the intended change and returns $false, so a helper that forgets
        its own DryRun check still cannot write anything.
    #>
    param([Parameter(Mandatory = $true)][string]$What)

    if ($Global:WO.DryRun) {
        Write-WOLog ("SIM: {0}" -f $What) -Level SIM -Indent 1
        $null = $Global:WO.SimulatedChanges.Add($What)
        return $false
    }
    $Global:WO.MutationCount++
    return $true
}

# --------------------------------------------------------- External commands -

$Script:WOOemEncoding = $null

function Get-WOOemEncoding {
    <#
        Console programs write their redirected output in the machine's OEM
        code page. That is 857 on a Turkish install, 852 on a Polish one, 437
        on a US one -- it is NOT a constant, and it is not UTF-8.

        Decoding it as a hard-coded 850 turns every accented and non-Latin-1
        letter in the output of DISM, netsh, pnputil, powercfg and winget into
        mojibake, both in the log and in the regular expressions that parse that
        output to decide what to do next.

        This comment is deliberately pure ASCII, as is every other file in the
        project. PowerShell 5.1 reads a .ps1 with no byte-order mark using the
        machine's ANSI code page, so a UTF-8 source file without a BOM decodes
        differently on a Turkish machine than on a US one. Keeping the sources
        ASCII-only means the question never arises; Tests\Run-Tests.ps1 asserts
        it so it cannot regress.

        Read from the same place the console reads it, with progressively
        weaker fallbacks so this can never throw and never stops a run.
    #>
    if ($Script:WOOemEncoding) { return $Script:WOOemEncoding }

    $cp = 0
    try {
        $cp = [int](Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage' -Name 'OEMCP' -ErrorAction Stop).OEMCP
    } catch { }
    if ($cp -le 0) {
        try { $cp = [int][System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage } catch { }
    }

    $enc = $null
    if ($cp -eq 65001) {
        $enc = New-Object Text.UTF8Encoding($false)
    } elseif ($cp -gt 0) {
        # PowerShell 7 only carries the code pages its encoding provider has
        # registered; ask, do not assume.
        try { $enc = [Text.Encoding]::GetEncoding($cp) } catch { }
    }
    if (-not $enc) {
        try { $enc = [Console]::OutputEncoding } catch { }
    }
    if (-not $enc) { $enc = [Text.Encoding]::Default }

    $Script:WOOemEncoding = $enc
    return $enc
}

function Invoke-WONative {
    <#
        Runs an external executable, captures both streams without deadlocking,
        logs the output and returns the exit code.

        Both streams are read concurrently with ReadToEndAsync. Reading one to
        EOF before touching the other (the obvious implementation) deadlocks as
        soon as the child fills the other pipe's buffer -- which DISM, pnputil
        and winget all do.

        WHY NOT BeginOutputReadLine + Register-ObjectEvent
        --------------------------------------------------
        That was the previous implementation and it SHUFFLED THE OUTPUT.
        Register-ObjectEvent -Action dispatches each handler through
        PowerShell's event infrastructure onto the thread pool, so the order in
        which the handlers reached the queue was not the order in which the
        child wrote the lines. Measured against pnputil /enum-drivers: all 801
        lines arrived, and 357 of them were in the wrong position.

        Nothing that matched a single line ever noticed, which is why this
        survived so long. Anything that reads a RECORD did: ConvertFrom-WOPnpUtil
        splits the driver list on 'Published Name' and then reads Provider Name,
        Class Name and Driver Version out of each block, so shuffled lines
        attributed a package to the wrong vendor entirely -- and
        Remove-WOOldDrivers groups by exactly those fields to decide which
        driver packages are superseded and can be deleted.

        ReadToEndAsync gives one ordered string per stream, and the runtime
        drains both at once, so it is deadlock-free for the same reason the
        callbacks were.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [switch]$Stream,
        [int]$TimeoutSeconds = 0,
        [int[]]$SuccessCodes = @(0)
    )

    $exe = $FilePath
    if (-not (Split-Path $exe -IsAbsolute)) {
        $cmd = Get-Command $FilePath -ErrorAction SilentlyContinue
        if ($cmd) { $exe = $cmd.Source }
    }
    Write-WOLog ("running: {0} {1}" -f (Split-Path $exe -Leaf), ($Arguments -join ' ')) -Level DEBUG -Indent 1

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = $exe
    $psi.Arguments              = ($Arguments -join ' ')
    $psi.UseShellExecute        = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.CreateNoWindow         = $true
    $oem = Get-WOOemEncoding
    $psi.StandardOutputEncoding = $oem
    $psi.StandardErrorEncoding  = $oem

    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi

    $exited  = $true
    $outText = ''
    $errText = ''

    try {
        $null = $p.Start()

        # Start both reads before waiting on either. This is the whole
        # deadlock-avoidance strategy: the runtime pumps both pipes in parallel.
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()

        if ($TimeoutSeconds -gt 0) {
            $exited = $p.WaitForExit($TimeoutSeconds * 1000)
            if (-not $exited) {
                try { $p.Kill() } catch { }
                $p.WaitForExit(5000) | Out-Null
            }
        } else {
            $p.WaitForExit()
        }

        # Exiting or being killed closes the pipes, so both tasks complete
        # either way. The bound is belt and braces for the case where a
        # grandchild process inherited the handle and is still holding it open.
        try { if ($outTask.Wait(15000)) { $outText = [string]$outTask.Result } } catch { }
        try { if ($errTask.Wait(5000))  { $errText = [string]$errTask.Result } } catch { }
    } finally {
        if (-not $exited) { try { $p.Dispose() } catch { } }
    }

    if (-not $exited) {
        throw "Process did not finish within $TimeoutSeconds seconds and was terminated: $FilePath"
    }

    $outLines = @($outText.TrimEnd() -split "`r?`n")
    if ($Stream) {
        foreach ($line in $outLines) {
            $t = "$line".Trim()
            if ($t -and $t -notmatch '^\[=*\s*\d*%?\s*=*\]$') {
                Write-WOLog $t -Level DEBUG -Indent 2
            }
        }
    }

    $code = $p.ExitCode
    $p.Dispose()

    $err = $errText.TrimEnd()
    if ($err.Trim()) { Write-WOLog ("stderr: " + $err.Trim()) -Level DEBUG -Indent 2 }
    if ($SuccessCodes -notcontains $code) {
        Write-WOLog ("exit code {0} (expected: {1})" -f $code, ($SuccessCodes -join ',')) -Level WARN -Indent 1
    }

    return [pscustomobject]@{
        ExitCode = $code
        Output   = ($outLines -join [Environment]::NewLine)
        Error    = $err
        Success  = ($SuccessCodes -contains $code)
    }
}

# -------------------------------------------------------------- Parallel map -

function Invoke-WOParallel {
    <#
        Runs a scriptblock against every input item on a runspace pool and
        returns the collected results. Used for read-only, network-bound or
        IO-bound fan-out (DNS benchmark, inventory collection, path sizing).

        The scriptblock must be self-contained: runspaces have no access to
        module functions or $Global:WO, and must not log.
    #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$InputObject,
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock,
        [int]$ThrottleLimit = 8,
        [int]$TimeoutSeconds = 300
    )

    if ($null -eq $InputObject -or $InputObject.Count -eq 0) { return @() }
    $throttle = [Math]::Max(1, [Math]::Min($ThrottleLimit, $InputObject.Count))

    $pool = [RunspaceFactory]::CreateRunspacePool(1, $throttle)
    $pool.ApartmentState = 'MTA'
    $pool.Open()

    $jobs = @()
    try {
        foreach ($item in $InputObject) {
            $ps = [PowerShell]::Create()
            $ps.RunspacePool = $pool
            $null = $ps.AddScript($ScriptBlock).AddArgument($item)
            $jobs += [pscustomobject]@{ Shell = $ps; Handle = $ps.BeginInvoke(); Item = $item }
        }

        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        $results = @()
        foreach ($j in $jobs) {
            $remaining = [Math]::Max(0, ($deadline - (Get-Date)).TotalMilliseconds)
            if (-not $j.Handle.AsyncWaitHandle.WaitOne([int]$remaining)) {
                try { $j.Shell.Stop() } catch { }
                continue
            }
            try { $results += $j.Shell.EndInvoke($j.Handle) } catch { }
        }
        return $results
    } finally {
        foreach ($j in $jobs) { try { $j.Shell.Dispose() } catch { } }
        $pool.Close(); $pool.Dispose()
    }
}

# ------------------------------------------------------------ Files and size -

function Get-WOFolderSize {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    try {
        $m = Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
             Measure-Object -Property Length -Sum
        if ($m.Sum) { return [double]$m.Sum }
    } catch { }
    return 0
}

function Remove-WOPathContent {
    <#
        Deletes the CONTENTS of a folder (not the folder itself).
        Files in use are skipped; reclaimed space is added to the global tally.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Label = '',
        [int]$OlderThanDays = 0,
        [string[]]$ExcludeName = @(),
        [switch]$RemoveRoot
    )

    $expanded = [Environment]::ExpandEnvironmentVariables($Path)
    if (-not (Test-Path -LiteralPath $expanded)) {
        Write-WOLog ("{0}: not present, skipped" -f ($(if ($Label) { $Label } else { $expanded }))) -Level DEBUG -Indent 1
        return 0
    }

    # Hard guard - never delete a system root
    $guard = @('C:\', 'C:\Windows', 'C:\Program Files', 'C:\Program Files (x86)', 'C:\Users', $env:SystemDrive, $env:SystemRoot)
    if ($guard -contains $expanded.TrimEnd('\')) {
        Write-WOLog ("SAFETY: refused to clear a protected path -> {0}" -f $expanded) -Level ERR -Indent 1
        return 0
    }

    # Crash dumps are out of scope for this tool by design - never touch them.
    if (Test-WOCrashDumpPath -Path $expanded) {
        Write-WOLog ("crash-dump location, deliberately left alone: {0}" -f $expanded) -Level DEBUG -Indent 1
        return 0
    }

    # Measure only the items that are going to be deleted, once.
    #
    # This used to walk the whole tree for a 'before' total and again for an
    # 'after' total, then subtract. On Windows\Temp or a Chromium cache that is
    # two full recursive enumerations of tens of thousands of files, and this
    # function is called for around forty paths per user profile.
    #
    # Sizing the candidates instead is one walk rather than two, and it is also
    # more honest: excluded and too-recent items were counted in 'before' and
    # were still there in 'after', so they only cancelled out as long as nothing
    # else wrote to the folder in between. Anything Windows created while the
    # deletion ran was silently subtracted from the reported total.
    $cutoff     = (Get-Date).AddDays(-$OlderThanDays)
    $candidates = @()
    $totalBytes = [double]0

    try {
        foreach ($item in (Get-ChildItem -LiteralPath $expanded -Force -ErrorAction SilentlyContinue)) {
            if ($ExcludeName -contains $item.Name) { continue }
            if ($OlderThanDays -gt 0 -and $item.LastWriteTime -gt $cutoff) { continue }
            $size = if ($item.PSIsContainer) { Get-WOFolderSize $item.FullName } else { [double]$item.Length }
            $candidates += [pscustomobject]@{ Item = $item; Size = $size }
            $totalBytes += $size
        }
    } catch {
        Write-WOLog ("could not read: {0}" -f $expanded) -Level WARN -Indent 1
    }

    if (-not (Assert-WOCanMutate ("clear folder contents: {0} ({1})" -f $expanded, (Format-WOBytes $totalBytes)))) {
        return 0
    }

    $skipped = 0
    $deleted = 0
    $freed   = [double]0

    foreach ($c in $candidates) {
        try {
            Remove-Item -LiteralPath $c.Item.FullName -Recurse -Force -ErrorAction Stop
            $deleted++
            $freed += $c.Size
        } catch {
            $skipped++
            # A recursive delete can fail part-way through with some of the tree
            # already gone. Re-measuring the one item that failed keeps the total
            # accurate without re-walking everything that succeeded.
            try { $freed += [Math]::Max(0, $c.Size - (Get-WOFolderSize $c.Item.FullName)) } catch { }
        }
    }

    $Global:WO.Freed += $freed

    $name = if ($Label) { $Label } else { $expanded }
    $msg  = "{0}: {1} cleared ({2} items)" -f $name, (Format-WOBytes $freed), $deleted
    if ($skipped -gt 0) { $msg += ", $skipped in use" }
    Write-WOLog $msg -Level INFO -Indent 1

    if ($freed -gt 0) {
        Add-WOJournalEntry -Kind 'file' -Target $expanded -Name 'clear' -OldValue $null -NewValue $freed -Undo 'none' `
                           -Note ("{0} deleted, not recoverable" -f (Format-WOBytes $freed))
    }

    if ($RemoveRoot) {
        try { Remove-Item -LiteralPath $expanded -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
    return $freed
}

function Test-WOCrashDumpPath {
    <#
        This tool never reads, copies, analyses or deletes crash dumps or
        Windows Error Reporting records. This predicate is the single place
        that decides what counts as one, so the rule cannot be bypassed by a
        path being added somewhere else later.
    #>
    param([string]$Path)
    if (-not $Path) { return $false }
    $p = $Path.TrimEnd('\')
    $patterns = @(
        '\\Minidump$'
        '\\MEMORY\.DMP$'
        '\\LiveKernelReports'
        '\\CrashDumps'
        '\\WER($|\\)'
        '\\Windows Error Reporting'
        '\\ReportQueue'
        '\\ReportArchive'
    )
    foreach ($pat in $patterns) {
        if ($p -match $pat) { return $true }
    }
    return $false
}

function Get-WOAllUserProfilePaths {
    $roots = @()
    try {
        $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
        Get-ChildItem $key -ErrorAction SilentlyContinue | ForEach-Object {
            $p = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).ProfileImagePath
            if (-not $p) { return }
            # Order matters: the service profiles are excluded BEFORE the path is
            # probed. Testing them first printed a raw "Test-Path : Access is
            # denied" for config\systemprofile into the middle of the run, and
            # then discarded the answer anyway.
            if ($p -match '\\(systemprofile|LocalService|NetworkService)$') { return }
            if (Test-Path -LiteralPath $p -ErrorAction SilentlyContinue) { $roots += $p }
        }
    } catch { }
    return $roots
}

# -------------------------------------------------------------------- Registry

function ConvertTo-WORegNativePath {
    param([string]$Path)
    return $Path -replace '^HKLM:\\', 'HKLM\' `
                 -replace '^HKCU:\\', 'HKCU\' `
                 -replace '^HKU:\\',  'HKU\'  `
                 -replace '^HKCR:\\', 'HKCR\'
}

function ConvertTo-WOPsPath {
    param([string]$Native)
    return $Native -replace '^HKLM\\', 'HKLM:\' `
                   -replace '^HKCU\\', 'HKCU:\' `
                   -replace '^HKU\\',  'Registry::HKEY_USERS\' `
                   -replace '^HKCR\\', 'HKCR:\'
}

function Assert-WOBackupDir {
    <#
        Creates this run's backup folder the first time something is actually
        written into it. Every caller that writes to $Global:WO.BackupDir must
        call this first - the folder no longer exists just because a run started.

        Two things happen here that used not to:

        * Simulation is refused. Several callers write a CSV or a text file the
          moment this returns $true and none of them sit behind
          Assert-WOCanMutate, so -DryRun used to leave a timestamped folder full
          of real files behind - and then never remove it, because retention
          only simulates deletions.

        * The retention budget is applied NOW, not only at the end of the run.
          Invoke-WORetention runs after the reports, at the very end of
          Core\DSOpt.ps1, so a run that is interrupted - closed window, Ctrl+C,
          a crash, a restart - never reaches it and its backup set stays
          forever. Two interrupted runs left two sets behind with
          retention.backups set to 1.
    #>
    if (-not $Global:WO.BackupDir) { return $false }

    if ($Global:WO.DryRun) {
        Write-WOLog 'SIM: no backup folder is created and nothing is written to Backups\.' -Level SIM -Indent 1
        return $false
    }

    if (Test-Path -LiteralPath $Global:WO.BackupDir) { return $true }
    try {
        $null = New-Item -ItemType Directory -Path $Global:WO.BackupDir -Force -ErrorAction Stop
        try { Remove-WOStaleBackupSets } catch { }
        return $true
    } catch {
        Write-WOLog ("could not create the backup folder: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
        return $false
    }
}

function Backup-WORegistryKey {
    <#
        Exports a key to .reg as a coarse safety net. The precise undo comes
        from the change journal; this file exists so a human can inspect or
        merge the old state manually.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)

    if ($Global:WO.DryRun) { return }
    $native = ConvertTo-WORegNativePath $Path
    if ($Global:WO.BackedUpKeys -contains $native) { return }

    foreach ($done in $Global:WO.BackedUpKeys) {
        if ($native.StartsWith("$done\", [StringComparison]::OrdinalIgnoreCase)) { return }
    }

    $safe = ($native -replace '[\\:\*\?"<>\|]', '_')
    if ($safe.Length -gt 120) { $safe = $safe.Substring(0, 120) }
    if (-not (Assert-WOBackupDir)) { return }
    $file = Join-Path $Global:WO.BackupDir "$safe.reg"

    $ps = ConvertTo-WOPsPath $native
    if (-not (Test-Path -LiteralPath $ps)) { return }   # nothing to export yet

    $r = Invoke-WONative -FilePath 'reg.exe' -Arguments @('export', "`"$native`"", "`"$file`"", '/y')
    if ($r.Success) {
        $null = $Global:WO.BackedUpKeys.Add($native)
        Write-WOLog ("backed up: {0}" -f $native) -Level DEBUG -Indent 1
    }
}

function Set-WORegistryValue {
    <#
        Writes a registry value. Exports the parent key as .reg, then records
        the previous state in the change journal.

        Crucially it records whether the value (and the key) EXISTED, because
        a .reg import cannot delete a value that was created from nothing --
        only the journal can.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$Value,
        [ValidateSet('DWord', 'QWord', 'String', 'ExpandString', 'MultiString', 'Binary')]
        [string]$Type = 'DWord',
        [string]$Description = '',
        [switch]$NoBackup
    )

    $label = if ($Description) { $Description } else { "$Name = $Value" }

    if (-not (Assert-WOCanMutate ("registry {0}\{1} = {2}  [{3}]" -f $Path, $Name, $Value, $label))) { return }

    try {
        if (-not $NoBackup) { Backup-WORegistryKey -Path $Path }

        $keyExisted   = Test-Path -LiteralPath $Path
        $valueExisted = $false
        $old          = $null

        if ($keyExisted) {
            $prop = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
            if ($prop -and $null -ne $prop.PSObject.Properties[$Name]) {
                $valueExisted = $true
                $old = $prop.$Name
            }
        } else {
            $null = New-Item -Path $Path -Force -ErrorAction Stop
        }

        if ($valueExisted -and "$old" -eq "$Value") {
            Write-WOLog ("already set: {0}\{1} = {2}" -f (Split-Path $Path -Leaf), $Name, $Value) -Level DEBUG -Indent 1
            return
        }

        New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null

        $null = $Global:WO.RegistryChanges.Add([pscustomobject]@{
                Path = $Path; Name = $Name; New = $Value; Old = $old; Type = $Type; Existed = $valueExisted
            })

        Add-WOJournalEntry -Kind 'registry' -Target $Path -Name $Name `
                           -OldValue $old -NewValue $Value -ValueType $Type `
                           -Existed $valueExisted -KeyExisted $keyExisted `
                           -Undo $(if ($valueExisted) { 'restore' } else { 'delete' }) -Note $label

        Write-WOLog $label -Level INFO -Indent 1
    } catch {
        Write-WOLog ("could not write {0}\{1}: {2}" -f $Path, $Name, $_.Exception.Message) -Level WARN -Indent 1
    }
}

function Get-WOUserHiveRoots {
    <#
        Every loaded user hive, expressed as a registry path prefix: the current
        user's HKCU first, then every OTHER real user (S-1-5-21-*) whose hive is
        currently loaded.

        The current user's SID is deliberately excluded from the HKU half,
        because it is already covered by HKCU. Enumerating both wrote - and
        journalled - the same value twice for the user running the tool.
    #>
    $roots = @('HKCU:')

    $currentSid = ''
    try { $currentSid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value } catch { }

    try {
        Get-ChildItem 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match '^S-1-5-21-[\d\-]+$' -and $_.PSChildName -ne $currentSid } |
            ForEach-Object { $roots += "Registry::HKEY_USERS\$($_.PSChildName)" }
    } catch { }

    # The unary comma matters. On a machine where only the current user's hive is
    # loaded this list has exactly one entry, and PowerShell unrolls a
    # single-element array on the way out of a function - so the caller got the
    # bare string 'HKCU:' and indexing it returned the character 'H'.
    return , $roots
}

function Get-WOUserRegistryValue {
    <#
        Reads an HKCU-relative value from EVERY loaded user hive and returns one
        row per hive.

        This exists because the write side and the read side used to disagree.
        Set-WOUserRegistryValue applies a setting to every loaded hive, but the
        checks that report on those settings only ever looked at HKCU - and
        under elevation HKCU is the ADMINISTRATOR'S hive, which on most machines
        is not the hive of the person actually using it. A policy correctly
        applied to the real user was therefore reported as missing, and vice
        versa.

        A missing key or value comes back as $null rather than being dropped, so
        the caller can tell "not set in this hive" from "hive not loaded".
    #>
    param(
        [Parameter(Mandatory = $true)][string]$SubPath,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $out = @()
    foreach ($root in (Get-WOUserHiveRoots)) {
        $path  = "$root\$SubPath"
        $value = $null
        try {
            if (Test-Path -LiteralPath $path) {
                $p = Get-ItemProperty -LiteralPath $path -Name $Name -ErrorAction SilentlyContinue
                if ($p -and $null -ne $p.PSObject.Properties[$Name]) { $value = $p.$Name }
            }
        } catch { }
        $out += [pscustomobject]@{
            Hive  = $root
            Label = $(if ($root -eq 'HKCU:') { 'this user' } else { Split-Path $root -Leaf })
            Value = $value
        }
    }
    # Unary comma for the same reason as Get-WOUserHiveRoots: one hive is the
    # common case, and an unrolled single row is not something a caller can index.
    return , $out
}

function Set-WOUserRegistryValue {
    <#
        Applies an HKCU setting to the current user and to every other loaded
        user hive (HKU\S-1-5-21-*).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$SubPath,   # e.g. SOFTWARE\Microsoft\...
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$Value,
        [string]$Type = 'DWord',
        [string]$Description = ''
    )

    Set-WORegistryValue -Path "HKCU:\$SubPath" -Name $Name -Value $Value -Type $Type -Description $Description

    try {
        foreach ($root in (Get-WOUserHiveRoots | Where-Object { $_ -ne 'HKCU:' })) {
            $p = "$root\$SubPath"
            if ($Global:WO.DryRun) { continue }
            try {
                $keyExisted   = Test-Path -LiteralPath $p
                $valueExisted = $false
                $old = $null
                if ($keyExisted) {
                    $prop = Get-ItemProperty -LiteralPath $p -Name $Name -ErrorAction SilentlyContinue
                    if ($prop -and $null -ne $prop.PSObject.Properties[$Name]) { $valueExisted = $true; $old = $prop.$Name }
                } else {
                    $null = New-Item -Path $p -Force -ErrorAction Stop
                }
                if ($valueExisted -and "$old" -eq "$Value") { continue }

                New-ItemProperty -LiteralPath $p -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
                Add-WOJournalEntry -Kind 'registry' -Target $p -Name $Name `
                                   -OldValue $old -NewValue $Value -ValueType $Type `
                                   -Existed $valueExisted -KeyExisted $keyExisted `
                                   -Undo $(if ($valueExisted) { 'restore' } else { 'delete' }) -Note "other user hive"
            } catch { }
        }
    } catch { }
}

function Remove-WORegistryValue {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$Description = ''
    )
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $prop = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if (-not $prop -or $null -eq $prop.PSObject.Properties[$Name]) { return }

    if (-not (Assert-WOCanMutate ("delete registry value {0}\{1}" -f $Path, $Name))) { return }

    $old = $prop.$Name
    try {
        Remove-ItemProperty -LiteralPath $Path -Name $Name -Force -ErrorAction Stop
        Add-WOJournalEntry -Kind 'registry' -Target $Path -Name $Name -OldValue $old -NewValue $null `
                           -Existed $true -KeyExisted $true -Undo 'restore' -Note $Description
        Write-WOLog ($(if ($Description) { $Description } else { "removed $Name" })) -Level INFO -Indent 1
    } catch {
        Write-WOLog ("could not delete {0}\{1}" -f $Path, $Name) -Level DEBUG -Indent 1
    }
}

# -------------------------------------------------------------------- Services

function Set-WOServiceStartup {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [ValidateSet('Automatic', 'AutomaticDelayedStart', 'Manual', 'Disabled')]
        [string]$StartupType = 'Disabled',
        [switch]$StopNow,
        [string]$Description = ''
    )

    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-WOLog ("no such service: {0}" -f $Name) -Level DEBUG -Indent 1
        return
    }

    $label = if ($Description) { $Description } else { $Name }

    if (-not (Assert-WOCanMutate ("service {0} -> {1}  [{2}]" -f $Name, $StartupType, $label))) { return }

    try {
        $wmi = Get-CimInstance Win32_Service -Filter "Name='$Name'" -ErrorAction SilentlyContinue
        $oldStart = if ($wmi) { $wmi.StartMode } else { 'Unknown' }
        $oldState = if ($wmi) { $wmi.State } else { 'Unknown' }

        if ($StopNow -and $svc.Status -eq 'Running') {
            Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
        }

        # Set-Service refuses some protected services; sc.exe is more tolerant.
        $map = @{ 'Automatic' = 'auto'; 'AutomaticDelayedStart' = 'delayed-auto'; 'Manual' = 'demand'; 'Disabled' = 'disabled' }
        $r = Invoke-WONative -FilePath 'sc.exe' -Arguments @('config', $Name, "start=$($map[$StartupType])")
        if (-not $r.Success) {
            Set-Service -Name $Name -StartupType $StartupType -ErrorAction Stop
        }

        $null = $Global:WO.ServiceChanges.Add([pscustomobject]@{
                Name = $Name; Old = $oldStart; New = $StartupType
            })
        Add-WOJournalEntry -Kind 'service' -Target $Name -Name 'StartMode' `
                           -OldValue $oldStart -NewValue $StartupType -Undo 'restore' `
                           -Note ("was {0}/{1}" -f $oldStart, $oldState)

        Write-WOLog ("{0}: {1} -> {2}" -f $label, $oldStart, $StartupType) -Level INFO -Indent 1
    } catch {
        Write-WOLog ("could not change service {0}: {1}" -f $Name, $_.Exception.Message) -Level WARN -Indent 1
    }
}

# ------------------------------------------------------------ Scheduled tasks

function Disable-WOScheduledTask {
    param(
        [Parameter(Mandatory = $true)][string]$TaskPath,
        [Parameter(Mandatory = $true)][string]$TaskName,
        [string]$Description = ''
    )

    try {
        $t = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
        if (-not $t) { return }
        if ($t.State -eq 'Disabled') {
            Write-WOLog ("already disabled: {0}" -f $TaskName) -Level DEBUG -Indent 1
            return
        }

        if (-not (Assert-WOCanMutate ("scheduled task {0}{1} -> Disabled" -f $TaskPath, $TaskName))) { return }

        Disable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop | Out-Null
        $null = $Global:WO.TaskChanges.Add("$TaskPath$TaskName")
        Add-WOJournalEntry -Kind 'task' -Target "$TaskPath$TaskName" -Name 'State' `
                           -OldValue ([string]$t.State) -NewValue 'Disabled' -Undo 'restore' -Note $Description
        Write-WOLog ("task disabled: {0}" -f $(if ($Description) { $Description } else { $TaskName })) -Level INFO -Indent 1
    } catch {
        Write-WOLog ("could not disable task {0}: {1}" -f $TaskName, $_.Exception.Message) -Level DEBUG -Indent 1
    }
}

# ------------------------------------------------------------------ Volumes --

function Get-WOVolumeSnapshot {
    <#
        Current usage of fixed NTFS/ReFS volumes, for before/after comparison.
    #>
    $list = @()
    try {
        Get-Volume -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' -and $_.FileSystemType -match 'NTFS|ReFS' } |
            ForEach-Object {
                $list += [pscustomobject]@{
                    Letter = [string]$_.DriveLetter
                    Label  = $_.FileSystemLabel
                    Size   = [double]$_.Size
                    Free   = [double]$_.SizeRemaining
                }
            }
    } catch { }
    return $list
}

$Script:WOEdition = $null

function Get-WOSpaceAccounting {
    <#
        Two different numbers were being reported as one, and the one on show
        was the misleading half.

            Deleted    - what the clean-up actually removed ($Global:WO.Freed).
                         Never negative. This is the number that answers "did
                         the clean-up work?"

            NetChange  - free space at the end minus free space at the start
                         ($Global:WO.TotalGain). Routinely NEGATIVE on a good
                         run, because the run also creates a restore point,
                         writes backups, and lets Windows Update, Defender and
                         the browser carry on using the disk for half an hour.
                         This is the number that belongs in the trend history.

        Labelling NetChange 'reclaimed: -1.77 GB' invited exactly one reading -
        "the clean-up made things worse" - when the truth was usually "the
        clean-up was blocked and a 2 GB restore point was created".

        Returns both, plus whatever can be attributed, so the gap is explained
        instead of merely displayed.
    #>
    $deleted = [double]$Global:WO.Freed
    $net     = [double]$Global:WO.TotalGain
    $reasons = @()

    # Shadow copy growth: the restore point, and anything VSS did during the run.
    $shadowDelta = $null
    if ($null -ne $Global:WO.ShadowBefore -and $null -ne $Global:WO.ShadowAfter) {
        $shadowDelta = [double]$Global:WO.ShadowAfter - [double]$Global:WO.ShadowBefore
        if ($shadowDelta -gt 50MB) {
            $reasons += ("{0} went to shadow copies{1}" -f (Format-WOBytes $shadowDelta),
                         $(if ($Global:WO.RestorePointCreated) { ' (this run created a restore point)' } else { '' }))
        }
    } elseif ($Global:WO.RestorePointCreated) {
        $reasons += 'this run created a system restore point, which typically costs one to several GB'
    }

    # This run's own backup set.
    $backupBytes = [double]0
    try {
        if ($Global:WO.BackupDir -and (Test-Path -LiteralPath $Global:WO.BackupDir)) {
            $backupBytes = Get-WOFolderSize $Global:WO.BackupDir
            if ($backupBytes -gt 50MB) { $reasons += ("{0} of registry and service backups" -f (Format-WOBytes $backupBytes)) }
        }
    } catch { }

    # Clean-up steps that never got to run are usually the real story.
    $blockedCleanup = @($Global:WO.Results | Where-Object {
            $_.Status -eq 'Skipped' -and $_.Category -eq 'Cleanup' -and $_.Detail -match 'Preflight block'
        })
    if ($blockedCleanup.Count) {
        $reasons += ("{0} clean-up step(s) were blocked by preflight and never ran" -f $blockedCleanup.Count)
    }

    if ($net -lt 0 -and $reasons.Count -eq 0) {
        $reasons += 'ordinary background activity during the run (Windows Update, Defender definitions, browser caches) also uses the disk'
    }

    return [pscustomobject]@{
        Deleted     = $deleted
        NetChange   = $net
        ShadowDelta = $shadowDelta
        BackupBytes = $backupBytes
        Reasons     = $reasons
    }
}

function Get-WOWindowsEdition {
    <#
        The EditionID value, e.g. Professional, Core, Enterprise, EnterpriseS,
        IoTEnterprise, IoTEnterpriseS, Education. Read once and cached.

        Win32_OperatingSystem.Caption is not usable for this: it is localised,
        it carries marketing words ('Evaluation', 'N') and 'IoT Enterprise LTSC'
        does not contain the word the code would want to match on.
    #>
    if ($null -ne $Script:WOEdition) { return $Script:WOEdition }
    $ed = ''
    try {
        $ed = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name 'EditionID' -ErrorAction Stop).EditionID
    } catch { }
    $Script:WOEdition = $ed
    return $ed
}

function Test-WOEditionHonoursSecurityTelemetry {
    <#
        Is AllowTelemetry = 0 ('Security') actually honoured on this edition?

        On Home and Pro, Windows silently treats 0 as 1 ('Basic'/'Required'),
        so telling those users their telemetry is at Security would be a lie.
        Enterprise, Education, Server and every IoT Enterprise / LTSC variant
        do honour it - and saying otherwise on those editions is equally wrong,
        which is what the old unconditional note did.
    #>
    $ed = Get-WOWindowsEdition
    if (-not $ed) { return $false }   # unknown: claim nothing
    return ($ed -match 'Enterprise|Education|Server')
}

function Get-WOShadowUsedBytes {
    <#
        Bytes currently occupied by shadow copies (restore points, VSS
        snapshots) across all volumes.

        Sampled before and after a run so that the summary can explain where
        the free space went. A verified restore point costs several GB, and a
        run that creates one while cleaning up 200 MB ends with LESS free space
        than it started with. That is correct behaviour and a fair trade, but
        reporting it as 'reclaimed: -1.77 GB' and saying nothing else invites
        exactly the wrong conclusion.

        Win32_ShadowStorage rather than parsing 'vssadmin list shadowstorage':
        the numbers come back as numbers, and the text output is localised.
    #>
    $total = [double]0
    try {
        foreach ($s in @(Get-CimInstance Win32_ShadowStorage -ErrorAction SilentlyContinue)) {
            if ($null -ne $s.UsedSpace) { $total += [double]$s.UsedSpace }
        }
    } catch { return $null }
    return $total
}

function Test-WOOemPathSafe {
    <#
        Can this machine's OEM code page represent the paths this run will hand
        to, and read back from, console programs?

        cp437 (a US default, and what a fresh en-US install of Windows 11 still
        uses) has no room for the Turkish, Polish, Czech or Greek letters that
        appear in ordinary user profile names. The characters are lost by the
        child process before this tool ever sees the bytes - no decoder can undo
        that - so the only useful thing to do is say so once, rather than let it
        surface later as an unexplained parsing failure.
    #>
    param([string]$Path = '')

    if (-not $Path) { $Path = [Environment]::GetFolderPath('UserProfile') }
    if (-not $Path) { return $true }

    try {
        $enc = Get-WOOemEncoding
        # Round-trip: anything the code page cannot hold comes back as '?' or a
        # substitute character.
        $roundTripped = $enc.GetString($enc.GetBytes($Path))
        return ($roundTripped -eq $Path)
    } catch {
        return $true    # cannot tell - do not raise a false alarm
    }
}

function Get-WOSystemInfo {
    $os  = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $cs  = Get-CimInstance Win32_ComputerSystem  -ErrorAction SilentlyContinue
    $cpu = Get-CimInstance Win32_Processor       -ErrorAction SilentlyContinue | Select-Object -First 1
    $bb  = Get-CimInstance Win32_BaseBoard       -ErrorAction SilentlyContinue | Select-Object -First 1

    $uptime = $null
    if ($os) { $uptime = (Get-Date) - $os.LastBootUpTime }

    $displayVersion = ''
    $ubr = ''
    try {
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
        if ($cv.DisplayVersion) { $displayVersion = $cv.DisplayVersion }
        elseif ($cv.ReleaseId)  { $displayVersion = $cv.ReleaseId }
        if ($cv.UBR) { $ubr = [string]$cv.UBR }
    } catch { }

    $isLaptop = $false
    try {
        $bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue
        if ($bat) { $isLaptop = $true }
        if ($cs -and $cs.PCSystemType -eq 2) { $isLaptop = $true }
    } catch { }

    $isVM = $false
    if ($cs -and ($cs.Manufacturer -match 'VMware|innotek|QEMU|Xen|Microsoft Corporation' -and $cs.Model -match 'Virtual|VMware|VirtualBox|KVM')) { $isVM = $true }

    return [pscustomobject]@{
        ComputerName   = $env:COMPUTERNAME
        UserName       = $env:USERNAME
        Edition        = Get-WOWindowsEdition
        OSName         = if ($os) { $os.Caption } else { 'Unknown' }
        OSVersion      = if ($os) { $os.Version } else { '' }
        DisplayVersion = $displayVersion
        Build          = if ($os) { $os.BuildNumber } else { '' }
        Revision       = $ubr
        Architecture   = if ($os) { $os.OSArchitecture } else { '' }
        InstallDate    = if ($os) { $os.InstallDate } else { $null }
        LastBoot       = if ($os) { $os.LastBootUpTime } else { $null }
        Uptime         = $uptime
        Manufacturer   = if ($cs) { $cs.Manufacturer } else { '' }
        Model          = if ($cs) { $cs.Model } else { '' }
        BaseBoard      = if ($bb) { "$($bb.Manufacturer) $($bb.Product)" } else { '' }
        CPU            = if ($cpu) { $cpu.Name.Trim() } else { '' }
        Cores          = if ($cpu) { $cpu.NumberOfCores } else { 0 }
        Threads        = if ($cpu) { $cpu.NumberOfLogicalProcessors } else { 0 }
        RAMBytes       = if ($cs) { [double]$cs.TotalPhysicalMemory } else { 0 }
        FreeRAMBytes   = if ($os) { [double]$os.FreePhysicalMemory * 1KB } else { 0 }
        IsLaptop       = $isLaptop
        IsVirtual      = $isVM
        PSVersion      = $PSVersionTable.PSVersion.ToString()
    }
}

# ------------------------------------------------------------ Cached queries -
#
#  A handful of WMI classes are slow enough that asking twice is a visible cost
#  rather than a rounding error. Nothing here changes during a run, so it is
#  collected once and shared.

$Script:WOSignedDrivers = $null

function Get-WOSignedDrivers {
    <#
        Win32_PnPSignedDriver routinely takes 30-60 seconds: the provider walks
        every device node and verifies every signature. The Inventory module and
        the Drivers module both need it, and before this they each paid in full.
    #>
    if ($null -ne $Script:WOSignedDrivers) { return $Script:WOSignedDrivers }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $list = @()
    try {
        $list = @(Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue |
                  Select-Object DeviceName, DeviceClass, DriverProviderName, DriverVersion, DriverDate, DeviceID)
    } catch { }
    $sw.Stop()

    Write-WOLog ("Driver inventory collected: {0} signed driver(s) in {1}" -f $list.Count, (Format-WODuration $sw.Elapsed)) -Level DEBUG -Indent 1
    $Script:WOSignedDrivers = $list
    return $Script:WOSignedDrivers
}

$Script:WOAppxPackages = $null

function Get-WOAppxPackages {
    <#
        Every Store/Appx package on the machine, collected once and shared.

        Two reasons this is not just Get-AppxPackage at each call site.

        First, cost. Enumerating Appx packages takes seconds, and the platform
        probe, the inventory snapshot and the application summary each used to
        pay for it separately - the same reason Get-WOSignedDrivers exists.

        Second, and more importantly, WHOSE packages. Plain Get-AppxPackage
        returns the packages of the user running the command, and this tool runs
        elevated, so that is the administrator - not the person actually using
        the machine. The inventory's Store-app drift was therefore tracking the
        wrong account, and would not have noticed an unwanted package appearing
        in the real user's profile. -AllUsers is the correct question; it needs
        elevation, so it degrades to the current user rather than failing.
    #>
    param([switch]$Refresh)

    if ($null -ne $Script:WOAppxPackages -and -not $Refresh) { return $Script:WOAppxPackages }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $list = @()
    try {
        $list = @(Get-AppxPackage -AllUsers -ErrorAction Stop | Select-Object Name, Version, PackageFullName)
    } catch {
        try { $list = @(Get-AppxPackage -ErrorAction SilentlyContinue | Select-Object Name, Version, PackageFullName) } catch { }
    }
    # -AllUsers reports a package once per user that has it installed. Callers
    # want the set of packages present, not an installation count.
    $list = @($list | Sort-Object PackageFullName -Unique)
    $sw.Stop()

    Write-WOLog ("Store package inventory collected: {0} package(s) in {1}" -f $list.Count, (Format-WODuration $sw.Elapsed)) -Level DEBUG -Indent 1
    $Script:WOAppxPackages = $list
    return $Script:WOAppxPackages
}

function Test-WOPendingReboot {
    $reasons = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $reasons += 'Component servicing (CBS)' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $reasons += 'Windows Update' }
    try {
        $v = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue
        if ($v.PendingFileRenameOperations) { $reasons += 'Pending file rename operations' }
    } catch { }
    return $reasons
}

# ---------------------------------------------------------- Concurrency lock -

function Enter-WOLock {
    <#
        Only one instance may mutate the machine at a time. The scheduled task
        and a manual run can otherwise collide mid-write.
    #>
    param([int]$WaitSeconds = 0)

    try {
        # A copy of this tool from before the rename holds the old mutex name and
        # would not see ours. The named object only exists while some process has
        # it open, so opening it successfully means an older instance is mid-run.
        # The handle is released immediately - holding it would keep the legacy
        # name alive and make the next run think an old copy is still going.
        try {
            $legacy = [System.Threading.Mutex]::OpenExisting('Global\WindowsOptimizerRun')
            try { $legacy.Dispose() } catch { }
            Write-WOLog 'A pre-rename copy of this tool is already running (legacy instance lock).' -Level DEBUG
            return $false
        } catch [System.Threading.WaitHandleCannotBeOpenedException] {
            # Nothing holds the old name. Normal path.
        }

        $created = $false
        $mutex = New-Object System.Threading.Mutex($true, 'Global\DSOptRun', [ref]$created)
        if (-not $created) {
            if ($WaitSeconds -gt 0 -and $mutex.WaitOne($WaitSeconds * 1000)) {
                $Global:WO.Mutex = $mutex
                return $true
            }
            try { $mutex.Dispose() } catch { }
            return $false
        }
        $Global:WO.Mutex = $mutex
        return $true
    } catch {
        # If the mutex cannot be created (rare, e.g. locked-down session) do not
        # block the run - the risk of a false negative is worse than the race.
        Write-WOLog ("instance lock unavailable: {0}" -f $_.Exception.Message) -Level DEBUG
        return $true
    }
}

function Exit-WOLock {
    if ($Global:WO.Mutex) {
        try { $Global:WO.Mutex.ReleaseMutex() } catch { }
        try { $Global:WO.Mutex.Dispose() } catch { }
        $Global:WO.Mutex = $null
    }
}

# --------------------------------------------------------------- Integrity ---

function Get-WOFileHashSafe {
    param([string]$Path)
    try { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash } catch { return '' }
}

function Get-WOManifestPath {
    <#
        Config\manifest.json, falling back to a copy left in the project root by
        a version from before it moved there.

        The paths INSIDE the manifest are unaffected by this: they are relative
        to the project root ('Core\DSOpt.ps1', 'Modules\00-Core.ps1'), and
        Test-WOManifest joins them onto $Global:WO.Root rather than onto the
        folder the manifest itself happens to sit in.
    #>
    param([switch]$ForWriting)

    $dir = Join-Path $Global:WO.Root 'Config'
    $new = Join-Path $dir 'manifest.json'

    if ($ForWriting -or (Test-Path -LiteralPath $new)) { return $new }

    $legacy = Join-Path $Global:WO.Root 'manifest.json'
    if (Test-Path -LiteralPath $legacy) { return $legacy }
    return $new
}

function Update-WOManifest {
    <#
        Writes Config\manifest.json with a SHA256 of every script file. A machine
        that runs this tool as SYSTEM on a schedule should be able to tell
        whether the scripts were modified since they were reviewed.
    #>
    $files = @()
    $root = $Global:WO.Root

    # The project root itself, then every folder that holds executable script.
    # Core\ carries the entry script; Modules\ carries everything it loads.
    # An empty relative prefix means "the root folder", which keeps the manifest
    # paths identical in shape to what Test-WOManifest joins back onto $root.
    foreach ($rel in @('', 'Core', 'Modules')) {
        $dir = if ($rel) { Join-Path $root $rel } else { $root }
        Get-ChildItem -LiteralPath $dir -Filter '*.ps1' -File -ErrorAction SilentlyContinue | ForEach-Object {
            $path = if ($rel) { "$rel\$($_.Name)" } else { $_.Name }
            $files += [ordered]@{ path = $path; sha256 = (Get-WOFileHashSafe $_.FullName) }
        }
    }
    $manifest = [ordered]@{
        version     = $Global:WO.Version
        generatedUtc = (Get-Date).ToUniversalTime().ToString('o')
        files       = $files
    }
    $path = Get-WOManifestPath -ForWriting
    $dir  = Split-Path $path -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
    }
    [IO.File]::WriteAllText($path, ($manifest | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($true)))
    Write-WOLog ("Integrity manifest written: {0} files" -f $files.Count) -Level OK

    # Two integrity manifests that disagree are worse than one: the old root copy
    # describes the scripts as they were before this refresh, and Test-WOManifest
    # would still read it on a machine where the new one went missing. It is
    # fully regenerable from the scripts, so removing it costs nothing.
    $legacy = Join-Path $root 'manifest.json'
    if ((Test-Path -LiteralPath $legacy) -and $legacy -ne $path) {
        try {
            Remove-Item -LiteralPath $legacy -Force -ErrorAction Stop
            Write-WOLog 'The superseded manifest.json in the project root was removed.' -Level DEBUG
        } catch { }
    }
    return $path
}

function Test-WOManifest {
    <#
        Verifies script hashes against Config\manifest.json when one is present.
        Reports, never blocks: a legitimate local edit should not lock the
        owner out of their own tool.
    #>
    $path = Get-WOManifestPath
    if (-not (Test-Path -LiteralPath $path)) { return $null }

    try {
        $m = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch { return $null }

    $changed = @()
    $missing = @()
    foreach ($f in $m.files) {
        $full = Join-Path $Global:WO.Root $f.path
        if (-not (Test-Path -LiteralPath $full)) { $missing += $f.path; continue }
        if ((Get-WOFileHashSafe $full) -ne $f.sha256) { $changed += $f.path }
    }

    if ($changed.Count -or $missing.Count) {
        Write-WOLog ("Integrity: {0} modified, {1} missing script file(s) versus manifest.json" -f $changed.Count, $missing.Count) -Level WARN
        foreach ($c in $changed) { Write-WOLog ("modified: {0}" -f $c) -Level DEBUG -Indent 1 }
        foreach ($c in $missing) { Write-WOLog ("missing : {0}" -f $c) -Level DEBUG -Indent 1 }
        Add-WOFinding -Title 'Script files differ from the recorded manifest' -Severity 'Low' -Category 'Integrity' `
                      -Detail (($changed + $missing) -join ', ') `
                      -Remedy 'If you edited the tool yourself, refresh it with -UpdateManifest.'
    } else {
        Write-WOLog 'Integrity: all script files match manifest.json.' -Level DEBUG
    }
    return [pscustomobject]@{ Changed = $changed; Missing = $missing }
}
