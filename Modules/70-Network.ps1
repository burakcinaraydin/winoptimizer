# ============================================================================
#  70-Network.ps1  -  Network maintenance, tuning and measurement
#  Only safe, reversible settings are applied by default. Stack resets
#  (winsock/ip reset) run only with -ResetNetworkStack.
#
#  The measurement half of this module deliberately produces numbers rather
#  than adjectives: real path MTU, real jitter and packet loss, real download
#  throughput. "Your internet is slow" is not a diagnosis.
# ============================================================================

function Invoke-WONetwork {
    Write-WOSection 'NETWORK' 'Cache clearing, TCP tuning, and measuring what the link actually does'

    Invoke-WOAction -Name 'Clearing network caches (DNS/ARP/NetBIOS)' -Key 'NetClearCaches' -Category 'Network' -Script {
        Clear-WONetworkCaches
    }

    Invoke-WOAction -Name 'Adapters and connection status' -Key 'NetStatus' -Category 'Network' -Script {
        Show-WONetworkStatus
    }

    Invoke-WOAction -Name 'Measuring connection quality (latency, jitter, loss)' -Key 'NetQuality' -Category 'Network' -Requires 'Network' -Script {
        Measure-WOConnectionQuality
    }

    Invoke-WOAction -Name 'Detecting the real path MTU' -Key 'NetMtu' -Category 'Network' -MinProfile 'Balanced' -Requires 'Network' -Script {
        Test-WOPathMtu
    }

    Invoke-WOAction -Name 'Measuring download throughput' -Key 'NetThroughput' -Category 'Network' -MinProfile 'Balanced' -Requires 'Network' -Script {
        Measure-WODownloadThroughput
    }

    Invoke-WOAction -Name 'Applying TCP/IP performance settings' -Key 'NetTcpTuning' -Category 'Network' -MinProfile 'Balanced' -Script {
        Set-WOTcpTuning
    }

    Invoke-WOAction -Name 'Removing network throughput throttling' -Key 'NetThrottling' -Category 'Network' -MinProfile 'Balanced' -Script {
        Set-WONetworkThrottling
    }

    Invoke-WOAction -Name 'Preventing adapters from being powered down' -Key 'NetPowerSaving' -Category 'Network' -MinProfile 'Balanced' -Script {
        Disable-WONicPowerSaving
    }

    Invoke-WOAction -Name 'Checking proxy configuration' -Key 'NetProxy' -Category 'Network' -Script {
        Test-WOProxySettings
    }

    Invoke-WOAction -Name 'IPv6 configuration sanity check' -Key 'NetIpv6' -Category 'Network' -Script {
        Test-WOIpv6Configuration
    }

    Invoke-WOAction -Name 'Saved Wi-Fi profiles' -Key 'NetWifiProfiles' -Category 'Network' -Script {
        Show-WOWifiProfiles
    }

    Invoke-WOAction -Name 'Unused virtual and disconnected adapters' -Key 'NetGhostAdapters' -Category 'Network' -Script {
        Show-WOGhostAdapters
    }

    Invoke-WOAction -Name 'Firewall rule health' -Key 'NetFirewallHealth' -Category 'Network' -Script {
        Test-WOFirewallRuleHealth
    }

    Invoke-WOAction -Name 'Disabling the Nagle algorithm (lower latency)' -Key 'NetNagle' -Category 'Network' -MinProfile 'Aggressive' `
        -AskUser -Warning 'Widely recommended for gaming, rarely measured. The theoretical gain is a few milliseconds on small packets; the cost is more, smaller packets on every connection, which can slow file transfers and interactive SSH. Apply it, measure your own latency, and roll it back if it did nothing.' -Script {
        Disable-WONagle
    }

    if ($Global:WO.ResetNetworkStack) {
        Invoke-WOAction -Name 'Resetting the TCP/IP and Winsock stack' -Key 'NetStackReset' -Category 'Network' -RequiresReboot `
            -AskUser -Warning 'VPN clients, proxies and custom firewall rules will need reconfiguring. Over RDP this WILL drop your session.' -Script {
            Reset-WONetworkStack
        }
    }
}

# ---------------------------------------------------------------------------

