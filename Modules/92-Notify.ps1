# ============================================================================
#  92-Notify.ps1  -  Notifications
#
#  A scheduled run happens silently as SYSTEM at 03:00 and nobody ever sees
#  the result. This module closes that loop: the outcome can go to the Windows
#  event log, a desktop toast, a webhook (Discord/Slack/Teams/anything that
#  accepts JSON) or an email.
#
#  Configured in config.json under "notify". Nothing is sent unless it is
#  enabled there, and by default only runs with something worth reporting
#  produce a notification.
# ============================================================================

$Script:WOEventSource = 'DSOpt'

# The source an older copy of this tool registered under. Registering a new
# source is an admin operation that policy can block, so on a machine that
# already has the old one we write there rather than lose the notification.
$Script:WOLegacyEventSource = 'WindowsOptimizer'

function Invoke-WONotify {
    $cfg = $Global:WO.Config
    if (-not $cfg -or -not $cfg.notify) { return }
    $n = $cfg.notify

    if (-not $n.enabled) {
        Write-WOLog 'Notifications are disabled (config.json > notify.enabled).' -Level DEBUG
        return
    }

    $summary = Get-WORunSummary

    if ($n.onlyOnProblem -and -not $summary.HasProblem) {
        Write-WOLog 'Nothing worth reporting; no notification sent.' -Level DEBUG
        return
    }

    Write-WOSection 'NOTIFICATIONS' 'Reporting the outcome of this run'

    if ($n.eventLog) { Send-WOEventLogNotification -Summary $summary }
    if ($n.toast)    { Send-WOToastNotification    -Summary $summary }
    if ($n.webhook)  { Send-WOWebhookNotification  -Summary $summary -Url $n.webhook }
    if ($n.email -and $n.email.to) { Send-WOEmailNotification -Summary $summary -Config $n.email }
}

function Get-WORunSummary {
    $failed   = @($Global:WO.Results | Where-Object { $_.Status -eq 'Failed' })
    $serious  = @($Global:WO.Findings | Where-Object { $_.Severity -in @('Critical', 'High') })
    $elapsed  = (Get-Date) - $Global:WO.StartTime

    $hasProblem = ($failed.Count -gt 0) -or ($serious.Count -gt 0) -or ($Global:WO.PostflightOk -eq $false)

    $lines = @()
    $lines += "Computer: $env:COMPUTERNAME"
    $lines += "Profile: $($Global:WO.Mode)$(if($Global:WO.DryRun){' (simulation)'})"
    $lines += "Duration: $(Format-WODuration $elapsed)"
    $lines += "Reclaimed: $(Format-WOBytes $Global:WO.TotalGain)"
    $lines += "Changes recorded: $($Global:WO.Journal.Count)"
    if ($null -ne $Global:WO.SecurityScore) { $lines += "Security score: $($Global:WO.SecurityScore)/100" }
    if ($Global:WO.BootTimeMs) { $lines += "Boot time: $([Math]::Round($Global:WO.BootTimeMs / 1000, 1)) s" }
    if ($failed.Count)  { $lines += "Failed steps: $($failed.Count)" }
    if ($serious.Count) {
        $lines += ''
        $lines += "Serious findings ($($serious.Count)):"
        foreach ($f in ($serious | Select-Object -First 6)) {
            $lines += "  [$($f.Severity)] $($f.Title)"
        }
    }
    if ($Global:WO.PostflightOk -eq $false) {
        $lines += ''
        $lines += 'WARNING: post-run verification failed. Check the report.'
    }
    if ($Global:WO.RebootRequired) { $lines += 'A restart is required.' }

    $status = if ($Global:WO.PostflightOk -eq $false) { 'Failed' }
              elseif ($serious.Count -gt 0)           { 'Attention' }
              elseif ($failed.Count -gt 0)            { 'Warning' }
              else                                    { 'Healthy' }

    return [pscustomobject]@{
        Status      = $status
        HasProblem  = $hasProblem
        Title       = "DSOpt: $status on $env:COMPUTERNAME"
        Body        = ($lines -join [Environment]::NewLine)
        Failed      = $failed.Count
        Serious     = $serious.Count
        Findings    = @($serious)
        Reclaimed   = $Global:WO.TotalGain
        ReportPath  = $Global:WO.HtmlReport
    }
}

# ---------------------------------------------------------------------------

