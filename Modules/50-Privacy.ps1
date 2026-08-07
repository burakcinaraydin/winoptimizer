# ============================================================================
#  50-Privacy.ps1  -  Telemetry, diagnostic data and privacy
#  Every change is journalled and exported to .reg; -Rollback reverses them,
#  including the policy values that did not exist before this tool wrote them.
# ============================================================================

function Invoke-WOPrivacy {
    Write-WOSection 'PRIVACY AND TELEMETRY' 'Diagnostic data collection, advertising ID, suggested content and tracking tasks'

    Invoke-WOAction -Name 'Lowering the diagnostic data (telemetry) level' -Key 'PrivTelemetryLevel' -Category 'Privacy' -Script {
        Set-WOTelemetryLevel
    }

    Invoke-WOAction -Name 'Disabling telemetry services' -Key 'PrivTelemetryServices' -Category 'Privacy' -Script {
        Disable-WOTelemetryServices
    }

    Invoke-WOAction -Name 'Disabling telemetry scheduled tasks' -Key 'PrivTelemetryTasks' -Category 'Privacy' -Script {
        Disable-WOTelemetryTasks
    }

    Invoke-WOAction -Name 'Turning off the advertising ID and personalised ads' -Key 'PrivAdvertisingId' -Category 'Privacy' -Script {
        Disable-WOAdvertisingId
    }

    # Spotlight, suggested apps and lock screen advertising are the consumer
    # experience that LTSC and Server exist in order not to have. Writing the
    # ContentDeliveryManager values there succeeds and achieves nothing, and
    # then the summary claims a change that cannot be observed.
    Invoke-WOAction -Name 'Turning off suggested content, tips and lock screen ads' -Key 'PrivConsumerFeatures' -Category 'Privacy' `
        -Surface 'ConsumerFeatures' -Script {
        Disable-WOConsumerFeatures
    }

    Invoke-WOAction -Name 'Turning off activity history and the timeline' -Key 'PrivActivityHistory' -Category 'Privacy' -Script {
        Disable-WOActivityHistory
    }

    Invoke-WOAction -Name 'Turning off typing, inking and speech personalisation' -Key 'PrivInputPersonalisation' -Category 'Privacy' -Script {
        Disable-WOInputPersonalization
    }

    Invoke-WOAction -Name 'Turning off Bing/web results and Cortana in search' -Key 'PrivWebSearch' -Category 'Privacy' -Script {
        Disable-WOWebSearch
    }

    Invoke-WOAction -Name 'Turning off Windows Error Reporting uploads' -Key 'PrivErrorReporting' -Category 'Privacy' -MinProfile 'Balanced' -Script {
        Disable-WOErrorReporting
    }

    Invoke-WOAction -Name 'Turning off the Customer Experience Improvement Program' -Key 'PrivCeip' -Category 'Privacy' -Script {
        Disable-WOCeip
    }

    Invoke-WOAction -Name 'Turning off Delivery Optimization peer sharing' -Key 'PrivPeerDelivery' -Category 'Privacy' -Script {
        Disable-WOPeerDelivery
    }

    Invoke-WOAction -Name 'Turning off Wi-Fi Sense and network sharing' -Key 'PrivWifiSense' -Category 'Privacy' -Script {
        Disable-WOWifiSense
    }

    Invoke-WOAction -Name 'Applying Microsoft Edge telemetry policies' -Key 'PrivEdge' -Category 'Privacy' -Script {
        Disable-WOEdgeTelemetry
    }

    # --- The AI surface ------------------------------------------------------
    # One step used to cover Copilot, Recall, Click to Do and Widgets together,
    # which meant a policy profile could only accept or refuse all four, and the
    # summary reported "done" on an LTSC machine that has none of them.
    #
    # The order matters and is not alphabetical: Recall is switched off BEFORE
    # its stored snapshots are deleted, or the deletion races a service that is
    # still writing new ones.
    Invoke-WOAction -Name 'Turning off Windows Recall and Click to Do' -Key 'PrivRecall' -Category 'Privacy' `
        -Surface 'Recall' -MinProfile 'Balanced' -Script {
        Disable-WORecall
    }

    Invoke-WOAction -Name 'Deleting the snapshots Recall has already taken' -Key 'PrivRecallData' -Category 'Privacy' `
        -Surface 'RecallData' -MinProfile 'Balanced' -AskUser `
        -Warning 'Recall stores screenshots of everything that has been on screen, plus the text extracted from them, in a database per user. Turning Recall off stops it taking more; it does NOT delete what it already has. This step deletes that store permanently - it is not covered by -Rollback and not covered by the restore point.' -Script {
        Clear-WORecallData
    }

    Invoke-WOAction -Name 'Turning off Windows Copilot' -Key 'PrivCopilot' -Category 'Privacy' `
        -Surface 'Copilot' -MinProfile 'Balanced' -Script {
        Disable-WOCopilot
    }

    Invoke-WOAction -Name 'Turning off Widgets and the news feed' -Key 'PrivWidgets' -Category 'Privacy' `
        -Surface 'Widgets' -MinProfile 'Balanced' -Script {
        Disable-WOWidgets
    }

    Invoke-WOAction -Name 'Turning off OneDrive and sync advertising in Explorer' -Key 'PrivSyncAds' -Category 'Privacy' -MinProfile 'Balanced' -Script {
        Disable-WOSyncAds
    }

    Invoke-WOAction -Name 'Turning off third-party telemetry (NVIDIA/Office/browsers/dev tools)' -Key 'PrivThirdParty' -Category 'Privacy' -Script {
        Disable-WOThirdPartyTelemetry
    }

    Invoke-WOAction -Name 'Restricting background updater tasks' -Key 'PrivUpdaterTasks' -Category 'Privacy' -MinProfile 'Balanced' -Script {
        Disable-WOUpdaterTasks
    }

    Invoke-WOAction -Name 'Turning off location tracking' -Key 'PrivLocation' -Category 'Privacy' -MinProfile 'Aggressive' `
        -AskUser -Warning 'This also disables Find My Device: a lost or stolen laptop can no longer be located or remotely locked. Weather and Maps stop working too. On a portable machine, think about that trade before agreeing.' -Script {
        Disable-WOLocationTracking
    }

    Invoke-WOAction -Name 'Restricting background app access' -Key 'PrivBackgroundApps' -Category 'Privacy' -MinProfile 'Aggressive' `
        -AskUser -Warning 'Notifications from some apps may be delayed.' -Script {
        Disable-WOBackgroundApps
    }

    if ($Global:WO.BlockTelemetryDomains) {
        Invoke-WOAction -Name 'Blocking telemetry domains in the hosts file' -Key 'PrivHostsBlock' -Category 'Privacy' -Script {
            Add-WOHostsBlock
        }
    }
}

