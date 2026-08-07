# ============================================================================
#  45-Security.ps1  -  Security posture audit and hardening
#
#  This module AUDITS by default and only FIXES when explicitly allowed
#  (config.json > security.autoFix, the Aggressive profile, or a policy
#  profile that turns a specific step on). The reason is simple: several of
#  the things checked here - UAC level, RDP availability, firewall profiles -
#  are legitimate deliberate choices on some machines, and silently reversing
#  a deliberate choice is worse than reporting it.
#
#  Every check contributes to a 0-100 posture score so the trend across runs
#  is visible in the report.
# ============================================================================

$Script:WOSecurityChecks = New-Object System.Collections.ArrayList

function Invoke-WOSecurity {
    Write-WOSection 'SECURITY POSTURE' 'Auditing the defences, and fixing what is safe to fix'

    $Script:WOSecurityChecks = New-Object System.Collections.ArrayList

    Invoke-WOAction -Name 'Microsoft Defender configuration' -Key 'SecDefender' -Category 'Security' -Script {
        Test-WODefender
    }

    Invoke-WOAction -Name 'SmartScreen and application reputation' -Key 'SecSmartScreen' -Category 'Security' -Script {
        Test-WOSmartScreen
    }

    Invoke-WOAction -Name 'Windows Firewall profiles and rules' -Key 'SecFirewall' -Category 'Security' -Script {
        Test-WOFirewall
    }

    Invoke-WOAction -Name 'User Account Control' -Key 'SecUac' -Category 'Security' -Script {
        Test-WOUac
    }

    Invoke-WOAction -Name 'Legacy and insecure protocols' -Key 'SecLegacyProtocols' -Category 'Security' -Script {
        Test-WOLegacyProtocols
    }

    Invoke-WOAction -Name 'Remote access surface (RDP, WinRM, shares)' -Key 'SecRemoteAccess' -Category 'Security' -Script {
        Test-WORemoteAccess
    }

    Invoke-WOAction -Name 'Local accounts and autologon' -Key 'SecAccounts' -Category 'Security' -Script {
        Test-WOAccounts
    }

    Invoke-WOAction -Name 'Boot integrity: Secure Boot, TPM, BitLocker, VBS' -Key 'SecBootIntegrity' -Category 'Security' -Script {
        Test-WOBootIntegrity
    }

    Invoke-WOAction -Name 'AutoRun and AutoPlay' -Key 'SecAutoRun' -Category 'Security' -Script {
        Test-WOAutoRun
    }

    Invoke-WOAction -Name 'Office macro policy' -Key 'SecOfficeMacros' -Category 'Security' -Script {
        Test-WOOfficeMacros
    }

    Invoke-WOAction -Name 'Trusted root certificate store' -Key 'SecCertificates' -Category 'Security' -Script {
        Test-WOCertificateStore
    }

    Invoke-WOAction -Name 'Listening network ports' -Key 'SecListeningPorts' -Category 'Security' -Script {
        Test-WOListeningPorts
    }

    Show-WOSecurityScore
}

# ---------------------------------------------------------------------------
#  Result plumbing
# ---------------------------------------------------------------------------

function Add-WOSecurityCheck {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Pass', 'Fail', 'Warn', 'NotApplicable')][string]$State,
        [int]$Weight = 1,
        [string]$Detail = '',
        [string]$Remedy = '',
        [ValidateSet('Info', 'Low', 'Medium', 'High', 'Critical')][string]$Severity = 'Medium'
    )

    $null = $Script:WOSecurityChecks.Add([pscustomobject]@{
            Name = $Name; State = $State; Weight = $Weight; Detail = $Detail; Remedy = $Remedy; Severity = $Severity
        })

    $level = switch ($State) { 'Pass' { 'OK' } 'Fail' { 'WARN' } 'Warn' { 'INFO' } default { 'DEBUG' } }
    $mark  = switch ($State) { 'Pass' { '[ok]  ' } 'Fail' { '[FAIL]' } 'Warn' { '[warn]' } default { '[n/a] ' } }
    Write-WOLog ("{0} {1}{2}" -f $mark, $Name, $(if ($Detail) { " - $Detail" } else { '' })) -Level $level -Indent 1

    if ($State -eq 'Fail') {
        Add-WOFinding -Title $Name -Severity $Severity -Category 'Security' -Detail $Detail -Remedy $Remedy
    }
}

function Test-WOSecurityAutoFix {
    <#
        A fix is applied only when the operator has asked for it. Anything
        that could lock someone out of their own machine stays audit-only
        regardless of this setting.
    #>
    $cfg = $Global:WO.Config
    if ($cfg -and $cfg.security -and $cfg.security.autoFix) { return $true }
    return (Test-WOProfileAllows 'Aggressive')
}

