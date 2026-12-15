# 1.2 / 1.3 Deploy RODCs and manage account security on an RODC

**Objectives (AZ-802):** *Deploy Read-Only Domain Controllers (RODCs)*; *Manage account security on an RODC*

**VMs:** ADLAB-DC01, ADLAB-RODC01 (site Branch), ADLAB-SRV01  **Time:** about 60 minutes

---

## Concepts

A **read-only domain controller** is meant for places where the server can't be physically protected, such as a branch office cupboard.

- **Read-only database.** Nobody can write to it; changes are referred to a writable DC. Replication is **inbound only**, so a tampered RODC can't push changes back.
- **No passwords by default.** An RODC stores **no** password hashes unless the **Password Replication Policy (PRP)** allows them. If it's stolen, only the accounts it cached are exposed, and you know exactly which ones.
- **Authentication.** When a user signs in at the branch, the RODC forwards the request to a writable DC. If the account is allowed by the PRP, the RODC then asks for that password and caches it, so the next logon works even if the WAN is down.
- **Its own krbtgt.** Each RODC gets its own `krbtgt_<number>` account. Tickets it issues can't be used against writable DCs.
- **Read-only DNS.** The RODC holds a read-only copy of AD-integrated zones and refers dynamic updates to a writable DNS server.
- **Administrator role separation.** A delegated group (here `ADLAB\BranchAdmins`) is a **local** administrator on the RODC only: patching, drivers, reboots. It has no rights in the domain.
- **Site placement.** RODCs register **site-specific** DNS records only, so clients in other sites don't use them.

### Password Replication Policy

| List | Meaning |
| --- | --- |
| **Allowed RODC Password Replication Group** (domain group) plus the RODC's **Allowed** list | Accounts whose passwords may be cached |
| **Denied RODC Password Replication Group** plus the **Denied** list | Never cached. Denied wins over allowed. By default this covers Domain Admins, Enterprise Admins, Schema Admins, Cert Publishers, krbtgt and Group Policy Creator Owners |
| **Revealed** (`msDS-RevealedList`) | Accounts whose passwords are cached on the RODC now |
| **Authenticated to** (`msDS-AuthenticatedToAccountList`) | Accounts that authenticated through the RODC; the candidates to allow |

The **computer accounts** of the branch must be allowed too. Otherwise computer logon and secure channel still go to the hub.

Lab state: ADLAB-RODC01 is an RODC of `adlab.local` in site **Branch** (`<subnet>.128/26`), managed by `ADLAB\BranchAdmins`, with the default PRP. Users `branchuser1` and `branchuser2` are in group `BranchUsers`.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-rodc
```

---

## Task 1: Inspect the RODC

### GUI
- **AD Users and Computers > Domain Controllers > ADLAB-RODC01 > Properties**: the **General** tab shows *DC Type: Read-only, Domain Controller*. The **Managed By** tab shows BranchAdmins.
- **Password Replication Policy** tab: the default Allowed/Denied entries. The **Advanced** button shows *Accounts whose passwords are stored on this RODC* and *Accounts that have been authenticated to this RODC*.

### PowerShell
```powershell
Get-ADDomainController ADLAB-RODC01 | Select-Object Name, Site, IsReadOnly, IsGlobalCatalog
Get-ADDomainControllerPasswordReplicationPolicy -Identity ADLAB-RODC01 -Allowed
Get-ADDomainControllerPasswordReplicationPolicy -Identity ADLAB-RODC01 -Denied
Get-ADDomainControllerPasswordReplicationPolicyUsage -Identity ADLAB-RODC01 -RevealedAccounts
Get-ADUser -Filter 'Name -like "krbtgt*"' | Select-Object Name        # krbtgt and krbtgt_<n> for the RODC
```

---

## Task 2: Allow the branch users and pre-populate their passwords

### GUI
1. **ADLAB-RODC01 > Properties > Password Replication Policy > Add**, choose *Allow passwords for the account to replicate to this RODC*, and add **BranchUsers**.
2. **Advanced > Prepopulate Passwords**, then add `branchuser1`.

### PowerShell
```powershell
Add-ADDomainControllerPasswordReplicationPolicy -Identity ADLAB-RODC01 -AllowedList 'BranchUsers'
repadmin /rodcpwdrepl ADLAB-RODC01 ADLAB-DC01 branchuser1          # prepopulate one account now
Get-ADDomainControllerPasswordReplicationPolicyUsage -Identity ADLAB-RODC01 -RevealedAccounts | Select-Object Name
```
**Expected:** `branchuser1` is in the revealed list. `branchuser2` appears only after it authenticates through the RODC.

**Why prepopulate:** the branch can then sign in on the first day even if the WAN link is down, because the RODC already holds the hashes.

---

## Task 3: Show that admins are never cached

```powershell
repadmin /rodcpwdrepl ADLAB-RODC01 ADLAB-DC01 Administrator
```
**Expected:** this is denied, because Administrator is in Domain Admins and therefore in the Denied RODC Password Replication Group. Denied always wins.

---

## Task 4: Administrator role separation

1. Add `branchuser1` to **BranchAdmins**.
2. Sign in to ADLAB-RODC01 as `ADLAB\branchuser1`. It can manage the server locally (services, local tools) but can't change anything in AD.
3. Command-line view of the local admin role: `dsmgmt "local roles" "show role administrators" quit quit` on the RODC.

Without a *Managed By* entry, use `dsmgmt local roles add <user> administrators`.

---

## Task 5: Staged (two-step) RODC deployment

Useful when Domain Admins pre-create the account and a branch technician finishes the install.

1. **Pre-create the account.** GUI: **AD Users and Computers > right-click Domain Controllers > Pre-create Read-only Domain Controller account**. PowerShell:
   ```powershell
   Add-ADDSReadOnlyDomainControllerAccount -DomainControllerAccountName ADLAB-RODC02 -DomainName adlab.local `
       -SiteName Branch -DelegatedAdministratorAccountName 'ADLAB\BranchAdmins'
   ```
