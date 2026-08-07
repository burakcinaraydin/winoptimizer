# ============================================================================
#  87-Features.ps1  -  Optional Windows features, capabilities and languages
#
#  Two things at once: disk space, and attack surface. SMB1 and the
#  PowerShell 2.0 engine are on this list for the second reason rather than
#  the first - they cost almost no space and a great deal of risk.
#
#  Nothing here is removed without either the Aggressive profile or an
#  explicit policy override, because a feature someone actually uses is far
#  more annoying to lose than a few hundred megabytes are to gain.
# ============================================================================

# Features that are safe to remove on a typical machine, with the reason.
$Script:WOOptionalFeatures = @(
    @{ Name = 'SMB1Protocol';                     Why = 'obsolete and the protocol WannaCry spread over'; Security = $true }
    @{ Name = 'MicrosoftWindowsPowerShellV2';     Why = 'bypasses script logging and AMSI';               Security = $true }
    @{ Name = 'MicrosoftWindowsPowerShellV2Root'; Why = 'the PowerShell 2.0 engine root feature';         Security = $true }
    @{ Name = 'Internet-Explorer-Optional-amd64'; Why = 'Internet Explorer 11, retired';                  Security = $true }
    @{ Name = 'WorkFolders-Client';               Why = 'enterprise file sync, rarely used at home';      Security = $false }
    @{ Name = 'Printing-XPSServices-Features';    Why = 'the XPS document format, effectively dead';       Security = $false }
    @{ Name = 'MSRDC-Infrastructure';             Why = 'Remote Differential Compression';                 Security = $false }
    @{ Name = 'WindowsMediaPlayer';               Why = 'the legacy Media Player';                         Security = $false }
    @{ Name = 'FaxServicesClientPackage';         Why = 'fax support';                                     Security = $false }
)

function Invoke-WOFeatures {
    Write-WOSection 'WINDOWS FEATURES' 'Optional features, capabilities and unused language packs'

    Invoke-WOAction -Name 'Listing enabled optional features' -Key 'FeatEnumerate' -Category 'Features' -Script {
        Show-WOOptionalFeatures
    }

    Invoke-WOAction -Name 'Removing obsolete and risky optional features' -Key 'FeatRemove' -Category 'Features' -MinProfile 'Aggressive' `
        -AskUser -Warning 'Features are disabled, not deleted; each can be re-enabled from "Turn Windows features on or off" or with -Rollback.' -Script {
        Disable-WOOptionalFeatures
    }

    Invoke-WOAction -Name 'Installed capabilities (on-demand components)' -Key 'FeatCapabilities' -Category 'Features' -Script {
        Show-WOCapabilities
    }

    Invoke-WOAction -Name 'Language packs and input methods' -Key 'FeatLanguages' -Category 'Features' -Script {
        Show-WOLanguagePacks
    }

    Invoke-WOAction -Name 'Removing unused language resources' -Key 'FeatLanguageCleanup' -Category 'Features' -MinProfile 'Aggressive' `
        -AskUser -Warning 'Handwriting, OCR, speech and text-to-speech packs for languages you do not use will be removed.' -Script {
        Remove-WOUnusedLanguageResources
    }
}

# ---------------------------------------------------------------------------

function Show-WOOptionalFeatures {
    $features = @()
    try {
        $features = @(Get-WindowsOptionalFeature -Online -ErrorAction Stop | Where-Object { $_.State -eq 'Enabled' })
    } catch {
        Write-WOLog 'Optional features could not be enumerated (DISM may be unavailable).' -Level WARN -Indent 1
        return
    }

    Write-WOLog ("{0} optional feature(s) enabled." -f $features.Count) -Level INFO -Indent 1

    $notable = @()
    foreach ($def in $Script:WOOptionalFeatures) {
        $f = $features | Where-Object { $_.FeatureName -eq $def.Name } | Select-Object -First 1
        if ($f) { $notable += [pscustomobject]@{ Name = $def.Name; Why = $def.Why; Security = $def.Security } }
    }

    if ($notable.Count -eq 0) {
        Write-WOLog 'None of the obsolete features this tool knows about are enabled.' -Level OK -Indent 1
        return
    }

    Write-WOLog 'Enabled features worth removing:' -Level INFO -Indent 1
    foreach ($n in $notable) {
        $lvl = if ($n.Security) { 'WARN' } else { 'INFO' }
        Write-WOLog ("{0,-42} {1}" -f $n.Name, $n.Why) -Level $lvl -Indent 2
    }

    $securityRelevant = @($notable | Where-Object { $_.Security })
    if ($securityRelevant.Count) {
        Add-WOFinding -Title "$($securityRelevant.Count) obsolete feature(s) enabled that reduce security" -Severity 'Medium' -Category 'Features' `
                      -Detail (($securityRelevant | ForEach-Object { "$($_.Name): $($_.Why)" }) -join '; ') `
                      -Remedy 'Run the Aggressive profile to disable them, or use "Turn Windows features on or off".'
    }

    $Global:WO.EnabledFeatures = $notable
}

