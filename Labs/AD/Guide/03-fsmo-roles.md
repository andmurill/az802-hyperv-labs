# 1.4 Manage and troubleshoot FSMO roles

**Objective (AZ-802):** Deploy and manage AD DS domain controllers > *Manage and troubleshoot Flexible Single-Master Operations (FSMO) roles*

**VMs:** ADLAB-DC01, ADLAB-DC02 (adlab.local), EMEA-DC01 (emea.adlab.local), ADLAB-SRV01 (RSAT)  **Time:** about 45 minutes

---

## Concepts

AD DS is **multi-master**: any writable DC accepts changes and replicates them to the others. A few operations would cause conflicts if two DCs did them at the same time, so exactly one DC owns each of them. That DC is the **operations master** (FSMO role holder).

| Role | Scope | What it does | If it is unavailable |
| --- | --- | --- | --- |
| **Schema master** | one per forest | The only DC that can change the schema (`adprep`, Exchange, Windows LAPS `Update-LapsADSchema`). | Schema extensions fail. Daily work is unaffected. |
| **Domain naming master** | one per forest | Adds and removes domains and application partitions in the forest. | You cannot add or remove a domain (for example promote a new child domain). |
| **RID master** | one per domain | Hands out pools of relative IDs (RIDs, 500 at a time) to every DC. A SID = domain SID + RID. | DCs keep creating objects until their current pool runs out, then object creation fails. |
| **PDC emulator** | one per domain | Top of the domain time hierarchy (the forest root PDC is the top of the forest), receives password changes urgently, processes account lockouts, is the default DC for editing GPOs and DFS namespaces. | Time drifts (Kerberos needs 5 minutes or less of skew), lockouts and new passwords take longer to apply everywhere, GPO editing goes to another DC. Users feel this one first. |
| **Infrastructure master** | one per domain | Updates references to objects in **other** domains (for example a group member from emea) by keeping phantom records current. | Cross-domain group memberships can show stale names. If every DC in the domain is a global catalog, or the AD Recycle Bin is enabled, each DC does this itself and the role matters little. |

Two operations move a role:

- **Transfer:** both DCs are online. The current holder hands the role over cleanly and is fully up to date. Always the first choice.
- **Seize:** the current holder is gone for good. The new DC takes the role without the old one agreeing, and can lose changes that never replicated (RID pools, schema changes). **A DC that a role was seized from must never come back online.** Remove it with metadata cleanup and rebuild it.

Lab layout after the build:

| Role | Holder |
| --- | --- |
| Schema master, Domain naming master (forest adlab.local) | ADLAB-DC01 |
| PDC, RID, Infrastructure master (adlab.local) | ADLAB-DC01 |
| PDC, RID, Infrastructure master (emea.adlab.local) | EMEA-DC01 |
| All five roles (forest adpartner.local) | PARTNER-DC01 |

## Lab setup

On the Hyper-V host, from the repo folder:

```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-fsmo
```

Sign in to ADLAB-SRV01 as `ADLAB\Administrator` (vmconnect, or `Enter-PSSession -VMName ADLAB-SRV01`).

---

## Task 1: Find the role holders

### GUI
1. **Domain roles:** open **Active Directory Users and Computers**, right-click **adlab.local** and select **Operations Masters**. The **RID**, **PDC** and **Infrastructure** tabs each show the current holder.
2. **Domain naming master:** open **Active Directory Domains and Trusts**, right-click the top node **Active Directory Domains and Trusts** and select **Operations Master**.
3. **Schema master:**
   - The Schema snap-in is not registered by default. Run `regsvr32 schmmgmt.dll` once from an elevated prompt.
   - Run `mmc`, then **File > Add/Remove Snap-in > Active Directory Schema**.
   - Right-click **Active Directory Schema** and select **Operations Master**.

### PowerShell
```powershell
netdom query fsmo                                              # all five roles for the current domain/forest
Get-ADDomain | Select-Object PDCEmulator, RIDMaster, InfrastructureMaster
Get-ADForest | Select-Object SchemaMaster, DomainNamingMaster
Get-ADDomain -Server emea.adlab.local | Select-Object PDCEmulator, RIDMaster, InfrastructureMaster
```

**Expected:** every role in adlab.local is on ADLAB-DC01; the emea domain roles are on EMEA-DC01.

---

## Task 2: Transfer the domain roles to ADLAB-DC02

### GUI
1. In **Active Directory Users and Computers**, right-click **adlab.local** and select **Change Domain Controller**, then choose **ADLAB-DC02**. The role always moves **to the DC the console is connected to**. Forgetting this step is the most common mistake.
2. Right-click **adlab.local** again, select **Operations Masters** and open the **RID** tab. The window shows the current holder (ADLAB-DC01) and the target (ADLAB-DC02). Click **Change**, then **Yes**.
3. Repeat on the **PDC** and **Infrastructure** tabs.
4. To transfer the domain naming master: in **Active Directory Domains and Trusts**, right-click the top node, select **Change Active Directory Domain Controller**, choose ADLAB-DC02, then **Operations Master > Change**.
5. To transfer the schema master: in the **Active Directory Schema** snap-in, select **Change Active Directory Domain Controller** to choose ADLAB-DC02, then **Operations Master > Change**. Your account must be in **Schema Admins**.

### PowerShell
```powershell
# roles by name; the numbers 0-4 also work: 0 PDC, 1 RID, 2 Infrastructure, 3 Schema, 4 Domain naming
Move-ADDirectoryServerOperationMasterRole -Identity ADLAB-DC02 -OperationMasterRole PDCEmulator, RIDMaster, InfrastructureMaster -Confirm:$false
netdom query fsmo
```

