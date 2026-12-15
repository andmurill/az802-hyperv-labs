# Runs INSIDE a domain's first DC over PowerShell Direct (directory content, idempotent).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList $spec
# Arguments: $S = spec hashtable (Sites, SiteLinks, OUs, Users, Groups, Forwarders, Subnet, Password, Domain)

param($S)
$ErrorActionPreference = 'Stop'
$PSDefaultParameterValues['*-AD*:Server'] = 'localhost'
$base = (Get-ADDomain).DistinguishedName
$siteChanged = $false
foreach ($site in @($S.Sites | Where-Object { $_ })) {
    if (-not (Get-ADReplicationSite -Filter "Name -eq '$($site.Name)'")) {
        $def = $null
        if ($site.ReplaceDefault) { $def = Get-ADReplicationSite -Filter "Name -eq 'Default-First-Site-Name'" }
        if ($def) { Rename-ADObject -Identity $def.DistinguishedName -NewName $site.Name } else { New-ADReplicationSite -Name $site.Name }
        $siteChanged = $true
    }
    foreach ($n in @($site.Subnets | Where-Object { $_ })) {
        $cidr = "$($S.Subnet).$n"
        if (-not (Get-ADReplicationSubnet -Filter "Name -eq '$cidr'")) { New-ADReplicationSubnet -Name $cidr -Site $site.Name }
    }
}
foreach ($l in @($S.SiteLinks | Where-Object { $_ })) {
    if (-not (Get-ADReplicationSiteLink -Filter "Name -eq '$($l.Name)'")) {
        $cost = if ($l.Cost) { [int]$l.Cost } else { 100 }
        $freq = if ($l.IntervalMinutes) { [int]$l.IntervalMinutes } else { 180 }
        New-ADReplicationSiteLink -Name $l.Name -SitesIncluded @($l.Sites) -Cost $cost -ReplicationFrequencyInMinutes $freq -InterSiteTransportProtocol IP
    }
}
foreach ($ou in @($S.OUs | Where-Object { $_ })) {
    if (-not (Get-ADOrganizationalUnit -Filter "Name -eq '$ou'" -SearchBase $base -SearchScope OneLevel)) {
        New-ADOrganizationalUnit -Name $ou -Path $base -ProtectedFromAccidentalDeletion $false
    }
}
$pw = ConvertTo-SecureString $S.Password -AsPlainText -Force
foreach ($u in @($S.Users | Where-Object { $_ })) {
    if (-not (Get-ADUser -Filter "SamAccountName -eq '$($u.Name)'")) {
        $path = if ($u.OU) { "OU=$($u.OU),$base" } else { "CN=Users,$base" }
        New-ADUser -Name $u.Name -SamAccountName $u.Name -UserPrincipalName "$($u.Name)@$($S.Domain)" -AccountPassword $pw -Enabled $true -Path $path
    }
}
foreach ($g in @($S.Groups | Where-Object { $_ })) {
    if (-not (Get-ADGroup -Filter "Name -eq '$($g.Name)'")) {
        $path = if ($g.OU) { "OU=$($g.OU),$base" } else { "CN=Users,$base" }
        $scope = if ($g.Scope) { $g.Scope } else { 'Global' }
        New-ADGroup -Name $g.Name -SamAccountName $g.Name -GroupScope $scope -GroupCategory Security -Path $path
    }
    $members = @($g.Members | Where-Object { $_ })
    if ($members) { Add-ADGroupMember -Identity $g.Name -Members $members }
}
$fw = @($S.Forwarders | Where-Object { $_ })
if ($fw) { Set-DnsServerForwarder -IPAddress $fw -ErrorAction SilentlyContinue }
if ($siteChanged) {
    Restart-Service Netlogon -WarningAction SilentlyContinue
    & nltest /dsregdns | Out-Null
}

