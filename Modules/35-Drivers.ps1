# ============================================================================
#  35-Drivers.ps1  -  Driver inventory, problem devices and driver store
#
#  Mostly diagnostic. The only change made here is removing superseded copies
#  of third-party driver packages from the driver store, which is safe because
#  the currently bound driver is never a superseded one.
# ============================================================================

# Device Manager error codes worth explaining in plain language
$Script:WODeviceErrors = @{
    1  = 'The device is not configured correctly.'
    3  = 'The driver may be corrupted, or the system is low on memory.'
    9  = 'Windows cannot identify this hardware.'
    10 = 'The device cannot start - usually a driver or firmware problem.'
    12 = 'The device cannot find enough free resources (IRQ/memory) to use.'
    14 = 'The device needs a restart to work.'
    16 = 'Windows cannot identify all the resources this device uses.'
    18 = 'The drivers for this device need to be reinstalled.'
    19 = 'The registry configuration for this device is damaged.'
    21 = 'Windows is removing this device.'
    22 = 'The device is disabled.'
    24 = 'The device is not present, is not working properly, or does not have all its drivers installed.'
    28 = 'No driver is installed for this device.'
    31 = 'Windows cannot load the drivers required for this device.'
    32 = 'The start type for this driver service is set to disabled.'
    33 = 'Windows cannot determine which resources this device requires.'
    35 = 'The firmware does not include enough information to configure and use this device.'
    37 = 'Windows cannot initialise the device driver.'
    38 = 'A previous instance of the driver is still in memory.'
    39 = 'The driver is corrupted or missing.'
    40 = 'The service key information in the registry is invalid or missing.'
    41 = 'A driver was loaded but Windows cannot find the device.'
    42 = 'A duplicate device is already running.'
    43 = 'Windows stopped this device because it reported problems.'
    44 = 'An application or service shut this device down.'
    45 = 'The device is not connected to the computer.'
    47 = 'The device is prepared for safe removal but has not been removed.'
    48 = 'The software for this device is blocked from starting because it is known to have problems.'
    49 = 'The system hive has exceeded its size limit.'
    52 = 'Windows cannot verify the digital signature for the drivers required by this device.'
}

function Invoke-WODrivers {
    Write-WOSection 'DRIVERS' 'Problem devices, driver ages and the driver store'

    Invoke-WOAction -Name 'Devices reporting a problem' -Key 'DriverProblemDevices' -Category 'Drivers' -Script {
        Show-WOProblemDevices
    }

    Invoke-WOAction -Name 'Critical driver versions and ages' -Key 'DriverAges' -Category 'Drivers' -Script {
        Show-WODriverAges
    }

    Invoke-WOAction -Name 'Driver store size and duplicate packages' -Key 'DriverStore' -Category 'Drivers' -Script {
        Show-WODriverStore
    }

    Invoke-WOAction -Name 'Removing superseded third-party driver packages' -Key 'DriverPrune' -Category 'Drivers' `
        -MinProfile 'Balanced' -Requires 'HeavyDisk' -Script {
        Remove-WOOldDrivers
    }

    Invoke-WOAction -Name 'Ghost devices no longer attached' -Key 'DriverGhosts' -Category 'Drivers' -Script {
        Show-WOGhostDevices
    }

    Invoke-WOAction -Name 'Driver Verifier state' -Key 'DriverVerifier' -Category 'Drivers' -Script {
        Test-WODriverVerifier
    }
}

# ---------------------------------------------------------------------------

function Show-WOProblemDevices {
    $problems = @()
    try {
        $problems = @(Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
                      Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -ne 0 })
    } catch { }

    if ($problems.Count -eq 0) {
        Write-WOLog 'No device is reporting a problem.' -Level OK -Indent 1
        return
    }

    Write-WOLog ("{0} device(s) reporting a problem:" -f $problems.Count) -Level WARN -Indent 1
    foreach ($p in $problems) {
        $code = [int]$p.ConfigManagerErrorCode
        $explain = if ($Script:WODeviceErrors.ContainsKey($code)) { $Script:WODeviceErrors[$code] } else { 'Unknown problem code.' }
        Write-WOLog ("{0}  [code {1}]" -f $p.Name, $code) -Level WARN -Indent 2
        Write-WOLog ("  {0}" -f $explain) -Level INFO -Indent 3

        # Codes 28 and 52 are actionable; the rest are usually informational.
        if ($code -in @(28, 31, 39, 52)) {
            Add-WOFinding -Title "Device '$($p.Name)' has no working driver (code $code)" -Severity 'Medium' -Category 'Drivers' `
                          -Detail $explain -Remedy 'Install the manufacturer''s driver, or let Windows Update search for one.'
        }
    }
    $Global:WO.ProblemDevices = $problems | Select-Object Name, ConfigManagerErrorCode, DeviceID
}