function Clear-WONetworkCaches {
    if (-not (Assert-WOCanMutate 'flush DNS, ARP, NetBIOS and destination caches')) { return }

    try { Clear-DnsClientCache -ErrorAction Stop; Write-WOLog 'DNS resolver cache flushed.' -Level INFO -Indent 1 }
    catch { Invoke-WONative -FilePath 'ipconfig.exe' -Arguments @('/flushdns') | Out-Null }

    Invoke-WONative -FilePath 'netsh.exe'    -Arguments @('interface', 'ip', 'delete', 'arpcache') -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'nbtstat.exe'  -Arguments @('-R')  -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'nbtstat.exe'  -Arguments @('-RR') -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'ipconfig.exe' -Arguments @('/registerdns') -SuccessCodes @(0, 1) | Out-Null
    Write-WOLog 'ARP and NetBIOS caches cleared, DNS registration refreshed.' -Level INFO -Indent 1

    Invoke-WONative -FilePath 'netsh.exe' -Arguments @('interface', 'ipv4', 'delete', 'destinationcache') -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'netsh.exe' -Arguments @('interface', 'ipv6', 'delete', 'destinationcache') -SuccessCodes @(0, 1) | Out-Null
}

function Show-WONetworkStatus {
    $adapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
    if (-not $adapters) {
        Write-WOLog 'No active network adapter.' -Level WARN -Indent 1
        return
    }

    foreach ($a in $adapters) {
        $speed = if ($a.LinkSpeed) { $a.LinkSpeed } else { '?' }
        Write-WOLog ("{0} | {1} | {2}" -f $a.Name, $a.InterfaceDescription, $speed) -Level INFO -Indent 1

        $ip = Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
              Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
        if ($ip) {
            $dns = (Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses
            Write-WOLog ("   IP: {0}/{1}  DNS: {2}" -f $ip.IPAddress, $ip.PrefixLength, ($dns -join ', ')) -Level INFO -Indent 2
        } elseif (Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -like '169.254.*' }) {
            Write-WOLog '   Self-assigned address (169.254.x.x) - DHCP did not respond.' -Level WARN -Indent 2
            Add-WOFinding -Title "Adapter '$($a.Name)' has no DHCP address" -Severity 'Medium' -Category 'Network' `
                          -Detail 'A 169.254 address means the DHCP server never answered.' `
                          -Remedy 'Check the cable or Wi-Fi connection and the router.'
        }

        # Wireless signal quality
        if ($a.InterfaceDescription -match 'Wireless|Wi-Fi|WLAN|802\.11') {
            $w = Invoke-WONative -FilePath 'netsh.exe' -Arguments @('wlan', 'show', 'interfaces') -SuccessCodes @(0, 1)
            if ($w.Output -match 'Signal\s*:\s*(\d+)%') {
                $signal = [int]$Matches[1]
                $chan = if ($w.Output -match 'Channel\s*:\s*(\d+)') { $Matches[1] } else { '?' }
                $band = if ($w.Output -match 'Radio type\s*:\s*(\S+)') { $Matches[1] } else { '' }
                $lvl = if ($signal -ge 70) { 'INFO' } elseif ($signal -ge 45) { 'WARN' } else { 'ERR' }
                Write-WOLog ("   Wi-Fi signal: {0}%  channel {1}  {2}" -f $signal, $chan, $band) -Level $lvl -Indent 2
                if ($signal -lt 45) {
                    Add-WOFinding -Title "Weak Wi-Fi signal ($signal%)" -Severity 'Medium' -Category 'Network' `
                                  -Detail "Channel $chan, $band" `
                                  -Remedy 'Move closer to the access point, or use a wired connection. No amount of TCP tuning compensates for a weak radio link.'
                }
            }
        }
    }

    # Basic reachability
    try {
        $ping = Test-Connection -ComputerName '1.1.1.1' -Count 2 -ErrorAction SilentlyContinue
        if ($ping) {
            Write-WOLog 'Internet reachable.' -Level INFO -Indent 1
        } else {
            Write-WOLog 'Internet reachability could not be confirmed (ICMP may be blocked).' -Level WARN -Indent 1
        }
    } catch { }

    try {
        $null = Resolve-DnsName -Name 'microsoft.com' -Type A -ErrorAction Stop
        Write-WOLog 'DNS resolution works.' -Level INFO -Indent 1
    } catch {
        Write-WOLog 'DNS resolution FAILED.' -Level ERR -Indent 1
        Add-WOFinding -Title 'DNS resolution is not working' -Severity 'High' -Category 'Network' `
                      -Detail 'Names cannot be resolved with the current DNS servers.' `
                      -Remedy 'Check your DNS servers, or run: .\Core\DSOpt.ps1 -Dns Auto'
    }
}

