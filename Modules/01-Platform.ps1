# ============================================================================
#  01-Platform.ps1  -  Which Windows is this, really?
#
#  Loaded straight after 00-Core so that every later module can ask one
#  question - "does this machine even HAVE that?" - instead of writing settings
#  for features the edition never shipped and then reporting them as though
#  they had been turned off.
#
#  Three facts matter here, and Win32_OperatingSystem.Caption gives none of
#  them reliably:
#
#    * LTSC. Enterprise LTSC and IoT Enterprise LTSC ship without the Store,
#      Copilot, Recall, Widgets, Spotlight and almost every inbox app. A large
#      part of a general-purpose optimiser is a no-op there, and printing
#      "Copilot disabled" on a machine that never had Copilot is a claim the
#      operator has no way to check and no reason to believe.
#
#    * The servicing channel and when it ends. An out-of-support build is the
#      single most valuable finding a maintenance tool can produce, and the one
#      thing no amount of clean-up fixes.
#
#    * IoT versus non-IoT. Identical binaries, near-identical EditionID, very
#      different lifetimes: IoT Enterprise LTSC 2024 is serviced until 2034,
#      plain Enterprise LTSC 2024 until 2029. Reporting the wrong one of those
#      two is a five-year error.
#
#  Caption is localised, carries marketing words ('Evaluation', 'N') and does
#  not reliably contain the word 'LTSC' at all, so everything below is decided
#  from EditionID, the build number and InstallationType.
#
#  Presence beats edition wherever presence can be probed cheaply. The edition
#  tells you what Microsoft shipped; it does not tell you what an administrator
#  added afterwards, and plenty of LTSC machines have the Store, Edge or winget
#  installed by hand. Get-WOPlatform answers "what is this?"; Get-WOAiSurface
#  answers "what is actually installed?" - and the modules that change things
#  consult the second one.
# ============================================================================

$Script:WOPlatform  = $null
$Script:WOAiSurface = $null

# Build -> LTSC release year. The build number is the servicing baseline; the
# year is what people search for and what the documentation is filed under.
$Script:WOLtscBuilds = @{
    10240 = 2015
    14393 = 2016
    17763 = 2019
    19044 = 2021
    26100 = 2024
}

# EditionID -> the name a human uses. EditionID is stable, non-localised and
# survives in-place upgrades, which is why it and not Caption is the key.
$Script:WOEditionNames = @{
    'Core'                     = 'Home'
    'CoreN'                    = 'Home N'
    'CoreSingleLanguage'       = 'Home Single Language'
    'CoreCountrySpecific'      = 'Home Country Specific'
    'Professional'             = 'Pro'
    'ProfessionalN'            = 'Pro N'
    'ProfessionalEducation'    = 'Pro Education'
    'ProfessionalWorkstation'  = 'Pro for Workstations'
    'Education'                = 'Education'
    'EducationN'               = 'Education N'
    'Enterprise'               = 'Enterprise'
    'EnterpriseN'              = 'Enterprise N'
    'EnterpriseS'              = 'Enterprise LTSC'
    'EnterpriseSN'             = 'Enterprise LTSC N'
    'EnterpriseG'              = 'Enterprise G'
    'EnterpriseGN'             = 'Enterprise G N'
    'IoTEnterprise'            = 'IoT Enterprise'
    'IoTEnterpriseK'           = 'IoT Enterprise K'
    'IoTEnterpriseS'           = 'IoT Enterprise LTSC'
    'IoTEnterpriseSK'          = 'IoT Enterprise LTSC K'
    'IoTUAP'                   = 'IoT Core'
    'CloudEdition'             = 'SE'
    'CloudEditionN'            = 'SE N'
    'ServerStandard'           = 'Server Standard'
    'ServerDatacenter'         = 'Server Datacenter'
    'ServerStandardEval'       = 'Server Standard (evaluation)'
    'ServerDatacenterEval'     = 'Server Datacenter (evaluation)'
}

