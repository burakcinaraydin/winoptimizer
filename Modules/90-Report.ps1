# ============================================================================
#  90-Report.ps1  -  Console summary, HTML report, JSON output and trends
#
#  The HTML report is self-contained: no external stylesheet, no script, no
#  fonts. Trend charts are inline SVG generated from config.json's history, so
#  the report works from a file:// URL with no network at all.
# ============================================================================

function Get-WOHtmlEncoded {
    param([Parameter(Position = 0)]$Text)
    if ($null -eq $Text) { return '' }
    return ([string]$Text).Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;').Replace("'", '&#39;')
}

function Write-WOSummary {
    $elapsed = (Get-Date) - $Global:WO.StartTime

    Write-WOSection 'SUMMARY' ("Total time: {0}" -f (Format-WODuration $elapsed))

    $ok    = @($Global:WO.Results | Where-Object { $_.Status -eq 'Done' })
    $skip  = @($Global:WO.Results | Where-Object { $_.Status -eq 'Skipped' })
    $err   = @($Global:WO.Results | Where-Object { $_.Status -eq 'Failed' })
    $sim   = @($Global:WO.Results | Where-Object { $_.Status -eq 'Simulated' })
    $warn  = @($Global:WO.Results | Where-Object { $_.Status -eq 'Warning' })

    if (-not $Global:WO.Quiet) {
        Write-Host ''
        Write-Host ("   Completed : {0}" -f $ok.Count)   -ForegroundColor Green
        Write-Host ("   Skipped   : {0}" -f $skip.Count) -ForegroundColor DarkGray
        if ($warn.Count) { Write-Host ("   Warnings  : {0}" -f $warn.Count) -ForegroundColor Yellow }
        if ($sim.Count)  { Write-Host ("   Simulated : {0}" -f $sim.Count)  -ForegroundColor Magenta }
        if ($err.Count)  { Write-Host ("   Failed    : {0}" -f $err.Count)  -ForegroundColor Red }
        Write-Host ''
    }

    # --- Which steps were skipped, and why ----------------------------------
    # A bare "Skipped: 9" is the least useful number in the summary: it is the
    # one that most often explains everything else on the page (a clean-up that
    # reclaimed nothing, a health scan that never ran) and it used to be the one
    # piece of information nobody could get at without reading the whole log.
    if ($skip.Count -and -not $Global:WO.Quiet) {
        Write-Host '   Skipped steps:' -ForegroundColor DarkGray
        foreach ($g in ($skip | Group-Object Detail | Sort-Object Count -Descending)) {
            $reason = if ($g.Name) { $g.Name } else { 'no reason recorded' }
            Write-Host ("     {0,2} x  {1}" -f $g.Count, $reason) -ForegroundColor DarkGray
            foreach ($s in $g.Group) {
                Write-Host ("          - [{0}] {1}" -f $s.Category, $s.Action) -ForegroundColor DarkGray
            }
        }
        Write-Host ''
    }

    # --- Disk gain ----------------------------------------------------------
    $before = $Global:WO.VolumesBefore
    $after  = Get-WOVolumeSnapshot
    $Global:WO.VolumesAfter = $after
    $Global:WO.ShadowAfter  = Get-WOShadowUsedBytes

    $totalGain = 0
    if ($before -and $after) {
        if (-not $Global:WO.Quiet) { Write-Host '   Disk usage:' -ForegroundColor White }
        foreach ($a in $after) {
            $b = $before | Where-Object { $_.Letter -eq $a.Letter } | Select-Object -First 1
            if (-not $b) { continue }
            $gain = $a.Free - $b.Free
            $totalGain += $gain
            $colour = if ($gain -gt 0) { 'Green' } elseif ($gain -lt 0) { 'DarkYellow' } else { 'Gray' }
            if (-not $Global:WO.Quiet) {
                Write-Host ("     {0}:  {1,10} free  ->  {2,10} free   ({3})" -f `
                        $a.Letter, (Format-WOBytes $b.Free), (Format-WOBytes $a.Free),
                        $(if ($gain -ge 0) { '+' + (Format-WOBytes $gain) } else { (Format-WOBytes $gain) })) -ForegroundColor $colour
            }
        }
        if (-not $Global:WO.Quiet) { Write-Host '' }
    }
    $Global:WO.TotalGain = $totalGain

    # Two numbers, both true, reported as two numbers. "Reclaimed" now means
    # what the clean-up deleted; the free-space delta is labelled as what it is
    # and, when it disagrees with the first, the difference is accounted for.
    $space = Get-WOSpaceAccounting
    if (-not $Global:WO.Quiet) {
        Write-Host ("   >>> Deleted by clean-up   : {0}" -f (Format-WOBytes $space.Deleted)) -ForegroundColor $(if ($space.Deleted -gt 0) { 'Green' } else { 'Gray' })
        Write-Host ("   >>> Net free space change : {0}{1}" -f `
                $(if ($space.NetChange -ge 0) { '+' } else { '' }), (Format-WOBytes $space.NetChange)) `
                -ForegroundColor $(if ($space.NetChange -ge 0) { 'Green' } else { 'DarkYellow' })
        if ($space.NetChange -lt $space.Deleted -and $space.Reasons.Count) {
            Write-Host '       The two differ because:' -ForegroundColor DarkGray
            foreach ($r in $space.Reasons) {
                Write-Host ("         - {0}" -f $r) -ForegroundColor DarkGray
            }
        }
        Write-Host ''
    }

    # --- Security score -----------------------------------------------------
    if ($null -ne $Global:WO.SecurityScore -and -not $Global:WO.Quiet) {
        $sc = [int]$Global:WO.SecurityScore
        $colour = if ($sc -ge 85) { 'Green' } elseif ($sc -ge 65) { 'Yellow' } else { 'Red' }
        Write-Host ("   Security posture score: {0}/100" -f $sc) -ForegroundColor $colour
        Write-Host ''
    }

    # --- Findings -----------------------------------------------------------
    $findings = @($Global:WO.Findings)
    if ($findings.Count -gt 0 -and -not $Global:WO.Quiet) {
        $order = @{ 'Critical' = 0; 'High' = 1; 'Medium' = 2; 'Low' = 3; 'Info' = 4 }
        $sorted = $findings | Sort-Object { $order[$_.Severity] }
        $serious = @($sorted | Where-Object { $_.Severity -in @('Critical', 'High') })

        Write-Host ("   Findings: {0} total, {1} serious" -f $findings.Count, $serious.Count) -ForegroundColor $(if ($serious.Count) { 'Yellow' } else { 'Gray' })
        foreach ($f in ($sorted | Select-Object -First 10)) {
            $colour = switch ($f.Severity) {
                'Critical' { 'Red' } 'High' { 'Red' } 'Medium' { 'Yellow' } 'Low' { 'Gray' } default { 'DarkGray' }
            }
            Write-Host ("     [{0,-8}] {1}" -f $f.Severity, $f.Title) -ForegroundColor $colour
        }
        if ($findings.Count -gt 10) {
            Write-Host ("     ... and {0} more in the report" -f ($findings.Count - 10)) -ForegroundColor DarkGray
        }
        Write-Host ''
    }

    # --- Drift --------------------------------------------------------------
    if ($Global:WO.Drift -and -not $Global:WO.Quiet) {
        $d = $Global:WO.Drift
        $bits = @()
        if (@($d.programsAdded).Count)   { $bits += "$(@($d.programsAdded).Count) new programs" }
        if (@($d.startupAdded).Count)    { $bits += "$(@($d.startupAdded).Count) new startup entries" }
        if (@($d.tasksAdded).Count)      { $bits += "$(@($d.tasksAdded).Count) new scheduled tasks" }
        if (@($d.exclusionsAdded).Count) { $bits += "$(@($d.exclusionsAdded).Count) new Defender exclusions" }
        if ($bits.Count) {
            Write-Host ("   Since the previous run: {0}" -f ($bits -join ', ')) -ForegroundColor Cyan
            Write-Host ''
        }
    }

    # --- Errors -------------------------------------------------------------
    if ($err.Count -gt 0 -and -not $Global:WO.Quiet) {
        Write-Host '   Failed steps:' -ForegroundColor Red
        foreach ($e in $err) {
            Write-Host ("     - [{0}] {1}" -f $e.Category, $e.Action) -ForegroundColor Red
            if ($e.Detail) { Write-Host ("       {0}" -f $e.Detail) -ForegroundColor DarkRed }
        }
        Write-Host ''
    }

    # --- Tips ---------------------------------------------------------------
    if ($Global:WO.Tips.Count -gt 0 -and -not $Global:WO.Quiet) {
        Write-Host '   Notes and suggestions:' -ForegroundColor Yellow
        $n = 1
        foreach ($t in $Global:WO.Tips) {
            Write-Host ("     {0}. {1}" -f $n, $t) -ForegroundColor Yellow
            $n++
        }
        Write-Host ''
    }

    # --- Restart ------------------------------------------------------------
    if ($Global:WO.RebootRequired -and -not $Global:WO.Quiet) {
        Write-Host '   ***  A RESTART IS REQUIRED  ***' -ForegroundColor Black -BackgroundColor Yellow
        Write-Host '   Some changes only take effect after restarting.' -ForegroundColor Yellow
        Write-Host ''
    }

    # --- Paths --------------------------------------------------------------
    if (-not $Global:WO.Quiet) {
        Write-Host '   Records:' -ForegroundColor White
        Write-Host ("     Log     : {0}" -f $Global:WO.LogFile)   -ForegroundColor Gray
        Write-Host ("     Backup  : {0}" -f $Global:WO.BackupDir) -ForegroundColor Gray
        if ($Global:WO.HtmlReport) {
            Write-Host ("     Report  : {0}" -f $Global:WO.HtmlReport) -ForegroundColor Gray
        }
        if ($Global:WO.JsonReport) {
            Write-Host ("     JSON    : {0}" -f $Global:WO.JsonReport) -ForegroundColor Gray
        }
        Write-Host ''
        Write-Host ("   Changes recorded: {0}   Undo them with: .\Core\DSOpt.ps1 -Rollback" -f $Global:WO.Journal.Count) -ForegroundColor DarkGray
        Write-Host ''
    }
}

# ---------------------------------------------------------------------------
#  Trend chart (inline SVG, no dependencies)
# ---------------------------------------------------------------------------

function New-WOSparkline {
    param(
        [double[]]$Values,
        [string[]]$Labels = @(),
        [int]$Width = 520,
        [int]$Height = 120,
        [string]$Colour = '#2563eb',
        [string]$Unit = ''
    )

    if ($Values.Count -lt 2) { return '' }

    $min = ($Values | Measure-Object -Minimum).Minimum
    $max = ($Values | Measure-Object -Maximum).Maximum
    if ($max -eq $min) { $max = $min + 1 }

    $padX = 34; $padY = 14
    $plotW = $Width - ($padX * 2)
    $plotH = $Height - ($padY * 2)

    $points = @()
    for ($i = 0; $i -lt $Values.Count; $i++) {
        $x = $padX + [Math]::Round(($i / [Math]::Max(1, $Values.Count - 1)) * $plotW, 1)
        $y = $padY + [Math]::Round((1 - (($Values[$i] - $min) / ($max - $min))) * $plotH, 1)
        $points += "$x,$y"
    }
    $poly = $points -join ' '

    # Area fill underneath the line
    $areaPoints = "$padX,$($padY + $plotH) $poly $($padX + $plotW),$($padY + $plotH)"

    $dots = ''
    for ($i = 0; $i -lt $points.Count; $i++) {
        $xy = $points[$i] -split ','
        $title = if ($i -lt $Labels.Count) { Get-WOHtmlEncoded $Labels[$i] } else { "$($Values[$i])$Unit" }
        $dots += "<circle cx=`"$($xy[0])`" cy=`"$($xy[1])`" r=`"3`" fill=`"$Colour`"><title>$title</title></circle>"
    }

    return @"
<svg viewBox="0 0 $Width $Height" width="100%" height="$Height" role="img" style="max-width:${Width}px">
  <polyline points="$areaPoints" fill="$Colour" fill-opacity="0.12" stroke="none"/>
  <polyline points="$poly" fill="none" stroke="$Colour" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>
  $dots
  <text x="2" y="$($padY + 4)" font-size="10" fill="currentColor" opacity="0.55">$max$Unit</text>
  <text x="2" y="$($padY + $plotH + 4)" font-size="10" fill="currentColor" opacity="0.55">$min$Unit</text>
</svg>
"@
}

function Get-WOTrendSection {
    $cfg = $Global:WO.Config
    if (-not $cfg) { return '' }
    $history = @($cfg.history)
    if ($history.Count -lt 3) { return '' }

    $recent = @($history | Select-Object -Last 24)
    $labels = @($recent | ForEach-Object {
        try { ([datetime]::Parse($_.utc)).ToLocalTime().ToString('dd/MM HH:mm') } catch { '' }
    })

    $html = '<h2>Trends over the last ' + $recent.Count + ' runs</h2><div class="grid2">'

    # Free space on the system drive
    $freeVals = @($recent | ForEach-Object { if ($_.freeBytes) { [Math]::Round([double]$_.freeBytes / 1GB, 1) } else { 0 } })
    if (@($freeVals | Where-Object { $_ -gt 0 }).Count -ge 3) {
        $html += '<div class="card"><div class="k">System drive free space (GB)</div>' +
                 (New-WOSparkline -Values $freeVals -Labels $labels -Colour '#16a34a' -Unit ' GB') + '</div>'
    }

    # Boot time
    $bootVals = @($recent | ForEach-Object { if ($_.bootMs) { [Math]::Round([double]$_.bootMs / 1000, 1) } else { 0 } })
    if (@($bootVals | Where-Object { $_ -gt 0 }).Count -ge 3) {
        $html += '<div class="card"><div class="k">Boot time (seconds)</div>' +
                 (New-WOSparkline -Values $bootVals -Labels $labels -Colour '#d97706' -Unit ' s') + '</div>'
    }

    # Security score
    $scoreVals = @($recent | ForEach-Object { if ($_.score) { [double]$_.score } else { 0 } })
    if (@($scoreVals | Where-Object { $_ -gt 0 }).Count -ge 3) {
        $html += '<div class="card"><div class="k">Security posture score</div>' +
                 (New-WOSparkline -Values $scoreVals -Labels $labels -Colour '#2563eb') + '</div>'
    }

    # Findings
    $findVals = @($recent | ForEach-Object { if ($null -ne $_.findings) { [double]$_.findings } else { 0 } })
    if (@($findVals | Where-Object { $_ -gt 0 }).Count -ge 3) {
        $html += '<div class="card"><div class="k">Findings raised</div>' +
                 (New-WOSparkline -Values $findVals -Labels $labels -Colour '#dc2626') + '</div>'
    }

    $html += '</div>'
    return $html
}

# ---------------------------------------------------------------------------
#  HTML report
# ---------------------------------------------------------------------------

function New-WOHtmlReport {
    $file = Join-Path $Global:WO.ReportDir ("report-{0}.html" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $si   = $Global:WO.SystemInfo
    $elapsed = (Get-Date) - $Global:WO.StartTime

    $ok   = @($Global:WO.Results | Where-Object { $_.Status -eq 'Done' }).Count
    $skip = @($Global:WO.Results | Where-Object { $_.Status -eq 'Skipped' }).Count
    $err  = @($Global:WO.Results | Where-Object { $_.Status -eq 'Failed' }).Count

    $sb = New-Object System.Text.StringBuilder

    # Worked out here rather than inside the here-string: nesting quotes inside
    # a subexpression inside a double-quoted string is a parser trap.
    $seriousCount = @($Global:WO.Findings | Where-Object { $_.Severity -in @('Critical', 'High') }).Count
    $findingsClass = if ($seriousCount -gt 0) { 'err' } else { '' }
    $simulationTag = if ($Global:WO.DryRun) { ' (SIMULATION)' } else { '' }
    $reportSpace   = Get-WOSpaceAccounting

    $null = $sb.AppendLine(@"
<!DOCTYPE html>
<html lang="en-GB">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>DSOpt report - $(Get-Date -Format 'dd/MM/yyyy HH:mm')</title>
<style>
  :root {
    --bg:#f6f7f9; --card:#ffffff; --text:#16181d; --muted:#6b7280;
    --line:#e5e7eb; --ok:#16a34a; --warn:#d97706; --err:#dc2626; --accent:#2563eb;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --bg:#0f1115; --card:#171a21; --text:#e5e7eb; --muted:#9aa3b2;
      --line:#252932; --ok:#4ade80; --warn:#fbbf24; --err:#f87171; --accent:#60a5fa;
    }
  }
  * { box-sizing:border-box; }
  body { margin:0; padding:24px; background:var(--bg); color:var(--text);
         font:14px/1.6 -apple-system,'Segoe UI',Roboto,sans-serif; }
  .wrap { max-width:1120px; margin:0 auto; }
  h1 { font-size:24px; margin:0 0 4px; }
  h2 { font-size:16px; margin:28px 0 10px; padding-bottom:6px; border-bottom:1px solid var(--line); }
  .sub { color:var(--muted); margin-bottom:24px; }
  .grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(150px,1fr)); gap:12px; margin-bottom:8px; }
  .grid2 { display:grid; grid-template-columns:repeat(auto-fit,minmax(300px,1fr)); gap:12px; }
  .card { background:var(--card); border:1px solid var(--line); border-radius:10px; padding:14px 16px; }
  .card .k { color:var(--muted); font-size:11px; text-transform:uppercase; letter-spacing:.05em; }
  .card .v { font-size:22px; font-weight:600; margin-top:4px; }
  .ok{color:var(--ok)} .warn{color:var(--warn)} .err{color:var(--err)} .acc{color:var(--accent)}
  table { width:100%; border-collapse:collapse; background:var(--card);
          border:1px solid var(--line); border-radius:10px; overflow:hidden; }
  .scroll { overflow-x:auto; }
  th,td { padding:9px 12px; text-align:left; border-bottom:1px solid var(--line); font-size:13px; vertical-align:top; }
  th { background:rgba(127,127,127,.08); font-weight:600; font-size:11px;
       text-transform:uppercase; letter-spacing:.04em; color:var(--muted); }
  tr:last-child td { border-bottom:none; }
  .pill { display:inline-block; padding:2px 9px; border-radius:99px; font-size:11px; font-weight:600; white-space:nowrap; }
  .p-ok{background:rgba(22,163,74,.15); color:var(--ok)}
  .p-skip{background:rgba(127,127,127,.15); color:var(--muted)}
  .p-err{background:rgba(220,38,38,.15); color:var(--err)}
  .p-warn{background:rgba(217,119,6,.15); color:var(--warn)}
  .p-sim{background:rgba(37,99,235,.15); color:var(--accent)}
  .sev-Critical{background:rgba(220,38,38,.22); color:var(--err)}
  .sev-High{background:rgba(220,38,38,.15); color:var(--err)}
  .sev-Medium{background:rgba(217,119,6,.15); color:var(--warn)}
  .sev-Low{background:rgba(127,127,127,.15); color:var(--muted)}
  .sev-Info{background:rgba(37,99,235,.12); color:var(--accent)}
  ul.tips { background:var(--card); border:1px solid var(--line); border-left:3px solid var(--warn);
            border-radius:8px; padding:14px 14px 14px 34px; margin:0; }
  ul.tips li { margin-bottom:8px; }
  ul.tips li:last-child { margin-bottom:0; }
  .bar { height:8px; background:rgba(127,127,127,.18); border-radius:99px; overflow:hidden; min-width:90px; }
  .bar > i { display:block; height:100%; background:var(--accent); }
  .bar > i.full { background:var(--err); }
  .score { font-size:40px; font-weight:700; line-height:1; }
  footer { margin-top:36px; padding-top:14px; border-top:1px solid var(--line);
           color:var(--muted); font-size:12px; }
  code { background:rgba(127,127,127,.12); padding:1px 5px; border-radius:4px; font-size:12px; word-break:break-all; }
</style>
</head>
<body><div class="wrap">
<h1>DSOpt report</h1>
<div class="sub">$($si.ComputerName) &middot; $(Get-Date -Format 'dd MMMM yyyy, HH:mm') &middot; profile: <b>$($Global:WO.Mode)</b>$simulationTag</div>

<div class="grid">
  <div class="card"><div class="k">Deleted by clean-up</div><div class="v ok">$(Format-WOBytes $reportSpace.Deleted)</div></div>
  <div class="card"><div class="k">Net free space change</div><div class="v $(if($reportSpace.NetChange -ge 0){'ok'}else{'warn'})">$(if($reportSpace.NetChange -ge 0){'+'})$(Format-WOBytes $reportSpace.NetChange)</div></div>
  <div class="card"><div class="k">Completed</div><div class="v">$ok</div></div>
  <div class="card"><div class="k">Skipped</div><div class="v" style="color:var(--muted)">$skip</div></div>
  <div class="card"><div class="k">Failed</div><div class="v $(if($err -gt 0){'err'}else{'ok'})">$err</div></div>
  <div class="card"><div class="k">Findings</div><div class="v $findingsClass">$($Global:WO.Findings.Count)</div></div>
  <div class="card"><div class="k">Duration</div><div class="v">$(Format-WODuration $elapsed)</div></div>
</div>
"@)

    # --- Why the two space figures disagree ----------------------------------
    if ($reportSpace.NetChange -lt $reportSpace.Deleted -and $reportSpace.Reasons.Count) {
        $null = $sb.AppendLine('<ul class="tips"><li><b>Why the two space figures differ.</b> ' +
            '"Deleted by clean-up" is what was removed. "Net free space change" is the free space at the end minus the free space at the start, ' +
            'and the run itself, plus everything else the machine was doing for the duration, also uses the disk:<ul>')
        foreach ($r in $reportSpace.Reasons) {
            $null = $sb.AppendLine('<li>' + (Get-WOHtmlEncoded $r) + '</li>')
        }
        $null = $sb.AppendLine('</ul></li></ul>')
    }

    # --- Security score card -------------------------------------------------
    if ($null -ne $Global:WO.SecurityScore) {
        $sc = [int]$Global:WO.SecurityScore
        $cls = if ($sc -ge 85) { 'ok' } elseif ($sc -ge 65) { 'warn' } else { 'err' }
        $null = $sb.AppendLine(@"
<h2>Security posture</h2>
<div class="grid2">
  <div class="card">
    <div class="k">Score</div>
    <div class="score $cls">$sc<span style="font-size:16px;opacity:.5">/100</span></div>
    <div class="bar" style="margin-top:10px"><i style="width:$sc%"></i></div>
  </div>
"@)
        $failed = @($Global:WO.SecurityChecks | Where-Object { $_.State -eq 'Fail' })
        $passed = @($Global:WO.SecurityChecks | Where-Object { $_.State -eq 'Pass' }).Count
        $warned = @($Global:WO.SecurityChecks | Where-Object { $_.State -eq 'Warn' }).Count
        $null = $sb.AppendLine("<div class=`"card`"><div class=`"k`">Checks</div><div class=`"v`">$passed passed &middot; $($failed.Count) failed &middot; $warned warnings</div></div></div>")

        if ($failed.Count) {
            $null = $sb.AppendLine('<div class="scroll"><table><tr><th>Severity</th><th>Failed check</th><th>How to fix it</th></tr>')
            $order = @{ 'Critical' = 0; 'High' = 1; 'Medium' = 2; 'Low' = 3; 'Info' = 4 }
            foreach ($f in ($failed | Sort-Object { $order[$_.Severity] })) {
                $null = $sb.AppendLine("<tr><td><span class=`"pill sev-$($f.Severity)`">$($f.Severity)</span></td><td><b>$(Get-WOHtmlEncoded $f.Name)</b><br><span style=`"color:var(--muted)`">$(Get-WOHtmlEncoded $f.Detail)</span></td><td>$(Get-WOHtmlEncoded $f.Remedy)</td></tr>")
            }
            $null = $sb.AppendLine('</table></div>')
        }
    }

    # --- Findings ------------------------------------------------------------
    if ($Global:WO.Findings.Count -gt 0) {
        $order = @{ 'Critical' = 0; 'High' = 1; 'Medium' = 2; 'Low' = 3; 'Info' = 4 }
        $null = $sb.AppendLine('<h2>Findings</h2><div class="scroll"><table>')
        $null = $sb.AppendLine('<tr><th>Severity</th><th>Category</th><th>Finding</th><th>What to do</th></tr>')
        foreach ($f in ($Global:WO.Findings | Sort-Object { $order[$_.Severity] })) {
            $detailHtml = ''
            if ($f.Detail) {
                $detailHtml = '<br><span style="color:var(--muted)">' + (Get-WOHtmlEncoded $f.Detail) + '</span>'
            }
            $null = $sb.AppendLine("<tr><td><span class=`"pill sev-$($f.Severity)`">$($f.Severity)</span></td><td>$(Get-WOHtmlEncoded $f.Category)</td><td><b>$(Get-WOHtmlEncoded $f.Title)</b>$detailHtml</td><td>$(Get-WOHtmlEncoded $f.Remedy)</td></tr>")
        }
        $null = $sb.AppendLine('</table></div>')
    }

    # --- Trends --------------------------------------------------------------
    $trend = Get-WOTrendSection
    if ($trend) { $null = $sb.AppendLine($trend) }

    # --- System --------------------------------------------------------------
    $uptimeText = if ($si.Uptime) { "{0} days {1} hours" -f $si.Uptime.Days, $si.Uptime.Hours } else { '-' }
    $null = $sb.AppendLine(@"
<h2>System</h2>
<div class="scroll"><table>
<tr><th>Property</th><th>Value</th></tr>
<tr><td>Operating system</td><td>$($si.OSName) $($si.DisplayVersion) (build $($si.Build)$(if($si.Revision){".$($si.Revision)"}))</td></tr>
<tr><td>Architecture</td><td>$($si.Architecture)</td></tr>
<tr><td>Computer</td><td>$($si.Manufacturer) $($si.Model)$(if($si.IsLaptop){' (portable)'})$(if($si.IsVirtual){' (virtual machine)'})</td></tr>
<tr><td>Motherboard</td><td>$($si.BaseBoard)</td></tr>
<tr><td>Processor</td><td>$($si.CPU) &mdash; $($si.Cores) cores / $($si.Threads) threads</td></tr>
<tr><td>Memory</td><td>$(Format-WOBytes $si.RAMBytes) total, $(Format-WOBytes $si.FreeRAMBytes) free</td></tr>
<tr><td>Uptime</td><td>$uptimeText</td></tr>
<tr><td>PowerShell</td><td>$($si.PSVersion)</td></tr>
</table></div>
"@)

    # --- Boot performance ----------------------------------------------------
    if ($Global:WO.BootTimeMs) {
        $null = $sb.AppendLine('<h2>Boot performance</h2>')
        $null = $sb.AppendLine("<p>Last boot took <b>$([Math]::Round($Global:WO.BootTimeMs / 1000, 1)) seconds</b>.</p>")
        if ($Global:WO.BootDelays -and @($Global:WO.BootDelays).Count) {
            $null = $sb.AppendLine('<div class="scroll"><table><tr><th>Delay</th><th>Type</th><th>Component</th></tr>')
            foreach ($d in (@($Global:WO.BootDelays) | Select-Object -First 12)) {
                $sec = [Math]::Round($d.AvgMs / 1000, 1)
                $cls = if ($d.AvgMs -ge 5000) { 'err' } elseif ($d.AvgMs -ge 2000) { 'warn' } else { '' }
                $null = $sb.AppendLine("<tr><td class=`"$cls`"><b>$sec s</b></td><td>$(Get-WOHtmlEncoded $d.Kind)</td><td>$(Get-WOHtmlEncoded $d.Name)</td></tr>")
            }
            $null = $sb.AppendLine('</table></div>')
        }
    }

    # --- Network quality -----------------------------------------------------
    if ($Global:WO.NetworkQuality) {
        $q = $Global:WO.NetworkQuality
        $null = $sb.AppendLine('<h2>Connection quality</h2><div class="grid">')
        $null = $sb.AppendLine("<div class=`"card`"><div class=`"k`">Median latency</div><div class=`"v`">$($q.Median) ms</div></div>")
        $null = $sb.AppendLine("<div class=`"card`"><div class=`"k`">p95 latency</div><div class=`"v`">$($q.P95) ms</div></div>")
        $null = $sb.AppendLine("<div class=`"card`"><div class=`"k`">Jitter</div><div class=`"v $(if($q.Jitter -ge 30){'warn'})`">$($q.Jitter) ms</div></div>")
        $null = $sb.AppendLine("<div class=`"card`"><div class=`"k`">Packet loss</div><div class=`"v $(if($q.LossPct -ge 2){'err'})`">$($q.LossPct)%</div></div>")
        if ($Global:WO.Throughput) {
            $null = $sb.AppendLine("<div class=`"card`"><div class=`"k`">Download</div><div class=`"v`">$($Global:WO.Throughput) Mbit/s</div></div>")
        }
        if ($Global:WO.PathMtu) {
            $null = $sb.AppendLine("<div class=`"card`"><div class=`"k`">Path MTU</div><div class=`"v`">$($Global:WO.PathMtu)</div></div>")
        }
        $null = $sb.AppendLine('</div>')
    }

    # --- Drift ---------------------------------------------------------------
    if ($Global:WO.Drift) {
        $d = $Global:WO.Drift
        $rows = @(
            @{ Label = 'New programs';           Items = $d.programsAdded }
            @{ Label = 'Removed programs';       Items = $d.programsRemoved }
            @{ Label = 'Upgraded programs';      Items = $d.programsUpgraded }
            @{ Label = 'New Store packages';     Items = $d.storeAdded }
            @{ Label = 'New services';           Items = $d.servicesAdded }
            @{ Label = 'Service start changes';  Items = $d.serviceStart }
            @{ Label = 'New scheduled tasks';    Items = $d.tasksAdded }
            @{ Label = 'New startup entries';    Items = $d.startupAdded }
            @{ Label = 'Removed startup entries'; Items = $d.startupRemoved }
            @{ Label = 'Driver version changes'; Items = $d.driversChanged }
            @{ Label = 'New Defender exclusions'; Items = $d.exclusionsAdded }
            @{ Label = 'New root certificates';  Items = $d.rootCertsAdded }
            @{ Label = 'New browser extensions'; Items = $d.extensionsAdded }
        )
        $any = @($rows | Where-Object { @($_.Items).Count -gt 0 })
        if ($any.Count -or $d.hostsChanged) {
            $null = $sb.AppendLine('<h2>What changed since the previous run</h2><div class="scroll"><table>')
            $null = $sb.AppendLine('<tr><th>Change</th><th>Count</th><th>Details</th></tr>')
            foreach ($r in $any) {
                $items = @($r.Items)
                $shown = ($items | Select-Object -First 12 | ForEach-Object { Get-WOHtmlEncoded $_ }) -join '<br>'
                if ($items.Count -gt 12) { $shown += ("<br><i>... and {0} more</i>" -f ($items.Count - 12)) }
                $null = $sb.AppendLine("<tr><td><b>$($r.Label)</b></td><td>$($items.Count)</td><td>$shown</td></tr>")
            }
            if ($d.hostsChanged) {
                $null = $sb.AppendLine('<tr><td><b>hosts file</b></td><td>1</td><td>The hosts file changed since the previous snapshot.</td></tr>')
            }
            $null = $sb.AppendLine('</table></div>')
        }
    }

    # --- Disks ---------------------------------------------------------------
    if ($Global:WO.DiskInventory) {
        $null = $sb.AppendLine('<h2>Drives and the strategy applied</h2><div class="scroll"><table>')
        $null = $sb.AppendLine('<tr><th>Volume</th><th>Label</th><th>Media</th><th>Bus</th><th>Model</th><th>Used</th><th>Free</th><th>Fragmented</th><th>Action</th></tr>')
        foreach ($d in $Global:WO.DiskInventory) {
            $usedPct = if ($d.Size -gt 0) { [Math]::Round((($d.Size - $d.Free) / $d.Size) * 100, 0) } else { 0 }
            $barCls = if ($usedPct -ge 90) { ' class="full"' } else { '' }
            $fragTxt = if ($null -ne $d.Fragmentation) { "$($d.Fragmentation)%" } else { '-' }
            $null = $sb.AppendLine(@"
<tr>
  <td><b>$($d.Letter):</b></td>
  <td>$(Get-WOHtmlEncoded $d.Label)</td>
  <td>$($d.MediaType)</td>
  <td>$($d.BusType)</td>
  <td>$(Get-WOHtmlEncoded $d.Model)</td>
  <td><div class="bar"><i$barCls style="width:$usedPct%"></i></div>$usedPct%</td>
  <td>$(Format-WOBytes $d.Free) / $(Format-WOBytes $d.Size)</td>
  <td>$fragTxt</td>
  <td>$($d.Strategy)</td>
</tr>
"@)
        }
        $null = $sb.AppendLine('</table></div>')
    }

    # --- Drive health --------------------------------------------------------
    if ($Global:WO.DiskHealth -and @($Global:WO.DiskHealth).Count) {
        $null = $sb.AppendLine('<h2>Drive health</h2><div class="scroll"><table>')
        $null = $sb.AppendLine('<tr><th>Drive</th><th>Wear</th><th>Temperature</th><th>Powered on</th><th>Read errors</th></tr>')
        foreach ($h in $Global:WO.DiskHealth) {
            $wear = if ($null -ne $h.wear) { "$($h.wear)%" } else { '-' }
            $temp = if ($null -ne $h.temperature) { "$($h.temperature) C" } else { '-' }
            $hours = if ($null -ne $h.hours) { "$($h.hours) h" } else { '-' }
            $rerr = if ($null -ne $h.readErrors) { $h.readErrors } else { '-' }
            $wearCls = if ($null -ne $h.wear -and $h.wear -ge 80) { 'err' } elseif ($null -ne $h.wear -and $h.wear -ge 50) { 'warn' } else { '' }
            $null = $sb.AppendLine("<tr><td>$(Get-WOHtmlEncoded $h.name)</td><td class=`"$wearCls`">$wear</td><td>$temp</td><td>$hours</td><td>$rerr</td></tr>")
        }
        $null = $sb.AppendLine('</table></div>')
    }

    # --- Space analysis -------------------------------------------------------
    if ($Global:WO.LargestFolders -or $Global:WO.LargestFiles) {
        $null = $sb.AppendLine('<h2>Where the disk went</h2><div class="grid2">')
        if ($Global:WO.LargestFolders) {
            $null = $sb.AppendLine('<div class="card"><div class="k">Largest folders</div><table style="border:none;background:none">')
            foreach ($f in (@($Global:WO.LargestFolders) | Select-Object -First 10)) {
                $null = $sb.AppendLine("<tr><td style=`"border:none`"><b>$(Format-WOBytes $f.Size)</b></td><td style=`"border:none`"><code>$(Get-WOHtmlEncoded $f.Path)</code></td></tr>")
            }
            $null = $sb.AppendLine('</table></div>')
        }
        if ($Global:WO.LargestFiles) {
            $null = $sb.AppendLine('<div class="card"><div class="k">Largest files</div><table style="border:none;background:none">')
            foreach ($f in (@($Global:WO.LargestFiles) | Select-Object -First 10)) {
                $null = $sb.AppendLine("<tr><td style=`"border:none`"><b>$(Format-WOBytes $f.Size)</b></td><td style=`"border:none`"><code>$(Get-WOHtmlEncoded $f.Path)</code></td></tr>")
            }
            $null = $sb.AppendLine('</table></div>')
        }
        $null = $sb.AppendLine('</div>')
    }

    # --- DNS -----------------------------------------------------------------
    $dnsNow = $null
    try { $dnsNow = Get-WODnsState } catch { }
    if ($dnsNow -and $dnsNow.Adapters.Count) {
        $null = $sb.AppendLine('<h2>DNS configuration</h2><div class="scroll"><table>')
        $null = $sb.AppendLine('<tr><th>Adapter</th><th>Status</th><th>IPv4 DNS</th><th>IPv6 DNS</th><th>Source</th><th>DoH</th></tr>')
        foreach ($a in $dnsNow.Adapters) {
            $src = if ($a.IsStatic) { '<b>manually set</b>' } else { 'automatic (DHCP)' }
            $dohPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters\$($a.Guid)\DohInterfaceSettings\Doh"
            $dohOn = Test-Path -LiteralPath $dohPath
            $dohTxt = if ($dohOn) { '<span class="ok">encrypted</span>' } else { '<span style="opacity:.5">plain</span>' }
            $null = $sb.AppendLine("<tr><td><b>$(Get-WOHtmlEncoded $a.Name)</b></td><td>$($a.Status)</td><td>$(Get-WOHtmlEncoded ($a.Effective4 -join ', '))</td><td>$(Get-WOHtmlEncoded ($a.Effective6 -join ', '))</td><td>$src</td><td>$dohTxt</td></tr>")
        }
        $null = $sb.AppendLine('</table></div>')

        if ($dnsNow.MatchedPreset -or $dnsNow.OurPreset) {
            $who = if ($dnsNow.MatchedPreset) { $Script:WODnsPresets[$dnsNow.MatchedPreset].Name } else { $dnsNow.OurPreset }
            $null = $sb.AppendLine("<p style=`"color:var(--muted)`">Recognised provider: <b>$(Get-WOHtmlEncoded $who)</b></p>")
        }
    }

    if ($Global:WO.DnsBenchmark) {
        $null = $sb.AppendLine('<h2>DNS benchmark</h2><div class="scroll"><table>')
        $null = $sb.AppendLine('<tr><th>Provider</th><th>Server</th><th>Latency</th><th>Ad blocking</th></tr>')
        foreach ($b in $Global:WO.DnsBenchmark) {
            $ms = switch ($b.Status) {
                'OK'      { "$($b.Latency) ms" }
                'DohOnly' { '<span class="warn">DoH only (plain DNS blocked)</span>' }
                default   { '<span class="err">unreachable</span>' }
            }
            $null = $sb.AppendLine("<tr><td>$(Get-WOHtmlEncoded $b.Name)</td><td><code>$($b.Server)</code></td><td>$ms</td><td>$($b.Blocking)</td></tr>")
        }
        $null = $sb.AppendLine('</table></div>')
    }

    # --- Hardware profile ----------------------------------------------------
    if ($Global:WO.HardwareProfile) {
        $hp = $Global:WO.HardwareProfile
        $null = $sb.AppendLine('<h2>Hardware profile</h2>')
        $null = $sb.AppendLine("<p><b>Present:</b> $(Get-WOHtmlEncoded ($hp.Present -join ', '))<br><b>Absent:</b> <span style=`"color:var(--muted)`">$(Get-WOHtmlEncoded ($hp.Absent -join ', '))</span></p>")
        $null = $sb.AppendLine('<p style="color:var(--muted);font-size:12px">Service decisions were based on this profile: services for hardware that is not present were set to Manual.</p>')
    }

    # --- Disk before/after ---------------------------------------------------
    if ($Global:WO.VolumesBefore -and $Global:WO.VolumesAfter) {
        $null = $sb.AppendLine('<h2>Disk space: before and after</h2><div class="scroll"><table>')
        $null = $sb.AppendLine('<tr><th>Volume</th><th>Free before</th><th>Free after</th><th>Difference</th></tr>')
        foreach ($a in $Global:WO.VolumesAfter) {
            $b = $Global:WO.VolumesBefore | Where-Object { $_.Letter -eq $a.Letter } | Select-Object -First 1
            if (-not $b) { continue }
            $gain = $a.Free - $b.Free
            $cls  = if ($gain -gt 0) { 'ok' } elseif ($gain -lt 0) { 'warn' } else { '' }
            $sign = if ($gain -ge 0) { '+' } else { '' }
            $null = $sb.AppendLine("<tr><td><b>$($a.Letter):</b></td><td>$(Format-WOBytes $b.Free)</td><td>$(Format-WOBytes $a.Free)</td><td class=`"$cls`"><b>$sign$(Format-WOBytes $gain)</b></td></tr>")
        }
        $null = $sb.AppendLine('</table></div>')
    }

    # --- Actions -------------------------------------------------------------
    $null = $sb.AppendLine('<h2>Everything that was done</h2><div class="scroll"><table>')
    $null = $sb.AppendLine('<tr><th>Category</th><th>Action</th><th>Result</th><th>Time</th><th>Detail</th></tr>')
    foreach ($r in $Global:WO.Results) {
        $pill = switch ($r.Status) {
            'Done'      { 'p-ok' }
            'Skipped'   { 'p-skip' }
            'Failed'    { 'p-err' }
            'Warning'   { 'p-warn' }
            'Simulated' { 'p-sim' }
            default     { 'p-skip' }
        }
        $dur = if ($r.Duration -and $r.Duration.TotalSeconds -ge 0.5) { Format-WODuration $r.Duration } else { '' }
        $det = Get-WOHtmlEncoded("$($r.Detail)")
        if (-not $det -and $r.Freed -gt 0) { $det = "reclaimed: $(Format-WOBytes $r.Freed)" }
        $null = $sb.AppendLine("<tr><td>$($r.Category)</td><td>$(Get-WOHtmlEncoded($r.Action))</td><td><span class=`"pill $pill`">$($r.Status)</span></td><td>$dur</td><td>$det</td></tr>")
    }
    $null = $sb.AppendLine('</table></div>')

    # --- Change journal ------------------------------------------------------
    if ($Global:WO.Journal.Count -gt 0) {
        $byKind = $Global:WO.Journal | Group-Object kind | Sort-Object Count -Descending
        $null = $sb.AppendLine("<h2>Change journal ($($Global:WO.Journal.Count) recorded changes)</h2>")
        $null = $sb.AppendLine('<p style="color:var(--muted)">Every one of these can be reversed with <code>Core\DSOpt.ps1 -Rollback</code>. Registry values that did not previously exist are deleted rather than restored, which a plain .reg import cannot do.</p>')
        $null = $sb.AppendLine('<div class="grid">')
        foreach ($g in $byKind) {
            $null = $sb.AppendLine("<div class=`"card`"><div class=`"k`">$($g.Name)</div><div class=`"v`">$($g.Count)</div></div>")
        }
        $null = $sb.AppendLine('</div>')

        $regChanges = @($Global:WO.Journal | Where-Object { $_.kind -eq 'registry' })
        if ($regChanges.Count) {
            $null = $sb.AppendLine('<div class="scroll"><table><tr><th>Key</th><th>Value name</th><th>Previous</th><th>New</th><th>Undo</th></tr>')
            foreach ($c in ($regChanges | Select-Object -First 250)) {
                $old = if (-not $c.existed) { '<i style="opacity:.5">(did not exist)</i>' } else { Get-WOHtmlEncoded("$($c.oldValue)") }
                $undo = if ($c.undo -eq 'delete') { '<span class="pill p-warn">delete</span>' } else { '<span class="pill p-ok">restore</span>' }
                $null = $sb.AppendLine("<tr><td><code>$(Get-WOHtmlEncoded($c.target))</code></td><td>$(Get-WOHtmlEncoded($c.name))</td><td>$old</td><td><b>$(Get-WOHtmlEncoded("$($c.newValue)"))</b></td><td>$undo</td></tr>")
            }
            if ($regChanges.Count -gt 250) {
                $null = $sb.AppendLine("<tr><td colspan=`"5`"><i>... and $($regChanges.Count - 250) more, see change-journal.json</i></td></tr>")
            }
            $null = $sb.AppendLine('</table></div>')
        }
    }

    # --- Service changes -----------------------------------------------------
    if ($Global:WO.ServiceChanges.Count -gt 0) {
        $null = $sb.AppendLine("<h2>Service changes ($($Global:WO.ServiceChanges.Count))</h2><div class=`"scroll`"><table>")
        $null = $sb.AppendLine('<tr><th>Service</th><th>Previous start type</th><th>New start type</th></tr>')
        foreach ($s in $Global:WO.ServiceChanges) {
            $null = $sb.AppendLine("<tr><td>$($s.Name)</td><td>$($s.Old)</td><td><b>$($s.New)</b></td></tr>")
        }
        $null = $sb.AppendLine('</table></div>')
    }

    # --- Startup -------------------------------------------------------------
    if ($Global:WO.StartupItems -and $Global:WO.StartupItems.Count -gt 0) {
        $null = $sb.AppendLine("<h2>Programs that run at startup ($($Global:WO.StartupItems.Count))</h2><div class=`"scroll`"><table>")
        $null = $sb.AppendLine('<tr><th>Name</th><th>Source</th><th>Command</th></tr>')
        foreach ($i in $Global:WO.StartupItems) {
            $src = if ($i.Source -match 'HKLM') { 'System' } elseif ($i.Source -match 'HKCU') { 'User' } else { 'Folder' }
            $null = $sb.AppendLine("<tr><td>$(Get-WOHtmlEncoded($i.Name))</td><td>$src</td><td><code>$(Get-WOHtmlEncoded("$($i.Command)"))</code></td></tr>")
        }
        $null = $sb.AppendLine('</table></div>')
    }

    # --- Tips ----------------------------------------------------------------
    if ($Global:WO.Tips.Count -gt 0) {
        $null = $sb.AppendLine('<h2>Notes and suggestions</h2><ul class="tips">')
        foreach ($t in $Global:WO.Tips) {
            $null = $sb.AppendLine("<li>$(Get-WOHtmlEncoded($t))</li>")
        }
        $null = $sb.AppendLine('</ul>')
    }

    # --- Extra reports -------------------------------------------------------
    if ($Global:WO.ExtraReports.Count -gt 0) {
        $null = $sb.AppendLine('<h2>Additional reports</h2><ul>')
        foreach ($e in $Global:WO.ExtraReports) {
            $null = $sb.AppendLine("<li><a href=`"$([Uri]::EscapeUriString((Split-Path $e -Leaf)))`">$(Split-Path $e -Leaf)</a></li>")
        }
        $null = $sb.AppendLine('</ul>')
    }

    $rebootNote = if ($Global:WO.RebootRequired) {
        '<p class="warn"><b>A restart is required:</b> some changes only take effect after restarting.</p>'
    } else { '' }

    $null = $sb.AppendLine(@"
$rebootNote
<footer>
DSOpt v$($Global:WO.Version) &middot; log: <code>$($Global:WO.LogFile)</code><br>
Backups: <code>$($Global:WO.BackupDir)</code><br>
To reverse every recorded change: <code>Core\DSOpt.ps1 -Rollback</code>
</footer>
</div></body></html>
"@)

    try {
        [IO.File]::WriteAllText($file, $sb.ToString(), [Text.UTF8Encoding]::new($true))
        $Global:WO.HtmlReport = $file
        Write-WOLog ("HTML report written: {0}" -f $file) -Level OK
    } catch {
        Write-WOLog ("The report could not be written: {0}" -f $_.Exception.Message) -Level WARN
    }

    # CSV: a machine-readable action log
    try {
        $csv = Join-Path $Global:WO.ReportDir ("actions-{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $Global:WO.Results | Select-Object Time, Category, Action, Status, Detail,
            @{ n = 'FreedBytes'; e = { [long]$_.Freed } },
            @{ n = 'DurationSec'; e = { [Math]::Round($_.Duration.TotalSeconds, 1) } } |
            Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    } catch { }

    New-WOJsonReport | Out-Null

    return $file
}

# ---------------------------------------------------------------------------
#  JSON report - for monitoring, dashboards and multi-machine collection
# ---------------------------------------------------------------------------

function New-WOJsonReport {
    $file = Join-Path $Global:WO.ReportDir ("report-{0}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $si = $Global:WO.SystemInfo
    $elapsed = (Get-Date) - $Global:WO.StartTime
    $jsonSpace = Get-WOSpaceAccounting

    $doc = [ordered]@{
        # The shape is unchanged, so this is still version 1 - only the name of
        # the tool that emits it moved on. Reports written before the rename
        # carry 'windows-optimizer/report/1'; anything parsing both should
        # accept either. Nothing in this tool reads the field back.
        schema    = 'dsopt/report/1'
        tool      = [ordered]@{ name = 'DSOpt'; version = $Global:WO.Version; mode = $Global:WO.Mode; dryRun = $Global:WO.DryRun }
        run       = [ordered]@{
            startedUtc  = $Global:WO.StartTime.ToUniversalTime().ToString('o')
            finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
            durationSec = [Math]::Round($elapsed.TotalSeconds, 1)
            rebootRequired = $Global:WO.RebootRequired
            restorePoint   = $Global:WO.RestorePointCreated
            postflightOk   = $Global:WO.PostflightOk
        }
        system    = [ordered]@{
            computer     = $si.ComputerName
            os           = $si.OSName
            version      = $si.DisplayVersion
            build        = $si.Build
            cpu          = $si.CPU
            ramBytes     = [long]$si.RAMBytes
            isLaptop     = $si.IsLaptop
            isVirtual    = $si.IsVirtual
            uptimeHours  = if ($si.Uptime) { [Math]::Round($si.Uptime.TotalHours, 1) } else { 0 }
        }
        summary   = [ordered]@{
            # reclaimedBytes is retained under its original name because the
            # remote-collection path in Core\DSOpt.ps1 reads it, but it is the
            # NET free-space delta and can legitimately be negative. Use
            # deletedBytes for "how much did the clean-up remove".
            reclaimedBytes = [long]$Global:WO.TotalGain
            netChangeBytes = [long]$Global:WO.TotalGain
            deletedBytes   = [long]$Global:WO.Freed
            shadowDeltaBytes = $(if ($null -ne $jsonSpace.ShadowDelta) { [long]$jsonSpace.ShadowDelta } else { $null })
            spaceNotes     = @($jsonSpace.Reasons)
            completed      = @($Global:WO.Results | Where-Object { $_.Status -eq 'Done' }).Count
            skipped        = @($Global:WO.Results | Where-Object { $_.Status -eq 'Skipped' }).Count
            failed         = @($Global:WO.Results | Where-Object { $_.Status -eq 'Failed' }).Count
            changes        = $Global:WO.Journal.Count
            findings       = $Global:WO.Findings.Count
            securityScore  = $Global:WO.SecurityScore
            bootTimeMs     = $Global:WO.BootTimeMs
            reliability    = $Global:WO.ReliabilityIndex
        }
        findings  = @($Global:WO.Findings | ForEach-Object {
            [ordered]@{ severity = $_.Severity; category = $_.Category; title = $_.Title; detail = $_.Detail; remedy = $_.Remedy }
        })
        actions   = @($Global:WO.Results | ForEach-Object {
            [ordered]@{ category = $_.Category; action = $_.Action; status = $_.Status; detail = $_.Detail
                        freedBytes = [long]$_.Freed; durationSec = [Math]::Round($_.Duration.TotalSeconds, 1) }
        })
        volumes   = @($Global:WO.VolumesAfter | ForEach-Object {
            # $after has to be captured: inside the Where-Object below, $_ is
            # the volume being tested, not the one being reported.
            $after  = $_
            $before = @($Global:WO.VolumesBefore | Where-Object { $_.Letter -eq $after.Letter }) | Select-Object -First 1
            [ordered]@{
                letter          = $after.Letter
                label           = $after.Label
                sizeBytes       = [long]$after.Size
                freeBytes       = [long]$after.Free
                freeBeforeBytes = if ($before) { [long]$before.Free } else { $null }
                gainBytes       = if ($before) { [long]($after.Free - $before.Free) } else { $null }
            }
        })
        network   = if ($Global:WO.NetworkQuality) {
            [ordered]@{ medianMs = $Global:WO.NetworkQuality.Median; p95Ms = $Global:WO.NetworkQuality.P95
                        jitterMs = $Global:WO.NetworkQuality.Jitter; lossPct = $Global:WO.NetworkQuality.LossPct
                        throughputMbps = $Global:WO.Throughput; pathMtu = $Global:WO.PathMtu }
        } else { $null }
        security  = @($Global:WO.SecurityChecks | ForEach-Object {
            [ordered]@{ name = $_.Name; state = $_.State; severity = $_.Severity }
        })
        tips      = @($Global:WO.Tips)
        errors    = @($Global:WO.Errors)
    }

    try {
        [IO.File]::WriteAllText($file, ($doc | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($true)))
        $Global:WO.JsonReport = $file
        Write-WOLog ("JSON report written: {0}" -f (Split-Path $file -Leaf)) -Level DEBUG
    } catch {
        Write-WOLog ("The JSON report could not be written: {0}" -f $_.Exception.Message) -Level DEBUG
    }
    return $file
}