function Measure-WOConnectionQuality {
    <#
        100 pings to a well-connected anycast address, then the numbers that
        actually describe a connection: median, p95, jitter and loss.
    #>
    $target = '1.1.1.1'
    $count = 40
    $times = @()
    $lost = 0

    Write-WOLog ("Sending {0} probes to {1}..." -f $count, $target) -Level INFO -Indent 1

    # System.Net.NetworkInformation.Ping rather than Test-Connection: the
    # cmdlet goes through WMI (Win32_PingStatus), which costs far more per
    # probe than the probe itself and reports latency rounded to whole
    # milliseconds - useless for a jitter figure. This is also the only form
    # that behaves the same on Windows PowerShell 5.1 and PowerShell 7, where
    # Test-Connection changed both its output shape and its default timing.
    $ping = $null
    try { $ping = New-Object System.Net.NetworkInformation.Ping } catch { }

    if ($ping) {
        try {
            $buffer = New-Object byte[] 32
            for ($i = 0; $i -lt $count; $i++) {
                try {
                    $reply = $ping.Send($target, 1000, $buffer)
                    if ($reply -and $reply.Status -eq 'Success') { $times += [double]$reply.RoundtripTime }
                    else { $lost++ }
                } catch { $lost++ }
                Start-Sleep -Milliseconds 30   # spread the probes so a burst is not measured
            }
        } finally {
            try { $ping.Dispose() } catch { }
        }
    } else {
        for ($i = 0; $i -lt $count; $i++) {
            try {
                $r = Test-Connection -ComputerName $target -Count 1 -ErrorAction Stop
                $rt = $null
                if ($r.PSObject.Properties.Name -contains 'ResponseTime') { $rt = $r.ResponseTime }
                elseif ($r.PSObject.Properties.Name -contains 'Latency')  { $rt = $r.Latency }
                if ($null -ne $rt) { $times += [double]$rt } else { $lost++ }
            } catch {
                $lost++
            }
        }
    }

    if ($times.Count -eq 0) {
        Write-WOLog 'No probe returned - ICMP is probably filtered on this network.' -Level WARN -Indent 1
        return
    }

    $sorted = @($times | Sort-Object)
    $median = $sorted[[int]($sorted.Count / 2)]
    $p95    = $sorted[[Math]::Min($sorted.Count - 1, [int]($sorted.Count * 0.95))]
    $avg    = [Math]::Round(($times | Measure-Object -Average).Average, 1)

    # Jitter: mean absolute difference between consecutive samples
    $diffs = @()
    for ($i = 1; $i -lt $times.Count; $i++) { $diffs += [Math]::Abs($times[$i] - $times[$i - 1]) }
    $jitter = if ($diffs.Count) { [Math]::Round(($diffs | Measure-Object -Average).Average, 1) } else { 0 }

    $lossPct = [Math]::Round(($lost / $count) * 100, 1)

    Write-WOLog ("Latency: median {0} ms, average {1} ms, p95 {2} ms" -f $median, $avg, $p95) -Level INFO -Indent 1
    Write-WOLog ("Jitter: {0} ms   Packet loss: {1}%" -f $jitter, $lossPct) -Level INFO -Indent 1

    $Global:WO.NetworkQuality = [pscustomobject]@{
        Target = $target; Median = $median; Average = $avg; P95 = $p95; Jitter = $jitter; LossPct = $lossPct; Samples = $count
    }

    if ($lossPct -ge 5) {
        Add-WOFinding -Title "Packet loss of $lossPct%" -Severity 'High' -Category 'Network' `
                      -Detail "$lost of $count probes were lost." `
                      -Remedy 'Check the cable or Wi-Fi signal first, then the router. Loss above 2% breaks calls and games regardless of bandwidth.'
    } elseif ($lossPct -ge 2) {
        Add-WOFinding -Title "Packet loss of $lossPct%" -Severity 'Medium' -Category 'Network' `
                      -Detail "$lost of $count probes were lost." -Remedy 'Usually a Wi-Fi or cabling problem.'
    }

    if ($jitter -ge 30) {
        Add-WOFinding -Title "High jitter ($jitter ms)" -Severity 'Medium' -Category 'Network' `
                      -Detail 'Latency varies widely between packets.' `
                      -Remedy 'Common on congested Wi-Fi. Try a wired connection or a less crowded channel.'
    }
    if ($median -gt 120) {
        Add-WOTip "Median latency to $target is $median ms, which is high. That is a property of your connection, not of Windows."
    }
}

function Test-WOPathMtu {
    <#
        Binary search for the largest packet that survives without
        fragmentation. Matters on PPPoE links, where the real MTU is 1492 and
        an incorrectly configured 1500 causes large downloads and some HTTPS
        sites to hang - a symptom that looks like anything but MTU.
    #>
    $target = '1.1.1.1'
    $low = 1200
    $high = 1500
    $best = 0

    # Confirm the target answers at all before searching
    $probe = Invoke-WONative -FilePath 'ping.exe' -Arguments @($target, '-n', '1', '-f', '-l', '1200', '-w', '1500') -SuccessCodes @(0, 1)
    if ($probe.Output -notmatch 'TTL=') {
        Write-WOLog 'MTU discovery skipped: the probe target does not answer ICMP.' -Level INFO -Indent 1
        return
    }

    while ($low -le $high) {
        $mid = [int](($low + $high) / 2)
        $r = Invoke-WONative -FilePath 'ping.exe' -Arguments @($target, '-n', '1', '-f', '-l', "$mid", '-w', '1500') -SuccessCodes @(0, 1)
        if ($r.Output -match 'TTL=') {
            $best = $mid
            $low = $mid + 1
        } else {
            $high = $mid - 1
        }
    }

    if ($best -eq 0) {
        Write-WOLog 'Path MTU could not be determined.' -Level INFO -Indent 1
        return
    }

    # +28 for the IP and ICMP headers
    $mtu = $best + 28
    Write-WOLog ("Real path MTU: {0} bytes (largest unfragmented payload: {1})" -f $mtu, $best) -Level INFO -Indent 1
    $Global:WO.PathMtu = $mtu

    $configured = @()
    try {
        $configured = @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                        Where-Object { $_.ConnectionState -eq 'Connected' -and $_.InterfaceAlias -notmatch 'Loopback' })
    } catch { }

    foreach ($iface in $configured) {
        $current = [int]$iface.NlMtu
        if ($current -eq $mtu) {
            Write-WOLog ("{0}: MTU already correct ({1})" -f $iface.InterfaceAlias, $current) -Level INFO -Indent 2
            continue
        }
        if ($mtu -ge 1400 -and $mtu -lt $current) {
            Write-WOLog ("{0}: configured MTU {1}, real path MTU {2}" -f $iface.InterfaceAlias, $current, $mtu) -Level WARN -Indent 2
            Add-WOFinding -Title "MTU mismatch on '$($iface.InterfaceAlias)'" -Severity 'Medium' -Category 'Network' `
                          -Detail "Interface MTU is $current but the path only carries $mtu." `
                          -Remedy "Large transfers and some HTTPS sites can hang. Fix with: netsh interface ipv4 set subinterface `"$($iface.InterfaceAlias)`" mtu=$mtu store=persistent"
            Add-WOTip "The path MTU ($mtu) is smaller than the configured MTU ($current) on '$($iface.InterfaceAlias)'. This is the classic cause of stalled large downloads on PPPoE connections."
        }
    }
}