# ---------------------------------------------------------------------------

function Set-WOTelemetryLevel {
    # 0 = Security (only fully honoured on Enterprise/Education), 1 = Basic
    $level = if (Test-WOProfileAllows 'Balanced') { 0 } else { 1 }

    $dc = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'
    Set-WORegistryValue -Path $dc -Name 'AllowTelemetry' -Value $level -Description "Telemetry level = $level"
    Set-WORegistryValue -Path $dc -Name 'MaxTelemetryAllowed' -Value $level -Description 'Maximum permitted telemetry level'
    Set-WORegistryValue -Path $dc -Name 'DoNotShowFeedbackNotifications' -Value 1 -Description 'Feedback notifications disabled'
    Set-WORegistryValue -Path $dc -Name 'LimitEnhancedDiagnosticDataWindowsAnalytics' -Value 0 -Description 'Enhanced diagnostic data limited'
    Set-WORegistryValue -Path $dc -Name 'LimitDiagnosticLogCollection' -Value 1 -Description 'Diagnostic log collection limited'
    Set-WORegistryValue -Path $dc -Name 'LimitDumpCollection' -Value 1 -Description 'Crash dump collection by Microsoft limited'
    Set-WORegistryValue -Path $dc -Name 'DisableOneSettingsDownloads' -Value 1 -Description 'OneSettings downloads disabled'
    Set-WORegistryValue -Path $dc -Name 'DisableTelemetryOptInSettingsUx' -Value 1 -Description 'Telemetry opt-in prompt hidden'
    Set-WORegistryValue -Path $dc -Name 'AllowDeviceNameInTelemetry' -Value 0 -Description 'Device name excluded from telemetry'

    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' -Name 'AllowTelemetry' -Value $level -Description 'Telemetry (secondary key)'

    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Diagnostics\DiagTrack' -Name 'DiagTrackAuthorization' -Value 0 -Description 'DiagTrack authorisation removed'

    $appCompat = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat'
    Set-WORegistryValue -Path $appCompat -Name 'AITEnable' -Value 0 -Description 'Application Impact Telemetry disabled'
    Set-WORegistryValue -Path $appCompat -Name 'DisableInventory' -Value 1 -Description 'Application inventory collection disabled'
    Set-WORegistryValue -Path $appCompat -Name 'DisableUAR' -Value 1 -Description 'User Accessibility Reporting disabled'
    Set-WORegistryValue -Path $appCompat -Name 'DisablePCA' -Value 1 -Description 'Program Compatibility Assistant monitoring disabled'

    if ($level -eq 0) {
        # This used to be an unconditional note claiming level 0 is only honoured
        # on Enterprise and Education - printed verbatim on an Enterprise LTSC
        # machine, where it is both wrong and needlessly discouraging about a
        # change that had in fact worked exactly as intended. It is now decided
        # from EditionID, and the IoT Enterprise and LTSC editions - which the
        # old wording did not mention at all - are on the right side of it.
        if (Test-WOEditionHonoursSecurityTelemetry) {
            Write-WOLog ("Telemetry set to 'Security' (0), fully honoured on this edition ({0})." -f (Get-WOWindowsEdition)) -Level INFO -Indent 1
        } else {
            $ed = Get-WOWindowsEdition
            Add-WOTip ("Telemetry was set to `"Security`" (0), but this edition ({0}) treats level 0 the same as `"Basic`". The setting is applied and reversible; only Enterprise, Education, IoT Enterprise and LTSC editions honour level 0 fully." -f $(if ($ed) { $ed } else { 'Home/Pro' }))
        }
    }

    # ETW autologger traces
    foreach ($al in @('AutoLogger-Diagtrack-Listener', 'SQMLogger', 'Diagtrack-Listener')) {
        $p = "HKLM:\SYSTEM\CurrentControlSet\Control\WMI\Autologger\$al"
        if (Test-Path $p) {
            Set-WORegistryValue -Path $p -Name 'Start' -Value 0 -Description "ETW trace disabled: $al"
        }
    }
}

function Disable-WOTelemetryServices {
    $services = @(
        @{ Name = 'DiagTrack';                                 Desc = 'Connected User Experiences and Telemetry' }
        @{ Name = 'dmwappushservice';                          Desc = 'WAP Push routing (a telemetry channel)' }
        @{ Name = 'diagnosticshub.standardcollector.service';  Desc = 'Microsoft Diagnostics Hub collector' }
        @{ Name = 'DPS';                                       Desc = 'Diagnostic Policy Service';  MinProfile = 'Aggressive' }
        @{ Name = 'WdiServiceHost';                            Desc = 'Diagnostic Service Host';    MinProfile = 'Aggressive' }
        @{ Name = 'WdiSystemHost';                             Desc = 'Diagnostic System Host';     MinProfile = 'Aggressive' }
        @{ Name = 'RetailDemo';                                Desc = 'Retail Demo service' }
        @{ Name = 'WMPNetworkSvc';                             Desc = 'Windows Media Player network sharing' }
        @{ Name = 'MapsBroker';                                Desc = 'Downloaded Maps Manager';    MinProfile = 'Balanced' }
        @{ Name = 'lfsvc';                                     Desc = 'Geolocation service';        MinProfile = 'Aggressive' }
        @{ Name = 'PcaSvc';                                    Desc = 'Program Compatibility Assistant'; MinProfile = 'Aggressive' }
    )

    foreach ($s in $services) {
        $min = if ($s.ContainsKey('MinProfile')) { $s.MinProfile } else { 'Safe' }
        if (-not (Test-WOProfileAllows $min)) {
            Write-WOLog ("{0}: needs the '{1}' profile, skipped" -f $s.Desc, $min) -Level DEBUG -Indent 1
            continue
        }
        Set-WOServiceStartup -Name $s.Name -StartupType 'Disabled' -StopNow -Description $s.Desc
    }
}

function Disable-WOTelemetryTasks {
    $tasks = @(
        @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'Microsoft Compatibility Appraiser';   Desc = 'Compatibility Appraiser' }
        @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'ProgramDataUpdater';                  Desc = 'Program data updater' }
        @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'StartupAppTask';                      Desc = 'Startup app monitor' }
        @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'PcaPatchDbTask';                      Desc = 'PCA patch database' }
        @{ Path = '\Microsoft\Windows\Application Experience\'; Name = 'MareBackup';                          Desc = 'MARE backup' }
        @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'Consolidator';       Desc = 'CEIP consolidator' }
        @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'UsbCeip';            Desc = 'USB CEIP' }
        @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'KernelCeipTask';     Desc = 'Kernel CEIP' }
        @{ Path = '\Microsoft\Windows\Customer Experience Improvement Program\'; Name = 'BthSQM';             Desc = 'Bluetooth CEIP' }
        @{ Path = '\Microsoft\Windows\Autochk\';                Name = 'Proxy';                               Desc = 'Autochk telemetry proxy' }
        @{ Path = '\Microsoft\Windows\DiskDiagnostic\';         Name = 'Microsoft-Windows-DiskDiagnosticDataCollector'; Desc = 'Disk diagnostic data collector' }
        @{ Path = '\Microsoft\Windows\Feedback\Siuf\';          Name = 'DmClient';                            Desc = 'Feedback client' }
        @{ Path = '\Microsoft\Windows\Feedback\Siuf\';          Name = 'DmClientOnScenarioDownload';          Desc = 'Feedback scenario downloader' }
        @{ Path = '\Microsoft\Windows\CloudExperienceHost\';    Name = 'CreateObjectTask';                    Desc = 'Cloud experience object' }
        @{ Path = '\Microsoft\Windows\Maintenance\';            Name = 'WinSAT';                              Desc = 'System assessment tool' }
        @{ Path = '\Microsoft\Windows\Power Efficiency Diagnostics\'; Name = 'AnalyzeSystem';                 Desc = 'Power efficiency analysis' }
        @{ Path = '\Microsoft\Windows\Shell\';                  Name = 'FamilySafetyMonitor';                 Desc = 'Family safety monitor' }
        @{ Path = '\Microsoft\Windows\Shell\';                  Name = 'FamilySafetyRefreshTask';             Desc = 'Family safety refresh' }
        @{ Path = '\Microsoft\Office\';                         Name = 'OfficeTelemetryAgentLogOn2016';       Desc = 'Office telemetry (logon)' }
        @{ Path = '\Microsoft\Office\';                         Name = 'OfficeTelemetryAgentFallBack2016';    Desc = 'Office telemetry (fallback)' }
        @{ Path = '\Microsoft\Office\';                         Name = 'Office ClickToRun Service Monitor';   Desc = 'Office C2R monitor' }
    )

    # NOTE: \Microsoft\Windows\Windows Error Reporting\QueueReporting is NOT in
    # this list. Error reporting upload is handled as a policy setting instead,
    # and this tool does not interfere with crash record handling.

    foreach ($t in $tasks) {
        Disable-WOScheduledTask -TaskPath $t.Path -TaskName $t.Name -Description $t.Desc
    }
    Write-WOLog ("{0} telemetry tasks checked." -f $tasks.Count) -Level INFO -Indent 1
}

function Disable-WOAdvertisingId {
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' -Name 'DisabledByGroupPolicy' -Value 1 -Description 'Advertising ID disabled by policy'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' -Name 'Enabled' -Value 0 -Description 'Advertising ID disabled'

    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Privacy' -Name 'TailoredExperiencesWithDiagnosticDataEnabled' -Value 0 -Description 'Tailored experiences disabled'
    Set-WOUserRegistryValue -SubPath 'Control Panel\International\User Profile' -Name 'HttpAcceptLanguageOptOut' -Value 1 -Description 'Language list sharing disabled'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Siuf\Rules' -Name 'NumberOfSIUFInPeriod' -Value 0 -Description 'Feedback frequency: never'

    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'Start_TrackProgs' -Value 0 -Description 'App launch tracking disabled'
}

function Disable-WOConsumerFeatures {
    $cc = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent'
    Set-WORegistryValue -Path $cc -Name 'DisableWindowsConsumerFeatures' -Value 1 -Description 'Automatic app suggestions and installs disabled'
    Set-WORegistryValue -Path $cc -Name 'DisableSoftLanding' -Value 1 -Description 'Windows tips disabled'
    Set-WORegistryValue -Path $cc -Name 'DisableWindowsSpotlightFeatures' -Value 1 -Description 'Windows Spotlight disabled'
    Set-WORegistryValue -Path $cc -Name 'DisableThirdPartySuggestions' -Value 1 -Description 'Third-party suggestions disabled'
    Set-WORegistryValue -Path $cc -Name 'DisableCloudOptimizedContent' -Value 1 -Description 'Cloud-optimised content disabled'
    Set-WORegistryValue -Path $cc -Name 'DisableConsumerAccountStateContent' -Value 1 -Description 'Account state advertising disabled'

    $cdm = 'SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    $cdmValues = @{
        'ContentDeliveryAllowed'           = 0
        'FeatureManagementEnabled'         = 0
        'OemPreInstalledAppsEnabled'       = 0
        'PreInstalledAppsEnabled'          = 0
        'PreInstalledAppsEverEnabled'      = 0
        'SilentInstalledAppsEnabled'       = 0
        'SoftLandingEnabled'               = 0
        'SystemPaneSuggestionsEnabled'     = 0
        'SubscribedContentEnabled'         = 0
        'RotatingLockScreenEnabled'        = 0
        'RotatingLockScreenOverlayEnabled' = 0
        # Individual suggestion slots
        'SubscribedContent-310093Enabled'   = 0   # Settings app suggestions
        'SubscribedContent-338387Enabled'   = 0   # Lock screen tips
        'SubscribedContent-338388Enabled'   = 0   # Start menu suggestions
        'SubscribedContent-338389Enabled'   = 0   # Tips and suggestions
        'SubscribedContent-338393Enabled'   = 0   # Suggested content in Settings
        'SubscribedContent-353694Enabled'   = 0
        'SubscribedContent-353696Enabled'   = 0
        'SubscribedContent-353698Enabled'   = 0   # Taskbar suggestions
        'SubscribedContent-88000326Enabled' = 0
    }
    foreach ($k in $cdmValues.Keys) {
        Set-WOUserRegistryValue -SubPath $cdm -Name $k -Value $cdmValues[$k] -Description "Content suggestion disabled: $k"
    }

    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager\Subscriptions' -Name 'Disabled' -Value 1 -Description 'Content subscriptions disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\PolicyManager\default\Start' -Name 'HideRecommendedSection' -Value 1 -Description 'Start menu "Recommended" section hidden'

    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\UserProfileEngagement' -Name 'ScoobeSystemSettingEnabled' -Value 0 -Description 'Post-update "finish setting up" screen disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Start' -Name 'ConfigureStartPins' -Value '{"pinnedList":[]}' -Type String -Description 'Start menu pin suggestions cleared'
}

function Disable-WOActivityHistory {
    $p = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
    Set-WORegistryValue -Path $p -Name 'EnableActivityFeed'        -Value 0 -Description 'Activity feed disabled'
    Set-WORegistryValue -Path $p -Name 'PublishUserActivities'     -Value 0 -Description 'Activity publishing disabled'
    Set-WORegistryValue -Path $p -Name 'UploadUserActivities'      -Value 0 -Description 'Activity upload to the cloud disabled'
    Set-WORegistryValue -Path $p -Name 'AllowClipboardHistory'     -Value 1 -Description 'Clipboard history kept, but local only'
    Set-WORegistryValue -Path $p -Name 'AllowCrossDeviceClipboard' -Value 0 -Description 'Cross-device clipboard sync disabled'
}

function Disable-WOInputPersonalization {
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\InputPersonalization' -Name 'RestrictImplicitInkCollection' -Value 1 -Description 'Ink data collection disabled'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\InputPersonalization' -Name 'RestrictImplicitTextCollection' -Value 1 -Description 'Typing data collection disabled'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\InputPersonalization\TrainedDataStore' -Name 'HarvestContacts' -Value 0 -Description 'Contact harvesting disabled'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Personalization\Settings' -Name 'AcceptedPrivacyPolicy' -Value 0 -Description 'Personalisation agreement declined'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Input\TIPC' -Name 'Enabled' -Value 0 -Description 'Text input telemetry disabled'

    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy' -Name 'HasAccepted' -Value 0 -Description 'Online speech recognition disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\InputPersonalization' -Name 'AllowInputPersonalization' -Value 0 -Description 'Input personalisation disabled by policy'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Speech' -Name 'AllowSpeechModelUpdate' -Value 0 -Description 'Speech model updates disabled'

    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\HandwritingErrorReports' -Name 'PreventHandwritingErrorReports' -Value 1 -Description 'Handwriting error reports disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\TabletPC' -Name 'PreventHandwritingDataSharing' -Value 1 -Description 'Handwriting data sharing disabled'
}

function Disable-WOWebSearch {
    $ws = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'
    Set-WORegistryValue -Path $ws -Name 'AllowCortana'              -Value 0 -Description 'Cortana disabled'
    Set-WORegistryValue -Path $ws -Name 'DisableWebSearch'          -Value 1 -Description 'Web results in search disabled'
    Set-WORegistryValue -Path $ws -Name 'ConnectedSearchUseWeb'     -Value 0 -Description 'Connected search disabled'
    Set-WORegistryValue -Path $ws -Name 'AllowSearchToUseLocation'  -Value 0 -Description 'Search location access disabled'
    Set-WORegistryValue -Path $ws -Name 'AllowCloudSearch'          -Value 0 -Description 'Cloud search disabled'
    Set-WORegistryValue -Path $ws -Name 'EnableDynamicContentInWSB' -Value 0 -Description 'Dynamic search box content disabled'

    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Search' -Name 'BingSearchEnabled'        -Value 0 -Description 'Bing search disabled'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Search' -Name 'CortanaConsent'           -Value 0 -Description 'Cortana consent withdrawn'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Search' -Name 'AllowSearchToUseLocation' -Value 0 -Description 'Search location disabled'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Policies\Microsoft\Windows\Explorer'     -Name 'DisableSearchBoxSuggestions' -Value 1 -Description 'Search box suggestions disabled'
}

function Disable-WOErrorReporting {
    <#
        This disables the UPLOAD of error reports to Microsoft. It does not
        touch any locally stored crash record - creating, keeping or deleting
        those is outside this tool's remit.
    #>
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' -Name 'Disabled' -Value 1 -Description 'Error report upload disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting' -Name 'Disabled' -Value 1 -Description 'Error report upload disabled by policy'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting' -Name 'DontSendAdditionalData' -Value 1 -Description 'Additional data upload disabled'
    Set-WOServiceStartup -Name 'WerSvc' -StartupType 'Manual' -Description 'Windows Error Reporting service'
    Write-WOLog 'Only the upload was disabled; local crash records are left exactly as they are.' -Level INFO -Indent 1
}

function Disable-WOCeip {
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\SQMClient\Windows' -Name 'CEIPEnable' -Value 0 -Description 'CEIP disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows' -Name 'CEIPEnable' -Value 0 -Description 'CEIP disabled by policy'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Messenger\Client' -Name 'CEIP' -Value 2 -Description 'Messenger CEIP disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\CurrentVersion\Software Protection Platform' -Name 'NoGenTicket' -Value 1 -Description 'KMS licensing notification disabled'
}

function Disable-WOPeerDelivery {
    # 0 = HTTP only, no peer-to-peer sharing
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' -Name 'DODownloadMode' -Value 0 -Description 'Updates are no longer redistributed to other machines'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config' -Name 'DODownloadMode' -Value 0 -Description 'DO download mode = HTTP only'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' -Name 'DOMaxCacheSize' -Value 5 -Description 'DO cache limited to 5%'
}

function Disable-WOWifiSense {
    $base = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\default\WiFi'
    Set-WORegistryValue -Path "$base\AllowWiFiHotSpotReporting" -Name 'Value' -Value 0 -Description 'Wi-Fi hotspot reporting disabled'
    Set-WORegistryValue -Path "$base\AllowAutoConnectToWiFiSenseHotspots" -Name 'Value' -Value 0 -Description 'Wi-Fi Sense auto-connect disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\WcmSvc\wifinetworkmanager\config' -Name 'AutoConnectAllowedOEM' -Value 0 -Description 'OEM auto-connect disabled'
}

function Disable-WOEdgeTelemetry {
    $edge = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    Set-WORegistryValue -Path $edge -Name 'MetricsReportingEnabled'          -Value 0 -Description 'Edge metrics reporting disabled'
    Set-WORegistryValue -Path $edge -Name 'SendSiteInfoToImproveServices'    -Value 0 -Description 'Edge site info sharing disabled'
    Set-WORegistryValue -Path $edge -Name 'PersonalizationReportingEnabled'  -Value 0 -Description 'Edge personalisation reporting disabled'
    Set-WORegistryValue -Path $edge -Name 'DiagnosticData'                   -Value 0 -Description 'Edge diagnostic data disabled'
    Set-WORegistryValue -Path $edge -Name 'UserFeedbackAllowed'              -Value 0 -Description 'Edge feedback disabled'
    Set-WORegistryValue -Path $edge -Name 'EdgeShoppingAssistantEnabled'     -Value 0 -Description 'Edge shopping assistant disabled'
    Set-WORegistryValue -Path $edge -Name 'ShowRecommendationsEnabled'       -Value 0 -Description 'Edge recommendations disabled'
    Set-WORegistryValue -Path $edge -Name 'SpotlightExperiencesAndRecommendationsEnabled' -Value 0 -Description 'Edge Spotlight disabled'
    Set-WORegistryValue -Path $edge -Name 'HubsSidebarEnabled'               -Value 0 -Description 'Edge sidebar disabled'
    Set-WORegistryValue -Path $edge -Name 'StartupBoostEnabled'              -Value 0 -Description 'Edge startup boost disabled'
    Set-WORegistryValue -Path $edge -Name 'BackgroundModeEnabled'            -Value 0 -Description 'Edge background mode disabled'

    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate' -Name 'UpdaterExperimentationAndConfigurationServiceControl' -Value 0 -Description 'Edge experimentation service disabled'
}

function Disable-WORecall {
    <#
        Windows Recall: the 24H2+ feature that screenshots the desktop every few
        seconds and keeps the images, plus text extracted from them by OCR, in a
        per-user store.

        Three layers, because one is not enough on its own:

          1. DisableAIDataAnalysis  - the documented policy. Stops snapshots.
          2. AllowRecallEnablement  - stops the feature being switched back on,
                                      including by the user in Settings.
          3. The optional feature   - the only thing that removes the components
                                      from the image. Aggressive profile only,
                                      because it needs a restart and because a
                                      policy is enough for almost everybody.

        Click to Do is Recall's sibling and lives under the same policy branch;
        it is switched off here rather than in a step of its own because nobody
        has ever wanted one without the other.
    #>
    $surface = Get-WOAiSurface

    $ai = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI'
    Set-WORegistryValue -Path $ai -Name 'DisableAIDataAnalysis'  -Value 1 -Description 'Windows Recall: snapshot capture disabled'
    Set-WORegistryValue -Path $ai -Name 'AllowRecallEnablement'  -Value 0 -Description 'Windows Recall cannot be switched back on from Settings'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Policies\Microsoft\Windows\WindowsAI' -Name 'DisableAIDataAnalysis' -Value 1 -Description 'Recall disabled per user'

    if (Test-WOPlatformSupports -Feature 'ClickToDo') {
        Set-WORegistryValue -Path $ai -Name 'DisableClickToDo' -Value 1 -Description 'Click to Do disabled'
        Set-WOUserRegistryValue -SubPath 'SOFTWARE\Policies\Microsoft\Windows\WindowsAI' -Name 'DisableClickToDo' -Value 1 -Description 'Click to Do disabled per user'
    }

    Write-WOLog ("Recall optional feature: {0}" -f $(if ($surface.RecallState) { $surface.RecallState } else { 'not in this image' })) -Level INFO -Indent 1

    # --- Remove the components outright (Aggressive only) --------------------
    if ($surface.RecallEnabled -and (Test-WOProfileAllows 'Aggressive')) {
        if (Assert-WOCanMutate 'remove the Recall optional feature from the image') {
            try {
                $r = Disable-WindowsOptionalFeature -Online -FeatureName 'Recall' -NoRestart -ErrorAction Stop
                Add-WOJournalEntry -Kind 'feature' -Target 'Recall' -Name 'State' `
                                   -OldValue 'Enabled' -NewValue 'Disabled' -Undo 'restore' `
                                   -Note 'Recall optional feature removed; -Rollback re-enables it'
                Write-WOLog 'Recall optional feature removed from the image.' -Level OK -Indent 1
                if ($r -and $r.RestartNeeded) { $Global:WO.RebootRequired = $true }
            } catch {
                Write-WOLog ("the Recall optional feature could not be removed: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
                Write-WOLog 'The policy values above are applied regardless, and they are what actually stops the capture.' -Level INFO -Indent 1
            }
        }
    } elseif ($surface.RecallEnabled) {
        Add-WOTip 'Recall is switched off by policy but its components are still in the image. Run with -Mode Aggressive to remove them (this needs a restart).'
    }

    # --- Say what is still on disk -------------------------------------------
    # The single most misunderstood thing about Recall: turning it off stops it
    # taking more snapshots and does nothing whatever about the ones it has.
    if ($surface.RecallDataBytes -gt 0) {
        Write-WOLog ("Recall has already stored {0} ({1} snapshot(s)) across {2} profile(s)." -f `
                (Format-WOBytes $surface.RecallDataBytes), $surface.RecallSnapshots, $surface.RecallStores.Count) -Level WARN -Indent 1
        Add-WOFinding -Title ("Recall snapshots are still on disk ({0})" -f (Format-WOBytes $surface.RecallDataBytes)) `
                      -Severity 'High' -Category 'Privacy' `
                      -Detail ("{0} captured screens and their extracted text remain in {1}. Turning Recall off does not delete them; anyone with access to the profile can read them." -f `
                               $surface.RecallSnapshots, (($surface.RecallStores | ForEach-Object { $_.Path }) -join '; ')) `
                      -Remedy 'The "Deleting the snapshots Recall has already taken" step removes them. It asks first, because the deletion is permanent.'
    }
}

function Clear-WORecallData {
    <#
        Deletes the Recall store itself - every screenshot and the index built
        from it - for every user profile that has one.

        This is the step the whole Recall section exists for. A policy that
        stops new captures leaves the existing ones exactly where they were, in
        a location that is readable by anything running as that user, and
        several months of them is a complete record of everything the person
        did on the machine.

        It is deliberately NOT reversible and says so. There is no sensible
        backup: copying the store somewhere else to make the deletion
        undoable would leave the same data on the same disk, which defeats the
        entire point of the step.
    #>
    $surface = Get-WOAiSurface -Refresh
    $stores  = @($surface.RecallStores)

    if ($stores.Count -eq 0) {
        Write-WOLog 'No Recall store found in any user profile - nothing to delete.' -Level OK -Indent 1
        return
    }

    Write-WOLog ("{0} Recall store(s), {1} in total:" -f $stores.Count, (Format-WOBytes $surface.RecallDataBytes)) -Level INFO -Indent 1
    foreach ($s in $stores) {
        Write-WOLog ("{0,-18} {1,10}  {2} snapshot(s)" -f $(if ($s.Owner) { $s.Owner } else { '(unknown user)' }), (Format-WOBytes $s.Bytes), $s.Snapshots) -Level INFO -Indent 2
    }

    $freed = [double]0
    foreach ($s in $stores) {
        # -RemoveRoot: the CoreAIPlatform.00 folder is recreated by Windows if
        # Recall is ever switched back on, so leaving an empty one behind serves
        # nothing and looks like the deletion half-failed.
        $freed += Remove-WOPathContent -Path $s.Path -Label ("Recall store ({0})" -f $(if ($s.Owner) { $s.Owner } else { 'unknown user' })) -RemoveRoot
    }

    # Whatever survived is a file held open by a process that is still running.
    $left = @(Get-WORecallDataPath)
    if ($left.Count) {
        Write-WOLog ("{0} store(s) could not be fully removed - files are in use." -f $left.Count) -Level WARN -Indent 1
        Add-WOTip 'Part of the Recall store was in use and could not be deleted. Restart the computer and run "-Only Privacy" again; with Recall now disabled by policy, nothing will be holding it open the second time.'
    } else {
        Write-WOLog ("Recall store deleted: {0} reclaimed, {1} snapshot(s) destroyed." -f (Format-WOBytes $freed), $surface.RecallSnapshots) -Level OK -Indent 1
    }

    Add-WOJournalEntry -Kind 'file' -Target 'CoreAIPlatform.00' -Name 'recall-store' -NewValue $freed -Undo 'none' `
                       -Note ("{0} of Recall snapshots deleted permanently; not recoverable" -f (Format-WOBytes $freed))

    $Script:WOAiSurface = $null   # the cached sizes are now wrong
}

function Disable-WOCopilot {
    <#
        Windows Copilot, across the three quite different things it has been.

        TurnOffWindowsCopilot was the policy for the sidebar version in 23H2.
        In 24H2 Copilot became an ordinary Store application and the shell stopped
        reading that policy for its own button - it reads Shell\Copilot instead.
        Both are written here, because a machine can be on either build and
        neither value does any harm on the build that ignores it.

        The application itself is not removed here. It is a Store app, removing
        it belongs to -Debloat, and it is on that list.
    #>
    $surface = Get-WOAiSurface

    # --- The documented policy (23H2 and later, still honoured) --------------
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' -Name 'TurnOffWindowsCopilot' -Value 1 -Description 'Windows Copilot disabled by policy'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' -Name 'TurnOffWindowsCopilot' -Value 1 -Description 'Copilot disabled per user'

    # --- What the 24H2 shell actually reads ----------------------------------
    $shell = 'HKLM:\SOFTWARE\Microsoft\Windows\Shell\Copilot'
    Set-WORegistryValue -Path $shell -Name 'IsCopilotAvailable'    -Value 0 -Description 'Copilot marked unavailable to the shell'
    Set-WORegistryValue -Path $shell -Name 'CopilotDisabledReason' -Value 'FeatureIsDisabled' -Type String -Description 'Copilot disabled reason recorded for the shell'
    Set-WORegistryValue -Path "$shell\BingChat" -Name 'IsUserEligible' -Value 0 -Description 'Bing Chat entry point disabled'

    # --- The taskbar button --------------------------------------------------
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'ShowCopilotButton' -Value 0 -Description 'Taskbar Copilot button hidden'

    # --- Edge's Copilot, which is a separate product with separate policies ---
    $edge = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    Set-WORegistryValue -Path $edge -Name 'CopilotPageContext'          -Value 0 -Description 'Edge Copilot page access disabled'
    Set-WORegistryValue -Path $edge -Name 'CopilotCDPPageContext'       -Value 0 -Description 'Edge Copilot page content sharing disabled'
    Set-WORegistryValue -Path $edge -Name 'EdgeEntraCopilotPageContext' -Value 0 -Description 'Edge work Copilot page access disabled'

    if ($surface.CopilotPackages.Count) {
        Write-WOLog ("Copilot application package(s) still installed: {0}" -f ($surface.CopilotPackages -join ', ')) -Level INFO -Indent 1
        Add-WOTip 'Copilot is disabled by policy, but the application is still installed. To remove it as well, run with -Debloat.'
    }
}

function Disable-WOWidgets {
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' -Name 'AllowNewsAndInterests' -Value 0 -Description 'Widgets / News disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' -Name 'EnableFeeds' -Value 0 -Description 'News feed disabled'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'TaskbarDa' -Value 0 -Description 'Taskbar Widgets button hidden'
}

function Disable-WOSyncAds {
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'ShowSyncProviderNotifications' -Value 0 -Description 'OneDrive/Office adverts in Explorer disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\OneDrive' -Name 'PreventNetworkTrafficPreUserSignIn' -Value 1 -Description 'OneDrive pre-signin network traffic blocked'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Lock Screen' -Name 'SlideshowEnabled' -Value 0 -Description 'Lock screen slideshow disabled'
}

function Disable-WOLocationTracking {
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location' -Name 'Value' -Value 'Deny' -Type String -Description 'Location access denied'
    Set-WORegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\lfsvc\Service\Configuration' -Name 'Status' -Value 0 -Description 'Location service status off'
    $ls = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors'
    Set-WORegistryValue -Path $ls -Name 'DisableLocation' -Value 1 -Description 'Location disabled by policy'
    Set-WORegistryValue -Path $ls -Name 'DisableLocationScripting' -Value 1 -Description 'Location scripting disabled'
    Set-WORegistryValue -Path $ls -Name 'DisableWindowsLocationProvider' -Value 1 -Description 'Windows location provider disabled'

    $portable = $false
    try { $portable = [bool]$Global:WO.SystemInfo.IsLaptop } catch { }
    if ($portable) {
        Add-WOTip 'Location was turned off, so FIND MY DEVICE can no longer locate or lock this laptop if it is lost or stolen. Weather and Maps stop working too. Re-enable under Settings > Privacy & security > Location, or with -Rollback.'
    } else {
        Add-WOTip 'Location was turned off. Weather, Maps and Find My Device will not work; re-enable under Settings > Privacy & security > Location, or with -Rollback.'
    }
}

function Disable-WOBackgroundApps {
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' -Name 'GlobalUserDisabled' -Value 1 -Description 'Background apps disabled globally'
    Set-WOUserRegistryValue -SubPath 'SOFTWARE\Microsoft\Windows\CurrentVersion\Search' -Name 'BackgroundAppGlobalToggle' -Value 0 -Description 'Background app toggle off'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' -Name 'LetAppsRunInBackground' -Value 2 -Description 'Store apps prevented from running in the background'
}

# ---------------------------------------------------------------------------
#  Third-party telemetry
# ---------------------------------------------------------------------------

function Disable-WOThirdPartyTelemetry {

    # --- NVIDIA ------------------------------------------------------------
    $nvidiaFound = $false
    foreach ($svc in @('NvTelemetryContainer', 'NvContainerNetworkService')) {
        if (Get-Service -Name $svc -ErrorAction SilentlyContinue) {
            $nvidiaFound = $true
            $target = if ($svc -eq 'NvTelemetryContainer') { 'Disabled' } else { 'Manual' }
            Set-WOServiceStartup -Name $svc -StartupType $target -StopNow:($target -eq 'Disabled') -Description "NVIDIA: $svc"
        }
    }
    try {
        $nvTasks = Get-ScheduledTask -ErrorAction SilentlyContinue |
                   Where-Object { $_.TaskName -match '^NvTm(Rep|Mon)|^NvProfileUpdater|NvNodeLauncher' -and $_.State -ne 'Disabled' }
        foreach ($t in $nvTasks) {
            $nvidiaFound = $true
            Disable-WOScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -Description "NVIDIA: $($t.TaskName)"
        }
    } catch { }
    if ($nvidiaFound) {
        Set-WORegistryValue -Path 'HKLM:\SOFTWARE\NVIDIA Corporation\NvControlPanel2\Client' -Name 'OptInOrOutPreference' -Value 0 -Description 'NVIDIA experience programme opt-out'
        foreach ($rid in @('EnableRID44231', 'EnableRID64640', 'EnableRID66610')) {
            Set-WORegistryValue -Path 'HKLM:\SOFTWARE\NVIDIA Corporation\Global\FTS' -Name $rid -Value 0 -Description "NVIDIA telemetry $rid disabled"
        }
        Write-WOLog 'NVIDIA telemetry disabled.' -Level INFO -Indent 1
    } else {
        Write-WOLog 'No NVIDIA telemetry components present.' -Level DEBUG -Indent 1
    }

    # --- Microsoft Office --------------------------------------------------
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Office') {
        foreach ($ver in @('16.0', '15.0')) {
            Set-WOUserRegistryValue -SubPath "SOFTWARE\Policies\Microsoft\office\$ver\common" -Name 'sendcustomerdata' -Value 0 -Description "Office $ver customer data upload disabled"
            Set-WOUserRegistryValue -SubPath "SOFTWARE\Policies\Microsoft\office\$ver\common" -Name 'qmenable' -Value 0 -Description "Office $ver quality metrics disabled"
            Set-WOUserRegistryValue -SubPath "SOFTWARE\Policies\Microsoft\office\$ver\osm" -Name 'enablelogging' -Value 0 -Description "Office $ver telemetry logging disabled"
            Set-WOUserRegistryValue -SubPath "SOFTWARE\Policies\Microsoft\office\$ver\osm" -Name 'enableupload' -Value 0 -Description "Office $ver telemetry upload disabled"
            Set-WOUserRegistryValue -SubPath "SOFTWARE\Policies\Microsoft\office\$ver\common\clienttelemetry" -Name 'sendtelemetry' -Value 3 -Description "Office $ver telemetry: none"
            Set-WOUserRegistryValue -SubPath "SOFTWARE\Policies\Microsoft\office\$ver\common\privacy" -Name 'disconnectedstate' -Value 2 -Description "Office $ver connected experiences disabled"
            Set-WOUserRegistryValue -SubPath "SOFTWARE\Policies\Microsoft\office\$ver\common\privacy" -Name 'usercontentdisabled' -Value 2 -Description "Office $ver content analysis disabled"
            Set-WOUserRegistryValue -SubPath "SOFTWARE\Policies\Microsoft\office\$ver\common\privacy" -Name 'downloadcontentdisabled' -Value 2 -Description "Office $ver online content disabled"
        }
        Write-WOLog 'Microsoft Office telemetry disabled.' -Level INFO -Indent 1
    } else {
        Write-WOLog 'Microsoft Office is not installed.' -Level DEBUG -Indent 1
    }

    # --- Google Chrome -----------------------------------------------------
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Google\Chrome' -Name 'MetricsReportingEnabled' -Value 0 -Description 'Chrome usage statistics disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Google\Chrome' -Name 'ChromeCleanupReportingEnabled' -Value 0 -Description 'Chrome cleanup reporting disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Google\Chrome' -Name 'FeedbackSurveysEnabled' -Value 0 -Description 'Chrome surveys disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Google\Update' -Name 'UpdateDefault' -Value 3 -Description 'Google updater: manual only'

    # --- Mozilla Firefox ---------------------------------------------------
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox' -Name 'DisableTelemetry' -Value 1 -Description 'Firefox telemetry disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox' -Name 'DisableFirefoxStudies' -Value 1 -Description 'Firefox studies disabled'
    Set-WORegistryValue -Path 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox' -Name 'DisablePocket' -Value 1 -Description 'Firefox Pocket disabled'

    # --- Developer tools (environment variables) ---------------------------
    $envVars = @{
        'DOTNET_CLI_TELEMETRY_OPTOUT'  = '1'
        'POWERSHELL_TELEMETRY_OPTOUT'  = '1'
        'DOTNET_NOLOGO'                = '1'
        'AZURE_CORE_COLLECT_TELEMETRY' = '0'
        'SAM_CLI_TELEMETRY'            = '0'
        'GATSBY_TELEMETRY_DISABLED'    = '1'
        'NEXT_TELEMETRY_DISABLED'      = '1'
        'HOMEBREW_NO_ANALYTICS'        = '1'
        'DO_NOT_TRACK'                 = '1'
        'STNOUPGRADE'                  = '1'
    }
    $envKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
    $envSet = 0
    foreach ($k in $envVars.Keys) {
        $cur = (Get-ItemProperty -LiteralPath $envKey -Name $k -ErrorAction SilentlyContinue).$k
        if ($cur -ne $envVars[$k]) {
            Set-WORegistryValue -Path $envKey -Name $k -Value $envVars[$k] -Type String -Description "Environment variable: $k=$($envVars[$k])"
            $envSet++
        }
    }
    if ($envSet -gt 0) {
        Write-WOLog ("{0} developer tool telemetry opt-outs set via environment variables." -f $envSet) -Level INFO -Indent 1
        Add-WOTip 'Developer telemetry opt-out variables were added (.NET, PowerShell, Azure CLI, Next.js and others). Reopen any existing terminals for them to take effect.'
    }

    # --- Adobe -------------------------------------------------------------
    foreach ($svc in @('AGSService', 'AGMService')) {
        if (Get-Service -Name $svc -ErrorAction SilentlyContinue) {
            Set-WOServiceStartup -Name $svc -StartupType 'Manual' -Description "Adobe: $svc"
        }
    }
}

function Disable-WOUpdaterTasks {
    <#
        These tasks run constantly and consume network and CPU. Disabling them
        does not stop the programs working; it only stops the automatic update
        check. Updating everything at once with -UpdateApps (winget) is a more
        efficient use of the machine.
    #>
    $patterns = @(
        '^GoogleUpdateTaskMachine'
        '^Adobe Acrobat Update'
        '^AdobeGCInvoker'
        '^CCleaner'
        '^Opera scheduled'
        '^BraveSoftwareUpdate'
        '^klcp_update'
        '^Overwolf Updater'
        '^Dropbox Update'
        '^OneDrive Reporting'
        '^MicrosoftEdgeUpdateTaskMachine'
    )

    $disabled = 0
    try {
        $tasks = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.State -ne 'Disabled' }
        foreach ($t in $tasks) {
            foreach ($p in $patterns) {
                if ($t.TaskName -match $p) {
                    Disable-WOScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -Description "Updater: $($t.TaskName)"
                    $disabled++
                    break
                }
            }
        }
    } catch { }

    Write-WOLog ("{0} background updater task(s) disabled." -f $disabled) -Level INFO -Indent 1
    if ($disabled -gt 0) {
        Add-WOTip "$disabled automatic updater tasks were disabled. Use -UpdateApps (winget) for updates, or re-enable them with -Rollback."
    }
}

# ---------------------------------------------------------------------------
#  hosts file blocking (optional, -BlockTelemetryDomains)
# ---------------------------------------------------------------------------

$Script:WOHostsStart = '# === DSOpt telemetry blocking BEGIN ==='
$Script:WOHostsEnd   = '# === DSOpt telemetry blocking END ==='

# Markers written before the rename. New blocks always use the pair above, but
# detection and removal have to recognise both, or a block added by an older
# copy becomes unremovable by -Rollback and gets silently duplicated instead.
$Script:WOHostsMarkerPairs = @(
    @{ Start = $Script:WOHostsStart; End = $Script:WOHostsEnd }
    @{ Start = '# === Windows Optimizer telemetry blocking BEGIN ==='
       End   = '# === Windows Optimizer telemetry blocking END ===' }
)

# Deliberately narrow. Windows Update, licensing, the Store, time
# synchronisation and security domains are NOT in this list.
$Script:WOTelemetryDomains = @(
    'vortex.data.microsoft.com'
    'vortex-win.data.microsoft.com'
    'telecommand.telemetry.microsoft.com'
    'telecommand.telemetry.microsoft.com.nsatc.net'
    'oca.telemetry.microsoft.com'
    'sqm.telemetry.microsoft.com'
    'watson.telemetry.microsoft.com'
    'redir.metaservices.microsoft.com'
    'choice.microsoft.com'
    'choice.microsoft.com.nsatc.net'
    'df.telemetry.microsoft.com'
    'reports.wes.df.telemetry.microsoft.com'
    'wes.df.telemetry.microsoft.com'
    'services.wes.df.telemetry.microsoft.com'
    'sqm.df.telemetry.microsoft.com'
    'telemetry.microsoft.com'
    'watson.ppe.telemetry.microsoft.com'
    'telemetry.appex.bing.net'
    'telemetry.urs.microsoft.com'
    'settings-sandbox.data.microsoft.com'
    'vortex-sandbox.data.microsoft.com'
    'survey.watson.microsoft.com'
    'watson.live.com'
    'statsfe2.ws.microsoft.com'
    'statsfe1.ws.microsoft.com'
    'feedback.windows.com'
    'feedback.microsoft-hohm.com'
    'feedback.search.microsoft.com'
)

function Add-WOHostsBlock {
    $hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
    if (-not (Test-Path -LiteralPath $hostsFile)) {
        Write-WOLog 'hosts file not found.' -Level WARN -Indent 1
        return
    }

    if (-not (Assert-WOCanMutate ("add {0} telemetry domains to the hosts file" -f $Script:WOTelemetryDomains.Count))) { return }

    # Set before the attempt, not inside it: the journal note and the log line
    # below both quote it, and an unset variable turns "backup at C:\..." into
    # "backup at " on exactly the run where the backup did not happen.
    $bak = ''
    if (Assert-WOBackupDir) {
        $candidate = Join-Path $Global:WO.BackupDir 'hosts.original'
        Copy-Item -LiteralPath $hostsFile -Destination $candidate -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $candidate) { $bak = $candidate }
    }
    if (-not $bak) {
        Write-WOLog 'The hosts file could not be backed up; the block is still fully removable with -Rollback.' -Level WARN -Indent 1
    }

    $content = Get-Content -LiteralPath $hostsFile -ErrorAction Stop
    if (@($Script:WOHostsMarkerPairs | Where-Object { $content -contains $_.Start }).Count -gt 0) {
        Write-WOLog 'A blocking section already exists in hosts; refreshing it.' -Level INFO -Indent 1
        Remove-WOHostsBlock -Quiet
        $content = Get-Content -LiteralPath $hostsFile -ErrorAction Stop
    }

    $block = @($Script:WOHostsStart)
    $block += "# Created: $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
    $block += "# To remove: .\Core\DSOpt.ps1 -Rollback  (or delete this block by hand)"
    foreach ($d in $Script:WOTelemetryDomains) {
        $block += "0.0.0.0 $d"
    }
    $block += $Script:WOHostsEnd

    Set-Content -LiteralPath $hostsFile -Value ($content + $block) -Encoding ASCII -Force -ErrorAction Stop

    $bakNote = if ($bak) { "backup at $bak" } else { 'no backup copy was made' }
    Add-WOJournalEntry -Kind 'hosts' -Target $hostsFile -Name 'telemetry-block' -NewValue $Script:WOTelemetryDomains.Count -Undo 'custom' `
                       -Note ("remove the marked block from the hosts file; {0}" -f $bakNote)

    Write-WOLog ("{0} telemetry domains blocked. Backup: {1}" -f $Script:WOTelemetryDomains.Count, $(if ($bak) { $bak } else { '(none)' })) -Level INFO -Indent 1
    Add-WOTip 'Telemetry blocking was added to the hosts file. If any Microsoft service misbehaves, remove it with -Rollback.'

    Invoke-WONative -FilePath 'ipconfig.exe' -Arguments @('/flushdns') | Out-Null
}

function Remove-WOHostsBlock {
    param([switch]$Quiet)

    $hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
    if (-not (Test-Path -LiteralPath $hostsFile)) { return }

    try {
        $content = Get-Content -LiteralPath $hostsFile -ErrorAction Stop
        $starts = @($Script:WOHostsMarkerPairs | ForEach-Object { $_.Start })
        $ends   = @($Script:WOHostsMarkerPairs | ForEach-Object { $_.End })

        if (@($starts | Where-Object { $content -contains $_ }).Count -eq 0) {
            if (-not $Quiet) { Write-WOLog 'No blocking section to remove from hosts.' -Level DEBUG -Indent 1 }
            return
        }

        # One pass strips every recognised block, current and legacy alike, so a
        # machine that was cleaned by two different versions ends up with none.
        $out = @()
        $inBlock = $false
        foreach ($line in $content) {
            if ($starts -contains $line) { $inBlock = $true; continue }
            if ($ends   -contains $line) { $inBlock = $false; continue }
            if (-not $inBlock) { $out += $line }
        }
        Set-Content -LiteralPath $hostsFile -Value $out -Encoding ASCII -Force -ErrorAction Stop
        if (-not $Quiet) { Write-WOLog 'Telemetry blocking section removed from the hosts file.' -Level OK }
        Invoke-WONative -FilePath 'ipconfig.exe' -Arguments @('/flushdns') | Out-Null
    } catch {
        Write-WOLog ("could not edit the hosts file: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
    }
}
