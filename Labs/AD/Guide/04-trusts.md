# 2.1 Configure domain and forest trust relationships

**Objective (AZ-802):** Configure and manage multi-site, multi-domain, and multi-forest environments > *Configure domain and forest trust relationships*

**VMs:** ADLAB-DC01, EMEA-DC01 (emea.adlab.local), PARTNER-DC01 (adpartner.local), ADLAB-SRV01  **Time:** about 60 minutes

---

## Concepts

A **trust** lets accounts of one domain (the **trusted** domain) be authenticated by and granted access in another (the **trusting** domain). Access always flows **opposite** to the trust direction: if A trusts B, users of B can access resources in A.

| Trust type | Between | Transitive | Created |
| --- | --- | --- | --- |
| **Parent-child** | A domain and its child | Yes, two-way | Automatically when the child domain is created |
| **Tree-root** | Forest root and a new tree root in the same forest | Yes, two-way | Automatically |
| **Shortcut** | Two domains in the same forest | Transitive | Manually, to shorten the referral path for authentication |
| **Forest** | Forest root domains of two forests | Transitive *between those two forests only* | Manually; needs Kerberos, DNS and the Windows 2003+ forest level |
| **External** | A domain in another forest (or an NT4 domain) | **Not** transitive | Manually; NTLM; SID filtering on by default |
| **Realm** | AD domain and a non-Windows Kerberos v5 realm | Either | Manually |

Key behaviours:

- **Name resolution first.** A trust needs each side to find the other's DCs: conditional forwarders, stub zones or secondary zones. In this lab, conditional forwarders between adlab.local and adpartner.local are already in place.
- **Authentication scope:**
  - *Forest-wide* (default): every user of the trusted forest can authenticate to any server.
  - *Selective authentication*: users must be given the **Allowed to authenticate** right on each computer object they may use.
