# 5.7 Manage authentication protocols and methods for AD DS

**Objective (AZ-802):** Secure AD DS > *Manage authentication protocols and methods for AD DS*

**VMs:** ADLAB-DC01, ADLAB-SRV01  **Time:** about 50 minutes

---

## Concepts

### Kerberos (the default in AD)
1. **AS exchange:** the client proves it knows the password (pre-authentication with a timestamp encrypted with the user key) and gets a **TGT**, encrypted with the **krbtgt** key.
2. **TGS exchange:** with the TGT, the client asks the KDC for a **service ticket** for an **SPN** (for example `cifs/ADLAB-SRV01.adlab.local`). The ticket is encrypted with the **service account's** key.
3. **AP exchange:** the client presents the ticket to the service, which decrypts it with its own key. The DC isn't contacted again.

Requirements:
- **time within 5 minutes** (Kerberos policy);
- **name-based access** (an SPN must exist; access by IP falls back to NTLM);
- reachable DCs and DNS.

**Encryption types:** AES256/AES128 (good), RC4-HMAC (legacy, being retired; the target of Kerberoasting), DES (removed). They're controlled by `msDS-SupportedEncryptionTypes` and the GPO *Network security: Configure encryption types allowed for Kerberos*.

### NTLM (fallback)
Used for IP addresses, workgroup machines, local accounts and apps without Kerberos support. It's challenge/response, sends no tickets, and is weaker: relay and pass-the-hash. **NTLMv1 and LM** must be refused (*LAN Manager authentication level*). Strategy: **audit NTLM, then restrict it** with the *Network security: Restrict NTLM* policies.

### Kerberos delegation (a service acting for the user)

| Type | Where configured | Risk |
| --- | --- | --- |
| **Unconstrained** | *Trust this computer for delegation to any service* | High: the user's TGT is cached on that server. Only DCs should have it |
| **Constrained (KCD)** | *Trust this computer for delegation to specified services only*, plus a list of SPNs (`msDS-AllowedToDelegateTo`) | Limited to the listed services |
| **Resource-based constrained (RBCD)** | Set on the **target** resource (`PrincipalsAllowedToDelegateToAccount`) | Managed by the resource owner; works across domains |

### Kerberos armoring (FAST) and claims
FAST protects the AS exchange inside a tunnel based on the computer's TGT. It's required for authentication policies and silos (chapter 15) and enables compound claims for Dynamic Access Control.