function Disable-WOOptionalFeatures {
    $removed = 0
    $keep = @(Get-WOPolicyList -Section 'features' -Name 'keep')

    foreach ($def in $Script:WOOptionalFeatures) {
        if ($keep -contains $def.Name) {
            Write-WOLog ("{0}: kept by policy profile" -f $def.Name) -Level DEBUG -Indent 1
            continue
        }

        $f = $null
        try { $f = Get-WindowsOptionalFeature -Online -FeatureName $def.Name -ErrorAction Stop } catch { continue }
        if (-not $f -or $f.State -ne 'Enabled') { continue }

        if (-not (Assert-WOCanMutate ("disable the optional feature {0} ({1})" -f $def.Name, $def.Why))) { continue }

        try {
            $r = Disable-WindowsOptionalFeature -Online -FeatureName $def.Name -NoRestart -ErrorAction Stop
            Add-WOJournalEntry -Kind 'feature' -Target $def.Name -Name 'State' -OldValue 'Enabled' -NewValue 'Disabled' -Undo 'restore' -Note $def.Why
            $removed++
            Write-WOLog ("disabled: {0}" -f $def.Name) -Level INFO -Indent 1
            if ($r.RestartNeeded) { $Global:WO.RebootRequired = $true }
        } catch {
            Write-WOLog ("could not disable {0}: {1}" -f $def.Name, $_.Exception.Message) -Level DEBUG -Indent 1
        }
    }

    if ($removed -eq 0) {
        Write-WOLog 'No optional features needed disabling.' -Level INFO -Indent 1
    } else {
        Write-WOLog ("{0} optional feature(s) disabled." -f $removed) -Level OK -Indent 1
        Add-WOTip "$removed obsolete Windows features were disabled. They can be turned back on from 'Turn Windows features on or off' or with -Rollback."
    }
}

function Show-WOCapabilities {
    $caps = @()
    try {
        $caps = @(Get-WindowsCapability -Online -ErrorAction Stop | Where-Object { $_.State -eq 'Installed' })
    } catch {
        Write-WOLog 'Windows capabilities could not be enumerated.' -Level DEBUG -Indent 1
        return
    }

    Write-WOLog ("{0} capability package(s) installed." -f $caps.Count) -Level INFO -Indent 1

    # The ones large enough to be worth mentioning
    $notable = @($caps | Where-Object {
        $_.Name -match '^(Browser\.InternetExplorer|MathRecognizer|Media\.WindowsMediaPlayer|Microsoft\.Windows\.WordPad|Print\.Fax\.Scan|App\.StepsRecorder|Hello\.Face)'
    })
    if ($notable.Count) {
        Write-WOLog 'Optional capabilities that are usually unused:' -Level INFO -Indent 1
        foreach ($n in $notable) {
            Write-WOLog ($n.Name -replace '~~~~.*$', '') -Level INFO -Indent 2
        }
        Add-WOTip "Some optional capabilities are installed but rarely used (e.g. $(($notable | Select-Object -First 3 | ForEach-Object { ($_.Name -split '~')[0] }) -join ', ')). Remove them from Settings > Apps > Optional features."
    }

    $Global:WO.Capabilities = @($caps | ForEach-Object { ($_.Name -split '~')[0] })
}

