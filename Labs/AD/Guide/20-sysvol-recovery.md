# 6.3 Recover SYSVOL

**Objective (AZ-802):** Troubleshoot Active Directory > *Recover SYSVOL*

**VMs:** ADLAB-DC01, ADLAB-DC02, ADLAB-RODC01, ADLAB-SRV01 (DFS Management tools)  **Time:** about 45 minutes

---

## Concepts

- **What SYSVOL is.** `C:\Windows\SYSVOL\domain`, shared as **SYSVOL** and **NETLOGON**. It holds the **Group Policy templates** (`Policies\{GUID}`) and logon scripts.
- **How it replicates.** **DFS Replication (DFSR)**, replication group *Domain System Volume*. FRS is deprecated and isn't supported on Server 2019+ DCs.
- **Why it matters.** If SYSVOL is broken or out of sync:
  - GPOs fail on some clients (*"The processing of Group Policy failed... gpt.ini"*);
  - a new DC never shares SYSVOL and NETLOGON, so dcdiag fails *NetLogons*.
- **DFSR per-DC state** lives in AD, on `CN=SYSVOL Subscription,CN=Domain System Volume,CN=DFSR-LocalSettings,CN=<DC>,OU=Domain Controllers,...`:
  - `msDFSR-Enabled` (TRUE/FALSE) turns replication of SYSVOL on or off on that DC;
  - `msDFSR-Options` = 1 marks that DC as **authoritative** (primary) for the next initial sync.
- **Two recovery types:**
  - **Non-authoritative ("D2")** on **one** broken DC. It throws its SYSVOL copy away and pulls a fresh one from a healthy partner. This is the usual fix.
  - **Authoritative ("D4")**, when SYSVOL is wrong everywhere (for example a GPO folder deleted and replicated). Pick one DC with the good copy (restored from backup if needed), mark it authoritative, and let every other DC re-sync from it. All DCs must be disabled first.
- **Events** in **DFS Replication** log:
  - **4114**: SYSVOL replication disabled on this DC (after `msDFSR-Enabled=FALSE`);
  - **4602**: authoritative initialisation done;
  - **4614**: waiting for initial sync;
  - **4604**: initial sync finished (SYSVOL shared again);
  - **2213**: replication stopped after a dirty shutdown;
  - **5002/5008**: can't communicate with a partner.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-sysvol
