# 5.5 Harden domain controllers and restrict access to them

**Objectives (AZ-802):** Secure AD DS > *Harden domain controllers*; *Restrict access to domain controllers*

**VMs:** ADLAB-DC01, ADLAB-DC02, ADLAB-SRV01  **Time:** about 50 minutes

---

## Concepts

A DC holds every password hash of the domain. If one is compromised, the whole forest is. Hardening means making the DC hard to reach, hard to change and easy to watch.

1. **Reduce what runs:**
   - no other roles or apps on DCs (no IIS, no file shares besides SYSVOL/NETLOGON);
   - **Server Core** where possible;
   - disable unneeded services, especially the **Print Spooler** (PrintNightmare, and the "printer bug" coercion of DC authentication).
2. **Secure protocols:**
   - **LDAP signing** required, and **LDAP channel binding** for LDAPS;
   - **SMB signing** required (default on DCs);
   - NTLM audited, then restricted;
   - SMBv1 off.
3. **Restrict who can sign in** to DCs, with the *Default Domain Controllers Policy* user rights:
   - *Allow log on locally* and *Allow log on through RDS* only for Domain Admins/Administrators;
   - Deny rights for others.
4. **Tiering / Enterprise Access Model:**
   - Tier 0 admin accounts sign in **only** to Tier 0 (DCs, PKI, AD FS);
   - lower-tier accounts never sign in to Tier 0, and Tier 0 accounts never sign in to Tier 1/2 (where their credentials could be stolen).
   - Enforced with **deny log on** GPOs, **Authentication Policies and Silos**, Protected Users and dedicated **PAWs** (privileged access workstations).
5. **Authentication policies and silos** (domain functional level 2012 R2+) restrict where an account can get Kerberos tickets from, and set its TGT lifetime. Enforced by the DC, not the client. They need **Kerberos armoring** (FAST) support on DCs and clients.
6. **Physical and virtual security:**
   - protect the Hyper-V host as Tier 0;
   - **shielded VMs** / vTPM, BitLocker on the DC disks;
   - RODCs where physical security is weak (chapter 02).
