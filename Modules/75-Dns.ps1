# ============================================================================
#  75-Dns.ps1  -  DNS configuration, encryption (DoH) and leak protection
#
#  DECISION LOGIC
#  --------------
#  1) The adapter ALREADY has a manually entered (static) DNS  -> NEVER ASKED.
#     That DNS is kept exactly as it is; only improvements are layered on top:
#     DoH encryption, IPv4/IPv6 consistency, cache and leak settings.
#  2) A choice was made through this tool before                -> NEVER ASKED.
#     The saved preference is silently reapplied and verified.
#  3) DNS is automatic (DHCP/router) and no preference exists   -> offer a choice.
#     In -Silent mode nothing is changed.
#
#  SAFETY: after changing DNS, name resolution is tested. If it fails, the
#  previous setting is restored IMMEDIATELY - nobody is left without internet.
# ============================================================================

# ---------------------------------------------------------------------------
#  Provider definitions
# ---------------------------------------------------------------------------
$Script:WODnsPresets = [ordered]@{
    'Cloudflare' = @{
        Name  = 'Cloudflare'
        Note  = 'The fastest general-purpose resolver. No filtering, privacy-focused.'
        V4    = @('1.1.1.1', '1.0.0.1')
        V6    = @('2606:4700:4700::1111', '2606:4700:4700::1001')
        Doh   = 'https://cloudflare-dns.com/dns-query'
        Block = 'none'
    }
    'CloudflareSecurity' = @{
        Name  = 'Cloudflare - Malware Blocking'
        Note  = 'Cloudflare speed plus malware and phishing blocking.'
        V4    = @('1.1.1.2', '1.0.0.2')
        V6    = @('2606:4700:4700::1112', '2606:4700:4700::1002')
        Doh   = 'https://security.cloudflare-dns.com/dns-query'
        Block = 'malware'
    }
    'CloudflareFamily' = @{
        Name  = 'Cloudflare - Family Protection'
        Note  = 'Malware plus adult content blocking.'
        V4    = @('1.1.1.3', '1.0.0.3')
        V6    = @('2606:4700:4700::1113', '2606:4700:4700::1003')
        Doh   = 'https://family.cloudflare-dns.com/dns-query'
        Block = 'malware + adult content'
    }
    'Quad9' = @{
        Name  = 'Quad9'
        Note  = 'Blocks malicious domains and validates DNSSEC. Run by a Swiss non-profit foundation.'
        V4    = @('9.9.9.9', '149.112.112.112')
        V6    = @('2620:fe::fe', '2620:fe::9')
        Doh   = 'https://dns.quad9.net/dns-query'
        Block = 'malware + DNSSEC'
    }
    'Quad9ECS' = @{
        Name  = 'Quad9 (with ECS)'
        Note  = 'Quad9 protection plus location hints for CDN routing. Slightly faster, slightly less private.'
        V4    = @('9.9.9.11', '149.112.112.11')
        V6    = @('2620:fe::11', '2620:fe::fe:11')
        Doh   = 'https://dns11.quad9.net/dns-query'
        Block = 'malware + DNSSEC'
    }
    'Quad9Unsecured' = @{
        Name  = 'Quad9 (unfiltered)'
        Note  = 'Quad9 infrastructure with no blocking at all.'
        V4    = @('9.9.9.10', '149.112.112.10')
        V6    = @('2620:fe::10', '2620:fe::fe:10')
        Doh   = 'https://dns10.quad9.net/dns-query'
        Block = 'none'
    }
    'AdGuard' = @{
        Name  = 'AdGuard DNS - Ad Blocking'
        Note  = 'Blocks adverts and trackers at the network level, for every device, with no browser extension.'
        V4    = @('94.140.14.14', '94.140.15.15')
        V6    = @('2a10:50c0::ad1:ff', '2a10:50c0::ad2:ff')
        Doh   = 'https://dns.adguard-dns.com/dns-query'
        Block = 'ads + trackers + malware'
    }
    'AdGuardFamily' = @{
        Name  = 'AdGuard DNS - Family'
        Note  = 'Ad and tracker blocking plus adult content filtering and safe search.'
        V4    = @('94.140.14.15', '94.140.15.16')
        V6    = @('2a10:50c0::bad1:ff', '2a10:50c0::bad2:ff')
        Doh   = 'https://family.adguard-dns.com/dns-query'
        Block = 'ads + trackers + adult content'
    }
    'Mullvad' = @{
        Name  = 'Mullvad DNS - Ad Blocking'
        Note  = 'Independent, no-logging provider that blocks adverts and trackers.'
        V4    = @('194.242.2.3')
        V6    = @('2a07:e340::3')
        Doh   = 'https://adblock.dns.mullvad.net/dns-query'
        Block = 'ads + trackers'
    }
    'ControlD' = @{
        Name  = 'Control D - Ads and Trackers'
        Note  = 'Free profile blocking adverts, trackers and malware.'
        V4    = @('76.76.2.2', '76.76.10.2')
        V6    = @('2606:1a40::2', '2606:1a40:1::2')
        Doh   = 'https://freedns.controld.com/p2'
        Block = 'ads + trackers + malware'
    }
    'Dns0' = @{
        Name  = 'dns0.eu'
        Note  = 'European, free, non-profit. GDPR compliant and does not log.'
        V4    = @('193.110.81.0', '185.253.5.0')
        V6    = @('2a0f:fc80::', '2a0f:fc81::')
        Doh   = 'https://dns0.eu'
        Block = 'malware'
    }
    'Dns0Zero' = @{
        Name  = 'dns0.eu ZERO - Aggressive Blocking'
        Note  = 'The ZERO profile aggressively blocks newly registered domains, crypto scams and malicious content.'
        V4    = @('193.110.81.9', '185.253.5.9')
        V6    = @('2a0f:fc80::9', '2a0f:fc81::9')
        Doh   = 'https://zero.dns0.eu'
        Block = 'malware (aggressive)'
    }
    'Google' = @{
        Name  = 'Google Public DNS'
        Note  = 'Very widely used and reliable. No filtering.'
        V4    = @('8.8.8.8', '8.8.4.4')
        V6    = @('2001:4860:4860::8888', '2001:4860:4860::8844')
        Doh   = 'https://dns.google/dns-query'
        Block = 'none'
    }
    'OpenDNS' = @{
        Name  = 'OpenDNS Home'
        Note  = 'Cisco OpenDNS, with phishing protection.'
        V4    = @('208.67.222.222', '208.67.220.220')
        V6    = @('2620:119:35::35', '2620:119:53::53')
        Doh   = 'https://doh.opendns.com/dns-query'
        Block = 'phishing'
    }
    'OpenDNSFamily' = @{
        Name  = 'OpenDNS FamilyShield'
        Note  = 'Adult content blocking with no configuration required.'
        V4    = @('208.67.222.123', '208.67.220.123')
        V6    = @()
        Doh   = 'https://doh.familyshield.opendns.com/dns-query'
        Block = 'adult content'
    }
}

# Domains used to verify that ad blocking is actually happening
$Script:WODnsBlockProbes = @('doubleclick.net', 'ads.google.com', 'google-analytics.com')
# General resolution health probes
$Script:WODnsHealthProbes = @('www.microsoft.com', 'cloudflare.com', 'wikipedia.org')

# ===========================================================================
#  ENTRY POINT
# ===========================================================================