# dfsrdiag is part of the DFS Management tools: install them on the DCs you'll use
Invoke-Command ADLAB-DC01, ADLAB-DC02 { Install-WindowsFeature RSAT-DFS-Mgmt-Con | Out-Null }
```

---

## Task 1: Check SYSVOL health
```powershell
Invoke-Command ADLAB-DC01, ADLAB-DC02 { Get-SmbShare SYSVOL, NETLOGON | Select-Object Name, Path }
dcdiag /test:sysvolcheck /test:netlogons /e
Get-CimInstance -Namespace root\microsoftdfs -ClassName dfsrreplicatedfolderinfo -ComputerName ADLAB-DC02 | Select-Object ReplicationGroupName, ReplicatedFolderName, State   # State 4 = normal
dfsrdiag backlog /rgname:"Domain System Volume" /rfname:"SYSVOL Share" /smem:ADLAB-DC01 /rmem:ADLAB-DC02
```
GUI: **DFS Management > Replication** shows *Domain System Volume* (use **Add Replication Groups to Display**). Then **Create Diagnostic Report > Health report**.

---

## Task 2: Non-authoritative ("D2") sync of one DC (ADLAB-DC02)

**Break it (optional):** on ADLAB-DC02, delete a file inside a GPO folder (for example `C:\Windows\SYSVOL\domain\Policies\{6AC1786C-...}\GPT.INI`, the Default Domain Policy) with DFSR **stopped** (`Stop-Service DFSR`), then start DFSR again.

1. In AD, on **ADLAB-DC02's** subscription object, set `msDFSR-Enabled = FALSE`:
   ```powershell
   $sub = "CN=SYSVOL Subscription,CN=Domain System Volume,CN=DFSR-LocalSettings,CN=ADLAB-DC02,OU=Domain Controllers,DC=adlab,DC=local"
   Set-ADObject $sub -Replace @{'msDFSR-Enabled' = $false} -Server ADLAB-DC01
   repadmin /syncall ADLAB-DC01 /AdeP
   ```
   GUI: **ADSI Edit** (or ADUC with Advanced Features) > Domain Controllers > ADLAB-DC02 > DFSR-LocalSettings > Domain System Volume > SYSVOL Subscription > `msDFSR-Enabled`.
2. On ADLAB-DC02: `dfsrdiag pollad`, then wait for event **4114** in the DFS Replication log.
3. Set `msDFSR-Enabled = TRUE` again, replicate, and run `dfsrdiag pollad` on ADLAB-DC02.
4. Wait for **4614** and then **4604**. ADLAB-DC02 now holds a fresh copy of SYSVOL from ADLAB-DC01.

---

## Task 3: Authoritative ("D4") recovery for the whole domain

Scenario: a GPO folder was deleted in SYSVOL and the deletion replicated everywhere. You have restored the good folder on **ADLAB-DC01** (from backup, or from a copy you made before the test).

1. **Set ADLAB-DC01 as authoritative and disable it:**
   ```powershell
   $dc1 = "CN=SYSVOL Subscription,CN=Domain System Volume,CN=DFSR-LocalSettings,CN=ADLAB-DC01,OU=Domain Controllers,DC=adlab,DC=local"
   Set-ADObject $dc1 -Replace @{'msDFSR-Enabled' = $false; 'msDFSR-Options' = 1} -Server ADLAB-DC01
   ```
2. **Disable it on every other DC** (ADLAB-DC02, ADLAB-RODC01):
   ```powershell
   foreach ($dc in 'ADLAB-DC02', 'ADLAB-RODC01') {
       Set-ADObject "CN=SYSVOL Subscription,CN=Domain System Volume,CN=DFSR-LocalSettings,CN=$dc,OU=Domain Controllers,DC=adlab,DC=local" -Replace @{'msDFSR-Enabled' = $false} -Server ADLAB-DC01
   }
   repadmin /syncall ADLAB-DC01 /AdeP
   ```
3. Run `Restart-Service DFSR` on ADLAB-DC01, then wait for **4114** (disabled).
4. **Enable ADLAB-DC01 first:** `msDFSR-Enabled = TRUE` on its subscription, replicate, and run `dfsrdiag pollad` on ADLAB-DC01. Wait for event **4602** (it's now the primary).
5. **Enable the others:** `msDFSR-Enabled = TRUE` on ADLAB-DC02 and ADLAB-RODC01, replicate, and run `dfsrdiag pollad` on each. Wait for **4614 → 4604** on each one.

**Why the order matters:** if any other DC stays enabled, it can replicate its (wrong) content back before the authoritative copy wins.

---

## Task 4: Recover from a dirty shutdown (event 2213)
After a hard power-off, DFSR on a DC may pause replication with event **2213**. The event text contains the WMI command to resume:
```powershell
wmic /namespace:\\root\microsoftdfs path dfrsVolumeConfig where volumeGuid="<GUID from the event>" call ResumeReplication
```
To prevent the pause, the default changed on newer builds: `HKLM\System\CurrentControlSet\Services\DFSR\Parameters\StopReplicationOnAutoRecovery` = 0.

---

## Verify
```powershell
dcdiag /test:sysvolcheck /test:netlogons /test:dfsrevent /e /q
Get-WinEvent -ComputerName ADLAB-DC02 -LogName 'DFS Replication' -MaxEvents 10 | Format-Table TimeCreated, Id, Message -Wrap
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| New DC: no SYSVOL/NETLOGON share, event 4614 forever | Can't reach a partner, or initial sync blocked | Network/RPC to the partner; DFSR events 5002/5008; D2 sync |
| GPO works on some clients, not others | SYSVOL differs between DCs | GPMC **Status** tab; D2 the outdated DC |
| Deleted or corrupted GPO folder everywhere | Bad change replicated | Restore it from backup on one DC, then D4 (task 3) |
| Event 2213 | Dirty database shutdown | Resume via WMI (task 4) |
| Domain still on FRS | Migration never done | `dfsrmig /setglobalstate 1..3` (required before adding Server 2019+ DCs) |

## Exam notes
- SYSVOL = GPO templates + scripts, replicated by **DFSR** (*Domain System Volume*, *SYSVOL Share*).
- Non-authoritative (D2): `msDFSR-Enabled = FALSE` on the broken DC, 4114, then TRUE, then 4614 → 4604.
- Authoritative (D4): `msDFSR-Options = 1` + disable on the good DC, disable on all others, enable the good DC first (4602), then the others.
- `dfsrdiag pollad`, `dfsrdiag backlog`, DFS Management health report, `dcdiag /test:sysvolcheck`.
- FRS to DFSR migration: `dfsrmig` (Prepared, Redirected, Eliminated).

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-sysvol
```