### ntdsutil (the same transfer, the classic way)
```
ntdsutil
roles
connections
connect to server ADLAB-DC02
quit
transfer PDC
transfer RID master
transfer infrastructure master
quit
quit
```

**Expected:** `netdom query fsmo` lists ADLAB-DC02 for PDC, RID pool manager and Infrastructure master.

**Why the PDC matters right after a transfer:** ADLAB-DC02 is now the time source for the domain (and, for adlab.local, the forest). Point it at a reliable time source:
```powershell
Invoke-Command -ComputerName ADLAB-DC02 { w32tm /config /reliable:yes /update; Restart-Service w32time }
Invoke-Command -ComputerName ADLAB-DC01 { w32tm /config /syncfromflags:domhier /reliable:no /update; Restart-Service w32time }
w32tm /monitor
```

---

## Task 3: Seize the roles (simulated failure of ADLAB-DC01)

> Do this only after the checkpoint. ADLAB-DC01 will be treated as dead and must not be started again until you reset the lab.

1. On the Hyper-V host: `Stop-VM ADLAB-DC01 -TurnOff`. This simulates a failed server.
2. On ADLAB-SRV01, try a transfer. It fails because the holder cannot be contacted. That is the signal to seize.
   ```powershell
   Move-ADDirectoryServerOperationMasterRole -Identity ADLAB-DC02 -OperationMasterRole SchemaMaster, DomainNamingMaster -Confirm:$false
   ```
3. Seize all five roles:
   ```powershell
   Move-ADDirectoryServerOperationMasterRole -Identity ADLAB-DC02 -OperationMasterRole 0,1,2,3,4 -Force -Confirm:$false
   ```
   With ntdsutil it's the same flow as the transfer, using `seize PDC`, `seize RID master`, `seize infrastructure master`, `seize naming master` and `seize schema master`. Ntdsutil attempts a transfer first and seizes only if that fails.
4. **Metadata cleanup** of the dead DC:
   - **GUI:** in Active Directory Users and Computers, open **Domain Controllers**, right-click **ADLAB-DC01** and select **Delete**. Confirm that the DC is permanently offline. Since Windows Server 2008 this also cleans its NTDS Settings and server objects.
   - **Also remove:** its server object in **Active Directory Sites and Services** (HQ > Servers) if it's still there, and its DNS records (A, NS and the `_msdcs` SRV records).
   - **Command line:** `ntdsutil "metadata cleanup" "remove selected server CN=ADLAB-DC01,CN=Servers,CN=HQ,CN=Sites,CN=Configuration,DC=adlab,DC=local" q q`
5. Fix DNS clients: ADLAB-DC02, ADLAB-SRV01 and the RODC must no longer point at 192.168.100.110.

**Expected:** `netdom query fsmo` lists ADLAB-DC02 for all five roles, and `dcdiag /test:knowsofroleholders /test:fsmocheck` passes on ADLAB-DC02.

---

## Verify

```powershell
netdom query fsmo
dcdiag /s:ADLAB-DC02 /test:knowsofroleholders /test:fsmocheck /test:ridmanager /v
repadmin /replsummary
w32tm /query /source /computer:ADLAB-DC02
```

## Troubleshoot

| Symptom | Likely cause | Look at / fix |
| --- | --- | --- |
| `Move-ADDirectoryServerOperationMasterRole` fails with "the role owner could not be contacted" | Current holder offline or unreachable (DNS, firewall, RPC) | Fix connectivity and transfer. Seize only if the holder is gone for good. |
| New users or computers fail to create: "the directory service has exhausted the pool of relative identifiers" | RID master unavailable and the local pool used up | `dcdiag /test:ridmanager /v`, then bring back or seize the RID master. |
| Time differs between DCs, Kerberos errors (KRB_AP_ERR_SKEW) | PDC not configured as a reliable time source after a transfer | `w32tm /query /source`, then `w32tm /config /reliable:yes` on the PDC and `/syncfromflags:domhier` on the others. |
| Two DCs claim the same role | A seized-from DC was brought back online | Isolate it, never let it replicate, demote forcefully (`Uninstall-ADDSDomainController -ForceRemoval`), then do metadata cleanup. |

Useful events: **Directory Service** log, NTDS General 2092 (role holder not up to date after a seizure) and 1837. **System** log, W32Time 36, 47 and 129 (time sync).

## Exam notes

- Forest-wide roles: **Schema** and **Domain naming** (one each per forest). Domain-wide: **PDC**, **RID** and **Infrastructure** (one each per domain). A forest with 3 domains has 2 + 3×3 = **11** roles.
- **Transfer** when both DCs are online. **Seize** only when the holder is gone permanently, and never bring that DC back.
- Role numbers for `-OperationMasterRole`: **0** PDC, **1** RID, **2** Infrastructure, **3** Schema, **4** Domain naming.
- The GUI moves a role **to the DC the console is connected to**: change the domain controller first.
- The **PDC emulator** is the time authority. The PDC of the forest root domain should sync from a reliable external source.
- **Infrastructure master** placement only matters when not every DC is a global catalog and the Recycle Bin is off.
- Schema changes (`adprep /forestprep`, `Update-LapsADSchema`) need the **schema master** online and **Schema Admins** membership.

## Clean up

On the host:
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-fsmo
```
