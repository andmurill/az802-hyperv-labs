# ADDS role plug-in: DNS/time/SRV readiness gates of a new DC, dcdiag with repairs, self-tests, lab-level checks.

function Initialize-LabDcHealth {
    <#
    New DC after its first domain boot, as named gates in a fixed order (each fails fast with the reason):
      1. NIC DNS order          set once
      2. parent domain found    child domain only: DC locator finds a DC of the parent (naming master, KDC, replication)
      3. DNS zone loaded        recovery escalates: wait -> restart DNS (KDC first) -> built-in partition + scope Domain
                                (first DC of a domain only) -> scope Legacy (last resort)
      4. time synchronized      source by role (forest root PDC: external NTP; others: domain hierarchy), not Leap Indicator 3
                                (forest root without internet NTP: passes with a warning, it keeps its own clock)
      5. SRV record registered  this DC's site-specific _ldap SRV record on one of its DNS servers
      6. RODC only: own records in its read-only DNS copy. An RODC cannot write DNS: a writable DC registers its records
                                (MS-NRPC DsrUpdateReadOnlyServerDnsRecords) and they reach the RODC's read-only zones by
                                replication. Across sites that waits for the site link schedule (measured: 15.6 min with
                                IntervalMinutes 15, which made dcdiag fail Connectivity on <DSA GUID>._msdcs until then).
                                The gate replicates that DNS node from the writable DC now (repadmin /replsingleobj, RSO).
    #>
    param([Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential, [Parameter(Mandatory)][string[]]$DnsServer,
          [switch]$FirstDcOfDomain, [switch]$ForestRoot, [string]$ParentDomain, [string[]]$Forwarders, [string]$TimeServers = 'time.windows.com,0x8',
          [switch]$ReadOnly, [string]$WritableDc)
    Write-LabStep "Making $VMName DNS and time healthy (DNS: $($DnsServer -join ', '))" -Step 'DNS, time, SRV records'

    # 1. NIC DNS order first: a new child DC must reach the parent while its own zone does not exist yet.
    $dom = @(Invoke-LabGuest -VMName $VMName -Credential $Credential -Retry 3 -ArgumentList (, $DnsServer) -ScriptBlock {
        param($Dns)
        $env:ADPS_LoadDefaultDrive = 0
        $nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $Dns
        Clear-DnsClientCache
        Remove-Item 'C:\Windows\Temp\lab-gate-*.txt' -Force -ErrorAction SilentlyContinue   # gate pass counters
        (Get-ADDomain -Server localhost).DNSRoot
    })[-1]

    # 2. parent domain reachable
    if ($ParentDomain) {
        Invoke-LabGate -VMName $VMName -Credential $Credential -Name "parent domain $ParentDomain found by the DC locator" -TimeoutMinutes 5 -ArgumentList $ParentDomain -Test {
            param($P)
            $o = (& nltest "/dsgetdc:$P" /force 2>&1 | Out-String)
            if ($LASTEXITCODE -eq 0) { return $true }
            "nltest /dsgetdc:$P failed: $((($o -split "`r?`n") | Where-Object { $_ -match '\S' } | Select-Object -First 2) -join ' ')"
        }
    }

    # 3. the domain's AD-integrated zone, with escalating recovery (one step per pass, counted in the guest)
    Invoke-LabGate -VMName $VMName -Credential $Credential -Name "DNS zone $dom loaded" -TimeoutMinutes 12 -IntervalSeconds 15 -ArgumentList $dom, ([bool]$FirstDcOfDomain) -Test {
        param($Dom, $First)
        if (Get-DnsServerZone -Name $Dom -ErrorAction SilentlyContinue) { & ipconfig /registerdns | Out-Null; return $true }
        $f = 'C:\Windows\Temp\lab-gate-zone.txt'
        $n = 1 + $(if (Test-Path $f) { [int](Get-Content $f) } else { 0 }); Set-Content $f $n
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'DNS Server'; Id = 4013, 4512, 4513, 4000, 4007, 7691 } -MaxEvents 1 -ErrorAction SilentlyContinue
        $evText = if ($ev) { " | last DNS event $($ev.Id): " + (($ev.Message -replace '\s+', ' ') -replace '^(.{0,200}).*$', '$1') } else { '' }
        $action = 'waiting for DNS to load it'
        switch ($n) {
            12 {    # ~3 min: DNS that started before the KDC (event 7691) cannot read AD zones: KDC first, then restart DNS
                Start-Service kdc -ErrorAction SilentlyContinue; Start-Sleep -Seconds 10
                Restart-Service DNS -Force -WarningAction SilentlyContinue
                $action = 'restarted DNS (after starting the KDC)'
            }
            20 {    # ~5 min, first DC only: standard layout, built-in DomainDnsZones partition + zone with scope Domain
                if ($First) {
                    $msg = @()
                    if (-not (Get-DnsServerDirectoryPartition -Name "DomainDnsZones.$Dom" -ErrorAction SilentlyContinue)) {
                        $dp = (& dnscmd . /CreateBuiltinDirectoryPartitions /Domain 2>&1 | Out-String).Trim()
                        if ($LASTEXITCODE) { $msg += "dnscmd /CreateBuiltinDirectoryPartitions /Domain: $($dp -replace '\s+', ' ')" }
                    }
                    try { Add-DnsServerPrimaryZone -Name $Dom -ReplicationScope Domain -DynamicUpdate Secure -ErrorAction Stop }
                    catch { if ($_.Exception.Message -notmatch '9609|already exists') { $msg += "scope Domain: $($_.Exception.Message)" } }
                    $action = 'created the zone with scope Domain' + $(if ($msg) { ' - ' + ($msg -join ' / ') })
                }
            }
            28 {    # ~7 min, first DC only, last resort: scope Legacy = domain partition, no naming master needed
                if ($First) {
                    try { Add-DnsServerPrimaryZone -Name $Dom -ReplicationScope Legacy -DynamicUpdate Secure -ErrorAction Stop; $action = 'created the zone with scope Legacy (last resort)' }
                    catch { $action = "scope Legacy failed: $($_.Exception.Message)" }
                }
            }
        }
        "not loaded yet; $action$evText"
    }

    # DNS forwarders of this DNS server (per server, not replicated): needed before the forest root resolves its NTP peers
    if (@($Forwarders | Where-Object { $_ }).Count) {
        Invoke-LabGuest -VMName $VMName -Credential $Credential -Retry 2 -ArgumentList (, @($Forwarders | Where-Object { $_ })) -ScriptBlock {
            param($Fw) Set-DnsServerForwarder -IPAddress $Fw -ErrorAction SilentlyContinue; Clear-DnsServerCache -Force -ErrorAction SilentlyContinue
        } | Out-Null
    }

    # 4. time by role
    Invoke-LabGuest -VMName $VMName -Credential $Credential -Retry 3 -ArgumentList ([bool]$ForestRoot), $TimeServers -ScriptFile (Get-LabGuestScript -Role ADDS -Name Set-TimeSource) | Out-Null
    # The gate only WATCHES: w32tm needs several samples before it selects a source, and /resync (throws away the accumulated
    # samples) or /rediscover (drops and re-finds the peers) on every pass keeps it from ever getting there. One plain
    # /resync after ~2 min is the only nudge.
    Invoke-LabGate -VMName $VMName -Credential $Credential -Name "time synchronized ($(if ($ForestRoot) { "external NTP: $TimeServers" } else { 'domain hierarchy' }))" -TimeoutMinutes 7 -IntervalSeconds 15 -ArgumentList ([bool]$ForestRoot) -Test {
        param($Root)
        $f = 'C:\Windows\Temp\lab-gate-time.txt'
        $n = 1 + $(if (Test-Path $f) { [int](Get-Content $f) } else { 0 }); Set-Content $f $n
        $status = (& w32tm /query /status 2>&1 | Out-String)
        $source = (& w32tm /query /source 2>&1 | Out-String).Trim()
        $leap3 = $status -match 'Leap Indicator: 3'
        $own = $source -match 'Local CMOS Clock|Free-running'
        $host_ = $source -match 'VM IC'
        if (-not $leap3 -and -not $own -and -not $host_) {
            Restart-Service Netlogon -WarningAction SilentlyContinue -ErrorAction SilentlyContinue   # re-announce as time server
            return [pscustomobject]@{ Ok = $true; Note = "source $source" }
        }
        if ($Root -and -not $leap3 -and -not $host_ -and $n -ge 20) {
            # ~5 min without a sync from external NTP: the forest root keeps its own clock (still the reliable source)
            Restart-Service Netlogon -WarningAction SilentlyContinue -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Ok = $true; Note = "WARNING: no external NTP answered (source '$source'); the forest uses this DC's own clock. Check UDP 123 to the internet." }
        }
        if ($n -eq 8) { & w32tm /resync /nowait 2>&1 | Out-Null }
        "source '$source'$(if ($leap3) { ', Leap Indicator 3 (not synchronized)' })$(if ($host_) { ', still the Hyper-V host' })"
    }

    # 5. this DC's site SRV record. Ask each configured DNS server directly (-Server, -DnsOnly) after clearing the cache: the
    #    client caches "does not exist", and an RODC's read-only zone gets its own records only at the next replication.
    Invoke-LabGate -VMName $VMName -Credential $Credential -Name 'site SRV record registered' -TimeoutMinutes 5 -IntervalSeconds 15 -ArgumentList $dom, (, $DnsServer) -Test {
        param($Dom, $Dns)
        $site = (Get-ADDomainController -Server localhost -Identity $env:COMPUTERNAME).Site
        Clear-DnsClientCache
        $name = "_ldap._tcp.$site._sites.dc._msdcs.$Dom"
        foreach ($server in @($Dns)) {
            $srv = Resolve-DnsName $name -Type SRV -Server $server -DnsOnly -ErrorAction SilentlyContinue
            if ($srv | Where-Object { $_.NameTarget -like "$env:COMPUTERNAME.*" }) { return $true }
        }
        & ipconfig /registerdns | Out-Null
        & nltest /dsregdns 2>&1 | Out-Null
        "$name has no record for $env:COMPUTERNAME on $(@($Dns) -join ' or ') yet (re-registered)"
    }

    # 6. RODC: its own DC records (checked by the <DSA GUID>._msdcs CNAME that dcdiag Connectivity needs) on the writable DNS
    #    server AND in its own read-only copy. Missing on the writable server: ask Netlogon to register again. Only missing
    #    locally: replicate exactly that DNS node from the writable DC (repadmin /replsingleobj, the RSO mechanism RODCs use
    #    for DNS; needs no replication agreement), then reload the zone so the DNS server does not wait for its next AD poll.
    #    repadmin /syncall did NOT work here (deploy 20261215-135936: no inbound attempt in 10 min). Timeout 20 min > the
    #    15-min site link interval, so at worst this waits for scheduled replication instead of failing the build.
    if ($ReadOnly) {
        $writable = @($DnsServer | Where-Object { $_ -ne '127.0.0.1' })[0]
        Invoke-LabGate -VMName $VMName -Credential $Credential -Name 'own DNS records in the read-only zone' -TimeoutMinutes 20 -IntervalSeconds 20 -ArgumentList $writable, $WritableDc -Test {
            param($Writable, $Source)
            $env:ADPS_LoadDefaultDrive = 0
            $me = Get-ADDomainController -Server localhost -Identity $env:COMPUTERNAME
            $guid = (Get-ADObject -Identity $me.NTDSSettingsObjectDN -Server localhost).ObjectGUID
            $root = Get-ADRootDSE -Server localhost
            $forest = (Get-ADDomain -Server localhost).Forest
            $zone = "_msdcs.$forest"
            $name = "$guid.$zone"
            Clear-DnsClientCache
            $onWritable = [bool](Resolve-DnsName $name -Type CNAME -Server $Writable -DnsOnly -ErrorAction SilentlyContinue)
            $onLocal = [bool](Resolve-DnsName $name -Type CNAME -Server 127.0.0.1 -DnsOnly -ErrorAction SilentlyContinue)
            if ($onWritable -and $onLocal) { return $true }
            if (-not $onWritable) {
                & nltest /dsregdns 2>&1 | Out-Null
                return "$name is not on the writable DNS server $Writable yet (asked Netlogon to register again)"
            }
            $node = "DC=$guid,DC=$zone,CN=MicrosoftDNS,DC=ForestDnsZones,$($root.rootDomainNamingContext)"
            $rso = @(& repadmin /replsingleobj $env:COMPUTERNAME $Source $node 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
            & dnscmd /zonereload $zone 2>&1 | Out-Null
            "$name is on $Writable, not yet in this RODC's copy. repadmin /replsingleobj from ${Source}: $(if ($rso) { $rso[-1] } else { 'no output' })"
        }
    }
}

