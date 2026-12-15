# 5.2 Implement Windows Local Administrator Password Solution (LAPS)

**Objective (AZ-802):** Secure Windows Server operating system > *Implement Windows Local Administrator Password Solution*

**VMs:** ADLAB-DC01, ADLAB-SRV01 (patched base: Windows LAPS built in)  **Time:** about 45 minutes

---

## Concepts

- **The problem.** The same local Administrator password on every machine means one stolen hash opens all of them (lateral movement).
- **What Windows LAPS does.** It gives every computer a **unique, random** local admin password, rotates it automatically, and stores it in **AD** (or Microsoft Entra ID). Only authorised groups can read it.
- **Windows LAPS vs legacy LAPS:**
  - **Windows LAPS** is built into Windows (Server 2019/2022 with the April 2023 update, and later). It uses the `msLAPS-*` attributes and the `LAPS` PowerShell module.
  - **Legacy Microsoft LAPS** was an MSI using `ms-Mcs-AdmPwd`.
  - Windows LAPS can **encrypt** the password in AD (domain functional level 2016+), keep **password history**, and manage the **DSRM password on DCs**.
- **Components:**
  1. **Schema extension:** `Update-LapsADSchema` (schema master, Schema Admins).
  2. **Self permission:** the computer may write its own password attributes (`Set-LapsADComputerSelfPermission` on the OU).
  3. **Read permission:** who can read passwords (`Set-LapsADReadPasswordPermission`). With encryption, the *authorized decryptor* group decides it instead.
  4. **Policy:** GPO **System > LAPS** (or Intune/CSP). It sets the backup directory, password complexity, length and age, the account name, and post-authentication actions.
- **Post-authentication actions:** after someone uses the password, LAPS can rotate it and sign out or reboot after a grace period. This limits how long a revealed password stays valid.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-laps
Get-Command -Module LAPS      # on ADLAB-DC01/ADLAB-SRV01: present on a patched Server 2022
```

---

## Task 1: Prepare AD
```powershell
# on ADLAB-DC01 as ADLAB\Administrator (Schema Admins + Domain Admins)
Update-LapsADSchema -Verbose
Set-LapsADComputerSelfPermission -Identity 'OU=LabComputers,DC=adlab,DC=local'
Set-LapsADReadPasswordPermission -Identity 'OU=LabComputers,DC=adlab,DC=local' -AllowedPrincipals 'ADLAB\LabAdmins'
Set-LapsADResetPasswordPermission -Identity 'OU=LabComputers,DC=adlab,DC=local' -AllowedPrincipals 'ADLAB\LabAdmins'
Find-LapsADExtendedRights -Identity 'OU=LabComputers,DC=adlab,DC=local'     # who has the extended rights
```
**Why the OU:** permissions are inherited by every computer object below it, so new servers are covered automatically.

---

## Task 2: Policy (GPO)

### GUI
GPMC: create `C-LAPS` linked to **LabComputers**. Under **Computer Configuration > Policies > Administrative Templates > System > LAPS**:
- **Configure password backup directory** = Enabled, **Active Directory**.
- **Password Settings** = Enabled: complexity *Large letters + small letters + numbers + specials*, length 15, age 30 days.
- **Enable password encryption** = Enabled (domain functional level is 2016 in this lab).
- **Configure authorized password decryptors** = `ADLAB\LabAdmins`.
- **Post-authentication actions** = *Reset the password and logoff the managed account*, grace period 8 hours.
- Optional **Name of administrator account to manage**: leave empty to manage the built-in Administrator (identified by its well-known RID 500).

### Apply on ADLAB-SRV01
```powershell
gpupdate /force
Invoke-LapsPolicyProcessing
Get-WinEvent -LogName 'Microsoft-Windows-LAPS/Operational' -MaxEvents 10 | Format-Table TimeCreated, Id, Message -Wrap
```
Event **10018** = password successfully updated in AD.

---

## Task 3: Read and rotate the password

### GUI
**ADUC > LabComputers > ADLAB-SRV01 > Properties > LAPS** tab: shows the password, its expiry, and **Expire now**.

### PowerShell
```powershell
Get-LapsADPassword ADLAB-SRV01 -AsPlainText
Get-LapsADPassword ADLAB-SRV01 -IncludeHistory -AsPlainText      # with encryption + history
Reset-LapsPassword                                           # on ADLAB-SRV01: rotate now
Set-LapsADPasswordExpirationTime -Identity ADLAB-SRV01          # from any admin box: expire now, rotated at next processing
```
Sign in to ADLAB-SRV01 as `.\Administrator` with the LAPS password. With the post-authentication action, it's rotated again after the grace period.

**Permission test:** as `ADLAB\tuser` (not in LabAdmins), `Get-LapsADPassword ADLAB-SRV01` returns no password.

---

## Task 4: DSRM password backup on DCs (Windows LAPS feature)
1. GPO linked to **Domain Controllers**: **System > LAPS > Configure password backup directory** = Active Directory, plus **Enable password backup for DSRM accounts** = Enabled (requires encryption).
2. On a DC run `gpupdate /force`, then `Invoke-LapsPolicyProcessing`.
3. Read it: `Get-LapsADPassword ADLAB-DC02 -AsPlainText`. The account shown is the DSRM Administrator.

**Why:** the DSRM password is set once at promotion and is usually never changed. LAPS rotates and escrows it.

---

## Verify
```powershell
Get-LapsADPassword ADLAB-SRV01 | Select-Object ComputerName, Account, PasswordUpdateTime, ExpirationTimestamp, Source, DecryptionStatus
Get-LapsDiagnostics -OutputFolder C:\LapsDiag     # full trace on the client
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| Event 10059/10017 on the client: access denied writing to AD | Missing self permission | `Set-LapsADComputerSelfPermission` on the computer's OU |
| `Get-LapsADPassword` returns no password | No read permission or not an authorised decryptor | `Set-LapsADReadPasswordPermission` / decryptor group in the GPO |
| Schema attributes missing | Schema not extended | `Update-LapsADSchema` (schema master online) |
| No LAPS policy on the client | Policy not applied, or the OS lacks Windows LAPS | `gpresult /r`; install the April 2023 or later cumulative update |
| Legacy and Windows LAPS both configured | Legacy emulation mode | Remove the legacy CSE/policy and migrate to Windows LAPS |

## Exam notes
- Windows LAPS: built in, attributes `msLAPS-Password` / `msLAPS-EncryptedPassword`, module `LAPS`.
- Steps: `Update-LapsADSchema`, then `Set-LapsADComputerSelfPermission`, then read permission or decryptors, then the GPO **System > LAPS**.
- `Get-LapsADPassword -AsPlainText`, `Reset-LapsPassword`, `Invoke-LapsPolicyProcessing`, `Set-LapsADPasswordExpirationTime`.
- Encryption needs domain functional level 2016 or later; password history; DSRM backup on DCs.
- Post-authentication actions rotate the password after it's used.
- Backup directory: **AD or Microsoft Entra ID**, never both for one device.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-laps      # also undoes the schema update
```
