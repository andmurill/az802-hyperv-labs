# Runs INSIDE a workgroup server that becomes a DC over PowerShell Direct (dcpromo for every DC kind, without restart).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList $spec
# Arguments: $S = spec hashtable built by Install-LabDomainController (Kind, Domain, NetBios, Parent, Source, Site, Password ...)

param($S)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'          # no dcpromo/feature progress boxes on the host console
Install-WindowsFeature AD-Domain-Services, DNS -IncludeManagementTools | Out-Null
$pw = ConvertTo-SecureString $S.Password -AsPlainText -Force
$p = @{ SafeModeAdministratorPassword = $pw; InstallDns = $true; NoRebootOnCompletion = $true; Force = $true; WarningAction = 'SilentlyContinue' }
switch ($S.Kind) {
    'ForestRoot' {
        $p.DomainName = $S.Domain; $p.DomainNetbiosName = $S.NetBios
        if ($S.ForestMode) { $p.ForestMode = $S.ForestMode }
        if ($S.DomainMode) { $p.DomainMode = $S.DomainMode }
        $cmd = 'Install-ADDSForest'
    }
    'ChildRoot' {
        $p.NewDomainName = $S.ChildLabel; $p.ParentDomainName = $S.Parent; $p.NewDomainNetbiosName = $S.NetBios
        # dcpromo insists on creating the delegation itself, and wants the parent admin as <DNS domain>\user
        # ("ADLAB\Administrator" fails with "You must supply a DNS resolvable domain name").
        $p.DomainType = 'ChildDomain'; $p.CreateDnsDelegation = $true
        $p.Credential = New-Object pscredential("$($S.Parent)\Administrator", $pw)
        $p.DnsDelegationCredential = $p.Credential
        if ($S.Source) { $p.ReplicationSourceDC = $S.Source }
        if ($S.Site) { $p.SiteName = $S.Site }
        if ($S.DomainMode) { $p.DomainMode = $S.DomainMode }
        $cmd = 'Install-ADDSDomain'
    }
    default {
        $p.DomainName = $S.Domain; $p.ReplicationSourceDC = $S.Source
        $p.Credential = New-Object pscredential("$($S.NetBios)\Administrator", $pw)
        if ($S.Site) { $p.SiteName = $S.Site }
        if ($S.Kind -eq 'Rodc') { $p.ReadOnlyReplica = $true; if ($S.DelegatedAdmin) { $p.DelegatedAdministratorAccountName = $S.DelegatedAdmin } }
        $cmd = 'Install-ADDSDomainController'
    }
}
# prerequisite checks can fail for a minute while the partner DC is busy: retry for 10 minutes
$deadline = (Get-Date).AddMinutes(10); $last = ''
while ($true) {
    try {
        $r = & $cmd @p -ErrorAction Stop
        if ($r -and $r.Status -and "$($r.Status)" -ne 'Success') { throw "$($r.Status): $($r.Message)" }
        break
    }
    catch { $last = $_.Exception.Message }
    if ((Get-Date) -gt $deadline) { throw "$cmd failed on ${env:COMPUTERNAME}: $last" }
    Write-Host "  $cmd attempt failed, retrying in 30 s: $last"
    Start-Sleep -Seconds 30
}
if ($S.Kind -in 'ForestRoot', 'ChildRoot') {
    New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' -Name 'Repl Perform Initial Synchronizations' -Value 0 -PropertyType DWord -Force | Out-Null
}
if ($S.Kind -eq 'ChildRoot' -and $S.ParentIp) {
    # dcpromo just put 127.0.0.1 first; undo that before the first DC boot of the new domain so DNS can reach the
    # parent's domain naming master and create DomainDnsZones.<child> (otherwise event 4512 / error 9906).
    $nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses @($S.ParentIp, '127.0.0.1')
    if (-not (Get-DnsServerZone -Name $S.Parent -ErrorAction SilentlyContinue)) {
        Add-DnsServerConditionalForwarderZone -Name $S.Parent -MasterServers $S.ParentIp -ErrorAction SilentlyContinue
    }
}
# flush what was just written: nothing may depend on the lazy registry writer before the restart
foreach ($k in 'SYSTEM\CurrentControlSet\Services\NTDS\Parameters', 'SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces', 'SYSTEM\CurrentControlSet\Services\DNS\Parameters') {
    try { $h = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($k, $true); if ($h) { $h.Flush(); $h.Close() } } catch { }
}