function Invoke-WODns {
    Write-WOSection 'DNS CONFIGURATION' 'Provider choice, DoH encryption and leak protection'

    $state = Get-WODnsState
    Show-WODnsState -State $state
    $Global:WO.DnsState = $state

    Backup-WODnsSettings -State $state

    $decision = Resolve-WODnsDecision -State $state
    Write-WOLog ("Decision: {0}" -f $decision.Reason) -Level INFO

    switch ($decision.Action) {

        'Apply' {
            Invoke-WOAction -Name ("Applying DNS: {0}" -f $decision.Label) -Key 'DnsApply' -Category 'DNS' -Script {
                Set-WODnsServers -Preset $decision.Preset -V4 $decision.V4 -V6 $decision.V6 `
                                 -DohTemplate $decision.Doh -State $state
            }
        }

        'KeepExisting' {
            Write-WOLog 'Existing custom DNS preserved; only improvements will be applied.' -Level OK
            Add-WOResult -Name 'DNS provider' -Category 'DNS' -Status 'Skipped' -Detail $decision.Reason
        }

        'Skip' {
            Write-WOLog $decision.Reason -Level SKIP
            Add-WOResult -Name 'DNS provider' -Category 'DNS' -Status 'Skipped' -Detail $decision.Reason
        }
    }

    # --- Improvements that run in every case --------------------------------
    Invoke-WOAction -Name 'Configuring encrypted DNS (DoH)' -Key 'DnsDoh' -Category 'DNS' -Script {
        Enable-WODnsOverHttps -State (Get-WODnsState)
    }

    Invoke-WOAction -Name 'Repairing IPv4/IPv6 DNS consistency' -Key 'DnsFamilyConsistency' -Category 'DNS' -Script {
        Repair-WODnsFamilyConsistency -State (Get-WODnsState)
    }

    Invoke-WOAction -Name 'DNS leak protection (SMHNR / LLMNR / parallel queries)' -Key 'DnsLeakProtection' -Category 'DNS' -Script {
        Set-WODnsLeakProtection
    }

    Invoke-WOAction -Name 'Tuning DNS cache behaviour' -Key 'DnsCacheTuning' -Category 'DNS' -Script {
        Set-WODnsCacheTuning
    }

    Invoke-WOAction -Name 'Restricting mDNS and NetBIOS name resolution' -Key 'DnsLegacyResolution' -Category 'DNS' -MinProfile 'Aggressive' `
        -AskUser -Warning 'Printer discovery, Chromecast/AirPlay and older network shares may stop working.' -Script {
        Disable-WOLegacyNameResolution
    }

    Invoke-WOAction -Name 'Verifying DNS health and blocking' -Key 'DnsHealth' -Category 'DNS' -Script {
        Test-WODnsHealth
    }
}

# ===========================================================================
#  STATE
# ===========================================================================

function Get-WODnsState {
    <#
        For every physical adapter:
          - is the DNS static (manually entered) or supplied by DHCP
          - which servers are assigned (IPv4 and IPv6)
          - was the setting made by this tool
    #>
    $ifRoot  = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
    $ifRoot6 = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters\Interfaces'

    $adapters = @()
    $all = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.HardwareInterface -and -not $_.Virtual
    }

    foreach ($a in $all) {
        $guid = $a.InterfaceGuid
        $k4 = Join-Path $ifRoot $guid
        $k6 = Join-Path $ifRoot6 $guid

        $p4 = if (Test-Path -LiteralPath $k4) { Get-ItemProperty -LiteralPath $k4 -ErrorAction SilentlyContinue } else { $null }
        $p6 = if (Test-Path -LiteralPath $k6) { Get-ItemProperty -LiteralPath $k6 -ErrorAction SilentlyContinue } else { $null }

        # A populated NameServer means MANUALLY ENTERED; DhcpNameServer means automatic
        $static4 = @()
        if ($p4 -and $p4.NameServer) { $static4 = @($p4.NameServer -split '[,\s]+' | Where-Object { $_ }) }
        $static6 = @()
        if ($p6 -and $p6.NameServer) { $static6 = @($p6.NameServer -split '[,\s]+' | Where-Object { $_ }) }

        $dhcp4 = @()
        if ($p4 -and $p4.DhcpNameServer) { $dhcp4 = @($p4.DhcpNameServer -split '[,\s]+' | Where-Object { $_ }) }
        $dhcp6 = @()
        if ($p6 -and $p6.DhcpNameServer) { $dhcp6 = @($p6.DhcpNameServer -split '[,\s]+' | Where-Object { $_ }) }

        $eff4 = if ($static4.Count) { $static4 } else { $dhcp4 }
        $eff6 = if ($static6.Count) { $static6 } else { $dhcp6 }

        $adapters += [pscustomobject]@{
            Name        = $a.Name
            Description = $a.InterfaceDescription
            Index       = $a.ifIndex
            Guid        = $guid
            Status      = [string]$a.Status
            IsWireless  = ($a.InterfaceDescription -match 'Wireless|Wi-Fi|WLAN|802\.11')
            IsStatic    = ($static4.Count -gt 0)
            IsStatic6   = ($static6.Count -gt 0)
            Static4     = $static4
            Static6     = $static6
            Dhcp4       = $dhcp4
            Dhcp6       = $dhcp6
            Effective4  = $eff4
            Effective6  = $eff6
        }
    }

    $ourPreset = Get-WOMarker -Name 'DnsPreset'
    $ourWhen   = Get-WOMarker -Name 'DnsAppliedUtc'

    # IMPORTANT: "manually entered DNS" can be on IPv4 OR IPv6. Someone may
    # have set a custom DNS only on the IPv6 side; that still counts.
    $anyStatic4 = [bool](@($adapters | Where-Object { $_.IsStatic }).Count)
    $anyStatic6 = [bool](@($adapters | Where-Object { $_.IsStatic6 }).Count)
    $anyStatic  = ($anyStatic4 -or $anyStatic6)

    # Does the static DNS belong to a provider we recognise (either family)?
    $matchedPreset = ''
    if ($anyStatic) {
        $ips = @(@($adapters | Where-Object { $_.IsStatic }  | ForEach-Object { $_.Static4 }) +
                 @($adapters | Where-Object { $_.IsStatic6 } | ForEach-Object { $_.Static6 })) |
               Where-Object { $_ } | Sort-Object -Unique

        foreach ($key in $Script:WODnsPresets.Keys) {
            $allAddresses = @($Script:WODnsPresets[$key].V4) + @($Script:WODnsPresets[$key].V6)
            if ($ips.Count -and (@($ips | Where-Object { $allAddresses -contains $_ }).Count -eq $ips.Count)) {
                $matchedPreset = $key
                break
            }
        }
    }

    # Half-configured: one address family custom, the other automatic. Some
    # queries then BYPASS the chosen provider entirely.
    $inconsistent = @()
    foreach ($a in $adapters) {
        if ($a.Status -ne 'Up') { continue }
        if ($a.IsStatic -and -not $a.IsStatic6 -and $a.Dhcp6.Count) {
            $inconsistent += [pscustomobject]@{ Adapter = $a; Missing = 'IPv6'; Have = 'IPv4' }
        }
        elseif ($a.IsStatic6 -and -not $a.IsStatic) {
            $inconsistent += [pscustomobject]@{ Adapter = $a; Missing = 'IPv4'; Have = 'IPv6' }
        }
    }

    return [pscustomobject]@{
        Adapters      = $adapters
        AnyStatic     = $anyStatic
        AnyStatic4    = $anyStatic4
        AnyStatic6    = $anyStatic6
        MatchedPreset = $matchedPreset
        Inconsistent  = $inconsistent
        Ipv6Usable    = (Test-WOIpv6Available)
        OurPreset     = $ourPreset
        OurAppliedUtc = $ourWhen
        SetByUs       = ([bool]$ourPreset -and $anyStatic)
    }
}

function Show-WODnsState {
    param($State)

    if ($State.Adapters.Count -eq 0) {
        Write-WOLog 'No physical network adapter found.' -Level WARN
        return
    }

    foreach ($a in $State.Adapters) {
        $lvl = if ($a.Status -eq 'Up') { 'INFO' } else { 'DEBUG' }
        $kind4 = if ($a.IsStatic) { 'MANUALLY SET' } else { 'automatic (DHCP)' }
        $dns4 = if ($a.Effective4.Count) { $a.Effective4 -join ', ' } else { '(none)' }
        Write-WOLog ("{0,-14} [{1,-12}] IPv4 DNS: {2,-38} {3}" -f $a.Name, $a.Status, $dns4, $kind4) -Level $lvl -Indent 1

        if ($a.Effective6.Count) {
            $kind6 = if ($a.IsStatic6) { 'MANUALLY SET' } else { 'automatic (DHCP)' }
            Write-WOLog ("{0,-14} {1,-14} IPv6 DNS: {2,-38} {3}" -f '', '', ($a.Effective6 -join ', '), $kind6) -Level $lvl -Indent 1
        }
    }

    if ($State.MatchedPreset) {
        Write-WOLog ("The existing custom DNS is a recognised provider: {0}" -f $Script:WODnsPresets[$State.MatchedPreset].Name) -Level OK -Indent 1
    }
    if ($State.OurPreset) {
        Write-WOLog ("Previously chosen through this tool: {0} ({1})" -f $State.OurPreset, $State.OurAppliedUtc) -Level INFO -Indent 1
    }

    foreach ($inc in $State.Inconsistent) {
        Write-WOLog ("{0}: {1} DNS is custom but {2} DNS is automatic - some queries BYPASS your provider." -f `
                $inc.Adapter.Name, $inc.Have, $inc.Missing) -Level WARN -Indent 1
    }

    if ($State.AnyStatic6 -and -not $State.AnyStatic4 -and -not $State.Ipv6Usable) {
        Write-WOLog 'WARNING: custom DNS exists only on the IPv6 side, but this network has no usable IPv6.' -Level WARN -Indent 1
        Write-WOLog 'That setting is effectively DOING NOTHING: every query goes over IPv4 to your router.' -Level WARN -Indent 1
    }
}

# ===========================================================================
#  DECISION
# ===========================================================================

function Resolve-WODnsDecision {
    param($State)

    $cfg = $Global:WO.Config
    $req = $Global:WO.DnsRequest      # the -Dns parameter

    # --- 1) An explicit command-line request beats everything --------------
    if ($req) {
        if ($req -eq 'Auto') {
            return @{ Action = 'Apply'; Preset = 'Auto'; Label = 'Automatic (DHCP / router)'
                      V4 = @(); V6 = @(); Doh = ''
                      Reason = '-Dns Auto was given: reverting DNS to automatic.' }
        }
        if ($Script:WODnsPresets.Contains($req)) {
            $p = $Script:WODnsPresets[$req]
            return @{ Action = 'Apply'; Preset = $req; Label = $p.Name
                      V4 = $p.V4; V6 = $p.V6; Doh = $p.Doh
                      Reason = "-Dns $req was given." }
        }
        $custom = ConvertTo-WODnsAddressList -Text $req
        if ($custom.V4.Count -or $custom.V6.Count) {
            return @{ Action = 'Apply'; Preset = 'Custom'; Label = ('Custom: ' + (($custom.V4 + $custom.V6) -join ', '))
                      V4 = $custom.V4; V6 = $custom.V6; Doh = $Global:WO.DnsDohTemplate
                      Reason = '-Dns supplied a custom address list.' }
        }
        Write-WOLog ("-Dns value not recognised: '{0}'" -f $req) -Level WARN
    }

    # --- 2) The adapter already has a manual DNS: DO NOT ASK ---------------
    if ($State.AnyStatic) {
        $who = if ($State.MatchedPreset) { $Script:WODnsPresets[$State.MatchedPreset].Name }
               elseif ($State.OurPreset) { $State.OurPreset }
               else { 'a custom address' }
        return @{ Action = 'KeepExisting'; Preset = $State.MatchedPreset; Label = $who
                  V4 = @(); V6 = @(); Doh = ''
                  Reason = "A manually entered DNS is already configured ($who) - not asked, kept as is." }
    }

    # --- 3) A previous choice through this tool: reapply silently ----------
    if ($cfg -and $cfg.dns.preset) {
        $saved = $cfg.dns.preset
        if ($saved -eq 'Auto') {
            return @{ Action = 'Skip'; Preset = 'Auto'; Label = 'Automatic'
                      V4 = @(); V6 = @(); Doh = ''
                      Reason = 'Saved preference: automatic (DHCP). Nothing changed.' }
        }
        if ($saved -eq 'Custom') {
            $v4 = @($cfg.dns.customV4); $v6 = @($cfg.dns.customV6)
            if ($v4.Count -or $v6.Count) {
                return @{ Action = 'Apply'; Preset = 'Custom'; Label = ('Saved custom: ' + (($v4 + $v6) -join ', '))
                          V4 = $v4; V6 = $v6; Doh = $cfg.dns.dohTemplate
                          Reason = 'Reapplying the saved custom DNS preference (not asked).' }
            }
        }
        if ($Script:WODnsPresets.Contains($saved)) {
            $p = $Script:WODnsPresets[$saved]
            return @{ Action = 'Apply'; Preset = $saved; Label = $p.Name
                      V4 = $p.V4; V6 = $p.V6; Doh = $p.Doh
                      Reason = "Reapplying the saved preference '$($p.Name)' (not asked)." }
        }
    }

    # --- 4) Silent mode cannot ask, so it does not touch anything ----------
    if ($Global:WO.Silent -or $Global:WO.DryRun) {
        return @{ Action = 'Skip'; Preset = ''; Label = ''
                  V4 = @(); V6 = @(); Doh = ''
                  Reason = 'DNS is automatic and no preference is saved; nothing is changed in silent or simulation mode.' }
    }

    # --- 5) Interactive choice ---------------------------------------------
    $picked = Show-WODnsPicker
    if (-not $picked) {
        return @{ Action = 'Skip'; Preset = ''; Label = ''
                  V4 = @(); V6 = @(); Doh = ''
                  Reason = 'The user declined to change DNS.' }
    }
    return $picked
}

function ConvertTo-WODnsAddressList {
    param([string]$Text)
    $v4 = @(); $v6 = @()
    foreach ($tok in ($Text -split '[,;\s]+')) {
        $t = $tok.Trim()
        if (-not $t) { continue }
        $ip = $null
        if ([System.Net.IPAddress]::TryParse($t, [ref]$ip)) {
            if ($ip.AddressFamily -eq 'InterNetwork')       { $v4 += $ip.IPAddressToString }
            elseif ($ip.AddressFamily -eq 'InterNetworkV6') { $v6 += $ip.IPAddressToString }
        }
    }
    return @{ V4 = $v4; V6 = $v6 }
}

# ===========================================================================
#  INTERACTIVE SELECTION
# ===========================================================================

function Show-WODnsProviderList {
    Write-Host ''
    Write-Host '   Available DNS providers (choose one with -Dns <name>):' -ForegroundColor White
    Write-Host ''
    foreach ($key in $Script:WODnsPresets.Keys) {
        $p = $Script:WODnsPresets[$key]
        Write-Host ("   {0,-20}" -f $key) -NoNewline -ForegroundColor Cyan
        Write-Host $p.Name -ForegroundColor White
        Write-Host ("   {0,-20}{1}" -f '', $p.Note) -ForegroundColor DarkGray
        Write-Host ("   {0,-20}IPv4: {1}" -f '', ($p.V4 -join ', ')) -ForegroundColor DarkGray
        if ($p.V6.Count) { Write-Host ("   {0,-20}IPv6: {1}" -f '', ($p.V6 -join ', ')) -ForegroundColor DarkGray }
        Write-Host ("   {0,-20}DoH : {1}" -f '', $p.Doh) -ForegroundColor DarkGray
        Write-Host ("   {0,-20}Blocks: {1}" -f '', $p.Block) -ForegroundColor DarkGray
        Write-Host ''
    }
    Write-Host '   Auto                Automatic (DHCP / router) - removes the custom DNS' -ForegroundColor Cyan
    Write-Host ''
    Write-Host '   Custom addresses:  -Dns "10.0.0.1,10.0.0.2"  [-DnsDohTemplate https://.../dns-query]' -ForegroundColor DarkGray
    Write-Host ''
}

function Show-WODnsPicker {
    Write-Host ''
    Write-Host '   ------------------------------------------------------------------' -ForegroundColor DarkCyan
    Write-Host '    Choose a DNS server' -ForegroundColor White
    Write-Host '    Your DNS currently comes automatically from your router.' -ForegroundColor DarkGray
    Write-Host '   ------------------------------------------------------------------' -ForegroundColor DarkCyan
    Write-Host ''

    $keys = @($Script:WODnsPresets.Keys)
    for ($i = 0; $i -lt $keys.Count; $i++) {
        $p = $Script:WODnsPresets[$keys[$i]]
        $blockColour = if ($p.Block -match 'ads') { 'Green' } elseif ($p.Block -eq 'none') { 'DarkGray' } else { 'Cyan' }
        Write-Host ("   {0,2}  " -f ($i + 1)) -NoNewline -ForegroundColor White
        Write-Host ("{0,-38}" -f $p.Name) -NoNewline -ForegroundColor Gray
        Write-Host ("[{0}]" -f $p.Block) -ForegroundColor $blockColour
        Write-Host ("       {0}" -f ($p.V4 -join ', ')) -ForegroundColor DarkGray
    }

    Write-Host ''
    Write-Host ("    C  Enter custom addresses (for example: 10.0.0.1, 10.0.0.2)") -ForegroundColor White
    Write-Host ("    B  Run a BENCHMARK first (see which is fastest here)") -ForegroundColor Cyan
    Write-Host ("    A  Leave it automatic (router DNS)") -ForegroundColor DarkGray
    Write-Host ("    0  Skip, change nothing") -ForegroundColor DarkGray
    Write-Host ''

    while ($true) {
        $c = (Read-Host '   Choice').Trim()

        if ($c -eq '0' -or $c -eq '') { return $null }
        if ($c -match '^[Aa]$') {
            return @{ Action = 'Apply'; Preset = 'Auto'; Label = 'Automatic (DHCP / router)'
                      V4 = @(); V6 = @(); Doh = ''; Reason = 'The user chose automatic DNS.' }
        }
        if ($c -match '^[Bb]$') {
            Invoke-WODnsBenchmark
            Write-Host ''
            continue
        }
        if ($c -match '^[Cc]$') {
            Write-Host ''
            Write-Host '   Enter DNS servers separated by commas or spaces.' -ForegroundColor DarkGray
            Write-Host '   IPv4 and IPv6 can be mixed.' -ForegroundColor DarkGray
            $raw = Read-Host '   Addresses'
            $addr = ConvertTo-WODnsAddressList -Text $raw
            if (-not $addr.V4.Count -and -not $addr.V6.Count) {
                Write-Host '   No valid IP address found.' -ForegroundColor Red
                continue
            }
            Write-Host ''
            Write-Host ("   Entered: {0}" -f (($addr.V4 + $addr.V6) -join ', ')) -ForegroundColor White
            $doh = Read-Host '   DoH template (optional, may be left blank - e.g. https://dns.example.com/dns-query)'
            if ($doh -and $doh -notmatch '^https://') {
                Write-Host '   A DoH template must start with https://; ignoring it.' -ForegroundColor Yellow
                $doh = ''
            }
            return @{ Action = 'Apply'; Preset = 'Custom'
                      Label = ('Custom: ' + (($addr.V4 + $addr.V6) -join ', '))
                      V4 = $addr.V4; V6 = $addr.V6; Doh = $doh
                      Reason = 'The user entered custom DNS addresses.' }
        }
        if ($c -match '^\d+$' -and [int]$c -ge 1 -and [int]$c -le $keys.Count) {
            $key = $keys[[int]$c - 1]
            $p = $Script:WODnsPresets[$key]
            return @{ Action = 'Apply'; Preset = $key; Label = $p.Name
                      V4 = $p.V4; V6 = $p.V6; Doh = $p.Doh
                      Reason = "The user chose '$($p.Name)'." }
        }

        Write-Host '   Invalid choice.' -ForegroundColor Red
    }
}

# ===========================================================================
#  BENCHMARK
# ===========================================================================

function Measure-WODnsLatency {
    param(
        [Parameter(Mandatory = $true)][string]$Server,
        [int]$Samples = 3
    )

    $probes = @('example.com', 'wikipedia.org', 'github.com', 'bbc.co.uk', 'archive.org')
    $times = @()

    for ($i = 0; $i -lt $Samples; $i++) {
        $name = $probes[$i % $probes.Count]
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try {
            $null = Resolve-DnsName -Name $name -Server $Server -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
            $sw.Stop()
            $times += $sw.Elapsed.TotalMilliseconds
        } catch {
            $sw.Stop()
        }
    }

    # If every quick attempt failed, do not immediately declare the server
    # unreachable: -QuickTimeout is about a second, and a single hiccup should
    # not produce a false alarm. Confirm once with the normal timeout.
    if ($times.Count -eq 0) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try {
            $null = Resolve-DnsName -Name $probes[0] -Server $Server -Type A -DnsOnly -NoHostsFile -ErrorAction Stop
            $sw.Stop()
            $times += $sw.Elapsed.TotalMilliseconds
        } catch {
            $sw.Stop()
        }
    }

    if ($times.Count -eq 0) { return $null }
    return [Math]::Round(($times | Measure-Object -Average).Average, 0)
}

function Test-WODnsTcp53 {
    <#
        Can we open a TCP/53 connection to this server?
        If UDP/53 is silent but TCP/53 is open, the server is UP and plain DNS
        traffic is being blocked (usually by the ISP). Setting such a server as
        a plain DNS resolver breaks name resolution entirely; it can only be
        used over DoH.
    #>
    param([Parameter(Mandatory = $true)][string]$Server, [int]$TimeoutMs = 2000)

    if ($Server.Contains(':')) { return $false }   # not attempted for IPv6
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $ar = $c.BeginConnect($Server, 53, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne($TimeoutMs, $false) -and $c.Connected
        $c.Close()
        return $ok
    } catch {
        return $false
    }
}

function Get-WODnsReachability {
    <#
        'OK'      -> plain DNS works
        'DohOnly' -> the server is up but UDP/53 is silent; usable only over DoH
        'Down'    -> unreachable by any means
    #>
    param([Parameter(Mandatory = $true)][string]$Server, [int]$Samples = 3)

    $ms = Measure-WODnsLatency -Server $Server -Samples $Samples
    if ($null -ne $ms) {
        return [pscustomobject]@{ Status = 'OK'; LatencyMs = $ms }
    }
    if (Test-WODnsTcp53 -Server $Server) {
        return [pscustomobject]@{ Status = 'DohOnly'; LatencyMs = $null }
    }
    return [pscustomobject]@{ Status = 'Down'; LatencyMs = $null }
}

function Test-WODnsBlocking {
    <#
        Return value:
          -1  the server could not be reached -> blocking status UNKNOWN
           0  none of the probe domains were blocked
          1+  the number of probe domains blocked
    #>
    param([Parameter(Mandatory = $true)][string]$Server)

    # Control query: does the server answer at all? Without this a timeout
    # would be miscounted as "blocked".
    try {
        $null = Resolve-DnsName -Name 'example.com' -Server $Server -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
    } catch {
        return -1
    }

    $blocked = 0
    foreach ($d in $Script:WODnsBlockProbes) {
        try {
            $r = Resolve-DnsName -Name $d -Server $Server -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
            $ips = @($r | Where-Object { $_.IPAddress } | Select-Object -ExpandProperty IPAddress)
            if ($ips.Count -eq 0 -or ($ips -contains '0.0.0.0') -or ($ips -contains '127.0.0.1')) { $blocked++ }
        } catch {
            # The server works but this domain did not resolve -> NXDOMAIN = blocked
            $blocked++
        }
    }
    return $blocked
}

function Invoke-WODnsBenchmark {
    Write-Host ''
    Write-Host '   Running the DNS benchmark... (providers are tested in parallel)' -ForegroundColor Cyan
    Write-Host ''

    # Include the current/router DNS in the comparison
    $current = @()
    try {
        $current = @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                     Where-Object { $_.ServerAddresses } | Select-Object -ExpandProperty ServerAddresses -First 1)
    } catch { }

    # Build the work list
    $work = @()
    if ($current.Count) {
        $work += [pscustomobject]@{ Key = ''; Name = 'Current / router'; Server = $current[0]; Block = '-' }
    }
    foreach ($key in $Script:WODnsPresets.Keys) {
        $p = $Script:WODnsPresets[$key]
        if (-not $p.V4.Count) { continue }
        $work += [pscustomobject]@{ Key = $key; Name = $p.Name; Server = $p.V4[0]; Block = $p.Block }
    }

    # Runspaces have no access to module functions, so the probe logic is
    # self-contained here. This turns a 60+ second serial test into a few
    # seconds of parallel work.
    $probe = {
        param($item)

        $names = @('example.com', 'wikipedia.org', 'github.com')
        $times = @()
        foreach ($n in $names) {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            try {
                $null = Resolve-DnsName -Name $n -Server $item.Server -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
                $sw.Stop(); $times += $sw.Elapsed.TotalMilliseconds
            } catch { $sw.Stop() }
        }

        $status = 'Down'; $latency = $null
        if ($times.Count -gt 0) {
            $status = 'OK'
            $latency = [Math]::Round(($times | Measure-Object -Average).Average, 0)
        } else {
            # UDP silent - is TCP/53 open? Then it is DoH-only.
            try {
                $c = New-Object System.Net.Sockets.TcpClient
                $ar = $c.BeginConnect($item.Server, 53, $null, $null)
                if ($ar.AsyncWaitHandle.WaitOne(2000, $false) -and $c.Connected) { $status = 'DohOnly' }
                $c.Close()
            } catch { }
        }

        # Ad blocking check, only where the provider claims to block ads
        $blockedCount = $null
        if ($status -eq 'OK' -and $item.Block -match 'ads') {
            $blockedCount = 0
            foreach ($d in @('doubleclick.net', 'ads.google.com', 'google-analytics.com')) {
                try {
                    $r = Resolve-DnsName -Name $d -Server $item.Server -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
                    $ips = @($r | Where-Object { $_.IPAddress } | Select-Object -ExpandProperty IPAddress)
                    if ($ips.Count -eq 0 -or ($ips -contains '0.0.0.0') -or ($ips -contains '127.0.0.1')) { $blockedCount++ }
                } catch { $blockedCount++ }
            }
        }

        [pscustomobject]@{
            Name = $item.Name; Server = $item.Server; Key = $item.Key
            LatencyMs = $latency; Status = $status; Blocked = $blockedCount
        }
    }

    $results = Invoke-WOParallel -InputObject $work -ScriptBlock $probe -ThrottleLimit 8 -TimeoutSeconds 120

    $rows = @()
    foreach ($r in $results) {
        $rows += [pscustomobject]@{
            Name    = $r.Name
            Server  = $r.Server
            Latency = $r.LatencyMs
            Status  = $r.Status
            Blocking = if ($null -eq $r.Blocked) { '-' } elseif ($r.Blocked -lt 0) { '?' } else { "$($r.Blocked)/$($Script:WODnsBlockProbes.Count)" }
            Key     = $r.Key
        }
    }

    Write-Host ''
    Write-Host '   Results (lower latency is better):' -ForegroundColor White
    Write-Host ''
    Write-Host ('   {0,-40} {1,-17} {2,13}  {3}' -f 'Provider', 'Server', 'Latency', 'Ad blocking') -ForegroundColor DarkGray
    Write-Host ('   ' + ('-' * 84)) -ForegroundColor DarkGray

    $sorted = $rows | Sort-Object @{ e = { if ($null -eq $_.Latency) { 99999 } else { $_.Latency } } }
    $best = ($sorted | Where-Object { $_.Status -eq 'OK' } | Select-Object -First 1)
    $dohOnly = @($sorted | Where-Object { $_.Status -eq 'DohOnly' })

    foreach ($r in $sorted) {
        $ms = switch ($r.Status) {
            'OK'      { '{0} ms' -f $r.Latency }
            'DohOnly' { 'DoH only' }
            default   { 'UNREACHABLE' }
        }
        $colour = switch ($r.Status) {
            'Down'    { 'DarkRed' }
            'DohOnly' { 'DarkYellow' }
            default {
                if ($best -and $r.Server -eq $best.Server) { 'Green' }
                elseif ($r.Latency -le 40) { 'Green' }
                elseif ($r.Latency -le 90) { 'Gray' }
                else { 'DarkYellow' }
            }
        }
        Write-Host ('   {0,-40} {1,-17} {2,13}  {3}' -f $r.Name, $r.Server, $ms, $r.Blocking) -ForegroundColor $colour
    }
    Write-Host ''
    if ($best) {
        Write-Host ("   Fastest: {0} ({1} ms)" -f $best.Name, $best.Latency) -ForegroundColor Green
    }
    Write-Host '   "Ad blocking" shows how many of 3 test ad domains were blocked.' -ForegroundColor DarkGray
    if ($dohOnly.Count) {
        Write-Host ''
        Write-Host ('   "DoH only": the server is up but plain DNS (UDP/53) is blocked -') -ForegroundColor DarkYellow
        Write-Host ('   almost always an ISP filter. Do NOT select these as a plain DNS;') -ForegroundColor DarkYellow
        Write-Host ('   they work only over DoH. Affected: {0}' -f (($dohOnly | ForEach-Object { $_.Name }) -join ', ')) -ForegroundColor DarkYellow
    }
    Write-Host '   UNREACHABLE: not reachable from your network at all - do not select it.' -ForegroundColor DarkGray

    $Global:WO.DnsBenchmark = $sorted
    return $sorted
}

# ===========================================================================
#  APPLYING
# ===========================================================================

function Backup-WODnsSettings {
    param($State)

    if ($Global:WO.DryRun) { return }
    if (-not (Assert-WOBackupDir)) { return }
    try {
        $file = Join-Path $Global:WO.BackupDir 'dns-settings.json'
        $data = $State.Adapters | Select-Object Name, Guid, Index, IsStatic, IsStatic6, Static4, Static6, Dhcp4, Dhcp6
        $json = @{
            savedUtc = (Get-Date).ToUniversalTime().ToString('o')
            adapters = $data
        } | ConvertTo-Json -Depth 6
        [IO.File]::WriteAllText($file, $json, (New-Object Text.UTF8Encoding($true)))
        Write-WOLog ("DNS settings backed up: {0}" -f (Split-Path $file -Leaf)) -Level DEBUG -Indent 1
    } catch {
        Write-WOLog ("DNS backup failed: {0}" -f $_.Exception.Message) -Level WARN -Indent 1
    }
}

function Set-WODnsServers {
    param(
        [string]$Preset,
        [string[]]$V4 = @(),
        [string[]]$V6 = @(),
        [string]$DohTemplate = '',
        $State
    )

    $targets = @($State.Adapters | Where-Object { $_.Status -eq 'Up' -or $_.Status -eq 'Disconnected' })
    if ($targets.Count -eq 0) {
        Write-WOLog 'No physical adapter to apply DNS to.' -Level WARN -Indent 1
        return
    }

    # Changing DNS over RDP is survivable, but confirm it explicitly
    if ($Global:WO.IsRemoteSession -and -not $Global:WO.Silent) {
        if (-not (Confirm-WOAction 'You are on a Remote Desktop session. Change DNS anyway?' -DefaultYes)) {
            throw 'DNS change declined inside a Remote Desktop session.'
        }
    }

    # --- Back to automatic --------------------------------------------------
    if ($Preset -eq 'Auto') {
        if (-not (Assert-WOCanMutate 'reset DNS to automatic (DHCP) on every adapter')) { return }
        foreach ($t in $targets) {
            try {
                Set-DnsClientServerAddress -InterfaceIndex $t.Index -ResetServerAddresses -ErrorAction Stop
                Add-WOJournalEntry -Kind 'dns' -Target $t.Name -Name 'ServerAddresses' `
                                   -OldValue (($t.Static4 + $t.Static6) -join ',') -NewValue 'DHCP' -Undo 'restore'
                Write-WOLog ("{0}: DNS reset to automatic (DHCP)." -f $t.Name) -Level INFO -Indent 1
            } catch {
                Write-WOLog ("{0}: could not reset - {1}" -f $t.Name, $_.Exception.Message) -Level WARN -Indent 1
            }
        }
        Set-WOMarker -Name 'DnsPreset' -Value 'Auto'
        Set-WOMarker -Name 'DnsAppliedUtc' -Value ((Get-Date).ToUniversalTime().ToString('o'))
        Save-WODnsChoice -Preset 'Auto' -V4 @() -V6 @() -Doh ''
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        return
    }

    if ($V4.Count -eq 0 -and $V6.Count -eq 0) {
        Write-WOLog 'No DNS address to apply.' -Level WARN -Indent 1
        return
    }

    # --- PRE-CHECK: is this server actually usable from this network? -------
    # Warning up front beats applying and rolling back.
    if ($V4.Count) {
        $reach = Get-WODnsReachability -Server $V4[0] -Samples 3

        if ($reach.Status -eq 'Down') {
            Write-WOLog ("{0} is UNREACHABLE from this network - DNS was not changed." -f $V4[0]) -Level ERR -Indent 1
            Add-WOTip "The selected DNS ($($V4[0])) cannot be reached from your network. Run the benchmark from the menu and pick a reachable provider."
            throw "DNS server unreachable: $($V4[0])"
        }

        if ($reach.Status -eq 'DohOnly') {
            Write-WOLog ("{0}: the server is up but plain DNS (UDP/53) traffic is blocked." -f $V4[0]) -Level WARN -Indent 1
            Write-WOLog 'This provider works only over DoH. Setting it as a plain DNS would stop name resolution.' -Level WARN -Indent 1

            if (-not $DohTemplate) {
                Add-WOTip "$($V4[0]) only works over DoH but no DoH template is known. DNS was not changed."
                throw "Plain DNS blocked and no DoH template available: $($V4[0])"
            }
            if (-not (Get-Command Add-DnsClientDohServerAddress -ErrorAction SilentlyContinue)) {
                Add-WOTip "$($V4[0]) only works over DoH, but this version of Windows does not support DoH. DNS was not changed."
                throw "Plain DNS blocked and DoH unsupported: $($V4[0])"
            }
            if (-not $Global:WO.Silent) {
                if (-not (Confirm-WOAction 'Continue anyway? (the connection may drop until DoH is in place)')) {
                    throw 'The user declined to apply a DoH-only provider.'
                }
            } else {
                Add-WOTip "$($V4[0]) only works over DoH; silent mode did not take the risk and DNS was left unchanged."
                throw "Plain DNS blocked (skipped in silent mode): $($V4[0])"
            }
        }

        Write-WOLog ("Pre-check: {0} is reachable ({1} ms)." -f $V4[0], $reach.LatencyMs) -Level INFO -Indent 1
    }

    if (-not (Assert-WOCanMutate ("set DNS to {0} on {1} adapter(s)" -f (($V4 + $V6) -join ', '), $targets.Count))) { return }

    # --- Record the previous state (for the immediate safety net) -----------
    $previous = @{}
    foreach ($t in $targets) {
        $previous[$t.Index] = @{ V4 = $t.Static4; V6 = $t.Static6; WasStatic = $t.IsStatic }
    }

    # --- Do not write IPv6 DNS when there is no IPv6 connectivity -----------
    $hasIpv6 = Test-WOIpv6Available
    if (-not $hasIpv6 -and $V6.Count) {
        Write-WOLog 'No usable IPv6 connectivity on this system; skipping the IPv6 DNS addresses.' -Level INFO -Indent 1
        $V6 = @()
    }

    $applied = 0
    foreach ($t in $targets) {
        $wrote = @()
        try {
            # Try IPv4+IPv6 together first; if IPv6 is disabled on the adapter
            # the cmdlet may reject the whole set, so retry with IPv4 only.
            try {
                Set-DnsClientServerAddress -InterfaceIndex $t.Index -ServerAddresses ($V4 + $V6) -ErrorAction Stop
                $wrote = $V4 + $V6
            } catch {
                if ($V4.Count) {
                    Set-DnsClientServerAddress -InterfaceIndex $t.Index -ServerAddresses $V4 -ErrorAction Stop
                    $wrote = $V4
                    Write-WOLog ("{0}: IPv6 DNS could not be written (IPv6 inactive); applied IPv4 only." -f $t.Name) -Level DEBUG -Indent 2
                } else {
                    throw
                }
            }
            Add-WOJournalEntry -Kind 'dns' -Target $t.Name -Name 'ServerAddresses' `
                               -OldValue (($previous[$t.Index].V4 + $previous[$t.Index].V6) -join ',') `
                               -NewValue ($wrote -join ',') -Undo 'restore' `
                               -Existed $previous[$t.Index].WasStatic
            Write-WOLog ("{0}: DNS -> {1}" -f $t.Name, ($wrote -join ', ')) -Level INFO -Indent 1
            $applied++
        } catch {
            Write-WOLog ("{0}: DNS could not be written - {1}" -f $t.Name, $_.Exception.Message) -Level WARN -Indent 1
        }
    }

    if ($applied -eq 0) {
        throw 'DNS could not be written to any adapter.'
    }

    Clear-DnsClientCache -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 700

    # --- VERIFY: does resolution still work? --------------------------------
    $ok = Test-WODnsResolution
    if (-not $ok) {
        Write-WOLog 'Name resolution FAILED with the new DNS. Restoring the previous settings...' -Level ERR -Indent 1
        foreach ($t in $targets) {
            try {
                $prev = $previous[$t.Index]
                if ($prev.WasStatic -and $prev.V4.Count) {
                    Set-DnsClientServerAddress -InterfaceIndex $t.Index -ServerAddresses $prev.V4 -ErrorAction Stop
                } else {
                    Set-DnsClientServerAddress -InterfaceIndex $t.Index -ResetServerAddresses -ErrorAction Stop
                }
            } catch { }
        }
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        Add-WOTip 'The chosen DNS server did not work, so the previous setting was restored. Try a different provider.'
        throw 'The new DNS did not work; the change was rolled back.'
    }

    Write-WOLog ("Verified: DNS is active on {0} adapter(s)." -f $applied) -Level OK -Indent 1

    # --- Persist the choice ---------------------------------------------------
    Set-WOMarker -Name 'DnsPreset'     -Value $Preset
    Set-WOMarker -Name 'DnsServers'    -Value (($V4 + $V6) -join ',')
    Set-WOMarker -Name 'DnsAppliedUtc' -Value ((Get-Date).ToUniversalTime().ToString('o'))
    Save-WODnsChoice -Preset $Preset -V4 $V4 -V6 $V6 -Doh $DohTemplate

    $Global:WO.DnsDohTemplate = $DohTemplate

    # --- Confirm blocking behaviour -------------------------------------------
    if ($V4.Count) {
        $blk = Test-WODnsBlocking -Server $V4[0]
        if ($blk -gt 0) {
            Write-WOLog ("Ad/tracker blocking is live: {0} of {1} test domains were blocked." -f $blk, $Script:WODnsBlockProbes.Count) -Level OK -Indent 1
        }
    }
}

function Save-WODnsChoice {
    param([string]$Preset, [string[]]$V4, [string[]]$V6, [string]$Doh)

    if (-not $Global:WO.Config) { return }
    $Global:WO.Config.dns.preset     = $Preset
    $Global:WO.Config.dns.customV4   = @($V4)
    $Global:WO.Config.dns.customV6   = @($V6)
    $Global:WO.Config.dns.appliedUtc = (Get-Date).ToUniversalTime().ToString('o')
    if ($Doh) {
        if (-not $Global:WO.Config.dns.Contains('dohTemplate')) { $Global:WO.Config.dns['dohTemplate'] = $Doh }
        else { $Global:WO.Config.dns.dohTemplate = $Doh }
    }
    Save-WOConfig -Config $Global:WO.Config
}

function Test-WOIpv6Available {
    try {
        $v6 = Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue |
              Where-Object { $_.IPAddress -notmatch '^(fe80|::1)' -and $_.PrefixOrigin -ne 'WellKnown' }
        return [bool]$v6
    } catch { return $false }
}

function Test-WODnsResolution {
    param([int]$Retries = 2)

    for ($i = 0; $i -le $Retries; $i++) {
        foreach ($probe in $Script:WODnsHealthProbes) {
            try {
                $r = Resolve-DnsName -Name $probe -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
                if ($r | Where-Object { $_.IPAddress }) { return $true }
            } catch { }
        }
        Start-Sleep -Milliseconds 600
    }
    return $false
}

# ===========================================================================
#  DoH - DNS over HTTPS
# ===========================================================================

function Enable-WODnsOverHttps {
    param($State)

    if (-not (Get-Command Add-DnsClientDohServerAddress -ErrorAction SilentlyContinue)) {
        Write-WOLog 'This version of Windows does not support DoH (Windows 11 21H2 or later is required).' -Level INFO -Indent 1
        return
    }

    # Which servers are we encrypting? The ones actually assigned on adapters.
    $servers = @()
    foreach ($a in $State.Adapters) {
        if ($a.Status -ne 'Up') { continue }
        $servers += $a.Static4 + $a.Static6
    }
    $servers = @($servers | Where-Object { $_ } | Sort-Object -Unique)

    if ($servers.Count -eq 0) {
        Write-WOLog 'No static DNS (DHCP is in use); DoH cannot be applied.' -Level INFO -Indent 1
        Write-WOLog 'DoH requires a fixed DNS server to be chosen first.' -Level DEBUG -Indent 1
        return
    }

    # Server -> DoH template mapping
    $templates = @{}
    foreach ($key in $Script:WODnsPresets.Keys) {
        $p = $Script:WODnsPresets[$key]
        foreach ($ip in ($p.V4 + $p.V6)) { $templates[$ip] = $p.Doh }
    }
    if ($Global:WO.DnsDohTemplate) {
        foreach ($s in $servers) { if (-not $templates.ContainsKey($s)) { $templates[$s] = $Global:WO.DnsDohTemplate } }
    }
    if ($Global:WO.Config -and $Global:WO.Config.dns.Contains('dohTemplate') -and $Global:WO.Config.dns.dohTemplate) {
        foreach ($s in $servers) { if (-not $templates.ContainsKey($s)) { $templates[$s] = $Global:WO.Config.dns.dohTemplate } }
    }

    # 1 = prefer encrypted, fall back to plain UDP if needed (SAFE DEFAULT)
    # 2 = encrypted only, never fall back
    $strict = ($Global:WO.Config -and $Global:WO.Config.dns.strictDoh) -or `
              ((Test-WOProfileAllows 'Aggressive') -and $Global:WO.DnsStrictDoh)
    $flag = if ($strict) { 2 } else { 1 }

    $done = 0; $noTemplate = @()
    foreach ($s in $servers) {
        $tpl = $templates[$s]
        if (-not $tpl) { $noTemplate += $s; continue }

        # 1) Register the server in Windows' known-DoH table
        if (Assert-WOCanMutate ("register DoH template for {0}: {1}" -f $s, $tpl)) {
            try {
                $known = Get-DnsClientDohServerAddress -ServerAddress $s -ErrorAction SilentlyContinue
                if ($known) {
                    Set-DnsClientDohServerAddress -ServerAddress $s -DohTemplate $tpl -AllowFallbackToUdp (-not $strict) -AutoUpgrade $true -ErrorAction Stop | Out-Null
                } else {
                    Add-DnsClientDohServerAddress -ServerAddress $s -DohTemplate $tpl -AllowFallbackToUdp (-not $strict) -AutoUpgrade $true -ErrorAction Stop | Out-Null
                }
            } catch {
                Write-WOLog ("{0}: could not be added to the DoH table - {1}" -f $s, $_.Exception.Message) -Level DEBUG -Indent 2
            }
        }

        # 2) Enable it per adapter
        foreach ($a in $State.Adapters) {
            if ($a.Status -ne 'Up') { continue }
            if (($a.Static4 + $a.Static6) -notcontains $s) { continue }

            $isV6 = $s.Contains(':')
            $node = if ($isV6) { 'Doh6' } else { 'Doh' }
            $path = "HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters\$($a.Guid)\DohInterfaceSettings\$node\$s"

            $modeText = if ($strict) { 'encrypted only' } else { 'prefer encrypted' }
            Set-WORegistryValue -Path $path -Name 'DohFlags'    -Value $flag -Type QWord -Description ("DoH enabled ({0}): {1} on {2}" -f $modeText, $s, $a.Name)
            Set-WORegistryValue -Path $path -Name 'DohTemplate' -Value $tpl  -Type String -NoBackup
        }
        $done++
    }

    if ($noTemplate.Count) {
        Write-WOLog ("No DoH template known for (these stay on plain DNS): {0}" -f ($noTemplate -join ', ')) -Level INFO -Indent 1
        Add-WOTip "No DoH template is known for: $($noTemplate -join ', '). Supply your provider's DoH URL with -DnsDohTemplate."
    }

    if ($done -gt 0) {
        Write-WOLog ("Encrypted DNS (DoH) enabled for {0} server(s)." -f $done) -Level OK -Indent 1
        Add-WOTip 'Your DNS traffic is now encrypted over HTTPS. Settings > Network & internet > (adapter) > DNS server assignment should show "Encrypted".'
        if (-not $Global:WO.DryRun) {
            try { Restart-Service -Name 'Dnscache' -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
}

# ===========================================================================
#  IMPROVEMENTS
# ===========================================================================

function Repair-WODnsFamilyConsistency {
    <#
        Having a custom DNS on one address family while the other stays
        automatic is a common and insidious mistake: some queries bypass the
        chosen provider and go to the router instead. Blocking lists stop
        working and privacy is lost.

        This function completes the missing side using the corresponding
        addresses of the SAME provider.
    #>
    param($State)

    if ($State.Inconsistent.Count -eq 0) {
        if ($State.AnyStatic) {
            Write-WOLog 'IPv4 and IPv6 DNS settings are consistent.' -Level INFO -Indent 1
        } else {
            Write-WOLog 'No custom DNS at all (everything is automatic), so there is nothing to be inconsistent.' -Level INFO -Indent 1
        }
        return
    }

    $preset = $State.MatchedPreset
    if (-not $preset -and $Global:WO.Config -and $Global:WO.Config.dns.preset -and
        $Script:WODnsPresets.Contains($Global:WO.Config.dns.preset)) {
        $preset = $Global:WO.Config.dns.preset
    }

    foreach ($inc in $State.Inconsistent) {
        $a = $inc.Adapter

        # --- IPv6 present, IPv4 missing -------------------------------------
        if ($inc.Missing -eq 'IPv4') {

            if (-not $preset) {
                Write-WOLog ("{0}: IPv6 DNS is custom ({1}) but is not a recognised provider; IPv4 left automatic." -f `
                        $a.Name, ($a.Static6 -join ', ')) -Level WARN -Indent 1
                Add-WOTip "Only the IPv6 DNS is custom on $($a.Name). Your IPv4 queries go to your router - enter the same provider's IPv4 addresses too."
                continue
            }

            $p = $Script:WODnsPresets[$preset]
            if (-not $p.V4.Count) { continue }

            Write-WOLog ("{0}: IPv6 uses '{1}' but IPv4 is automatic. Bringing IPv4 to the same provider." -f `
                    $a.Name, $p.Name) -Level INFO -Indent 1

            if (-not (Assert-WOCanMutate ("{0}: set IPv4 DNS to {1}" -f $a.Name, ($p.V4 -join ', ')))) { continue }

            $prev4 = $a.Static4
            try {
                Set-DnsClientServerAddress -InterfaceIndex $a.Index -ServerAddresses ($p.V4 + $a.Static6) -ErrorAction Stop
                Clear-DnsClientCache -ErrorAction SilentlyContinue
                Start-Sleep -Milliseconds 600

                if (Test-WODnsResolution) {
                    Write-WOLog ("{0}: IPv4 DNS -> {1}  (all queries now go through {2})" -f $a.Name, ($p.V4 -join ', '), $p.Name) -Level OK -Indent 1
                    Add-WOJournalEntry -Kind 'dns' -Target $a.Name -Name 'ServerAddresses' -OldValue ($prev4 -join ',') -NewValue (($p.V4 + $a.Static6) -join ',') -Undo 'restore'
                    Set-WOMarker -Name 'DnsPreset' -Value $preset
                    Set-WOMarker -Name 'DnsAppliedUtc' -Value ((Get-Date).ToUniversalTime().ToString('o'))
                    Save-WODnsChoice -Preset $preset -V4 $p.V4 -V6 $p.V6 -Doh $p.Doh
                    $Global:WO.DnsDohTemplate = $p.Doh
                    Add-WOTip "You were already using $($p.Name) on IPv6; IPv4 has been brought in line. Blocking now genuinely applies to every query."
                } else {
                    if ($prev4.Count) { Set-DnsClientServerAddress -InterfaceIndex $a.Index -ServerAddresses $prev4 -ErrorAction SilentlyContinue }
                    else { Set-DnsClientServerAddress -InterfaceIndex $a.Index -ResetServerAddresses -ErrorAction SilentlyContinue }
                    Clear-DnsClientCache -ErrorAction SilentlyContinue
                    Write-WOLog ("{0}: the new IPv4 DNS did not work; the previous setting was restored." -f $a.Name) -Level ERR -Indent 1
                }
            } catch {
                Write-WOLog ("{0}: IPv4 DNS could not be written - {1}" -f $a.Name, $_.Exception.Message) -Level WARN -Indent 1
            }
            continue
        }

        # --- IPv4 present, IPv6 missing -------------------------------------
        if ($inc.Missing -eq 'IPv6') {

            if (-not $State.Ipv6Usable) {
                Write-WOLog ("{0}: IPv6 DNS is automatic but this network has no usable IPv6 - not a problem." -f $a.Name) -Level INFO -Indent 1
                continue
            }
            if (-not $preset -or -not $Script:WODnsPresets[$preset].V6.Count) {
                Add-WOTip "IPv6 DNS on $($a.Name) is still automatic. Your IPv6 queries may bypass your provider - enter its IPv6 addresses too."
                continue
            }

            $v6 = $Script:WODnsPresets[$preset].V6
            if (-not (Assert-WOCanMutate ("{0}: set IPv6 DNS to {1}" -f $a.Name, ($v6 -join ', ')))) { continue }

            try {
                Set-DnsClientServerAddress -InterfaceIndex $a.Index -ServerAddresses ($a.Static4 + $v6) -ErrorAction Stop
                Add-WOJournalEntry -Kind 'dns' -Target $a.Name -Name 'ServerAddresses' -OldValue ($a.Static4 -join ',') -NewValue (($a.Static4 + $v6) -join ',') -Undo 'restore'
                Write-WOLog ("{0}: IPv6 DNS -> {1}" -f $a.Name, ($v6 -join ', ')) -Level OK -Indent 1
            } catch {
                Write-WOLog ("{0}: IPv6 DNS could not be written (IPv6 may be inactive)." -f $a.Name) -Level DEBUG -Indent 2
            }
        }
    }
}

function Set-WODnsLeakProtection {
    <#
        Smart Multi-Homed Name Resolution (SMHNR):
        Windows sends a query to EVERY network adapter simultaneously and uses
        the first answer back. On a VPN that means queries leak outside the
        tunnel; it also lets the chosen resolver's blocklist be bypassed.
        Turning it off is the correct behaviour.
    #>
    $pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient'
    Set-WORegistryValue -Path $pol -Name 'DisableSmartNameResolution' -Value 1 -Description 'Smart multi-homed name resolution (SMHNR) disabled - prevents DNS leaks'

    $par = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters'
    Set-WORegistryValue -Path $par -Name 'DisableParallelAandAAAA'   -Value 1 -Description 'Parallel A/AAAA queries disabled'
    Set-WORegistryValue -Path $par -Name 'DisableSmartNameResolution' -Value 1 -Description 'SMHNR disabled (service side)'

    # LLMNR: local network name resolution by broadcast. Used by Responder and
    # similar tools to steal credentials. The standard hardening advice is off.
    Set-WORegistryValue -Path $pol -Name 'EnableMulticast' -Value 0 -Description 'LLMNR disabled (defends against Responder-style credential theft)'

    Add-WOTip 'DNS leak protection is on (SMHNR and LLMNR disabled). If you use a VPN, your queries no longer escape the tunnel.'
}

function Set-WODnsCacheTuning {
    $par = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters'

    # Do not cache failures: a transient DNS error should not leave a site
    # apparently "not found" for the next 15 minutes.
    Set-WORegistryValue -Path $par -Name 'MaxNegativeCacheTtl'  -Value 0 -Description 'Failed DNS answers are not cached'
    Set-WORegistryValue -Path $par -Name 'NegativeCacheTime'    -Value 0 -Description 'Negative cache time set to 0'
    Set-WORegistryValue -Path $par -Name 'NetFailureCacheTime'  -Value 0 -Description 'Network failure cache set to 0'
    Set-WORegistryValue -Path $par -Name 'NegativeSOACacheTime' -Value 0 -Description 'Negative SOA cache set to 0'

    # How long successful answers may be kept. 24 hours is too long; 4 hours is
    # fast and still reacts sensibly to IP changes.
    Set-WORegistryValue -Path $par -Name 'MaxCacheTtl' -Value 14400 -Description 'Successful DNS answers cached for at most 4 hours'

    Clear-DnsClientCache -ErrorAction SilentlyContinue
    Write-WOLog 'DNS cache configured and flushed.' -Level INFO -Indent 1
}

function Disable-WOLegacyNameResolution {
    # mDNS (.local resolution) - used to find printers and Chromecast devices
    $par = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters'
    Set-WORegistryValue -Path $par -Name 'EnableMDNS' -Value 0 -Description 'mDNS disabled'

    # NetBIOS over TCP/IP: name resolution from the 1980s, unnecessary today
    $ifRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces'
    $count = 0
    if (Test-Path $ifRoot) {
        foreach ($k in (Get-ChildItem $ifRoot -ErrorAction SilentlyContinue)) {
            Set-WORegistryValue -Path $k.PSPath -Name 'NetbiosOptions' -Value 2 -Description ("NetBIOS disabled: {0}" -f $k.PSChildName)
            $count++
        }
    }
    Write-WOLog ("NetBIOS name resolution disabled on {0} interface(s)." -f $count) -Level INFO -Indent 1
    Add-WOTip 'mDNS and NetBIOS were disabled. This removes a real attack surface, but it is also how Windows finds devices with no DNS entry: network printers, Chromecast and AirPlay targets, NAS boxes reached by name, and \\NAME shares on older machines. If any of those stop being discoverable, that is why - undo it with -Rollback.'
}

function Test-WODnsHealth {
    $state = Get-WODnsState
    $active = @($state.Adapters | Where-Object { $_.Status -eq 'Up' -and $_.Effective4.Count })

    if ($active.Count -eq 0) {
        Write-WOLog 'No active DNS configuration found.' -Level WARN -Indent 1
        return
    }

    foreach ($a in $active) {
        $server = $a.Effective4[0]
        $ms = Measure-WODnsLatency -Server $server -Samples 3

        if ($null -eq $ms) {
            Write-WOLog ("{0}: server {1} is NOT RESPONDING!" -f $a.Name, $server) -Level ERR -Indent 1
            Add-WOFinding -Title "The DNS server on '$($a.Name)' is not responding" -Severity 'High' -Category 'DNS' `
                          -Detail "Server: $server" `
                          -Remedy 'Return to automatic DNS: .\Core\DSOpt.ps1 -Dns Auto'
            continue
        }

        $lvl = if ($ms -le 40) { 'OK' } elseif ($ms -le 100) { 'INFO' } else { 'WARN' }
        Write-WOLog ("{0}: {1} -> {2} ms" -f $a.Name, $server, $ms) -Level $lvl -Indent 1

        if ($ms -gt 150) {
            Add-WOTip "DNS latency on $($a.Name) is high ($ms ms). The DNS benchmark in the menu can find you a faster provider."
        }

        $blk = Test-WODnsBlocking -Server $server
        if ($blk -lt 0) {
            Write-WOLog '   ad/tracker blocking: undetermined (the server did not answer the control query)' -Level DEBUG -Indent 2
        } elseif ($blk -gt 0) {
            Write-WOLog ("   ad/tracker blocking: {0} of {1} domains blocked" -f $blk, $Script:WODnsBlockProbes.Count) -Level INFO -Indent 2
        } else {
            Write-WOLog '   ad/tracker blocking: none' -Level DEBUG -Indent 2
        }
    }

    # DoH state
    try {
        $dohActive = @()
        foreach ($a in $active) {
            $p = "HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters\$($a.Guid)\DohInterfaceSettings\Doh"
            if (Test-Path -LiteralPath $p) {
                $dohActive += @(Get-ChildItem -LiteralPath $p -ErrorAction SilentlyContinue | ForEach-Object { $_.PSChildName })
            }
        }
        if ($dohActive.Count) {
            Write-WOLog ("Encrypted DNS (DoH) active for: {0}" -f (($dohActive | Sort-Object -Unique) -join ', ')) -Level OK -Indent 1
        } else {
            Write-WOLog 'Encrypted DNS (DoH) is not active.' -Level INFO -Indent 1
        }
    } catch { }
}

# ===========================================================================
#  ROLLBACK SUPPORT
# ===========================================================================

function Restore-WODnsSettings {
    param([Parameter(Mandatory = $true)][string]$BackupFile)

    if (-not (Test-Path -LiteralPath $BackupFile)) { return $false }

    try {
        $data = Get-Content -LiteralPath $BackupFile -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-WOLog 'The DNS backup could not be read.' -Level WARN -Indent 1
        return $false
    }

    $restored = 0
    foreach ($a in $data.adapters) {
        try {
            $idx = $a.Index
            if ($a.IsStatic -and @($a.Static4).Count) {
                $addr = @($a.Static4)
                if (@($a.Static6).Count) { $addr += @($a.Static6) }
                Set-DnsClientServerAddress -InterfaceIndex $idx -ServerAddresses $addr -ErrorAction Stop
                Write-WOLog ("{0}: DNS restored -> {1}" -f $a.Name, ($addr -join ', ')) -Level INFO -Indent 1
            } else {
                Set-DnsClientServerAddress -InterfaceIndex $idx -ResetServerAddresses -ErrorAction Stop
                Write-WOLog ("{0}: DNS returned to automatic." -f $a.Name) -Level INFO -Indent 1
            }
            $restored++
        } catch {
            Write-WOLog ("{0}: DNS could not be restored - {1}" -f $a.Name, $_.Exception.Message) -Level WARN -Indent 1
        }
    }

    # Remove the DoH registrations
    try {
        $base = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters'
        if (Test-Path $base) {
            Get-ChildItem $base -ErrorAction SilentlyContinue | ForEach-Object {
                $p = Join-Path $_.PSPath 'DohInterfaceSettings'
                if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    } catch { }

    Clear-DnsClientCache -ErrorAction SilentlyContinue
    try { Restart-Service -Name 'Dnscache' -Force -ErrorAction SilentlyContinue } catch { }

    Write-WOLog ("DNS settings restored on {0} adapter(s)." -f $restored) -Level OK
    return ($restored -gt 0)
}