function Get-WOEditionBase {
    <#
        The EditionID with the evaluation-media suffix removed.

        Evaluation media really does carry it in EditionID - this machine
        reports 'IoTEnterpriseSEval' - and every classification below is written
        against the base name. Without stripping it first, an IoT Enterprise
        LTSC 2024 evaluation install is not recognised as LTSC at all: it falls
        through to the General Availability branch, is told its support ends in
        2027 instead of 2034, and is offered Copilot and Recall steps for a
        surface its image does not contain.

        Kept separate from the raw value rather than overwriting it, because
        'this is evaluation media' is itself worth reporting - it stops booting
        when the period ends and cannot be upgraded in place.
    #>
    param([string]$EditionId)
    if (-not $EditionId) { return '' }
    return ($EditionId -replace 'Eval$', '')
}

function Test-WOLtscEdition {
    <#
        Is this EditionID an LTSC/LTSB one?

        The whole distinction lives in a single trailing 'S': EnterpriseS and
        IoTEnterpriseS are LTSC, while Enterprise and IoTEnterprise are the
        ordinary General Availability builds. 'EnterpriseG' (the Chinese
        government edition) is deliberately not matched - it is not LTSC and
        shares none of its servicing behaviour.

        The evaluation suffix is stripped first, so IoTEnterpriseSEval is
        recognised as the LTSC edition it is.
    #>
    param([string]$EditionId)
    if (-not $EditionId) { return $false }
    return ((Get-WOEditionBase $EditionId) -match '^(IoT)?EnterpriseS(NK|N|K)?$')
}

function Get-WOEditionTier {
    <#
        Which of the six behavioural families this edition belongs to.

        Modules need this constantly and the EditionID alone is a poor thing to
        branch on: there are twenty-eight of them, they differ in ways that do
        not matter (N, K, Single Language) and the ways that do matter are not
        visible in the string. The tiers are the distinctions that actually
        change what a maintenance tool should do:

            Home        no Group Policy editor, no BitLocker, no Hyper-V, no
                        Sandbox, telemetry level 0 silently treated as 1, and
                        the full consumer surface - Spotlight, suggested apps,
                        Copilot, Widgets - shipped and enabled
            Pro         all of the above except the missing features; policy
                        registry values apply, telemetry 0 still becomes 1
            Enterprise  telemetry 0 honoured, consumer surface present but
                        usually already managed; Education behaves the same
            LTSC        no Store, Copilot, Recall, Widgets or Spotlight in the
                        image at all, telemetry 0 honoured, five- or ten-year
                        servicing
            Server      no desktop consumer surface, different servicing, and
                        several steps that make no sense at all
            Unknown     claim nothing and change nothing edition-specific

        The order of the tests matters. IoTEnterpriseS has to be recognised as
        LTSC before 'Enterprise' matches it, and CloudEdition (Windows SE) is
        grouped with Home because it is Home with more taken away, never less.
    #>
    param([string]$EditionId)

    if (-not $PSBoundParameters.ContainsKey('EditionId')) { $EditionId = Get-WOWindowsEdition }
    if (-not $EditionId) { return 'Unknown' }

    # Evaluation media carries the suffix in EditionID itself, and every test
    # below is written against the base name.
    $base = Get-WOEditionBase $EditionId

    if ($base -match '^Server')                     { return 'Server' }
    if (Test-WOLtscEdition -EditionId $base)        { return 'LTSC' }
    if ($base -match '^(Core|CloudEdition)')        { return 'Home' }
    if ($base -match '^Professional')               { return 'Pro' }
    if ($base -match 'Enterprise|Education')        { return 'Enterprise' }
    return 'Unknown'
}

