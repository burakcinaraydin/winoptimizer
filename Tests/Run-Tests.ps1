<#
.SYNOPSIS
    Dependency-free test runner for DSOpt.

.DESCRIPTION
    DSOpt.Tests.ps1 uses Pester 5 syntax. Windows ships with
    Pester 3.4, which cannot run it, and installing a module is not something
    a maintenance tool should require just to verify itself.

    This runner covers the same ground with no dependencies at all:

        .\Tests\Run-Tests.ps1

    It never touches the real machine. Everything is written to a temporary
    folder and a scratch registry key under HKCU, both removed afterwards.

    Exit code 0 = all passed, 1 = at least one failure.
#>

[CmdletBinding()]
param([switch]$Detailed)

$ErrorActionPreference = 'Continue'
$global:WOTestPass = 0
$global:WOTestFail = 0
$global:WOTestFailures = @()
$global:WOTestGroup = ''

function TestGroup {
    param([string]$Name)
    $global:WOTestGroup = $Name
    Write-Host ''
    Write-Host "  $Name" -ForegroundColor White
}

function Check {
    param([string]$Name, [scriptblock]$Test)
    try {
        # Run the assertion in this scope so that anything it dot-sources or
        # defines stays visible to later checks.
        $result = . $Test
        if ($result) {
            $global:WOTestPass++
            if ($Detailed) { Write-Host "    [pass] $Name" -ForegroundColor DarkGreen }
        } else {
            $global:WOTestFail++
            $global:WOTestFailures += "$global:WOTestGroup / $Name"
            Write-Host "    [FAIL] $Name" -ForegroundColor Red
        }
    } catch {
        $global:WOTestFail++
        $global:WOTestFailures += "$global:WOTestGroup / $Name : $($_.Exception.Message)"
        Write-Host "    [ERR ] $Name -> $($_.Exception.Message)" -ForegroundColor Red
    }
}

# ---------------------------------------------------------------------------
#  Harness
# ---------------------------------------------------------------------------

