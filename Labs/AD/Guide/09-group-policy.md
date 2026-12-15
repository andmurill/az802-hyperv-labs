# 4.1 Implement Group Policy

**Objective (AZ-802):** Manage Windows Server by using domain-based Group Policies > *Implement Group Policy*

**VMs:** ADLAB-DC01, ADLAB-DC02, ADLAB-SRV01 (GPMC + target)  **Time:** about 60 minutes

---

## Concepts

- **What a GPO is.** A Group Policy Object has two parts:
  - the **Group Policy Container** in AD (`CN=Policies,CN=System`), which holds the version and links and replicates with AD;
  - the **Group Policy Template** in SYSVOL (`\\adlab.local\SYSVOL\adlab.local\Policies\{GUID}`), which holds the settings files and replicates with DFSR.

  If the two are out of sync, processing fails.
- **Processing order (LSDOU):** **L**ocal policy → **S**ite → **D**omain → **O**U (parent to child). The last writer wins for a setting that conflicts.
- **Precedence modifiers:**
  - **Link order:** inside one container, link order 1 wins.
  - **Enforced** (on a link): it can't be overridden by lower levels and ignores Block Inheritance.
  - **Block Inheritance** (on a domain or OU): ignores links from above, except Enforced ones.
- **Filtering:**
  - **Security filtering:** the GPO applies to principals with **Read + Apply group policy**. By default that's *Authenticated Users*. Since MS16-072 the **computer** account also needs **Read**, so when removing Authenticated Users, add *Domain Computers* with Read.
  - **WMI filters:** a WQL query evaluated on the target (OS version, model, and so on).
- **Loopback processing:** applies **user** settings based on the **computer's** OU. *Merge* adds the computer-OU user settings after the normal ones; *Replace* uses only the computer-OU user settings. Typical for RDS hosts and kiosks.
- **Refresh:** computers at boot, users at logon, then every **90 minutes ± 30**; DCs every 5 minutes. `gpupdate /force` or `Invoke-GPUpdate` forces it. Some settings, such as software installation and folder redirection, need a restart or a logon.
- **Central Store:** `\\<domain>\SYSVOL\<domain>\Policies\PolicyDefinitions` holds the ADMX/ADML templates for everyone editing GPOs. Without it, each admin's local `C:\Windows\PolicyDefinitions` is used.
- **Default GPOs:**
  - *Default Domain Policy*: password, lockout and Kerberos policy for domain accounts. Only domain-level password policy works.
  - *Default Domain Controllers Policy*: user rights and audit policy on DCs.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-gpo
