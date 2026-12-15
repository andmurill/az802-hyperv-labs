# 2.3 Configure and manage AD DS replication

**Objective (AZ-802):** *Configure and manage AD DS replication*

**VMs:** ADLAB-DC01, ADLAB-DC02, ADLAB-RODC01, EMEA-DC01  **Time:** about 45 minutes

---

## Concepts

- **Multi-master, pull-based.** Each DC pulls changes from its **replication partners** over **connection objects** (inbound only, one per partner).
- **KCC.** The Knowledge Consistency Checker on every DC builds the connections automatically:
  - inside a site, a **ring** with at most 3 hops between any two DCs;
  - between sites, through the **ISTG** and the bridgeheads (chapter 05).
- **Partitions (naming contexts).** Replicated separately:
  - Schema and Configuration go to every DC in the forest.
  - Each domain partition goes to the DCs of that domain, and as a partial copy to every GC.
  - DomainDnsZones and ForestDnsZones go to the DNS servers.
- **What changed and who has it:**
  - **USN** (update sequence number): a local counter that rises with every change on that DC.
  - **High-watermark vector:** per partner, the highest USN already received from it.
  - **Up-to-dateness vector:** per originating DC, the highest originating change already seen. It prevents changes from replicating twice.
  - **Metadata per attribute:** version, timestamp and originating DC. Conflicts are resolved by **higher version**, then **later timestamp**, then **higher GUID**.
- **Urgent replication.** Account lockouts, RID changes and trust secrets go immediately. Password changes are pushed to the **PDC emulator** at once.
- **SYSVOL** (scripts, GPO files) replicates separately through **DFSR**, not AD replication.
- **Tombstone lifetime:** 180 days by default. A DC offline longer than that must not come back, or it re-creates deleted objects (lingering objects).

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-repl
```

---

## Task 1: See the topology and status

### GUI
**Active Directory Sites and Services > Sites > HQ > Servers > ADLAB-DC02 > NTDS Settings**: the connection objects in the right pane are the inbound partners. Right-click a connection and select **Replicate Now**. Right-click **NTDS Settings > All Tasks > Check Replication Topology** to make the KCC run now.

### PowerShell / tools
```powershell
repadmin /replsummary                       # one-page health: largest delta, failures per DC
repadmin /showrepl *                        # every DC, every partition, last success/failure
Get-ADReplicationPartnerMetadata -Target ADLAB-DC02 -Scope Server | Select-Object Partner, Partition, LastReplicationSuccess, LastReplicationResult
Get-ADReplicationConnection -Filter * | Select-Object Name, ReplicateFromDirectoryServer, ReplicateToDirectoryServer
Get-ADReplicationFailure -Target ADLAB-DC02
```

---

## Task 2: Watch replication happen

1. On ADLAB-DC01: `New-ADUser repltest1 -Path 'OU=LabUsers,DC=adlab,DC=local'`
2. Right away: `Get-ADUser repltest1 -Server ADLAB-DC02`. It usually appears within about 15 s (intra-site change notification).
3. `Get-ADUser repltest1 -Server ADLAB-RODC01` takes longer, because Branch replicates on the site link interval (15 min). Force it:
   ```powershell
   repadmin /syncall ADLAB-RODC01 /Ade        # A all partitions, d DNs, e enterprise (cross-site)
   repadmin /replicate ADLAB-RODC01 ADLAB-DC01 "DC=adlab,DC=local"
   ```
4. Attribute metadata (who changed what, which version):
   ```powershell
   repadmin /showobjmeta ADLAB-DC02 "CN=repltest1,OU=LabUsers,DC=adlab,DC=local"
   Get-ADReplicationAttributeMetadata "CN=repltest1,OU=LabUsers,DC=adlab,DC=local" -Server ADLAB-DC02 | Select-Object AttributeName, Version, LastOriginatingChangeDirectoryServerIdentity
   ```

---

## Task 3: Up-to-dateness vector and USNs
```powershell
Get-ADReplicationUpToDatenessVectorTable -Target ADLAB-DC02 | Select-Object Partner, UsnFilter, LastReplicationSuccess
repadmin /showutdvec ADLAB-DC02 DC=adlab,DC=local
(Get-ADRootDSE -Server ADLAB-DC01).highestCommittedUSN
```
**Why:** if a restored DC reuses old USNs without the database knowing it was restored, partners believe they already have those changes. That is a **USN rollback**, which is why DCs are restored only with supported backups (chapter 19) or VM-GenerationID-aware checkpoints.

---

## Task 4: Manual connection object (and why to avoid it)
GUI: **NTDS Settings of ADLAB-DC02 > New Active Directory Domain Services Connection**, then pick ADLAB-RODC01's hub partner. Manual connections are never deleted by the KCC. They're only useful in rare designs; prefer site link changes.

---

## Task 5: Replication of the application (DNS) partitions
```powershell
Get-DnsServerZone -ComputerName ADLAB-DC02 | Select-Object ZoneName, ReplicationScope, IsDsIntegrated
repadmin /showrepl ADLAB-DC02 DC=DomainDnsZones,DC=adlab,DC=local
```
Changing a zone's replication scope (GUI: **DNS > zone > Properties > General > Replication: Change**) moves it between the *Forest*, *Domain*, *Legacy (domain partition)* and *Custom* partitions.

---

## Verify
```powershell
repadmin /replsummary            # 0 failures
dcdiag /test:replications /e /q  # empty = clean
```

## Troubleshoot (details in chapter 21)

| Error | Meaning | First check |
| --- | --- | --- |
| **1722** RPC server unavailable | Network, firewall, DNS name of the partner | `Test-NetConnection ADLAB-DC01 -Port 135`, then dynamic RPC ports |
| **8524** DNS lookup failure | CNAME `<DSA GUID>._msdcs.<forest>` doesn't resolve | `dcdiag /test:dns`, `nltest /dsregdns` |
| **5** Access denied | Secure channel or time skew of the DC account | `w32tm /query /status`, `netdom resetpwd` on the DC |
| **8606 / 1988** lingering objects | DC was offline longer than the tombstone lifetime | `repadmin /removelingeringobjects` |
| **2042** too long since last replication | Same tombstone issue | Don't force; demote and rebuild the DC |

## Exam notes
- Pull replication over KCC-generated connection objects; ring inside a site; ISTG between sites.
- `repadmin /replsummary`, `/showrepl`, `/syncall /AdeP`, `/replicate`, `/showobjmeta`, `/showutdvec`.
- `Get-ADReplicationPartnerMetadata`, `Get-ADReplicationFailure`, `Get-ADReplicationUpToDatenessVectorTable`, `Get-ADReplicationAttributeMetadata`.
- Conflict resolution: version, then timestamp, then GUID.
- Tombstone lifetime of 180 days; lingering objects; USN rollback.
- SYSVOL replicates with DFSR, not AD replication.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-repl
```