function Send-WOEventLogNotification {
    param($Summary)

    try {
        $source = $Script:WOEventSource
        if (-not [System.Diagnostics.EventLog]::SourceExists($source)) {
            try {
                if (-not (Assert-WOCanMutate "register the '$source' event log source")) { return }
                New-EventLog -LogName Application -Source $source -ErrorAction Stop
            } catch {
                if (-not [System.Diagnostics.EventLog]::SourceExists($Script:WOLegacyEventSource)) { throw }
                $source = $Script:WOLegacyEventSource
                Write-WOLog ("Could not register '{0}'; writing under the previous source '{1}' instead." -f `
                        $Script:WOEventSource, $source) -Level DEBUG -Indent 1
            }
        }

        $entryType = switch ($Summary.Status) {
            'Failed'    { 'Error' }
            'Attention' { 'Warning' }
            'Warning'   { 'Warning' }
            default     { 'Information' }
        }
        $eventId = switch ($Summary.Status) {
            'Failed'    { 3001 }
            'Attention' { 2001 }
            'Warning'   { 2002 }
            default     { 1001 }
        }

        Write-EventLog -LogName Application -Source $source -EntryType $entryType `
                       -EventId $eventId -Message $Summary.Body -ErrorAction Stop
        Write-WOLog ("Result written to the Application event log (source: {0}, id {1})." -f $source, $eventId) -Level OK -Indent 1
    } catch {
        Write-WOLog ("Could not write to the event log: {0}" -f $_.Exception.Message) -Level DEBUG -Indent 1
    }
}

function Send-WOToastNotification {
    param($Summary)

    # A toast can only be raised in an interactive desktop session. Running as
    # SYSTEM from a scheduled task, there is no session to raise it in.
    if ($Global:WO.Silent -and $env:USERNAME -match '\$$') {
        Write-WOLog 'No interactive session; the toast notification was skipped.' -Level DEBUG -Indent 1
        return
    }

    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]

        $short = ($Summary.Body -split "`r?`n" | Select-Object -First 5) -join "`n"
        $xmlText = @"
<toast activationType="protocol" launch="file:///$($Summary.ReportPath -replace '\\','/')">
  <visual>
    <binding template="ToastGeneric">
      <text>$(Get-WOHtmlEncoded $Summary.Title)</text>
      <text>$(Get-WOHtmlEncoded $short)</text>
    </binding>
  </visual>
</toast>
"@
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml($xmlText)
        $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('DSOpt').Show($toast)
        Write-WOLog 'Desktop notification shown.' -Level OK -Indent 1
    } catch {
        Write-WOLog ("Toast notification unavailable: {0}" -f $_.Exception.Message) -Level DEBUG -Indent 1
    }
}

function Send-WOWebhookNotification {
    param($Summary, [string]$Url)

    if (-not $Url) { return }

    $colour = switch ($Summary.Status) {
        'Failed'    { 15158332 }   # red
        'Attention' { 15844367 }   # amber
        'Warning'   { 15844367 }
        default     { 3066993  }   # green
    }

    # Discord and Slack both accept a plain "content"/"text" field, so a
    # payload carrying several shapes works with every common endpoint.
    $payload = [ordered]@{
        # Generic
        status    = $Summary.Status
        computer  = $env:COMPUTERNAME
        title     = $Summary.Title
        message   = $Summary.Body
        reclaimedBytes = [long]$Summary.Reclaimed
        failed    = $Summary.Failed
        findings  = $Summary.Serious
        timestamp = (Get-Date).ToUniversalTime().ToString('o')
        # Slack / Teams
        text      = "*$($Summary.Title)*`n``````$($Summary.Body)``````"
        # Discord
        content   = $null
        embeds    = @(
            [ordered]@{
                title       = $Summary.Title
                description = $Summary.Body
                color       = $colour
            }
        )
    }

    if (-not (Assert-WOCanMutate "send a webhook notification to $Url")) { return }

    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $json = $payload | ConvertTo-Json -Depth 5 -Compress
        $null = Invoke-RestMethod -Uri $Url -Method Post -Body $json -ContentType 'application/json' -TimeoutSec 20 -ErrorAction Stop
        Write-WOLog 'Webhook notification sent.' -Level OK -Indent 1
    } catch {
        Write-WOLog ("Webhook notification failed: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
    }
}

function Send-WOEmailNotification {
    param($Summary, $Config)

    if (-not $Config.to -or -not $Config.smtp) {
        Write-WOLog 'Email notification is incomplete (to/smtp missing).' -Level DEBUG -Indent 1
        return
    }

    # The password is deliberately NOT stored in config.json.
    $password = $env:WO_SMTP_PASSWORD
    if ($Config.user -and -not $password) {
        Write-WOLog 'SMTP user configured but the WO_SMTP_PASSWORD environment variable is not set; email skipped.' -Level WARN -Indent 1
        Add-WOTip 'To enable email notifications, set a machine environment variable named WO_SMTP_PASSWORD. It is never written to config.json.'
        return
    }

    if (-not (Assert-WOCanMutate "send an email notification to $($Config.to)")) { return }

    try {
        $msg = New-Object Net.Mail.MailMessage
        $msg.From = New-Object Net.Mail.MailAddress($(if ($Config.from) { $Config.from } else { $Config.to }))
        foreach ($to in ($Config.to -split '[;,]')) {
            if ($to.Trim()) { $msg.To.Add($to.Trim()) }
        }
        $msg.Subject = $Summary.Title
        $msg.Body = $Summary.Body + [Environment]::NewLine + [Environment]::NewLine + "Full report: $($Summary.ReportPath)"

        $client = New-Object Net.Mail.SmtpClient($Config.smtp, [int]$Config.port)
        $client.EnableSsl = [bool]$Config.useSsl
        if ($Config.user) {
            $client.Credentials = New-Object Net.NetworkCredential($Config.user, $password)
        }
        $client.Send($msg)
        $client.Dispose()
        $msg.Dispose()

        Write-WOLog ("Email notification sent to {0}." -f $Config.to) -Level OK -Indent 1
    } catch {
        Write-WOLog ("Email notification failed: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
    }
}