function Show-WOSecurityScore {
    $checks = @($Script:WOSecurityChecks | Where-Object { $_.State -ne 'NotApplicable' })
    if ($checks.Count -eq 0) { return }

    $maxScore = ($checks | Measure-Object Weight -Sum).Sum
    $earned = 0
    foreach ($c in $checks) {
        switch ($c.State) {
            'Pass' { $earned += $c.Weight }
            'Warn' { $earned += ($c.Weight * 0.5) }
        }
    }
    $score = if ($maxScore -gt 0) { [Math]::Round(($earned / $maxScore) * 100, 0) } else { 0 }

    $failed = @($checks | Where-Object { $_.State -eq 'Fail' })

    Write-Host ''
    $colour = if ($score -ge 85) { 'Green' } elseif ($score -ge 65) { 'Yellow' } else { 'Red' }
    if (-not $Global:WO.Quiet) {
        Write-Host ("   SECURITY POSTURE SCORE: {0}/100   ({1} passed, {2} failed, {3} warnings)" -f `
                $score,
                @($checks | Where-Object { $_.State -eq 'Pass' }).Count,
                $failed.Count,
                @($checks | Where-Object { $_.State -eq 'Warn' }).Count) -ForegroundColor $colour
        Write-Host ''
    }
    Write-WOLog ("Security posture score: {0}/100" -f $score) -Level INFO

    if ($failed.Count) {
        Write-WOLog 'Failed checks, most serious first:' -Level WARN
        foreach ($f in ($failed | Sort-Object { switch ($_.Severity) { 'Critical' { 0 } 'High' { 1 } 'Medium' { 2 } default { 3 } } })) {
            Write-WOLog ("[{0}] {1}" -f $f.Severity, $f.Name) -Level WARN -Indent 1
            if ($f.Remedy) { Write-WOLog ("fix: {0}" -f $f.Remedy) -Level INFO -Indent 2 }
        }
    }

    $Global:WO.SecurityScore  = $score
    $Global:WO.SecurityChecks = @($Script:WOSecurityChecks)
    Add-WOResult -Name 'Security posture score' -Category 'Security' -Status 'Done' -Detail "$score/100"
}

# ---------------------------------------------------------------------------
#  Individual checks
# ---------------------------------------------------------------------------

function Test-WODefender {
    $mp = $null
    $status = $null
    try { $status = Get-MpComputerStatus -ErrorAction Stop } catch { }
    try { $mp = Get-MpPreference -ErrorAction Stop } catch { }

    if (-not $status) {
        # A third-party AV registered with Security Center is a valid answer
        $av = @()
        try {
            $av = @(Get-CimInstance -Namespace 'root\SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction SilentlyContinue |
                    Where-Object { $_.displayName -notmatch 'Windows Defender|Microsoft Defender' })
        } catch { }
        if ($av.Count) {
            Add-WOSecurityCheck -Name 'Antivirus present' -State 'Pass' -Weight 3 -Detail ("third-party: " + (($av | ForEach-Object { $_.displayName }) -join ', '))
        } else {
            Add-WOSecurityCheck -Name 'No antivirus detected' -State 'Fail' -Weight 3 -Severity 'Critical' `
                                -Detail 'Neither Microsoft Defender nor a registered third-party product responded.' `
                                -Remedy 'Open Windows Security and make sure real-time protection is on.'
        }
        return
    }

    # --- Real-time protection ------------------------------------------------
    if ($status.RealTimeProtectionEnabled) {
        Add-WOSecurityCheck -Name 'Defender real-time protection' -State 'Pass' -Weight 3
    } else {
        Add-WOSecurityCheck -Name 'Defender real-time protection is OFF' -State 'Fail' -Weight 3 -Severity 'Critical' `
                            -Detail 'Files are not being scanned as they are opened.' `
                            -Remedy 'Windows Security > Virus & threat protection > Manage settings > Real-time protection.'
    }

    # --- Tamper protection ---------------------------------------------------
    if ($status.PSObject.Properties.Name -contains 'IsTamperProtected') {
        if ($status.IsTamperProtected) {
            Add-WOSecurityCheck -Name 'Defender tamper protection' -State 'Pass' -Weight 2
        } else {
            Add-WOSecurityCheck -Name 'Defender tamper protection is off' -State 'Fail' -Weight 2 -Severity 'High' `
                                -Detail 'Without it, malware can disable Defender through the registry.' `
                                -Remedy 'Windows Security > Virus & threat protection > Manage settings > Tamper Protection.'
        }
    }

    # --- Signature age -------------------------------------------------------
    if ($null -ne $status.AntivirusSignatureAge) {
        $age = [int]$status.AntivirusSignatureAge
        if ($age -le 3) {
            Add-WOSecurityCheck -Name 'Defender definitions are current' -State 'Pass' -Weight 2 -Detail "$age day(s) old"
        } elseif ($age -le 7) {
            Add-WOSecurityCheck -Name 'Defender definitions are getting old' -State 'Warn' -Weight 2 -Detail "$age days old" `
                                -Remedy 'Update-MpSignature'
        } else {
            Add-WOSecurityCheck -Name 'Defender definitions are out of date' -State 'Fail' -Weight 2 -Severity 'High' `
                                -Detail "$age days old" -Remedy 'Run: Update-MpSignature'
        }
    }

    if ($mp) {
        # --- Cloud protection ------------------------------------------------
        if ([int]$mp.MAPSReporting -ge 2) {
            Add-WOSecurityCheck -Name 'Defender cloud-delivered protection' -State 'Pass' -Weight 2
        } else {
            Add-WOSecurityCheck -Name 'Defender cloud-delivered protection is reduced' -State 'Warn' -Weight 2 -Severity 'Medium' `
                                -Detail 'Cloud lookups catch new threats hours before signatures do.' `
                                -Remedy 'Set-MpPreference -MAPSReporting Advanced'
        }

        # --- Potentially unwanted applications --------------------------------
        if ([int]$mp.PUAProtection -ge 1) {
            Add-WOSecurityCheck -Name 'Potentially unwanted app blocking' -State 'Pass' -Weight 1
        } else {
            $canFix = Test-WOSecurityAutoFix
            if ($canFix -and (Assert-WOCanMutate 'enable Defender PUA protection')) {
                try {
                    Set-MpPreference -PUAProtection Enabled -ErrorAction Stop
                    Add-WOJournalEntry -Kind 'registry' -Target 'Defender' -Name 'PUAProtection' -OldValue '0' -NewValue '1' -Undo 'custom' `
                                       -Note 'undo with: Set-MpPreference -PUAProtection Disabled'
                    Add-WOSecurityCheck -Name 'Potentially unwanted app blocking' -State 'Pass' -Weight 1 -Detail 'enabled by this run'
                } catch {
                    Add-WOSecurityCheck -Name 'Potentially unwanted app blocking is off' -State 'Fail' -Weight 1 -Severity 'Low' `
                                        -Remedy 'Set-MpPreference -PUAProtection Enabled'
                }
            } else {
                Add-WOSecurityCheck -Name 'Potentially unwanted app blocking is off' -State 'Fail' -Weight 1 -Severity 'Low' `
                                    -Detail 'Bundled adware and "optimiser" toolbars are what this blocks.' `
                                    -Remedy 'Set-MpPreference -PUAProtection Enabled'
            }
        }

        # --- Exclusions: malware's favourite hiding place ---------------------
        $paths = @($mp.ExclusionPath)   | Where-Object { $_ }
        $procs = @($mp.ExclusionProcess) | Where-Object { $_ }
        $exts  = @($mp.ExclusionExtension) | Where-Object { $_ }
        $total = $paths.Count + $procs.Count + $exts.Count

        if ($total -eq 0) {
            Add-WOSecurityCheck -Name 'No Defender exclusions configured' -State 'Pass' -Weight 2
        } else {
            # Broad exclusions are far worse than narrow ones.
            #
            # Environment variables are expanded FIRST. The old test included a
            # bare '^%' alternative, which flagged every exclusion written as
            # %ProgramFiles%\SomeApp - a perfectly narrow path - as dangerously
            # broad, and charged the machine a High-severity finding and a chunk
            # of its security score for nothing.
            $dangerous = @($paths | Where-Object {
                $p = [string]$_
                try { $p = [Environment]::ExpandEnvironmentVariables($p) } catch { }
                $p = $p.Trim().TrimEnd('\')

                (-not $p) -or                                          # empty = everything
                ($p -match '^[A-Za-z]:$') -or                          # a whole drive
                ($p -match '\\Users$') -or                             # every user profile
                ($p -match '\\AppData(\\(Local|LocalLow|Roaming))?$') -or
                ($p -match '\\Temp$')
            })
            if ($dangerous.Count) {
                Add-WOSecurityCheck -Name 'Dangerously broad Defender exclusions' -State 'Fail' -Weight 2 -Severity 'High' `
                                    -Detail ("Excluded: " + ($dangerous -join ', ')) `
                                    -Remedy 'Remove them: Windows Security > Virus & threat protection > Manage settings > Exclusions.'
            } else {
                Add-WOSecurityCheck -Name "Defender exclusions present ($total)" -State 'Warn' -Weight 2 -Severity 'Medium' `
                                    -Detail (($paths + $procs + $exts) -join ', ') `
                                    -Remedy 'Confirm you added each of these deliberately.'
            }
        }
    }

    # --- Controlled folder access (ransomware protection) --------------------
    if ($mp -and $mp.PSObject.Properties.Name -contains 'EnableControlledFolderAccess') {
        if ([int]$mp.EnableControlledFolderAccess -eq 1) {
            Add-WOSecurityCheck -Name 'Controlled folder access (ransomware protection)' -State 'Pass' -Weight 1
        } else {
            Add-WOSecurityCheck -Name 'Controlled folder access is off' -State 'Warn' -Weight 1 -Severity 'Low' `
                                -Detail 'Blocks unknown programs from writing to Documents, Pictures and similar folders.' `
                                -Remedy 'Windows Security > Virus & threat protection > Ransomware protection. Expect to allow a few legitimate apps.'
        }
    }
}

function Test-WOSmartScreen {
    $explorer = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' -Name 'SmartScreenEnabled' -ErrorAction SilentlyContinue).SmartScreenEnabled
    $policy   = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -Name 'EnableSmartScreen' -ErrorAction SilentlyContinue).EnableSmartScreen

    if ($explorer -eq 'Off' -or $policy -eq 0) {
        Add-WOSecurityCheck -Name 'SmartScreen for downloaded files is off' -State 'Fail' -Weight 2 -Severity 'Medium' `
                            -Detail 'Windows will not warn about unrecognised downloaded programs.' `
                            -Remedy 'Windows Security > App & browser control > Reputation-based protection.'
    } else {
        Add-WOSecurityCheck -Name 'SmartScreen for downloaded files' -State 'Pass' -Weight 2
    }

    # Edge SmartScreen
    $edge = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' -Name 'SmartScreenEnabled' -ErrorAction SilentlyContinue).SmartScreenEnabled
    if ($null -ne $edge -and $edge -eq 0) {
        Add-WOSecurityCheck -Name 'Edge SmartScreen disabled by policy' -State 'Fail' -Weight 1 -Severity 'Medium' `
                            -Remedy 'Remove the SmartScreenEnabled=0 policy value under HKLM\SOFTWARE\Policies\Microsoft\Edge.'
    }
}

function Test-WOFirewall {
    $profiles = @()
    try { $profiles = @(Get-NetFirewallProfile -ErrorAction Stop) } catch { }

    if ($profiles.Count -eq 0) {
        Add-WOSecurityCheck -Name 'Firewall status could not be read' -State 'Warn' -Weight 3 -Severity 'Medium'
        return
    }

    $off = @($profiles | Where-Object { -not $_.Enabled })
    if ($off.Count -eq 0) {
        Add-WOSecurityCheck -Name 'Windows Firewall enabled on all profiles' -State 'Pass' -Weight 3
    } else {
        $offNames = ($off | ForEach-Object { $_.Name }) -join ','
        Add-WOSecurityCheck -Name "Windows Firewall is off for: $offNames" -State 'Fail' -Weight 3 -Severity 'High' `
                            -Detail 'Inbound connections are unfiltered on those network types.' `
                            -Remedy "Set-NetFirewallProfile -Profile $offNames -Enabled True"
    }

    # Default inbound action
    $badDefault = @($profiles | Where-Object { $_.DefaultInboundAction -eq 'Allow' })
    if ($badDefault.Count) {
        Add-WOSecurityCheck -Name 'A firewall profile allows inbound traffic by default' -State 'Fail' -Weight 2 -Severity 'High' `
                            -Detail (($badDefault | ForEach-Object { $_.Name }) -join ', ') `
                            -Remedy 'Set-NetFirewallProfile -Profile <name> -DefaultInboundAction Block'
    } else {
        Add-WOSecurityCheck -Name 'Firewall blocks inbound traffic by default' -State 'Pass' -Weight 2
    }

    # Overly permissive rules.
    #
    # The port and address filters are fetched with TWO pipeline invocations
    # rather than two per rule. The netsecurity provider is slow either way -
    # this is not a cheap question to ask - so the candidate set is also capped,
    # because a machine with a thousand rules would otherwise spend longer here
    # than on the rest of the security audit combined. The cap is reported when
    # it bites, so the result is never quietly based on a sample.
    $maxRulesExamined = 250
    try {
        $candidates = @(Get-NetFirewallRule -Enabled True -Direction Inbound -Action Allow -ErrorAction SilentlyContinue |
                        Where-Object { $_.Profile -match 'Public|Any' })
        $examined = @($candidates | Select-Object -First $maxRulesExamined)
        $capped = $candidates.Count -gt $examined.Count

        $anyAny = @()
        if ($examined.Count) {
            $portByRule = @{}
            $addrByRule = @{}
            $examined | Get-NetFirewallPortFilter -ErrorAction SilentlyContinue |
                ForEach-Object { if ($_.InstanceID) { $portByRule[[string]$_.InstanceID] = $_ } }
            $examined | Get-NetFirewallAddressFilter -ErrorAction SilentlyContinue |
                ForEach-Object { if ($_.InstanceID) { $addrByRule[[string]$_.InstanceID] = $_ } }

            foreach ($rule in $examined) {
                $id = [string]$rule.InstanceID
                if (-not $id) { $id = [string]$rule.Name }
                $ports = $portByRule[$id]
                $addr  = $addrByRule[$id]
                if ($ports -and $addr -and $ports.LocalPort -eq 'Any' -and $addr.RemoteAddress -eq 'Any') {
                    $anyAny += $rule
                }
            }
        }

        $scope = if ($capped) { " (the first $($examined.Count) of $($candidates.Count) rules were examined)" } else { '' }
        if ($anyAny.Count -gt 0) {
            Add-WOSecurityCheck -Name "$($anyAny.Count) inbound rule(s) allow any port from any address on a public network" -State 'Warn' -Weight 1 -Severity 'Medium' `
                                -Detail ((($anyAny | Select-Object -First 5 | ForEach-Object { $_.DisplayName }) -join '; ') + $scope) `
                                -Remedy 'Review them with wf.msc and narrow or remove the ones you do not recognise.'
        } else {
            Add-WOSecurityCheck -Name 'No wide-open inbound firewall rules' -State 'Pass' -Weight 1 -Detail $scope.Trim()
        }
    } catch {
        Add-WOSecurityCheck -Name 'Inbound firewall rules could not be examined' -State 'NotApplicable' -Detail $_.Exception.Message
    }
}

function Test-WOUac {
    $sys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    $enableLua   = (Get-ItemProperty $sys -Name 'EnableLUA' -ErrorAction SilentlyContinue).EnableLUA
    $consent     = (Get-ItemProperty $sys -Name 'ConsentPromptBehaviorAdmin' -ErrorAction SilentlyContinue).ConsentPromptBehaviorAdmin
    $secureDesk  = (Get-ItemProperty $sys -Name 'PromptOnSecureDesktop' -ErrorAction SilentlyContinue).PromptOnSecureDesktop

    if ($enableLua -eq 0) {
        Add-WOSecurityCheck -Name 'User Account Control is completely disabled' -State 'Fail' -Weight 3 -Severity 'Critical' `
                            -Detail 'Every program runs with full administrator rights without prompting.' `
                            -Remedy 'Set EnableLUA to 1 under HKLM\...\Policies\System and restart. NOTE: this is not changed automatically because it requires a restart and breaks some legacy software.'
    } else {
        Add-WOSecurityCheck -Name 'User Account Control is enabled' -State 'Pass' -Weight 3
    }

    # 0 = elevate silently, 5 = default, 2 = prompt on secure desktop
    if ($consent -eq 0) {
        Add-WOSecurityCheck -Name 'UAC elevates administrators silently' -State 'Fail' -Weight 2 -Severity 'High' `
                            -Detail 'Programs gain administrator rights with no prompt at all.' `
                            -Remedy 'Set ConsentPromptBehaviorAdmin to 5 (the Windows default).'
    } elseif ($null -ne $consent) {
        Add-WOSecurityCheck -Name 'UAC prompts for elevation' -State 'Pass' -Weight 2 -Detail "ConsentPromptBehaviorAdmin=$consent"
    }

    if ($secureDesk -eq 0) {
        Add-WOSecurityCheck -Name 'UAC prompts do not use the secure desktop' -State 'Warn' -Weight 1 -Severity 'Low' `
                            -Detail 'Other programs can draw over the prompt.' -Remedy 'Set PromptOnSecureDesktop to 1.'
    }
}

function Test-WOLegacyProtocols {

    # --- SMBv1 -------------------------------------------------------------
    $smb1 = $null
    try { $smb1 = Get-WindowsOptionalFeature -Online -FeatureName 'SMB1Protocol' -ErrorAction Stop } catch { }
    if ($smb1) {
        if ($smb1.State -eq 'Enabled') {
            $fixed = $false
            if ((Test-WOSecurityAutoFix) -and (Assert-WOCanMutate 'disable the SMB1Protocol optional feature')) {
                try {
                    Disable-WindowsOptionalFeature -Online -FeatureName 'SMB1Protocol' -NoRestart -ErrorAction Stop | Out-Null
                    Add-WOJournalEntry -Kind 'feature' -Target 'SMB1Protocol' -Name 'State' -OldValue 'Enabled' -NewValue 'Disabled' -Undo 'restore'
                    $Global:WO.RebootRequired = $true
                    $fixed = $true
                } catch { }
            }
            if ($fixed) {
                Add-WOSecurityCheck -Name 'SMBv1 disabled by this run' -State 'Pass' -Weight 2 -Detail 'restart required'
            } else {
                Add-WOSecurityCheck -Name 'SMBv1 is enabled' -State 'Fail' -Weight 2 -Severity 'High' `
                                    -Detail 'SMBv1 is the protocol WannaCry and NotPetya spread over. Nothing made this decade needs it.' `
                                    -Remedy 'Disable-WindowsOptionalFeature -Online -FeatureName SMB1Protocol'
            }
        } else {
            Add-WOSecurityCheck -Name 'SMBv1 is disabled' -State 'Pass' -Weight 2
        }
    }

    # --- SMB signing --------------------------------------------------------
    try {
        $srv = Get-SmbServerConfiguration -ErrorAction Stop
        if ($srv.RequireSecuritySignature) {
            Add-WOSecurityCheck -Name 'SMB signing required' -State 'Pass' -Weight 1
        } else {
            Add-WOSecurityCheck -Name 'SMB signing is not required' -State 'Warn' -Weight 1 -Severity 'Low' `
                                -Detail 'Allows SMB relay attacks on a hostile local network.' `
                                -Remedy 'Set-SmbServerConfiguration -RequireSecuritySignature $true'
        }
    } catch { }

    # --- PowerShell v2 ------------------------------------------------------
    $ps2 = $null
    try { $ps2 = Get-WindowsOptionalFeature -Online -FeatureName 'MicrosoftWindowsPowerShellV2' -ErrorAction Stop } catch { }
    if ($ps2 -and $ps2.State -eq 'Enabled') {
        Add-WOSecurityCheck -Name 'PowerShell 2.0 engine is available' -State 'Fail' -Weight 1 -Severity 'Medium' `
                            -Detail 'It bypasses script block logging, AMSI and constrained language mode - a standard attacker downgrade.' `
                            -Remedy 'Disable-WindowsOptionalFeature -Online -FeatureName MicrosoftWindowsPowerShellV2Root'
    } elseif ($ps2) {
        Add-WOSecurityCheck -Name 'PowerShell 2.0 engine removed' -State 'Pass' -Weight 1
    }

    # --- WDigest (plaintext credentials in memory) --------------------------
    $wdigest = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\WDigest' -Name 'UseLogonCredential' -ErrorAction SilentlyContinue).UseLogonCredential
    if ($wdigest -eq 1) {
        $fixed = $false
        if ((Test-WOSecurityAutoFix)) {
            Set-WORegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\WDigest' -Name 'UseLogonCredential' -Value 0 `
                                -Description 'WDigest plaintext credential caching disabled'
            $fixed = -not $Global:WO.DryRun
        }
        if ($fixed) {
            Add-WOSecurityCheck -Name 'WDigest plaintext credentials disabled by this run' -State 'Pass' -Weight 2
        } else {
            Add-WOSecurityCheck -Name 'WDigest stores plaintext passwords in memory' -State 'Fail' -Weight 2 -Severity 'High' `
                                -Detail 'UseLogonCredential=1 lets credential dumpers read passwords in clear text.' `
                                -Remedy 'Set UseLogonCredential to 0 under HKLM\SYSTEM\CurrentControlSet\Control\SecurityProviders\WDigest.'
        }
    } else {
        Add-WOSecurityCheck -Name 'WDigest plaintext credential caching is off' -State 'Pass' -Weight 2
    }

    # --- LLMNR and NetBIOS (also covered by the DNS module) -----------------
    $llmnr = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' -Name 'EnableMulticast' -ErrorAction SilentlyContinue).EnableMulticast
    if ($llmnr -eq 0) {
        Add-WOSecurityCheck -Name 'LLMNR disabled' -State 'Pass' -Weight 1
    } else {
        Add-WOSecurityCheck -Name 'LLMNR is enabled' -State 'Warn' -Weight 1 -Severity 'Medium' `
                            -Detail 'LLMNR poisoning is the first step of most local network credential attacks.' `
                            -Remedy 'The DNS module disables this; run it, or set EnableMulticast=0.'
    }

    # --- Old TLS versions ---------------------------------------------------
    $weakTls = @()
    foreach ($proto in @('SSL 2.0', 'SSL 3.0', 'TLS 1.0', 'TLS 1.1')) {
        $key = "HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\$proto\Server"
        $enabled = (Get-ItemProperty $key -Name 'Enabled' -ErrorAction SilentlyContinue).Enabled
        if ($null -eq $enabled) { $weakTls += $proto }   # unset = OS default, generally on for TLS 1.0/1.1
        elseif ($enabled -ne 0) { $weakTls += $proto }
    }
    if ($weakTls.Count -ge 3) {
        Add-WOSecurityCheck -Name 'Old TLS/SSL versions are not explicitly disabled' -State 'Warn' -Weight 1 -Severity 'Low' `
                            -Detail ($weakTls -join ', ') `
                            -Remedy 'Only relevant if this machine serves TLS. Disable per protocol under SCHANNEL\Protocols.'
    } else {
        Add-WOSecurityCheck -Name 'Old TLS/SSL versions disabled' -State 'Pass' -Weight 1
    }
}

