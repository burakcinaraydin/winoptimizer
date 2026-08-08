# ============================================================================
#  60-Services.ps1  -  Services and startup
#  Conservative by design: 'Manual' is preferred over 'Disabled' wherever it
#  will do, so that an application which genuinely needs a service can still
#  have Windows start it on demand. Security, networking, audio, WMI and the
#  task scheduler are on the protected list and are never touched.
# ============================================================================

function Invoke-WOServices {
    Write-WOSection 'SERVICES AND STARTUP' 'Unnecessary background services and automatically starting programs'

    Invoke-WOAction -Name 'Setting optional services to Manual' -Key 'SvcOptional' -Category 'Services' -Script {
        Set-WOOptionalServices
    }

    Invoke-WOAction -Name 'Evaluating SysMain (Superfetch)' -Key 'SvcSysMain' -Category 'Services' -Script {
        Optimize-WOSysMain
    }

    # The old warning said searches get "noticeably slower", which understates it
    # to the point of being misleading: without the index, Start menu search
    # stops finding installed applications and settings, File Explorer falls back
    # to a slow literal file scan, and Outlook's search breaks outright. That is
    # lost functionality, not a slowdown, and the person agreeing to it should be
    # told which of the two they are agreeing to.
    Invoke-WOAction -Name 'Evaluating Windows Search indexing' -Key 'SvcWindowsSearch' -Category 'Services' -MinProfile 'Aggressive' `
        -AskUser -Warning 'This BREAKS search rather than slowing it: the Start menu stops finding apps and settings reliably, File Explorer falls back to a slow file-by-file scan, and Outlook search stops working. Only worth it on a machine where search is never used.' -Script {
        Set-WOServiceStartup -Name 'WSearch' -StartupType 'Disabled' -StopNow -Description 'Windows Search indexing'
        Add-WOTip 'Windows Search indexing was disabled. Start menu, File Explorer and Outlook search are now degraded or broken, not merely slower. Undo with -Rollback, or: sc config WSearch start=delayed-auto && net start WSearch'
    }

    Invoke-WOAction -Name 'Checking printing dependencies' -Key 'SvcPrint' -Category 'Services' -Script {
        Optimize-WOPrintServices
    }

    Invoke-WOAction -Name 'Evaluating Xbox and gaming services' -Key 'SvcXbox' -Category 'Services' -MinProfile 'Balanced' -Script {
        Optimize-WOXboxServices
    }

    Invoke-WOAction -Name 'Matching services to the hardware that is actually present' -Key 'SvcHardwareAware' -Category 'Services' -MinProfile 'Balanced' -Script {
        Set-WOHardwareAwareServices
    }

    Invoke-WOAction -Name 'Analysing startup programs' -Key 'SvcStartupImpact' -Category 'Services' -Script {
        Show-WOStartupImpact
    }

    Invoke-WOAction -Name 'Finding broken services and tasks' -Key 'SvcBrokenEntries' -Category 'Services' -Script {
        Test-WOBrokenServiceEntries
    }

    Invoke-WOAction -Name 'Disabling unnecessary scheduled tasks' -Key 'SvcBloatTasks' -Category 'Services' -MinProfile 'Balanced' -Script {
        Disable-WOBloatTasks
    }

    Invoke-WOAction -Name 'Tuning service start delays' -Key 'SvcStartupDelay' -Category 'Services' -MinProfile 'Balanced' -Script {
        Optimize-WOStartupDelay
    }
}

# ---------------------------------------------------------------------------

function Set-WOOptionalServices {
    <#
        Each entry: Name / Desc / Target / Min / Note
        Target 'Manual' does not stop the service; it only stops it starting
        automatically at boot.
    #>
    $services = @(
        @{ Name = 'Fax';                     Desc = 'Fax';                                       Target = 'Disabled'; Min = 'Safe' }
        @{ Name = 'RemoteRegistry';          Desc = 'Remote Registry (a security risk)';         Target = 'Disabled'; Min = 'Safe' }
        @{ Name = 'RemoteAccess';            Desc = 'Routing and Remote Access';                 Target = 'Disabled'; Min = 'Safe' }
        @{ Name = 'SharedAccess';            Desc = 'Internet Connection Sharing';               Target = 'Manual';   Min = 'Safe' }
        @{ Name = 'WalletService';           Desc = 'Wallet Service';                            Target = 'Manual';   Min = 'Safe' }
        @{ Name = 'RetailDemo';              Desc = 'Retail Demo mode';                          Target = 'Disabled'; Min = 'Safe' }
        @{ Name = 'MessagingService';        Desc = 'Text messaging';                            Target = 'Manual';   Min = 'Safe' }
        @{ Name = 'PhoneSvc';                Desc = 'Phone Service';                             Target = 'Manual';   Min = 'Safe' }
        @{ Name = 'TapiSrv';                 Desc = 'Telephony (TAPI)';                          Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'SCardSvr';                Desc = 'Smart Card';                                Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'ScDeviceEnum';            Desc = 'Smart Card Device Enumeration';             Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'SCPolicySvc';             Desc = 'Smart Card Removal Policy';                 Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'SEMgrSvc';                Desc = 'Payments and NFC/SE Manager';               Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'WbioSrvc';                Desc = 'Windows Biometric (if Hello is unused)';    Target = 'Manual';   Min = 'Aggressive' }
        @{ Name = 'AJRouter';                Desc = 'AllJoyn Router (IoT)';                      Target = 'Disabled'; Min = 'Safe' }
        @{ Name = 'wisvc';                   Desc = 'Windows Insider Program';                   Target = 'Manual';   Min = 'Safe' }
        @{ Name = 'icssvc';                  Desc = 'Mobile Hotspot';                            Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'WpcMonSvc';               Desc = 'Parental Controls';                         Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'SessionEnv';              Desc = 'Remote Desktop Configuration';              Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'TermService';             Desc = 'Remote Desktop Services';                   Target = 'Manual';   Min = 'Aggressive' }
        @{ Name = 'UmRdpService';            Desc = 'RDP User Mode Port Redirector';             Target = 'Manual';   Min = 'Aggressive' }
        @{ Name = 'lltdsvc';                 Desc = 'Link-Layer Topology Discovery';             Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'SSDPSRV';                 Desc = 'SSDP Discovery (UPnP)';                     Target = 'Manual';   Min = 'Aggressive'; Note = 'DLNA and media sharing may be affected' }
        @{ Name = 'upnphost';                Desc = 'UPnP Device Host';                          Target = 'Manual';   Min = 'Aggressive' }
        @{ Name = 'WerSvc';                  Desc = 'Windows Error Reporting';                   Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'PrintNotify';             Desc = 'Printer Extensions and Notifications';      Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'CDPUserSvc';              Desc = 'Connected Devices Platform (user)';         Target = 'Manual';   Min = 'Aggressive' }
        @{ Name = 'DsSvc';                   Desc = 'Data Sharing Service';                      Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'DevicePickerUserSvc';     Desc = 'Device Picker';                             Target = 'Manual';   Min = 'Aggressive' }
        @{ Name = 'PimIndexMaintenanceSvc';  Desc = 'Contact Data Indexing';                     Target = 'Manual';   Min = 'Aggressive' }
        @{ Name = 'OneSyncSvc';              Desc = 'Mail/Calendar/Contacts sync';               Target = 'Manual';   Min = 'Aggressive'; Note = 'skip if you use the Mail app' }
        @{ Name = 'BcastDVRUserService';     Desc = 'Broadcast DVR user service';                Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'shpamsvc';                Desc = 'Shared PC Account Manager';                 Target = 'Disabled'; Min = 'Balanced' }
        @{ Name = 'TabletInputService';      Desc = 'Touch Keyboard and Handwriting';            Target = 'Manual';   Min = 'Aggressive'; Note = 'skip if there is a touch screen' }
        @{ Name = 'WpnService';              Desc = 'Windows Push Notifications';                Target = 'Manual';   Min = 'Aggressive'; Note = 'notifications may stop arriving' }
        @{ Name = 'DiagTrack';               Desc = 'Telemetry';                                 Target = 'Disabled'; Min = 'Safe' }
        @{ Name = 'diagsvc';                 Desc = 'Diagnostic Execution Service';              Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'DusmSvc';                 Desc = 'Data Usage metering';                       Target = 'Manual';   Min = 'Aggressive' }
        @{ Name = 'edgeupdate';              Desc = 'Edge Update (runs on demand anyway)';       Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'MicrosoftEdgeElevationService'; Desc = 'Edge Elevation Service';              Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'gupdate';                 Desc = 'Google Update';                             Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'gupdatem';                Desc = 'Google Update (m)';                         Target = 'Manual';   Min = 'Balanced' }
        @{ Name = 'AdobeARMservice';         Desc = 'Adobe Acrobat Updater';                     Target = 'Manual';   Min = 'Balanced' }
    )

    # Never touched. A policy profile can add to this list but not remove from it.
    $protected = @(
        'WinDefend', 'SecurityHealthService', 'wscsvc', 'mpssvc', 'BFE', 'EventLog',
        'Dhcp', 'Dnscache', 'nsi', 'LanmanWorkstation', 'RpcSs', 'DcomLaunch',
        'Power', 'PlugPlay', 'Schedule', 'Winmgmt', 'CryptSvc', 'TrustedInstaller',
        'AudioSrv', 'Audiosrv', 'AudioEndpointBuilder', 'BITS', 'wuauserv', 'UserManager',
        'ProfSvc', 'Themes', 'Spooler', 'gpsvc', 'SamSs', 'LSM', 'NlaSvc', 'netprofm',
        'VSS', 'swprv', 'WdNisSvc', 'SgrmBroker'
    )
    $protected += @(Get-WOPolicyList -Section 'services' -Name 'protect')

    $changed = 0
    foreach ($s in $services) {
        if ($protected -contains $s.Name) { continue }

        # Policy profile may pin a service: "services": { "keep": ["SysMain"] }
        if ((Get-WOPolicyList -Section 'services' -Name 'keep') -contains $s.Name) {
            Write-WOLog ("{0}: kept by policy profile" -f $s.Name) -Level DEBUG -Indent 1
            continue
        }

        if (-not (Test-WOProfileAllows $s.Min)) {
            Write-WOLog ("{0}: needs the '{1}' profile, skipped" -f $s.Desc, $s.Min) -Level DEBUG -Indent 1
            continue
        }

        $svc = Get-Service -Name $s.Name -ErrorAction SilentlyContinue
        if (-not $svc) { continue }

        # If it is running and we only want Manual, do not stop it - just stop
        # it starting automatically. Active use is never interrupted.
        $stopNow = ($s.Target -eq 'Disabled')
        Set-WOServiceStartup -Name $s.Name -StartupType $s.Target -StopNow:$stopNow -Description $s.Desc
        if ($s.ContainsKey('Note')) { Write-WOLog ("   note: {0}" -f $s.Note) -Level DEBUG -Indent 2 }
        $changed++
    }

    Write-WOLog ("{0} services evaluated. Protected services were not touched." -f $changed) -Level INFO -Indent 1
    Add-WOTip "If a program stops working: open services.msc and set the relevant service back to Automatic, or use -Rollback."
}

function Optimize-WOSysMain {
    <#
        SysMain (formerly Superfetch):
        - On an HDD it HELPS: frequently used applications are preloaded.
        - On an SSD the benefit is marginal, and on some systems it causes
          sustained high disk usage.
        The decision follows the system drive's media type.
    #>
    $svc = Get-Service -Name 'SysMain' -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-WOLog 'SysMain service not present.' -Level DEBUG -Indent 1
        return
    }

    $sysLetter = $env:SystemDrive.TrimEnd(':')
    $sysVol = $null
    if ($Global:WO.DiskInventory) {
        $sysVol = $Global:WO.DiskInventory | Where-Object { $_.Letter -eq $sysLetter } | Select-Object -First 1
    }

    if (-not $sysVol) {
        Write-WOLog 'System drive type unknown; SysMain left alone.' -Level INFO -Indent 1
        return
    }

    $prefetch = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters'

    if ($sysVol.MediaType -match 'HDD') {
        if ($svc.StartType -ne 'Automatic') {
            Set-WOServiceStartup -Name 'SysMain' -StartupType 'Automatic' -Description 'SysMain (helpful on an HDD, re-enabled)'
        } else {
            Write-WOLog 'System drive is an HDD: SysMain left enabled (the correct behaviour).' -Level INFO -Indent 1
        }
        Set-WORegistryValue -Path $prefetch -Name 'EnablePrefetcher'  -Value 3 -Description 'Prefetcher: application + boot (HDD)'
        Set-WORegistryValue -Path $prefetch -Name 'EnableSuperfetch'  -Value 3 -Description 'Superfetch enabled (HDD)'
    }
    elseif ($sysVol.MediaType -match 'SSD|SCM') {
        if (Test-WOProfileAllows 'Aggressive') {
            # "Disable Superfetch on an SSD" is Windows 7 era advice that has
            # outlived the reason for it. Microsoft ships Windows 10 and 11 with
            # SysMain enabled on SSD systems deliberately - it still does memory
            # management work that has nothing to do with the drive - and there
            # is no published measurement showing a gain from turning it off.
            #
            # It stays available, because the one real symptom it addresses
            # (sustained 100% disk usage attributed to SysMain on a small number
            # of machines) is genuine. But it is a debatable change on a healthy
            # machine, so it is now asked for rather than assumed, and it is not
            # applied in silent mode, where Confirm-WOAction returns its default
            # of no.
            Write-WOLog 'SysMain on an SSD: Windows 11 leaves this on by default and there is no measured benefit to turning it off.' -Level WARN -Indent 1
            Write-WOLog 'It is worth disabling only if you see sustained high disk usage attributed to SysMain in Task Manager.' -Level WARN -Indent 1
            if (-not (Confirm-WOAction 'Disable SysMain anyway?')) {
                Write-WOLog 'SysMain left enabled.' -Level SKIP -Indent 1
                Set-WORegistryValue -Path $prefetch -Name 'EnablePrefetcher' -Value 3 -Description 'Prefetcher left at the default value'
                return
            }
            Set-WOServiceStartup -Name 'SysMain' -StartupType 'Disabled' -StopNow -Description 'SysMain (SSD, aggressive profile)'
            Set-WORegistryValue -Path $prefetch -Name 'EnablePrefetcher' -Value 0 -Description 'Prefetcher disabled (SSD)'
            Add-WOTip 'SysMain was disabled at your request. This is not a recommended default on Windows 11, even on an SSD - if application launches feel slower, put it back: sc config SysMain start=auto && net start SysMain'
        } else {
            Write-WOLog 'System drive is an SSD: SysMain left enabled (the Windows 11 default, and safe).' -Level INFO -Indent 1
            Write-WOLog 'Use -Mode Aggressive if you want it disabled.' -Level DEBUG -Indent 1
            Set-WORegistryValue -Path $prefetch -Name 'EnablePrefetcher' -Value 3 -Description 'Prefetcher left at the default value'
        }
    }
    else {
        Write-WOLog 'Drive type is ambiguous: SysMain left alone.' -Level INFO -Indent 1
    }
}

function Optimize-WOPrintServices {
    $printers = @(Get-Printer -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -notmatch 'Microsoft Print to PDF|Microsoft XPS Document Writer|OneNote|Fax'
        })

    if ($printers.Count -eq 0) {
        Write-WOLog 'No physical printer found.' -Level INFO -Indent 1
        if (Test-WOProfileAllows 'Aggressive') {
            Write-WOLog 'Setting the Print Spooler to Manual (reduces the PrintNightmare attack surface).' -Level INFO -Indent 1
            Set-WOServiceStartup -Name 'Spooler' -StartupType 'Manual' -Description 'Print Spooler'
            Add-WOTip 'If you add a printer later: sc config Spooler start=auto && net start Spooler'
        }
    } else {
        Write-WOLog ("{0} printer(s) installed: the Print Spooler is preserved." -f $printers.Count) -Level INFO -Indent 1
    }
}

function Optimize-WOXboxServices {
    $gaming = $false
    $paths = @(
        "${env:ProgramFiles(x86)}\Steam",
        "$env:ProgramFiles\Epic Games"
    )
    foreach ($p in $paths) { if (Test-Path -LiteralPath $p) { $gaming = $true } }
    if (Get-Process -Name 'steam', 'EpicGamesLauncher' -ErrorAction SilentlyContinue) { $gaming = $true }

    if ($gaming -and -not (Test-WOProfileAllows 'Aggressive')) {
        Write-WOLog 'A gaming platform is installed: Xbox services are preserved.' -Level INFO -Indent 1
        return
    }

    $xbox = @(
        @{ Name = 'XblAuthManager'; Desc = 'Xbox Live Auth Manager' }
        @{ Name = 'XblGameSave';    Desc = 'Xbox Live Game Save' }
        @{ Name = 'XboxNetApiSvc';  Desc = 'Xbox Live Networking Service' }
        @{ Name = 'XboxGipSvc';     Desc = 'Xbox Accessory Management' }
    )
    foreach ($x in $xbox) {
        Set-WOServiceStartup -Name $x.Name -StartupType 'Manual' -Description $x.Desc
    }
    Write-WOLog 'Xbox services set to Manual (they start on demand when needed).' -Level INFO -Indent 1
}

function Set-WOHardwareAwareServices {
    <#
        There is no point running a service for hardware that does not exist.
        Every decision verifies the hardware first, and because the services
        are set to Manual rather than Disabled, plugging the hardware in later
        still works - Windows starts the service on demand.
    #>

    $decisions = @()

    # --- Bluetooth ---------------------------------------------------------
    if (-not (Test-WOHardware -Component 'Bluetooth')) {
        foreach ($s in @('bthserv', 'BTAGService', 'BthAvctpSvc', 'BluetoothUserService')) {
            if (Get-Service -Name $s -ErrorAction SilentlyContinue) {
                Set-WOServiceStartup -Name $s -StartupType 'Manual' -Description "No Bluetooth hardware: $s"
                $decisions += "no Bluetooth hardware -> $s set to Manual"
            }
        }
    } else {
        Write-WOLog 'Bluetooth hardware present: related services preserved.' -Level INFO -Indent 1
    }

    # --- Scanner / camera (WIA) --------------------------------------------
    if (-not (Test-WOHardware -Component 'Scanner') -and -not (Test-WOHardware -Component 'Webcam')) {
        if (Get-Service -Name 'stisvc' -ErrorAction SilentlyContinue) {
            Set-WOServiceStartup -Name 'stisvc' -StartupType 'Manual' -Description 'No scanner or camera: Windows Image Acquisition'
            $decisions += 'no scanner or camera -> stisvc set to Manual'
        }
    } else {
        Write-WOLog 'A camera or scanner is present: the WIA service is preserved.' -Level INFO -Indent 1
    }

    # --- Smart card ---------------------------------------------------------
    if (-not (Test-WOHardware -Component 'SmartCard')) {
        foreach ($s in @('SCardSvr', 'ScDeviceEnum', 'SCPolicySvc')) {
            if (Get-Service -Name $s -ErrorAction SilentlyContinue) {
                Set-WOServiceStartup -Name $s -StartupType 'Manual' -Description "No smart card reader: $s"
            }
        }
        $decisions += 'no smart card reader -> related services set to Manual'
    }

    # --- NFC / payments -----------------------------------------------------
    if (-not (Test-WOHardware -Component 'NFC')) {
        if (Get-Service -Name 'SEMgrSvc' -ErrorAction SilentlyContinue) {
            Set-WOServiceStartup -Name 'SEMgrSvc' -StartupType 'Manual' -Description 'No NFC: Payments and NFC/SE Manager'
            $decisions += 'no NFC -> SEMgrSvc set to Manual'
        }
    }

    # --- Touch screen / pen -------------------------------------------------
    if (-not (Test-WOHardware -Component 'Touch')) {
        if (Get-Service -Name 'TabletInputService' -ErrorAction SilentlyContinue) {
            Set-WOServiceStartup -Name 'TabletInputService' -StartupType 'Manual' -Description 'No touch input: Touch Keyboard and Handwriting'
            $decisions += 'no touch screen -> TabletInputService set to Manual'
        }
    } else {
        Write-WOLog 'A touch screen is present: the touch keyboard service is preserved.' -Level INFO -Indent 1
    }

    # --- Hyper-V ------------------------------------------------------------
    if (-not (Test-WOHardware -Component 'HyperV')) {
        $hvServices = @('HvHost', 'vmickvpexchange', 'vmicguestinterface', 'vmicshutdown',
                        'vmicheartbeat', 'vmicvmsession', 'vmicrdv', 'vmictimesync', 'vmicvss')
        $n = 0
        foreach ($s in $hvServices) {
            if (Get-Service -Name $s -ErrorAction SilentlyContinue) {
                Set-WOServiceStartup -Name $s -StartupType 'Manual' -Description "Hyper-V not installed: $s"
                $n++
            }
        }
        if ($n) { $decisions += "Hyper-V not installed -> $n guest services set to Manual" }
    } else {
        Write-WOLog 'Hyper-V is installed: virtualisation services preserved.' -Level INFO -Indent 1
    }

    # --- Domain -------------------------------------------------------------
    if (-not (Test-WOHardware -Component 'Domain')) {
        foreach ($s in @('Netlogon', 'CscService', 'NcaSvc')) {
            if (Get-Service -Name $s -ErrorAction SilentlyContinue) {
                Set-WOServiceStartup -Name $s -StartupType 'Manual' -Description "Not domain-joined: $s"
            }
        }
        $decisions += 'not domain-joined -> Netlogon/Offline Files set to Manual'
    } else {
        Write-WOLog 'The computer is domain-joined: enterprise services preserved.' -Level INFO -Indent 1
    }

    # --- BitLocker ----------------------------------------------------------
    if (-not (Test-WOHardware -Component 'BitLocker')) {
        if (Get-Service -Name 'BDESVC' -ErrorAction SilentlyContinue) {
            Set-WOServiceStartup -Name 'BDESVC' -StartupType 'Manual' -Description 'BitLocker not in use: BDESVC'
        }
    } else {
        Write-WOLog 'BitLocker is active: the drive encryption service is preserved.' -Level INFO -Indent 1
    }

    # --- VPN ----------------------------------------------------------------
    if (Test-WOHardware -Component 'VPN') {
        Write-WOLog 'VPN software or a VPN connection was detected: network services left alone.' -Level INFO -Indent 1
        Add-WOTip 'A VPN was detected on this machine. DNS leak protection (disabling SMHNR) is particularly worthwhile for VPN users.'
    }

    # --- Always safe --------------------------------------------------------
    $always = @(
        @{ Name = 'TrkWks';                Desc = 'Distributed Link Tracking Client' }
        @{ Name = 'PeerDistSvc';           Desc = 'BranchCache' }
        @{ Name = 'QWAVE';                 Desc = 'Quality Windows Audio Video Experience' }
        @{ Name = 'WFDSConMgrSvc';         Desc = 'Wi-Fi Direct Services Connection Manager' }
        @{ Name = 'SharedRealitySvc';      Desc = 'Spatial Data Service (mixed reality)' }
        @{ Name = 'SpatialGraphFilter';    Desc = 'Spatial Graph Filter' }
        @{ Name = 'AarSvc';                Desc = 'Agent Activation Runtime' }
        @{ Name = 'MixedRealityOpenXRSvc'; Desc = 'Mixed Reality OpenXR' }
    )
    foreach ($a in $always) {
        if (Get-Service -Name $a.Name -ErrorAction SilentlyContinue) {
            Set-WOServiceStartup -Name $a.Name -StartupType 'Manual' -Description $a.Desc
        }
    }

    if ($decisions.Count) {
        Write-WOLog 'Hardware-based decisions:' -Level INFO -Indent 1
        foreach ($d in $decisions) { Write-WOLog $d -Level INFO -Indent 2 }
    }
}

function Show-WOStartupImpact {
    $items = if ($Global:WO.StartupItems) { $Global:WO.StartupItems } else { Get-WOStartupItems }

    if ($items.Count -eq 0) {
        Write-WOLog 'No registered startup programs.' -Level INFO -Indent 1
        return
    }

    Write-WOLog ("{0} startup entries:" -f $items.Count) -Level INFO -Indent 1
    foreach ($i in ($items | Select-Object -First 25)) {
        $src = if ($i.Source -match 'HKLM') { 'System' } elseif ($i.Source -match 'HKCU') { 'User' } else { 'Folder' }
        $cmd = "$($i.Command)"
        if ($cmd.Length -gt 70) { $cmd = $cmd.Substring(0, 67) + '...' }
        Write-WOLog ("[{0,-6}] {1,-28} {2}" -f $src, $i.Name, $cmd) -Level INFO -Indent 2
    }

    if ($items.Count -gt 8) {
        Add-WOTip "There are $($items.Count) startup entries. Task Manager > Startup lets you disable the ones you do not need."
    }

    # Windows' own record of which entries the user already turned off, read
    # from every loaded hive. Under elevation HKCU is the administrator's, and
    # the entries someone disabled in Task Manager are in their own hive.
    try {
        $disabledCount = 0
        foreach ($root in (Get-WOUserHiveRoots)) {
            $key = "$root\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
            if (-not (Test-Path -LiteralPath $key)) { continue }
            $p = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
            if (-not $p) { continue }
            $disabledCount += @($p.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' -and $_.Value -is [byte[]] -and $_.Value[0] -ne 2 }).Count
        }
        if ($disabledCount) {
            Write-WOLog ("{0} startup entries are already disabled by the user." -f $disabledCount) -Level INFO -Indent 1
        }
    } catch { }
}

function Test-WOBrokenServiceEntries {
    <#
        Services and tasks whose executable no longer exists. They fail at
        every boot, fill the event log and slow startup down for nothing.
    #>
    $brokenServices = @()
    try {
        Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
            Where-Object { $_.StartMode -in @('Auto', 'Automatic') -and $_.PathName } |
            ForEach-Object {
                # Extract the executable from a possibly quoted command line
                $path = $_.PathName
                if ($path -match '^"([^"]+)"') { $exe = $Matches[1] }
                elseif ($path -match '^(\S+\.exe)') { $exe = $Matches[1] }
                else { return }

                $exe = [Environment]::ExpandEnvironmentVariables($exe)
                if (-not (Test-Path -LiteralPath $exe)) {
                    $brokenServices += [pscustomobject]@{ Name = $_.Name; Display = $_.DisplayName; Path = $exe }
                }
            }
    } catch { }

    if ($brokenServices.Count) {
        Write-WOLog ("{0} automatic service(s) point at a program that no longer exists:" -f $brokenServices.Count) -Level WARN -Indent 1
        foreach ($b in ($brokenServices | Select-Object -First 8)) {
            Write-WOLog ("{0,-28} -> {1}" -f $b.Name, $b.Path) -Level INFO -Indent 2
        }
        Add-WOFinding -Title "$($brokenServices.Count) automatic service(s) with a missing executable" -Severity 'Low' -Category 'Services' `
                      -Detail (($brokenServices | ForEach-Object { $_.Name }) -join ', ') `
                      -Remedy 'Left over from uninstalled software. Set them to Disabled, or remove them with: sc delete <name>'
    } else {
        Write-WOLog 'Every automatic service points at a program that exists.' -Level OK -Indent 1
    }

    # Broken scheduled tasks
    $brokenTasks = @()
    try {
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.State -ne 'Disabled' } | ForEach-Object {
            $task = $_
            foreach ($action in @($task.Actions)) {
                if ($action.Execute) {
                    $exe = [Environment]::ExpandEnvironmentVariables($action.Execute).Trim('"')
                    if ($exe -notmatch '[\\/]') { continue }   # bare command names resolve via PATH
                    if (-not (Test-Path -LiteralPath $exe)) {
                        $brokenTasks += "$($task.TaskPath)$($task.TaskName)"
                        break
                    }
                }
            }
        }
    } catch { }

    if ($brokenTasks.Count) {
        Write-WOLog ("{0} scheduled task(s) reference a missing program." -f $brokenTasks.Count) -Level WARN -Indent 1
        foreach ($t in ($brokenTasks | Select-Object -First 8)) { Write-WOLog $t -Level INFO -Indent 2 }
        Add-WOFinding -Title "$($brokenTasks.Count) scheduled task(s) reference a missing program" -Severity 'Low' -Category 'Services' `
                      -Detail (($brokenTasks | Select-Object -First 10) -join ', ') `
                      -Remedy 'Delete them in Task Scheduler; they can only ever fail.'
    }
}

function Disable-WOBloatTasks {
    $tasks = @(
        @{ Path = '\';                                         Name = 'OneDrive Standalone Update Task-S-1-5-21'; Desc = 'OneDrive update' }
        @{ Path = '\Microsoft\Windows\Registry\';              Name = 'RegIdleBackup';                            Desc = 'Registry idle backup' }
        @{ Path = '\Microsoft\Windows\Speech\';                Name = 'SpeechModelDownloadTask';                  Desc = 'Speech model download' }
        @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'AitAgent';                                Desc = 'AIT agent' }
        @{ Path = '\Microsoft\Windows\Windows Media Sharing\'; Name = 'UpdateLibrary';                            Desc = 'Media library update' }
        @{ Path = '\Microsoft\Windows\Location\';              Name = 'Notifications';                            Desc = 'Location notifications' }
        @{ Path = '\Microsoft\Windows\Location\';              Name = 'WindowsActionDialog';                      Desc = 'Location action dialog' }
        @{ Path = '\Microsoft\Windows\RetailDemo\';            Name = 'CleanupOfflineContent';                    Desc = 'Retail demo content' }
        @{ Path = '\Microsoft\Windows\Subscription\';          Name = 'EnableLicenseAcquisition';                 Desc = 'Subscription licence acquisition' }
        @{ Path = '\Microsoft\Windows\PushToInstall\';         Name = 'Registration';                             Desc = 'Remote app installation' }
        @{ Path = '\Microsoft\Windows\PushToInstall\';         Name = 'LoginCheck';                               Desc = 'PushToInstall logon check' }
        @{ Path = '\Microsoft\Windows\Clip\';                  Name = 'License Validation';                       Desc = 'CLIP licence validation' }
    )
    foreach ($t in $tasks) {
        Disable-WOScheduledTask -TaskPath $t.Path -TaskName $t.Name -Description $t.Desc
    }
}

function Optimize-WOStartupDelay {
    # Windows delays startup applications by about 10 seconds after logon.
    # On a fast SSD that delay can safely be removed.
    $sysLetter = $env:SystemDrive.TrimEnd(':')
    $sysVol = $null
    if ($Global:WO.DiskInventory) {
        $sysVol = $Global:WO.DiskInventory | Where-Object { $_.Letter -eq $sysLetter } | Select-Object -First 1
    }

    if ($sysVol -and $sysVol.MediaType -match 'SSD|SCM') {
        Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Serialize' -Name 'StartupDelayInMSec' -Value 0 -Description 'Startup application delay removed (SSD)'
    } else {
        Write-WOLog 'HDD or unknown drive: the startup delay was preserved (the desktop becomes usable sooner).' -Level INFO -Indent 1
    }

    # Shutdown timeouts - makes shutting down quicker
    Set-WORegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control' -Name 'WaitToKillServiceTimeout' -Value '5000' -Type String -Description 'Service shutdown timeout: 5 s'
    Set-WOUserRegistryValue -SubPath 'Control Panel\Desktop' -Name 'WaitToKillAppTimeout' -Value '5000' -Type String -Description 'Application shutdown timeout: 5 s'
    Set-WOUserRegistryValue -SubPath 'Control Panel\Desktop' -Name 'HungAppTimeout' -Value '4000' -Type String -Description 'Unresponsive application threshold: 4 s'
}