2. **Attach the server.** On a workgroup server named ADLAB-RODC02, a delegated admin runs:
   ```powershell
   Install-ADDSDomainController -DomainName adlab.local -UseExistingAccount -Credential (Get-Credential) `
       -SafeModeAdministratorPassword (Read-Host -AsSecureString) -InstallDns
   ```
   (This needs an extra VM. In the lab, doing step 1 and reviewing the pre-created object is enough.)

---

## Task 6: Respond to a stolen RODC

GUI: **AD Users and Computers > Domain Controllers > ADLAB-RODC01 > Delete**. In the dialog, tick **Reset all passwords for user accounts that were cached on this RODC** (and optionally computers), and export the list of cached accounts to a file.

**Why:** deleting the RODC account removes its krbtgt_n, which invalidates the tickets it issued. Resetting the revealed passwords makes the stolen hashes useless.

> Destructive: do this last, then reset the lab.

---

## Verify
```powershell
dcdiag /s:ADLAB-RODC01 /q
repadmin /showrepl ADLAB-RODC01            # inbound only, from ADLAB-DC01/ADLAB-DC02
nltest /dsgetsite                        # on ADLAB-RODC01: Branch
Resolve-DnsName _ldap._tcp.Branch._sites.dc._msdcs.adlab.local -Type SRV
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Branch users can't sign in when the WAN is down | Their passwords (or their computers') aren't cached | Allow them in the PRP and prepopulate (task 2); include the computer accounts |
| `rodcpwdrepl` fails | Account in a denied group, or the RODC can't reach a writable DC | Check the Denied list and connectivity |
| Clients in HQ use the RODC | Subnet objects wrong | Fix the subnets in Sites and Services |
| `Install-ADDSDomainController -ReadOnlyReplica` fails prerequisites | Forest not prepared for RODC (very old forests) | `adprep /rodcprep` (done automatically on modern forests) |

## Exam notes
- RODC: read-only database, inbound-only replication, its own krbtgt_n, read-only DNS, filtered attribute set.
- PRP: **Denied wins.** Allowed/Denied RODC Password Replication Group plus per-RODC lists. *Revealed* = cached now; *Authenticated to* = candidates.
- Prepopulate with `repadmin /rodcpwdrepl` or **Advanced > Prepopulate Passwords**.
- Administrator role separation: *Managed By* or `dsmgmt local roles`. Local admin only, never domain rights.
- Staged deployment: `Add-ADDSReadOnlyDomainControllerAccount`, then `-UseExistingAccount`.
- Stolen RODC: delete its account and **reset the cached passwords**.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-rodc
```