function Get-WOSupportEndDate {
    <#
        End of servicing for a given build, as published by Microsoft.

        Deliberately a lookup table and not a formula: the lifetimes are not
        derivable from anything on the machine. IoT LTSC gets ten years, plain
        LTSC five, and on the General Availability channel the date depends on
        the edition family as well (Enterprise and Education get twelve months
        longer than Home and Pro on the same build).

        A build that is not listed returns $null, and $null is reported as
        'unknown'. Extrapolating here would produce the one kind of finding
        that is worse than no finding at all: a confident, wrong claim that a
        perfectly supported machine is out of support.
    #>
    param(
        [int]$Build,
        [bool]$IsLtsc,
        [bool]$IsIoT,
        [bool]$IsEnterpriseFamily
    )

    if ($IsLtsc) {
        switch ($Build) {
            10240 { return [datetime]'2025-10-14' }                                                    # LTSB 2015
            14393 { return [datetime]'2026-10-13' }                                                    # LTSB 2016
            17763 { return [datetime]'2029-01-09' }                                                    # LTSC 2019
            19044 { return $(if ($IsIoT) { [datetime]'2032-01-13' } else { [datetime]'2027-01-12' }) } # LTSC 2021
            26100 { return $(if ($IsIoT) { [datetime]'2034-10-10' } else { [datetime]'2029-10-09' }) } # LTSC 2024
        }
        return $null
    }

    switch ($Build) {
        19045 { return [datetime]'2025-10-14' }                                                                     # Windows 10 22H2, all editions
        22000 { return $(if ($IsEnterpriseFamily) { [datetime]'2024-10-08' } else { [datetime]'2023-10-10' }) }      # Windows 11 21H2
        22621 { return $(if ($IsEnterpriseFamily) { [datetime]'2025-10-14' } else { [datetime]'2024-10-08' }) }      # Windows 11 22H2
        22631 { return $(if ($IsEnterpriseFamily) { [datetime]'2026-11-10' } else { [datetime]'2025-11-11' }) }      # Windows 11 23H2
        26100 { return $(if ($IsEnterpriseFamily) { [datetime]'2027-10-12' } else { [datetime]'2026-10-13' }) }      # Windows 11 24H2
        26200 { return $(if ($IsEnterpriseFamily) { [datetime]'2028-10-10' } else { [datetime]'2027-10-12' }) }      # Windows 11 25H2
    }
    return $null
}