```
Work on **ADLAB-SRV01** (GPMC is installed) as `ADLAB\Administrator`.

---

## Task 1: Create the Central Store
```powershell
Copy-Item C:\Windows\PolicyDefinitions \\adlab.local\SYSVOL\adlab.local\Policies\ -Recurse
```
**GPMC > Group Policy Objects > edit any GPO > Administrative Templates** now shows *"Policy definitions (ADMX files) retrieved from the central store"*.

---

## Task 2: Create and link a GPO

### GUI
1. **Group Policy Management > adlab.local > LabComputers > Create a GPO in this domain, and Link it here**, name `C-Lab-Baseline`.
2. **Edit:** Computer Configuration > Policies > Administrative Templates > System > Logon > *Always wait for the network at computer startup and logon* = Enabled. Also Windows Settings > Security Settings > Local Policies > Security Options > *Interactive logon: Message title...* = `LAB`.
3. On ADLAB-SRV01 run `gpupdate /force` and then `gpresult /r /scope computer`. `C-Lab-Baseline` is in *Applied Group Policy Objects*.

### PowerShell
```powershell
New-GPO C-Lab-Baseline | New-GPLink -Target 'OU=LabComputers,DC=adlab,DC=local'
Set-GPRegistryValue -Name C-Lab-Baseline -Key 'HKLM\Software\Policies\Microsoft\Windows NT\CurrentVersion\Winlogon' -ValueName SyncForegroundPolicy -Type DWord -Value 1
Invoke-GPUpdate -Computer ADLAB-SRV01 -Force -RandomDelayInMinutes 0
Get-GPResultantSetOfPolicy -Computer ADLAB-SRV01 -ReportType Html -Path C:\rsop.html
```

---

## Task 3: Precedence: link order, Block Inheritance, Enforced

1. Create a domain-linked GPO `D-Banner` setting the same *Message title* to `DOMAIN`.
2. On ADLAB-SRV01, `gpresult /r` shows which one won: the OU GPO (`LAB`), because it's processed later.
3. **Block Inheritance** on `LabComputers` (**right-click the OU > Block Inheritance**): `D-Banner` no longer applies.
4. **Enforce** the `D-Banner` link (**right-click the link > Enforced**): it applies again **and wins**, now showing `DOMAIN`.

```powershell
New-GPO D-Banner | New-GPLink -Target 'DC=adlab,DC=local'
Set-GPInheritance -Target 'OU=LabComputers,DC=adlab,DC=local' -IsBlocked Yes
Set-GPLink -Name D-Banner -Target 'DC=adlab,DC=local' -Enforced Yes
Get-GPInheritance -Target 'OU=LabComputers,DC=adlab,DC=local'      # effective order
```

---

## Task 4: Security filtering and WMI filtering

**Security filtering (GUI):**
1. In `C-Lab-Baseline` > **Scope > Security Filtering**, remove *Authenticated Users* and add a group `GPO-Pilot` containing ADLAB-SRV01.
2. On the **Delegation** tab, add **Domain Computers** with *Read* (MS16-072).

```powershell
New-ADGroup GPO-Pilot -GroupScope Global -Path 'OU=LabComputers,DC=adlab,DC=local'; Add-ADGroupMember GPO-Pilot -Members (Get-ADComputer ADLAB-SRV01)
Set-GPPermission -Name C-Lab-Baseline -TargetName 'Authenticated Users' -TargetType Group -PermissionLevel GpoRead -Replace
Set-GPPermission -Name C-Lab-Baseline -TargetName GPO-Pilot -TargetType Group -PermissionLevel GpoApply
```
ADLAB-SRV01 must restart (or purge its computer tickets) to see its new group.

**WMI filter:**
1. **GPMC > WMI Filters > New**, name `Server 2022`, query: `SELECT * FROM Win32_OperatingSystem WHERE Version LIKE "10.0.20348%" AND ProductType <> "1"`.
2. Link it to the GPO (GPO **Scope** tab, at the bottom). `gpresult /r` lists *filtered out by WMI* when it doesn't match.

---

## Task 5: Loopback processing
1. GPO `C-Loopback` linked to **LabComputers**: Computer Configuration > Administrative Templates > System > Group Policy > *Configure user Group Policy loopback processing mode* = **Merge**.
2. In the same GPO, User Configuration > Administrative Templates > Control Panel > *Prohibit access to Control Panel* = Enabled.
3. Sign in to ADLAB-SRV01 as `ADLAB\tuser`, who lives in LabUsers, not LabComputers. Control Panel is blocked, because the user settings came from the computer's OU.

---

## Task 6: Backup, restore, report, model
```powershell
Backup-GPO -All -Path C:\GPOBackup
Restore-GPO -Name C-Lab-Baseline -Path C:\GPOBackup
Get-GPOReport -All -ReportType Html -Path C:\AllGPOs.html
```
- **GUI:** **Group Policy Modeling** (simulate a user/computer/site before linking) and **Group Policy Results** (the real result from a target), both at the bottom of GPMC.
- **Copy a GPO** to another domain: **right-click the GPO > Copy**, then paste in the other domain's GPO container (use migration tables for domain-specific names).

---

## Verify
```powershell
gpresult /r /scope computer          # on the target
gpresult /h C:\gp.html /f
Get-GPO -All | Select-Object DisplayName, GpoStatus, ModificationTime
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| GPO not applied, `gpresult` says *Denied (Security)* | Security filtering without Read for the computer | Add *Domain Computers* Read (MS16-072) |
| *Filtering: Not Applied (Empty)* | GPO has no settings for that side (user/computer) | Configure the right side, or disable the unused side |
| Different results on different DCs | AD/SYSVOL version mismatch (DFSR) | GPMC **Status** tab (detect replication differences); `dcdiag /test:sysvolcheck` |
| User settings ignored on a server | User isn't in an OU with the GPO; loopback needed | Loopback merge or replace |
| Settings apply late | Background refresh 90 ± 30 min; some need a logon or restart | `gpupdate /force` (`/boot`, `/logoff`) |

Logs: **Event Viewer > Applications and Services > Microsoft > Windows > GroupPolicy > Operational**, and `gpresult /h`.

## Exam notes
- LSDOU, link order (1 wins), Enforced beats Block Inheritance, and the last-applied setting wins.
- Security filtering needs **Read + Apply**; after MS16-072 the computer needs Read.
- WMI filters: one per GPO, evaluated on the client.
- Loopback **Merge** vs **Replace**.
- Central Store = `SYSVOL\<domain>\Policies\PolicyDefinitions`.
- `New-GPO`, `New-GPLink`, `Set-GPLink -Enforced`, `Set-GPInheritance`, `Set-GPPermission`, `Backup-GPO`, `Restore-GPO`, `Invoke-GPUpdate`, `Get-GPResultantSetOfPolicy`.
- Domain account password policy only from a GPO linked to the **domain**; fine-grained policies are the exception (chapter 13).

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-gpo
```