function Measure-WODownloadThroughput {
    <#
        A single 10 MB download against Cloudflare's public speed endpoint.
        Not a substitute for a proper speed test, but enough to distinguish
        "the line is slow" from "one application is slow".
    #>
    $url = 'https://speed.cloudflare.com/__down?bytes=10000000'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $client = New-Object Net.WebClient
        try {
            $data = $client.DownloadData($url)
        } finally {
            $client.Dispose()
        }
        $sw.Stop()

        if ($sw.Elapsed.TotalSeconds -le 0) { return }
        $mbps = [Math]::Round((($data.Length * 8) / $sw.Elapsed.TotalSeconds) / 1000000, 1)
        Write-WOLog ("Download throughput: {0} Mbit/s ({1} in {2:N1} s)" -f $mbps, (Format-WOBytes $data.Length), $sw.Elapsed.TotalSeconds) -Level INFO -Indent 1
        $Global:WO.Throughput = $mbps

        if ($mbps -lt 5) {
            Add-WOTip "Measured download throughput was only $mbps Mbit/s. If your connection should be faster, test again with the machine otherwise idle."
        }
    } catch {
        Write-WOLog ("Throughput test could not run: {0}" -f $_.Exception.Message) -Level DEBUG -Indent 1
    }
}

function Set-WOTcpTuning {
    # Receive window auto-tuning: on a modern network 'normal' is correct.
    # Plenty of "optimiser" tools set this to disabled and make things slower.
    $r = Invoke-WONative -FilePath 'netsh.exe' -Arguments @('int', 'tcp', 'show', 'global')

    if ($r.Output -match 'Receive Window Auto-Tuning Level\s*:\s*(\w+)') {
        $lvl = $Matches[1]
        if ($lvl -ne 'normal') {
            if (Assert-WOCanMutate "set TCP autotuninglevel from '$lvl' to 'normal'") {
                Invoke-WONative -FilePath 'netsh.exe' -Arguments @('int', 'tcp', 'set', 'global', 'autotuninglevel=normal') | Out-Null
                Add-WOJournalEntry -Kind 'netsh' -Target 'tcp-global' -Name 'autotuninglevel' -OldValue "int tcp set global autotuninglevel=$lvl" -NewValue 'normal' -Undo 'restore'
                Write-WOLog ("Receive window auto-tuning changed from '{0}' to 'normal'." -f $lvl) -Level INFO -Indent 1
            }
        } else {
            Write-WOLog 'Receive window auto-tuning is already normal.' -Level INFO -Indent 1
        }
    }

    if (-not (Assert-WOCanMutate 'apply TCP global settings (cubic, rss, ecn, heuristics)')) { return }

    # Congestion control: CUBIC is the Windows 11 default and the right choice
    Invoke-WONative -FilePath 'netsh.exe' -Arguments @('int', 'tcp', 'set', 'supplemental', 'template=internet', 'congestionprovider=cubic') -SuccessCodes @(0, 1) | Out-Null
    # ECN: causes problems with some middleboxes, leave it off
    Invoke-WONative -FilePath 'netsh.exe' -Arguments @('int', 'tcp', 'set', 'global', 'ecncapability=disabled') -SuccessCodes @(0, 1) | Out-Null
    # RSS: spreads network processing across cores
    Invoke-WONative -FilePath 'netsh.exe' -Arguments @('int', 'tcp', 'set', 'global', 'rss=enabled') -SuccessCodes @(0, 1) | Out-Null
    # Heuristics override Windows' own decisions; turn them off
    Invoke-WONative -FilePath 'netsh.exe' -Arguments @('int', 'tcp', 'set', 'heuristics', 'disabled') -SuccessCodes @(0, 1) | Out-Null

    Write-WOLog 'TCP global settings applied (autotuning=normal, cubic, RSS on).' -Level INFO -Indent 1

    # Do not cache failed DNS answers for long
    $dnsKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters'
    Set-WORegistryValue -Path $dnsKey -Name 'MaxNegativeCacheTtl' -Value 0 -Description 'Failed DNS answers are not cached'
    Set-WORegistryValue -Path $dnsKey -Name 'NegativeCacheTime'   -Value 0 -Description 'Negative DNS cache disabled'
}