### Other methods
- **Smart cards / certificate logon (PKINIT)**
- **Windows Hello for Business** (key trust or cloud Kerberos trust)
- **Microsoft Entra** hybrid methods (out of scope for this lab)

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-auth
```

---

## Task 1: See which protocol is used
On ADLAB-SRV01 as `ADLAB\tuser`:
```powershell
klist purge
dir \\ADLAB-DC01\NETLOGON          # by name -> Kerberos
klist                           # ticket for cifs/ADLAB-DC01.adlab.local, encryption type AES-256
dir \\192.168.100.110\NETLOGON  # by IP -> NTLM (no new ticket)
```
On ADLAB-DC01, Security log: **4624** logon events show *Authentication Package: Kerberos* or *NTLM* (*Package Name (NTLM only): NTLM V2*). **4768** = TGT requested, **4769** = service ticket requested (with the *Ticket Encryption Type*: 0x12 = AES256, 0x17 = RC4).

---

## Task 2: Audit, then restrict NTLM

### GUI (GPO linked to the domain or the DCs)
**Security Settings > Local Policies > Security Options:**
- *Network security: LAN Manager authentication level* = **Send NTLMv2 response only. Refuse LM & NTLM**
- *Network security: Restrict NTLM: Audit NTLM authentication in this domain* = **Enable all** (on DCs)
- *Network security: Restrict NTLM: Audit Incoming NTLM Traffic* = **Enable auditing for all accounts**

Then read **Applications and Services > Microsoft > Windows > NTLM > Operational** (events 8001-8004) to find who still uses NTLM.

Restriction phase (after the audit): *Restrict NTLM: NTLM authentication in this domain* = **Deny for domain accounts to domain servers**, with exceptions in *Add server exceptions in this domain*.

---

## Task 3: Kerberos encryption types (move away from RC4)
```powershell
Get-ADUser tuser -Properties msDS-SupportedEncryptionTypes
Set-ADUser tuser -KerberosEncryptionType AES128, AES256
Set-ADComputer ADLAB-SRV01 -KerberosEncryptionType AES128, AES256
```
GPO: *Network security: Configure encryption types allowed for Kerberos* = AES128 + AES256 (+ Future types). Check event 4769 for the ticket encryption type after `klist purge`.

**Kerberoasting test** (to understand the risk): `setspn -S HTTP/test.adlab.local ADLAB\tuser2`, then `Add-Type -AssemblyName System.IdentityModel; New-Object System.IdentityModel.Tokens.KerberosRequestorSecurityToken -ArgumentList 'HTTP/test.adlab.local'` and `klist`. Any user can request a ticket encrypted with tuser2's key, which is why service accounts need long passwords or gMSA (chapter 08), and AES.

---

## Task 4: Kerberos delegation settings

### GUI
**ADUC > Computers > ADLAB-SRV01 > Properties > Delegation:**
- *Trust this computer for delegation to specified services only > Use Kerberos only > Add* `cifs/ADLAB-DC02.adlab.local`

### PowerShell
```powershell
Set-ADComputer ADLAB-SRV01 -Add @{'msDS-AllowedToDelegateTo' = 'cifs/ADLAB-DC02.adlab.local', 'cifs/ADLAB-DC02'}   # constrained
Set-ADComputer ADLAB-DC02 -PrincipalsAllowedToDelegateToAccount (Get-ADComputer ADLAB-SRV01)                     # resource-based
# find risky unconstrained delegation (DCs are expected)
Get-ADComputer -Filter 'TrustedForDelegation -eq $true' | Select-Object Name
Get-ADUser -Filter 'TrustedForDelegation -eq $true'
```
**Why RBCD:** the owner of the resource (ADLAB-DC02) decides who may delegate to it. No Domain Admin is needed on the front-end account, and it works across domains.

---

## Task 5: Kerberos armoring (FAST)
- GPO on DCs: **Administrative Templates > System > KDC > KDC support for claims, compound authentication and Kerberos armoring** = Supported.
- GPO on clients: **System > Kerberos > Kerberos client support for claims, compound authentication and Kerberos armoring** = Enabled.

After `gpupdate` and a restart of the client, run `klist tgt` on ADLAB-SRV01. The TGT details show that it was obtained with armoring (FAST). On the DC, event 4768 records the armored request.

---

## Verify
```powershell
klist; klist tgt
Get-WinEvent -ComputerName ADLAB-DC01 -FilterHashtable @{LogName='Security'; Id=4769} -MaxEvents 5 | Format-List TimeCreated, Message
```

## Troubleshoot (more in chapter 22)

| Symptom | Cause | Fix |
| --- | --- | --- |
| Access by name falls back to NTLM | Missing SPN, or name not in DNS | `setspn -Q cifs/<name>`; check DNS |
| Apps break after restricting NTLM or RC4 | They rely on the old protocol | Use the audit events (NTLM Operational, 4769 etype) to fix them first |
| KRB_AP_ERR_MODIFIED | Duplicate SPN, or ticket encrypted for the wrong account | `setspn -X` |
| Delegation to a back-end fails | Wrong SPN in the KCD list, or "Kerberos only" vs protocol transition | Add the exact SPN; use *Use any authentication protocol* if needed |

## Exam notes
- Kerberos flow: AS (TGT) → TGS (service ticket for an SPN) → AP. Time within 5 minutes. IP access = NTLM.
- Events: **4768** TGT, **4769** service ticket (etype 0x12 AES256, 0x17 RC4), **4771** pre-auth failure, **4776** NTLM validation.
- LAN Manager authentication level: *NTLMv2 only, refuse LM & NTLM*; audit NTLM, then restrict.
- Delegation: unconstrained (avoid), constrained (`msDS-AllowedToDelegateTo`), resource-based (`PrincipalsAllowedToDelegateToAccount`).
- FAST/armoring for silos and claims; AES only; gMSA against Kerberoasting.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-auth
```
