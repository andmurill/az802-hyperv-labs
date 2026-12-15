# Runs INSIDE a DC over PowerShell Direct (DC diagnostics (services, NTDS, DNS zones/partitions, replication, dcdiag)).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList @()
# Arguments: none

$out = New-Object System.Collections.Generic.List[string]
$section = {
    param($title, $sb)
    $out.Add(''); $out.Add("===== $title")
    try { $out.Add(((& $sb) | Out-String -Width 250).TrimEnd()) } catch { $out.Add("(error: $($_.Exception.Message))") }
}
& $section 'Services' { Get-Service NTDS, DNS, Netlogon, kdc, ADWS, DFSR, W32Time -ErrorAction SilentlyContinue | Format-Table Name, Status, StartType -AutoSize }
& $section 'NTDS parameters (initial sync)' { Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' | Select-Object 'Repl Perform Initial Synchronizations', 'Global Catalog Promotion Complete' | Format-List }
& $section 'rootDSE' { $r = [adsi]'LDAP://localhost/RootDSE'; "isSynchronized: $($r.isSynchronized)  isGlobalCatalogReady: $($r.isGlobalCatalogReady)  dnsHostName: $($r.dnsHostName)" }
& $section 'DNS zones' { Get-DnsServerZone | Format-Table ZoneName, ZoneType, IsDsIntegrated, ReplicationScope, DirectoryPartitionName -AutoSize }
& $section 'DNS directory partitions' { Get-DnsServerDirectoryPartition | Format-Table DirectoryPartitionName, State, Flags, ZoneCount -AutoSize }
& $section 'DNS forwarders' { Get-DnsServerForwarder | Format-List IPAddress, UseRootHint }
& $section 'repadmin /showrepl' { repadmin /showrepl localhost 2>&1 }
& $section 'dcdiag /q' { dcdiag /q /skip:DFSREvent /skip:SystemLog 2>&1 }
$out -join "`r`n"