function Set-WONetworkThrottling {
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'

    # 0xFFFFFFFF = no throttling. The default of 10 limits network throughput
    # to 10 packets per millisecond while multimedia is playing.
    Set-WORegistryValue -Path $key -Name 'NetworkThrottlingIndex' -Value 0xFFFFFFFF -Description 'Network throughput throttling removed'

    # System responsiveness: 20 reserves 20% for background work.
    # Desktops and gaming machines do better at 10.
    $responsiveness = if ($Global:WO.SystemInfo -and $Global:WO.SystemInfo.IsLaptop) { 14 } else { 10 }
    Set-WORegistryValue -Path $key -Name 'SystemResponsiveness' -Value $responsiveness -Description "System responsiveness = $responsiveness"

    $games = "$key\Tasks\Games"
    if (Test-Path $games) {
        Set-WORegistryValue -Path $games -Name 'GPU Priority'        -Value 8 -Description 'Game GPU priority'
        Set-WORegistryValue -Path $games -Name 'Priority'            -Value 6 -Description 'Game CPU priority'
        Set-WORegistryValue -Path $games -Name 'Scheduling Category' -Value 'High' -Type String -Description 'Game scheduling category'
        Set-WORegistryValue -Path $games -Name 'SFIO Priority'       -Value 'High' -Type String -Description 'Game disk I/O priority'
    }
}

