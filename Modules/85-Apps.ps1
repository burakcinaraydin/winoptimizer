# ============================================================================
#  85-Apps.ps1  -  Application maintenance
#  - bulk updates through winget           (-UpdateApps)
#  - Windows Update scan/install           (-WindowsUpdate)
#  - removal of pre-installed Store apps   (-Debloat)
#  - redundant runtimes and broken shortcuts
# ============================================================================

# Store packages considered safe to remove. The list is deliberately narrow,
# and a policy profile can extend the keep-list: "apps": { "keep": [...] }
$Script:WOBloatApps = @(
    'Microsoft.3DBuilder'
    'Microsoft.549981C3F5F10'                  # Cortana
    'Microsoft.BingFinance'
    'Microsoft.BingFoodAndDrink'
    'Microsoft.BingHealthAndFitness'
    'Microsoft.BingNews'
    'Microsoft.BingSports'
    'Microsoft.BingTranslator'
    'Microsoft.BingTravel'
    'Microsoft.BingWeather'
    'Microsoft.Getstarted'                     # Tips
    'Microsoft.Messaging'
    'Microsoft.Microsoft3DViewer'
    'Microsoft.MicrosoftOfficeHub'             # the "Office" promotional shortcut
    'Microsoft.MicrosoftSolitaireCollection'
    'Microsoft.MixedReality.Portal'
    'Microsoft.NetworkSpeedTest'
    'Microsoft.News'
    'Microsoft.Office.OneNote'                 # Store version (desktop OneNote is unaffected)
    'Microsoft.Office.Sway'
    'Microsoft.OneConnect'
    'Microsoft.People'
    'Microsoft.Print3D'
    'Microsoft.SkypeApp'
    'Microsoft.Todos'
    'Microsoft.Wallet'
    'Microsoft.WindowsAlarms'
    'Microsoft.WindowsFeedbackHub'
    'Microsoft.WindowsMaps'
    'Microsoft.WindowsSoundRecorder'
    'Microsoft.YourPhone'                      # Phone Link
    'Microsoft.ZuneMusic'                      # Media Player (formerly Groove)
    'Microsoft.ZuneVideo'
    'Microsoft.GamingApp'
    'Microsoft.XboxApp'
    'Microsoft.XboxGameOverlay'
    'Microsoft.XboxGamingOverlay'
    'Microsoft.XboxSpeechToTextOverlay'
    'MicrosoftTeams'                           # personal Teams (work Teams is separate)
    'MSTeams'
    'Microsoft.MicrosoftStickyNotes'
    'Microsoft.PowerAutomateDesktop'
    'Microsoft.Windows.DevHome'
    'Clipchamp.Clipchamp'
    'Microsoft.OutlookForWindows'              # the new Outlook that replaced Mail
    'Microsoft.Family'
    'MicrosoftCorporationII.QuickAssist'
    'MicrosoftWindows.CrossDevice'
    # Copilot. On 24H2 it is an ordinary Store application, so the policy in
    # 50-Privacy.ps1 disables it but leaves it installed; this is the only
    # thing that removes it. Reinstallable from the Store like everything else
    # on this list. 'MicrosoftWindows.Client.CoPilot' is deliberately NOT here:
    # it is a shell component, not the app.
    'Microsoft.Copilot'
    'Microsoft.Windows.Ai.Copilot.Provider'
)

# NEVER removed - removing these breaks the system or is hard to undo
$Script:WOProtectedApps = @(
    'Microsoft.WindowsStore'
    'Microsoft.DesktopAppInstaller'            # winget
    'Microsoft.WindowsTerminal'
    'Microsoft.WindowsNotepad'
    'Microsoft.WindowsCalculator'
    'Microsoft.Windows.Photos'
    'Microsoft.ScreenSketch'                   # Snipping Tool
    'Microsoft.SecHealthUI'                    # Windows Security
    'Microsoft.UI.Xaml'
    'Microsoft.VCLibs'
    'Microsoft.NET'
    'Microsoft.WindowsAppRuntime'
    'Microsoft.HEIFImageExtension'
    'Microsoft.VP9VideoExtensions'
    'Microsoft.WebMediaExtensions'
    'Microsoft.WebpImageExtension'
    'Microsoft.RawImageExtension'
    'Microsoft.AV1VideoExtension'
    'Microsoft.WindowsCamera'
    'Microsoft.MicrosoftEdge'
    'MicrosoftWindows.Client'
    'Windows.immersivecontrolpanel'
    'Microsoft.AAD.BrokerPlugin'
    'Microsoft.AccountsControl'
    'Microsoft.LockApp'
    'Microsoft.Windows.ShellExperienceHost'
    'Microsoft.Windows.StartMenuExperienceHost'
    'Microsoft.Windows.SecureAssessmentBrowser'
    'Microsoft.CredDialogHost'
    'Microsoft.ECApp'
    'Microsoft.Win32WebViewHost'
    'Microsoft.XboxIdentityProvider'           # a great many games depend on this
)