function Get-WOPlatform {
    <#
        The cached identity of this installation. Cheap: registry and one CIM
        query, no DISM and no Appx enumeration, so it is safe to call from
        anywhere including the read-only status dashboard.

        -Refresh recomputes it. Only the self-test needs that, to check the
        classification of editions this machine does not have.
    #>
    param([switch]$Refresh)

    if ($Script:WOPlatform -and -not $Refresh) { return $Script:WOPlatform }

    $cv = $null
    try { $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop } catch { }

    $edition = Get-WOWindowsEdition
    $product = if ($cv -and $cv.ProductName) { [string]$cv.ProductName } else { '' }
    $display = ''
    if ($cv) {
        if ($cv.DisplayVersion)  { $display = [string]$cv.DisplayVersion }
        elseif ($cv.ReleaseId)   { $display = [string]$cv.ReleaseId }
    }

    $build = 0
    if ($cv -and $cv.CurrentBuildNumber) { [void][int]::TryParse([string]$cv.CurrentBuildNumber, [ref]$build) }
    if ($build -eq 0) {
        try { $build = [int](Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).BuildNumber } catch { }
    }
    $ubr = 0
    if ($cv -and $null -ne $cv.UBR) { [void][int]::TryParse([string]$cv.UBR, [ref]$ubr) }

    $installType = ''
    if ($cv -and $cv.InstallationType) { $installType = [string]$cv.InstallationType }

    # --- Classification ------------------------------------------------------
    # Everything is decided from the BASE edition, i.e. with any evaluation
    # suffix removed. 'IoTEnterpriseSEval' is IoT Enterprise LTSC that happens
    # to be evaluation media; classifying it as anything else gets its whole
    # servicing lifetime wrong.
    $editionBase = Get-WOEditionBase $edition
    $isServer   = ($installType -match 'Server') -or ($editionBase -match '^Server') -or ($product -match 'Server')
    $isLtsc     = Test-WOLtscEdition -EditionId $editionBase
    $isIoT      = ($editionBase -match '^IoT')
    $isEntFam   = ($editionBase -match 'Enterprise|Education') -or $isServer
    $isN        = ($editionBase -match 'N$')

    # 22000 is the first Windows 11 build. Server has its own numbering, so it
    # is classified by installation type instead and never as "Windows 11".
    $isWin11 = (-not $isServer) -and ($build -ge 22000)
    $isWin10 = (-not $isServer) -and ($build -ge 10240) -and ($build -lt 22000)

    $ltscYear = 0
    if ($isLtsc -and $Script:WOLtscBuilds.ContainsKey($build)) { $ltscYear = $Script:WOLtscBuilds[$build] }

    # Evaluation media shows up in both places: as a suffix on EditionID and as
    # a word in ProductName. Reported, never acted on.
    $isEval = (($product -match 'Evaluation') -or ($edition -match 'Eval$'))

    $channel = if ($isServer) { 'Server' }
               elseif ($isLtsc) { 'LTSC' }
               else { 'General Availability' }

    # --- Friendly name -------------------------------------------------------
    $family = if ($isServer) { 'Windows Server' } elseif ($isWin11) { 'Windows 11' } elseif ($isWin10) { 'Windows 10' } else { 'Windows' }
    # The table is keyed on base names. Falling back to the raw EditionID here
    # is what produced "Windows 11 IoTEnterpriseSEval" instead of
    # "Windows 11 IoT Enterprise LTSC 2024 (evaluation)".
    $edName = if ($editionBase -and $Script:WOEditionNames.ContainsKey($editionBase)) {
                  $Script:WOEditionNames[$editionBase]
              } else { $editionBase }
    $name   = ($family + $(if ($edName) { " $edName" } else { '' })).Trim()
    if ($ltscYear -gt 0) { $name += " $ltscYear" }
    if ($isEval)         { $name += ' (evaluation)' }

    # --- Support lifecycle ---------------------------------------------------
    $supportEnd = Get-WOSupportEndDate -Build $build -IsLtsc $isLtsc -IsIoT $isIoT -IsEnterpriseFamily $isEntFam
    $daysLeft   = $null
    $expired    = $false
    if ($supportEnd) {
        $daysLeft = [int][Math]::Floor(($supportEnd - (Get-Date).Date).TotalDays)
        $expired  = ($daysLeft -lt 0)
    }

    $Script:WOPlatform = [pscustomobject]@{
        EditionId          = $edition
        EditionBase        = $editionBase
        EditionName        = $edName
        ProductName        = $product
        Name               = $name
        DisplayVersion     = $display
        Build              = $build
        Ubr                = $ubr
        InstallationType   = $installType
        Channel            = $channel
        Tier               = (Get-WOEditionTier -EditionId $edition)

        IsWindows11        = $isWin11
        IsWindows10        = $isWin10
        IsServer           = $isServer
        IsLtsc             = $isLtsc
        IsIoT              = $isIoT
        IsEnterpriseFamily = $isEntFam
        IsN                = $isN
        IsEvaluation       = $isEval
        LtscRelease        = $ltscYear

        SupportEnds        = $supportEnd
        SupportDaysLeft    = $daysLeft
        IsOutOfSupport     = $expired
    }
    return $Script:WOPlatform
}