function Disable-WONicPowerSaving {
    $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }
    $count = 0

    foreach ($a in $adapters) {
        # On a laptop, wireless power management genuinely matters for battery
        if ($Global:WO.SystemInfo -and $Global:WO.SystemInfo.IsLaptop -and $a.InterfaceDescription -match 'Wireless|Wi-Fi|WLAN|802\.11') {
            Write-WOLog ("{0}: laptop and wireless - power management preserved." -f $a.Name) -Level DEBUG -Indent 1
            continue
        }

        try {
            $pm = Get-NetAdapterPowerManagement -Name $a.Name -ErrorAction Stop
            if ($pm.AllowComputerToTurnOffDevice -eq 'Enabled') {
                if (Assert-WOCanMutate ("disable 'allow the computer to turn off this device' on {0}" -f $a.Name)) {
                    $pm.AllowComputerToTurnOffDevice = 'Disabled'
                    Set-NetAdapterPowerManagement -InputObject $pm -ErrorAction Stop
                    Add-WOJournalEntry -Kind 'power' -Target $a.Name -Name 'AllowComputerToTurnOffDevice' -OldValue 'Enabled' -NewValue 'Disabled' -Undo 'custom' `
                                       -Note 'undo in Device Manager > adapter > Power Management'
                    Write-WOLog ("{0}: device power-down disabled." -f $a.Name) -Level INFO -Indent 1
                    $count++
                }
            }
        } catch {
            Write-WOLog ("{0}: power management could not be changed." -f $a.Name) -Level DEBUG -Indent 1
        }
    }

    if ($count -eq 0) { Write-WOLog 'No adapter power setting needed changing.' -Level INFO -Indent 1 }
    else { Add-WOTip "$count network adapter(s) will no longer be powered down; this reduces dropouts after sleep." }
}

function Test-WOProxySettings {
    <#
        A proxy nobody configured is one of the oldest tricks in the malware
        book, and almost no one ever looks at this setting.
    #>
    $found = $false

    # Per-user (WinINET), in every loaded hive.
    #
    # A proxy is a per-user setting and this tool runs elevated, so HKCU is the
    # administrator's hive - almost never the hive of the person whose traffic is
    # being redirected. Checking only HKCU is checking the one account a proxy
    # planted by malware is least likely to be in.
    foreach ($hive in (Get-WOUserHiveRoots)) {
        $who = if ($hive -eq 'HKCU:') { 'this user' } else { Split-Path $hive -Leaf }
        $key = "$hive\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings"
        if (-not (Test-Path -LiteralPath $key)) { continue }
        $p = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if ($p -and $p.ProxyEnable -eq 1 -and $p.ProxyServer) {
            $found = $true
            Write-WOLog ("User proxy configured [{0}]: {1}" -f $who, $p.ProxyServer) -Level WARN -Indent 1
            Add-WOFinding -Title 'A system proxy is configured' -Severity 'Medium' -Category 'Network' `
                          -Detail "ProxyServer = $($p.ProxyServer)  (hive: $who)" `
                          -Remedy 'If you did not set this up, remove it: Settings > Network & internet > Proxy.'
        }
        if ($p -and $p.AutoConfigURL) {
            $found = $true
            Write-WOLog ("Automatic proxy configuration (PAC) URL [{0}]: {1}" -f $who, $p.AutoConfigURL) -Level WARN -Indent 1
            Add-WOFinding -Title 'An automatic proxy configuration (PAC) URL is set' -Severity 'High' -Category 'Network' `
                          -Detail ("{0}  (hive: {1})" -f $p.AutoConfigURL, $who) `
                          -Remedy 'A PAC file can silently redirect any site. Remove AutoConfigURL if you did not configure it.'
        }
    }

    # System-wide (WinHTTP)
    $wh = Invoke-WONative -FilePath 'netsh.exe' -Arguments @('winhttp', 'show', 'proxy') -SuccessCodes @(0, 1)
    if ($wh.Output -match 'Proxy Server\(s\)\s*:\s*(\S+)') {
        $found = $true
        Write-WOLog ("WinHTTP proxy: {0}" -f $Matches[1]) -Level WARN -Indent 1
        Add-WOFinding -Title 'A WinHTTP (system-wide) proxy is configured' -Severity 'Medium' -Category 'Network' `
                      -Detail $Matches[1] -Remedy 'Clear it with: netsh winhttp reset proxy'
    }

    if (-not $found) {
        Write-WOLog 'No proxy configured (direct connection).' -Level OK -Indent 1
    }
}

function Test-WOIpv6Configuration {
    <#
        Partially disabling IPv6 - a legacy of bad advice from optimisation
        guides - causes long connection delays because Windows still tries
        IPv6 first and waits for it to time out.
    #>
    $disabled = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters' -Name 'DisabledComponents' -ErrorAction SilentlyContinue).DisabledComponents

    if ($null -eq $disabled -or $disabled -eq 0) {
        Write-WOLog 'IPv6 is fully enabled (the correct configuration).' -Level OK -Indent 1
    } elseif ($disabled -eq 255) {
        Write-WOLog 'IPv6 is completely disabled (DisabledComponents = 0xFF).' -Level WARN -Indent 1
        Add-WOFinding -Title 'IPv6 is completely disabled' -Severity 'Low' -Category 'Network' `
                      -Detail 'Microsoft does not support or recommend disabling IPv6; some Windows components assume it exists.' `
                      -Remedy 'Remove DisabledComponents from HKLM\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters and restart.'
    } else {
        Write-WOLog ("IPv6 is PARTIALLY disabled (DisabledComponents = 0x{0:X})." -f $disabled) -Level WARN -Indent 1
        Add-WOFinding -Title 'IPv6 is partially disabled' -Severity 'Medium' -Category 'Network' `
                      -Detail "DisabledComponents = 0x$('{0:X}' -f $disabled). Partial configurations cause connection delays, because Windows still tries IPv6 first and waits for the timeout." `
                      -Remedy 'Either leave IPv6 fully on (recommended) or set DisabledComponents to 0xFF. Half-measures are the worst option.'
    }

    $v6 = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notmatch '^(fe80|::1)' -and $_.PrefixOrigin -ne 'WellKnown' })
    if ($v6.Count) {
        Write-WOLog ("{0} global IPv6 address(es) - your network provides IPv6." -f $v6.Count) -Level INFO -Indent 1
    } else {
        Write-WOLog 'No global IPv6 address - your network is IPv4 only.' -Level INFO -Indent 1
    }
}

