# 5.4 Protected Users, user account security options and built-in admin groups

**Objectives (AZ-802):** Secure AD DS > *Manage protected users*; *Configure security options for user accounts*; *Configure security options for built-in administrative groups*

**VMs:** ADLAB-DC01, ADLAB-SRV01  **Time:** about 50 minutes

---

## Concepts

### Protected Users group
A global group (Server 2012 R2 domain functional level or later) whose members automatically get strong protection. No configuration is needed besides membership.

| On the client (Windows 8.1 / Server 2012 R2+) | On the DC |
| --- | --- |
| CredSSP and WDigest don't cache plain-text credentials | **No NTLM** authentication for the user |
| No cached logon (verifier), so offline logon fails | **No DES or RC4** Kerberos pre-auth; AES only |
| No long-term Kerberos keys cached | **TGT lifetime 4 hours**, not renewable |
| | Account **can't be delegated** (constrained or unconstrained) |

**Never add service or computer accounts:** services that need NTLM or delegation break. Test with one admin first and keep a break-glass account outside the group.

### User account security options (Account tab)
- **Account is sensitive and cannot be delegated:** stops Kerberos delegation of this identity. Use it for all admin accounts.
- **Smart card is required for interactive logon:** sets a random password hash, so the password can't be used to sign in.
- **This account supports Kerberos AES 128/256 bit encryption,** and **Do not require Kerberos preauthentication.** The latter should **never** be set: it enables AS-REP roasting.
- **Password never expires** and **Store password using reversible encryption** are weak settings to avoid.
- **Logon Hours**, **Log On To** (workstation restriction) and **Account expires**.

### Built-in administrative groups

| Group | Scope | Notes |
| --- | --- | --- |
| **Enterprise Admins** | Universal, forest root | Full forest control. Keep it **empty** except during forest-wide changes |
| **Schema Admins** | Universal, forest root | Schema changes only. Keep it **empty** |
| **Domain Admins** | Global | Full domain control; also local admin on every member |
| **Administrators** (built-in) | Domain local | Full control of DCs and the domain |
| **Account / Server / Print / Backup Operators** | Domain local | Legacy, with powerful indirect rights (Backup Operators can read ntds.dit). Keep them **empty** |
| **Group Policy Creator Owners**, **DnsAdmins** | | DnsAdmins can load DLLs into the DNS service on DCs, which equals DC compromise |

**AdminSDHolder and SDProp:** members of protected groups (the ones above) get `adminCount = 1`, and every 60 minutes **SDProp** (on the PDC) overwrites their ACL with the template in `CN=AdminSDHolder,CN=System`. This stops delegated OU admins from taking over admin accounts. When someone leaves a protected group, `adminCount` stays 1 and inheritance stays off until fixed manually.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-priv
```

---

## Task 1: Protected Users

```powershell
Add-ADGroupMember 'Protected Users' -Members tadmin
Get-ADGroupMember 'Protected Users'
```
GUI: **ADUC > Users > Protected Users > Members > Add**.

**Tests (on ADLAB-SRV01):**
1. Sign in as `ADLAB\tadmin` and run `klist`. The TGT shows **AES256** and a lifetime of 4 hours.
2. NTLM blocked: `net use \\192.168.100.110\c$ /user:ADLAB\tadmin` (using an IP forces NTLM) fails, while `net use \\ADLAB-DC01\c$` (Kerberos) works.
3. DC side: event log **Applications and Services > Microsoft > Windows > Authentication > ProtectedUser-Client** (enable the *ProtectedUserFailures-DomainController* log on the DC to see blocked NTLM attempts).

---

## Task 2: Account options
```powershell
Set-ADAccountControl tadmin -AccountNotDelegated $true
Set-ADUser tadmin -KerberosEncryptionType AES128, AES256
Set-ADUser tuser -LogonWorkstations 'ADLAB-SRV01' -AccountExpirationDate (Get-Date).AddDays(30)
Set-ADUser tuser -SmartcardLogonRequired $true; Set-ADUser tuser -SmartcardLogonRequired $false
# find risky settings
Get-ADUser -Filter 'DoesNotRequirePreAuth -eq $true'
Get-ADUser -Filter 'PasswordNeverExpires -eq $true' | Select-Object Name
Get-ADUser -Filter 'AllowReversiblePasswordEncryption -eq $true'
```
GUI: **ADUC > user > Properties > Account**: *Account options* list, **Logon Hours** and **Log On To**.

---

## Task 3: Audit and clean the built-in groups
```powershell
'Enterprise Admins','Schema Admins','Domain Admins','Administrators','Account Operators','Server Operators','Backup Operators','Print Operators','DnsAdmins' |
    ForEach-Object { [pscustomobject]@{ Group = $_; Members = (Get-ADGroupMember $_ -Recursive | ForEach-Object Name) -join ', ' } }
Remove-ADGroupMember 'Schema Admins' -Members Administrator -Confirm:$false    # add back only for schema changes
```

---

## Task 4: AdminSDHolder in action
1. Add `tuser` to **Account Operators**. Note: `Get-ADUser tuser -Properties adminCount` is empty for now.
2. Force SDProp instead of waiting 60 minutes. On the PDC (ADLAB-DC01), in **ldp.exe**: Connect, Bind, then **Browse > Modify**, DN empty, attribute `RunProtectAdminGroupsTask`, value `1`, *Add*, *Run*.
3. `adminCount` is now 1. **ADUC (Advanced Features) > tuser > Security > Advanced**: inheritance is disabled.
4. Remove `tuser` from Account Operators. `adminCount` **stays** 1. Fix it by clearing `adminCount` and re-enabling inheritance:
   ```powershell
   Set-ADUser tuser -Clear adminCount
   $u = Get-ADUser tuser; $acl = Get-Acl "AD:$($u.DistinguishedName)"; $acl.SetAccessRuleProtection($false, $true); Set-Acl "AD:$($u.DistinguishedName)" $acl
   ```

---

## Task 5: Restrict where admins can sign in (preview of tiering)
GPO linked to **LabComputers**: **Computer Configuration > Policies > Windows Settings > Security Settings > Local Policies > User Rights Assignment**:
- *Deny log on locally* = `Domain Admins`
- *Deny log on through Remote Desktop Services* = `Domain Admins`

Domain Admins can now sign in only to DCs. Server admins use their own group (for example `LabAdmins` via LAPS or GPP local groups). More in chapter 15.

---

## Verify
```powershell
Get-ADGroupMember 'Protected Users'
Get-ADUser tadmin -Properties AccountNotDelegated, msDS-SupportedEncryptionTypes, adminCount
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Admin can't sign in to an older system, or an app breaks after Protected Users | NTLM, DES/RC4 or delegation needed | Remove from Protected Users; fix the app to use Kerberos AES |
| Laptop admin can't sign in offline | Protected Users disables cached logons | Expected; keep a separate local or break-glass account |
| Delegated permissions on a user keep disappearing | AdminSDHolder/SDProp (user is or was in a protected group) | Remove from the group, clear `adminCount`, re-enable inheritance |

## Exam notes
- Protected Users: no NTLM, no DES/RC4, no delegation, 4-hour TGT, no cached credentials. Members are users, **not** computers or services.
- *Account is sensitive and cannot be delegated* for admin accounts; never *Do not require Kerberos preauthentication*.
- Keep Enterprise Admins and Schema Admins empty; keep the Operators groups empty; DnsAdmins is sensitive.
- AdminSDHolder + SDProp (60 min, on the PDC); `adminCount = 1` stays after removal.
- Deny log on rights restrict where privileged accounts can sign in.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-priv
```
