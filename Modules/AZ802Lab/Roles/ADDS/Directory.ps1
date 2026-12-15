# ADDS role plug-in: directory content, initial-sync override clean-up, DNS between forests, DC DNS client order.

function Set-LabDomainContent {
    # Directory content from the lab config, created on the domain's first DC: sites, subnets and site links (forest root only),
    # OUs, users, groups and DNS forwarders. Idempotent.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Domain, [Parameter(Mandatory)][string]$VMName, [Parameter(Mandatory)][pscredential]$Credential)
    $spec = @{
        Sites = @($Domain.Sites); SiteLinks = @($Domain.SiteLinks); OUs = @($Domain.OUs); Users = @($Domain.Users); Groups = @($Domain.Groups)
        Forwarders = @($Domain.Forwarders); Subnet = $Config.Network.Subnet; Password = $Config.Password; Domain = $Domain.Name
    }
    Write-LabStep "Creating directory content in $($Domain.Name) (sites, OUs, users, groups, forwarders)" -Step 'Directory content'
    Invoke-LabGuest -VMName $VMName -Credential $Credential -Retry 3 -ArgumentList (, $spec) -ScriptFile (Get-LabGuestScript -Role ADDS -Name Set-DomainContent)
}

function Clear-LabInitialSyncOverride {
    # Finishing phase: removes 'Repl Perform Initial Synchronizations' from every DC that got it at promotion (first DC of a
    # domain/forest). Takes effect at the next boot; from then on a DC waits for one successful sync with a partner before it
    # advertises (Microsoft default). Reset-Lab therefore starts all DCs together.
    param([Parameter(Mandatory)]$Config)
    foreach ($vm in @($Config.VMs.Values | Where-Object { $_.Kind -in 'ForestRoot', 'ChildRoot' -and (Get-VM -Name $_.Name -ErrorAction SilentlyContinue) })) {
        $cred = Get-LabVMCredential -Config $Config -VM $vm
        if (-not $cred) { Write-Warning "$($vm.Name): no PowerShell Direct logon; initial-sync override not removed."; continue }
        Invoke-LabGuest -VMName $vm.Name -Credential $cred -Retry 2 -ScriptBlock {
            Remove-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' -Name 'Repl Perform Initial Synchronizations' -ErrorAction SilentlyContinue
        }
        Write-LabInfo "$($vm.Name): initial-sync override removed (Microsoft default from the next boot)"
    }
}

function Set-LabConditionalForwarder {
    # Conditional forwarders between forests (Domains[].ConditionalForwarders), stored forest-wide in AD on the source forest.
    param([Parameter(Mandatory)]$Config)
    foreach ($d in $Config.Domains.Values) {
        foreach ($target in @($d.ConditionalForwarders | Where-Object { $_ })) {
            if (-not $Config.Domains.Contains($target)) { throw "Domain $($d.Name): conditional forwarder target $target is not a lab domain." }
            $t = $Config.Domains[$target]
            $ips = @($t.WritableDcIps | Where-Object { $ip = $_; $Config.VMs.Values | Where-Object { $_.Ip -eq $ip -and (Get-VM -Name $_.Name -ErrorAction SilentlyContinue) } })
            if (-not $ips -or -not (Get-VM -Name $d.Creator -ErrorAction SilentlyContinue)) { continue }
            Write-LabStep "Conditional forwarder on $($d.Creator): $target -> $($ips -join ', ')"
            $cred = Get-LabVMCredential -Config $Config -VM $Config.VMs[$d.Creator]
            Invoke-LabGuest -VMName $d.Creator -Credential $cred -ArgumentList $target, $ips -ScriptBlock {
                param($Zone, $Ips)
                if (Get-DnsServerZone -Name $Zone -ErrorAction SilentlyContinue) { Set-DnsServerConditionalForwarderZone -Name $Zone -MasterServers $Ips }
                else { Add-DnsServerConditionalForwarderZone -Name $Zone -MasterServers $Ips -ReplicationScope Forest }
                Clear-DnsServerCache -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Set-LabDcDnsOrder {
    # Domains with several writable DCs: each points first at another writable DC, then at itself (never only at itself).
    param([Parameter(Mandatory)]$Config)
    foreach ($d in $Config.Domains.Values) {
        $writable = @($Config.VMs.Values | Where-Object { $_.Domain.Name -eq $d.Name -and $_.Role -eq 'DC' -and (Get-VM -Name $_.Name -ErrorAction SilentlyContinue) })
        if ($writable.Count -lt 2) { continue }
        foreach ($dc in $writable) {
            $partner = $writable | Where-Object { $_.Name -ne $dc.Name } | Select-Object -First 1
            $cred = Get-LabVMCredential -Config $Config -VM $dc
            Set-LabGuestDnsClient -VMName $dc.Name -Credential $cred -DnsServer $partner.Ip, '127.0.0.1'
            Write-LabInfo "$($dc.Name) DNS: $($partner.Ip), 127.0.0.1"
        }
    }
}