$root = Split-Path -Parent $PSScriptRoot
$moduleDir = Join-Path $root 'Modules'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("dsopt-test-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$testKey = 'HKCU:\SOFTWARE\DSOptSelfTest'

# Read the tool version out of the entry script rather than repeating it here.
# A hard-coded copy is a copy that drifts: this one sat at 2.0.0 while the tool
# moved to 2.1.0, so every report and journal the self test produced carried a
# version that had not existed for two releases. Resolution is asserted below,
# so a change to the shape of that line fails a test instead of going unnoticed.
$toolVersion = ''
try {
    $coreSource = Get-Content -LiteralPath (Join-Path $root 'Core\DSOpt.ps1') -Raw -ErrorAction Stop
    if ($coreSource -match "(?m)^\s+Version\s+=\s+'([^']+)'") { $toolVersion = $Matches[1] }
} catch { }

foreach ($sub in @('', 'Backups', 'Logs', 'Reports', 'Profiles', 'Inventory')) {
    $p = if ($sub) { Join-Path $tempRoot $sub } else { $tempRoot }
    $null = New-Item -ItemType Directory -Path $p -Force
}

$Global:WO = @{
    Version = "$toolVersion-test"; Root = $tempRoot
    LogFile = Join-Path $tempRoot 'Logs\test.log'
    BackupDir = Join-Path $tempRoot 'Backups'
    ReportDir = Join-Path $tempRoot 'Reports'
    StartTime = Get-Date
    Mode = 'Balanced'; DryRun = $false; Silent = $true; Quiet = $true; Verbose = $false
    CurrentModule = 'TEST'; CurrentStep = 'test'; Blocks = @{}; MutationCount = 0
    Freed = [double]0; TotalGain = [double]0; RebootRequired = $false
    Results = New-Object System.Collections.ArrayList
    Errors = New-Object System.Collections.ArrayList
    Tips = New-Object System.Collections.ArrayList
    Findings = New-Object System.Collections.ArrayList
    Journal = New-Object System.Collections.ArrayList
    SimulatedChanges = New-Object System.Collections.ArrayList
    RegistryChanges = New-Object System.Collections.ArrayList
    ServiceChanges = New-Object System.Collections.ArrayList
    TaskChanges = New-Object System.Collections.ArrayList
    BackedUpKeys = New-Object System.Collections.ArrayList
    ExtraReports = @()
}

Write-Host ''
Write-Host '  DSOpt - self test' -ForegroundColor Cyan
Write-Host '  ============================================================' -ForegroundColor DarkCyan

try {

    # -----------------------------------------------------------------------
    TestGroup 'Every script file parses'

    $allFiles = @(Get-ChildItem -Path (Join-Path $moduleDir '*.ps1')) +
                @(Get-Item (Join-Path $root 'Core\DSOpt.ps1')) +
                @(Get-ChildItem -Path (Join-Path $PSScriptRoot '*.ps1'))
    foreach ($f in $allFiles) {
        $file = $f
        Check "$($file.Name) has no syntax errors" {
            $e = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$e)
            $e.Count -eq 0
        }
    }

    # -----------------------------------------------------------------------
    TestGroup 'Modules load'

    # Dot-sourced at script scope on purpose: everything defined here has to
    # stay visible to every check that follows.
    $loadErrors = @()
    foreach ($f in (Get-ChildItem -Path (Join-Path $moduleDir '*.ps1') | Sort-Object Name)) {
        try { . $f.FullName } catch { $loadErrors += "$($f.Name): $($_.Exception.Message)" }
    }

    Check 'every module dot-sources cleanly' {
        if ($loadErrors.Count) { $loadErrors | ForEach-Object { Write-Host "      $_" -ForegroundColor DarkRed } }
        $loadErrors.Count -eq 0
    }
    Check 'core functions are available'    { (Get-Command Format-WOBytes -ErrorAction SilentlyContinue) -ne $null }
    Check 'journal functions are available' { (Get-Command Add-WOJournalEntry -ErrorAction SilentlyContinue) -ne $null }
    Check 'config functions are available'  { (Get-Command Get-WOConfig -ErrorAction SilentlyContinue) -ne $null }

    # -----------------------------------------------------------------------
    TestGroup 'Formatting helpers'

    Check 'Format-WOBytes handles bytes'       { (Format-WOBytes 512) -eq '512 B' }
    Check 'Format-WOBytes handles kilobytes'   { (Format-WOBytes 2048) -match 'KB' }
    Check 'Format-WOBytes handles megabytes'   { (Format-WOBytes 5MB) -match 'MB' }
    Check 'Format-WOBytes handles gigabytes'   { (Format-WOBytes 3GB) -match 'GB' }
    Check 'Format-WOBytes handles terabytes'   { (Format-WOBytes 2TB) -match 'TB' }
    Check 'Format-WOBytes handles zero'        { (Format-WOBytes 0) -eq '0 B' }
    Check 'Format-WOBytes signs negatives'     { (Format-WOBytes (-5MB)) -match '^-' }
    Check 'Format-WODuration uses seconds'     { (Format-WODuration ([TimeSpan]::FromSeconds(42))) -match 's$' }
    Check 'Format-WODuration uses minutes'     { (Format-WODuration ([TimeSpan]::FromMinutes(5))) -match 'min' }
    Check 'Format-WODuration uses hours'       { (Format-WODuration ([TimeSpan]::FromHours(2))) -match 'h' }

    # -----------------------------------------------------------------------
    TestGroup 'Registry path conversion'

    Check 'PS path -> native'      { (ConvertTo-WORegNativePath 'HKLM:\SOFTWARE\Test') -eq 'HKLM\SOFTWARE\Test' }
    Check 'native -> PS path'      { (ConvertTo-WOPsPath 'HKLM\SOFTWARE\Test') -eq 'HKLM:\SOFTWARE\Test' }
    Check 'HKCU round-trips'       { (ConvertTo-WOPsPath (ConvertTo-WORegNativePath 'HKCU:\SOFTWARE\X')) -eq 'HKCU:\SOFTWARE\X' }
    Check 'HKU maps to Registry::' { (ConvertTo-WOPsPath 'HKU\S-1-5-21-1\X') -eq 'Registry::HKEY_USERS\S-1-5-21-1\X' }

    # -----------------------------------------------------------------------
    TestGroup 'Profile ranking'

    Check 'Safe ranks below Balanced'          { (Get-WOProfileRank 'Safe') -lt (Get-WOProfileRank 'Balanced') }
    Check 'Balanced ranks below Aggressive'    { (Get-WOProfileRank 'Balanced') -lt (Get-WOProfileRank 'Aggressive') }
    Check 'unknown profile ranks lowest'       { (Get-WOProfileRank 'Nonsense') -eq 1 }
    Check 'Balanced allows a Safe step'        { $Global:WO.Mode = 'Balanced'; Test-WOProfileAllows 'Safe' }
    Check 'Balanced blocks an Aggressive step' { $Global:WO.Mode = 'Balanced'; -not (Test-WOProfileAllows 'Aggressive') }

    # -----------------------------------------------------------------------
    TestGroup 'Crash dumps are always out of scope'

    foreach ($p in @('C:\Windows\Minidump', 'C:\Windows\MEMORY.DMP', 'C:\Windows\LiveKernelReports',
                     'C:\Users\Someone\AppData\Local\CrashDumps',
                     'C:\ProgramData\Microsoft\Windows\WER\ReportQueue',
                     'C:\ProgramData\Microsoft\Windows\WER')) {
        $path = $p
        Check "recognised as a crash dump path: $p" { Test-WOCrashDumpPath -Path $path }
    }
    Check 'an ordinary temp folder is not flagged' { -not (Test-WOCrashDumpPath -Path 'C:\Windows\Temp') }

    Check 'Remove-WOPathContent refuses a dump folder' {
        $dumpDir = Join-Path $tempRoot 'Minidump'
        $null = New-Item -ItemType Directory -Path $dumpDir -Force
        Set-Content -LiteralPath (Join-Path $dumpDir 'test.dmp') -Value 'x' -Force
        $freed = Remove-WOPathContent -Path $dumpDir -Label 'test dumps'
        ($freed -eq 0) -and (Test-Path -LiteralPath (Join-Path $dumpDir 'test.dmp'))
    }

    Check 'cleanmgr never-include lists the memory dump category' {
        $Script:CleanNeverInclude -contains 'System error memory dump files'
    }
    Check 'cleanmgr never-include lists the minidump category' {
        $Script:CleanNeverInclude -contains 'System error minidump files'
    }
    Check 'cleanmgr never-include covers Windows Error Reporting' {
        ($Script:CleanNeverInclude -join '|') -match 'Error Reporting'
    }
    Check 'cleanmgr never-include protects the Downloads folder' {
        $Script:CleanNeverInclude -contains 'DownloadsFolder'
    }
    Check 'no dump category leaks into the Balanced list' {
        $Script:CleanBalancedOnly -notcontains 'System error minidump files'
    }
    Check 'no dump category leaks into the Aggressive list' {
        $Script:CleanAggressiveOnly -notcontains 'System error minidump files'
    }

    # -----------------------------------------------------------------------
    TestGroup 'Sources stay ASCII-only'

    # PowerShell 5.1 decodes a .ps1 with no byte-order mark using the machine's
    # ANSI code page, so a UTF-8 source file without a BOM means one thing on a
    # US machine and another on a Turkish one. Every file here is ASCII, which
    # makes the question moot - but only for as long as it stays that way, and
    # a stray accented character in a comment is very easy to add by accident.
    foreach ($f in $allFiles) {
        $srcFile = $f
        Check "$($srcFile.Name) contains no non-ASCII bytes" {
            $bytes = [IO.File]::ReadAllBytes($srcFile.FullName)
            $high = @($bytes | Where-Object { $_ -gt 0x7F })
            if ($high.Count) { Write-Host "      $($high.Count) byte(s) above 0x7F" -ForegroundColor DarkRed }
            $high.Count -eq 0
        }
    }

    # -----------------------------------------------------------------------
    TestGroup 'Confirmation is never assumed'

    Check '-AskUser steps do not run unattended in silent mode' {
        # A scheduled -Silent -Mode Aggressive run used to execute every -AskUser
        # step without asking anyone: it cleared the event logs, deleted
        # Windows.old and turned off location services on the strength of nobody
        # being there to object.
        $Global:WO.Silent = $true
        $Global:WO.DryRun = $false
        $Global:WO.Results.Clear()
        $script:askUserRan = $false
        Invoke-WOAction -Name 'destructive test step' -Key 'SelfTestAskUser' -Category 'Test' -AskUser -Script {
            $script:askUserRan = $true
        }
        $skipped = @($Global:WO.Results | Where-Object { $_.Action -eq 'destructive test step' -and $_.Status -eq 'Skipped' })
        (-not $script:askUserRan) -and ($skipped.Count -eq 1)
    }

    Check 'the skip is recorded with a reason, not silently' {
        @($Global:WO.Results | Where-Object { $_.Action -eq 'destructive test step' }).Detail -match 'confirmation'
    }

    Check 'a policy profile can still force an -AskUser step on' {
        $Global:WO.Results.Clear()
        $script:forcedRan = $false
        $Script:WOPolicy = [pscustomobject]@{ steps = [pscustomobject]@{ SelfTestForced = 'on' } }
        Invoke-WOAction -Name 'forced test step' -Key 'SelfTestForced' -Category 'Test' -AskUser -Script {
            $script:forcedRan = $true
        }
        $Script:WOPolicy = $null
        $script:forcedRan
    }

    Check 'clearing the event logs is not part of any profile' {
        # It reclaims almost nothing and destroys the crash, hardware and
        # service history every later diagnosis depends on. It runs only when
        # -ClearEventLogs asks for it by name.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '20-Cleanup.ps1') -Raw
        $gated = $src -match "if \(\`$Global:WO\.ClearEventLogs\)"
        # The step must no longer be reachable by profile rank alone.
        $byProfile = $src -match "-Key 'EventLogs'[^\r\n]*-MinProfile"
        $gated -and (-not $byProfile)
    }

    Check 'the parameter that enables it exists on the entry script' {
        $core = Get-Content -LiteralPath (Join-Path $root 'Core\DSOpt.ps1') -Raw
        ($core -match '\[switch\]\$ClearEventLogs') -and ($core -match 'ClearEventLogs\s*=\s*\[bool\]\$ClearEventLogs')
    }

    # -----------------------------------------------------------------------
    TestGroup 'Capability blocks'

    Check 'a step can require more than one capability' {
        $Global:WO.Silent = $true
        $Global:WO.Blocks = @{ 'Reboot' = 'a restart is pending' }
        $Global:WO.Results.Clear()
        $script:multiRan = $false
        Invoke-WOAction -Name 'two-capability step' -Key 'SelfTestMulti' -Category 'Test' -Requires 'HeavyCpu', 'Reboot' -Script {
            $script:multiRan = $true
        }
        $Global:WO.Blocks = @{}
        -not $script:multiRan
    }

    Check 'the block that stopped it is named in the reason' {
        @($Global:WO.Results | Where-Object { $_.Action -eq 'two-capability step' }).Detail -match 'Reboot'
    }

    Check 'the health scans declare the pending-restart dependency' {
        # Preflight has always set a 'Reboot' block on a pending restart, but
        # nothing declared -Requires 'Reboot', so it blocked precisely nothing
        # and DISM/SFC scanned a component store that was mid-transaction.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '40-Health.ps1') -Raw
        @([regex]::Matches($src, "Requires\s+'[^']+',\s*'Reboot'")).Count -ge 5
    }

    # -----------------------------------------------------------------------
    TestGroup 'Space accounting'

    Check 'deleted and net free space are reported separately' {
        $Global:WO.Freed = 500MB
        $Global:WO.TotalGain = -1.5GB
        $Global:WO.RestorePointCreated = $true
        $s = Get-WOSpaceAccounting
        ($s.Deleted -eq 500MB) -and ($s.NetChange -eq -1.5GB)
    }

    Check 'a negative net change is always explained' {
        $s = Get-WOSpaceAccounting
        @($s.Reasons).Count -gt 0
    }

    Check 'a restore point is offered as the explanation when there is one' {
        $Global:WO.ShadowBefore = $null
        $Global:WO.ShadowAfter = $null
        $Global:WO.RestorePointCreated = $true
        (@((Get-WOSpaceAccounting).Reasons) -join ' ') -match 'restore point'
    }

    Check 'measured shadow growth is preferred to the guess' {
        $Global:WO.ShadowBefore = 1GB
        $Global:WO.ShadowAfter = 3GB
        (@((Get-WOSpaceAccounting).Reasons) -join ' ') -match 'shadow copies'
    }

    Check 'blocked clean-up steps are named as a cause' {
        $Global:WO.Results.Clear()
        Add-WOResult -Name 'cleanmgr' -Category 'Cleanup' -Status 'Skipped' -Detail 'Preflight block (HeavyDisk): a scan is running'
        (@((Get-WOSpaceAccounting).Reasons) -join ' ') -match 'blocked by preflight'
    }

    $Global:WO.Freed = [double]0
    $Global:WO.TotalGain = [double]0
    $Global:WO.ShadowBefore = $null
    $Global:WO.ShadowAfter = $null
    $Global:WO.RestorePointCreated = $false
    $Global:WO.Results.Clear()

    # -----------------------------------------------------------------------
    TestGroup 'Edition-dependent advice'

    Check 'the edition is read from EditionID' {
        $ed = Get-WOWindowsEdition
        ($ed -is [string])
    }
    Check 'Enterprise and Education honour telemetry level 0' {
        # The note printed after setting telemetry to 0 used to claim
        # unconditionally that only Enterprise and Education honour it - printed
        # verbatim on Enterprise LTSC, where it is simply wrong.
        $script:WOEdition = 'IoTEnterpriseS'
        $a = Test-WOEditionHonoursSecurityTelemetry
        $script:WOEdition = 'Core'
        $b = Test-WOEditionHonoursSecurityTelemetry
        $script:WOEdition = $null
        $a -and (-not $b)
    }

    Check 'a path the OEM code page can hold is accepted' {
        Test-WOOemPathSafe -Path 'C:\Users\Plain'
    }

    # -----------------------------------------------------------------------
    TestGroup 'Simulation mode writes nothing'

    $Global:WO.DryRun = $true
    $Global:WO.MutationCount = 0
    $Global:WO.SimulatedChanges.Clear()
    $Global:WO.Journal.Clear()

    Check 'Assert-WOCanMutate returns false' { -not (Assert-WOCanMutate 'destructive thing') }
    Check 'the intent is recorded'           { $Global:WO.SimulatedChanges.Count -eq 1 }
    Check 'no mutation is counted'           { $Global:WO.MutationCount -eq 0 }

    Check 'Set-WORegistryValue creates nothing' {
        if (Test-Path $testKey) { Remove-Item $testKey -Recurse -Force -ErrorAction SilentlyContinue }
        Set-WORegistryValue -Path $testKey -Name 'ShouldNotExist' -Value 1 -Description 'sim test'
        -not (Test-Path $testKey)
    }

    Check 'Remove-WOPathContent deletes nothing' {
        $dir = Join-Path $tempRoot 'simtest'
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'keep.txt') -Value 'data' -Force
        $null = Remove-WOPathContent -Path $dir -Label 'sim test'
        Test-Path -LiteralPath (Join-Path $dir 'keep.txt')
    }

    Check 'no journal entry is written' {
        Add-WOJournalEntry -Kind 'registry' -Target 'HKLM:\X' -Name 'Y' -NewValue 1
        $Global:WO.Journal.Count -eq 0
    }

    $Global:WO.DryRun = $false

    # -----------------------------------------------------------------------
    TestGroup 'Change journal'

    Initialize-WOJournal

    Check 'a new value is marked undo=delete' {
        if (Test-Path $testKey) { Remove-Item $testKey -Recurse -Force -ErrorAction SilentlyContinue }
        $Global:WO.Journal.Clear()
        Set-WORegistryValue -Path $testKey -Name 'BrandNew' -Value 7 -Description 'test'
        $e = $Global:WO.Journal | Where-Object { $_.name -eq 'BrandNew' } | Select-Object -First 1
        ($null -ne $e) -and ($e.undo -eq 'delete') -and ($e.existed -eq $false)
    }

    Check 'an existing value is marked undo=restore with its old value' {
        $null = New-Item -Path $testKey -Force
        New-ItemProperty -LiteralPath $testKey -Name 'Existing' -Value 1 -PropertyType DWord -Force | Out-Null
        $Global:WO.Journal.Clear()
        Set-WORegistryValue -Path $testKey -Name 'Existing' -Value 99 -Description 'test'
        $e = $Global:WO.Journal | Where-Object { $_.name -eq 'Existing' } | Select-Object -First 1
        ($null -ne $e) -and ($e.undo -eq 'restore') -and ($e.existed -eq $true) -and ($e.oldValue -eq 1)
    }

    Check 'an already-correct value records nothing' {
        $null = New-Item -Path $testKey -Force
        New-ItemProperty -LiteralPath $testKey -Name 'Same' -Value 5 -PropertyType DWord -Force | Out-Null
        $Global:WO.Journal.Clear()
        Set-WORegistryValue -Path $testKey -Name 'Same' -Value 5 -Description 'test'
        $Global:WO.Journal.Count -eq 0
    }

    Check 'write then undo removes a created value' {
        if (Test-Path $testKey) { Remove-Item $testKey -Recurse -Force -ErrorAction SilentlyContinue }
        $Global:WO.Journal.Clear()
        Set-WORegistryValue -Path $testKey -Name 'RoundTrip' -Value 42 -Description 'test'
        $wrote = (Get-ItemProperty -LiteralPath $testKey -Name 'RoundTrip' -ErrorAction SilentlyContinue).RoundTrip
        $entries = @($Global:WO.Journal | Where-Object { $_.name -eq 'RoundTrip' })
        $null = Undo-WOJournalEntries -Entries $entries -Reason 'self test'
        $after = Get-ItemProperty -LiteralPath $testKey -Name 'RoundTrip' -ErrorAction SilentlyContinue
        ($wrote -eq 42) -and ($null -eq $after)
    }

    Check 'write then undo restores a previous value' {
        $null = New-Item -Path $testKey -Force
        New-ItemProperty -LiteralPath $testKey -Name 'Restore' -Value 3 -PropertyType DWord -Force | Out-Null
        $Global:WO.Journal.Clear()
        Set-WORegistryValue -Path $testKey -Name 'Restore' -Value 88 -Description 'test'
        $entries = @($Global:WO.Journal | Where-Object { $_.name -eq 'Restore' })
        $null = Undo-WOJournalEntries -Entries $entries -Reason 'self test'
        (Get-ItemProperty -LiteralPath $testKey -Name 'Restore').Restore -eq 3
    }

    Check 'the journal is persisted to disk' {
        $Global:WO.Journal.Clear()
        Add-WOJournalEntry -Kind 'service' -Target 'TestSvc' -Name 'StartMode' -OldValue 'Auto' -NewValue 'Manual'
        Save-WOJournal
        $file = Join-Path $Global:WO.BackupDir 'change-journal.json'
        if (-not (Test-Path -LiteralPath $file)) { return $false }
        $doc = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        (@($doc.entries).Count -eq 1) -and ($doc.entries[0].target -eq 'TestSvc')
    }

    # -----------------------------------------------------------------------
    TestGroup 'Configuration'

    Check 'the default configuration is complete' {
        $cfg = New-WODefaultConfig
        ($cfg.mode -eq 'Balanced') -and $cfg.Contains('dns') -and $cfg.Contains('retention') -and
        $cfg.Contains('notify') -and $cfg.Contains('security') -and ($cfg.retention.logs -gt 0)
    }
    Check 'no SMTP password is ever stored' {
        (New-WODefaultConfig | ConvertTo-Json -Depth 8) -notmatch '"password"'
    }
    Check 'configuration survives a save and reload' {
        $cfg = New-WODefaultConfig
        $cfg.mode = 'Aggressive'
        $cfg.dns.preset = 'Quad9'
        Save-WOConfig -Config $cfg
        $loaded = Get-WOConfig
        ($loaded.mode -eq 'Aggressive') -and ($loaded.dns.preset -eq 'Quad9')
    }

    # -----------------------------------------------------------------------
    TestGroup 'Policy profiles'

    $profileJson = @'
{
  "extends": "Balanced",
  "steps": { "TestStepOff": "off", "TestStepAsk": "askuser", "Wild*": "off" },
  "services": { "keep": ["SysMain"] },
  "apps": { "keep": ["Microsoft.WindowsMaps"] }
}
'@
    Set-Content -LiteralPath (Join-Path $tempRoot 'Profiles\testprofile.json') -Value $profileJson -Encoding UTF8
    $null = Import-WOPolicyProfile -Name 'testprofile'

    Check 'an exact step override is read'   { (Get-WOStepPolicy -Key 'TestStepOff') -eq 'off' }
    Check 'askuser is read'                  { (Get-WOStepPolicy -Key 'TestStepAsk') -eq 'askuser' }
    Check 'wildcards match'                  { (Get-WOStepPolicy -Key 'WildThing') -eq 'off' }
    Check 'matching is case-insensitive'     { (Get-WOStepPolicy -Key 'teststepoff') -eq 'off' }
    Check 'an unlisted step returns nothing' { (Get-WOStepPolicy -Key 'SomethingElse') -eq '' }
    Check 'named lists are read'             { (Get-WOPolicyList -Section 'services' -Name 'keep') -contains 'SysMain' }
    Check 'a missing section returns empty'  { @(Get-WOPolicyList -Section 'nothing' -Name 'here').Count -eq 0 }

    # -----------------------------------------------------------------------
    TestGroup 'Preflight capability blocks'

    $Global:WO.Blocks = @{}
    Check 'no block reported when none is set' { -not (Test-WOBlocked -Capability 'HeavyDisk') }
    Check 'a block reports its reason' {
        Set-WOBlock -Capability 'HeavyDisk' -Reason 'failing drive'
        (Test-WOBlocked -Capability 'HeavyDisk') -eq 'failing drive'
    }
    Check 'the first reason is kept' {
        Set-WOBlock -Capability 'HeavyCpu' -Reason 'first'
        Set-WOBlock -Capability 'HeavyCpu' -Reason 'second'
        (Test-WOBlocked -Capability 'HeavyCpu') -eq 'first'
    }

    # -----------------------------------------------------------------------
    TestGroup 'DNS helpers'

    Check 'IPv4 and IPv6 are separated' {
        $r = ConvertTo-WODnsAddressList -Text '1.1.1.1, 2606:4700:4700::1111 8.8.8.8'
        ($r.V4.Count -eq 2) -and ($r.V6.Count -eq 1) -and ($r.V4 -contains '1.1.1.1')
    }
    Check 'invalid text yields no addresses' {
        $r = ConvertTo-WODnsAddressList -Text 'not-an-ip, 999.999.999.999'
        ($r.V4.Count -eq 0) -and ($r.V6.Count -eq 0)
    }
    Check 'every DNS provider is fully defined' {
        $bad = 0
        foreach ($key in $Script:WODnsPresets.Keys) {
            $p = $Script:WODnsPresets[$key]
            if (-not $p.Name -or -not $p.Block -or @($p.V4).Count -eq 0 -or $p.Doh -notmatch '^https://') { $bad++ }
        }
        $bad -eq 0
    }

    # -----------------------------------------------------------------------
    TestGroup 'Results, findings and tips'

    $Global:WO.Results.Clear(); $Global:WO.Findings.Clear(); $Global:WO.Tips.Clear()

    Check 'a result is recorded' {
        Add-WOResult -Name 'Test' -Category 'Testing' -Status 'Done' -Freed 1024
        ($Global:WO.Results.Count -eq 1) -and ($Global:WO.Results[0].Freed -eq 1024)
    }
    Check 'a finding is recorded' {
        Add-WOFinding -Title 'Something' -Severity 'High' -Category 'Testing' -Detail 'd' -Remedy 'r'
        ($Global:WO.Findings.Count -eq 1) -and ($Global:WO.Findings[0].Severity -eq 'High')
    }
    Check 'duplicate tips are ignored' {
        Add-WOTip 'the same tip'; Add-WOTip 'the same tip'
        $Global:WO.Tips.Count -eq 1
    }

    # -----------------------------------------------------------------------
    TestGroup 'Retention'

    Check 'only the configured number of logs is kept' {
        $logDir = Join-Path $tempRoot 'Logs'
        1..10 | ForEach-Object {
            $f = Join-Path $logDir "old-$_.log"
            Set-Content -LiteralPath $f -Value 'x' -Force
            (Get-Item $f).LastWriteTime = (Get-Date).AddDays(-$_)
        }
        $cfg = New-WODefaultConfig
        $cfg.retention.logs = 3
        $cfg.retention.compress = $false
        Invoke-WORetention -Config $cfg
        @(Get-ChildItem -LiteralPath $logDir -Filter 'old-*.log').Count -le 3
    }

    Check 'the current run log is never deleted' {
        Set-Content -LiteralPath $Global:WO.LogFile -Value 'current run' -Force
        $cfg = New-WODefaultConfig
        $cfg.retention.logs = 0
        $cfg.retention.compress = $false
        Invoke-WORetention -Config $cfg
        Test-Path -LiteralPath $Global:WO.LogFile
    }

    # -----------------------------------------------------------------------
    TestGroup 'Parallel execution'

    Check 'one result per input item' {
        $r = Invoke-WOParallel -InputObject @(1, 2, 3, 4) -ScriptBlock { param($x) $x * 2 } -ThrottleLimit 4
        (@($r).Count -eq 4) -and ((($r | Measure-Object -Sum).Sum) -eq 20)
    }
    Check 'an empty input yields an empty result' {
        @(Invoke-WOParallel -InputObject @() -ScriptBlock { param($x) $x }).Count -eq 0
    }

    # -----------------------------------------------------------------------
    TestGroup 'Invoke-WONative'

    Check 'stdout is captured' {
        $r = Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'echo', 'hello')
        ($r.Output -match 'hello') -and $r.Success
    }
    Check 'a non-zero exit code is reported' {
        $r = Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'exit', '3')
        ($r.ExitCode -eq 3) -and (-not $r.Success)
    }
    Check 'a listed exit code counts as success' {
        (Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'exit', '3') -SuccessCodes @(0, 3)).Success
    }
    Check 'large output does not deadlock' {
        $r = Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'for', '/L', '%i', 'in', '(1,1,500)', 'do', '@echo', 'line-%i')
        @($r.Output -split "`r?`n").Count -gt 400
    }
    Check 'a timeout terminates the process' {
        $threw = $false
        # ping rather than timeout.exe: timeout.exe refuses to run at all when
        # stdin is redirected, so it would exit instantly and prove nothing.
        try { Invoke-WONative -FilePath 'ping.exe' -Arguments @('-n', '30', '127.0.0.1') -TimeoutSeconds 2 | Out-Null }
        catch { $threw = $true }
        $threw
    }

    # -----------------------------------------------------------------------
    TestGroup 'Shared state is declared in one place'

    Check 'the tool version was resolved from the entry script' {
        # Without this the harness runs with an empty version string and every
        # artefact it produces - journal, report, diagnostic file - is stamped
        # with nothing at all, which is how the old hard-coded copy went two
        # releases out of date unnoticed.
        $toolVersion -match '^\d+\.\d+\.\d+$'
    }

    Check 'every $Global:WO key a module writes is declared by the entry script' {
        # A PowerShell hashtable grows a key the moment something assigns to it,
        # so a module can invent shared state that nothing else knows exists -
        # and $Global:WO is what the HTML report, the JSON report, the
        # diagnostic file and the status dashboard all read. Fourteen keys had
        # arrived that way. The initialiser in Core\DSOpt.ps1 is the
        # declaration; this keeps it honest.
        $coreText = Get-Content -LiteralPath (Join-Path $root 'Core\DSOpt.ps1') -Raw

        $declared = @()
        if ($coreText -match '(?s)\$Global:WO\s*=\s*@\{(.+?)\r?\n\}') {
            $declared = @([regex]::Matches($Matches[1], '(?m)^\s+([A-Za-z0-9_]+)\s*=') |
                          ForEach-Object { $_.Groups[1].Value })
        }

        $ok = $false
        if ($declared.Count -eq 0) {
            Write-Host '      the state table initialiser could not be located' -ForegroundColor DarkRed
        } else {
            $sources = @(Get-ChildItem -Path (Join-Path $moduleDir '*.ps1')) +
                       @(Get-Item (Join-Path $root 'Core\DSOpt.ps1'))
            $written = @()
            foreach ($src in $sources) {
                $text = Get-Content -LiteralPath $src.FullName -Raw
                $written += @([regex]::Matches($text, '\$Global:WO\.([A-Za-z0-9_]+)\s*(?:\+=|=(?!=))') |
                              ForEach-Object { $_.Groups[1].Value })
            }
            $undeclared = @($written | Sort-Object -Unique | Where-Object { $declared -notcontains $_ })
            if ($undeclared.Count) {
                Write-Host "      undeclared: $($undeclared -join ', ')" -ForegroundColor DarkRed
            }
            $ok = ($undeclared.Count -eq 0)
        }
        $ok
    }

    # -----------------------------------------------------------------------
    TestGroup 'Module registry integrity'

    Check 'every registered module function exists' {
        $expected = @('Invoke-WOPreflight', 'Invoke-WOSafety', 'Invoke-WOInventory', 'Invoke-WOCleanup',
                      'Invoke-WOSpace', 'Invoke-WODisk', 'Invoke-WODrivers', 'Invoke-WOHealth',
                      'Invoke-WOStability', 'Invoke-WOSecurity', 'Invoke-WOPrivacy', 'Invoke-WOServices',
                      'Invoke-WONetwork', 'Invoke-WODns', 'Invoke-WOPerformance', 'Invoke-WOBootPerf',
                      'Invoke-WOApps', 'Invoke-WOFeatures', 'Invoke-WOPostflight')
        $missing = @($expected | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) })
        if ($missing.Count) { Write-Host "      missing: $($missing -join ', ')" -ForegroundColor DarkRed }
        $missing.Count -eq 0
    }

    Check 'the report and notification entry points exist' {
        $expected = @('New-WOHtmlReport', 'New-WOJsonReport', 'Write-WOSummary', 'Invoke-WONotify', 'Show-WOStatus')
        @($expected | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) }).Count -eq 0
    }

    Check 'the rollback entry points exist' {
        $expected = @('Invoke-WORollback', 'Invoke-WOJournalRollback', 'Undo-WOJournalEntries', 'Restore-WODnsSettings')
        @($expected | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) }).Count -eq 0
    }

    # -----------------------------------------------------------------------
    TestGroup 'HTML report generation'

    Check 'a report is produced and is well-formed enough to open' {
        $Global:WO.SystemInfo = Get-WOSystemInfo
        $Global:WO.VolumesBefore = Get-WOVolumeSnapshot
        $Global:WO.VolumesAfter = $Global:WO.VolumesBefore
        $file = New-WOHtmlReport
        if (-not (Test-Path -LiteralPath $file)) { return $false }
        $html = Get-Content -LiteralPath $file -Raw -Encoding UTF8
        ($html -match '<!DOCTYPE html>') -and ($html -match '</html>') -and ($html.Length -gt 2000)
    }

    Check 'the JSON report parses as JSON' {
        $file = New-WOJsonReport
        if (-not (Test-Path -LiteralPath $file)) { return $false }
        $doc = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        ($doc.schema -eq 'dsopt/report/1') -and ($doc.tool.name -eq 'DSOpt') -and ($doc.tool.version -eq $Global:WO.Version)
    }

    Check 'the console summary runs end to end' {
        # Write-WOSummary was only ever checked for existence, so a change to
        # the space accounting or the skipped-step breakdown could break the
        # last thing a run prints and no test would notice.
        $Global:WO.Quiet = $false
        $Global:WO.Results.Clear()
        Add-WOResult -Name 'a step that ran'     -Category 'Test' -Status 'Done' -Freed 1MB
        Add-WOResult -Name 'a step that did not' -Category 'Cleanup' -Status 'Skipped' -Detail 'Preflight block (HeavyDisk): a scan is running'
        $Global:WO.Freed = 1MB
        Write-WOSummary
        $Global:WO.Quiet = $true
        # VolumesAfter is populated as a side effect; that is what the JSON
        # report and the diagnostic file both read afterwards.
        $null -ne $Global:WO.VolumesAfter
    }

    Check 'the summary names the steps it skipped' {
        $Global:WO.Quiet = $false
        $out = (Write-WOSummary 6>&1 | Out-String)
        $Global:WO.Quiet = $true
        ($out -match 'Skipped steps') -and ($out -match 'a step that did not')
    }

    Check 'the summary separates deleted bytes from the net change' {
        $Global:WO.Quiet = $false
        $out = (Write-WOSummary 6>&1 | Out-String)
        $Global:WO.Quiet = $true
        ($out -match 'Deleted by clean-up') -and ($out -match 'Net free space change')
    }

    Check 'the diagnostic file is written and carries the new sections' {
        $Global:WO.Config = Get-WOConfig
        $Global:WO.SecurityScore = 83
        Add-WOFinding -Title 'a serious thing' -Severity 'Critical' -Category 'Test' -Detail 'd' -Remedy 'r'
        Add-WOFinding -Title 'a minor thing'   -Severity 'Low'      -Category 'Test' -Detail 'd' -Remedy 'r'
        $path = Write-WODiagnosticEntry -Force
        if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $false }
        $text = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        ($text -match '\[ SKIPPED STEPS \]') -and
        ($text -match 'deleted by clean-up') -and
        ($text -match 'net free space') -and
        # 'x of y' is no longer stated without accounting for the difference
        ($text -match 'further finding\(s\) below Medium') -and
        ($text -match 'a minor thing')
    }

    $Global:WO.Findings.Clear()
    $Global:WO.Results.Clear()
    $Global:WO.Freed = [double]0

    Check 'the sparkline generator produces valid SVG' {
        $svg = New-WOSparkline -Values @(1, 5, 3, 8, 2) -Labels @('a', 'b', 'c', 'd', 'e')
        ($svg -match '<svg') -and ($svg -match '</svg>') -and ($svg -match 'polyline')
    }

    # -----------------------------------------------------------------------
    TestGroup 'Rollback safety'

    Check 'a registry path is recognised as one'    { Test-WORegistryPath -Path 'HKLM:\SOFTWARE\X' }
    Check 'the Registry:: form is recognised'       { Test-WORegistryPath -Path 'Registry::HKEY_USERS\S-1-5-21-1\X' }
    Check 'a bare label is not a registry path'     { -not (Test-WORegistryPath -Path 'Defender') }
    Check 'a file path is not a registry path'      { -not (Test-WORegistryPath -Path 'C:\Windows\notepad.exe') }

    Check 'an unreversible change never reaches the file system' {
        # Regression: entries recorded with undo='custom' name a THING, not a
        # registry key ('Defender', 'hibernate', an adapter name). Feeding one
        # to the registry restore path sent New-Item to the file system
        # provider, which created a stray file in the working directory.
        $Global:WO.Journal.Clear()
        Initialize-WOJournal
        Add-WOJournalEntry -Kind 'registry' -Target 'Defender' -Name 'PUAProtection' `
                           -OldValue '0' -NewValue '1' -Undo 'custom' `
                           -Note 'undo with: Set-MpPreference -PUAProtection Disabled'
        Save-WOJournal

        $journalFile = Join-Path $Global:WO.BackupDir 'change-journal.json'
        Push-Location -LiteralPath $tempRoot
        try { Invoke-WOJournalRollback -JournalFile $journalFile } finally { Pop-Location }

        -not (Test-Path -LiteralPath (Join-Path $tempRoot 'Defender'))
    }

    Check 'an unreversible change is not silently dropped either' {
        $entries = @([pscustomobject]@{ seq = 1; kind = 'registry'; target = 'Defender'; name = 'X'
                                        oldValue = '0'; valueType = 'String'; undo = 'custom' })
        (Undo-WOJournalEntries -Entries $entries -Reason 'self test') -eq 0
    }

    Check 'a DWord survives the JSON round trip'  { (ConvertTo-WORegistryValue -Value ([int64]42) -Type 'DWord') -eq 42 }
    Check 'an unsigned DWord wraps rather than overflowing' {
        # 0xFFFFFFFF is written as -1 but comes back out of JSON as 4294967295,
        # which New-ItemProperty -PropertyType DWord cannot accept.
        (ConvertTo-WORegistryValue -Value ([int64]4294967295) -Type 'DWord') -eq -1
    }
    Check 'binary data comes back as bytes' {
        $v = ConvertTo-WORegistryValue -Value @(144, 18, 3, 128) -Type 'Binary'
        ($v -is [byte[]]) -and ($v.Length -eq 4) -and ($v[0] -eq 144)
    }
    Check 'a multi-string comes back as strings' {
        $v = ConvertTo-WORegistryValue -Value @('a', 'b') -Type 'MultiString'
        ($v -is [string[]]) -and ($v.Count -eq 2)
    }

    # -----------------------------------------------------------------------
    TestGroup 'Simulation cannot reach the system'

    # Invoke-WOAction deliberately runs a step's body in simulation so that the
    # writes it WOULD make can be listed. That only holds if every step really
    # does gate its own mutations - these three did not, and "simulation"
    # stopped services and created a restore point.
    foreach ($fn in @('Clear-WOWindowsUpdateCache', 'Clear-WOShellCaches', 'New-WOVerifiedRestorePoint',
                      'New-WOPowerReports', 'New-WOSleepStudyReport')) {
        $fnName = $fn
        Check "$fnName gates its own mutations" {
            $cmd = Get-Command $fnName -ErrorAction SilentlyContinue
            if (-not $cmd) { return $false }
            [string]$cmd.Definition -match 'Assert-WOCanMutate'
        }
    }

    Check 'every destructive DISM call is gated' {
        # These rewrite or discard the component store; /ResetBase in particular
        # cannot be undone at all. None of them may ever run because a simulated
        # step was allowed to execute its body.
        $lines = @(Get-Content -LiteralPath (Join-Path $moduleDir '40-Health.ps1'))
        $bad = @()
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -notmatch "dism\.exe'") { continue }
            if ($lines[$i] -notmatch '/RestoreHealth|/StartComponentCleanup|/Set-ReservedStorageState' -and
                $lines[$i] -notmatch '\$dismArgs') { continue }
            $from = [Math]::Max(0, $i - 12)
            $window = ($lines[$from..$i] -join "`n")
            if ($window -notmatch 'Assert-WOCanMutate') { $bad += "line $($i + 1): $($lines[$i].Trim())" }
        }
        if ($bad.Count) { $bad | ForEach-Object { Write-Host "      $_" -ForegroundColor DarkRed } }
        $bad.Count -eq 0
    }

    # -----------------------------------------------------------------------
    TestGroup 'User hive reads match user hive writes'

    # Regression: the checks that REPORT on per-user settings read only HKCU,
    # while Set-WOUserRegistryValue writes to every loaded hive. Elevated, HKCU
    # is the administrator's hive - so the reported answer was about the wrong
    # person.
    Check 'the hive list starts with HKCU'  { (Get-WOUserHiveRoots)[0] -eq 'HKCU:' }
    Check 'the current user is not listed twice' {
        $roots = @(Get-WOUserHiveRoots)
        $sid = ''
        try { $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value } catch { }
        (@($roots | Where-Object { $_ -like "*$sid" }).Count -eq 0) -or ($sid -eq '')
    }
    Check 'a value is read back from every hive' {
        if (Test-Path $testKey) { Remove-Item $testKey -Recurse -Force -ErrorAction SilentlyContinue }
        $null = New-Item -Path $testKey -Force
        New-ItemProperty -LiteralPath $testKey -Name 'HiveProbe' -Value 1 -PropertyType DWord -Force | Out-Null
        $rows = @(Get-WOUserRegistryValue -SubPath 'SOFTWARE\DSOptSelfTest' -Name 'HiveProbe')
        # One row per loaded hive, HKCU's carrying the value we just wrote.
        ($rows.Count -ge 1) -and (($rows | Where-Object { $_.Hive -eq 'HKCU:' }).Value -eq 1)
    }
    Check 'a value missing from a hive comes back as null, not dropped' {
        $rows = @(Get-WOUserRegistryValue -SubPath 'SOFTWARE\DSOptSelfTest' -Name 'NeverSet')
        ($rows.Count -ge 1) -and ($null -eq ($rows | Where-Object { $_.Hive -eq 'HKCU:' }).Value)
    }

    # -----------------------------------------------------------------------
    TestGroup 'Component store repair only runs when something is broken'

    Check 'a clean scan skips RestoreHealth on every profile' {
        # The old condition was "-not $corrupt -and rank -lt 2", which is never
        # true on Balanced, so an hour-long repair ran on every default pass.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '40-Health.ps1') -Raw
        ($src -match '\$Script:WOStoreCorrupt -eq \$false') -and
        ($src -notmatch '-not \$Script:WOStoreCorrupt -and \(Get-WOProfileRank')
    }
    Check 'the verdict does not depend on the Windows display language' {
        # dism.exe writes its verdict in the installed display language, so the
        # English phrase must not be the only way to reach a decision.
        (Get-Command Get-WOImageHealthState -ErrorAction SilentlyContinue) -and
        ((Get-Content -LiteralPath (Join-Path $moduleDir '40-Health.ps1') -Raw) -match 'Repair-WindowsImage')
    }

    # -----------------------------------------------------------------------
    TestGroup 'Defender exclusion breadth test'

    Check 'an env-var path is not called dangerously broad' {
        # '%ProgramFiles%\App' is narrow; a bare '^%' match flagged all of them.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '45-Security.ps1') -Raw
        ($src -match 'ExpandEnvironmentVariables') -and ($src -notmatch "\|\^%'")
    }

    # -----------------------------------------------------------------------
    TestGroup 'System drive scan'

    Check 'a tree is totalled and its large files picked out' {
        $tree = Join-Path $tempRoot 'scan'
        $null = New-Item -ItemType Directory -Path (Join-Path $tree 'sub') -Force
        foreach ($spec in @(@{ P = 'small.bin'; L = 1000 }, @{ P = 'sub\big.bin'; L = 50000 })) {
            $fs = [IO.File]::Create((Join-Path $tree $spec.P))
            $fs.SetLength($spec.L); $fs.Close()
        }
        $large = New-Object System.Collections.ArrayList
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $total = Measure-WOScanBranch -Path $tree -LargeFiles $large -LargeFileBytes 10000 `
                                      -Stopwatch $sw -Limit ([TimeSpan]::FromSeconds(30))
        ($total -eq 51000) -and (@($large).Count -eq 1) -and ($large[0].Path -like '*big.bin')
    }

    Check 'the scan stops at its deadline instead of running forever' {
        $tree = Join-Path $tempRoot 'scan'
        $large = New-Object System.Collections.ArrayList
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Start-Sleep -Milliseconds 30
        $null = Measure-WOScanBranch -Path $tree -LargeFiles $large -LargeFileBytes 1 `
                                     -Stopwatch $sw -Limit ([TimeSpan]::FromMilliseconds(1))
        @($large).Count -eq 0
    }

    Check 'hard-linked stores are walked around, not into' {
        $p = Join-Path $tempRoot 'WinSxS'
        $null = New-Item -ItemType Directory -Path $p -Force
        Test-WOScanSkip -Directory (New-Object IO.DirectoryInfo $p)
    }
    Check 'an ordinary folder is walked into' {
        $p = Join-Path $tempRoot 'ordinary'
        $null = New-Item -ItemType Directory -Path $p -Force
        -not (Test-WOScanSkip -Directory (New-Object IO.DirectoryInfo $p))
    }
    Check 'an ordinary file is not mistaken for a cloud placeholder' {
        $f = Join-Path $tempRoot 'plain.txt'
        Set-Content -LiteralPath $f -Value 'x' -Force
        -not (Test-WOPlaceholderFile -File (New-Object IO.FileInfo $f))
    }
    Check 'an online-only file is excluded from disk usage' {
        # OneDrive placeholders report their full length while occupying
        # nothing, which had the tool telling people to free up space they had
        # already freed.
        $f = Join-Path $tempRoot 'placeholder.bin'
        $fs = [IO.File]::Create($f); $fs.SetLength(4096); $fs.Close()
        $fi = New-Object IO.FileInfo $f
        $fi.Attributes = $fi.Attributes -bor [IO.FileAttributes]::Offline
        Test-WOPlaceholderFile -File (New-Object IO.FileInfo $f)
    }

    # -----------------------------------------------------------------------
    TestGroup 'Retention keeps what the report links to'

    Check 'standing power reports are not aged out with the run reports' {
        $rep = Join-Path $tempRoot 'Reports'
        Get-ChildItem -LiteralPath $rep -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

        $standing = @('power-efficiency.html', 'battery-report.html', 'sleep-study.html')
        foreach ($n in $standing) {
            $f = Join-Path $rep $n
            Set-Content -LiteralPath $f -Value 'x' -Force
            (Get-Item -LiteralPath $f).LastWriteTime = (Get-Date).AddDays(-400)
        }
        1..12 | ForEach-Object {
            $f = Join-Path $rep "report-$_.html"
            Set-Content -LiteralPath $f -Value 'x' -Force
            (Get-Item -LiteralPath $f).LastWriteTime = (Get-Date).AddDays(-$_)
        }

        $cfg = New-WODefaultConfig
        $cfg.retention.reports = 3
        Invoke-WORetention -Config $cfg

        $survived = @($standing | Where-Object { Test-Path -LiteralPath (Join-Path $rep $_) })
        $pruned = @(Get-ChildItem -LiteralPath $rep -Filter 'report-*.html' -ErrorAction SilentlyContinue).Count
        ($survived.Count -eq 3) -and ($pruned -le 3)
    }

    # -----------------------------------------------------------------------
    TestGroup 'Backup sets are pruned even when a run never finishes'

    # Regression: Invoke-WORetention runs at the very end of Core\DSOpt.ps1, so
    # two runs interrupted part-way through left two backup sets on disk with
    # retention.backups set to 1. The budget is now applied when the set is
    # created as well.
    function New-TestBackupSets {
        param([string[]]$Names)
        $bakRoot = Join-Path $tempRoot 'Backups'
        Get-ChildItem -LiteralPath $bakRoot -Directory -ErrorAction SilentlyContinue |
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($n in $Names) {
            $d = Join-Path $bakRoot $n
            $null = New-Item -ItemType Directory -Path $d -Force
            Set-Content -LiteralPath (Join-Path $d 'services.csv') -Value 'x' -Force
        }
        return $bakRoot
    }

    Check 'a budget of 1 leaves only the set being created' {
        $bakRoot = New-TestBackupSets @('20260101-010101', '20260202-020202', '20260303-030303')
        $saved = $Global:WO.BackupDir
        $Global:WO.Config = New-WODefaultConfig
        $Global:WO.Config.retention.backups = 1
        $Global:WO.BackupDir = Join-Path $bakRoot '20260404-040404'
        try {
            $created = Assert-WOBackupDir
            $left = @(Get-ChildItem -LiteralPath $bakRoot -Directory)
            $created -and ($left.Count -eq 1) -and ($left[0].Name -eq '20260404-040404')
        } finally { $Global:WO.BackupDir = $saved }
    }

    Check 'a budget of 2 keeps the newest older set as a margin' {
        $bakRoot = New-TestBackupSets @('20260101-010101', '20260202-020202', '20260303-030303')
        $saved = $Global:WO.BackupDir
        $Global:WO.Config.retention.backups = 2
        $Global:WO.BackupDir = Join-Path $bakRoot '20260404-040404'
        try {
            $null = Assert-WOBackupDir
            $left = @(Get-ChildItem -LiteralPath $bakRoot -Directory | Sort-Object Name)
            ($left.Count -eq 2) -and ($left[0].Name -eq '20260303-030303') -and ($left[1].Name -eq '20260404-040404')
        } finally { $Global:WO.BackupDir = $saved }
    }

    Check 'simulation creates no backup set and prunes nothing' {
        $bakRoot = New-TestBackupSets @('20260101-010101')
        $saved = $Global:WO.BackupDir
        $Global:WO.DryRun = $true
        $Global:WO.BackupDir = Join-Path $bakRoot '20270101-000000'
        try {
            $created = Assert-WOBackupDir
            (-not $created) -and
            (-not (Test-Path -LiteralPath $Global:WO.BackupDir)) -and
            (Test-Path -LiteralPath (Join-Path $bakRoot '20260101-010101'))
        } finally { $Global:WO.DryRun = $false; $Global:WO.BackupDir = $saved }
    }

    Check 'the set being created is never itself a candidate' {
        $bakRoot = New-TestBackupSets @('20260505-050505')
        $saved = $Global:WO.BackupDir
        $Global:WO.Config.retention.backups = 1
        $Global:WO.BackupDir = Join-Path $bakRoot '20260505-050505'   # already exists
        try {
            $null = Remove-WOStaleBackupSets
            Test-Path -LiteralPath $Global:WO.BackupDir
        } finally { $Global:WO.BackupDir = $saved }
    }

    # -----------------------------------------------------------------------
    TestGroup 'Platform identification'

    Check 'the LTSC editions are recognised by their trailing S' {
        (Test-WOLtscEdition -EditionId 'EnterpriseS') -and
        (Test-WOLtscEdition -EditionId 'IoTEnterpriseS') -and
        (Test-WOLtscEdition -EditionId 'EnterpriseSN')
    }
    Check 'the General Availability editions are not mistaken for LTSC' {
        (-not (Test-WOLtscEdition -EditionId 'Enterprise')) -and
        (-not (Test-WOLtscEdition -EditionId 'IoTEnterprise')) -and
        (-not (Test-WOLtscEdition -EditionId 'Professional'))
    }
    Check 'EnterpriseG is not LTSC' {
        # The Chinese government edition shares the prefix and none of the
        # servicing behaviour. Matching it would be a five-year error.
        -not (Test-WOLtscEdition -EditionId 'EnterpriseG')
    }

    Check 'evaluation media is still recognised as the edition it is' {
        # Evaluation media carries the suffix in EditionID itself. An
        # IoTEnterpriseSEval install was not recognised as LTSC at all: it fell
        # through to the General Availability branch and was told its support
        # ended in 2027 rather than 2034.
        (Test-WOLtscEdition -EditionId 'IoTEnterpriseSEval') -and
        ((Get-WOEditionTier -EditionId 'IoTEnterpriseSEval') -eq 'LTSC') -and
        ((Get-WOEditionTier -EditionId 'EnterpriseEval') -eq 'Enterprise') -and
        ((Get-WOEditionTier -EditionId 'ServerStandardEval') -eq 'Server')
    }
    Check 'the evaluation suffix is stripped for classification, not for reporting' {
        ((Get-WOEditionBase 'IoTEnterpriseSEval') -eq 'IoTEnterpriseS') -and
        ((Get-WOEditionBase 'Professional') -eq 'Professional') -and
        ((Get-WOEditionBase '') -eq '')
    }
    Check 'an evaluation edition still resolves to a readable name' {
        # It used to print the raw EditionID, because the name table is keyed
        # on base names and the lookup used the raw value.
        $Script:WOEditionNames.ContainsKey((Get-WOEditionBase 'IoTEnterpriseSEval'))
    }

    Check 'every edition family lands in the right tier' {
        ((Get-WOEditionTier -EditionId 'Core')            -eq 'Home') -and
        ((Get-WOEditionTier -EditionId 'CoreSingleLanguage') -eq 'Home') -and
        ((Get-WOEditionTier -EditionId 'Professional')    -eq 'Pro') -and
        ((Get-WOEditionTier -EditionId 'Enterprise')      -eq 'Enterprise') -and
        ((Get-WOEditionTier -EditionId 'Education')       -eq 'Enterprise') -and
        ((Get-WOEditionTier -EditionId 'IoTEnterpriseS')  -eq 'LTSC') -and
        ((Get-WOEditionTier -EditionId 'ServerStandard')  -eq 'Server')
    }
    Check 'an unreadable edition claims nothing' {
        (Get-WOEditionTier -EditionId '') -eq 'Unknown'
    }
    Check 'ProfessionalWorkstation is Pro, not Enterprise' {
        # It contains neither 'Enterprise' nor 'Education', but the ordering of
        # the tests is what keeps it out of the Enterprise branch.
        (Get-WOEditionTier -EditionId 'ProfessionalWorkstation') -eq 'Pro'
    }

    Check 'IoT LTSC gets ten years and plain LTSC five' {
        # Identical binaries, near-identical EditionID, five years apart.
        $iot = Get-WOSupportEndDate -Build 26100 -IsLtsc $true -IsIoT $true  -IsEnterpriseFamily $true
        $ent = Get-WOSupportEndDate -Build 26100 -IsLtsc $true -IsIoT $false -IsEnterpriseFamily $true
        ($iot -gt $ent) -and ($iot.Year -eq 2034) -and ($ent.Year -eq 2029)
    }
    Check 'an unlisted build returns unknown rather than a guess' {
        $null -eq (Get-WOSupportEndDate -Build 99999 -IsLtsc $false -IsIoT $false -IsEnterpriseFamily $false)
    }

    Check 'Get-WOPlatform reports a tier for this machine' {
        $p = Get-WOPlatform -Refresh
        $p.Tier -in @('Home', 'Pro', 'Enterprise', 'LTSC', 'Server', 'Unknown')
    }

    Check 'the platform module is actually wired into a run' {
        # It was dead code: every function in 01-Platform.ps1 existed, was
        # correct, and was called by nothing at all, so not one of its decisions
        # ever reached a module.
        $pre  = Get-Content -LiteralPath (Join-Path $moduleDir '08-Preflight.ps1') -Raw
        $core = Get-Content -LiteralPath (Join-Path $root 'Core\DSOpt.ps1') -Raw
        ($pre -match '(?m)^\s*Write-WOPlatformSummary\s*$') -and
        ($core -match '\$Global:WO\.Platform\s*=\s*Get-WOPlatform')
    }

    Check 'manifest.json covers every script file' {
        # 01-Platform.ps1 was missing from it, so the integrity check silently
        # ignored the one module nothing else verified either.
        $m = Get-Content -LiteralPath (Join-Path $root 'Config\manifest.json') -Raw | ConvertFrom-Json
        $onDisk = @(Get-ChildItem -Path (Join-Path $moduleDir '*.ps1') | ForEach-Object { "Modules\$($_.Name)" })
        $listed = @($m.files | ForEach-Object { $_.path })
        $missing = @($onDisk | Where-Object { $listed -notcontains $_ })
        if ($missing.Count) { $missing | ForEach-Object { Write-Host "      not in manifest: $_" -ForegroundColor DarkRed } }
        $missing.Count -eq 0
    }

    Check 'both JSON files live in Config\, not loose in the project root' {
        # They used to sit loose in the project root. Anything that puts one
        # of them back there leaves the tool reading two files that disagree -
        # Get-WOConfigPath and Get-WOManifestPath both still look in the root as
        # a migration fallback, so the wrong copy would win silently.
        (Test-Path -LiteralPath (Join-Path $root 'Config\manifest.json')) -and
        (-not (Test-Path -LiteralPath (Join-Path $root 'manifest.json'))) -and
        (-not (Test-Path -LiteralPath (Join-Path $root 'config.json')))
    }

    Check 'the config and manifest paths both resolve inside Config\' {
        ((Get-WOConfigPath)   -like '*\Config\config.json') -and
        ((Get-WOManifestPath -ForWriting) -like '*\Config\manifest.json')
    }

    Check 'every supported surface has an absence sentence' {
        # A skip line that says only "skipped" is the least useful thing this
        # tool can print, so every gate has to be able to explain itself.
        $cmd = Get-Command Test-WOPlatformSupports
        $set = @($cmd.Parameters['Feature'].Attributes |
                 Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } |
                 ForEach-Object { $_.ValidValues })
        $bad = @($set | Where-Object {
            $r = Get-WOSurfaceAbsenceReason -Feature $_
            (-not $r) -or ($r.Length -lt 10)
        })
        ($set.Count -ge 10) -and ($bad.Count -eq 0)
    }

    # -----------------------------------------------------------------------
    TestGroup 'Steps are gated on what the edition actually ships'

    # Pretend to be IoT Enterprise LTSC 2024, which ships none of the AI
    # surface. Both caches are script-scoped in the dot-sourced module, which is
    # this scope, so setting them is all the substitution needed.
    $savedPlat = $script:WOPlatform
    $savedAi   = $script:WOAiSurface
    $script:WOPlatform = [pscustomobject]@{
        Name = 'Windows 11 IoT Enterprise LTSC 2024'; EditionId = 'IoTEnterpriseS'
        Tier = 'LTSC'; Channel = 'LTSC'; Build = 26100; InstallationType = 'Client'
        IsLtsc = $true; IsServer = $false; IsWindows11 = $true
    }
    $script:WOAiSurface = [pscustomobject]@{
        RecallPresent = $false; CopilotPresent = $false; WidgetsPresent = $false
        HasStore = $false; HasWinget = $false; ClickToDoShipped = $false
        RecallStores = @(); RecallDataBytes = [double]0; RecallSnapshots = 0
        CopilotPackages = @()
    }

    Check 'LTSC is reported as not shipping Recall or Copilot' {
        (-not (Test-WOPlatformSupports -Feature 'Recall')) -and
        (-not (Test-WOPlatformSupports -Feature 'Copilot')) -and
        (-not (Test-WOPlatformSupports -Feature 'Spotlight'))
    }
    Check 'LTSC still counts as having BitLocker and Group Policy' {
        # It is an Enterprise image. Only Home lacks these.
        (Test-WOPlatformSupports -Feature 'BitLocker') -and
        (Test-WOPlatformSupports -Feature 'GroupPolicy')
    }

    Check 'a step aimed at an absent surface does not run' {
        $Global:WO.Silent = $true
        $Global:WO.DryRun = $false
        $Global:WO.Results.Clear()
        $script:surfaceRan = $false
        Invoke-WOAction -Name 'copilot test step' -Key 'SelfTestSurface' -Category 'Test' -Surface 'Copilot' -Script {
            $script:surfaceRan = $true
        }
        -not $script:surfaceRan
    }
    Check 'the skip names the edition rather than saying only "skipped"' {
        $d = @($Global:WO.Results | Where-Object { $_.Action -eq 'copilot test step' }).Detail
        ($d -match 'not applicable') -and ($d -match 'LTSC')
    }
    Check 'a policy profile can still force a surface-gated step on' {
        # The operator may know the surface was installed by hand afterwards.
        $Global:WO.Results.Clear()
        $script:forcedSurfaceRan = $false
        $Script:WOPolicy = [pscustomobject]@{ steps = [pscustomobject]@{ SelfTestSurfaceForce = 'on' } }
        Invoke-WOAction -Name 'forced surface step' -Key 'SelfTestSurfaceForce' -Category 'Test' -Surface 'Copilot' -Script {
            $script:forcedSurfaceRan = $true
        }
        $Script:WOPolicy = $null
        $script:forcedSurfaceRan
    }
    Check 'an unrecognised surface name fails open' {
        # A typo in a -Surface argument must never silently disable a step.
        $Global:WO.Results.Clear()
        $script:openRan = $false
        Invoke-WOAction -Name 'unknown surface step' -Key 'SelfTestSurfaceOpen' -Category 'Test' -Surface 'Nonsense' -Script {
            $script:openRan = $true
        }
        $script:openRan
    }

    Check 'a present surface does not block the step' {
        $script:WOAiSurface = [pscustomobject]@{ RecallPresent = $true; CopilotPresent = $true }
        $Global:WO.Results.Clear()
        $script:presentRan = $false
        Invoke-WOAction -Name 'present surface step' -Key 'SelfTestSurfacePresent' -Category 'Test' -Surface 'Recall' -Script {
            $script:presentRan = $true
        }
        $script:presentRan
    }

    $script:WOPlatform  = $savedPlat
    $script:WOAiSurface = $savedAi
    $Global:WO.Results.Clear()

    # -----------------------------------------------------------------------
    TestGroup 'Recall: disabled first, then its stored snapshots deleted'

    $privSrc = Get-Content -LiteralPath (Join-Path $moduleDir '50-Privacy.ps1') -Raw

    Check 'both a disable step and a data-deletion step exist' {
        ($privSrc -match "-Key 'PrivRecall'") -and ($privSrc -match "-Key 'PrivRecallData'")
    }
    Check 'the snapshots are deleted only after Recall is switched off' {
        # The other order races a service that is still writing new ones.
        $privSrc.IndexOf("-Key 'PrivRecall'") -lt $privSrc.IndexOf("-Key 'PrivRecallData'")
    }
    Check 'deleting the snapshots always asks first' {
        # It is permanent, it is not covered by -Rollback and it is not covered
        # by the restore point. Nothing about it may happen unattended.
        $privSrc -match "-Key 'PrivRecallData'[\s\S]{0,400}?-AskUser"
    }
    Check 'the disable step is gated on Recall, the purge on there being data' {
        # Different questions: a machine can have Recall and no snapshots yet,
        # or snapshots left behind by a Windows it is no longer running.
        ($privSrc -match "-Key 'PrivRecall'[\s\S]{0,200}?-Surface 'Recall'") -and
        ($privSrc -match "-Key 'PrivRecallData'[\s\S]{0,200}?-Surface 'RecallData'")
    }
    Check 'the deletion is journalled as irreversible' {
        $privSrc -match "recall-store[\s\S]{0,200}?-Undo 'none'"
    }
    Check 'Recall cannot be switched back on from Settings afterwards' {
        $privSrc -match "AllowRecallEnablement"
    }
    Check 'Click to Do is switched off alongside Recall' {
        $privSrc -match 'DisableClickToDo'
    }

    Check 'no Recall store means no phantom entry' {
        # ",$found" stops a single path unrolling into a bare string, but on an
        # EMPTY list it does the opposite of what it looks like: ",@()" is an
        # array of length one holding the empty array. "No Recall store
        # anywhere" therefore came back as one store with no path, no size and
        # no owner - which made RecallPresent true on machines that have never
        # had Recall, and ran the whole Recall section on LTSC.
        $bad = @(Get-WORecallDataPath | Where-Object { -not ($_ -is [string]) -or -not $_ })
        $bad.Count -eq 0
    }
    Check 'every reported store has a real path and a size' {
        $bad = @(Get-WORecallDataDetail | Where-Object { -not $_.Path -or ($null -eq $_.Bytes) })
        $bad.Count -eq 0
    }
    Check 'an empty CoreAIPlatform folder is not treated as evidence of Recall' {
        # Windows leaves the folder behind empty on machines that never ran it.
        $savedAi2 = $script:WOAiSurface
        $script:WOAiSurface = $null
        $script:WOPlatform = [pscustomobject]@{
            Name = 'Windows 11 IoT Enterprise LTSC 2024'; EditionId = 'IoTEnterpriseS'
            Tier = 'LTSC'; Channel = 'LTSC'; Build = 26100; InstallationType = 'Client'
            IsLtsc = $true; IsServer = $false
        }
        $a = Get-WOAiSurface -Refresh
        $script:WOAiSurface = $savedAi2
        $script:WOPlatform = $null
        # No feature in an LTSC image, edition does not ship it, and any folder
        # that exists is empty -> not present, and no data to purge.
        (-not $a.RecallShipped) -and (-not $a.RecallHasData)
    }

    Check 'Copilot is disabled through the 24H2 shell keys as well as the policy' {
        # TurnOffWindowsCopilot alone stopped working when Copilot became an
        # ordinary app and the shell started reading Shell\Copilot instead.
        ($privSrc -match 'TurnOffWindowsCopilot') -and
        ($privSrc -match 'IsCopilotAvailable') -and
        ($privSrc -match 'ShowCopilotButton')
    }
    Check 'the Copilot app is on the debloat list' {
        # The list itself, not the source text: the comment above it names the
        # package it deliberately excludes, and a source-text match cannot tell
        # the two apart.
        $Script:WOBloatApps -contains 'Microsoft.Copilot'
    }
    Check 'the Copilot shell component is not on the debloat list' {
        # MicrosoftWindows.Client.CoPilot is part of the shell, not the app.
        # Removing it is not debloating, it is breaking the taskbar.
        $Script:WOBloatApps -notcontains 'MicrosoftWindows.Client.CoPilot'
    }
    Check 'every debloat pattern is matched against something protected-aware' {
        # Patterns are matched with -like "*$pattern*", so a pattern that is a
        # prefix of a protected package would remove the protected one too.
        $bad = @()
        foreach ($p in $Script:WOBloatApps) {
            foreach ($prot in $Script:WOProtectedApps) {
                if ($prot -like "*$p*") { $bad += "$p matches protected $prot" }
            }
        }
        if ($bad.Count) { $bad | ForEach-Object { Write-Host "      $_" -ForegroundColor DarkRed } }
        $bad.Count -eq 0
    }

    # -----------------------------------------------------------------------
    TestGroup 'Splitting a step does not break existing policy profiles'

    Check 'a profile written against the old key still governs the new ones' {
        $Script:WOPolicy = [pscustomobject]@{ steps = [pscustomobject]@{ PrivAiFeatures = 'off' } }
        $a = Get-WOStepPolicy -Key 'PrivRecall'
        $b = Get-WOStepPolicy -Key 'PrivCopilot'
        $c = Get-WOStepPolicy -Key 'PrivWidgets'
        $Script:WOPolicy = $null
        ($a -eq 'off') -and ($b -eq 'off') -and ($c -eq 'off')
    }
    Check 'naming the new key specifically wins over the old one' {
        $Script:WOPolicy = [pscustomobject]@{ steps = [pscustomobject]@{ PrivRecall = 'on'; PrivAiFeatures = 'off' } }
        $a = Get-WOStepPolicy -Key 'PrivRecall'
        $b = Get-WOStepPolicy -Key 'PrivCopilot'
        $Script:WOPolicy = $null
        ($a -eq 'on') -and ($b -eq 'off')
    }
    Check 'an unrelated key is unaffected by the alias' {
        $Script:WOPolicy = [pscustomobject]@{ steps = [pscustomobject]@{ PrivAiFeatures = 'off' } }
        $r = Get-WOStepPolicy -Key 'PrivTelemetryLevel'
        $Script:WOPolicy = $null
        $r -eq ''
    }
    Check 'the wildcard form still matches' {
        $Script:WOPolicy = [pscustomobject]@{ steps = [pscustomobject]@{ 'Priv*' = 'askuser' } }
        $r = Get-WOStepPolicy -Key 'PrivRecallData'
        $Script:WOPolicy = $null
        $r -eq 'askuser'
    }

    # -----------------------------------------------------------------------
    TestGroup 'Drive encryption is audited per edition'

    Check 'Home is audited for Device Encryption, not for absent BitLocker' {
        # Get-BitLockerVolume does not exist on Home, so this check used to
        # report "state could not be read" on every Home machine there is.
        $sec = Get-Content -LiteralPath (Join-Path $moduleDir '45-Security.ps1') -Raw
        ($sec -match "Test-WOPlatformSupports -Feature 'BitLocker'") -and
        ($sec -match 'Win32_EncryptableVolume') -and
        ($sec -match 'Device Encryption')
    }

    # -----------------------------------------------------------------------
    TestGroup 'Preflight network gate'

    Check 'the offline probe exists and is wired into preflight' {
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '08-Preflight.ps1') -Raw
        (Get-Command Test-WOConnectivity -ErrorAction SilentlyContinue) -and
        ($src -match '(?m)^\s*Test-WOConnectivity\s*$')
    }
    Check 'steps that need the internet declare it' {
        # A Network block is only useful if the steps that need one ask for it.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '70-Network.ps1') -Raw
        ($src -match "Key 'NetThroughput'[^\r\n]*Requires 'Network'") -and
        ($src -match "Key 'NetMtu'[^\r\n]*Requires 'Network'")
    }

    # -----------------------------------------------------------------------
    TestGroup 'Driver package ranking does not depend on the machine culture'

    Check 'a US-format driver date parses under a dd/MM culture' {
        # pnputil writes 06/21/2006 - month 6, day 21. [datetime]::Parse reads it
        # with the current culture and throws on any dd/MM one, which is what
        # used to flatten every sort key in a group to DateTime.MinValue.
        $original = [Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')
            (ConvertFrom-WODriverVersion -Version '06/21/2006 10.0.26100.1').Date -eq ([datetime]'2006-06-21')
        } finally {
            [Threading.Thread]::CurrentThread.CurrentCulture = $original
        }
    }

    Check 'the newest package is the one kept under a dd/MM culture' {
        # The whole point: 'remove all but the first' must not remove the driver
        # package that is currently bound to the device.
        $original = [Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')
            $pkgs = @(
                [pscustomobject]@{ Inf = 'oem1.inf'; Provider = 'ACME'; Class = 'Net'; Version = '03/04/2021 1.0.0.0' }
                [pscustomobject]@{ Inf = 'oem2.inf'; Provider = 'ACME'; Class = 'Net'; Version = '11/30/2024 3.2.1.0' }
                [pscustomobject]@{ Inf = 'oem3.inf'; Provider = 'ACME'; Class = 'Net'; Version = '07/09/2023 2.0.0.0' }
            )
            $sorted = $pkgs | Sort-Object -Property `
                @{ Expression = { (ConvertFrom-WODriverVersion -Version $_.Version).Date    }; Descending = $true }, `
                @{ Expression = { (ConvertFrom-WODriverVersion -Version $_.Version).Ordinal }; Descending = $true }
            $sorted[0].Inf -eq 'oem2.inf'
        } finally {
            [Threading.Thread]::CurrentThread.CurrentCulture = $original
        }
    }

    Check 'the version number breaks a tie on a shared placeholder date' {
        # Intel dates its entire chipset set 07/18/1968. Without the version
        # number those packages cannot be ranked against each other at all.
        $a = ConvertFrom-WODriverVersion -Version '07/18/1968 10.1.36.7'
        $b = ConvertFrom-WODriverVersion -Version '07/18/1968 10.1.40.1'
        ($a.Date -eq $b.Date) -and ($b.Ordinal -gt $a.Ordinal)
    }

    Check 'only the same INF counts as a superseded copy' {
        # Provider + class is not driver identity. Two different Intel system
        # drivers for two different devices share both, and grouping on them
        # ranked them against each other and deleted all but one.
        $pkgs = @(
            [pscustomobject]@{ Inf = 'oem1.inf'; OriginalName = 'chipset.inf'; Provider = 'INTEL'; Class = 'System'; Version = '01/01/2024 1.0.0.0' }
            [pscustomobject]@{ Inf = 'oem2.inf'; OriginalName = 'chipset.inf'; Provider = 'INTEL'; Class = 'System'; Version = '01/01/2020 0.9.0.0' }
            [pscustomobject]@{ Inf = 'oem3.inf'; OriginalName = 'heci.inf';    Provider = 'INTEL'; Class = 'System'; Version = '05/05/2023 11.7.0.1' }
        )
        $groups = @($pkgs | Where-Object { Get-WODriverIdentity -Package $_ } |
                    Group-Object { Get-WODriverIdentity -Package $_ } |
                    Where-Object { $_.Count -gt 1 })
        # exactly one group (the two chipset.inf copies); heci.inf is untouched
        ($groups.Count -eq 1) -and ($groups[0].Name -eq 'chipset.inf') -and ($groups[0].Count -eq 2)
    }

    Check 'a package with no identifiable INF is never pruned' {
        $pkgs = @(
            [pscustomobject]@{ Inf = 'oem1.inf'; OriginalName = ''; Provider = 'ACME'; Class = 'Net'; Version = '01/01/2024 1.0.0.0' }
            [pscustomobject]@{ Inf = 'oem2.inf'; OriginalName = ''; Provider = 'ACME'; Class = 'Net'; Version = '01/01/2020 0.9.0.0' }
        )
        @($pkgs | Where-Object { Get-WODriverIdentity -Package $_ }).Count -eq 0
    }

    Check 'the original INF name is parsed out of the pnputil listing' {
        $sample = @'
Microsoft PnP Utility

Published Name:     oem39.inf
Original Name:      alderlakepch-psystem.inf
Provider Name:      INTEL
Class Name:         System
Driver Version:     07/18/1968 10.1.36.7

Published Name:     oem90.inf
Original Name:      appleusb.inf
Provider Name:      Apple, Inc.
Class Name:         USBDevice
Driver Version:     06/14/2023 538.0.0.0
'@
        $pk = ConvertFrom-WOPnpUtil -Text $sample
        ($pk.Count -eq 2) -and
        ($pk[0].OriginalName -eq 'alderlakepch-psystem.inf') -and ($pk[0].Provider -eq 'INTEL') -and
        ($pk[1].OriginalName -eq 'appleusb.inf') -and ($pk[1].Provider -eq 'Apple, Inc.')
    }

    Check 'an unreadable version sorts last, never first' {
        # Safe direction: an unrankable package becomes a removal candidate; it
        # must never end up being the single package that is kept.
        $bad  = ConvertFrom-WODriverVersion -Version 'not a version at all'
        $good = ConvertFrom-WODriverVersion -Version '01/02/2020 1.0.0.0'
        ($bad.Date -lt $good.Date) -and ($bad.Ordinal -eq 0)
    }

    # -----------------------------------------------------------------------
    TestGroup 'External command output keeps the order the command wrote it in'

    Check 'a few hundred numbered lines come back in sequence' {
        # The previous implementation collected output through
        # Register-ObjectEvent -Action, which dispatches handlers onto the
        # thread pool: all the lines arrived, hundreds of them in the wrong
        # place. Single-line matches never noticed; anything reading a
        # multi-line record - the driver store listing above - silently
        # attributed fields to the wrong package.
        $r = Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'for /L %i in (1,1,300) do @echo LINE_%i')
        $lines = @($r.Output -split "`r?`n" | Where-Object { $_ -match '^LINE_' })
        if ($lines.Count -ne 300) { return $false }
        for ($i = 0; $i -lt 300; $i++) {
            if ($lines[$i].Trim() -ne ("LINE_" + ($i + 1))) { return $false }
        }
        $true
    }

    Check 'output is read with ReadToEndAsync, not event callbacks' {
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '00-Core.ps1') -Raw
        $body = [regex]::Match($src, '(?s)function Invoke-WONative \{.*?\n\}').Value
        # The help block explains why the callback approach was abandoned, so it
        # names it. Strip the prose and check the code that actually runs.
        $code = [regex]::Replace($body, '(?s)<#.*?#>', '')
        ($code -match 'ReadToEndAsync') -and ($code -notmatch 'Register-ObjectEvent')
    }

    Check 'both streams are started before either is waited on' {
        # This is the whole deadlock-avoidance argument: if stdout is drained to
        # EOF before stderr is touched, the child blocks the moment it fills the
        # stderr pipe buffer. DISM, pnputil and winget all do.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '00-Core.ps1') -Raw
        $body = [regex]::Match($src, '(?s)function Invoke-WONative \{.*?\n\}').Value
        $outAt  = $body.IndexOf('$outTask = ')
        $errAt  = $body.IndexOf('$errTask = ')
        $waitAt = $body.IndexOf('WaitForExit')
        ($outAt -gt 0) -and ($errAt -gt $outAt) -and ($waitAt -gt $errAt)
    }

    # -----------------------------------------------------------------------
    TestGroup 'Per-user state is read from every hive, not the elevated HKCU'

    Check 'no module reads Run or Uninstall from HKCU alone' {
        # Elevated, HKCU is the administrator's hive. Anything per-user read
        # only from there describes the wrong account.
        $offenders = @()
        foreach ($f in (Get-ChildItem -Path (Join-Path $moduleDir '*.ps1'))) {
            $src = Get-Content -LiteralPath $f.FullName -Raw
            if ($src -match 'HKCU:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\(Run|Uninstall)') {
                $offenders += $f.Name
            }
        }
        if ($offenders.Count) { Write-Host ("      still HKCU-only: " + ($offenders -join ', ')) -ForegroundColor DarkRed }
        $offenders.Count -eq 0
    }

    Check 'startup entries are collected from every loaded hive' {
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '10-Safety.ps1') -Raw
        $src -match 'Get-WOUserHiveRoots'
    }

    Check 'startup folders are collected from every profile' {
        # %APPDATA% is the elevated administrator's roaming folder, so a shortcut
        # dropped into the real user's Startup folder was invisible to drift.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '10-Safety.ps1') -Raw
        ($src -match 'Get-WOAllUserProfilePaths') -and ($src -notmatch '\$env:APPDATA')
    }

    Check 'the proxy check looks in every loaded hive' {
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '70-Network.ps1') -Raw
        $src -match 'foreach \(\$hive in \(Get-WOUserHiveRoots\)\)'
    }

    # -----------------------------------------------------------------------
    TestGroup 'Verdicts are not read out of localised command output'

    Check 'WinRE state comes from ReAgent.xml before reagentc text' {
        # Same trap the DISM verdict already avoids: reagentc prints
        # 'Windows RE status: Enabled' in the display language of the install,
        # so the English match failed on every non-English machine and the tool
        # reported the recovery environment as disabled when it was not.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '40-Health.ps1') -Raw
        $xmlAt  = $src.IndexOf('ReAgent.xml')
        $textAt = $src.IndexOf('Windows RE status:')
        ($xmlAt -gt 0) -and ($textAt -gt $xmlAt) -and ($src -match 'InstallState')
    }

    Check 'an HDD is not defragmented when fragmentation could not be measured' {
        # Both fragmentation probes parse a percentage out of English text. Not
        # knowing how fragmented a volume is, is not a reason to defragment it.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '30-Disk.ps1') -Raw
        ($src -match '\$null -eq \$frag') -and
        ($src -match "fragmentation could not be measured")
    }

    # -----------------------------------------------------------------------
    TestGroup 'Clean-up reports only the space it actually reclaimed'

    Check 'excluded items are neither deleted nor counted' {
        $Global:WO.DryRun = $false
        $dir = Join-Path $tempRoot 'accounting'
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'gone.bin') -Value ('x' * 4096) -Force
        Set-Content -LiteralPath (Join-Path $dir 'keep.bin') -Value ('y' * 4096) -Force

        $before = $Global:WO.Freed
        $freed  = Remove-WOPathContent -Path $dir -Label 'accounting test' -ExcludeName @('keep.bin')

        (Test-Path -LiteralPath (Join-Path $dir 'keep.bin')) -and
        (-not (Test-Path -LiteralPath (Join-Path $dir 'gone.bin'))) -and
        ($freed -gt 0) -and ($freed -lt 6000) -and
        (($Global:WO.Freed - $before) -eq $freed)
    }

    Check 'items newer than the age cutoff are left alone and uncounted' {
        $Global:WO.DryRun = $false
        $dir = Join-Path $tempRoot 'accounting-age'
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'fresh.bin') -Value ('z' * 4096) -Force

        $freed = Remove-WOPathContent -Path $dir -Label 'age test' -OlderThanDays 30

        (Test-Path -LiteralPath (Join-Path $dir 'fresh.bin')) -and ($freed -eq 0)
    }

    Check 'the folder is walked once, not once before and once after' {
        # The old implementation sized the whole tree twice and subtracted. On a
        # browser cache that is two full recursive enumerations per path.
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '00-Core.ps1') -Raw
        $body = [regex]::Match($src, '(?s)function Remove-WOPathContent \{.*?\n\}').Value
        ([regex]::Matches($body, 'Get-WOFolderSize')).Count -le 2
    }

    Check 'cleared event logs are counted, failed ones are not' {
        $src = Get-Content -LiteralPath (Join-Path $moduleDir '20-Cleanup.ps1') -Raw
        $body = [regex]::Match($src, '(?s)function Clear-WOEventLogs \{.*?\n\}').Value
        # the size must be added after the clear succeeds, i.e. inside the try
        $clearAt = $body.IndexOf('ClearLog')
        $addAt   = $body.IndexOf('$freed += ')
        ($clearAt -gt 0) -and ($addAt -gt $clearAt)
    }

} finally {
    # -----------------------------------------------------------------------
    if (Test-Path $testKey) { Remove-Item $testKey -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    Remove-Variable -Name WO -Scope Global -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host '  ============================================================' -ForegroundColor DarkCyan
if ($global:WOTestFail -eq 0) {
    Write-Host ("  ALL PASSED - {0} checks" -f $global:WOTestPass) -ForegroundColor Green
} else {
    Write-Host ("  {0} passed, {1} FAILED" -f $global:WOTestPass, $global:WOTestFail) -ForegroundColor Red
    Write-Host ''
    foreach ($f in $global:WOTestFailures) { Write-Host "    - $f" -ForegroundColor Red }
}
Write-Host ''

$exitCode = if ($global:WOTestFail -gt 0) { 1 } else { 0 }
Remove-Variable -Name WOTestPass, WOTestFail, WOTestFailures, WOTestGroup -Scope Global -ErrorAction SilentlyContinue
exit $exitCode