function Show-WOLanguagePacks {
    <#
        Unused language resources routinely account for several gigabytes,
        and every extra language also enlarges the servicing payload of every
        cumulative update.
    #>
    $installed = @()
    try {
        if (Get-Command Get-InstalledLanguage -ErrorAction SilentlyContinue) {
            $installed = @(Get-InstalledLanguage -ErrorAction Stop)
        }
    } catch { }

    if ($installed.Count -eq 0) {
        # Fall back to the capability list on older builds
        try {
            $langCaps = @(Get-WindowsCapability -Online -ErrorAction SilentlyContinue |
                          Where-Object { $_.State -eq 'Installed' -and $_.Name -match '^Language\.' })
            $langs = @($langCaps | ForEach-Object { if ($_.Name -match '~([a-z]{2}-[A-Z]{2})~') { $Matches[1] } } | Sort-Object -Unique)
            if ($langs.Count) {
                Write-WOLog ("Language resources present for: {0}" -f ($langs -join ', ')) -Level INFO -Indent 1
                $Global:WO.Languages = $langs
            }
        } catch { }
        return
    }

    $tags = @($installed | ForEach-Object { $_.LanguageId })
    Write-WOLog ("{0} display language(s) installed: {1}" -f $tags.Count, ($tags -join ', ')) -Level INFO -Indent 1
    $Global:WO.Languages = $tags

    # Which does this user actually use?
    $userLangs = @()
    try { $userLangs = @(Get-WinUserLanguageList -ErrorAction SilentlyContinue | ForEach-Object { $_.LanguageTag }) } catch { }
    $sysLocale = ''
    try { $sysLocale = (Get-WinSystemLocale -ErrorAction SilentlyContinue).Name } catch { }

    $inUse = @($userLangs + $sysLocale | Where-Object { $_ } | Sort-Object -Unique)
    $unused = @($tags | Where-Object { $inUse -notcontains $_ })

    if ($unused.Count) {
        Write-WOLog ("Languages installed but not in your language list: {0}" -f ($unused -join ', ')) -Level WARN -Indent 1
        Add-WOFinding -Title "$($unused.Count) unused language pack(s) installed" -Severity 'Low' -Category 'Features' `
                      -Detail ($unused -join ', ') `
                      -Remedy 'Each pack costs disk space and enlarges every cumulative update. Remove them from Settings > Time & language > Language & region.'
    } else {
        Write-WOLog 'Every installed language is in use.' -Level OK -Indent 1
    }
    $Script:WOUnusedLanguages = $unused
}

function Remove-WOUnusedLanguageResources {
    $unused = $Script:WOUnusedLanguages
    if (-not $unused -or @($unused).Count -eq 0) {
        Write-WOLog 'No unused language packs to remove.' -Level INFO -Indent 1
        return
    }

    $removed = 0
    foreach ($lang in $unused) {
        # Never remove English fallbacks - Windows components assume they exist
        if ($lang -match '^en-') {
            Write-WOLog ("{0}: English resources are kept as a fallback." -f $lang) -Level DEBUG -Indent 1
            continue
        }

        if (-not (Assert-WOCanMutate ("remove the language pack {0}" -f $lang))) { continue }

        try {
            if (Get-Command Uninstall-Language -ErrorAction SilentlyContinue) {
                Uninstall-Language -Language $lang -ErrorAction Stop
                $removed++
                Add-WOJournalEntry -Kind 'feature' -Target "Language.$lang" -Name 'State' -OldValue 'Installed' -NewValue 'Removed' -Undo 'none' `
                                   -Note 'reinstall from Settings > Time & language > Language & region'
                Write-WOLog ("removed: {0}" -f $lang) -Level INFO -Indent 1
            }
        } catch {
            Write-WOLog ("could not remove {0}: {1}" -f $lang, $_.Exception.Message) -Level DEBUG -Indent 1
        }
    }

    if ($removed -gt 0) {
        Write-WOLog ("{0} language pack(s) removed." -f $removed) -Level OK -Indent 1
        Add-WOTip "$removed unused language packs were removed. Reinstall any you need from Settings > Time & language > Language & region."
    }
}
