# 1.1 Deploy and manage domain controllers locally

**Objective (AZ-802):** Deploy and manage AD DS domain controllers > *Deploy and manage domain controllers locally*

**VMs:** ADLAB-DC01, ADLAB-DC02, ADLAB-SRV01 (as a server to promote)  **Time:** about 60 minutes

---

## Concepts

A **domain controller (DC)** holds a writable copy of its domain partition and the forest-wide **configuration** and **schema** partitions. If DNS is installed on it, it also holds the **DomainDnsZones** and **ForestDnsZones** application partitions. Promoting a server means:

- installing the **AD DS role** (binaries only, through Server Manager or `Install-WindowsFeature`),
- running the **promotion** (`Install-ADDSForest`, `Install-ADDSDomain` or `Install-ADDSDomainController`). Promotion creates or copies the database (`C:\Windows\NTDS\ntds.dit`), creates SYSVOL (`C:\Windows\SYSVOL`, replicated by DFSR), registers DNS records and makes the server a DC.

| Deployment | Cmdlet | When |
| --- | --- | --- |
| New forest | `Install-ADDSForest` | First DC of a new organisation |
| New domain in an existing forest | `Install-ADDSDomain` (`-DomainType ChildDomain` or `TreeDomain`) | Separate namespace or administration, same forest |
| Additional DC | `Install-ADDSDomainController` | Redundancy, a new site, load |
| Read-only DC | `Install-ADDSDomainController -ReadOnlyReplica` | Branch offices with weak physical security (chapter 02) |

Design rules worth knowing for the exam:

- **At least two DCs per domain.** One DC is a single point of failure for logons, DNS and Group Policy.
- **Global catalog (GC):** holds a partial copy of every object in the forest. GCs are needed for logon (universal group membership) and forest-wide searches. Make every DC a GC unless you have a reason not to.
- **DNS on DCs:** AD-integrated zones replicate with AD. Each DC should point first at **another** DC and then at itself (`127.0.0.1`), never only at itself.
- **Install From Media (IFM):** an additional DC can be seeded from a media set created with `ntdsutil ifm`, instead of replicating the whole database over the WAN.
- **Functional levels:** the forest and domain functional level decides which features are available and which OS versions may still be DCs. Windows Server 2016 is the current level for Server 2016-2022 DCs. Raising a level is one-way.
- **Server Core** is the recommended DC installation (smaller attack surface and fewer updates). The lab uses Desktop Experience so the GUI tasks work.

Lab state after the build: ADLAB-DC01 (first DC of `adlab.local`, all FSMO roles, GC, DNS) and ADLAB-DC02 (additional DC, GC, DNS), both in site HQ.

## Lab setup

```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-dc
```

---

## Task 1: Inspect the domain controllers

### GUI
1. **Server Manager** on ADLAB-DC01: the **AD DS** and **DNS** tiles show the roles and their events.
2. **Active Directory Users and Computers > adlab.local > Domain Controllers** lists the DC computer objects. Open **ADLAB-DC02 > Properties > General** to see the **DC Type** (GC or not).
3. **Active Directory Sites and Services > Sites > HQ > Servers > ADLAB-DC02 > NTDS Settings > Properties**: the **Global Catalog** check box.

### PowerShell
```powershell
Get-ADDomainController -Filter * | Format-Table Name, Site, IsGlobalCatalog, IsReadOnly, OperatingSystem, IPv4Address
nltest /dclist:adlab.local
Get-ADDomain  | Select-Object DomainMode, PDCEmulator
Get-ADForest  | Select-Object ForestMode, GlobalCatalogs
Get-ADRootDSE | Select-Object domainFunctionality, forestFunctionality
```

---

## Task 2: Promote ADLAB-SRV01 to an additional DC

ADLAB-SRV01 is a domain member with RSAT. In this task it becomes a third DC, and then it's demoted again.

### GUI
1. On ADLAB-SRV01 open **Server Manager > Manage > Add Roles and Features**, select **Active Directory Domain Services**, add the features it proposes, and click **Install**.
2. Click the **notification flag > Promote this server to a domain controller**.
3. **Deployment Configuration:** *Add a domain controller to an existing domain*, domain `adlab.local`, credentials `ADLAB\Administrator`.
4. **Domain Controller Options:** **DNS server** and **Global Catalog** checked, **Site name: HQ**, DSRM password `M!crosoft`.
5. **DNS Options:** ignore the delegation warning (the zone is AD-integrated).
6. **Additional Options:** *Replicate from: Any domain controller*, or pick ADLAB-DC01.
7. **Paths:** keep the defaults (`C:\Windows\NTDS`, `C:\Windows\SYSVOL`).
8. **Review Options > View script:** the wizard shows the exact PowerShell it will run. This is a useful way to learn the parameters.
9. **Prerequisites Check > Install.** The server restarts as a DC.

