# 6.2 Recover the AD database by using Directory Services Restore Mode

**Objective (AZ-802):** Troubleshoot Active Directory > *Recover AD database by using Directory Services Restore Mode*

**VMs:** ADLAB-DC01, ADLAB-DC02 (restored)  **Time:** about 75 minutes

---

## Concepts

- **DSRM (Directory Services Restore Mode)** boots a DC **without** AD DS running. The database can then be restored or repaired offline. You sign in with the **DSRM Administrator**: a local account set at promotion, not a domain account.
- **Backups.** A **system state** backup of a DC includes the AD database (`ntds.dit`), SYSVOL, the registry, boot files and COM+. Use **Windows Server Backup** (`wbadmin`) or a VSS-aware product. Backups are only usable within the **tombstone lifetime** (180 days).
- **Restore types:**
  - **Non-authoritative restore** (the default): the DC gets its data from the backup and then receives everything newer from its partners through normal replication. Use it to rebuild a broken DC when others are healthy. Deleted objects stay deleted, because the deletion is newer.
  - **Authoritative restore:** after the non-authoritative restore and before restarting, `ntdsutil authoritative restore` raises the **version numbers** (by 100,000 per day since the backup) of chosen objects or subtrees. They then win and replicate to every DC. Use it to undo deletions when the Recycle Bin wasn't on.
  - **Back-links** (group memberships of restored users) are handled by the `.ldf` files ntdsutil writes: import them with `ldifde` after the restart.
- **Restartable AD DS:** you can stop AD DS like any service (`Stop-Service NTDS`) for offline tasks such as `ntdsutil files` or defragmenting. A full restore still needs DSRM.
- **DSRM logon behaviour:** registry `HKLM\System\CurrentControlSet\Control\Lsa\DsrmAdminLogonBehavior`:
  - **0** (default): DSRM logon only in DSRM;
  - **1**: also when AD DS is stopped;
  - **2**: always (not recommended).

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-dsrm
# a backup disk for ADLAB-DC02 (on the host)
$bkp = 'C:\LAB\AZ802\VMs\AD\Virtual Hard Disks\ADLAB-DC02-bkp.vhdx'
New-VHD -Path $bkp -SizeBytes 40GB -Dynamic | Out-Null
Add-VMHardDiskDrive -VMName ADLAB-DC02 -Path $bkp
```
On ADLAB-DC02, bring the disk online as **B:**:
```powershell
Get-Disk | Where-Object PartitionStyle -eq 'RAW' | Initialize-Disk -PartitionStyle GPT -PassThru |
    New-Partition -DriveLetter B -UseMaximumSize | Format-Volume -FileSystem NTFS -NewFileSystemLabel Backup -Confirm:$false