function Test-LabDcDiag {
    # dcdiag /q with retries (replication, SYSVOL/NETLOGON shares and time advertising need minutes on a new DC).
    # KccEvent is skipped: it fails for 15 minutes after any KCC error, and DCs promoted in the same wave always log one
    # while their partners are still promoting. Replication itself is checked with repadmin by Test-LabVMHealth.
    # While it retries it says every ~2 min which dcdiag tests still fail (and the first error line), so a slow DC is
    # explained while it happens. SYSVOL/NETLOGON/advertising failures get a DFSR "poll AD now" (DfsrConfig.PollDsNow):
    # by default DFSR only polls AD for configuration changes every hour.
    # Returns the remaining dcdiag output: empty = clean.
    param([Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential, [switch]$ForestRoot, [int]$TimeoutMinutes = 15,
          [string]$TimeServers = 'time.windows.com,0x8')
    Invoke-LabGuest -VMName $VMName -Credential $Credential -Retry 3 -ArgumentList ([bool]$ForestRoot), $TimeoutMinutes, (Get-Content -LiteralPath (Get-LabGuestScript -Role ADDS -Name Set-TimeSource) -Raw), $TimeServers -ScriptFile (Get-LabGuestScript -Role ADDS -Name Invoke-DcDiag)
}

function Test-LabAddsHealth {
    # Self-test of a DC (Lab.psd1 Role DC or RODC): dcdiag, SYSVOL/NETLOGON, replication, site, read-only/GC, trust.
    # Returns an ordered dictionary check => bool.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][pscredential]$Credential, [int]$DcDiagMinutes = 15)
    $r = [ordered]@{}
    $n = $VM.Name; $d = $VM.Domain
    $out = Test-LabDcDiag -VMName $n -Credential $Credential -ForestRoot:($VM.Kind -eq 'ForestRoot') -TimeoutMinutes $DcDiagMinutes -TimeServers $Config.TimeServers
    $r["$n dcdiag clean"] = [string]::IsNullOrWhiteSpace($out)
    if ($out) { Write-Host $out -ForegroundColor Yellow }
    $c = Invoke-LabGuest -VMName $n -Credential $Credential -Retry 3 -ArgumentList $VM.Site, $d.Parent -ScriptFile (Get-LabGuestScript -Role ADDS -Name Test-DC)
    $r["$n SYSVOL and NETLOGON shared"] = [bool]$c.Shares
    $r["$n no replication failures"]   = [bool]$c.ReplOk
    if ($VM.Site) { $r["$n in site $($VM.Site)"] = [bool]$c.Site }
    if ($VM.Kind -eq 'Rodc') {
        $r["$n is read-only"] = $c.ReadOnly
        if ($VM.DelegatedAdmin) { $r["$n managed by $($VM.DelegatedAdmin)"] = $c.ManagedBy -like "CN=$($VM.DelegatedAdmin),*" }
    }
    else { $r["$n writable DC + global catalog"] = (-not $c.ReadOnly) -and $c.GC }
    if ($VM.Kind -eq 'ChildRoot') {
        $r["$n two-way trust with $($d.Parent)"] = [bool]$c.Trust
        $r["$n trust secure channel to $($d.Parent)"] = [bool]$c.TrustChan
    }

    $r
}

function Test-LabAddsCrossDomain {
    # Lab-level ADDS check: every domain's first DC resolves the DCs of its conditional-forwarder targets (other forests).
    param([Parameter(Mandatory)]$Config)
    $cfg = $Config
    $all = [ordered]@{}
    foreach ($d in $cfg.Domains.Values) {
        foreach ($target in @($d.ConditionalForwarders | Where-Object { $_ })) {
            if (-not (Get-VM -Name $d.Creator -ErrorAction SilentlyContinue)) { continue }
            $cred = Get-LabVMCredential -Config $cfg -VM $cfg.VMs[$d.Creator]
            $ok = $false
            try {
                $ok = [bool](Invoke-LabRetry -Activity "$target from $($d.Creator)" -TimeoutMinutes 3 -IntervalSeconds 15 -ScriptBlock {
                    Invoke-LabGuest -VMName $d.Creator -Credential $cred -ArgumentList $target -ScriptBlock {
                        param($t) Clear-DnsServerCache -Force -ErrorAction SilentlyContinue; [bool](Resolve-DnsName "_ldap._tcp.dc._msdcs.$t" -Type SRV -DnsOnly -ErrorAction SilentlyContinue)
                    }
                })
            }
            catch { }
            $all["$($d.Creator) resolves $target DCs"] = $ok
        }
    }
    $all
}