function Test-WORemoteAccess {

    # --- RDP ---------------------------------------------------------------
    $deny = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' -ErrorAction SilentlyContinue).fDenyTSConnections
    if ($deny -eq 0) {
        $nla = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name 'UserAuthentication' -ErrorAction SilentlyContinue).UserAuthentication
        if ($nla -eq 1) {
            Add-WOSecurityCheck -Name 'Remote Desktop is enabled, with Network Level Authentication' -State 'Warn' -Weight 2 -Severity 'Low' `
                                -Detail 'Enabled deliberately in most cases; NLA is on, which is the important part.' `
                                -Remedy 'If you do not use RDP, turn it off in Settings > System > Remote Desktop.'
        } else {
            Add-WOSecurityCheck -Name 'Remote Desktop is enabled WITHOUT Network Level Authentication' -State 'Fail' -Weight 2 -Severity 'High' `
                                -Detail 'Without NLA, the logon screen is reachable before authentication.' `
                                -Remedy 'Enable NLA: set UserAuthentication to 1 under WinStations\RDP-Tcp, or tick "Require computers to use NLA".'
        }
    } else {
        Add-WOSecurityCheck -Name 'Remote Desktop is disabled' -State 'Pass' -Weight 2
    }

    # --- WinRM --------------------------------------------------------------
    $winrm = Get-Service -Name 'WinRM' -ErrorAction SilentlyContinue
    if ($winrm -and $winrm.Status -eq 'Running') {
        $listeners = @()
        try { $listeners = @(Get-ChildItem WSMan:\localhost\Listener -ErrorAction SilentlyContinue) } catch { }
        if ($listeners.Count) {
            Add-WOSecurityCheck -Name 'WinRM is listening for remote management' -State 'Warn' -Weight 1 -Severity 'Medium' `
                                -Detail "$($listeners.Count) listener(s) configured." `
                                -Remedy 'If you do not manage this machine remotely: Disable-PSRemoting -Force'
        } else {
            Add-WOSecurityCheck -Name 'WinRM service running but not listening' -State 'Pass' -Weight 1
        }
    } else {
        Add-WOSecurityCheck -Name 'WinRM is not listening' -State 'Pass' -Weight 1
    }

    # --- Shares -------------------------------------------------------------
    try {
        $shares = @(Get-SmbShare -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\w\$$|^ADMIN\$$|^IPC\$$|^print\$$' })
        if ($shares.Count) {
            $everyone = @()
            foreach ($s in $shares) {
                $acl = Get-SmbShareAccess -Name $s.Name -ErrorAction SilentlyContinue
                if ($acl | Where-Object { $_.AccountName -match 'Everyone|ANONYMOUS' -and $_.AccessRight -ne 'Read' }) {
                    $everyone += $s.Name
                }
            }
            if ($everyone.Count) {
                Add-WOSecurityCheck -Name 'Network shares grant write access to Everyone' -State 'Fail' -Weight 2 -Severity 'High' `
                                    -Detail ($everyone -join ', ') `
                                    -Remedy 'Restrict them: Get-SmbShareAccess <name>, then Revoke-SmbShareAccess for Everyone.'
            } else {
                Add-WOSecurityCheck -Name "$($shares.Count) network share(s), none open to Everyone for writing" -State 'Warn' -Weight 1 -Severity 'Low' `
                                    -Detail (($shares | ForEach-Object { $_.Name }) -join ', ')
            }
        } else {
            Add-WOSecurityCheck -Name 'No custom network shares' -State 'Pass' -Weight 1
        }
    } catch { }

    # --- Remote registry ----------------------------------------------------
    $rr = Get-Service -Name 'RemoteRegistry' -ErrorAction SilentlyContinue
    if ($rr -and $rr.StartType -ne 'Disabled') {
        Add-WOSecurityCheck -Name 'Remote Registry service is not disabled' -State 'Warn' -Weight 1 -Severity 'Medium' `
                            -Remedy 'sc config RemoteRegistry start=disabled'
    } else {
        Add-WOSecurityCheck -Name 'Remote Registry is disabled' -State 'Pass' -Weight 1
    }
}

function Test-WOAccounts {

    # --- Guest account ------------------------------------------------------
    try {
        $guest = Get-LocalUser -Name 'Guest' -ErrorAction SilentlyContinue
        if ($guest -and $guest.Enabled) {
            Add-WOSecurityCheck -Name 'The Guest account is enabled' -State 'Fail' -Weight 2 -Severity 'High' `
                                -Remedy 'Disable-LocalUser -Name Guest'
        } else {
            Add-WOSecurityCheck -Name 'The Guest account is disabled' -State 'Pass' -Weight 2
        }
    } catch { }

    # --- Accounts with no password -----------------------------------------
    try {
        $admins = @(Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue |
                    Where-Object { $_.ObjectClass -eq 'User' })
        $blank = @()
        foreach ($a in $admins) {
            $name = ($a.Name -split '\\')[-1]
            $u = Get-LocalUser -Name $name -ErrorAction SilentlyContinue
            if ($u -and $u.Enabled -and $u.PasswordRequired -eq $false) { $blank += $name }
        }
        if ($blank.Count) {
            Add-WOSecurityCheck -Name 'Administrator account(s) without a required password' -State 'Fail' -Weight 3 -Severity 'Critical' `
                                -Detail ($blank -join ', ') `
                                -Remedy 'Set a password for each of those accounts, or disable them.'
        } else {
            Add-WOSecurityCheck -Name 'All administrator accounts require a password' -State 'Pass' -Weight 3 `
                                -Detail "$($admins.Count) administrator account(s)"
        }
    } catch { }

    # --- Autologon with a plaintext password ---------------------------------
    $winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    $autoAdmin = (Get-ItemProperty $winlogon -Name 'AutoAdminLogon' -ErrorAction SilentlyContinue).AutoAdminLogon
    $defaultPw = (Get-ItemProperty $winlogon -Name 'DefaultPassword' -ErrorAction SilentlyContinue).DefaultPassword

    if ($defaultPw) {
        Add-WOSecurityCheck -Name 'A logon password is stored in the registry in clear text' -State 'Fail' -Weight 3 -Severity 'Critical' `
                            -Detail 'Winlogon\DefaultPassword is readable by any local administrator, and by anything running as one.' `
                            -Remedy 'Delete the DefaultPassword value. If you need automatic logon, configure it with Sysinternals Autologon, which encrypts the secret.'
    } elseif ($autoAdmin -eq 1) {
        Add-WOSecurityCheck -Name 'Automatic logon is enabled' -State 'Warn' -Weight 1 -Severity 'Medium' `
                            -Detail 'Anyone with physical access reaches the desktop without authenticating.' `
                            -Remedy 'Disable it unless this is a kiosk or media machine.'
    } else {
        Add-WOSecurityCheck -Name 'No automatic logon configured' -State 'Pass' -Weight 1
    }
}

function Test-WOBootIntegrity {

    # --- Secure Boot --------------------------------------------------------
    $sb = $null
    try { $sb = Confirm-SecureBootUEFI -ErrorAction Stop } catch { $sb = $null }
    if ($null -eq $sb) {
        Add-WOSecurityCheck -Name 'Secure Boot' -State 'NotApplicable' -Detail 'Legacy BIOS boot, or state unreadable.'
    } elseif ($sb) {
        Add-WOSecurityCheck -Name 'Secure Boot is enabled' -State 'Pass' -Weight 2
    } else {
        Add-WOSecurityCheck -Name 'Secure Boot is disabled' -State 'Fail' -Weight 2 -Severity 'Medium' `
                            -Detail 'Unsigned bootloaders and bootkits are not blocked.' `
                            -Remedy 'Enable Secure Boot in the UEFI firmware settings (the disk must use GPT).'
    }

    # --- TPM ----------------------------------------------------------------
    try {
        $tpm = Get-Tpm -ErrorAction Stop
        if ($tpm.TpmPresent -and $tpm.TpmReady) {
            Add-WOSecurityCheck -Name 'TPM present and ready' -State 'Pass' -Weight 1
        } elseif ($tpm.TpmPresent) {
            Add-WOSecurityCheck -Name 'TPM present but not ready' -State 'Warn' -Weight 1 -Severity 'Low' -Remedy 'Initialise it with tpm.msc.'
        } else {
            Add-WOSecurityCheck -Name 'No TPM' -State 'NotApplicable'
        }
    } catch {
        Add-WOSecurityCheck -Name 'TPM state could not be read' -State 'NotApplicable'
    }

    # --- Drive encryption ----------------------------------------------------
    #
    # Two mechanisms, and which one a machine has is decided by the edition.
    # Home has no BitLocker and no BitLocker cmdlets at all - Get-BitLockerVolume
    # simply is not there - so this check used to report "state could not be
    # read" on every Home machine in existence and score it as not applicable.
    # That is the wrong answer twice over: Home DOES encrypt the system drive,
    # through automatic Device Encryption, and whether it did so is exactly the
    # kind of thing an audit is for.
    #
    # Win32_EncryptableVolume is the layer underneath both and is present on
    # every edition, so it is the fallback rather than a shrug.
    $hasBitLocker = Test-WOPlatformSupports -Feature 'BitLocker'
    $mech = if ($hasBitLocker) { 'BitLocker' } else { 'Device Encryption' }
    $encState = $null      # $true = protected, $false = not, $null = unknown

    if ($hasBitLocker) {
        try {
            $sysVol = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
            $encState = ($sysVol.ProtectionStatus -eq 'On')

            if ($encState) {
                # A recovery key nobody has is the same as no recovery key
                $keyProtectors = @($sysVol.KeyProtector | Where-Object { $_.KeyProtectorType -eq 'RecoveryPassword' })
                if ($keyProtectors.Count -eq 0) {
                    Add-WOSecurityCheck -Name 'BitLocker has no recovery password protector' -State 'Fail' -Weight 2 -Severity 'High' `
                                        -Detail 'If the TPM state changes you will be locked out permanently.' `
                                        -Remedy 'Add one: Add-BitLockerKeyProtector -MountPoint C: -RecoveryPasswordProtector, then save it somewhere safe.'
                } else {
                    Add-WOSecurityCheck -Name 'BitLocker recovery password exists' -State 'Pass' -Weight 1 `
                                        -Detail 'Confirm you have a copy of it somewhere other than this machine.'
                }
            }
        } catch { }
    }

    if ($null -eq $encState) {
        try {
            $ev = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName 'Win32_EncryptableVolume' `
                                  -Filter ("DriveLetter='{0}'" -f $env:SystemDrive) -ErrorAction Stop | Select-Object -First 1
            if ($ev) { $encState = ([int]$ev.ProtectionStatus -eq 1) }
        } catch { }
    }

    if ($null -eq $encState) {
        Add-WOSecurityCheck -Name ("{0} state could not be read" -f $mech) -State 'NotApplicable'
    } elseif ($encState) {
        Add-WOSecurityCheck -Name ("{0} protects the system drive" -f $mech) -State 'Pass' -Weight 2
    } else {
        Add-WOSecurityCheck -Name 'The system drive is not encrypted' -State 'Warn' -Weight 2 -Severity 'Medium' `
                            -Detail 'Anyone with physical access can read the disk by booting from other media.' `
                            -Remedy $(if ($hasBitLocker) {
                                    'Turn on BitLocker: Control Panel > BitLocker Drive Encryption. Save the recovery key somewhere other than this machine.'
                                } else {
                                    'This edition has no BitLocker. Turn on Device Encryption instead: Settings > Privacy & security > Device encryption. It needs a Microsoft account, which is where the recovery key is stored.'
                                })
    }

    # --- Virtualisation-based security / Memory Integrity -------------------
    try {
        $dg = Get-CimInstance -Namespace 'root\Microsoft\Windows\DeviceGuard' -ClassName Win32_DeviceGuard -ErrorAction Stop
        $vbsRunning = ($dg.VirtualizationBasedSecurityStatus -eq 2)
        $hvciRunning = (@($dg.SecurityServicesRunning) -contains 2)

        if ($vbsRunning -and $hvciRunning) {
            Add-WOSecurityCheck -Name 'Memory Integrity (HVCI) is running' -State 'Pass' -Weight 2
        } elseif ($vbsRunning) {
            Add-WOSecurityCheck -Name 'VBS is on but Memory Integrity is not running' -State 'Warn' -Weight 2 -Severity 'Low' `
                                -Remedy 'Windows Security > Device security > Core isolation > Memory integrity. Incompatible drivers block it.'
        } else {
            Add-WOSecurityCheck -Name 'Virtualisation-based security is not running' -State 'Warn' -Weight 2 -Severity 'Low' `
                                -Detail 'HVCI blocks unsigned kernel drivers, which is how most modern rootkits load.' `
                                -Remedy 'Windows Security > Device security > Core isolation. Costs a few percent of performance in some games.'
        }
    } catch {
        Add-WOSecurityCheck -Name 'Device Guard state unavailable' -State 'NotApplicable'
    }

    # --- Kernel DMA protection ----------------------------------------------
    try {
        $dma = (Get-CimInstance -Namespace 'root\Microsoft\Windows\DeviceGuard' -ClassName Win32_DeviceGuard -ErrorAction SilentlyContinue)
        if ($dma -and $dma.PSObject.Properties.Name -contains 'AvailableSecurityProperties') {
            if (@($dma.AvailableSecurityProperties) -contains 6) {
                Add-WOSecurityCheck -Name 'Kernel DMA protection available' -State 'Pass' -Weight 1
            }
        }
    } catch { }
}

function Test-WOAutoRun {
    $explorerPolicy = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'
    $noDrive = (Get-ItemProperty $explorerPolicy -Name 'NoDriveTypeAutoRun' -ErrorAction SilentlyContinue).NoDriveTypeAutoRun

    # 0xFF (255) disables AutoRun on every drive type
    if ($noDrive -eq 255) {
        Add-WOSecurityCheck -Name 'AutoRun disabled for all drive types' -State 'Pass' -Weight 1
        return
    }

    if (Test-WOSecurityAutoFix) {
        Set-WORegistryValue -Path $explorerPolicy -Name 'NoDriveTypeAutoRun' -Value 255 -Description 'AutoRun disabled on all drive types'
        Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' -Name 'NoAutorun' -Value 1 -Description 'AutoRun command execution blocked'
        if (-not $Global:WO.DryRun) {
            Add-WOSecurityCheck -Name 'AutoRun disabled by this run' -State 'Pass' -Weight 1
            return
        }
    }

    Add-WOSecurityCheck -Name 'AutoRun is not fully disabled' -State 'Fail' -Weight 1 -Severity 'Medium' `
                        -Detail 'Removable media can still launch programs automatically.' `
                        -Remedy 'Set NoDriveTypeAutoRun to 255 under HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer.'
}

function Test-WOOfficeMacros {
    $officeInstalled = Test-Path 'HKLM:\SOFTWARE\Microsoft\Office'
    if (-not $officeInstalled) {
        Add-WOSecurityCheck -Name 'Microsoft Office macro policy' -State 'NotApplicable' -Detail 'Office is not installed.'
        return
    }

    $apps = @('Word', 'Excel', 'PowerPoint', 'Outlook', 'Access')
    $unblocked = @()

    # Read from every loaded user hive, not only HKCU.
    #
    # This tool runs elevated, so HKCU is the ADMINISTRATOR'S hive - which on
    # most machines is not the hive of the person who actually opens the
    # documents. Checking only HKCU reported the wrong answer in both
    # directions, while Set-WOUserRegistryValue was already writing to all of
    # them. A policy is only "enforced" here if it is enforced everywhere.
    foreach ($app in $apps) {
        $sub = "SOFTWARE\Policies\Microsoft\Office\16.0\$($app.ToLower())\security"
        foreach ($hive in (Get-WOUserRegistryValue -SubPath $sub -Name 'blockcontentexecutionfrominternet')) {
            if ($hive.Value -eq 1) { continue }
            $label = if ($hive.Hive -eq 'HKCU:') { $app } else { "$app [$($hive.Label)]" }
            if ($unblocked -notcontains $label) { $unblocked += $label }
        }
    }
    $blocked = ($unblocked.Count -eq 0)

    if ($blocked) {
        Add-WOSecurityCheck -Name 'Office blocks macros from the internet' -State 'Pass' -Weight 2
    } else {
        Add-WOSecurityCheck -Name 'Office does not block macros from internet files' -State 'Warn' -Weight 2 -Severity 'Medium' `
                            -Detail ("Not enforced for: " + ($unblocked -join ', ')) `
                            -Remedy 'Set blockcontentexecutionfrominternet=1 under HKCU\SOFTWARE\Policies\Microsoft\Office\16.0\<app>\security. Modern Office versions block them by default anyway.'
    }
}

function Test-WOCertificateStore {
    $expired = @()
    $suspicious = @()
    $now = Get-Date

    # A short list of roots that are legitimately present on Windows.
    $wellKnown = 'Microsoft|DigiCert|GlobalSign|Baltimore|VeriSign|Thawte|GeoTrust|Entrust|Sectigo|Comodo|USERTrust|ISRG|Let''s Encrypt|Go Daddy|Starfield|AAA Certificate|QuoVadis|SecureTrust|Certum|Symantec|Amazon|Google Trust|IdenTrust|COMODO|T-TeleSec|D-TRUST|Buypass|SSL\.com|Actalis|E-Tugra|TUBITAK|Hellenic|Staat der|Autoridad|Camerfirma|Chunghwa|emSign|GDCA|GTS|Hongkong|NetLock|OISTE|SwissSign|TeliaSonera|TrustCor|XRamp|Certigna|firmaprofesional|Security Communication|Sonera|VeriSign'

    try {
        Get-ChildItem 'Cert:\LocalMachine\Root' -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.NotAfter -lt $now) { $expired += $_.Subject }
            if ($_.Subject -notmatch $wellKnown -and $_.Issuer -eq $_.Subject) {
                $suspicious += ("{0} (expires {1})" -f $_.Subject, $_.NotAfter.ToString('yyyy-MM-dd'))
            }
        }
    } catch {
        Add-WOSecurityCheck -Name 'Certificate store could not be read' -State 'NotApplicable'
        return
    }

    if ($suspicious.Count -eq 0) {
        Add-WOSecurityCheck -Name 'No unrecognised trusted root certificates' -State 'Pass' -Weight 2
    } else {
        Add-WOSecurityCheck -Name "$($suspicious.Count) unrecognised trusted root certificate(s)" -State 'Warn' -Weight 2 -Severity 'Medium' `
                            -Detail (($suspicious | Select-Object -First 6) -join '; ') `
                            -Remedy 'Corporate proxies, antivirus HTTPS scanning and some developer tools install these legitimately. Anything you cannot account for can intercept all HTTPS traffic - review with certlm.msc.'
    }

    if ($expired.Count) {
        Write-WOLog ("{0} expired root certificate(s) still in the store (harmless but untidy)." -f $expired.Count) -Level DEBUG -Indent 1
    }
}

function Test-WOListeningPorts {
    $listeners = @()
    try {
        $listeners = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
                       Where-Object { $_.LocalAddress -in @('0.0.0.0', '::') })
    } catch { }

    if ($listeners.Count -eq 0) {
        Add-WOSecurityCheck -Name 'No TCP ports listening on all interfaces' -State 'Pass' -Weight 1
        return
    }

    $rows = @()
    foreach ($l in $listeners) {
        $procName = ''
        try { $procName = (Get-Process -Id $l.OwningProcess -ErrorAction SilentlyContinue).ProcessName } catch { }
        $rows += [pscustomobject]@{ Port = $l.LocalPort; Process = $procName; Pid = $l.OwningProcess }
    }
    $rows = @($rows | Sort-Object Port -Unique)

    Write-WOLog ("{0} TCP port(s) listening on all interfaces:" -f $rows.Count) -Level INFO -Indent 1
    foreach ($r in ($rows | Select-Object -First 15)) {
        Write-WOLog ("{0,6}  {1}" -f $r.Port, $r.Process) -Level INFO -Indent 2
    }

    # Ports that are notable when open to the world
    $notable = @{
        135  = 'RPC endpoint mapper'
        139  = 'NetBIOS session'
        445  = 'SMB file sharing'
        3389 = 'Remote Desktop'
        5985 = 'WinRM (HTTP)'
        5986 = 'WinRM (HTTPS)'
    }
    $open = @($rows | Where-Object { $notable.ContainsKey([int]$_.Port) })
    if ($open.Count) {
        $desc = ($open | ForEach-Object { "$($_.Port) ($($notable[[int]$_.Port]))" }) -join ', '
        Add-WOSecurityCheck -Name 'Sensitive services are listening on all interfaces' -State 'Warn' -Weight 1 -Severity 'Low' `
                            -Detail $desc `
                            -Remedy 'Normal on a home network behind a router. Make sure the firewall Public profile blocks them, and never expose these ports to the internet.'
    } else {
        Add-WOSecurityCheck -Name 'No sensitive ports listening on all interfaces' -State 'Pass' -Weight 1
    }
    $Global:WO.ListeningPorts = $rows
}