function Invoke-WOApps {
    Write-WOSection 'APPLICATIONS' 'Updates and pre-installed software'

    Invoke-WOAction -Name 'Summarising installed applications' -Key 'AppsSummary' -Category 'Applications' -Script {
        Show-WOInstalledSummary
    }

    Invoke-WOAction -Name 'Checking for redundant runtimes' -Key 'AppsRuntimes' -Category 'Applications' -Script {
        Test-WORedundantRuntimes
    }

    # Deliberately NOT gated on -Surface 'Winget'. A missing winget is a thing
    # the operator can fix in two minutes, and Update-WOAppsWithWinget says how;
    # a surface skip would replace that with "not applicable" and no remedy.
    if ($Global:WO.UpdateApps) {
        Invoke-WOAction -Name 'Updating applications with winget' -Key 'AppsWinget' -Category 'Applications' -Requires 'Network' -Script {
            Update-WOAppsWithWinget
        }
    }

    if ($Global:WO.WindowsUpdate) {
        Invoke-WOAction -Name 'Scanning and installing Windows updates' -Key 'AppsWindowsUpdate' -Category 'Applications' -Requires 'Network' -Script {
            Install-WOWindowsUpdates
        }
    }

    if ($Global:WO.Debloat) {
        Invoke-WOAction -Name 'Removing pre-installed Store applications' -Key 'AppsDebloat' -Category 'Applications' `
            -Surface 'StoreApps' `
            -AskUser -Warning 'The Store apps listed below will be removed. They can be reinstalled from the Store afterwards.' -Script {
            Remove-WOBloatware
        }
    }

    # No Store, nothing to ask the Store to update. On LTSC this used to log
    # "Store update scan triggered" against a Store that is not installed.
    Invoke-WOAction -Name 'Triggering a Store update check' -Key 'AppsStoreUpdate' -Category 'Applications' `
        -Surface 'Store' -MinProfile 'Balanced' -Script {
        Update-WOStoreApps
    }

    Invoke-WOAction -Name 'Checking for orphaned shortcuts and uninstall entries' -Key 'AppsOrphans' -Category 'Applications' -MinProfile 'Balanced' -Script {
        Test-WOOrphanedEntries
    }
}

# ---------------------------------------------------------------------------

function Show-WOInstalledSummary {
    # Every loaded user hive, not just HKCU: elevated, HKCU is the
    # administrator's, so per-user installs belonging to the actual user were
    # missing from the count and from the "largest programs" list.
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($root in (Get-WOUserHiveRoots)) {
        $paths += "$root\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
    }
    $apps = @()
    foreach ($p in $paths) {
        $apps += Get-ItemProperty $p -ErrorAction SilentlyContinue |
                 Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName }
    }
    $apps = $apps | Sort-Object DisplayName -Unique

    Write-WOLog ("{0} desktop programs installed." -f $apps.Count) -Level INFO -Indent 1

    $uwp = @(Get-WOAppxPackages)
    Write-WOLog ("{0} Store (UWP) packages installed." -f $uwp.Count) -Level INFO -Indent 1

    $big = $apps | Where-Object { $_.EstimatedSize -gt 0 } |
           Sort-Object EstimatedSize -Descending | Select-Object -First 8
    if ($big) {
        Write-WOLog 'Largest installed programs:' -Level INFO -Indent 1
        foreach ($b in $big) {
            Write-WOLog ("{0,-45} {1,10}" -f ($b.DisplayName -replace '\s+', ' '), (Format-WOBytes ($b.EstimatedSize * 1KB))) -Level INFO -Indent 2
        }
    }

    $Global:WO.InstalledCount = $apps.Count
    $Global:WO.UwpCount = $uwp.Count
}

function Test-WORedundantRuntimes {
    <#
        Old runtimes accumulate over years and nothing ever removes them.
        Reported only - some legacy application may genuinely need an old one.
    #>
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $apps = @()
    foreach ($p in $paths) {
        $apps += Get-ItemProperty $p -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName }
    }

    # Visual C++ redistributables, grouped by year and architecture
    $vcr = @($apps | Where-Object { $_.DisplayName -match 'Visual C\+\+ (\d{4})' })
    if ($vcr.Count) {
        $groups = $vcr | Group-Object {
            if ($_.DisplayName -match 'Visual C\+\+ (\d{4})') { $year = $Matches[1] } else { $year = '?' }
            $arch = if ($_.DisplayName -match 'x64') { 'x64' } elseif ($_.DisplayName -match 'x86') { 'x86' } else { '?' }
            "$year-$arch"
        }
        $dupes = @($groups | Where-Object { $_.Count -gt 1 })
        Write-WOLog ("{0} Visual C++ redistributable package(s) installed." -f $vcr.Count) -Level INFO -Indent 1
        if ($dupes.Count) {
            Write-WOLog ("{0} year/architecture combination(s) have more than one version installed." -f $dupes.Count) -Level INFO -Indent 2
        }
    }

    # Old .NET runtimes
    $dotnet = @($apps | Where-Object { $_.DisplayName -match '^Microsoft \.NET.*(Runtime|Desktop Runtime|SDK)' })
    if ($dotnet.Count -gt 6) {
        Write-WOLog ("{0} .NET runtime/SDK packages installed." -f $dotnet.Count) -Level INFO -Indent 1
        $versions = @($dotnet | ForEach-Object { if ($_.DisplayName -match '(\d+\.\d+\.\d+)') { $Matches[1] } } | Sort-Object -Unique)
        $old = @($versions | Where-Object { $_ -match '^[1-5]\.' })
        if ($old.Count) {
            Add-WOFinding -Title "$($old.Count) out-of-support .NET runtime(s) installed" -Severity 'Low' -Category 'Applications' `
                          -Detail ($old -join ', ') `
                          -Remedy 'Versions before .NET 6 no longer receive security updates. Uninstall any that nothing on this machine requires.'
        }
    }

    # Java
    $java = @($apps | Where-Object { $_.DisplayName -match 'Java \d|Java\(TM\)|JRE' })
    if ($java.Count -gt 1) {
        Write-WOLog ("{0} Java installations found." -f $java.Count) -Level WARN -Indent 1
        Add-WOFinding -Title "$($java.Count) separate Java installations" -Severity 'Medium' -Category 'Applications' `
                      -Detail (($java | ForEach-Object { $_.DisplayName }) -join '; ') `
                      -Remedy 'Old Java versions are a well-known attack vector. Keep only the one you actually need.'
    }
}

function Update-WOAppsWithWinget {
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $winget) {
        Write-WOLog 'winget was not found. Install "App Installer" from the Microsoft Store.' -Level WARN -Indent 1
        Add-WOTip 'winget is not installed. Get it from the Microsoft Store: search for "App Installer".'
        return
    }

    $list = Invoke-WONative -FilePath $winget.Source -Arguments @(
        'upgrade', '--include-unknown',
        '--accept-source-agreements', '--disable-interactivity'
    ) -TimeoutSeconds 300 -SuccessCodes @(0, -1978335212, -1978335189)

    $lines = ($list.Output -split "`r?`n") | Where-Object { $_ -match '\S' }
    $pending = @($lines | Where-Object { $_ -match '^\S.*\s+\d+\S*\s+\d+\S*\s+\w+$' })
    $count = [Math]::Max(0, $pending.Count - 2)
    Write-WOLog ("Upgradable packages (estimated): {0}" -f $count) -Level INFO -Indent 1

    if (-not (Assert-WOCanMutate ("upgrade {0} package(s) with winget" -f $count))) { return }

    $r = Invoke-WONative -FilePath $winget.Source -Arguments @(
        'upgrade', '--all', '--include-unknown', '--silent',
        '--accept-package-agreements', '--accept-source-agreements',
        '--disable-interactivity', '--nowarn'
    ) -Stream -TimeoutSeconds 3600 -SuccessCodes @(0, -1978335189, -1978335212)

    if ($r.Output -match 'No installed package found|No applicable upgrade') {
        Write-WOLog 'Nothing to upgrade.' -Level INFO -Indent 1
    } else {
        Write-WOLog 'winget upgrades finished.' -Level INFO -Indent 1
        Add-WOJournalEntry -Kind 'file' -Target 'winget' -Name 'upgrade-all' -Undo 'none' -Note 'packages upgraded'
    }
    Add-WOTip 'winget cannot silently upgrade every package; running "winget upgrade --all" by hand occasionally catches the rest.'
}

function Install-WOWindowsUpdates {
    # The PSWindowsUpdate module is the cleanest route when it is available
    $mod = Get-Module -ListAvailable -Name PSWindowsUpdate -ErrorAction SilentlyContinue
    if ($mod) {
        try {
            Import-Module PSWindowsUpdate -ErrorAction Stop
            $updates = Get-WindowsUpdate -MicrosoftUpdate -ErrorAction Stop
            if (-not $updates) {
                Write-WOLog 'No pending Windows updates.' -Level INFO -Indent 1
                return
            }
            Write-WOLog ("{0} update(s) found." -f $updates.Count) -Level INFO -Indent 1
            foreach ($u in $updates) { Write-WOLog ("- {0}" -f $u.Title) -Level INFO -Indent 2 }

            if (Assert-WOCanMutate ("install {0} Windows update(s)" -f $updates.Count)) {
                Install-WindowsUpdate -MicrosoftUpdate -AcceptAll -IgnoreReboot -ErrorAction Stop | Out-Null
                Write-WOLog 'Updates installed.' -Level INFO -Indent 1
                $Global:WO.RebootRequired = $true
            }
            return
        } catch {
            Write-WOLog ("PSWindowsUpdate failed: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
        }
    }

    # Fallback: the COM interface, scan only
    try {
        $session  = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $result   = $searcher.Search("IsInstalled=0 and Type='Software' and IsHidden=0")

        if ($result.Updates.Count -eq 0) {
            Write-WOLog 'No pending Windows updates.' -Level INFO -Indent 1
            return
        }

        Write-WOLog ("{0} pending update(s):" -f $result.Updates.Count) -Level INFO -Indent 1
        foreach ($u in $result.Updates) {
            Write-WOLog ("- {0}" -f $u.Title) -Level INFO -Indent 2
        }
        Add-WOTip "$($result.Updates.Count) Windows updates are pending. Install them from Settings > Windows Update, or run 'Install-Module PSWindowsUpdate' to let this tool install them automatically."

        if (Assert-WOCanMutate 'trigger a Windows Update scan and download') {
            Invoke-WONative -FilePath 'UsoClient.exe' -Arguments @('StartScan')     -SuccessCodes @(0, 1) | Out-Null
            Invoke-WONative -FilePath 'UsoClient.exe' -Arguments @('StartDownload') -SuccessCodes @(0, 1) | Out-Null
            Write-WOLog 'Windows Update scan and download triggered.' -Level INFO -Indent 1
        }
    } catch {
        Write-WOLog ("Windows Update could not be queried: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
    }
}

function Remove-WOBloatware {
    $installed = Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue
    if (-not $installed) {
        Write-WOLog 'The UWP package list could not be read.' -Level WARN -Indent 1
        return
    }

    # A policy profile can protect extra packages
    $protected = @($Script:WOProtectedApps) + @(Get-WOPolicyList -Section 'apps' -Name 'keep')

    $toRemove = @()
    foreach ($pattern in $Script:WOBloatApps) {
        $hits = $installed | Where-Object { $_.Name -like "*$pattern*" }
        foreach ($m in $hits) {
            $isProtected = $false
            foreach ($p in $protected) {
                if ($m.Name -like "*$p*") { $isProtected = $true; break }
            }
            if ($isProtected) {
                Write-WOLog ("protected, skipped: {0}" -f $m.Name) -Level DEBUG -Indent 1
                continue
            }
            if ($m.IsFramework -or $m.NonRemovable) { continue }
            if ($toRemove.Name -notcontains $m.Name) { $toRemove += $m }
        }
    }

    if ($toRemove.Count -eq 0) {
        Write-WOLog 'Nothing to remove (the machine is probably already clean).' -Level INFO -Indent 1
        return
    }

    Write-WOLog ("{0} package(s) will be removed:" -f $toRemove.Count) -Level INFO -Indent 1
    foreach ($t in $toRemove) { Write-WOLog ("- {0}" -f $t.Name) -Level INFO -Indent 2 }

    # The list of what was removed is the only route back, so it is written
    # before anything is removed - and the path is defined unconditionally, or
    # the journal note and the closing tip quote an empty string on precisely
    # the run where the list could not be saved.
    $listFile = ''
    if (Assert-WOBackupDir) {
        $candidate = Join-Path $Global:WO.BackupDir 'removed-store-packages.txt'
        $toRemove | Select-Object -ExpandProperty PackageFullName |
            Set-Content -LiteralPath $candidate -Encoding UTF8 -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $candidate) { $listFile = $candidate }
    }
    if (-not $listFile) {
        Write-WOLog 'The list of removed packages could not be saved; the names are in this run log instead.' -Level WARN -Indent 1
    }

    if (-not (Assert-WOCanMutate ("remove {0} Store package(s)" -f $toRemove.Count))) { return }

    $removed = 0; $failed = 0
    foreach ($t in $toRemove) {
        try {
            Remove-AppxPackage -Package $t.PackageFullName -AllUsers -ErrorAction Stop
            $removed++
        } catch {
            try {
                Remove-AppxPackage -Package $t.PackageFullName -ErrorAction Stop
                $removed++
            } catch {
                $failed++
                Write-WOLog ("could not remove: {0}" -f $t.Name) -Level DEBUG -Indent 2
            }
        }
    }

    # Stop them being reinstalled for new users
    $prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue
    $provRemoved = 0
    foreach ($pattern in $Script:WOBloatApps) {
        $hits = $prov | Where-Object { $_.DisplayName -like "*$pattern*" }
        foreach ($m in $hits) {
            $isProtected = $false
            foreach ($p in $protected) {
                if ($m.DisplayName -like "*$p*") { $isProtected = $true; break }
            }
            if ($isProtected) { continue }
            try {
                Remove-AppxProvisionedPackage -Online -PackageName $m.PackageName -ErrorAction Stop | Out-Null
                $provRemoved++
            } catch { }
        }
    }

    Add-WOJournalEntry -Kind 'file' -Target 'appx' -Name 'debloat' -NewValue $removed -Undo 'none' `
                       -Note $(if ($listFile) { "removed package list saved at $listFile" } else { 'the removed package list could not be saved' })

    Write-WOLog ("{0} package(s) removed, {1} failed, {2} provisioned package(s) cleared." -f $removed, $failed, $provRemoved) -Level INFO -Indent 1
    Add-WOTip $(if ($listFile) {
            "To get any of the removed applications back, reinstall them from the Microsoft Store. The full list is at: $listFile"
        } else {
            'To get any of the removed applications back, reinstall them from the Microsoft Store. The names are listed in this run log.'
        })
}

