# ADDS role plug-in: install (promotion of every DC kind, delegation of a child domain).

function Install-LabAddsRole {
    <#
    ADDS role plug-in, install step (Lab.psd1 Role DC or RODC), after the VM's first boot:
      ForestRoot  network -> new forest -> DNS/time/SRV gates -> directory content
      ChildRoot   network -> parent reachable -> new child domain -> gates -> delegation in the parent -> directory content
      Replica     network -> domain reachable -> additional DC -> gates
      Rodc        same as Replica, read-only (site required)
    Returns the domain credential PowerShell Direct accepts.
    #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][pscredential]$LocalCredential)
    $cfg = $Config; $vm = $VM; $Name = $VM.Name; $d = $VM.Domain; $local = $LocalCredential; $gw = $cfg.Network.Gateway
    switch ($vm.Kind) {
        'ForestRoot' {
            Write-LabStep "Network $($vm.Ip)" -Step 'Network'
            Set-LabGuestNetwork -VMName $Name -Credential $local -IPAddress $vm.Ip -Gateway $gw -DnsServer $vm.Ip
            $cred = Install-LabDomainController -Config $cfg -VM $vm -LocalCredential $local
            Initialize-LabDcHealth -VMName $Name -Credential $cred -DnsServer '127.0.0.1' -FirstDcOfDomain -ForestRoot -Forwarders $d.Forwarders -TimeServers $cfg.TimeServers
            Set-LabDomainContent -Config $cfg -Domain $d -VMName $Name -Credential $cred
        }
        'ChildRoot' {
            $parent = $cfg.Domains[$d.Parent]
            Write-LabStep "Network $($vm.Ip), waiting for $($parent.Name)" -Step 'Network + DC reachable'
            Set-LabGuestNetwork -VMName $Name -Credential $local -IPAddress $vm.Ip -Gateway $gw -DnsServer $parent.CreatorIp
            Wait-LabDomainReachable -VMName $Name -Credential $local -DomainName $parent.Name -DcIp $parent.CreatorIp
            # the promotion itself sets NIC DNS = parent first and a conditional forwarder to the parent (Install-LabDomainController)
            $cred = Install-LabDomainController -Config $cfg -VM $vm -LocalCredential $local
            # parent first: until its own zone exists the child DC finds the parent (naming master, KDC) only through it
            Initialize-LabDcHealth -VMName $Name -Credential $cred -DnsServer $parent.CreatorIp, '127.0.0.1' -FirstDcOfDomain -ParentDomain $parent.Name -Forwarders $d.Forwarders
            Add-LabDnsDelegation -Config $cfg -VM $vm
            Set-LabDomainContent -Config $cfg -Domain $d -VMName $Name -Credential $cred
        }
        { $_ -in 'Replica', 'Rodc' } {
            Write-LabStep "Network $($vm.Ip), waiting for $($d.Name)" -Step 'Network + DC reachable'
            Set-LabGuestNetwork -VMName $Name -Credential $local -IPAddress $vm.Ip -Gateway $gw -DnsServer $d.CreatorIp
            Wait-LabDomainReachable -VMName $Name -Credential $local -DomainName $d.Name -DcIp $d.CreatorIp
            $cred = Install-LabDomainController -Config $cfg -VM $vm -LocalCredential $local
            Initialize-LabDcHealth -VMName $Name -Credential $cred -DnsServer $d.CreatorIp, '127.0.0.1' -Forwarders $d.Forwarders -ReadOnly:($vm.Kind -eq 'Rodc') -WritableDc $d.Creator
        }
        default { throw "ADDS role: unknown DC kind '$($vm.Kind)' for $Name." }
    }
    $cred
}