function Get-WOAiSurface {
    <#
        What Copilot / Recall / Widgets surface is actually PRESENT on this
        machine, as opposed to what the edition implies.

        The edition is a strong prior and a poor rule. LTSC ships without any
        of these, but an administrator can install the Store and pull Copilot
        down afterwards; equally, a Pro machine that has already been debloated
        has none of them left. Anything that removes an app or deletes data
        must go by what is here, not by what Microsoft shipped.

        The Recall optional-feature probe is the slow part (DISM, roughly a
        second) so the whole thing is computed once and cached.
    #>
    param([switch]$Refresh)

    if ($Script:WOAiSurface -and -not $Refresh) { return $Script:WOAiSurface }

    $plat = Get-WOPlatform

    # --- Appx presence -------------------------------------------------------
    # One enumeration, several answers. -AllUsers needs elevation and throws in
    # some locked-down contexts, so it degrades to the current user rather than
    # failing the whole probe.
    $packages = @()
    try   { $packages = @(Get-AppxPackage -AllUsers -ErrorAction Stop | Select-Object -ExpandProperty Name) }
    catch { try { $packages = @(Get-AppxPackage -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name) } catch { } }

    $hasStore    = [bool](@($packages | Where-Object { $_ -like 'Microsoft.WindowsStore*' }).Count)
    $hasWidgets  = [bool](@($packages | Where-Object { $_ -like 'MicrosoftWindows.Client.WebExperience*' }).Count)
    $copilotPkgs = @($packages | Where-Object {
            $_ -like 'Microsoft.Copilot*' -or
            $_ -like 'Microsoft.Windows.Ai.Copilot.Provider*' -or
            $_ -like 'MicrosoftWindows.Client.CoPilot*'
        })

    # --- Recall optional feature --------------------------------------------
    # The authoritative answer. Recall is an optional Windows feature that only
    # exists in the image on 24H2+ client builds; on anything else the query
    # returns nothing at all, which is exactly the answer we want.
    $recallFeature = $null
    $recallState   = ''
    if ($plat.Build -ge 26100 -and -not $plat.IsServer) {
        try {
            $recallFeature = Get-WindowsOptionalFeature -Online -FeatureName 'Recall' -ErrorAction Stop
            if ($recallFeature) { $recallState = [string]$recallFeature.State }
        } catch { }
    }

    # --- Recall data on disk -------------------------------------------------
    # Measured, not merely located. "Recall is off" and "Recall is off and the
    # 14 GB of screenshots it took while it was on are still on the disk" are
    # very different states, and only the second one is worth acting on.
    $stores    = @(Get-WORecallDataDetail)
    $dataPaths = @($stores | ForEach-Object { $_.Path })
    $dataBytes = [double]0
    $dataItems = 0
    foreach ($s in $stores) { $dataBytes += $s.Bytes; $dataItems += $s.Snapshots }

    # --- Copilot: shipped in this build at all? ------------------------------
    # Copilot arrived in 23H2 (22631) and was backported to 22H2 (22621). It
    # has never been part of any LTSC or Server image.
    $copilotShipped = (-not $plat.IsServer) -and (-not $plat.IsLtsc) -and ($plat.Build -ge 22621)

    # Click to Do is Recall's sibling on 24H2+: same WindowsAI policy branch,
    # same absence from every LTSC and Server image. There is no cheap probe
    # for it the way there is for Recall, so this one is decided by edition.
    $clickToDoShipped = (-not $plat.IsServer) -and (-not $plat.IsLtsc) -and ($plat.Build -ge 26100)

    # Recall arrived in 24H2 and has never been in an LTSC or Server image.
    # This is the edition-level answer, used when the authoritative one is not
    # available: Get-WindowsOptionalFeature needs elevation, so an unelevated
    # probe cannot tell "not in the image" from "not allowed to look".
    $recallShipped = (-not $plat.IsServer) -and (-not $plat.IsLtsc) -and ($plat.Build -ge 26100)

    $Script:WOAiSurface = [pscustomobject]@{
        HasStore          = $hasStore
        HasWinget         = [bool](Get-Command winget.exe -ErrorAction SilentlyContinue)
        AppxCount         = $packages.Count

        CopilotShipped    = $copilotShipped
        CopilotPackages   = $copilotPkgs
        CopilotPresent    = ($copilotShipped -or $copilotPkgs.Count -gt 0)

        RecallShipped     = $recallShipped
        RecallFeature     = ($null -ne $recallFeature)
        RecallState       = $recallState
        RecallEnabled     = ($recallState -eq 'Enabled')
        RecallStores      = $stores
        RecallDataPaths   = $dataPaths
        RecallDataBytes   = $dataBytes
        RecallSnapshots   = $dataItems

        # Deliberately NOT "a CoreAIPlatform.00 folder exists". Windows leaves
        # that folder behind empty on machines that have never run Recall, so
        # presence of the folder proves nothing; presence of BYTES in it proves
        # a great deal. Three independent pieces of evidence, any of which is
        # enough: the optional feature is in the image, the edition ships it, or
        # there are actual snapshots on disk.
        RecallPresent     = (($null -ne $recallFeature) -or $recallShipped -or ($dataBytes -gt 0))
        RecallHasData     = ($dataBytes -gt 0)

        ClickToDoShipped  = $clickToDoShipped
        WidgetsPresent    = $hasWidgets
    }
    return $Script:WOAiSurface
}