function Show-WODriverAges {
    <#
        Only the classes where an out-of-date driver actually causes trouble:
        graphics, network, storage and chipset.
    #>
    $interesting = 'Display|Net|SCSIAdapter|HDC|System|Bluetooth|MEDIA'
    $drivers = @()
    try {
        $drivers = @(Get-WOSignedDrivers |
                     Where-Object { $_.DeviceClass -and $_.DeviceClass -match $interesting -and $_.DriverProviderName -and $_.DriverProviderName -ne 'Microsoft' })
    } catch { }

    if ($drivers.Count -eq 0) {
        Write-WOLog 'No third-party drivers found in the classes that matter.' -Level INFO -Indent 1
        return
    }

    $rows = @()
    foreach ($d in ($drivers | Sort-Object DeviceClass, DeviceName -Unique)) {
        $date = $null
        try { $date = [Management.ManagementDateTimeConverter]::ToDateTime($d.DriverDate) } catch { }
        $ageDays = if ($date) { [int]((Get-Date) - $date).TotalDays } else { $null }

        $rows += [pscustomobject]@{
            Class    = $d.DeviceClass
            Device   = $d.DeviceName
            Provider = $d.DriverProviderName
            Version  = $d.DriverVersion
            Date     = $date
            AgeDays  = $ageDays
        }
    }

    Write-WOLog 'Third-party drivers in critical classes:' -Level INFO -Indent 1
    foreach ($r in ($rows | Sort-Object AgeDays -Descending | Select-Object -First 14)) {
        $ageText = if ($null -ne $r.AgeDays) { "{0} days old" -f $r.AgeDays } else { 'date unknown' }
        Write-WOLog ("{0,-14} {1,-42} {2,-16} {3}" -f $r.Class, ($r.Device -replace '\s+', ' '), $r.Version, $ageText) -Level INFO -Indent 2
    }

    $veryOld = @($rows | Where-Object { $_.AgeDays -gt 1095 -and $_.Class -match 'Display|Net' })
    if ($veryOld.Count) {
        Add-WOFinding -Title "$($veryOld.Count) graphics or network driver(s) over three years old" -Severity 'Low' -Category 'Drivers' `
                      -Detail (($veryOld | ForEach-Object { "$($_.Device) ($($_.Version), $($_.AgeDays) days)" }) -join '; ') `
                      -Remedy 'Check the hardware manufacturer''s site; graphics and network drivers are where updates pay off.'
    }
    $Global:WO.DriverAges = $rows
}

function Show-WODriverStore {
    $store = Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository'
    if (Test-Path -LiteralPath $store) {
        $size = Get-WOFolderSize $store
        Write-WOLog ("Driver store: {0}" -f (Format-WOBytes $size)) -Level INFO -Indent 1
    }

    $r = Invoke-WONative -FilePath 'pnputil.exe' -Arguments @('/enum-drivers') -SuccessCodes @(0, 1)
    $packages = ConvertFrom-WOPnpUtil -Text $r.Output

    if ($packages.Count -eq 0) {
        Write-WOLog 'No third-party driver packages in the store.' -Level INFO -Indent 1
        return
    }

    Write-WOLog ("{0} third-party driver package(s) in the store." -f $packages.Count) -Level INFO -Indent 1

    $groups = @($packages | Group-Object { "$($_.Provider)|$($_.Class)" } | Where-Object { $_.Count -gt 1 } | Sort-Object Count -Descending)
    if ($groups.Count) {
        Write-WOLog 'Providers with more than one version installed:' -Level INFO -Indent 1
        foreach ($g in ($groups | Select-Object -First 8)) {
            $parts = $g.Name -split '\|'
            Write-WOLog ("{0,-30} {1,-18} {2} versions" -f $parts[0], $parts[1], $g.Count) -Level INFO -Indent 2
        }
    }
    $Script:WODriverPackages = $packages
}

function ConvertFrom-WOPnpUtil {
    param([string]$Text)

    $packages = @()
    $blocks = $Text -split '(?=Published Name)'
    foreach ($b in $blocks) {
        if ($b -notmatch 'Published Name\s*:\s*(oem\d+\.inf)') { continue }
        $inf  = $Matches[1]
        $orig = if ($b -match 'Original Name\s*:\s*(.+)')  { $Matches[1].Trim() } else { '' }
        $cls  = if ($b -match 'Class Name\s*:\s*(.+)')     { $Matches[1].Trim() } else { '' }
        $prov = if ($b -match 'Provider Name\s*:\s*(.+)')  { $Matches[1].Trim() } else { '' }
        $ver  = if ($b -match 'Driver Version\s*:\s*(.+)') { $Matches[1].Trim() } else { '' }
        $packages += [pscustomobject]@{ Inf = $inf; OriginalName = $orig; Class = $cls; Provider = $prov; Version = $ver }
    }
    return $packages
}

