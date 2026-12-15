# 6.5 Troubleshoot Kerberos and authentication issues

**Objective (AZ-802):** Troubleshoot Active Directory > *Troubleshoot Kerberos and authentication issues*

**VMs:** ADLAB-DC01, ADLAB-SRV01  **Time:** about 50 minutes

---

## Concepts

Kerberos fails for a small set of reasons (the flow itself is in chapter 17):

| Cause | Error / event | Typical message |
| --- | --- | --- |
| **Clock skew** > 5 minutes | `KRB_AP_ERR_SKEW` (0x25), event 4771 failure code **0x25** | *"There is a time and/or date difference between the client and server"* |
| **Wrong password / pre-auth failed** | `KDC_ERR_PREAUTH_FAILED` (0x18), event **4771** code **0x18** | Bad password, often a cached old password |
| **Account locked or disabled** | 0x12 (`KDC_ERR_CLIENT_REVOKED`), event 4740 lockout | |
| **Missing SPN** | `KDC_ERR_S_PRINCIPAL_UNKNOWN` (0x7), event 4769 failure | Falls back to NTLM, or fails if NTLM is restricted |
| **Duplicate SPN** | `KRB_AP_ERR_MODIFIED` (0x29) on the server | Ticket encrypted for the wrong account |
| **Encryption type mismatch** | `KDC_ERR_ETYPE_NOTSUPP` (0xE) | RC4 disabled while an account only has RC4 keys, or the reverse |
| **Token too large** | Event **KDC 31**, HTTP 400 *Header too long* | Too many group memberships |
| **Name resolution** | Client asks for the wrong SPN (CNAME/alias) | Wrong host name, alias without an SPN |

**Logs and tools:**
- `klist` (tickets of the current logon session), `klist purge`, `klist get <spn>`, `klist -li 0x3e7` (the computer's tickets);
- DC **Security** log: 4768 TGT, 4769 service ticket, 4771 pre-auth failure, 4776 NTLM;
- System log **KDC** and **Kerberos** events;
- **Kerberos logging:** `HKLM\SYSTEM\CurrentControlSet\Control\Lsa\Kerberos\Parameters\LogLevel = 1` writes Kerberos errors to the System log on the client.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-kerberos
# audit Kerberos on the DCs (often already on via Default Domain Controllers Policy)
Invoke-Command ADLAB-DC01 { auditpol /set /subcategory:"Kerberos Authentication Service" /success:enable /failure:enable
                         auditpol /set /subcategory:"Kerberos Service Ticket Operations" /success:enable /failure:enable }
```

---

## Scenario 1: Clock skew

**Break:**
1. On the Hyper-V host: `Disable-VMIntegrationService -VMName ADLAB-SRV01 -Name 'Time Synchronization'`.
2. On ADLAB-SRV01:
   ```powershell
   Stop-Service w32time; Set-Date (Get-Date).AddMinutes(10)
   klist purge
   dir \\ADLAB-DC01\NETLOGON
   ```

**Observe:**
- access fails or falls back;
- System log on ADLAB-SRV01: Kerberos/Security-Kerberos **KRB_AP_ERR_SKEW** (enable LogLevel for more);
- `w32tm /stripchart /computer:ADLAB-DC01 /samples:3` shows a +600 s offset.

**Fix:**
```powershell
Start-Service w32time; w32tm /resync /force; w32tm /query /status
```
Then re-enable the integration service. **Why the domain hierarchy matters:** members sync from a DC, DCs from the PDC, and the forest-root PDC from a reliable source (chapter 03).

---

## Scenario 2: Duplicate SPN

**Break:**
```powershell
setspn -S HTTP/web.adlab.local ADLAB\tuser
setspn -A HTTP/web.adlab.local ADLAB\tuser2        # -A doesn't check duplicates (-S does)
setspn -X                                           # lists the duplicate
```
**Observe:** an app on the `web` name gets `KRB_AP_ERR_MODIFIED`, because the KDC picks one of the two accounts.

**Fix:** `setspn -D HTTP/web.adlab.local ADLAB\tuser2`, then `setspn -Q HTTP/web.adlab.local` returns exactly one account.

---

## Scenario 3: Missing SPN / NTLM fallback
Run on **ADLAB-DC01** (accessing ADLAB-SRV01):
```powershell
klist purge
dir \\ADLAB-SRV01\c$                    # works with Kerberos: cifs/ADLAB-SRV01 SPN exists (HOST alias)
Add-DnsServerResourceRecordCName -ZoneName adlab.local -Name files -HostNameAlias ADLAB-SRV01.adlab.local -ComputerName ADLAB-DC01
dir \\files.adlab.local\c$           # NTLM: no SPN for 'files'
klist                                # no ticket for cifs/files
```
**Fix:** `setspn -S cifs/files.adlab.local ADLAB\ADLAB-SRV01$` (or `netdom computername ADLAB-SRV01 /add:files.adlab.local`). Then `klist purge`, access again, and a `cifs/files.adlab.local` ticket appears.

---

## Scenario 4: Bad password / pre-auth failures (event 4771)
1. On ADLAB-SRV01, `runas /user:ADLAB\tuser cmd` with a wrong password, three times.
2. On ADLAB-DC01:
   ```powershell
   Get-WinEvent -FilterHashtable @{LogName='Security'; Id=4771} -MaxEvents 5 | Format-List TimeCreated, Message
   ```
   Failure code **0x18** = bad password; *Client Address* = where it came from.
3. A **lockout** (event **4740** on the PDC) gives the *Caller Computer Name*: the device with the stale password.

---

## Scenario 5: Encryption type mismatch (RC4)
1. `Set-ADUser tuser2 -KerberosEncryptionType AES256`. A service that requests only RC4 for that account then fails with `KDC_ERR_ETYPE_NOTSUPP`.
2. Look at event **4769**: *Ticket Encryption Type* 0x12 (AES256) vs 0x17 (RC4).

**Why:** accounts whose password was last set before AES keys existed (very old ones) only have RC4 keys. Resetting the password generates AES keys.

---

## Scenario 6: Computer tickets and group changes
After adding a **computer** to a group (for example for a gMSA or GPO filtering), the change isn't visible until the computer gets a new TGT:
```powershell
klist -li 0x3e7          # computer (SYSTEM) tickets
klist -li 0x3e7 purge    # forces a new TGT with the new groups; or reboot
```

---

## Verify
```powershell
klist; w32tm /query /status; setspn -X
```

## Exam notes
- 5-minute skew limit; `w32tm /resync`, `/query /status`, `/stripchart`.
- Event IDs: **4768** TGT, **4769** service ticket, **4771** pre-auth failure (0x18 bad password, 0x25 skew), **4776** NTLM, **4740** lockout on the PDC, **KDC 31** token size.
- `setspn -S` (checks duplicates), `-A` (no check), `-X` (find duplicates), `-Q`, `-L`, `-D`.
- `KRB_AP_ERR_MODIFIED` = duplicate SPN or wrong account. A missing SPN means NTLM fallback.
- `klist purge`, `klist -li 0x3e7`; Kerberos `LogLevel = 1` for client logging.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-kerberos
Enable-VMIntegrationService -VMName ADLAB-SRV01 -Name 'Time Synchronization'
```