### PowerShell
```powershell
Install-WindowsFeature AD-Domain-Services -IncludeManagementTools
Install-ADDSDomainController -DomainName adlab.local -SiteName HQ -InstallDns `
    -Credential (Get-Credential ADLAB\Administrator) `
    -SafeModeAdministratorPassword (Read-Host -AsSecureString 'DSRM password') -Force
```
Run `Test-ADDSDomainControllerInstallation` with the same parameters first: it runs only the prerequisite checks.

**Expected:** after the restart, `Get-ADDomainController -Filter *` lists three DCs, and the new one has SYSVOL and NETLOGON shares (`net share`).

---

## Task 3: Install From Media (IFM)

1. On ADLAB-DC01 create the media (database + SYSVOL):
   ```
   ntdsutil "activate instance ntds" ifm "create sysvol full C:\IFM" quit quit
   ```
2. Copy `C:\IFM` to the server to be promoted (for example `\\ADLAB-SRV01\c$\IFM`).
3. **GUI:** in the wizard's **Additional Options** page, check **Install from media** and give the path.
   **PowerShell:** add `-InstallationMediaPath C:\IFM` to `Install-ADDSDomainController`.

**Why:** the new DC loads the database from disk and replicates only the changes made since the media was created. This matters for large databases over slow links. The media contains password hashes, so protect it like a DC.

---

## Task 4: Demote a domain controller

### GUI
**Server Manager > Manage > Remove Roles and Features**, clear **Active Directory Domain Services**, then **Demote this domain controller** in the dialog. If this is the last DC of the domain, tick *Last domain controller in the domain*. Set a new local Administrator password.

### PowerShell
```powershell
Uninstall-ADDSDomainController -LocalAdministratorPassword (Read-Host -AsSecureString 'New local admin password') -Force
# afterwards: Uninstall-WindowsFeature AD-Domain-Services
```
A DC that can't reach the domain any more is removed with `-ForceRemoval`, followed by metadata cleanup (chapter 03, task 3).

---

## Task 5: Global catalog and functional levels

```powershell
# turn GC off and on for ADLAB-DC02 (options bit 1 on NTDS Settings)
$ntds = (Get-ADDomainController ADLAB-DC02).NTDSSettingsObjectDN
Set-ADObject $ntds -Replace @{options = 0}      # not a GC
Set-ADObject $ntds -Replace @{options = 1}      # GC again
# functional levels (one-way!): look, don't raise in the lab unless you want to
Get-ADForest | Select-Object ForestMode
# Set-ADForestMode -Identity adlab.local -ForestMode Windows2016Forest
```
GUI: **Sites and Services > NTDS Settings > Global Catalog**; **Domains and Trusts > right-click the domain > Raise Domain Functional Level**.

---

## Verify
```powershell
dcdiag /s:ADLAB-DC02 /q                      # empty output = healthy
repadmin /replsummary
Resolve-DnsName _ldap._tcp.dc._msdcs.adlab.local -Type SRV
Get-SmbShare SYSVOL, NETLOGON -CimSession ADLAB-DC02
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Prerequisite check: *"An Active Directory domain controller for the domain could not be contacted"* | The server's DNS points at a non-DC or public DNS | Point the NIC at a DC of the domain, then `Resolve-DnsName _ldap._tcp.dc._msdcs.<domain> -Type SRV` |
| New DC has no SYSVOL/NETLOGON share | DFSR initial SYSVOL sync not finished or failing | DFS Replication log, events 4614 (waiting) and 4604 (done); `dcdiag /test:sysvolcheck /test:netlogons` |
| Clients can't find the new DC | SRV records not registered | `nltest /dsregdns`, then restart Netlogon |
| Promotion fails on credentials in a child domain | Admin given as NETBIOS\user | Use `adlab.local\Administrator` (DNS domain name) |

Logs: `C:\Windows\debug\dcpromo.log` and `dcpromoui.log`; Event Viewer > **Directory Service**, **DFS Replication**, **DNS Server**.

## Exam notes
- `Install-ADDSForest`, `Install-ADDSDomain`, `Install-ADDSDomainController`, `Uninstall-ADDSDomainController`. Use `Test-ADDS*` for checks only.
- The wizard's **View script** button produces the equivalent PowerShell.
- IFM: `ntdsutil ifm "create sysvol full <path>"` and `-InstallationMediaPath`.
- DNS client on a DC: partner first, loopback second.
- Every DC a GC is the default and the recommended design. Infrastructure master placement then doesn't matter.
- Functional levels are one-way. Rollback only through a forest recovery.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-dc
```