function Get-WORecallDataDetail {
    <#
        Every Recall store on this machine with its size and snapshot count.

        The snapshot count comes from ImageStore\, which is where the captured
        screens themselves live; the searchable text sits in a SQLite database
        beside it. Counting the images rather than every file under the tree
        keeps the number meaning the thing an operator will read it as - "this
        many pictures of my screen exist" - rather than an implementation total
        that happens to include index pages.

        Sizing is the expensive part, so this is called once by Get-WOAiSurface
        and everything else reads the cached result.
    #>
    $out = @()
    foreach ($p in (Get-WORecallDataPath)) {
        $bytes = [double]0
        $shots = 0
        try { $bytes = Get-WOFolderSize $p } catch { }
        try {
            $shots = @(Get-ChildItem -LiteralPath $p -Recurse -Force -File -ErrorAction SilentlyContinue |
                       Where-Object { $_.DirectoryName -like '*\ImageStore*' }).Count
        } catch { }

        # Which profile is this? Under elevation the administrator's own store
        # is rarely the interesting one, and "3 stores found" says nothing until
        # it says whose.
        $owner = ''
        try {
            $m = [regex]::Match($p, '(?i)^(.*)\\AppData\\Local\\CoreAIPlatform\.00$')
            if ($m.Success) { $owner = Split-Path $m.Groups[1].Value -Leaf }
        } catch { }

        $out += [pscustomobject]@{
            Path      = $p
            Owner     = $owner
            Bytes     = $bytes
            Snapshots = $shots
        }
    }
    # Same trap as Get-WORecallDataPath: ",@()" is not an empty array.
    if ($out.Count -eq 0) { return @() }
    return , $out
}

function Get-WORecallDataPath {
    <#
        Every Recall store on this machine, one per user profile that has one.

        Recall keeps its screenshots and its searchable index under
        %LOCALAPPDATA%\CoreAIPlatform.00\UKP\<guid>\ - the screenshots in
        ImageStore\ and the extracted text in a SQLite database beside it. That
        is the whole of it: deleting the CoreAIPlatform.00 tree removes every
        snapshot Recall has ever taken.

        Every profile is checked, not just the current one. Under elevation the
        current user is the administrator, which on most machines is not the
        person whose screen was being recorded.
    #>
    $found = @()

    $roots = @()
    try { $roots += [Environment]::GetFolderPath('UserProfile') } catch { }
    try { $roots += @(Get-WOAllUserProfilePaths) } catch { }

    foreach ($root in ($roots | Where-Object { $_ } | Sort-Object -Unique)) {
        $p = Join-Path $root 'AppData\Local\CoreAIPlatform.00'
        try {
            if ((Test-Path -LiteralPath $p) -and $found -notcontains $p) { $found += $p }
        } catch { }
    }

    # The unary comma stops a single path being unrolled into a bare string on
    # the way out - but applied to an EMPTY list it does the opposite of what it
    # looks like: ",@()" is an array of length one whose element is the empty
    # array, so "no Recall store anywhere" came back as one phantom store with
    # no path. That is what made RecallPresent true on a machine that has never
    # had Recall, which in turn ran the whole Recall section on LTSC.
    if ($found.Count -eq 0) { return @() }
    return , $found
}