function Update-WOStoreApps {
    if (-not (Assert-WOCanMutate 'trigger a Microsoft Store update scan')) { return }
    try {
        $ns = Get-CimInstance -Namespace 'Root\cimv2\mdm\dmmap' -ClassName 'MDM_EnterpriseModernAppManagement_AppManagement01' -ErrorAction Stop
        $null = $ns | Invoke-CimMethod -MethodName UpdateScanMethod -ErrorAction Stop
        Write-WOLog 'Microsoft Store update scan triggered.' -Level INFO -Indent 1
    } catch {
        Write-WOLog 'The Store update scan could not be triggered (not critical).' -Level DEBUG -Indent 1
    }
}

function Test-WOOrphanedEntries {
    # Start menu shortcuts whose target no longer exists
    $startMenus = @(
        "$env:ProgramData\Microsoft\Windows\Start Menu\Programs",
        "$env:APPDATA\Microsoft\Windows\Start Menu\Programs"
    )
    $broken = @()
    $shell = New-Object -ComObject WScript.Shell

    foreach ($sm in $startMenus) {
        if (-not (Test-Path -LiteralPath $sm)) { continue }
        Get-ChildItem -LiteralPath $sm -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $lnk = $shell.CreateShortcut($_.FullName)
                if ($lnk.TargetPath -and -not (Test-Path -LiteralPath $lnk.TargetPath)) {
                    $broken += $_.FullName
                }
            } catch { }
        }
    }
    [Runtime.InteropServices.Marshal]::ReleaseComObject($shell) | Out-Null

    if ($broken.Count -eq 0) {
        Write-WOLog 'No broken shortcuts found.' -Level INFO -Indent 1
        return
    }

    Write-WOLog ("{0} broken shortcut(s) found:" -f $broken.Count) -Level WARN -Indent 1
    foreach ($b in ($broken | Select-Object -First 10)) {
        Write-WOLog ((Split-Path $b -Leaf)) -Level DEBUG -Indent 2
    }

    if (Test-WOProfileAllows 'Aggressive') {
        if (Assert-WOCanMutate ("delete {0} broken shortcut(s)" -f $broken.Count)) {
            $removed = 0
            foreach ($b in $broken) {
                try { Remove-Item -LiteralPath $b -Force -ErrorAction Stop; $removed++ } catch { }
            }
            Write-WOLog ("{0} broken shortcut(s) deleted." -f $removed) -Level INFO -Indent 1
        }
    } else {
        Add-WOTip "There are $($broken.Count) broken shortcuts. Run with -Mode Aggressive to delete them."
    }
}