function Install-LabDomainController {
    <#
    Promotes a freshly booted workgroup server (network already set) according to $VM.Kind:
      ForestRoot  new forest $VM.Domain.Name
      ChildRoot   new child domain under $VM.Domain.Parent
      Replica     additional writable DC
      Rodc        read-only DC (site required, optional delegated admin group)
    Returns the domain credential PowerShell Direct accepts after the restart.
    #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM, [Parameter(Mandatory)][pscredential]$LocalCredential)
    $d = $VM.Domain
    $spec = @{
        Kind = $VM.Kind; Domain = $d.Name; NetBios = $d.NetBios; Site = $VM.Site; Password = $Config.Password
        Parent = $d.Parent; ParentNetBios = $d.ParentNetBios; ChildLabel = $d.Label
        ParentIp = $(if ($VM.Kind -eq 'ChildRoot') { $Config.Domains[$d.Parent].CreatorIp } else { '' })
        # every new DC replicates from the domain's first DC (a child domain: from the parent's first DC). Left to itself,
        # dcpromo may pick a DC of the same wave that is still promoting, and the new domain's DNS then never comes up.
        Source = $(if ($VM.Kind -in 'Replica', 'Rodc') { "$($d.Creator).$($d.Name)" }
                   elseif ($VM.Kind -eq 'ChildRoot') { "$($Config.Domains[$d.Parent].Creator).$($d.Parent)" } else { '' })
        DelegatedAdmin = $(if ($VM.DelegatedAdmin) { "$($d.NetBios)\$($VM.DelegatedAdmin)" } else { '' })
        ForestMode = $d.ForestMode; DomainMode = $d.DomainMode
    }
    Write-LabStep "Promoting $($VM.Name) ($($VM.Kind), $($d.Name)$(if ($VM.Site) { ", site $($VM.Site)" }))" -Step 'Promotion + restart'
    $before = Get-LabGuestBootTime -VMName $VM.Name -Credential $LocalCredential     # local logon still works before dcpromo
    Invoke-LabGuest -VMName $VM.Name -Credential $LocalCredential -ArgumentList (, $spec) -ScriptFile (Get-LabGuestScript -Role ADDS -Name Promote-DC) | Out-Null
    # Restart a freshly promoted DC from the HOST: once dcpromo has finished, the local Administrator logon is no longer
    # accepted, so a restart command sent from inside the guest never arrives. A CLEAN shutdown through the Hyper-V shutdown
    # integration service needs no logon; Restart-VM -Force is a hard reset that can lose the last registry writes.
    # Members keep restarting from inside (Restart-LabGuest).
    Write-LabInfo 'promoted, restarting from the host (clean shutdown, then start)'
    try { Stop-VM -Name $VM.Name -Force -ErrorAction Stop } catch { Write-LabInfo "clean shutdown failed ($($_.Exception.Message))" -Color DarkYellow }
    $t = (Get-Date).AddMinutes(5)
    while ((Get-VM -Name $VM.Name).State -ne 'Off' -and (Get-Date) -lt $t) { Start-Sleep -Seconds 5 }
    if ((Get-VM -Name $VM.Name).State -ne 'Off') { Write-LabInfo 'not off after 5 min: turning it off' -Color DarkYellow; Stop-VM -Name $VM.Name -TurnOff -Force }
    Start-VM -Name $VM.Name
    $cred = Wait-LabGuest -VMName $VM.Name -Credential (Get-LabVMCredentialCandidate -Config $Config -VM $VM) -TimeoutMinutes 25 `
        -ArgumentList @($before.AddSeconds(20)) -Condition { param($m) (Get-CimInstance Win32_OperatingSystem).LastBootUpTime -gt $m }
    Write-LabInfo "PowerShell Direct accepted $($cred.UserName)"
    $script:CredentialCache[$VM.Name] = $cred
    Write-LabStep "Waiting for Active Directory Web Services on $($VM.Name)" -Step 'AD Web Services'
    Wait-LabGuest -VMName $VM.Name -Credential $cred -TimeoutMinutes 20 -Condition {
        $env:ADPS_LoadDefaultDrive = 0        # no AD: drive while AD DS starts (avoids a warning on every retry)
        $svc = Get-Service ADWS -ErrorAction Stop
        if ($svc.StartType -ne 'Automatic') { Set-Service ADWS -StartupType Automatic -ErrorAction SilentlyContinue }
        if ($svc.Status -ne 'Running') { Start-Service ADWS -ErrorAction SilentlyContinue; Start-Sleep -Seconds 5 }
        (Get-ADDomain -Server localhost -ErrorAction Stop).DNSRoot
    } | Out-Null
    $cred
}

function Add-LabDnsDelegation {
    # Delegation of a new child domain's zone in the parent zone, on the parent's first DC (dcpromo creates one too; this
    # makes sure it exists and clears the parent DNS cache).
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$VM)
    $cfg = $Config; $vm = $VM; $Name = $VM.Name; $d = $VM.Domain; $parent = $cfg.Domains[$d.Parent]
    Write-LabStep "Delegating $($d.Name) from $($parent.Name) on $($parent.Creator)" -Step 'DNS delegation'
    $pvm = $cfg.VMs[$parent.Creator]
    $pcred = Get-LabVMCredential -Config $cfg -VM $pvm
    if (-not $pcred) { throw "No PowerShell Direct logon on $($parent.Creator)." }
    Invoke-LabGuest -VMName $parent.Creator -Credential $pcred -ArgumentList $parent.Name, $d.Label, "$Name.$($d.Name)", $vm.Ip -ScriptBlock {
        param($Zone, $Label, $Ns, $NsIp)
        if (-not (Get-DnsServerResourceRecord -ZoneName $Zone -Name $Label -RRType NS -ErrorAction SilentlyContinue)) {
            Add-DnsServerZoneDelegation -Name $Zone -ChildZoneName $Label -NameServer $Ns -IPAddress $NsIp
        }
        Clear-DnsServerCache -Force -ErrorAction SilentlyContinue
    }
}
