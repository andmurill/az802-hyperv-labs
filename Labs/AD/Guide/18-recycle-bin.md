# 6.1 Restore objects from the AD Recycle Bin

**Objective (AZ-802):** Monitor and troubleshoot > Troubleshoot Active Directory > *Restore objects from AD Recycle Bin*

**VMs:** ADLAB-DC01, ADLAB-DC02, ADLAB-SRV01  **Time:** about 30 minutes

---

## Concepts

What happens to a deleted object:

| State | With Recycle Bin **off** | With Recycle Bin **on** |
| --- | --- | --- |
| Right after delete | **Tombstone**: most attributes stripped (group memberships, many properties lost) | **Deleted object**: **all attributes kept** (`isDeleted = TRUE`), moved to `CN=Deleted Objects` |
| After `msDS-deletedObjectLifetime` (default = tombstone lifetime, 180 days) | Garbage-collected | Becomes a **recycled object** (attributes stripped), then garbage-collected after the tombstone lifetime |
| Restore | Authoritative restore from backup (chapter 19), or tombstone reanimation with data loss | `Restore-ADObject` with everything intact, including group memberships (back-links) |

- **Enable:** needs forest functional level 2008 R2 or later. It's a **forest-wide, irreversible** change.
- **Restore order:** restore the **parent first** (an OU before its children), because a child's `lastKnownParent` must exist.
- **Accidental deletion protection:** *Protect object from accidental deletion* adds a Deny Delete ACE for Everyone. On by default for new OUs created in the GUI.

## Lab setup
```powershell
.\Checkpoint-Lab.ps1 -Lab AD -Name before-recycle       # the Recycle Bin can't be turned off again
```

---

## Task 1: Enable the Recycle Bin

### GUI
**Active Directory Administrative Center > adlab (local)**, then click **Enable Recycle Bin** in the task pane on the right, and confirm. Refresh ADAC: a **Deleted Objects** container appears.

### PowerShell
```powershell
Get-ADOptionalFeature 'Recycle Bin Feature' | Select-Object Name, EnabledScopes
Enable-ADOptionalFeature 'Recycle Bin Feature' -Scope ForestOrConfigurationSet -Target adlab.local -Confirm:$false
```
It's enabled on all DCs once replicated. Run `repadmin /syncall /AdeP` to speed that up.

---

## Task 2: Delete and restore a user

1. Note the group memberships: `Get-ADPrincipalGroupMembership tuser2 | Select-Object Name`.
2. Delete: `Remove-ADUser tuser2 -Confirm:$false`.
3. Restore.
   - **GUI:** **ADAC > Deleted Objects**, select `tuser2`, then **Restore** (or **Restore To**... for another location).
   - **PowerShell:**
     ```powershell
     Get-ADObject -Filter 'isDeleted -eq $true -and Name -like "tuser2*"' -IncludeDeletedObjects -Properties lastKnownParent |
         Select-Object Name, lastKnownParent
     Get-ADObject -Filter 'isDeleted -eq $true -and Name -like "tuser2*"' -IncludeDeletedObjects | Restore-ADObject
     ```
4. Check: `Get-ADPrincipalGroupMembership tuser2`. The memberships are back. Without the Recycle Bin they would be lost.

---

## Task 3: Delete and restore a whole OU (parent first)

1. Clear the protection, then delete the `Branch` OU with its contents:
   ```powershell
   Set-ADOrganizationalUnit 'OU=Branch,DC=adlab,DC=local' -ProtectedFromAccidentalDeletion $false
   Get-ADObject 'OU=Branch,DC=adlab,DC=local' | Remove-ADObject -Recursive -Confirm:$false
   ```
2. Restore the OU first, then its children:
   ```powershell
   $deleted = Get-ADObject -SearchBase (Get-ADDomain).DeletedObjectsContainer -Filter 'isDeleted -eq $true' -IncludeDeletedObjects -Properties lastKnownParent
   $deleted | Where-Object { $_.Name -like 'Branch*' -and $_.ObjectClass -eq 'organizationalUnit' } | Restore-ADObject
   $deleted | Where-Object { $_.lastKnownParent -like 'OU=Branch,*' } | Restore-ADObject
   ```
   **GUI:** in ADAC **Deleted Objects**, restore `Branch` first, then select its children (filter by *Last known parent*) and click **Restore**.
3. `Get-ADUser -SearchBase 'OU=Branch,DC=adlab,DC=local' -Filter *` lists `branchuser1` and `branchuser2` again, and `BranchUsers` keeps its members.

---

## Task 4: Accidental deletion protection
```powershell
Get-ADOrganizationalUnit -Filter * -Properties ProtectedFromAccidentalDeletion | Select-Object Name, ProtectedFromAccidentalDeletion
Set-ADOrganizationalUnit 'OU=LabUsers,DC=adlab,DC=local' -ProtectedFromAccidentalDeletion $true
Remove-ADOrganizationalUnit 'OU=LabUsers,DC=adlab,DC=local'      # Access is denied
```
GUI: **ADUC (Advanced Features) > OU > Properties > Object > Protect object from accidental deletion**.

---

## Verify
```powershell
(Get-ADOptionalFeature 'Recycle Bin Feature').EnabledScopes
Get-ADObject -SearchBase (Get-ADDomain).DeletedObjectsContainer -Filter * -IncludeDeletedObjects | Measure-Object
```

## Troubleshoot

| Symptom | Cause | Fix |
| --- | --- | --- |
| *"The operation could not be performed because the object's parent is either uninstantiated or deleted"* | Child restored before its parent | Restore the parent OU first |
| Deleted object not listed | It was deleted before the Recycle Bin was enabled (a tombstone) or past the deleted object lifetime | Authoritative restore from backup (chapter 19) |
| Restore fails: name conflict | A new object with the same name or sAMAccountName exists | Rename or remove it, or use **Restore To** |

## Exam notes
- Forest functional level 2008 R2+, enabled forest-wide, **irreversible**: ADAC or `Enable-ADOptionalFeature`.
- Deleted objects keep **all attributes** (including group memberships) for the deleted object lifetime (default 180 days).
- `Get-ADObject -IncludeDeletedObjects -Filter 'isDeleted -eq $true'` piped to `Restore-ADObject`. **Parent first.**
- Objects deleted before enabling it can only come back from backup.
- *Protect object from accidental deletion* = Deny Delete for Everyone.

## Clean up
```powershell
.\Reset-Lab.ps1 -Lab AD -Checkpoint before-recycle
```
