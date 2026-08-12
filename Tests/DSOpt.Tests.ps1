# ============================================================================
#  DSOpt.Tests.ps1  -  Pester tests
#
#  Run with:
#      Invoke-Pester .\Tests
#
#  These cover the parts that can be tested without touching the machine:
#  pure functions, the policy engine, the journal, and - most importantly -
#  the contract that simulation mode never writes anything.
#
#  Install Pester if needed:
#      Install-Module Pester -Scope CurrentUser -Force
# ============================================================================

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:ModuleDir = Join-Path $script:Root 'Modules'

    # The modules expect $Global:WO to exist. Build a minimal harness that
    # writes only into a temporary folder.
    $script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ("dsopt-test-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $script:TempRoot -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $script:TempRoot 'Backups') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $script:TempRoot 'Logs') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $script:TempRoot 'Reports') -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $script:TempRoot 'Profiles') -Force

    # Read the tool version out of the entry script rather than repeating it:
    # the hard-coded copy that used to sit here had drifted two releases behind.
    # Same block, same reason, in Tests\Run-Tests.ps1.
    $script:ToolVersion = ''
    try {
        $coreSource = Get-Content -LiteralPath (Join-Path $script:Root 'Core\DSOpt.ps1') -Raw -ErrorAction Stop
        if ($coreSource -match "(?m)^\s+Version\s+=\s+'([^']+)'") { $script:ToolVersion = $Matches[1] }
    } catch { }

    $Global:WO = @{
        Version = "$($script:ToolVersion)-test"
        Root = $script:TempRoot
        LogFile = Join-Path $script:TempRoot 'Logs\test.log'
        BackupDir = Join-Path $script:TempRoot 'Backups'
        ReportDir = Join-Path $script:TempRoot 'Reports'
        StartTime = Get-Date
        Mode = 'Balanced'
        DryRun = $false
        Silent = $true
        Quiet = $true
        Verbose = $false
        CurrentModule = 'TEST'
        CurrentStep = 'test'
        Blocks = @{}
        MutationCount = 0
        Freed = [double]0
        TotalGain = [double]0
        RebootRequired = $false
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

    foreach ($f in @('00-Core.ps1', '02-Journal.ps1', '05-Config.ps1')) {
        . (Join-Path $script:ModuleDir $f)
    }
}

AfterAll {
    if ($script:TempRoot -and (Test-Path -LiteralPath $script:TempRoot)) {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    Remove-Variable -Name WO -Scope Global -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------

Describe 'Every script file parses' {
    It 'has no syntax errors in <_>' -ForEach @(
        (Get-ChildItem -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules') -Filter '*.ps1').FullName +
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\DSOpt.ps1')
    ) {
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($_, [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
    }
}

Describe 'Format-WOBytes' {
    It 'formats bytes' { Format-WOBytes 512 | Should -Be '512 B' }
    It 'formats kilobytes' { Format-WOBytes 2048 | Should -Match 'KB' }
    It 'formats megabytes' { Format-WOBytes 5MB | Should -Match 'MB' }
    It 'formats gigabytes' { Format-WOBytes 3GB | Should -Match 'GB' }
    It 'formats terabytes' { Format-WOBytes 2TB | Should -Match 'TB' }
    It 'handles zero' { Format-WOBytes 0 | Should -Be '0 B' }
    It 'handles negative values with a sign' { Format-WOBytes (-5MB) | Should -Match '^-' }
}

Describe 'Format-WODuration' {
    It 'uses seconds under a minute' {
        Format-WODuration ([TimeSpan]::FromSeconds(42)) | Should -Match 's$'
    }
    It 'uses minutes under an hour' {
        Format-WODuration ([TimeSpan]::FromMinutes(5)) | Should -Match 'min'
    }
    It 'uses hours beyond an hour' {
        Format-WODuration ([TimeSpan]::FromHours(2)) | Should -Match 'h'
    }
}

Describe 'Registry path conversion' {
    It 'converts a PowerShell path to a native one' {
        ConvertTo-WORegNativePath 'HKLM:\SOFTWARE\Test' | Should -Be 'HKLM\SOFTWARE\Test'
    }
    It 'converts a native path back to a PowerShell one' {
        ConvertTo-WOPsPath 'HKLM\SOFTWARE\Test' | Should -Be 'HKLM:\SOFTWARE\Test'
    }
    It 'round-trips HKCU' {
        ConvertTo-WOPsPath (ConvertTo-WORegNativePath 'HKCU:\SOFTWARE\X') | Should -Be 'HKCU:\SOFTWARE\X'
    }
    It 'maps HKU to the Registry:: provider path' {
        ConvertTo-WOPsPath 'HKU\S-1-5-21-1\X' | Should -Be 'Registry::HKEY_USERS\S-1-5-21-1\X'
    }
}

Describe 'Profile ranking' {
    It 'ranks Safe below Balanced below Aggressive' {
        (Get-WOProfileRank 'Safe')     | Should -BeLessThan (Get-WOProfileRank 'Balanced')
        (Get-WOProfileRank 'Balanced') | Should -BeLessThan (Get-WOProfileRank 'Aggressive')
    }
    It 'allows a Safe step on the Balanced profile' {
        $Global:WO.Mode = 'Balanced'
        Test-WOProfileAllows 'Safe' | Should -BeTrue
    }
    It 'blocks an Aggressive step on the Balanced profile' {
        $Global:WO.Mode = 'Balanced'
        Test-WOProfileAllows 'Aggressive' | Should -BeFalse
    }
    It 'treats an unknown profile name as the lowest rank' {
        Get-WOProfileRank 'Nonsense' | Should -Be 1
    }
}

Describe 'Crash dump paths are always refused' {
    It 'recognises <_> as a crash dump location' -ForEach @(
        'C:\Windows\Minidump'
        'C:\Windows\MEMORY.DMP'
        'C:\Windows\LiveKernelReports'
        'C:\Users\Someone\AppData\Local\CrashDumps'
        'C:\ProgramData\Microsoft\Windows\WER\ReportQueue'
        'C:\ProgramData\Microsoft\Windows\WER'
    ) {
        Test-WOCrashDumpPath -Path $_ | Should -BeTrue
    }

    It 'does not flag an ordinary temp folder' {
        Test-WOCrashDumpPath -Path 'C:\Windows\Temp' | Should -BeFalse
    }

    It 'refuses to clear a crash dump folder even when asked directly' {
        $dumpDir = Join-Path $script:TempRoot 'Minidump'
        $null = New-Item -ItemType Directory -Path $dumpDir -Force
        Set-Content -LiteralPath (Join-Path $dumpDir 'test.dmp') -Value 'x' -Force

        $freed = Remove-WOPathContent -Path $dumpDir -Label 'test dump folder'

        $freed | Should -Be 0
        Test-Path -LiteralPath (Join-Path $dumpDir 'test.dmp') | Should -BeTrue
    }
}

Describe 'Simulation mode writes nothing' {
    BeforeEach {
        $Global:WO.DryRun = $true
        $Global:WO.MutationCount = 0
        $Global:WO.SimulatedChanges.Clear()
        $Global:WO.Journal.Clear()
    }
    AfterEach {
        $Global:WO.DryRun = $false
    }

    It 'Assert-WOCanMutate returns false and records the intent' {
        Assert-WOCanMutate 'do something destructive' | Should -BeFalse
        $Global:WO.SimulatedChanges.Count | Should -Be 1
        $Global:WO.MutationCount | Should -Be 0
    }

    It 'Set-WORegistryValue does not create the value' {
        $key = 'HKCU:\SOFTWARE\DSOptTest'
        Set-WORegistryValue -Path $key -Name 'ShouldNotExist' -Value 1 -Description 'test'
        (Get-ItemProperty -LiteralPath $key -Name 'ShouldNotExist' -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
    }

    It 'Remove-WOPathContent deletes nothing' {
        $dir = Join-Path $script:TempRoot 'simtest'
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'keep.txt') -Value 'data' -Force

        $null = Remove-WOPathContent -Path $dir -Label 'sim test'

        Test-Path -LiteralPath (Join-Path $dir 'keep.txt') | Should -BeTrue
    }

    It 'writes no journal entries' {
        Add-WOJournalEntry -Kind 'registry' -Target 'HKLM:\X' -Name 'Y' -NewValue 1
        $Global:WO.Journal.Count | Should -Be 0
    }
}

Describe 'The change journal records what rollback needs' {
    BeforeEach {
        $Global:WO.DryRun = $false
        $Global:WO.Journal.Clear()
        Initialize-WOJournal
    }

    It 'marks a value that did not exist as undo=delete' {
        $key = 'HKCU:\SOFTWARE\DSOptTest'
        if (Test-Path $key) { Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue }

        Set-WORegistryValue -Path $key -Name 'BrandNew' -Value 7 -Description 'test value'

        $entry = $Global:WO.Journal | Where-Object { $_.name -eq 'BrandNew' } | Select-Object -First 1
        $entry | Should -Not -BeNullOrEmpty
        $entry.undo | Should -Be 'delete'
        $entry.existed | Should -BeFalse

        Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'marks an existing value as undo=restore and keeps the old value' {
        $key = 'HKCU:\SOFTWARE\DSOptTest'
        $null = New-Item -Path $key -Force
        New-ItemProperty -LiteralPath $key -Name 'Existing' -Value 1 -PropertyType DWord -Force | Out-Null
        $Global:WO.Journal.Clear()

        Set-WORegistryValue -Path $key -Name 'Existing' -Value 99 -Description 'test value'

        $entry = $Global:WO.Journal | Where-Object { $_.name -eq 'Existing' } | Select-Object -First 1
        $entry | Should -Not -BeNullOrEmpty
        $entry.undo | Should -Be 'restore'
        $entry.existed | Should -BeTrue
        $entry.oldValue | Should -Be 1

        Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'does not record a change when the value is already correct' {
        $key = 'HKCU:\SOFTWARE\DSOptTest'
        $null = New-Item -Path $key -Force
        New-ItemProperty -LiteralPath $key -Name 'Same' -Value 5 -PropertyType DWord -Force | Out-Null
        $Global:WO.Journal.Clear()

        Set-WORegistryValue -Path $key -Name 'Same' -Value 5 -Description 'test value'

        $Global:WO.Journal.Count | Should -Be 0
        Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'round-trips a value through write and rollback' {
        $key = 'HKCU:\SOFTWARE\DSOptTest'
        if (Test-Path $key) { Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue }
        $Global:WO.Journal.Clear()

        Set-WORegistryValue -Path $key -Name 'RoundTrip' -Value 42 -Description 'test'
        (Get-ItemProperty -LiteralPath $key -Name 'RoundTrip').RoundTrip | Should -Be 42

        $entries = @($Global:WO.Journal | Where-Object { $_.name -eq 'RoundTrip' })
        $null = Undo-WOJournalEntries -Entries $entries -Reason 'test'

        (Get-ItemProperty -LiteralPath $key -Name 'RoundTrip' -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'persists the journal to disk' {
        $Global:WO.Journal.Clear()
        Add-WOJournalEntry -Kind 'service' -Target 'TestSvc' -Name 'StartMode' -OldValue 'Auto' -NewValue 'Manual'
        Save-WOJournal

        $file = Join-Path $Global:WO.BackupDir 'change-journal.json'
        Test-Path -LiteralPath $file | Should -BeTrue

        $doc = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
        @($doc.entries).Count | Should -Be 1
        $doc.entries[0].target | Should -Be 'TestSvc'
    }
}

Describe 'Configuration' {
    It 'produces a complete default configuration' {
        $cfg = New-WODefaultConfig
        $cfg.mode | Should -Be 'Balanced'
        $cfg.Contains('dns') | Should -BeTrue
        $cfg.Contains('retention') | Should -BeTrue
        $cfg.Contains('notify') | Should -BeTrue
        $cfg.Contains('security') | Should -BeTrue
        $cfg.retention.logs | Should -BeGreaterThan 0
    }

    It 'never stores an SMTP password in the default configuration' {
        $cfg = New-WODefaultConfig
        ($cfg | ConvertTo-Json -Depth 8) | Should -Not -Match '"password"'
    }

    It 'saves and reloads without losing values' {
        $cfg = New-WODefaultConfig
        $cfg.mode = 'Aggressive'
        $cfg.dns.preset = 'Quad9'
        Save-WOConfig -Config $cfg

        $loaded = Get-WOConfig
        $loaded.mode | Should -Be 'Aggressive'
        $loaded.dns.preset | Should -Be 'Quad9'
    }
}

Describe 'Policy profiles' {
    BeforeAll {
        $profileJson = @'
{
  "extends": "Balanced",
  "steps": {
    "TestStepOff": "off",
    "TestStepAsk": "askuser",
    "Wild*": "off"
  },
  "services": { "keep": ["SysMain"] },
  "apps": { "keep": ["Microsoft.WindowsMaps"] }
}
'@
        Set-Content -LiteralPath (Join-Path $Global:WO.Root 'Profiles\testprofile.json') -Value $profileJson -Encoding UTF8
        $null = Import-WOPolicyProfile -Name 'testprofile'
    }

    It 'reads an exact step override' {
        Get-WOStepPolicy -Key 'TestStepOff' | Should -Be 'off'
        Get-WOStepPolicy -Key 'TestStepAsk' | Should -Be 'askuser'
    }
    It 'matches wildcards' {
        Get-WOStepPolicy -Key 'WildThing' | Should -Be 'off'
    }
    It 'is case-insensitive' {
        Get-WOStepPolicy -Key 'teststepoff' | Should -Be 'off'
    }
    It 'returns nothing for an unlisted step' {
        Get-WOStepPolicy -Key 'SomethingElse' | Should -Be ''
    }
    It 'reads named lists' {
        Get-WOPolicyList -Section 'services' -Name 'keep' | Should -Contain 'SysMain'
        Get-WOPolicyList -Section 'apps' -Name 'keep' | Should -Contain 'Microsoft.WindowsMaps'
    }
    It 'returns an empty list for a missing section' {
        @(Get-WOPolicyList -Section 'nothing' -Name 'here').Count | Should -Be 0
    }
}

Describe 'Preflight capability blocks' {
    BeforeAll {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules\08-Preflight.ps1')
    }
    BeforeEach { $Global:WO.Blocks = @{} }

    It 'reports no block when none is set' {
        Test-WOBlocked -Capability 'HeavyDisk' | Should -BeNullOrEmpty
    }
    It 'reports the reason once a block is set' {
        Set-WOBlock -Capability 'HeavyDisk' -Reason 'failing drive'
        Test-WOBlocked -Capability 'HeavyDisk' | Should -Be 'failing drive'
    }
    It 'keeps the first reason rather than overwriting it' {
        Set-WOBlock -Capability 'HeavyCpu' -Reason 'first'
        Set-WOBlock -Capability 'HeavyCpu' -Reason 'second'
        Test-WOBlocked -Capability 'HeavyCpu' | Should -Be 'first'
    }
}

Describe 'DNS helpers' {
    BeforeAll {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules\75-Dns.ps1')
    }

    It 'separates IPv4 and IPv6 addresses' {
        $r = ConvertTo-WODnsAddressList -Text '1.1.1.1, 2606:4700:4700::1111 8.8.8.8'
        $r.V4.Count | Should -Be 2
        $r.V6.Count | Should -Be 1
        $r.V4 | Should -Contain '1.1.1.1'
    }
    It 'ignores text that is not an address' {
        $r = ConvertTo-WODnsAddressList -Text 'not-an-ip, 999.999.999.999'
        $r.V4.Count | Should -Be 0
        $r.V6.Count | Should -Be 0
    }
    It 'defines every provider with the fields the code relies on' {
        foreach ($key in $Script:WODnsPresets.Keys) {
            $p = $Script:WODnsPresets[$key]
            $p.Name  | Should -Not -BeNullOrEmpty
            $p.Doh   | Should -Match '^https://'
            $p.Block | Should -Not -BeNullOrEmpty
            @($p.V4).Count | Should -BeGreaterThan 0
        }
    }
}

Describe 'Cleanup never selects a crash dump category' {
    BeforeAll {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules\20-Cleanup.ps1')
    }

    It 'lists the memory dump categories as never-include' {
        $Script:CleanNeverInclude | Should -Contain 'System error memory dump files'
        $Script:CleanNeverInclude | Should -Contain 'System error minidump files'
    }
    It 'lists the Windows Error Reporting categories as never-include' {
        ($Script:CleanNeverInclude -join '|') | Should -Match 'Error Reporting'
    }
    It 'never selects the Downloads folder' {
        $Script:CleanNeverInclude | Should -Contain 'DownloadsFolder'
    }
    It 'keeps a dump category out of the Balanced and Aggressive lists' {
        $Script:CleanBalancedOnly   | Should -Not -Contain 'System error minidump files'
        $Script:CleanAggressiveOnly | Should -Not -Contain 'System error minidump files'
    }
}

Describe 'Results and findings' {
    BeforeEach {
        $Global:WO.Results.Clear()
        $Global:WO.Findings.Clear()
        $Global:WO.Tips.Clear()
    }

    It 'records a result' {
        Add-WOResult -Name 'Test' -Category 'Testing' -Status 'Done' -Freed 1024
        $Global:WO.Results.Count | Should -Be 1
        $Global:WO.Results[0].Status | Should -Be 'Done'
        $Global:WO.Results[0].Freed | Should -Be 1024
    }
    It 'records a finding' {
        Add-WOFinding -Title 'Something' -Severity 'High' -Category 'Testing' -Detail 'd' -Remedy 'r'
        $Global:WO.Findings.Count | Should -Be 1
        $Global:WO.Findings[0].Severity | Should -Be 'High'
    }
    It 'does not add the same tip twice' {
        Add-WOTip 'the same tip'
        Add-WOTip 'the same tip'
        $Global:WO.Tips.Count | Should -Be 1
    }
}

Describe 'Retention' {
    It 'keeps the configured number of files and removes the rest' {
        $logDir = Join-Path $Global:WO.Root 'Logs'
        1..10 | ForEach-Object {
            $f = Join-Path $logDir "old-$_.log"
            Set-Content -LiteralPath $f -Value 'x' -Force
            (Get-Item $f).LastWriteTime = (Get-Date).AddDays(-$_)
        }

        $cfg = New-WODefaultConfig
        $cfg.retention.logs = 3
        $cfg.retention.compress = $false
        Invoke-WORetention -Config $cfg

        $remaining = @(Get-ChildItem -LiteralPath $logDir -Filter 'old-*.log')
        $remaining.Count | Should -BeLessOrEqual 3
    }

    It 'never deletes the log file of the current run' {
        Set-Content -LiteralPath $Global:WO.LogFile -Value 'current run' -Force
        $cfg = New-WODefaultConfig
        $cfg.retention.logs = 0
        $cfg.retention.compress = $false
        Invoke-WORetention -Config $cfg
        Test-Path -LiteralPath $Global:WO.LogFile | Should -BeTrue
    }
}

Describe 'Parallel execution' {
    It 'returns one result per input item' {
        $result = Invoke-WOParallel -InputObject @(1, 2, 3, 4) -ScriptBlock { param($x) $x * 2 } -ThrottleLimit 4
        @($result).Count | Should -Be 4
        ($result | Measure-Object -Sum).Sum | Should -Be 20
    }
    It 'returns an empty result for an empty input' {
        @(Invoke-WOParallel -InputObject @() -ScriptBlock { param($x) $x }).Count | Should -Be 0
    }
}

Describe 'Invoke-WONative' {
    It 'captures stdout' {
        $r = Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'echo', 'hello')
        $r.Output | Should -Match 'hello'
        $r.Success | Should -BeTrue
    }
    It 'reports a non-zero exit code' {
        $r = Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'exit', '3')
        $r.ExitCode | Should -Be 3
        $r.Success | Should -BeFalse
    }
    It 'treats a listed code as success' {
        $r = Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'exit', '3') -SuccessCodes @(0, 3)
        $r.Success | Should -BeTrue
    }
    It 'does not deadlock on a large output' {
        $r = Invoke-WONative -FilePath 'cmd.exe' -Arguments @('/c', 'for', '/L', '%i', 'in', '(1,1,500)', 'do', '@echo', 'line-%i')
        $r.Output.Split("`n").Count | Should -BeGreaterThan 400
    }
}