- **SID filtering** (quarantine) drops SIDs in a user's token that don't belong to the trusted domain, which blocks SID-history escalation. It's on by default for external and forest trusts. Turn it off only during migrations.
- **Name suffix routing:** a forest trust routes UPN suffixes (`*.adpartner.local`). Conflicting or extra suffixes are enabled or disabled on the trust's **Name Suffix Routing** tab.
- **Trust secret:** each trust has a password stored in a trusted domain object, changed automatically. `netdom trust /verify` or `/reset` checks or repairs it.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-trusts
```

---

## Task 1: Look at the existing parent-child trust

### GUI
**Active Directory Domains and Trusts** on ADLAB-DC01: right-click **adlab.local > Properties > Trusts**. emea.adlab.local appears as *Child, Transitive: Yes*, both directions. Select it and click **Properties > Validate**.

### PowerShell
```powershell
Get-ADTrust -Filter * | Format-Table Name, Direction, TrustType, ForestTransitive, SelectiveAuthentication, SIDFilteringQuarantined
nltest /domain_trusts /all_trusts /v
nltest /sc_verify:emea.adlab.local        # secure channel of the trust (run on ADLAB-DC01)
```

---

## Task 2: Create a two-way forest trust adlab.local ↔ adpartner.local

### Check DNS first
```powershell
Resolve-DnsName _ldap._tcp.dc._msdcs.adpartner.local -Type SRV     # from ADLAB-DC01
Get-DnsServerZone | Where-Object ZoneType -eq 'Forwarder'          # the conditional forwarder
```

### GUI (on ADLAB-DC01, signed in as ADLAB\Administrator)
1. **Domains and Trusts > adlab.local > Properties > Trusts > New Trust**, trust name `adpartner.local`.
2. **Trust Type:** *Forest trust*. **Direction:** *Two-way*. **Sides of trust:** *Both this domain and the specified domain*, then enter `ADPARTNER\Administrator` / `M!crosoft`.
3. **Outgoing Trust Authentication Level:** *Forest-wide authentication* (for both sides).
4. **Confirm Outgoing/Incoming Trust:** *Yes, confirm*.
5. Finish. Validate on both sides.

### PowerShell
There is no `New-ADTrust` cmdlet. Use .NET or `netdom`:
```powershell
$ctx    = New-Object System.DirectoryServices.ActiveDirectory.DirectoryContext('Forest', 'adpartner.local', 'ADPARTNER\Administrator', 'M!crosoft')
$remote = [System.DirectoryServices.ActiveDirectory.Forest]::GetForest($ctx)
[System.DirectoryServices.ActiveDirectory.Forest]::GetCurrentForest().CreateTrustRelationship($remote, 'Bidirectional')
netdom trust adlab.local /domain:adpartner.local /verify
```

**Expected:** `Get-ADTrust -Filter *` on ADLAB-DC01 shows adpartner.local with `TrustType = Forest` (ForestTransitive True) and `Direction = BiDirectional`.

---

## Task 3: Use the trust (AGDLP across forests)

1. On ADLAB-SRV01 create a folder share `C:\PartnerData` (share name `PartnerData`).
2. In adlab.local create a **domain local** group `DL-PartnerData-Read`. Add `ADPARTNER\Partner-Consultants` to it: in the member picker, change **Locations** to adpartner.local.
3. Give `DL-PartnerData-Read` **Read** on the share and NTFS.
4. From PARTNER-DC01, as `ADPARTNER\puser1`, open `\\ADLAB-SRV01.adlab.local\PartnerData`.

```powershell
New-ADGroup DL-PartnerData-Read -GroupScope DomainLocal -Path 'OU=LabUsers,DC=adlab,DC=local'
Add-ADGroupMember DL-PartnerData-Read -Members (Get-ADGroup Partner-Consultants -Server adpartner.local)
```
**Why domain local:** only domain local groups can contain members from other forests. Those members appear as **foreign security principals** (`CN=ForeignSecurityPrincipals`).

---

## Task 4: Selective authentication

### GUI
Open **Domains and Trusts > adlab.local > Trusts > adpartner.local (incoming) > Properties > Authentication**, and choose *Selective authentication*.

### PowerShell
```powershell
netdom trust adlab.local /domain:adpartner.local /SelectiveAUTH:yes
```
**Test:** `puser1` can no longer reach `\\ADLAB-SRV01\PartnerData`. Allow it again: **AD Users and Computers > (Advanced Features) > ADLAB-SRV01 > Security > Add `ADPARTNER\Partner-Consultants` > Allowed to authenticate**. Access works again.

---

## Task 5: External trust, SID filtering, name suffix routing (read and compare)
- **External trust:** the same wizard with *External trust*. It is non-transitive, uses NTLM, and SID filtering is on.
- **SID filtering:** `netdom trust adlab.local /domain:adpartner.local /quarantine` shows it; `/quarantine:yes|no` changes it.
- **Name suffix routing:** add a UPN suffix in adpartner.local (`Get-ADForest -Server adpartner.local | Set-ADForest -UPNSuffixes @{Add='partner.test'}`), then on adlab.local's trust **Properties > Name Suffix Routing > Refresh**.

---

## Verify
```powershell
Get-ADTrust -Filter *
netdom trust adlab.local /domain:adpartner.local /verify
nltest /trusted_domains
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Wizard: *"The specified domain either does not exist or could not be contacted"* | DNS: no forwarder or stub zone for the other forest | Conditional forwarder or stub zone on **both** sides; test `Resolve-DnsName _ldap._tcp.dc._msdcs.<other>` |
| Trust validates, but access is denied | Selective authentication without *Allowed to authenticate*, or missing share/NTFS rights | Grant the right on the computer object; check the group nesting |
| *"The trust relationship between the primary domain and the trusted domain failed"* | Trust password out of sync | `netdom trust ... /reset` (or Validate > reset in the GUI) |
| Time errors on trust logon | Clock skew of more than 5 minutes between forests | Fix the time hierarchy on both forest-root PDCs |
| Cross-forest UPN logon fails | Suffix not routed | Name Suffix Routing tab: enable or refresh the suffix |

## Exam notes
- Direction vs access: **trusting** domain = resources, **trusted** domain = accounts. Access flows against the arrow.
- Forest trust: transitive between the two forests only, needs DNS, Kerberos, and is created between **forest root** domains.
- External trust: non-transitive, one domain each side, SID filtering on.
- Shortcut trust: speeds up authentication between deep domains in **one** forest.
- Selective authentication requires the **Allowed to authenticate** right on computer objects.
- Cross-forest members go into **domain local** groups and appear as Foreign Security Principals.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-trusts
```
