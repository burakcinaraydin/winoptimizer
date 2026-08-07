# ============================================================================
#  88-Postflight.ps1  -  Verification and automatic reversal
#
#  The DNS module already proves the principle: change something, test that it
#  still works, and put it back immediately if it does not. This module
#  generalises that to the whole run.
#
#  If a check fails, the journal entries from the module responsible are
#  reversed automatically and the operator is told exactly what happened. A
#  maintenance tool that can break a machine and not notice is worse than no
#  maintenance tool.
# ============================================================================

function Invoke-WOPostflight {
    Write-WOSection 'POST-RUN VERIFICATION' 'Confirming the machine still works, and undoing anything that broke it'

    $failures = @()

    $failures += Test-WOPostNetwork
    $failures += Test-WOPostDefender
    $failures += Test-WOPostCriticalServices
    $failures += Test-WOPostAudio
    $failures += Test-WOPostShell
    $failures += Test-WOPostNewErrors

    $failures = @($failures | Where-Object { $_ })

    if ($failures.Count -eq 0) {
        Write-WOLog 'All post-run checks passed.' -Level OK
        Add-WOResult -Name 'Post-run verification' -Category 'Postflight' -Status 'Done' -Detail 'All checks passed'
        $Global:WO.PostflightOk = $true
        return
    }

    Write-WOLog ("{0} post-run check(s) FAILED." -f $failures.Count) -Level ERR
    foreach ($f in $failures) {
        Write-WOLog ("{0}: {1}" -f $f.Check, $f.Detail) -Level ERR -Indent 1
    }

    $Global:WO.PostflightOk = $false
    $Global:WO.PostflightFailures = $failures

    # Reverse the changes attributed to the modules that failed
    $reverted = 0
    foreach ($f in $failures) {
        if (-not $f.RevertModules) { continue }
        $entries = @($Global:WO.Journal | Where-Object {
            $module = $_.module
            ($f.RevertModules | Where-Object { $module -like "*$_*" }).Count -gt 0
        })
        if ($entries.Count) {
            $reverted += Undo-WOJournalEntries -Entries $entries -Reason $f.Check
        }
    }

    if ($reverted -gt 0) {
        Write-WOLog ("{0} change(s) were reversed automatically. Re-testing..." -f $reverted) -Level WARN
        Start-Sleep -Seconds 2

        $recheck = @()
        $recheck += Test-WOPostNetwork
        $recheck += Test-WOPostCriticalServices
        $recheck = @($recheck | Where-Object { $_ })

        if ($recheck.Count -eq 0) {
            Write-WOLog 'The machine is healthy again after the automatic reversal.' -Level OK
            Add-WOResult -Name 'Post-run verification' -Category 'Postflight' -Status 'Warning' `
                         -Detail "$reverted change(s) reversed automatically; checks now pass"
        } else {
            Write-WOLog 'Some checks still fail after the reversal.' -Level ERR
            Add-WOResult -Name 'Post-run verification' -Category 'Postflight' -Status 'Failed' `
                         -Detail "$($recheck.Count) check(s) still failing after reversal"
            Add-WOTip 'Post-run checks are still failing. Run a full rollback: .\Core\DSOpt.ps1 -Rollback'
        }
    } else {
        Add-WOResult -Name 'Post-run verification' -Category 'Postflight' -Status 'Failed' `
                     -Detail (($failures | ForEach-Object { $_.Check }) -join ', ')
    }
}

function New-WOPostFailure {
    param(
        [Parameter(Mandatory = $true)][string]$Check,
        [Parameter(Mandatory = $true)][string]$Detail,
        [string[]]$RevertModules = @(),
        [ValidateSet('Low', 'Medium', 'High', 'Critical')][string]$Severity = 'High'
    )
    Add-WOFinding -Title "Post-run check failed: $Check" -Severity $Severity -Category 'Postflight' -Detail $Detail
    return [pscustomobject]@{ Check = $Check; Detail = $Detail; RevertModules = $RevertModules }
}

# ---------------------------------------------------------------------------

function Test-WOPostNetwork {
    # 1) Name resolution
    $dnsOk = $false
    foreach ($probe in @('www.microsoft.com', 'cloudflare.com')) {
        try {
            $r = Resolve-DnsName -Name $probe -Type A -DnsOnly -QuickTimeout -ErrorAction Stop
            if ($r | Where-Object { $_.IPAddress }) { $dnsOk = $true; break }
        } catch { }
    }

    if (-not $dnsOk) {
        Write-WOLog 'DNS resolution is broken after the maintenance run.' -Level ERR -Indent 1
        return New-WOPostFailure -Check 'DNS resolution' -Severity 'Critical' `
            -Detail 'No name could be resolved after the run.' `
            -RevertModules @('DNS CONFIGURATION', 'NETWORK')
    }
    Write-WOLog 'DNS resolution works.' -Level OK -Indent 1

    # 2) Actual connectivity, not just resolution
    $httpOk = $false
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $req = [Net.HttpWebRequest]::Create('http://www.msftconnecttest.com/connecttest.txt')
        $req.Timeout = 8000
        $req.Method = 'GET'
        $resp = $req.GetResponse()
        $httpOk = ($resp.StatusCode -eq 'OK')
        $resp.Close()
    } catch { }

    if (-not $httpOk) {
        # Do not fail on this alone: the machine may legitimately be offline
        Write-WOLog 'HTTP connectivity could not be confirmed (the machine may simply be offline).' -Level WARN -Indent 1
    } else {
        Write-WOLog 'Internet connectivity confirmed.' -Level OK -Indent 1
    }

    return $null
}

function Test-WOPostDefender {
    try {
        $status = Get-MpComputerStatus -ErrorAction Stop
    } catch {
        return $null   # third-party antivirus, or Defender not present
    }

    if (-not $status.RealTimeProtectionEnabled) {
        Write-WOLog 'Microsoft Defender real-time protection is OFF after the run.' -Level ERR -Indent 1
        return New-WOPostFailure -Check 'Defender real-time protection' -Severity 'Critical' `
            -Detail 'Real-time protection is disabled. This tool never disables it, so something else did - but it must not be left this way.' `
            -RevertModules @('PRIVACY AND TELEMETRY', 'SECURITY POSTURE', 'SERVICES AND STARTUP')
    }
    Write-WOLog 'Microsoft Defender real-time protection is on.' -Level OK -Indent 1
    return $null
}

function Test-WOPostCriticalServices {
    <#
        Services that must be running for a usable desktop. A stopped one here
        means something in this run went wrong.
    #>
    $critical = @(
        @{ Name = 'Dnscache';            Desc = 'DNS Client' }
        @{ Name = 'Dhcp';                Desc = 'DHCP Client' }
        @{ Name = 'nsi';                 Desc = 'Network Store Interface' }
        @{ Name = 'Audiosrv';            Desc = 'Windows Audio' }
        @{ Name = 'AudioEndpointBuilder'; Desc = 'Windows Audio Endpoint Builder' }
        @{ Name = 'EventLog';            Desc = 'Windows Event Log' }
        @{ Name = 'Schedule';            Desc = 'Task Scheduler' }
        @{ Name = 'ProfSvc';             Desc = 'User Profile Service' }
        @{ Name = 'Winmgmt';             Desc = 'Windows Management Instrumentation' }
        @{ Name = 'RpcSs';               Desc = 'Remote Procedure Call' }
        @{ Name = 'BFE';                 Desc = 'Base Filtering Engine' }
        @{ Name = 'mpssvc';              Desc = 'Windows Defender Firewall' }
    )

    $stopped = @()
    $disabled = @()

    foreach ($c in $critical) {
        $svc = Get-Service -Name $c.Name -ErrorAction SilentlyContinue
        if (-not $svc) { continue }
        if ($svc.StartType -eq 'Disabled') { $disabled += $c.Desc }
        elseif ($svc.Status -ne 'Running') { $stopped += $c.Desc }
    }

    if ($disabled.Count) {
        Write-WOLog ("Critical service(s) DISABLED: {0}" -f ($disabled -join ', ')) -Level ERR -Indent 1
        return New-WOPostFailure -Check 'Critical services disabled' -Severity 'Critical' `
            -Detail ($disabled -join ', ') `
            -RevertModules @('SERVICES AND STARTUP', 'PRIVACY AND TELEMETRY')
    }

    if ($stopped.Count) {
        # Try starting them before declaring failure. In simulation nothing was
        # changed, so nothing needs repairing either - report and move on.
        if ($Global:WO.DryRun) {
            Write-WOLog ("{0} critical service(s) are stopped: {1}" -f $stopped.Count, ($stopped -join ', ')) -Level SIM -Indent 1
            return $null
        }
        $stillStopped = @()
        foreach ($c in $critical) {
            $svc = Get-Service -Name $c.Name -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -ne 'Running' -and $svc.StartType -ne 'Disabled') {
                try { Start-Service -Name $c.Name -ErrorAction Stop } catch { $stillStopped += $c.Desc }
            }
        }
        if ($stillStopped.Count) {
            Write-WOLog ("Critical service(s) will not start: {0}" -f ($stillStopped -join ', ')) -Level ERR -Indent 1
            return New-WOPostFailure -Check 'Critical services not running' -Severity 'High' `
                -Detail ($stillStopped -join ', ') `
                -RevertModules @('SERVICES AND STARTUP')
        }
        Write-WOLog ("{0} stopped service(s) were restarted successfully." -f $stopped.Count) -Level WARN -Indent 1
    }

    Write-WOLog ("All {0} critical services are healthy." -f $critical.Count) -Level OK -Indent 1
    return $null
}

function Test-WOPostAudio {
    try {
        $devices = @(Get-CimInstance Win32_SoundDevice -ErrorAction SilentlyContinue |
                     Where-Object { $_.Status -eq 'OK' })
        if ($devices.Count -eq 0) {
            $anyDevice = @(Get-CimInstance Win32_SoundDevice -ErrorAction SilentlyContinue)
            if ($anyDevice.Count -gt 0) {
                Write-WOLog 'Audio devices are present but none report an OK status.' -Level WARN -Indent 1
                return New-WOPostFailure -Check 'Audio devices' -Severity 'Medium' `
                    -Detail 'No sound device reports a healthy status.' `
                    -RevertModules @('SERVICES AND STARTUP')
            }
            # Genuinely no sound hardware (a server or a VM) - not a failure
            return $null
        }
        Write-WOLog ("{0} healthy audio device(s)." -f $devices.Count) -Level OK -Indent 1
    } catch { }
    return $null
}

function Test-WOPostShell {
    <#
        Explorer and the Start menu are the parts a user notices immediately.
        Checking the shell process and the Start menu package catches the
        classic "the taskbar is gone after debloating" failure.
    #>
    $explorerMissing = $false
    $explorer = Get-Process -Name 'explorer' -ErrorAction SilentlyContinue
    if (-not $explorer) {
        # Under SYSTEM in a scheduled task there is no interactive shell; that
        # is expected and not a failure.
        if ($env:USERNAME -match '\$$' -or $Global:WO.Silent) {
            Write-WOLog 'No interactive shell (running non-interactively) - skipped.' -Level DEBUG -Indent 1
            return $null
        }
        Write-WOLog 'Windows Explorer is not running.' -Level WARN -Indent 1
        $explorerMissing = $true
    }

    try {
        $start = Get-AppxPackage -Name 'Microsoft.Windows.StartMenuExperienceHost' -ErrorAction SilentlyContinue
        if (-not $start) {
            Write-WOLog 'The Start menu package is missing.' -Level ERR -Indent 1
            return New-WOPostFailure -Check 'Start menu package' -Severity 'Critical' `
                -Detail 'Microsoft.Windows.StartMenuExperienceHost is no longer installed.' `
                -RevertModules @('APPLICATIONS')
        }
    } catch { }

    if ($explorerMissing) {
        # The Start menu package survived, so this is not the "debloating ate
        # the taskbar" failure - but claiming the shell is intact when Explorer
        # is not running would be a plain untruth.
        Write-WOLog 'The Start menu package is present, but Explorer is not running - sign out and back in.' -Level WARN -Indent 1
        Add-WOTip 'Windows Explorer was not running at the end of the run. Restart it from Task Manager (File > Run new task > explorer.exe) or sign out and back in.'
        return $null
    }

    Write-WOLog 'The shell and Start menu are intact.' -Level OK -Indent 1
    return $null
}

function Test-WOPostNewErrors {
    <#
        Did this maintenance run itself generate new critical system events?
    #>
    $since = $Global:WO.StartTime
    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = $since } -MaxEvents 100 -ErrorAction Stop)
    } catch {
        return $null
    }

    if ($events.Count -eq 0) {
        Write-WOLog 'No new critical or error events were logged during the run.' -Level OK -Indent 1
        return $null
    }

    # Service Control Manager errors during a services module run are expected
    # noise; anything else deserves attention.
    $notable = @($events | Where-Object { $_.ProviderName -notmatch 'Service Control Manager|DCOM|Schannel' })

    if ($notable.Count -eq 0) {
        Write-WOLog ("{0} routine event(s) logged during the run (expected while changing services)." -f $events.Count) -Level DEBUG -Indent 1
        return $null
    }

    $top = $notable | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 5
    Write-WOLog ("{0} new error event(s) logged during this run:" -f $notable.Count) -Level WARN -Indent 1
    foreach ($g in $top) {
        Write-WOLog ("{0,3} x  {1}" -f $g.Count, $g.Name) -Level INFO -Indent 2
    }

    # Report, do not auto-revert: correlation is not causation here
    Add-WOFinding -Title "$($notable.Count) new system error(s) were logged during maintenance" -Severity 'Medium' -Category 'Postflight' `
                  -Detail (($top | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ', ') `
                  -Remedy 'Check Event Viewer for the time window of this run. If something is misbehaving, use -Rollback.'
    return $null
}