function Show-WOWifiProfiles {
    $r = Invoke-WONative -FilePath 'netsh.exe' -Arguments @('wlan', 'show', 'profiles') -SuccessCodes @(0, 1)
    if ($r.Output -notmatch 'All User Profile') {
        Write-WOLog 'No saved Wi-Fi profiles (or no wireless adapter).' -Level DEBUG -Indent 1
        return
    }

    $profileNames = @()
    foreach ($line in ($r.Output -split "`r?`n")) {
        if ($line -match 'All User Profile\s*:\s*(.+)$') { $profileNames += $Matches[1].Trim() }
    }

    Write-WOLog ("{0} saved Wi-Fi profile(s)." -f $profileNames.Count) -Level INFO -Indent 1
    foreach ($p in ($profileNames | Select-Object -First 15)) {
        Write-WOLog $p -Level DEBUG -Indent 2
    }

    # Open networks set to connect automatically are a real risk
    $openAuto = @()
    foreach ($p in $profileNames) {
        $d = Invoke-WONative -FilePath 'netsh.exe' -Arguments @('wlan', 'show', 'profile', "name=`"$p`"") -SuccessCodes @(0, 1)
        $isOpen = ($d.Output -match 'Authentication\s*:\s*Open')
        $isAuto = ($d.Output -match 'Connection mode\s*:\s*Connect automatically')
        if ($isOpen -and $isAuto) { $openAuto += $p }
    }

    if ($openAuto.Count) {
        Add-WOFinding -Title "$($openAuto.Count) open Wi-Fi network(s) set to connect automatically" -Severity 'Medium' -Category 'Network' `
                      -Detail ($openAuto -join ', ') `
                      -Remedy 'Anyone can impersonate an open SSID. Remove them: netsh wlan delete profile name="<name>"'
    }

    if ($profileNames.Count -gt 25) {
        Add-WOTip "There are $($profileNames.Count) saved Wi-Fi profiles. Old ones are worth deleting: netsh wlan delete profile name=`"<name>`""
    }
}

function Show-WOGhostAdapters {
    $all = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue
    $ghosts = @($all | Where-Object { $_.Status -eq 'Disconnected' -and $_.Virtual -eq $false -and $_.HardwareInterface })

    if ($ghosts.Count -gt 0) {
        Write-WOLog ("{0} disconnected physical adapter(s):" -f $ghosts.Count) -Level INFO -Indent 1
        foreach ($g in ($ghosts | Select-Object -First 8)) {
            Write-WOLog ("{0} - {1}" -f $g.Name, $g.InterfaceDescription) -Level DEBUG -Indent 2
        }
    }

    $virtual = @($all | Where-Object { $_.Virtual -eq $true })
    if ($virtual.Count -gt 3) {
        Write-WOLog ("{0} virtual adapters (VPN/Hyper-V/VirtualBox). Removing unused ones shortens boot time." -f $virtual.Count) -Level INFO -Indent 1
        Add-WOTip "There are $($virtual.Count) virtual network adapters. Remove any you no longer use from Device Manager."
    }
}

function Test-WOFirewallRuleHealth {
    try {
        $rules = @(Get-NetFirewallRule -Enabled True -ErrorAction SilentlyContinue)
    } catch {
        return
    }

    Write-WOLog ("{0} enabled firewall rule(s)." -f $rules.Count) -Level INFO -Indent 1

    # Rules pointing at programs that no longer exist
    $broken = @()
    try {
        $appRules = @(Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue |
                      Where-Object { $_.Program -and $_.Program -ne 'Any' -and $_.Program -notmatch '^System$' })
        foreach ($ar in ($appRules | Select-Object -First 500)) {
            $prog = [Environment]::ExpandEnvironmentVariables($ar.Program)
            if (-not (Test-Path -LiteralPath $prog)) { $broken += $prog }
        }
    } catch { }

    $broken = @($broken | Sort-Object -Unique)
    if ($broken.Count -gt 10) {
        Write-WOLog ("{0} firewall rule(s) reference a program that no longer exists." -f $broken.Count) -Level INFO -Indent 1
        Add-WOTip "$($broken.Count) firewall rules point at uninstalled programs. They are harmless but clutter wf.msc."
    } elseif ($broken.Count) {
        Write-WOLog ("{0} firewall rule(s) reference a missing program." -f $broken.Count) -Level DEBUG -Indent 1
    }

    if ($rules.Count -gt 800) {
        Add-WOFinding -Title "$($rules.Count) enabled firewall rules" -Severity 'Low' -Category 'Network' `
                      -Detail 'A very large rule set slows connection setup slightly and makes auditing impractical.' `
                      -Remedy 'Review wf.msc and remove rules from software you no longer have.'
    }
}

function Disable-WONagle {
    $ifaces = Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces' -ErrorAction SilentlyContinue
    $count = 0
    foreach ($i in $ifaces) {
        $p = Get-ItemProperty -LiteralPath $i.PSPath -ErrorAction SilentlyContinue
        # Only apply to interfaces that actually have an address
        if (-not ($p.DhcpIPAddress -or $p.IPAddress)) { continue }
        Set-WORegistryValue -Path $i.PSPath -Name 'TcpAckFrequency' -Value 1 -Description "Nagle disabled: $($i.PSChildName)"
        Set-WORegistryValue -Path $i.PSPath -Name 'TCPNoDelay'      -Value 1 -Description 'TCP no-delay enabled'
        Set-WORegistryValue -Path $i.PSPath -Name 'TcpDelAckTicks'  -Value 0 -Description 'Delayed ACK disabled'
        $count++
    }
    Write-WOLog ("Nagle's algorithm disabled on {0} interface(s)." -f $count) -Level INFO -Indent 1
    Add-WOTip "Nagle's algorithm was disabled. This is an unmeasured change: compare your in-game latency against what it was, and if there is no difference, undo it with -Rollback. If file transfers or SSH feel worse, undo it regardless."
}

function Reset-WONetworkStack {
    if ($Global:WO.IsRemoteSession) {
        Write-WOLog 'Refusing to reset the network stack from inside a Remote Desktop session.' -Level ERR -Indent 1
        throw 'Network stack reset blocked: this is an RDP session and the reset would disconnect it.'
    }

    if (-not (Assert-WOCanMutate 'reset Winsock, TCP/IP and the firewall to defaults')) { return }

    Write-WOLog 'Resetting the network stack - this requires a restart.' -Level WARN -Indent 1

    Invoke-WONative -FilePath 'netsh.exe'    -Arguments @('winsock', 'reset')     -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'netsh.exe'    -Arguments @('int', 'ip', 'reset')   -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'netsh.exe'    -Arguments @('int', 'ipv6', 'reset') -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'netsh.exe'    -Arguments @('advfirewall', 'reset') -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'ipconfig.exe' -Arguments @('/release')             -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'ipconfig.exe' -Arguments @('/renew')               -SuccessCodes @(0, 1) | Out-Null
    Invoke-WONative -FilePath 'ipconfig.exe' -Arguments @('/flushdns')            -SuccessCodes @(0, 1) | Out-Null

    Add-WOJournalEntry -Kind 'netsh' -Target 'network-stack' -Name 'reset' -Undo 'none' `
                       -Note 'Winsock, TCP/IP and firewall returned to defaults; custom rules must be recreated'

    Write-WOLog 'Winsock, TCP/IP and the firewall have been returned to their defaults.' -Level INFO -Indent 1
    Add-WOTip 'The network stack was reset. VPN clients and custom firewall rules will need to be reconfigured.'
}