7. **Monitor:** advanced audit policy (Kerberos, logon, directory service changes) and Microsoft Defender for Identity.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-harden
```

---

## Task 1: Baseline the DC

```powershell
Get-Service Spooler -ComputerName ADLAB-DC01
Get-WindowsFeature -ComputerName ADLAB-DC01 | Where-Object Installed | Select-Object Name
Get-SmbServerConfiguration -CimSession ADLAB-DC01 | Select-Object EnableSMB1Protocol, RequireSecuritySignature
```
Compare with the **Microsoft Security Baseline** for Windows Server 2022 (Security Compliance Toolkit: GPO backups plus Policy Analyzer).

---

## Task 2: Hardening GPO on the Domain Controllers OU

### GUI
GPMC: create `DC-Hardening` linked to **Domain Controllers** (above *Default Domain Controllers Policy* in link order). Under **Computer Configuration > Policies**:
- **Windows Settings > Security Settings > System Services > Print Spooler** = *Disabled*.
- **Security Options:**
  - *Domain controller: LDAP server signing requirements* = **Require signing**
  - *Domain controller: LDAP server channel binding token requirements* = **Always**
  - *Microsoft network server: Digitally sign communications (always)* = Enabled
  - *Network security: Restrict NTLM: Audit Incoming NTLM Traffic* = Enable auditing for all accounts
  - *Network security: LAN Manager authentication level* = **Send NTLMv2 response only. Refuse LM & NTLM**
- **Advanced Audit Policy Configuration:** *Account Logon > Kerberos Authentication Service / Service Ticket Operations*, *DS Access > Directory Service Changes*, success and failure.

### PowerShell (part of it)
```powershell
New-GPO DC-Hardening | New-GPLink -Target 'OU=Domain Controllers,DC=adlab,DC=local' -Order 1
Set-GPRegistryValue -Name DC-Hardening -Key 'HKLM\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' -ValueName LDAPServerIntegrity -Type DWord -Value 2
Set-GPRegistryValue -Name DC-Hardening -Key 'HKLM\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' -ValueName LdapEnforceChannelBinding -Type DWord -Value 2
Invoke-Command ADLAB-DC01, ADLAB-DC02 { gpupdate /force; Stop-Service Spooler; Set-Service Spooler -StartupType Disabled }
```
**Before enforcing LDAP signing in production**, look for event **2889** in the Directory Service log, which lists clients still using unsigned binds. Event 2887 gives the daily count.

---

## Task 3: Restrict logon to DCs

In **Default Domain Controllers Policy > User Rights Assignment**, review:
- *Allow log on locally*: Administrators, Backup Operators, Account/Server/Print Operators by default. Remove the Operators groups (they should be empty anyway).
- *Allow log on through Remote Desktop Services*: Administrators only.
- *Deny access to this computer from the network* and *Deny log on locally*: add tier 1/2 admin groups (for example `LabAdmins`).

**Test:** sign in to ADLAB-DC01 as `tadmin` (in LabAdmins, not a Domain Admin). It's denied.

---

## Task 4: Authentication policy and silo (Tier 0 admins only on DCs)
```powershell
# 1. Kerberos armoring (FAST) - DCs and clients
#    GPO on DCs:  System > KDC > KDC support for claims, compound authentication and Kerberos armoring = Supported
#    GPO on all:  System > Kerberos > Kerberos client support for claims, compound authentication and Kerberos armoring = Enabled
# 2. Policy + silo
New-ADAuthenticationPolicy Tier0-Policy -UserTGTLifetimeMins 240 -Enforce `
    -UserAllowedToAuthenticateFrom 'O:SYG:SYD:(XA;OICI;CR;;;WD;(@USER.ad://ext/AuthenticationSilo == "Tier0-Silo"))'
New-ADAuthenticationPolicySilo Tier0-Silo -UserAuthenticationPolicy Tier0-Policy -ComputerAuthenticationPolicy Tier0-Policy -ServiceAuthenticationPolicy Tier0-Policy -Enforce
Grant-ADAuthenticationPolicySiloAccess Tier0-Silo -Account (Get-ADUser tadmin)
Grant-ADAuthenticationPolicySiloAccess Tier0-Silo -Account (Get-ADComputer ADLAB-DC01)
Set-ADUser tadmin -AuthenticationPolicySilo Tier0-Silo
Set-ADComputer ADLAB-DC01 -AuthenticationPolicySilo Tier0-Silo
```
GUI: **ADAC > Authentication > Authentication Policies / Authentication Policy Silos**. The *Allowed to authenticate from* condition is built with a GUI condition editor ("User > Authentication Silo > Equals > Tier0-Silo").

**Effect:** `tadmin` can get a TGT only when signing in on a computer in the silo (ADLAB-DC01). Signing in on ADLAB-SRV01 fails. Events are in **Applications and Services > Microsoft > Windows > Authentication > AuthenticationPolicyFailures-DomainController**.

> Start with policies in **audit mode** (leave out `-Enforce`) and check the events before enforcing. A wrong silo can lock out admins; keep a break-glass account outside it.

---

## Verify
```powershell
Invoke-Command ADLAB-DC01 { Get-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters | Select-Object LDAPServerIntegrity, LdapEnforceChannelBinding }
Get-ADAuthenticationPolicySilo -Filter * ; Get-ADUser tadmin -Properties AuthenticationPolicySilo
gpresult /r /scope computer     # on a DC
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Apps fail LDAP after requiring signing | Simple or unsigned LDAP binds | Event 2889 lists the clients; move them to signed LDAP or LDAPS |
| Admin locked out by a silo | Silo or policy too strict, or armoring missing on the client | Audit mode first; break-glass account; check the AuthenticationPolicyFailures log |
| Printing needed on a DC | It shouldn't be | Keep the Spooler off on DCs; print from member servers |

## Exam notes
- DCs: no extra roles, Server Core, Spooler disabled, SMBv1 off, LDAP signing + channel binding, NTLM restricted.
- Restrict logon with User Rights Assignment in the *Default Domain Controllers Policy*; tiering (Tier 0 only on Tier 0).
- **Authentication policies and silos:** domain functional level 2012 R2+, Kerberos armoring, restrict TGT source and lifetime; audit before enforcing.
- Events **2889/2887** (unsigned LDAP binds) before enforcing LDAP signing.
- Physical: RODC, BitLocker, shielded VMs, and treat the virtualization host as Tier 0.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-harden
```