```

---

## Task 1: Back up the system state

### GUI
On ADLAB-DC02: **Server Manager > Add Roles and Features > Features > Windows Server Backup**. Then open **wbadmin.msc > Backup Once > Different options > Custom > Add Items > System state**, destination **B:**, then **Backup**.

### PowerShell
```powershell
Install-WindowsFeature Windows-Server-Backup
wbadmin start systemstatebackup -backupTarget:B: -quiet
wbadmin get versions
```
**Why on ADLAB-DC02:** you restore the DC you backed up. In this lab that's the one we'll break.

---

## Task 2: Cause the problem
On ADLAB-DC01 (the other DC), delete the `Branch` OU with its users (clear the protection first, as in chapter 18, task 3). Wait for replication: `repadmin /syncall /AdeP`. The OU is gone on both DCs. In this scenario the **Recycle Bin is off**, so only a backup can bring it back with its contents.

---

## Task 3: Boot ADLAB-DC02 into DSRM
```powershell
bcdedit /set safeboot dsrepair
shutdown /r /t 0
```
GUI alternative: **msconfig > Boot > Safe boot > Active Directory repair**.

Sign in on the console (`vmconnect localhost ADLAB-DC02`) as **`.\Administrator`** with the **DSRM** password (`M!crosoft` in this lab). PowerShell Direct also accepts `Administrator` with that password.

---

## Task 4: Non-authoritative restore
```powershell
wbadmin get versions
wbadmin start systemstaterecovery -version:<MM/DD/YYYY-HH:MM> -quiet
```
**Don't restart yet** if you want the OU back (task 5). If you restart now, it's a pure non-authoritative restore: ADLAB-DC02 replicates the deletion back in from ADLAB-DC01, and the OU stays deleted.

---

## Task 5: Authoritative restore of the OU
Still in DSRM, after the restore:
```
ntdsutil
activate instance ntds
authoritative restore
restore subtree "OU=Branch,DC=adlab,DC=local"
quit
quit
```
Note the `.ldf` and `.txt` files written to the current folder (for back-links).

Leave DSRM and restart:
```powershell
bcdedit /deletevalue safeboot
shutdown /r /t 0
```
After the restart, restore the group memberships (back-links) from the `.ldf` file. Copy it to ADLAB-DC01 first if you prefer to import it there:
```powershell
ldifde -i -k -f <path>\ar_<date>_links_adlab.local.ldf
```
**Expected:**
- `Branch`, `branchuser1/2` and `BranchUsers` reappear on ADLAB-DC01 after replication;
- `Get-ADGroupMember BranchUsers` lists both users;
- `repadmin /showobjmeta ADLAB-DC01 "OU=Branch,DC=adlab,DC=local"` shows versions raised by 100,000.

---

## Task 6: Reset or sync the DSRM password
```
ntdsutil "set dsrm password" "reset password on server null" quit quit
ntdsutil "set dsrm password" "sync from domain account ADLAB\dsrmsync" quit quit      # Server 2008 R2+ (create the account first)
```
Windows LAPS can rotate and escrow it automatically (chapter 12, task 4).

---

## Verify
```powershell
Get-ADOrganizationalUnit -Filter 'Name -eq "Branch"'
Get-ADGroupMember BranchUsers
repadmin /replsummary
dcdiag /s:ADLAB-DC02 /q
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| DSRM logon fails | Wrong DSRM password (not the domain password) | Reset with `ntdsutil set dsrm password` while AD DS runs |
| Restored objects disappear again | Pure non-authoritative restore: newer deletion replicated in | Do the authoritative restore before restarting |
| Users back, group memberships missing | Back-links not restored | Import the `.ldf` file ntdsutil generated (`ldifde -i -k -f`) |
| `wbadmin` refuses the backup | Older than the tombstone lifetime | Don't use it; rebuild the DC and restore objects another way |
| DC stuck in DSRM on every boot | `safeboot` still set | `bcdedit /deletevalue safeboot` |

## Exam notes
- DSRM = AD DS offline; log on with the **DSRM Administrator** (`.\Administrator`). `bcdedit /set safeboot dsrepair` / `/deletevalue safeboot`.
- System state backup: `wbadmin start systemstatebackup`, restore with `wbadmin start systemstaterecovery`.
- **Non-authoritative** = restore, then catch up from partners. **Authoritative** = `ntdsutil authoritative restore` (`restore object` / `restore subtree`) raises versions by 100,000 per day.
- Back-links: import the generated `.ldf` with `ldifde`.
- Recycle Bin (chapter 18) is the easier way for deletions when it's enabled; authoritative restore is for everything else.
- `ntdsutil "set dsrm password"`; `DsrmAdminLogonBehavior`; restartable AD DS (`Stop-Service NTDS`).

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-dsrm
Remove-VMHardDiskDrive -VMName ADLAB-DC02 -ControllerType SCSI -ControllerNumber 0 -ControllerLocation 1 -ErrorAction SilentlyContinue
Remove-Item 'C:\LAB\AZ802\VMs\AD\Virtual Hard Disks\ADLAB-DC02-bkp.vhdx' -ErrorAction SilentlyContinue
```