function Get-WODriverIdentity {
    <#
        What makes two driver store packages VERSIONS OF EACH OTHER rather than
        two unrelated drivers.

        The answer is the original INF name. 'alderlakepch-psystem.inf' at
        10.1.36.7 and the same file at 10.1.49.10 are the old and new copies of
        one driver, and pruning the older one is exactly the point of this step.

        Provider + class - which is what this used to group on - is NOT that.
        On this development machine 'INTEL|System' collects six packages whose
        version numbers are 2.2.10000.20, 11.7.0.1017, 2407.6.1.0, 10.1.49.10
        and 10.1.36.7: five different Intel system drivers for five different
        devices, which the step would have ranked against each other and deleted
        all but one of. pnputil refuses to delete a package that is bound to a
        present device, which is the only reason that was survivable - but a
        driver for hardware that is merely unplugged at the time (a dock, an
        external capture card, a printer) has no such protection.

        A package whose original name cannot be read returns an empty identity,
        and the caller treats that as "not identifiable, do not prune".
    #>
    param($Package)
    if (-not $Package -or -not $Package.OriginalName) { return '' }
    return $Package.OriginalName.Trim().ToLowerInvariant()
}

function ConvertFrom-WODriverVersion {
    <#
        Splits a pnputil "Driver Version" field - '06/14/2023 538.0.0.0' - into a
        date and a comparable numeric ordinal, so that superseded packages can be
        ranked without either half being guessed at.

        THIS MUST NOT USE [datetime]::Parse.
        pnputil writes that date in US month/day/year order. [datetime]::Parse
        reads it with the CURRENT CULTURE, and on any dd/MM culture - Turkish,
        German, French, most of the world - '06/21/2006' is month 21 and throws.
        The old code caught that and substituted DateTime.MinValue, so on those
        machines EVERY package in a group got the same sort key, Sort-Object
        returned them in an arbitrary order, and 'delete all but the first' then
        deleted whichever ones happened to sort late - potentially including the
        newest, i.e. the driver package currently bound to the device.

        The version number is the tiebreaker, and it was previously discarded
        altogether. It matters: several vendors ship every package with the same
        placeholder date (Intel uses 07/18/1968 across its whole chipset set), so
        the date alone cannot rank them at all.

        An unparseable field yields MinValue/0, which sorts last - the package is
        then a candidate for removal rather than the one kept, which is the safe
        direction: keeping one package too many wastes disk, keeping the wrong
        one breaks a device.
    #>
    param([string]$Version)

    $date    = [datetime]::MinValue
    $ordinal = [decimal]0

    if ($Version) {
        $parts = @($Version.Trim() -split '\s+')

        if ($parts.Count -ge 1) {
            $parsed = [datetime]::MinValue
            # The [string[]] cast is load-bearing. Handed a plain Object[],
            # PowerShell resolves this call to the single-format overload
            # instead, joins the array into one space-separated string, matches
            # nothing and quietly returns $false - so every date in the run
            # became MinValue, which is the exact failure this function exists
            # to prevent.
            [string[]]$formats = @('MM/dd/yyyy', 'M/d/yyyy', 'yyyy-MM-dd')
            if ([datetime]::TryParseExact($parts[0], $formats,
                    [System.Globalization.CultureInfo]::InvariantCulture,
                    [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                $date = $parsed
            }
        }

        # '538.0.0.0' -> one number that orders correctly, so that 10.0.26100.1
        # outranks 9.9.99999.9. Decimal rather than double: four fields scaled
        # by a million each reaches 10^24, and a double stops counting exactly
        # somewhere above 9*10^15, which would silently tie versions that differ.
        if ($parts.Count -ge 2) {
            $fields = @($parts[1] -split '\.')
            for ($i = 0; $i -lt [Math]::Min(4, $fields.Count); $i++) {
                $n = 0
                if ([int]::TryParse($fields[$i], [ref]$n) -and $n -ge 0) {
                    $ordinal += [decimal]$n * [decimal][Math]::Pow(1000000, 3 - $i)
                }
            }
        }
    }

    return [pscustomobject]@{ Date = $date; Ordinal = $ordinal }
}

function Remove-WOOldDrivers {
    $packages = $Script:WODriverPackages
    if (-not $packages) {
        $r = Invoke-WONative -FilePath 'pnputil.exe' -Arguments @('/enum-drivers') -SuccessCodes @(0, 1)
        $packages = ConvertFrom-WOPnpUtil -Text $r.Output
    }
    if (@($packages).Count -eq 0) {
        Write-WOLog 'Nothing to prune.' -Level INFO -Indent 1
        return
    }

    # Where the SAME driver (same original INF name) is in the store more than
    # once, remove all but the newest copy. Packages whose identity could not be
    # read are left alone rather than guessed at - see Get-WODriverIdentity.
    $groups = $packages |
              Where-Object { Get-WODriverIdentity -Package $_ } |
              Group-Object { Get-WODriverIdentity -Package $_ } |
              Where-Object { $_.Count -gt 1 }
    $removed = 0
    foreach ($g in $groups) {
        $sorted = $g.Group | Sort-Object -Property `
            @{ Expression = { (ConvertFrom-WODriverVersion -Version $_.Version).Date    }; Descending = $true }, `
            @{ Expression = { (ConvertFrom-WODriverVersion -Version $_.Version).Ordinal }; Descending = $true }
        $old = $sorted | Select-Object -Skip 1
        foreach ($o in $old) {
            if (-not (Assert-WOCanMutate ("remove superseded driver package {0} ({1} {2})" -f $o.Inf, $o.Provider, $o.Class))) { continue }
            $d = Invoke-WONative -FilePath 'pnputil.exe' -Arguments @('/delete-driver', $o.Inf) -SuccessCodes @(0, 259, 3010)
            if ($d.Success) {
                $removed++
                Add-WOJournalEntry -Kind 'file' -Target $o.Inf -Name 'driver-package' -OldValue $o.Version -Undo 'none' `
                                   -Note ("superseded package removed: {0} {1}" -f $o.Provider, $o.Class)
                Write-WOLog ("removed: {0} - {1} {2}" -f $o.Inf, $o.Provider, $o.Class) -Level INFO -Indent 1
            }
        }
    }
    if ($removed -eq 0) {
        Write-WOLog 'No superseded driver packages to remove.' -Level INFO -Indent 1
    } else {
        Write-WOLog ("{0} superseded driver package(s) removed." -f $removed) -Level OK -Indent 1
    }
}

function Show-WOGhostDevices {
    <#
        Devices still registered but not currently attached. Harmless in
        themselves, but a long tail of ghost network adapters is a classic
        cause of "the IP address is already in use by another adapter".
    #>
    $ghosts = @()
    try {
        $ghosts = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Unknown' })
    } catch { }

    if ($ghosts.Count -eq 0) {
        Write-WOLog 'No ghost devices registered.' -Level INFO -Indent 1
        return
    }

    Write-WOLog ("{0} device(s) registered but not attached." -f $ghosts.Count) -Level INFO -Indent 1
    $byClass = $ghosts | Group-Object Class | Sort-Object Count -Descending
    foreach ($g in ($byClass | Select-Object -First 6)) {
        Write-WOLog ("{0,-22} {1}" -f $g.Name, $g.Count) -Level DEBUG -Indent 2
    }

    $ghostNet = @($ghosts | Where-Object { $_.Class -eq 'Net' })
    if ($ghostNet.Count -ge 5) {
        Add-WOFinding -Title "$($ghostNet.Count) ghost network adapters are registered" -Severity 'Low' -Category 'Drivers' `
                      -Detail 'Old virtual and USB adapters accumulate and can hold on to IP configuration.' `
                      -Remedy 'Device Manager > View > Show hidden devices, then uninstall the greyed-out network adapters you no longer use.'
    }
}

function Test-WODriverVerifier {
    <#
        Driver Verifier left switched on after a debugging session slows the
        machine down substantially and nobody ever remembers turning it on.
    #>
    $r = Invoke-WONative -FilePath 'verifier.exe' -Arguments @('/query') -SuccessCodes @(0, 1, 2)
    if ($r.Output -match 'No drivers are currently verified|no settings') {
        Write-WOLog 'Driver Verifier is off (as it should be for normal use).' -Level INFO -Indent 1
        return
    }
    if ($r.Output -match 'Verified Drivers:|Level:') {
        Write-WOLog 'Driver Verifier is ACTIVE - this makes the whole system noticeably slower.' -Level WARN -Indent 1
        Add-WOFinding -Title 'Driver Verifier is enabled' -Severity 'Medium' -Category 'Performance' `
                      -Detail 'Verifier adds heavy checking to every driver call. It is a debugging tool, not a normal setting.' `
                      -Remedy 'Turn it off and restart: verifier /reset'
        Add-WOTip 'Driver Verifier is enabled and is slowing the machine down. Disable it with: verifier /reset (then restart).'
    }
}