function Test-WOPlatformSupports {
    <#
        Does this installation ship the named surface?

        Used to decide whether a step is worth running and, more importantly,
        how to describe the outcome. A tool that reports "Widgets disabled" on
        LTSC teaches the operator to distrust everything else it says.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('StoreApps', 'Store', 'Winget', 'Copilot', 'Recall', 'RecallData', 'ClickToDo', 'Widgets',
                     'Cortana', 'Spotlight', 'GameBar', 'ConsumerFeatures',
                     'BitLocker', 'GroupPolicy', 'Sandbox', 'HyperV')]
        [string]$Feature
    )

    $plat = Get-WOPlatform

    switch ($Feature) {
        # The Appx platform itself. Present on client LTSC (it has to be, the
        # shell is built on it) but absent from Server Core.
        'StoreApps'        { return (-not ($plat.InstallationType -match 'Core')) }
        'Store'            { return (Get-WOAiSurface).HasStore }
        'Winget'           { return (Get-WOAiSurface).HasWinget }
        'Copilot'          { return (Get-WOAiSurface).CopilotPresent }
        'Recall'           { return (Get-WOAiSurface).RecallPresent }
        # The purge step is gated on there being something to purge, not on
        # Recall existing. They are different questions: a machine can have
        # Recall with no snapshots yet, and a machine that has since been moved
        # to LTSC can have snapshots with no Recall.
        'RecallData'       { return (Get-WOAiSurface).RecallHasData }
        'ClickToDo'        { return (Get-WOAiSurface).ClickToDoShipped }
        'Widgets'          { return (Get-WOAiSurface).WidgetsPresent }
        # Cortana was removed as an app in Windows 11 23H2 and was never in any
        # LTSC image; the search-integration policies still apply on 10.
        'Cortana'          { return ((-not $plat.IsLtsc) -and (-not $plat.IsServer) -and ($plat.Build -lt 22631)) }
        # Spotlight, suggested content and the consumer app pushes are all part
        # of the consumer experience that LTSC and Server exist to not have.
        'Spotlight'        { return ((-not $plat.IsLtsc) -and (-not $plat.IsServer)) }
        'ConsumerFeatures' { return ((-not $plat.IsLtsc) -and (-not $plat.IsServer)) }
        'GameBar'          { return ((-not $plat.IsLtsc) -and (-not $plat.IsServer)) }

        # --- Edition-gated Windows features ---------------------------------
        # Home is the whole of the distinction here. It has no BitLocker (only
        # the far more limited automatic Device Encryption, which has no
        # management surface), no Local Group Policy Editor, no Sandbox and no
        # Hyper-V. Auditing a machine for something its edition cannot have and
        # then reporting the absence as a weakness is how a security score
        # stops being worth reading.
        'BitLocker'        { return ($plat.Tier -ne 'Home') }
        'GroupPolicy'      { return ($plat.Tier -ne 'Home') }
        'Sandbox'          { return (($plat.Tier -ne 'Home') -and (-not $plat.IsServer)) }
        'HyperV'           { return ($plat.Tier -ne 'Home') }
    }
    return $true
}

function Get-WOSurfaceAbsenceReason {
    <#
        One sentence saying WHY a surface is missing, for the skip line of a
        step that was gated on it.

        "Skipped" on its own is the least useful word a maintenance tool can
        print. "Windows Recall is not part of the IoT Enterprise LTSC image"
        is a complete answer that nobody has to go and check.
    #>
    param([Parameter(Mandatory = $true)][string]$Feature)

    $plat = Get-WOPlatform
    $name = if ($plat.Name) { $plat.Name } else { 'this installation' }

    switch ($Feature) {
        'Store'     { return "the Microsoft Store is not installed on $name" }
        'Winget'    { return 'winget (App Installer) is not installed' }
        'Copilot'   { return "Windows Copilot is not part of $name" }
        'Recall'    { return "Windows Recall is not present on $name (not in the image, and no stored snapshots)" }
        'RecallData' { return 'Recall has no stored snapshots on this machine - there is nothing to delete' }
        'ClickToDo' { return "Click to Do is not part of $name" }
        'Widgets'   { return "the Widgets package is not installed on $name" }
        'Cortana'   { return "Cortana is not part of $name" }
        'Spotlight'        { return "Windows Spotlight is not part of $name" }
        'ConsumerFeatures' { return "the suggested-content and consumer app surface is not part of $name" }
        'GameBar'          { return "the Xbox Game Bar is not part of $name" }
        'StoreApps'        { return 'this installation has no Appx/Store application platform' }
        'BitLocker' { return 'BitLocker is not available on the Home edition (it ships Device Encryption instead)' }
        'GroupPolicy' { return 'the Home edition has no Group Policy editor' }
        'Sandbox'   { return 'Windows Sandbox is not available on the Home edition' }
        'HyperV'    { return 'Hyper-V is not available on the Home edition' }
    }
    return "$Feature is not present on $name"
}

function Write-WOPlatformSummary {
    <#
        Two lines in the log and, when the build is near or past its end of
        servicing, one finding. Called from preflight, so it is the first thing
        in every run log - which is where you want it when a support bundle
        arrives and the first question is "what is this machine?".
    #>
    $p = Get-WOPlatform

    $verParts = @()
    if ($p.DisplayVersion) { $verParts += $p.DisplayVersion }
    $verParts += ("build {0}{1}" -f $p.Build, $(if ($p.Ubr) { ".$($p.Ubr)" } else { '' }))

    Write-WOLog ("Platform   : {0}  [{1}]" -f $p.Name, ($verParts -join ', ')) -Level INFO -Indent 1
    Write-WOLog ("Channel    : {0}  (EditionID: {1}, tier: {2})" -f $p.Channel, $(if ($p.EditionId) { $p.EditionId } else { 'unknown' }), $p.Tier) -Level INFO -Indent 1

    # One sentence per tier, said once, in advance. It is the explanation for
    # every "not applicable on this edition" line that follows, and having it at
    # the top of the log is the difference between a reader trusting those lines
    # and a reader suspecting the tool simply did not work.
    switch ($p.Tier) {
        'LTSC' {
            Write-WOLog 'LTSC detected: no Store, Copilot, Recall, Widgets or Spotlight in this image. Steps that target them will say so rather than pretend to act.' -Level INFO -Indent 1
        }
        'Home' {
            Write-WOLog 'Home edition: no BitLocker, Group Policy editor, Sandbox or Hyper-V, and telemetry level 0 is treated as 1. The full consumer surface is present, so the privacy steps have the most to do here.' -Level INFO -Indent 1
        }
        'Pro' {
            Write-WOLog 'Pro edition: policy values apply, but telemetry level 0 is still treated as 1 - only Enterprise, Education and LTSC honour it.' -Level DEBUG -Indent 1
        }
        'Enterprise' {
            Write-WOLog 'Enterprise/Education edition: telemetry level 0 is honoured in full.' -Level DEBUG -Indent 1
        }
    }
    if ($p.IsServer) {
        Write-WOLog 'Server installation: the desktop-oriented steps are reported as not applicable.' -Level INFO -Indent 1
    }
    if ($p.IsEvaluation) {
        Write-WOLog 'This is evaluation media. It stops booting when the evaluation period ends; it cannot be upgraded to a licensed edition in place.' -Level WARN -Indent 1
    }

    # --- Support lifecycle ---------------------------------------------------
    if ($null -eq $p.SupportEnds) {
        Write-WOLog ("Support    : end-of-servicing date unknown for build {0}." -f $p.Build) -Level DEBUG -Indent 1
        return
    }

    $ends = $p.SupportEnds.ToString('dd/MM/yyyy')
    if ($p.IsOutOfSupport) {
        Write-WOLog ("Support    : ENDED on {0} - this build receives no further security updates." -f $ends) -Level ERR -Indent 1
        Add-WOFinding -Title ("{0} is out of support (ended {1})" -f $p.Name, $ends) -Severity 'Critical' -Category 'System' `
                      -Detail ("Build {0} stopped receiving security updates {1} day(s) ago. No amount of maintenance substitutes for a patched operating system." -f $p.Build, [Math]::Abs($p.SupportDaysLeft)) `
                      -Remedy $(if ($p.IsLtsc) {
                            'Move to a serviced LTSC release, or to the General Availability channel if this machine no longer needs LTSC.'
                        } else {
                            'Install the current feature update, or upgrade the edition if this build is the last one this hardware supports.'
                        })
    } elseif ($p.SupportDaysLeft -le 180) {
        Write-WOLog ("Support    : ends on {0} - {1} day(s) left." -f $ends, $p.SupportDaysLeft) -Level WARN -Indent 1
        Add-WOFinding -Title ("Security updates for this build end in {0} days ({1})" -f $p.SupportDaysLeft, $ends) -Severity 'Medium' -Category 'System' `
                      -Detail ("{0}, build {1}." -f $p.Name, $p.Build) `
                      -Remedy 'Plan the feature update now; it is a great deal easier before the deadline than after it.'
    } else {
        Write-WOLog ("Support    : serviced until {0} ({1} days)." -f $ends, $p.SupportDaysLeft) -Level INFO -Indent 1
    }
}
